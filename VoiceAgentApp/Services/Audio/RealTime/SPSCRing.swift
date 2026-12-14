//
//  SPSCRing.swift
//  VoiceAgentApp
//
//  A lock-free ring buffer for handing values between an audio thread and an ordinary one.
//

import Synchronization

// MARK: - SPSCRing

/// A fixed-capacity, single-producer single-consumer ring of plain values.
///
/// The audio threads can't take locks or allocate (either can stall them past their deadline, which is an audible
/// click), so everything that crosses to or from them goes through one of these: the storage is allocated once, and
/// the two sides only ever touch their own index plus an acquire/release pair on the other's.
///
/// - Important: exactly one thread may write and exactly one may read at a time. A side may move between threads
///   only with a happens-before edge in between (a lock, a queue hop).
nonisolated final class SPSCRing<Element: BitwiseCopyable>: @unchecked Sendable {

    // MARK: Storage

    let capacity: Int
    private let mask: Int
    private let storage: UnsafeMutablePointer<Element>

    /// Elements ever written: advanced only by the producer.
    private let written = Atomic<Int>(0)
    /// Elements ever read: advanced only by the consumer.
    private let read = Atomic<Int>(0)

    // MARK: Init

    /// - Parameters:
    ///   - minimumCapacity: rounded up to a power of two.
    ///   - filler: what the storage starts as (any value; it is never read before being written).
    init(minimumCapacity: Int, filler: Element) {
        var capacity = 1
        while capacity < max(2, minimumCapacity) { capacity <<= 1 }
        self.capacity = capacity
        self.mask = capacity - 1
        self.storage = .allocate(capacity: capacity)
        self.storage.initialize(repeating: filler, count: capacity)
    }

    deinit {
        storage.deinitialize(count: capacity)
        storage.deallocate()
    }

    // MARK: Producer

    /// Total elements written so far: where the next write lands in the stream. Producer side only.
    var totalWritten: Int { written.load(ordering: .relaxed) }

    /// Room for this many more elements. Producer side.
    var availableToWrite: Int {
        capacity - (written.load(ordering: .relaxed) - read.load(ordering: .acquiring))
    }

    /// Writes as many of `source` as fit; returns how many.
    @discardableResult
    func write(_ source: UnsafeBufferPointer<Element>) -> Int {
        guard let base = source.baseAddress else { return 0 }
        let w = written.load(ordering: .relaxed)
        let count = min(source.count, capacity - (w - read.load(ordering: .acquiring)))
        guard count > 0 else { return 0 }
        let start = w & mask
        let head = min(count, capacity - start)
        (storage + start).update(from: base, count: head)
        if count > head { storage.update(from: base + head, count: count - head) }
        written.store(w + count, ordering: .releasing)
        return count
    }

    /// Writes one element; `false` if the ring is full.
    @discardableResult
    func push(_ element: Element) -> Bool {
        let w = written.load(ordering: .relaxed)
        guard w - read.load(ordering: .acquiring) < capacity else { return false }
        storage[w & mask] = element
        written.store(w + 1, ordering: .releasing)
        return true
    }

    // MARK: Consumer

    /// Total elements read so far: the stream position of the next read. Consumer side only.
    var totalRead: Int { read.load(ordering: .relaxed) }

    /// Elements waiting to be read. Consumer side.
    var availableToRead: Int {
        written.load(ordering: .acquiring) - read.load(ordering: .relaxed)
    }

    /// Reads up to `count` elements into `destination`; returns how many.
    @discardableResult
    func read(into destination: UnsafeMutablePointer<Element>, count wanted: Int) -> Int {
        let r = read.load(ordering: .relaxed)
        let count = min(wanted, written.load(ordering: .acquiring) - r)
        guard count > 0 else { return 0 }
        let start = r & mask
        let head = min(count, capacity - start)
        destination.update(from: storage + start, count: head)
        if count > head { (destination + head).update(from: storage, count: count - head) }
        read.store(r + count, ordering: .releasing)
        return count
    }

    /// Reads one element, or `nil` if there's none.
    func pop() -> Element? {
        let r = read.load(ordering: .relaxed)
        guard written.load(ordering: .acquiring) - r > 0 else { return nil }
        let element = storage[r & mask]
        read.store(r + 1, ordering: .releasing)
        return element
    }

    /// Drops up to `count` elements unread; returns how many.
    @discardableResult
    func skip(_ wanted: Int) -> Int {
        let r = read.load(ordering: .relaxed)
        let count = min(wanted, written.load(ordering: .acquiring) - r)
        guard count > 0 else { return 0 }
        read.store(r + count, ordering: .releasing)
        return count
    }
}
