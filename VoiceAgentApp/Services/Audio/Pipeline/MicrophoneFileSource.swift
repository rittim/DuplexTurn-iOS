//
//  MicrophoneFileSource.swift
//  VoiceAgentApp
//
//  A recording that stands in for the mic, so a whole conversation can be tested without anyone speaking.
//

import AVFAudio

// MARK: - MicrophoneFileSource

/// Plays a recording into the mic pipeline in place of the microphone, in real time (one 20 ms block per block the
/// mic delivers), so tests exercise everything else exactly as a conversation would: tags, barge-in, the second ear.
/// Silent until `begin()`, and after the recording ends.
///
/// Debug builds pass one with the `-DuplexTurnMicrophoneFile <path>` launch argument (see `DebugLaunchOptions`).
nonisolated struct MicrophoneFileSource {

    private let samples: [Float]
    private var position = 0
    private var started = false

    /// Loads the recording, converted to 16 kHz mono. `nil` if it can't be read.
    init?(url: URL) {
        guard let file = try? AVAudioFile(forReading: url),
              let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Wire.micSampleRate,
                                         channels: 1, interleaved: false),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                           frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: input)) != nil,
              let converter = AVAudioConverter(from: file.processingFormat, to: target)
        else { return nil }

        let ratio = target.sampleRate / file.processingFormat.sampleRate
        let capacity = AVAudioFrameCount(Double(input.frameLength) * ratio) + 1024
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        var fed = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }
        guard error == nil, let channel = output.floatChannelData?[0] else { return nil }
        samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }

    /// Starts the recording from the next block.
    mutating func begin() { started = true; position = 0 }

    /// Replaces a block of mic samples with the recording's next ones (silence before `begin()` and after the end).
    mutating func fill(_ block: inout [Float]) {
        for index in block.indices {
            if started, position < samples.count {
                block[index] = samples[position]
                position += 1
            } else {
                block[index] = 0
            }
        }
    }
}
