//
//  DuplexTurnClient.swift
//  VoiceAgentApp
//
//  A conversation with DuplexTurn: the native counterpart of the web page's `DuplexTurnClient` (web/lib/DuplexTurn/client.ts).
//

import AVFAudio
import Foundation
import Synchronization

// MARK: - DuplexTurnClient

/// Runs conversations with DuplexTurn's server: the audio (`ConversationAudio`), the WebSocket (`DuplexTurnSocket`), and the
/// protocol between them, exactly as the web client does it:
///
/// - the mic goes up in 20 ms blocks at 16 kHz, each tagged with the reply sample the user was hearing;
/// - the agent's audio is played here, on the same clock as the mic, and `played:<id>:<samples>` is reported once a
///   reply has played out (that ends the agent's turn);
/// - `endpoint` and `barge` stop playback at once (a new reply never overlaps the last; a barge cuts it off);
/// - the picked voice and wake mode are sent at every start, since the server's defaults may differ.
///
/// Messages are handled on the socket's queue in arrival order, then forwarded to `events`.
nonisolated final class DuplexTurnClient: ConversationClient, @unchecked Sendable {

    // MARK: Events

    let events: AsyncStream<ClientEvent>
    private let continuation: AsyncStream<ClientEvent>.Continuation

    // MARK: Components

    private let audio = ConversationAudio()
    private let state = Mutex(State())
    private var interruptionObserver: (any NSObjectProtocol)?
    private var resetObserver: (any NSObjectProtocol)?

    private struct State {
        /// Moves on at every start and stop: callbacks from an older connection are ignored.
        var connection = 0
        var socket: DuplexTurnSocket?
        var isOpen = false
        /// Why the server is about to close the connection, from its last message.
        var closeReason = ""
        /// The voice to use, and the one already sent on this connection.
        var voice: String?
        var sentVoice: String?
        /// Wake mode to use; `nil` keeps the server's.
        var wake: Bool?
        /// The mic muted, as the user last set it.
        var muted = false
    }

    // MARK: Init

    init() {
        (events, continuation) = AsyncStream.makeStream(of: ClientEvent.self, bufferingPolicy: .unbounded)
        let center = NotificationCenter.default
        // The system took the audio away (a call, another app): the conversation can't go on without it.
        interruptionObserver = center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                                  queue: nil) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard rawType == AVAudioSession.InterruptionType.began.rawValue else { return }
            self?.end(String(localized: "The conversation stopped for another app's audio (a call?)."))
        }
        resetObserver = center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil,
                                           queue: nil) { [weak self] _ in
            self?.end(String(localized: "The phone's audio restarted. Start again to reconnect."))
        }
    }

    deinit {
        [interruptionObserver, resetObserver].compactMap { $0 }.forEach(NotificationCenter.default.removeObserver)
        continuation.finish()
    }

    // MARK: ConversationClient

    func start(_ request: ConversationRequest) async {
        guard await AudioSessionController.requestMicrophoneAccess() else {
            emit(.closed(reason: String(localized: "The mic is blocked: allow Nova in Settings › Privacy › Microphone.")))
            return
        }
        let connection = state.withLock { s in
            s.connection += 1
            s.voice = request.voice ?? s.voice
            s.wake = request.wake
            s.isOpen = false; s.closeReason = ""; s.sentVoice = nil
            return s.connection
        }

        do {
            var configuration = request.audio
            configuration.startsMuted = state.withLock { $0.muted }   // muted before Start: from the first block
            try await audio.start(configuration, handlers: audioHandlers(for: connection))
            audio.setMuted(state.withLock { $0.muted })               // a mute tapped while the audio started
        } catch {
            guard isCurrent(connection) else { return }
            state.withLock { $0.connection += 1 }
            emit(.closed(reason: error.localizedDescription))
            return
        }

        let socket = DuplexTurnSocket(url: request.endpoint.webSocketURL) { [weak self] event in
            self?.handle(event, connection: connection)
        }
        let current = state.withLock { s in
            guard s.connection == connection else { return false }      // stopped while the audio started
            s.socket = socket
            return true
        }
        guard current else { audio.stop(); return }
        socket.connect()
    }

    func stop() {
        let socket = state.withLock { s in
            s.connection += 1
            defer { s.socket = nil; s.isOpen = false }
            return s.socket
        }
        socket?.close()
        audio.stop()
        emit(.closed(reason: ""))
    }

    func setVoice(_ voice: String) {
        let send = state.withLock { s -> Bool in
            s.voice = voice
            guard s.isOpen, s.sentVoice != voice else { return false }
            s.sentVoice = voice
            return true
        }
        if send { self.send("voice:\(voice)") }
    }

    func setWake(_ on: Bool) {
        state.withLock { $0.wake = on }
        send(on ? "wake:on" : "wake:off")
    }

    func setThreshold(_ name: String, value: String) {
        send("set:\(name):\(value)")
    }

    func setPreferredInput(id: String?) {
        audio.setPreferredInput(id: id)
    }

    func setMuted(_ muted: Bool) {
        state.withLock { $0.muted = muted }
        audio.setMuted(muted)
    }

    var levels: ConversationAudio.Levels { audio.levels }

    // MARK: Socket events (socket queue, in order)

    private func handle(_ event: DuplexTurnSocket.Event, connection: Int) {
        guard isCurrent(connection) else { return }
        switch event {
        case .opened:
            state.withLock { $0.isOpen = true }
            emit(.opened)

        case .binary(let frame):
            audio.enqueue(frame)

        case .text(let text):
            guard let message = ServerMessage.decode(text) else { return }
            handle(message)

        case .closed(_, let error):
            let reason = state.withLock { s -> String in
                defer { s.closeReason = "" }
                if !s.closeReason.isEmpty { return s.closeReason }
                if s.isOpen { return String(localized: "The connection closed.") }
                return error.map { String(localized: "Can't reach Nova (\($0)).") } ?? String(localized: "Can't reach Nova.")
            }
            end(reason, connection: connection)
        }
    }

    private func handle(_ message: ServerMessage) {
        let now = ProcessInfo.processInfo.systemUptime
        PlaybackDiagnostics.shared?.message(message)
        switch message {
        case .busy:
            setCloseReason(String(localized: "Nova is busy: someone else is talking. Try again shortly."))
        case .error(let code):
            setCloseReason(code == "audio_too_fast"
                ? String(localized: "The mic audio came in faster than real time, so Nova closed the connection.")
                : String(localized: "Nova went away. Start again to reconnect."))      // e.g. TTS restarted
        case .sessionEnd(let reason):
            setCloseReason(reason == "time_limit"
                ? String(localized: "Time's up. Start again.") : String(localized: "The conversation ended."))
        case .endpoint, .barge:
            audio.stopPlayback()                 // before anything after it: the next frame may be the new reply's
        default:
            break
        }
        emit(.message(message, at: now))

        // The picked voice and wake mode, sent at every start: the server's defaults may be others.
        if case .ready(let info) = message {
            let (voice, wake) = state.withLock { ($0.voice, $0.wake) }
            if let voice, info.voices.contains(voice) { setVoice(voice) }
            if let wake, wake != (info.wake?.on ?? false) { send(wake ? "wake:on" : "wake:off") }
            audio.beginMicrophoneFile()          // tests only: a recording speaks once the conversation is ready
        }
    }

    // MARK: Audio events (pipeline queue)

    private func audioHandlers(for connection: Int) -> ConversationAudio.Handlers {
        ConversationAudio.Handlers(
            micFrame: { [weak self] frame in
                guard let self, let socket = openSocket(connection) else { return }
                socket.send(frame)
            },
            playing: { [weak self] on in
                guard let self, isCurrent(connection) else { return }
                emit(.playing(on, at: ProcessInfo.processInfo.systemUptime))
            },
            playedOut: { [weak self] replyID, samples in
                guard let self, let socket = openSocket(connection) else { return }
                socket.send("played:\(replyID):\(samples)")
            },
            failed: { [weak self] reason in
                self?.end(reason, connection: connection)
            },
            mutedSpeech: { [weak self] in
                guard let self, isCurrent(connection) else { return }
                emit(.mutedSpeech)
            }
        )
    }

    // MARK: Helpers

    private func isCurrent(_ connection: Int) -> Bool {
        state.withLock { $0.connection == connection }
    }

    private func openSocket(_ connection: Int) -> DuplexTurnSocket? {
        state.withLock { s in s.connection == connection && s.isOpen ? s.socket : nil }
    }

    private func send(_ text: String) {
        let socket = state.withLock { $0.isOpen ? $0.socket : nil }
        socket?.send(text)
    }

    private func setCloseReason(_ reason: String) {
        state.withLock { $0.closeReason = reason }
    }

    /// Ends the current conversation (or the given one, if it's still current) with a reason for the user.
    private func end(_ reason: String, connection: Int? = nil) {
        let (ended, socket) = state.withLock { s -> (Bool, DuplexTurnSocket?) in
            if let connection, connection != s.connection { return (false, nil) }   // an older conversation's
            if connection == nil, s.socket == nil { return (false, nil) }           // nothing running
            let socket = s.socket
            s.connection += 1; s.socket = nil; s.isOpen = false
            return (true, socket)
        }
        guard ended else { return }
        socket?.close()
        audio.stop()
        emit(.closed(reason: reason))
    }

    private func emit(_ event: ClientEvent) {
        continuation.yield(event)
    }
}
