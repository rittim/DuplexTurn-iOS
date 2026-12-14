//
//  WireFormat.swift
//  VoiceAgentApp
//
//  The binary half of DuplexTurn's WebSocket protocol: mic blocks up, reply audio down.
//

import Foundation

// MARK: - Wire

/// DuplexTurn-iOS binary audio frames, as `server/voice_assistant_server.py` expects them. Everything is little-endian.
///
/// ```text
/// mic block, app → server     [int32 reply id][int32 reply sample, -1: none][int16 × 320 at 16 kHz]
/// reply audio, server → app   [int32 reply id, 0: a backchannel][int16 × n at 24 kHz]
/// ```
///
/// Each mic block carries a *tag*: which reply sample the user was hearing when the block was captured. That is how
/// the server builds its "second ear" (the agent's own voice, aligned with the mic) and tells a barge-in from the agent's
/// echo, so the tag has to come from the same clock that plays the reply. See `PlaybackLedger`.
nonisolated enum Wire {

    // MARK: Formats

    /// The mic goes up at 16 kHz…
    static let micSampleRate: Double = 16_000
    /// …in blocks of 20 ms.
    static let micBlockSamples = 320
    /// Replies (and backchannels) come down at 24 kHz.
    static let replySampleRate: Double = 24_000
    /// Reply id 0 is a backchannel ("mm-hm"): played, but never tagged.
    static let backchannelID: Int32 = 0

    /// The header in front of every mic block: reply id, reply sample.
    static let micHeaderBytes = 8
    /// The header in front of every reply chunk: its reply id.
    static let replyHeaderBytes = 4

    // MARK: Mic blocks

    /// Encodes one mic block. Samples are floats in -1…1, converted to int16 the way the web client does
    /// (`round(x * 32767)`, clamped).
    static func micFrame(tag: PlaybackTag, samples: UnsafeBufferPointer<Float>) -> Data {
        var data = Data(count: micHeaderBytes + 2 * samples.count)
        data.withUnsafeMutableBytes { raw in
            raw.storeBytes(of: tag.replyID.littleEndian, toByteOffset: 0, as: Int32.self)
            raw.storeBytes(of: tag.replySample.littleEndian, toByteOffset: 4, as: Int32.self)
            for (index, sample) in samples.enumerated() {
                let scaled = (sample * 32767).rounded()
                let clamped = Int16(max(-32768, min(32767, scaled)))
                raw.storeBytes(of: clamped.littleEndian, toByteOffset: micHeaderBytes + 2 * index, as: Int16.self)
            }
        }
        return data
    }

    // MARK: Reply audio

    /// One chunk of reply audio, decoded to floats.
    struct ReplyChunk: Sendable, Equatable {
        /// The reply it belongs to: replies count up from 1 per connection; 0 is a backchannel.
        let replyID: Int32
        /// Its samples at 24 kHz, in -1…1.
        let samples: [Float]

        var isBackchannel: Bool { replyID == Wire.backchannelID }
    }

    /// Decodes a reply chunk, or `nil` if the frame is too short or has half a sample.
    static func replyChunk(from data: Data) -> ReplyChunk? {
        guard data.count >= replyHeaderBytes, (data.count - replyHeaderBytes) % 2 == 0 else { return nil }
        return data.withUnsafeBytes { raw -> ReplyChunk in
            let id = Int32(littleEndian: raw.loadUnaligned(fromByteOffset: 0, as: Int32.self))
            let count = (raw.count - replyHeaderBytes) / 2
            let samples = [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
                for index in 0..<count {
                    let value = Int16(littleEndian: raw.loadUnaligned(fromByteOffset: replyHeaderBytes + 2 * index,
                                                                      as: Int16.self))
                    buffer[index] = Float(value) / 32768
                }
                initialized = count
            }
            return ReplyChunk(replyID: id, samples: samples)
        }
    }
}

// MARK: - PlaybackTag

/// What the user was hearing at one moment: a reply and one of its samples (at 24 kHz), or nothing.
nonisolated struct PlaybackTag: Hashable, Sendable {
    /// The reply playing, or the last one queued when nothing is.
    let replyID: Int32
    /// Its sample the user heard, or -1 when no reply audio was playing.
    let replySample: Int32

    /// Nothing of a reply playing (yet): the id is the last reply queued, as the web client tags it.
    static func silence(after replyID: Int32) -> PlaybackTag {
        PlaybackTag(replyID: replyID, replySample: -1)
    }
}
