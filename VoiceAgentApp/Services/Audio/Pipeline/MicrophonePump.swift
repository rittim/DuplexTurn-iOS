//
//  MicrophonePump.swift
//  VoiceAgentApp
//
//  The mic's ordinary-thread side: from the audio thread's buffers to 16 kHz blocks, each with when it was captured.
//

import Foundation

// MARK: - MicrophonePump

/// Drains a `CaptureBuffer` (filled on the audio thread) into 20 ms blocks at 16 kHz, each with the host time its first
/// sample was captured. Both the conversation (which tags each block with what was playing then) and translation
/// (which just sends them) pump the mic through one of these.
///
/// Confined to one queue (the caller's pipeline queue): every method runs there.
nonisolated final class MicrophonePump {

    private let capture: CaptureBuffer
    private var resampler: MicrophoneResampler?
    /// The anchor in effect (stream position ↔ host time), and the ones not reached yet.
    private var anchor: CaptureBuffer.Anchor?
    private var pendingAnchors: [CaptureBuffer.Anchor] = []
    private var scratch = [Float](repeating: 0, count: 16_384)

    init(capture: CaptureBuffer) {
        self.capture = capture
    }

    // MARK: Lifecycle

    /// Throws away everything captured so far (a new conversation starts clean).
    func drain() {
        capture.samples.skip(capture.samples.availableToRead)
        while capture.anchors.pop() != nil {}
        reset()
    }

    /// Forgets the input's rate (after a route change: the next anchor brings the new one).
    func reset() {
        resampler = nil
        anchor = nil
        pendingAnchors.removeAll()
    }

    // MARK: Pumping

    /// Resamples whatever the audio thread has captured since the last call, and hands over each completed block with
    /// its capture time (host seconds). The block's memory is valid only during the call.
    func pull(_ emit: (_ block: UnsafeBufferPointer<Float>, _ captureTime: Double) -> Void) {
        while let next = capture.anchors.pop() { pendingAnchors.append(next) }
        let start = capture.samples.totalRead
        let count = scratch.withUnsafeMutableBufferPointer { buffer in
            capture.samples.read(into: buffer.baseAddress!, count: buffer.count)
        }
        guard count > 0 else { return }
        if resampler == nil {
            guard let rate = pendingAnchors.first?.sampleRate ?? anchor?.sampleRate, rate > 0 else { return }
            resampler = MicrophoneResampler(inputRate: rate)
        }
        scratch.withUnsafeBufferPointer { buffer in
            let input = UnsafeBufferPointer(rebasing: buffer[0..<count])
            resampler?.process(input, start: start) { position, block in
                emit(block, captureTime(at: position))
            }
        }
    }

    /// The host time (seconds) a stream position was captured at, from the anchor at or before it.
    private func captureTime(at position: Double) -> Double {
        while let next = pendingAnchors.first, Double(next.index) <= position {
            anchor = next
            pendingAnchors.removeFirst()
        }
        guard let anchor, anchor.sampleRate > 0 else { return HostTime.now }
        return HostTime.seconds(anchor.hostTime) + (position - Double(anchor.index)) / anchor.sampleRate
    }

    // MARK: Helpers

    /// A block's loudness (RMS).
    static func rms<C: Collection>(_ samples: C) -> Float where C.Element == Float {
        guard !samples.isEmpty else { return 0 }
        let energy = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (energy / Float(samples.count)).squareRoot()
    }
}
