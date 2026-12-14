//
//  PlaybackLedger.swift
//  VoiceAgentApp
//
//  The bookkeeping around reply playback: what's queued, what played when, and what the user was hearing.
//

import Foundation
import Synchronization

// MARK: - PlaybackLedger

/// Keeps the books on reply playback, off the audio thread, for three jobs the web client does with its schedule:
///
/// 1. **Queuing.** Each chunk's place in its reply (`first`), and whether it needs a lead-in (the queue had run dry).
/// 2. **Tags.** The spans the audio thread reports (reply samples ↔ host time), so each mic block can say which
///    reply sample the user was hearing when it was captured.
/// 3. **Turn ends.** Whether reply audio is playing, and when a reply has played out (so the app can report
///    `played:<id>:<samples>`, which ends the agent's turn on the server).
///
/// Shared by the network thread (queuing, flushes) and the pipeline (spans, tags), under one small lock. The audio
/// thread never touches it.
nonisolated final class PlaybackLedger: Sendable {

    // MARK: Types

    /// Reply samples `first ..< first + count` played from host time `start` (seconds) to `end`.
    struct Span: Equatable, Sendable {
        var replyID: Int32
        var start: Double
        var end: Double
        var first: Int
    }

    /// How to queue a chunk.
    struct Placement: Equatable, Sendable {
        /// Its first sample's place in its reply.
        var first: Int
        /// Frames of silence before it.
        var leadIn: Int
        /// Reply audio starts playing with it (the first reply chunk queued since the queue was empty).
        var startsPlaying: Bool
    }

    /// What a playback event changed.
    struct Outcome: Equatable, Sendable {
        /// All reply audio has played (none left queued).
        var stoppedPlaying = false
        /// This reply played to its end with nothing queued behind it: report `played:<id>:<samples>`.
        var playedOut: Int32?
    }

    private struct State {
        var generation: UInt32 = 0
        /// Samples queued per reply, as the server counts them.
        var queued: [Int32: Int] = [:]
        /// The last reply queued: a mic block's id when nothing is playing.
        var lastReplyID: Int32 = 0
        /// Reply chunks queued and not yet played (backchannels aren't counted).
        var pendingChunks = 0
        /// Frames queued in all (lead-ins included), and the count at the last flush.
        var queuedFrames = 0
        var queuedAtFlush = 0
        /// What played when: the last couple of seconds.
        var spans: [Span] = []
    }

    // MARK: Properties

    /// How long spans are kept: tags look back by the I/O latency, well under this.
    static let spanMemory: Double = 2

    private let state = Mutex(State())

    // MARK: Connection

    /// A new connection: reply ids count from 1 again. The frame counts carry on, as a flush's do: the player's
    /// `framesRendered` never restarts (it outlives connections, and drops the last one's leftovers into the count),
    /// so starting them at 0 again would make the queue look dry, and put a lead-in before every chunk, for as long
    /// as less was queued than had played before. `withdrawn`: as for `flush`.
    func reset(generation: UInt32, withdrawn: Int = 0) {
        state.withLock { s in
            let queued = s.queuedFrames - withdrawn
            s = State(generation: generation, queuedFrames: queued, queuedAtFlush: queued)
        }
    }

    // MARK: Queuing (network thread)

    /// Places a chunk of `count` samples of reply `replyID`, queued in the current generation. `renderedFrames` is the
    /// player's count of frames consumed: when it has caught up with everything queued, the queue has run dry and the
    /// chunk gets a lead-in.
    func place(replyID: Int32, count: Int, leadIn: Int, renderedFrames: Int) -> Placement {
        state.withLock { s in
            let dry = renderedFrames >= s.queuedFrames || s.queuedFrames == s.queuedAtFlush
            let silence = dry ? leadIn : 0
            let first = s.queued[replyID, default: 0]
            s.queued[replyID] = first + count
            s.queuedFrames += silence + count
            var starts = false
            if replyID != Wire.backchannelID {
                s.lastReplyID = replyID
                starts = s.pendingChunks == 0
                s.pendingChunks += 1
            }
            return Placement(first: first, leadIn: silence, startsPlaying: starts)
        }
    }

    /// Everything queued is dropped (a barge-in, a new turn): forgets the spans. `withdrawn` frames of it never reached
    /// the player (they were waiting for room), so the player will never count them. Returns whether reply audio was
    /// playing (it stops now).
    func flush(to generation: UInt32, withdrawn: Int = 0) -> Bool {
        state.withLock { s in
            let wasPlaying = s.pendingChunks > 0
            s.generation = generation
            s.pendingChunks = 0
            s.queuedFrames -= withdrawn
            s.queuedAtFlush = s.queuedFrames
            s.spans.removeAll(keepingCapacity: true)
            return wasPlaying
        }
    }

    /// Frames queued in all so far, lead-ins included: less the player's `framesRendered`, what's still to play.
    var framesQueued: Int {
        state.withLock { $0.queuedFrames }
    }

    /// Samples queued so far of a reply: what a `played` report says was played.
    func queuedSamples(of replyID: Int32) -> Int {
        state.withLock { $0.queued[replyID, default: 0] }
    }

    /// Whether reply audio is queued or playing (backchannels aside).
    var isPlaying: Bool {
        state.withLock { $0.pendingChunks > 0 }
    }

    // MARK: Playback events (pipeline)

    /// Applies one event from the audio thread. Events from before the last flush are ignored.
    func apply(_ event: ReplyPlayer.Event) -> Outcome {
        state.withLock { s in
            guard event.generation == s.generation else { return Outcome() }
            switch event.kind {
            case .span:
                let start = HostTime.seconds(event.hostTime)
                let span = Span(replyID: event.replyID, start: start,
                                end: start + Double(event.count) / Wire.replySampleRate, first: Int(event.first))
                // One cycle continuing the last span (same reply, next samples, no gap) extends it.
                if var last = s.spans.last, last.replyID == span.replyID,
                   last.first + Int(((last.end - last.start) * Wire.replySampleRate).rounded()) == span.first,
                   abs(last.end - span.start) < 0.002 {
                    last.end = span.end
                    s.spans[s.spans.count - 1] = last
                } else {
                    s.spans.append(span)
                }
                if let oldest = s.spans.first, oldest.end < span.end - Self.spanMemory {
                    s.spans.removeAll { $0.end < span.end - Self.spanMemory }
                }
                return Outcome()

            case .ended:
                guard event.replyID != Wire.backchannelID, s.pendingChunks > 0 else { return Outcome() }
                s.pendingChunks -= 1
                return Outcome(stoppedPlaying: s.pendingChunks == 0,
                               playedOut: event.wasLast ? event.replyID : nil)
            }
        }
    }

    // MARK: Tags (pipeline)

    /// What the user was hearing at host time `seconds`: the reply sample playing then, or nothing.
    func tag(at seconds: Double) -> PlaybackTag {
        state.withLock { s in
            for span in s.spans.reversed() where span.start <= seconds && seconds < span.end {
                let sample = span.first + Int(((seconds - span.start) * Wire.replySampleRate).rounded(.down))
                return PlaybackTag(replyID: span.replyID, replySample: Int32(sample))
            }
            return .silence(after: s.lastReplyID)
        }
    }
}
