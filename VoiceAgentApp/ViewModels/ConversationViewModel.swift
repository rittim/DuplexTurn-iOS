//
//  ConversationViewModel.swift
//  VoiceAgentApp
//
//  The voice screen's state and intents.
//

import Foundation
import Observation

// MARK: - ConversationViewModel

/// Everything the voice screen shows, and everything it can do.
///
/// Events from the client go through the same reducers as on the web page (`ConversationState`, `TuningState`). The
/// phase is re-derived ten times a second while connected (its timers: "Thinking" turns into "Looking it up" after
/// the voice has been quiet for a moment, a barge-in's "Go ahead" fades).
///
/// **Rendering cost.** the server sends a `state` message every 80 ms hop, and while the agent has the floor each one
/// moves a timestamp that only the phase reads. So the full state lives unobserved (`state`), and the observed copy
/// (`conversation`) is replaced only when something visible changed: the screen re-renders when there's something
/// new to show, not 12 times a second.
@Observable
final class ConversationViewModel {

    // MARK: State

    /// What the screen shows: the conversation, minus the timestamps only the phase reads (see above).
    private(set) var conversation = ConversationState()
    private(set) var tuning = TuningState()
    private(set) var phase: ConversationPhase = .off
    /// The voices, from `/voices` before a conversation and from `ready` during one.
    private(set) var catalog = VoiceCatalog.empty
    /// The voice in use (and so the character), once there's a list to pick from.
    private(set) var voice = ""
    private(set) var inputs: [AudioInput] = []
    private(set) var currentInput: AudioInput?
    private(set) var microphoneMode = MicrophoneMode.standard
    /// Why the voice list couldn't be loaded, if it couldn't.
    private(set) var catalogError: String?
    /// The mic is muted: the agent hears silence. Settable before a conversation (it starts muted) and kept until
    /// the user unmutes, across conversations.
    private(set) var isMuted = false
    /// The user is talking while muted (shown for a few seconds).
    private(set) var isTalkingWhileMuted = false
    /// Moves on with every barge-in (for haptics).
    private(set) var bargeCount = 0

    // MARK: Presentation

    var isTranscriptPresented = false

    // MARK: Dependencies

    let settings: AppSettings
    @ObservationIgnored private var state = ConversationState()
    @ObservationIgnored private let client: any ConversationClient
    @ObservationIgnored private let catalogLoader: any VoiceCatalogLoading
    @ObservationIgnored private let audioSession: AudioSessionController
    @ObservationIgnored private let clock: @Sendable () -> TimeInterval
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var tickTask: Task<Void, Never>?
    @ObservationIgnored private var mutedSpeechTask: Task<Void, Never>?

    // MARK: Init

    init(settings: AppSettings,
         client: any ConversationClient,
         catalogLoader: any VoiceCatalogLoading = VoiceCatalogService(),
         audioSession: AudioSessionController = AudioSessionController(),
         clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.settings = settings
        self.client = client
        self.catalogLoader = catalogLoader
        self.audioSession = audioSession
        self.clock = clock
        self.voice = settings.voice ?? ""

        let events = client.events
        eventsTask = Task { [weak self] in
            for await event in events {
                guard let self else { return }
                handle(event)
            }
        }
    }

    isolated deinit {
        eventsTask?.cancel()
        tickTask?.cancel()
        mutedSpeechTask?.cancel()
    }

    // MARK: Lifecycle

    /// The screen appeared: the voice list and the microphones, before any conversation.
    func onAppear() async {
        audioSession.prepare()
        refreshAudioRoute()
        refreshMicrophoneMode()
        await loadVoices()
    }

    /// The app came back to the front (Control Center's Mic Mode picker may have changed the mode).
    func onBecameActive() {
        refreshAudioRoute()
        refreshMicrophoneMode()
    }

    /// Loads the voice list, so a pick is shown and remembered before Start.
    func loadVoices() async {
        do {
            let catalog = try await catalogLoader.catalog(at: settings.endpoint)
            catalogError = nil
            populate(catalog)
        } catch {
            catalogError = error.localizedDescription
        }
    }

    // MARK: Derived

    var connection: ConnectionStatus { conversation.connection }
    var isActive: Bool { connection != .off }

    var characters: [AgentCharacter] { catalog.characters }

    /// The character being talked to: "Nova" (from the server's voice list, or before it arrives).
    var characterName: String {
        characters.first { $0.voice == voice }?.name ?? AgentCharacter.fallbackName
    }

