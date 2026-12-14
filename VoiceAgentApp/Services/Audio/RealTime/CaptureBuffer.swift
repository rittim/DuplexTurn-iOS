//
//  CaptureBuffer.swift
//  VoiceAgentApp
//
//  The microphone's real-time side: what the audio thread does with each block of input.
//

import AVFAudio
import Darwin
import Synchronization

// MARK: - CaptureBuffer

/// Takes the microphone's input on the audio thread and hands it, with its timing, to the mic pipeline.
///
/// Each I/O cycle (~10 ms) delivers a block of samples at the hardware rate and the host time it was captured. The
/// receiver copies the first channel into `samples` and notes an *anchor* (stream position ↔ host time) in
/// `anchors`; the pipeline later resamples to 16 kHz and uses the anchors to time-stamp every 20 ms block it sends.
/// Nothing here allocates or locks.
nonisolated final class CaptureBuffer: @unchecked Sendable {

    // MARK: Types

    /// A stream position and when it was captured.
    struct Anchor: BitwiseCopyable {
        /// The position (in `samples`' stream) of the block's first sample.
        var index: Int
        /// When that sample was captured: a host time (`mach_absolute_time` ticks).
        var hostTime: UInt64
        /// The input's sample rate.
        var sampleRate: Double
    }

    // MARK: Rings

    /// The mic's samples, first channel only, at the hardware rate: ~2.7 s at 48 kHz.
    let samples = SPSCRing<Float>(minimumCapacity: 1 << 17, filler: 0)
    /// One anchor per I/O cycle.
    let anchors = SPSCRing<Anchor>(minimumCapacity: 1024, filler: Anchor(index: 0, hostTime: 0, sampleRate: 0))

    // MARK: Real-time state

    /// The input's sample rate (a `Double`'s bits), set before the engine starts.
    private let sampleRateBits = Atomic<UInt64>(0)
    /// Samples dropped because the pipeline fell behind (diagnostics only).
    private let droppedSamples = Atomic<Int>(0)
    /// De-interleaving scratch, for the rare input that arrives interleaved. Allocated once.
    private let scratch: UnsafeMutablePointer<Float>
    private let scratchCapacity = 16_384

    // MARK: Init

    init() {
        scratch = .allocate(capacity: scratchCapacity)
        scratch.initialize(repeating: 0, count: scratchCapacity)
    }

    deinit {
        scratch.deinitialize(count: scratchCapacity)
        scratch.deallocate()
    }

    // MARK: Control (not real-time)

    /// Sets the input's sample rate. Call with the engine stopped.
    func prepare(sampleRate: Double) {
        sampleRateBits.store(sampleRate.bitPattern, ordering: .releasing)
    }

    /// How many samples were dropped since the conversation started.
    var dropped: Int { droppedSamples.load(ordering: .relaxed) }

    // MARK: Real-time

    /// The sink node's receiver: runs on the audio thread once per I/O cycle.
    func makeReceiverBlock() -> AVAudioSinkNodeReceiverBlock {
        { [self] timestamp, frameCount, bufferList in
            receive(timestamp: timestamp, frameCount: Int(frameCount), bufferList: bufferList)
            return noErr
        }
    }

    private func receive(timestamp: UnsafePointer<AudioTimeStamp>, frameCount: Int,
                         bufferList: UnsafePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: bufferList))
        guard frameCount > 0, let first = buffers.first, let data = first.mData else { return }

        let hostTime = timestamp.pointee.mFlags.contains(.hostTimeValid)
            ? timestamp.pointee.mHostTime : mach_absolute_time()
        let sampleRate = Double(bitPattern: sampleRateBits.load(ordering: .acquiring))
        anchors.push(Anchor(index: samples.totalWritten, hostTime: hostTime, sampleRate: sampleRate))

        let input = data.assumingMemoryBound(to: Float.self)
        let channels = Int(max(1, first.mNumberChannels))
        let written: Int
        if channels == 1 {
            written = samples.write(UnsafeBufferPointer(start: input, count: frameCount))
        } else {                                    // interleaved: keep the first channel
            let count = min(frameCount, scratchCapacity)
            for frame in 0..<count { scratch[frame] = input[frame * channels] }
            written = samples.write(UnsafeBufferPointer(start: scratch, count: count))
        }
        if written < frameCount { droppedSamples.add(frameCount - written, ordering: .relaxed) }
    }
}
