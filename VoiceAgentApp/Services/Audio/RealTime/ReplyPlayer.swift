//
//  ReplyPlayer.swift
//  VoiceAgentApp
//
//  The agent's voice: reply audio queued from the network and played on the audio thread.
//

import AVFAudio
import Darwin
import Synchronization

// MARK: - ReplyPlayer

/// Plays reply audio, chunk after chunk, and reports exactly what it played and when.
///
/// The network side queues chunks (`write`); the audio thread plays them back to back (`render`), each after an
/// optional stretch of silence, its *lead-in* (a jitter buffer for when the queue had run dry, as the web page's
/// `leadInS`). For every reply sample it plays, the audio thread posts a `span` event: which samples, at what host
/// time. Those spans are what the mic's tags are looked up in (`PlaybackLedger`), so the server hears the agent's voice
/// aligned with the mic.
///
/// Stopping playback (a barge-in, a new turn) must take effect at once, without touching the audio thread's state:
/// every chunk carries the *generation* it was queued in, and `flush()` simply moves the current generation on. The
/// audio thread drops anything older the moment it sees it.
nonisolated final class ReplyPlayer: @unchecked Sendable {

    // MARK: Types

    /// A queued chunk's description; its samples follow in `samples`.
    struct Header: BitwiseCopyable {
        var replyID: Int32
        var generation: UInt32
        /// Samples in the chunk…
        var count: Int32
        /// …the silence before them…
        var leadIn: Int32
        /// …and the reply sample its first one is.
        var first: Int32
    }

    /// What the audio thread reports.
    struct Event: BitwiseCopyable {
        enum Kind: UInt8 { case span, ended }
        var kind: Kind
        var replyID: Int32
        var generation: UInt32
        /// `span`: the first reply sample played, how many, and the host time the first one played at.
        var first: Int32
        var count: Int32
        var hostTime: UInt64
        /// `ended`: nothing else was queued behind this chunk (the queue ran dry).
        var wasLast: Bool
    }

    /// The format the player renders: replies' own, 24 kHz mono.
    static let format = AVAudioFormat(standardFormatWithSampleRate: Wire.replySampleRate, channels: 1)!

    // MARK: Rings

    /// Queued samples: ~87 s of reply audio. A longer backlog waits in `ConversationAudio`'s overflow.
    private let samples = SPSCRing<Float>(minimumCapacity: 1 << 21, filler: 0)
    private let headers = SPSCRing<Header>(minimumCapacity: 8192,
                                           filler: Header(replyID: 0, generation: 0, count: 0, leadIn: 0, first: 0))
    /// Spans and chunk ends, for the pipeline.
    let events = SPSCRing<Event>(minimumCapacity: 8192,
                                 filler: Event(kind: .span, replyID: 0, generation: 0, first: 0, count: 0,
                                               hostTime: 0, wasLast: false))

    // MARK: Shared state

    /// Chunks queued before this generation are dropped.
    private let generation = Atomic<UInt32>(0)
    /// Frames the audio thread has consumed, lead-ins and dropped chunks included.
    private let renderedFrames = Atomic<Int>(0)
    /// Frames the audio thread has been asked for, silence included: real time × 24 kHz while it keeps up.
    private let requestedFrames = Atomic<Int>(0)
    /// The last render's loudness (RMS, a `Float`'s bits), for the orb.
    private let levelBits = Atomic<UInt32>(0)
    /// Renders silence while still "playing" (debug: tests that shouldn't make a sound).
    private let muted = Atomic<Bool>(false)

    // MARK: Audio-thread state

    /// The chunk being played. Touched only by `render`, through a pointer: no exclusivity checks on the audio thread.
    private struct RenderState {
        var current = Header(replyID: 0, generation: 0, count: 0, leadIn: 0, first: 0)
        var hasCurrent = false
        /// Frames of the current chunk consumed, its lead-in included.
        var consumed = 0
    }

    private let state: UnsafeMutablePointer<RenderState>
    /// Host ticks per frame at 24 kHz.
    private let ticksPerFrame: Double

    // MARK: Init

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let ticksPerSecond = 1e9 * Double(timebase.denom) / Double(timebase.numer)
        ticksPerFrame = ticksPerSecond / Wire.replySampleRate
        state = .allocate(capacity: 1)
        state.initialize(to: RenderState())
    }

    deinit {
        state.deinitialize(count: 1)
        state.deallocate()
    }

    // MARK: Producer (one thread at a time)

    /// The current generation: chunks queued now are tagged with it.
    var currentGeneration: UInt32 { generation.load(ordering: .acquiring) }

    /// Frames the audio thread has consumed so far, lead-ins and dropped chunks included.
    var framesRendered: Int { renderedFrames.load(ordering: .acquiring) }

    /// Frames the audio thread has been asked for so far (diagnostics).
    var framesRequested: Int { requestedFrames.load(ordering: .relaxed) }

    /// Queues a chunk. Returns `false`, queuing nothing, if there isn't room for all of it.
    func write(_ header: Header, samples chunk: UnsafeBufferPointer<Float>) -> Bool {
        guard samples.availableToWrite >= chunk.count, headers.availableToWrite >= 1 else { return false }
        samples.write(chunk)
        headers.push(header)                       // after its samples: the audio thread reads them once it sees this
        return true
    }

    /// Drops everything queued so far, effective at the audio thread's next cycle. Returns the new generation.
    @discardableResult
    func flush() -> UInt32 {
        generation.add(1, ordering: .releasing).newValue
    }

    // MARK: Meters and switches

    /// The agent's loudness as it plays (RMS of the last cycle).
    var level: Float { Float(bitPattern: levelBits.load(ordering: .relaxed)) }

    var isMuted: Bool {
        get { muted.load(ordering: .relaxed) }
        set { muted.store(newValue, ordering: .relaxed) }
    }

    // MARK: Real-time

    /// The source node's render block: runs on the audio thread once per cycle.
    func makeRenderBlock() -> AVAudioSourceNodeRenderBlock {
        { [self] isSilence, timestamp, frameCount, bufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            guard let data = buffers.first?.mData else { return noErr }
            let hostTime = timestamp.pointee.mFlags.contains(.hostTimeValid)
                ? timestamp.pointee.mHostTime : mach_absolute_time()
            let silent = render(into: data.assumingMemoryBound(to: Float.self), frames: Int(frameCount),
                                hostTime: hostTime)
            for index in 1..<max(1, buffers.count) {           // any further channels: the same mono signal
                if let other = buffers[index].mData {
                    other.copyMemory(from: data, byteCount: Int(frameCount) * MemoryLayout<Float>.size)
                }
            }
            isSilence.pointee = ObjCBool(silent)
            return noErr
        }
    }

    /// Fills `out` with the next `frames` of the queue (silence where there's nothing to play). Returns whether the
    /// whole cycle was silent. `hostTime` is when its first frame plays.
    func render(into out: UnsafeMutablePointer<Float>, frames: Int, hostTime: UInt64) -> Bool {
        let live = generation.load(ordering: .acquiring)
        var filled = 0
        var played = false
        requestedFrames.add(frames, ordering: .relaxed)

        while filled < frames {
            if !state.pointee.hasCurrent {
                guard let next = headers.pop() else { break }
                state.pointee = RenderState(current: next, hasCurrent: true, consumed: 0)
            }
            let chunk = state.pointee.current, consumed = state.pointee.consumed
            let leadIn = Int(chunk.leadIn), count = Int(chunk.count)

            // Flushed: drop what's left of it, unplayed.
            if chunk.generation != live {
                samples.skip(count - max(0, consumed - leadIn))
                renderedFrames.add(leadIn + count - consumed, ordering: .releasing)
                state.pointee.hasCurrent = false
                continue
            }

            // The lead-in: silence before the chunk.
            if consumed < leadIn {
                let n = min(leadIn - consumed, frames - filled)
                (out + filled).update(repeating: 0, count: n)
                state.pointee.consumed += n; filled += n
                renderedFrames.add(n, ordering: .releasing)
                continue
            }

            // The chunk itself.
            let offset = consumed - leadIn
            let n = min(count - offset, frames - filled)
            let got = samples.read(into: out + filled, count: n)
            if got < n { (out + filled + got).update(repeating: 0, count: n - got) }   // never expected
            if chunk.replyID != Wire.backchannelID && n > 0 {
                events.push(Event(kind: .span, replyID: chunk.replyID, generation: chunk.generation,
                                  first: chunk.first + Int32(offset), count: Int32(n),
                                  hostTime: hostTime + UInt64(Double(filled) * ticksPerFrame), wasLast: false))
            }
            state.pointee.consumed += n; filled += n; played = played || n > 0
            renderedFrames.add(n, ordering: .releasing)

            if state.pointee.consumed >= leadIn + count {
                events.push(Event(kind: .ended, replyID: chunk.replyID, generation: chunk.generation,
                                  first: 0, count: 0, hostTime: 0, wasLast: headers.availableToRead == 0))
                state.pointee.hasCurrent = false
            }
        }

        if filled < frames { (out + filled).update(repeating: 0, count: frames - filled) }
        if muted.load(ordering: .relaxed) { out.update(repeating: 0, count: frames); played = false }

        var energy: Float = 0
        for index in 0..<frames { energy += out[index] * out[index] }
        let rms = frames > 0 ? (energy / Float(frames)).squareRoot() : 0
        levelBits.store(rms.bitPattern, ordering: .relaxed)
        return !played
    }
}