    /// The name that wakes the agent in wake mode.
    var wakeName: String {
        conversation.wake.name.isEmpty ? characterName : conversation.wake.name
    }

    var palette: OrbPalette { .forVoice(voice) }

    /// How awake the orb looks: live in a conversation, dimmer on standby, at rest (dim, nearly still) when there's
    /// no conversation, so it never looks like it's listening when it isn't.
    var orbActivity: OrbActivity {
        switch phase {
        case .off: .resting
        case .standby: .standby
        default: .live
        }
    }

    /// The words in the status pill: what's happening, in a word or two.
    var status: String {
        if isActive, isMuted {
            return isTalkingWhileMuted ? String(localized: "You're muted") : String(localized: "Muted")
        }
        return switch phase {
        case .off: String(localized: "Talk to \(characterName)")
        case .connecting: String(localized: "Connecting…")
        case .standby: String(localized: "Say “Hey \(wakeName)”")
        case .listening: String(localized: "Listening")
        case .thinking: String(localized: "Thinking")
        case .lookup: String(localized: "Looking it up")
        case .speaking: characterName
        case .barge: String(localized: "Go ahead")
        }
    }

    /// The caption under the orb: the user's words while they speak, else the latest line of the exchange (its
    /// newest words). `nil` when there's nothing to show or captions are off.
    var caption: Caption? {
        guard settings.showsCaptions, connection == .on else { return nil }
        if conversation.isUserTurnShown {
            return conversation.liveWords.isEmpty ? nil : Caption(text: conversation.liveWords, speaker: .user)
        }
        switch conversation.exchange.last {
        case .agent(let turn)?: return turn.text.isEmpty ? nil : Caption(text: turn.text, speaker: .agent)
        case .user(let turn)?: return Caption(text: turn.text, speaker: .user)
        case nil: return nil
        }
    }

    /// The sources the latest reply cited, while it's on screen.
    var sources: [SourceLink] {
        guard connection == .on, case .agent(let turn)? = conversation.exchange.last else { return [] }
        return turn.links
    }

    /// The whole conversation, for the transcript.
    var transcript: [ExchangeLine] {
        conversation.log.enumerated().map { ExchangeLine(id: $0.offset, said: $0.element) }
    }

    /// The status line under the controls when there's no conversation: why the last one ended, or why the voice
    /// list couldn't load.
    var note: String {
        if !conversation.note.isEmpty { return conversation.note }
        if connection == .off, let catalogError { return String(localized: "Can't reach \(characterName): \(catalogError)") }
        return ""
    }

    /// The orb's input: the user's voice while they talk, the agent's while it does; `nil` lets it breathe by itself.
    func orbVolumes() -> OrbVolumes? {
        let gain: Float = 5 * 3.1               // voice RMS → 0…1, as the web page scales it
        let levels = client.levels
        switch phase {
        case .speaking: return OrbVolumes(input: nil, output: min(1, levels.output * gain))
        case .listening, .barge: return OrbVolumes(input: isMuted ? 0 : min(1, levels.microphone * gain), output: nil)
        default: return nil
        }
    }

    // MARK: Intents

    /// The start button: open a conversation.
    func start() {
        guard connection == .off else { return }
        reduce(.connecting)
        // Full-duplex mode listens continuously without a local wake word.
        let request = ConversationRequest(
            endpoint: settings.endpoint,
            voice: voice.isEmpty ? nil : voice,
            wake: false,
            audio: ConversationAudio.Configuration(
                voiceProcessing: settings.voiceProcessing,
                leadIn: settings.leadInMilliseconds / 1000,
                preferredInputID: settings.microphoneID,
                mutesOutput: DebugLaunchOptions.mutesOutput,
                microphoneFile: DebugLaunchOptions.microphoneFile))
        Task { await client.start(request) }
    }

    /// The end button: close the conversation.
    func end() {
        guard connection != .off else { return }
        client.stop()
    }

    /// Mutes or unmutes the mic: at once in a conversation, or for the next one.
    func toggleMute() {
        isMuted.toggle()
        isTalkingWhileMuted = false
        client.setMuted(isMuted)
    }

    /// Picks a voice (and character): at once in a conversation, and remembered.
    func selectVoice(_ voice: String) {
        self.voice = voice
        settings.voice = voice
        client.setVoice(voice)
    }

