//
//  ConversationAudio.swift
//  VoiceAgentApp
//
//  The conversation's audio: the mic going up, the agent's voice coming down, on one engine and one clock.
//

import AVFAudio
import Foundation
import os
import Synchronization

// MARK: - ConversationAudio

/// Runs the conversation's audio, the way the web client does with its `AudioContext`:
///
/// ```text
///  mic ─▶ inputNode (voice processing) ─▶ sink ─▶ CaptureBuffer ─┐
///                                                                ├─ pipeline (every 10 ms): resample to 16 kHz,
///  speaker ◀─ outputNode ◀─ mixer ◀─ source ◀─ ReplyPlayer ◀─────┘  tag, send; playback events, `played` reports
///                                                    ▲
///                                     network thread: reply chunks, flushes
/// ```
///
/// One `AVAudioEngine` does both directions with **voice processing** on: the system's echo canceller uses the
/// reply as its reference, so the agent doesn't hear itself, and Control Center's Mic Mode (Voice Isolation) applies.
/// Because capture and playback share the engine's host clock, each mic block's tag says which reply sample the user
/// was hearing when it was captured, which the server needs for barge-in.
///
/// Threads: the engine is driven from `controlQueue`, the pipeline runs on `pipelineQueue`, and the network thread
/// calls `enqueue` and `stopPlayback` (in the order messages arrive). Each mutable property below is confined to the
/// queue its section names.
nonisolated final class ConversationAudio: @unchecked Sendable {

    // MARK: Types

    struct Configuration: Sendable {
        /// Echo cancellation, noise suppression and gain control (and Mic Mode). Off only for testing.
        var voiceProcessing = true
        /// Silence before a reply's first chunk (or one after the queue ran dry): a buffer against late chunks.
        var leadIn: TimeInterval = 0.25
        /// The microphone to use; `nil` lets the system choose.
        var preferredInputID: String?
        /// Start with the mic muted (`DuplexTurnClient` sets it from the user's last `setMuted`).
        var startsMuted = false
        /// Plays nothing while keeping time (tests that shouldn't make a sound).
        var mutesOutput = false
        /// A recording to send instead of the mic, from when `beginMicrophoneFile()` is called (tests).
        var microphoneFile: URL?
    }

    /// Where the audio reports to. Called on the pipeline queue.
    struct Handlers: Sendable {
        /// A 20 ms mic block, encoded and tagged, to send.
        var micFrame: @Sendable (Data) -> Void
        /// Reply audio started (`true`) or all of it has played (`false`).
        var playing: @Sendable (Bool) -> Void
        /// A reply has played to its end, with this many samples queued in all: report it.
        var playedOut: @Sendable (_ replyID: Int32, _ samples: Int) -> Void
        /// The audio stopped working mid-conversation (the mic went away, the engine couldn't restart).
        var failed: @Sendable (String) -> Void
        /// The user started talking while muted (voice processing hears it even then).
        var mutedSpeech: @Sendable () -> Void = {}
    }

    enum AudioError: LocalizedError {
        case noMicrophone
        case engine(any Error)

        var errorDescription: String? {
            switch self {
            case .noMicrophone: String(localized: "There's no microphone to listen with.")
            case .engine(let error): String(localized: "The audio couldn't start: \(error.localizedDescription)")
            }
        }
    }

    /// The meters, 0…1-ish RMS: the user's voice at the mic, the agent's as it plays.
    struct Levels: Sendable {
        var microphone: Float
        var output: Float
        static let silent = Levels(microphone: 0, output: 0)
    }

    // MARK: Components

    private let capture = CaptureBuffer()
    private let microphone: MicrophonePump                                 // used on the pipeline queue
    private let player = ReplyPlayer()
    private let ledger = PlaybackLedger()
    private let session = AudioSessionController()

    private let controlQueue = DispatchQueue(label: "duplexturn.audio.control", qos: .userInitiated)
    private let pipelineQueue = DispatchQueue(label: "duplexturn.audio.pipeline", qos: .userInteractive)

    /// How often the pipeline runs.
    private static let pipelineInterval: DispatchTimeInterval = .milliseconds(10)

    // MARK: State: control queue

    private var engine: AVAudioEngine?
    private var sink: AVAudioSinkNode?
    private var source: AVAudioSourceNode?
    private var configurationObserver: (any NSObjectProtocol)?

    // MARK: State: pipeline queue

    private var handlers: Handlers?
    private var timer: (any DispatchSourceTimer)?
    private var latency: Double = 0
    private var outputLatency: Double = 0
    private var reportedPlaying = false
    private var microphoneFile: MicrophoneFileSource?

    // MARK: State: shared

    /// Reply chunks that didn't fit in the player yet, in order. Also serialises the producers (network, pipeline).
    private let overflow = Mutex<[PendingChunk]>([])
    /// The lead-in in frames at 24 kHz.
    private let leadInFrames = Atomic<Int>(6_000)
    /// The mic's loudness (a `Float`'s bits).
    private let microphoneLevelBits = Atomic<UInt32>(0)
    /// Muted: the mic's blocks go up as silence (the stream keeps its timing; the server just hears nothing).
    private let microphoneMuted = Atomic<Bool>(false)

    private struct PendingChunk {
        var header: ReplyPlayer.Header
        var samples: [Float]
    }

    /// The frames the ledger counted for chunks still waiting for room (lead-ins included).
    private static func frames(of pending: [PendingChunk]) -> Int {
        pending.reduce(0) { $0 + Int($1.header.leadIn) + Int($1.header.count) }
    }

    // MARK: Lifecycle

    init() {
        microphone = MicrophonePump(capture: capture)
    }

    /// Starts the engine and the pipeline. Throws if the mic or the engine can't start.
    func start(_ configuration: Configuration, handlers: Handlers) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            controlQueue.async {
                do {
                    try self.startEngine(configuration, handlers: handlers)
                    continuation.resume()
                } catch {
                    self.stopEngine()
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Stops everything and releases the audio session. Safe to call more than once.
    func stop() {
        controlQueue.async { self.stopEngine() }
    }

    /// Switches microphones now (a route change follows, and the engine adapts to it).
    func setPreferredInput(id: String?) {
        controlQueue.async {
            do { try self.session.setPreferredInput(id: id) } catch {
                Log.audio.error("couldn't switch microphones: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Mutes or unmutes the mic, at once (after any start or route change in progress, so neither can undo it).
    /// Voice processing mutes at the source too, which also lets it notice the user talking while muted
    /// (`Handlers.mutedSpeech`).
    func setMuted(_ muted: Bool) {
        controlQueue.async {
            self.microphoneMuted.store(muted, ordering: .relaxed)
            guard let input = self.engine?.inputNode, input.isVoiceProcessingEnabled else { return }
            input.isVoiceProcessingInputMuted = muted
        }
    }

    /// Starts sending the test recording instead of the mic (debug builds; no-op without one).
    func beginMicrophoneFile() {
        pipelineQueue.async { self.microphoneFile?.begin() }
    }

    // MARK: Meters

    var levels: Levels {
        Levels(microphone: Float(bitPattern: microphoneLevelBits.load(ordering: .relaxed)), output: player.level)
    }

    // MARK: Playback (network thread)

    /// Queues one binary frame of reply audio from the server.
    func enqueue(_ frame: Data) {
        guard let chunk = Wire.replyChunk(from: frame) else { return }
        overflow.withLock { pending in
            let rendered = player.framesRendered
            let buffered = PlaybackDiagnostics.shared == nil ? 0 : ledger.framesQueued - rendered
            let placement = ledger.place(replyID: chunk.replyID, count: chunk.samples.count,
                                         leadIn: leadInFrames.load(ordering: .relaxed),
                                         renderedFrames: rendered)
            PlaybackDiagnostics.shared?.chunk(replyID: chunk.replyID, count: chunk.samples.count,
                                              first: placement.first, leadIn: placement.leadIn, buffered: buffered)
            let header = ReplyPlayer.Header(replyID: chunk.replyID, generation: player.currentGeneration,
                                            count: Int32(chunk.samples.count), leadIn: Int32(placement.leadIn),
                                            first: Int32(placement.first))
            if pending.isEmpty, chunk.samples.withUnsafeBufferPointer({ player.write(header, samples: $0) }) { return }
            pending.append(PendingChunk(header: header, samples: chunk.samples))   // a long backlog: later
        }
    }

    /// Stops the agent's voice at once: a barge-in, or a new turn (a reply never overlaps the last).
    func stopPlayback() {
        overflow.withLock { pending in
            let withdrawn = Self.frames(of: pending)
            pending.removeAll()
            _ = ledger.flush(to: player.flush(), withdrawn: withdrawn)
        }
    }

    // MARK: Engine (control queue)

    private func startEngine(_ configuration: Configuration, handlers: Handlers) throws {
        stopEngine()
        try session.activate(preferredInputID: configuration.preferredInputID,
                             voiceProcessing: configuration.voiceProcessing)

        let engine = AVAudioEngine()
        if configuration.voiceProcessing {
            do { try engine.inputNode.setVoiceProcessingEnabled(true) } catch {
                // The conversation still works without it, with more of the agent's echo for the server to ignore.
                Log.audio.error("voice processing unavailable: \(error.localizedDescription, privacy: .public)")
            }
        }
        let input = engine.inputNode
        if input.isVoiceProcessingEnabled {
            input.isVoiceProcessingInputMuted = configuration.startsMuted
            _ = input.setMutedSpeechActivityEventListener { [weak self] event in
                guard event == .started, let self else { return }
                pipelineQueue.async { self.handlers?.mutedSpeech() }
            }
        }
        microphoneMuted.store(configuration.startsMuted, ordering: .relaxed)
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else { throw AudioError.noMicrophone }

        let sink = AVAudioSinkNode(receiverBlock: capture.makeReceiverBlock())
        let source = AVAudioSourceNode(format: ReplyPlayer.format, renderBlock: player.makeRenderBlock())
        engine.attach(sink)
        engine.attach(source)
        engine.connect(input, to: sink, format: inputFormat)
        engine.connect(source, to: engine.mainMixerNode, format: ReplyPlayer.format)
        capture.prepare(sampleRate: inputFormat.sampleRate)

        // A new connection: nothing of the last one's playback, reply ids from 1 again.
        player.isMuted = configuration.mutesOutput
        overflow.withLock { pending in
            let withdrawn = Self.frames(of: pending)
            pending.removeAll()
            ledger.reset(generation: player.flush(), withdrawn: withdrawn)
        }
        leadInFrames.store(Int(configuration.leadIn * Wire.replySampleRate), ordering: .relaxed)

        let file = configuration.microphoneFile.flatMap(MicrophoneFileSource.init(url:))
        let latency = session.roundTripLatency, outputLatency = session.outputLatency
        pipelineQueue.sync { resetPipeline(handlers: handlers, latency: latency, outputLatency: outputLatency, file: file) }

        engine.prepare()
        do { try engine.start() } catch { throw AudioError.engine(error) }
        self.engine = engine; self.sink = sink; self.source = source

        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            controlQueue.async { self.engineConfigurationChanged() }
        }
        pipelineQueue.sync { startPipeline() }
        PlaybackDiagnostics.shared?.attach(
            .init(buffered: { [ledger, player] in ledger.framesQueued - player.framesRendered },
                  requested: { [player] in player.framesRequested }),
            leadIn: leadInFrames.load(ordering: .relaxed), mutesOutput: configuration.mutesOutput)

        Log.audio.info("""
            audio started: mic \(inputFormat.sampleRate, privacy: .public) Hz × \(inputFormat.channelCount, privacy: .public), \
            voice processing \(engine.inputNode.isVoiceProcessingEnabled, privacy: .public), \
            latency \(Int(latency * 1000), privacy: .public) ms
            """)
    }

    private func stopEngine() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        pipelineQueue.sync { stopPipeline() }
        if let engine {
            engine.stop()
            // Release the voice-processing I/O (and with it the mic) now, rather than whenever the engine is freed.
            if engine.inputNode.isVoiceProcessingEnabled { try? engine.inputNode.setVoiceProcessingEnabled(false) }
            session.deactivate()
            PlaybackDiagnostics.shared?.detach()
            Log.audio.info("audio stopped; mic samples dropped: \(self.capture.dropped, privacy: .public)")
        }
        engine = nil; sink = nil; source = nil
    }

    /// The route changed (a headset, AirPods, another mic picked): the engine has stopped. Reconnect the mic at its
    /// new format and start again.
    private func engineConfigurationChanged() {
        guard let engine, let sink, let source else { return }
        let inputFormat = engine.inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            pipelineQueue.sync { handlers?.failed(String(localized: "The microphone went away.")) }
            return
        }
        engine.stop()
        // Whatever the old format captured goes out first; the next anchor brings the new rate.
        pipelineQueue.sync {
            pump()
            microphone.reset()
            latency = session.roundTripLatency; outputLatency = session.outputLatency
        }
        engine.disconnectNodeInput(sink)
        capture.prepare(sampleRate: inputFormat.sampleRate)
        do {
            engine.connect(engine.inputNode, to: sink, format: inputFormat)
            engine.connect(source, to: engine.mainMixerNode, format: ReplyPlayer.format)
            engine.prepare()
            try engine.start()
            Log.audio.info("audio route changed: mic now \(inputFormat.sampleRate, privacy: .public) Hz")
        } catch {
            Log.audio.error("audio couldn't restart: \(error.localizedDescription, privacy: .public)")
            pipelineQueue.sync { handlers?.failed(String(localized: "The audio stopped: \(error.localizedDescription)")) }
        }
    }

    // MARK: Pipeline (pipeline queue)

    private func resetPipeline(handlers: Handlers, latency: Double, outputLatency: Double,
                               file: MicrophoneFileSource?) {
        self.handlers = handlers
        self.latency = latency
        self.outputLatency = outputLatency
        self.microphoneFile = file
        reportedPlaying = false
        microphone.drain()                                        // anything from before this conversation
        microphoneLevelBits.store(0, ordering: .relaxed)
    }

    private func startPipeline() {
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: pipelineQueue)
        timer.schedule(deadline: .now() + Self.pipelineInterval, repeating: Self.pipelineInterval,
                       leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.pump() }
        timer.resume()
        self.timer = timer
    }

    private func stopPipeline() {
        timer?.cancel()
        timer = nil
        if reportedPlaying { handlers?.playing(false) }
        handlers = nil
        microphoneFile = nil
        reportedPlaying = false
        microphoneLevelBits.store(0, ordering: .relaxed)
    }

    /// One pipeline cycle: playback events, then any reply backlog, then the mic.
    private func pump() {
        guard let handlers else { return }
        PlaybackDiagnostics.shared?.pumped()
        pumpPlayback(handlers)
        pumpOverflow()
        pumpMicrophone(handlers)
    }

    private func pumpPlayback(_ handlers: Handlers) {
        while let event = player.events.pop() {
            let outcome = ledger.apply(event)
            if let replyID = outcome.playedOut {
                // Once the last of it has actually left the speaker, report it (that ends the agent's turn).
                pipelineQueue.asyncAfter(deadline: .now() + outputLatency) { [weak self] in
                    guard let self, let handlers = self.handlers else { return }
                    handlers.playedOut(replyID, ledger.queuedSamples(of: replyID))
                }
            }
        }
        // Reported as a level, not as edges: the network thread's queuing and this thread's events can't reorder it.
        let playing = ledger.isPlaying
        if playing != reportedPlaying {
            reportedPlaying = playing
            handlers.playing(playing)
        }
    }

    private func pumpOverflow() {
        overflow.withLock { pending in
            while let next = pending.first {
                guard next.samples.withUnsafeBufferPointer({ player.write(next.header, samples: $0) }) else { break }
                pending.removeFirst()
            }
        }
    }

    private func pumpMicrophone(_ handlers: Handlers) {
        microphone.pull { block, time in
            let tag = ledger.tag(at: time - latency)
            var level: Float = 0
            let frame: Data
            if microphoneMuted.load(ordering: .relaxed) {       // muted: silence, on time
                frame = [Float](repeating: 0, count: block.count).withUnsafeBufferPointer {
                    Wire.micFrame(tag: tag, samples: $0)
                }
            } else if var file = microphoneFile {               // tests: a recording instead of the mic
                var samples = Array(block)
                file.fill(&samples)
                microphoneFile = file
                frame = samples.withUnsafeBufferPointer { Wire.micFrame(tag: tag, samples: $0) }
                level = MicrophonePump.rms(samples)
            } else {
                frame = Wire.micFrame(tag: tag, samples: block)
                level = MicrophonePump.rms(block)
            }
            microphoneLevelBits.store(level.bitPattern, ordering: .relaxed)
            handlers.micFrame(frame)
        }
    }
}
