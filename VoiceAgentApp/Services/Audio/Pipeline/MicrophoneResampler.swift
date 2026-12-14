//
//  MicrophoneResampler.swift
//  VoiceAgentApp
//
//  The mic, from the hardware's rate down to DuplexTurn's 16 kHz, in 20 ms blocks.
//

import Foundation

// MARK: - MicrophoneResampler

/// Resamples the mic to 16 kHz by linear interpolation, continuously across input buffers, and cuts the result into
/// 20 ms blocks. A port of the web page's `Mic16k` audio worklet, so both clients send the server the same signal.
///
/// Positions are *stream* positions: the index of a sample in the whole capture since the conversation started
/// (fractional between samples). Each block reports the stream position of its first sample; the caller turns that
/// into a capture time with the `CaptureBuffer` anchors.
///
/// Decimating 48 → 16 kHz without a low-pass filter aliases a little above 8 kHz. The web client does the same and
/// the server is trained on what it sends, so this keeps parity rather than "improving" it.
nonisolated struct MicrophoneResampler {

    // MARK: Properties

    let inputRate: Double
    let blockSize: Int
    /// Input samples per output sample.
    private let step: Double
    /// The stream position of the next output sample; -∞ before the first input (so it starts at the first).
    private var position: Double = -.infinity
    /// The last sample of the previous input buffer (interpolation reaches back to it).
    private var previous: Float = 0
    /// The block being filled, and the stream position of its first sample.
    private var block: [Float]
    private var filled = 0
    private var blockStart: Double = 0

    // MARK: Init

    init(inputRate: Double, outputRate: Double = Wire.micSampleRate, blockSize: Int = Wire.micBlockSamples) {
        self.inputRate = inputRate
        self.blockSize = blockSize
        self.step = inputRate / outputRate
        self.block = [Float](repeating: 0, count: blockSize)
    }

    // MARK: Processing

    /// Feeds one buffer of input whose first sample is at stream position `start`. Calls `emit` with every block
    /// completed: the stream position of its first sample, and its samples (valid only during the call).
    mutating func process(_ input: UnsafeBufferPointer<Float>, start: Int,
                          emit: (_ position: Double, _ block: UnsafeBufferPointer<Float>) -> Void) {
        guard !input.isEmpty else { return }
        if position < Double(start - 1) { position = Double(start) }   // the first buffer, or a gap: start over here

        while true {
            let whole = position.rounded(.down)
            let index = Int(whole) - start                  // the input sample at or before the next output sample
            if index + 1 >= input.count { break }           // its successor comes with the next buffer
            let a = index < 0 ? previous : input[index]
            let fraction = Float(position - whole)
            if filled == 0 { blockStart = position }
            block[filled] = a + (input[index + 1] - a) * fraction
            filled += 1
            if filled == blockSize {
                block.withUnsafeBufferPointer { emit(blockStart, $0) }
                filled = 0
            }
            position += step
        }
        previous = input[input.count - 1]
    }
}
