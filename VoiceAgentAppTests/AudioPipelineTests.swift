//
//  AudioPipelineTests.swift
//  VoiceAgentAppTests
//
//  The real-time pieces, driven by hand: the rings, the resampler, the reply player and its ledger.
//

import Darwin
import Foundation
import Testing
@testable import VoiceAgentApp

// MARK: - SPSCRing

@Suite("Lock-free ring")
struct SPSCRingTests {

    @Test("Writes and reads wrap around the end of the storage")
    func wraps() {
        let ring = SPSCRing<Int>(minimumCapacity: 5, filler: 0)
        #expect(ring.capacity == 8)
        var out = [Int](repeating: 0, count: 8)
        for round in 0..<5 {
            let input = Array(round * 6..<(round * 6 + 6))
            #expect(input.withUnsafeBufferPointer { ring.write($0) } == 6)
            #expect(out.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: 8) } == 6)
            #expect(Array(out.prefix(6)) == input)
        }
    }

    @Test("A full ring takes no more; skip and pop consume")
    func full() {
        let ring = SPSCRing<Int>(minimumCapacity: 4, filler: 0)
        #expect(Array(0..<6).withUnsafeBufferPointer { ring.write($0) } == 4)
        #expect(!ring.push(9))
        #expect(ring.skip(2) == 2)
        #expect(ring.pop() == 2)
        #expect(ring.totalRead == 3)
        #expect(ring.availableToRead == 1)
    }
}

// MARK: - Resampler

@Suite("Mic resampler")
struct MicrophoneResamplerTests {