    /// Picks a microphone (`nil`: the system's): takes over at once, mid-conversation too.
    func selectInput(_ id: String?) {
        settings.microphoneID = id
        client.setPreferredInput(id: id)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(300))     // the route change settles
            self?.refreshAudioRoute()
        }
    }

    /// Opens Control Center's Mic Mode picker (Voice Isolation lives there).
    func showMicrophoneModes() {
        audioSession.showMicrophoneModePicker()
    }

    /// The server's address changed in Settings.
    func serverChanged() async {
        if isActive { client.stop() }
        catalog = .empty
        await loadVoices()
    }

    // MARK: Events

    private func handle(_ event: ClientEvent) {
        // An event in flight when the conversation ended (the user tapped End as a message arrived) shows nothing.
        switch event {
        case .opened where connection != .connecting: return
        case .message, .playing, .mutedSpeech: if connection == .off { return }
        default: break
        }

        switch event {
        case .opened:
            reduce(.opened)
            refreshAudioRoute()
        case .message(let message, let time):
            if case .ready(let info) = message { populate(VoiceCatalog(info)) }
            if case .barge = message { bargeCount += 1 }
            reduce(.message(message, at: time))
        case .playing(let on, let time):
            reduce(.playing(on, at: time))
        case .mutedSpeech:
            noticeTalkingWhileMuted()
        case .closed(let reason):
            isTalkingWhileMuted = false
            reduce(.closed(reason: reason))
            refreshAudioRoute()
        }
    }

    private func reduce(_ action: ConversationState.Action) {
        state.reduce(action)
        tuning.reduce(action)                           // observed by the tuning view only, when it's open
        if !state.looksTheSame(as: conversation) { conversation = state }
        updatePhase()
        updateTicker()
    }

    // MARK: Phase

    private func updatePhase() {
        let next = ConversationPhase(state, at: clock())
        if next != phase { phase = next }
    }

    /// Ten ticks a second while a conversation is open: the phases have timers. Mic mode is checked once a second.
    private func updateTicker() {
        if isActive, tickTask == nil {
            tickTask = Task { [weak self] in
                var ticks = 0
                while !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(100))
                    guard let self else { return }
                    updatePhase()
                    ticks += 1
                    if ticks % 10 == 0 { refreshMicrophoneMode() }
                }
            }
        } else if !isActive {
            tickTask?.cancel()
            tickTask = nil
        }
    }

    // MARK: Helpers

    /// Shows a voice list: the saved pick if it's still offered, else the server's default.
    private func populate(_ catalog: VoiceCatalog) {
        guard !catalog.voices.isEmpty else { return }
        if catalog != self.catalog { self.catalog = catalog }
        if let resolved = catalog.resolve(saved: settings.voice ?? (voice.isEmpty ? nil : voice)), resolved != voice {
            voice = resolved
        }
    }

    /// "You're muted" for three seconds after the user starts talking while muted.
    private func noticeTalkingWhileMuted() {
        guard isMuted else { return }
        isTalkingWhileMuted = true
        mutedSpeechTask?.cancel()
        mutedSpeechTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.isTalkingWhileMuted = false
        }
    }

    private func refreshAudioRoute() {
        let inputs = audioSession.availableInputs(), current = audioSession.currentInput()
        if inputs != self.inputs { self.inputs = inputs }
        if current != currentInput { currentInput = current }
    }

    private func refreshMicrophoneMode() {
        let mode = audioSession.preferredMicrophoneMode
        if mode != microphoneMode { microphoneMode = mode }
    }
}

// MARK: - Previews

#if DEBUG
extension ConversationViewModel {
    /// Plays a script of events through the reducers, as if a conversation had happened (previews only).
    func replayForPreview(_ actions: [ConversationState.Action], catalog: VoiceCatalog) {
        populate(catalog)
        for action in actions { reduce(action) }
        tickTask?.cancel()
        tickTask = nil
    }
}
#endif

// MARK: - Caption

/// A line of caption, and whose words it is.
nonisolated struct Caption: Equatable, Sendable {
    enum Speaker: Sendable { case user, agent }

    var text: String
    var speaker: Speaker
}

// MARK: - OrbVolumes

/// Live volumes for the orb, 0…1. A `nil` channel is made up from the orb's state.
nonisolated struct OrbVolumes: Sendable, Equatable {
    var input: Float?
    var output: Float?
}