    @Test("48 kHz becomes 20 ms blocks at 16 kHz, continuously across buffers")
    func decimates() {
        var resampler = MicrophoneResampler(inputRate: 48_000)
        var blocks: [(Double, [Float])] = []
        // A ramp, fed in uneven buffers: every output sample is the input at 3× its index.
        let input = (0..<9_600).map(Float.init)
        var start = 0
        for size in [441, 480, 1_000, 7_679] {
            let slice = Array(input[start..<start + size])
            slice.withUnsafeBufferPointer { buffer in
                resampler.process(buffer, start: start) { position, block in blocks.append((position, Array(block))) }
            }
            start += size
        }
        #expect(blocks.count == 10)                           // 200 ms of input at 16 kHz
        #expect(blocks[0].0 == 0)
        #expect(blocks[1].0 == 960)
        #expect(blocks.allSatisfy { $0.1.count == 320 })
        for (position, block) in blocks {
            for (index, sample) in block.enumerated() { #expect(sample == Float(position) + Float(index * 3)) }
        }
    }

    @Test("Fractional steps interpolate between neighbours (44.1 kHz)")
    func interpolates() {
        var resampler = MicrophoneResampler(inputRate: 44_100, blockSize: 4)
        var out: [Float] = []
        let ramp = (0..<64).map(Float.init)
        ramp.withUnsafeBufferPointer { buffer in resampler.process(buffer, start: 0) { _, block in out += block } }
        let step = 44_100.0 / 16_000.0
        for (index, sample) in out.enumerated() { #expect(abs(Double(sample) - Double(index) * step) < 1e-3) }
    }

    @Test("A gap in the stream starts over at the new position")
    func gap() {
        var resampler = MicrophoneResampler(inputRate: 16_000, blockSize: 2)
        var positions: [Double] = []
        let ones = [Float](repeating: 1, count: 5)
        ones.withUnsafeBufferPointer { buffer in
            resampler.process(buffer, start: 0) { position, _ in positions.append(position) }
            resampler.process(buffer, start: 100) { position, _ in positions.append(position) }
        }
        #expect(positions == [0, 2, 100, 102])
    }
}

// MARK: - Playback

@Suite("Reply playback and tags")
struct ReplyPlaybackTests {

    /// A player and its ledger, wired as `ConversationAudio` wires them.
    private final class Rig {
        let player = ReplyPlayer()
        let ledger = PlaybackLedger()
        let leadIn: Int
        /// Host ticks per second, and the host time the next render starts at.
        let ticksPerSecond: Double
        var hostTime: UInt64 = 1_000_000_000

        init(leadIn: Int = 0) {
            self.leadIn = leadIn
            var timebase = mach_timebase_info_data_t()
            mach_timebase_info(&timebase)
            ticksPerSecond = 1e9 * Double(timebase.denom) / Double(timebase.numer)
            ledger.reset(generation: player.flush())
        }

        @discardableResult
        func queue(_ replyID: Int32, count: Int, value: Float = 0.5) -> PlaybackLedger.Placement {
            let placement = ledger.place(replyID: replyID, count: count, leadIn: leadIn,
                                         renderedFrames: player.framesRendered)
            let header = ReplyPlayer.Header(replyID: replyID, generation: player.currentGeneration,
                                            count: Int32(count), leadIn: Int32(placement.leadIn),
                                            first: Int32(placement.first))
            let samples = [Float](repeating: value, count: count)
            let written = samples.withUnsafeBufferPointer { player.write(header, samples: $0) }
            #expect(written)
            return placement
        }

        func flush() { _ = ledger.flush(to: player.flush()) }

        /// Renders `frames`, applies the events, and returns the audio and the outcomes.
        func render(_ frames: Int) -> (audio: [Float], outcomes: [PlaybackLedger.Outcome]) {
            var audio = [Float](repeating: 9, count: frames)
            _ = audio.withUnsafeMutableBufferPointer { player.render(into: $0.baseAddress!, frames: frames,
                                                                     hostTime: hostTime) }
            hostTime += UInt64(Double(frames) / Wire.replySampleRate * ticksPerSecond)
            var outcomes: [PlaybackLedger.Outcome] = []
            while let event = player.events.pop() { outcomes.append(ledger.apply(event)) }
            return (audio, outcomes)
        }

        func seconds(_ ticks: UInt64) -> Double { Double(ticks) / ticksPerSecond }
    }

    @Test("Chunks play back to back; each knows its place in the reply")
    func backToBack() {
        let rig = Rig()
        #expect(rig.queue(1, count: 240).startsPlaying)
        #expect(rig.queue(1, count: 240).first == 240)
        #expect(rig.ledger.isPlaying)

        let (audio, outcomes) = rig.render(600)
        #expect(audio[0..<480].allSatisfy { $0 == 0.5 })
        #expect(audio[480...].allSatisfy { $0 == 0 })         // ran dry: silence
        #expect(outcomes.last?.playedOut == 1)                // nothing behind it: report it
        #expect(outcomes.last?.stoppedPlaying == true)
        #expect(!rig.ledger.isPlaying)
        #expect(rig.ledger.queuedSamples(of: 1) == 480)
    }

    @Test("A mic block's tag is the reply sample playing when it was captured")
    func tags() {
        let rig = Rig()
        let start = rig.seconds(rig.hostTime)
        rig.queue(3, count: 2_400)                            // 100 ms
        _ = rig.render(2_400)
        #expect(rig.ledger.tag(at: start + 0.050_000_1) == PlaybackTag(replyID: 3, replySample: 1_200))
        #expect(rig.ledger.tag(at: start + 0.099_000_1).replySample == 2_376)
        #expect(rig.ledger.tag(at: start + 0.2) == .silence(after: 3))
    }

    @Test("A dry queue gets the lead-in; a busy one doesn't")
    func leadIn() {
        let rig = Rig(leadIn: 100)
        #expect(rig.queue(1, count: 50).leadIn == 100)
        #expect(rig.queue(1, count: 50).leadIn == 0)          // queued behind the first
        let (audio, _) = rig.render(200)
        #expect(audio[0..<100].allSatisfy { $0 == 0 })
        #expect(audio[100..<200].allSatisfy { $0 == 0.5 })
        #expect(rig.queue(1, count: 50).leadIn == 100)        // ran dry again
    }

    @Test("A new conversation on the same player gets the lead-in only when its queue is dry")
    func leadInAfterReconnect() {
        let rig = Rig(leadIn: 100)
        rig.queue(1, count: 1_000)                            // the last conversation's reply, played out
        _ = rig.render(1_100)
        rig.queue(2, count: 500)                              // and one cut off unplayed as it ended
        rig.ledger.reset(generation: rig.player.flush())      // a new conversation (the player lives on)
        #expect(rig.queue(1, count: 50).leadIn == 100)        // its first chunk: dry
        #expect(rig.queue(1, count: 50).leadIn == 0)          // queued behind it: no silence between them
        let (audio, _) = rig.render(300)                      // the old reply is dropped, unplayed
        #expect(audio[0..<100].allSatisfy { $0 == 0 })
        #expect(audio[100..<200].allSatisfy { $0 == 0.5 })
        #expect(rig.queue(1, count: 50).leadIn == 100)        // ran dry again
    }

    @Test("Chunks dropped before reaching the player don't hide a dry queue later")
    func leadInAfterWithdrawnChunks() {
        let ledger = PlaybackLedger()
        ledger.reset(generation: 1)
        #expect(ledger.place(replyID: 1, count: 100, leadIn: 100, renderedFrames: 0).leadIn == 100)
        _ = ledger.place(replyID: 1, count: 100, leadIn: 100, renderedFrames: 0)   // waits for room in the player…
        _ = ledger.flush(to: 2, withdrawn: 100)                                    // …and is dropped there
        // The player played the first chunk (200 frames with its lead-in), then the next reply's.
        #expect(ledger.place(replyID: 2, count: 50, leadIn: 100, renderedFrames: 200).leadIn == 100)
        #expect(ledger.place(replyID: 2, count: 50, leadIn: 100, renderedFrames: 350).leadIn == 100)   // ran dry
    }

    @Test("A flush stops playback at once, and the next reply is untouched")
    func flush() {
        let rig = Rig()
        rig.queue(1, count: 1_000, value: 0.25)
        _ = rig.render(100)
        rig.flush()                                           // a barge, or a new turn
        #expect(!rig.ledger.isPlaying)
        rig.queue(2, count: 100, value: 0.75)                 // the new reply's first chunk, right behind it
        let (audio, outcomes) = rig.render(150)
        #expect(audio[0..<100].allSatisfy { $0 == 0.75 })     // none of reply 1's remainder plays
        #expect(audio[100...].allSatisfy { $0 == 0 })
        #expect(outcomes.compactMap(\.playedOut) == [2])
    }

    @Test("Backchannels play but are never tagged or counted as the reply")
    func backchannel() {
        let rig = Rig()
        #expect(!rig.queue(Wire.backchannelID, count: 100).startsPlaying)
        #expect(!rig.ledger.isPlaying)
        let start = rig.seconds(rig.hostTime)
        let (audio, outcomes) = rig.render(100)
        #expect(audio.allSatisfy { $0 == 0.5 })
        #expect(outcomes.allSatisfy { $0.playedOut == nil })
        #expect(rig.ledger.tag(at: start + 0.001).replySample == -1)
    }

    @Test("Muted playback keeps time but makes no sound")
    func muted() {
        let rig = Rig()
        rig.player.isMuted = true
        rig.queue(1, count: 100)
        let (audio, outcomes) = rig.render(100)
        #expect(audio.allSatisfy { $0 == 0 })
        #expect(outcomes.last?.playedOut == 1)
    }
}
