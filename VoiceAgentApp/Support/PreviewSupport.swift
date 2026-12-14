//
//  PreviewSupport.swift
//  VoiceAgentApp
//
//  Stand-ins for the live services, so every screen previews without a server, a mic or a network.
//

#if DEBUG
import Foundation

// MARK: - PreviewConversationClient

/// A client that connects to nothing: Start opens at once, Stop closes, and the meters murmur.
nonisolated final class PreviewConversationClient: ConversationClient, @unchecked Sendable {

    let events: AsyncStream<ClientEvent>
    private let continuation: AsyncStream<ClientEvent>.Continuation

    init() {
        (events, continuation) = AsyncStream.makeStream(of: ClientEvent.self)
    }

    func start(_ request: ConversationRequest) async {
        continuation.yield(.opened)
        continuation.yield(.message(.ready(.preview), at: ProcessInfo.processInfo.systemUptime))
    }

    func stop() { continuation.yield(.closed(reason: "")) }
    func setVoice(_ voice: String) {}
    func setWake(_ on: Bool) {}
    func setThreshold(_ name: String, value: String) {}
    func setPreferredInput(id: String?) {}
    func setMuted(_ muted: Bool) {}

    var levels: ConversationAudio.Levels {
        ConversationAudio.Levels(microphone: .random(in: 0...0.05), output: .random(in: 0...0.06))
    }
}

// MARK: - PreviewCatalogLoader

nonisolated struct PreviewCatalogLoader: VoiceCatalogLoading {
    func catalog(at endpoint: ServerEndpoint) async throws -> VoiceCatalog { .preview }
}

// MARK: - Fixtures

nonisolated extension VoiceCatalog {
    static let preview = VoiceCatalog(
        voices: ["aria", "kai", "mira", "rex"], defaultVoice: "mira",
        labels: ["aria": "Aria (aria)", "kai": "Kai (kai)", "mira": "Mira (mira)", "rex": "Rex (rex)"])
}

nonisolated extension ThresholdSlider {
    static let previewSliders = [
        ThresholdSlider(name: "ep_thr", label: "End of turn", lo: 0.5, hi: 0.99, step: 0.005, decimals: 3,
                        meter: .endOfTurn),
        ThresholdSlider(name: "barge_thr", label: "Barge-in", lo: 0.1, hi: 0.95, step: 0.01, meter: .yield),
        ThresholdSlider(name: "bc_thr", label: "Backchannel", lo: 0.1, hi: 1, step: 0.01, meter: .backchannel,
                        off: 1),
    ]
}

nonisolated extension ReadyInfo {
    static let preview = ReadyInfo(
        mouth: true, voices: VoiceCatalog.preview.voices, voice: "mira", labels: VoiceCatalog.preview.labels,
        wake: .off, thresholds: ["ep_thr": 0.915, "barge_thr": 0.4, "bc_thr": 0.6],
        sliders: ThresholdSlider.previewSliders)
}

nonisolated extension TuningState {
    static var preview: TuningState {
        var state = TuningState()
        state.reduce(.message(.ready(.preview), at: 0))
        state.reduce(.message(.state(TurnMeters(state: "LISTEN", endOfTurn: 0.62, yield: 0.12, backchannel: 0.35)),
                              at: 0))
        return state
    }
}

// MARK: - View model scenarios

extension ConversationViewModel {

    enum PreviewScenario {
        case idle, listening, speaking, standby
    }

    /// A view model mid-conversation, for previews.
    static func preview(_ scenario: PreviewScenario) -> ConversationViewModel {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "preview") ?? .standard)
        let model = ConversationViewModel(settings: settings, client: PreviewConversationClient(),
                                          catalogLoader: PreviewCatalogLoader())
        let now = ProcessInfo.processInfo.systemUptime
        let connected: [ConversationState.Action] = [.connecting, .opened, .message(.ready(.preview), at: now)]
        let actions: [ConversationState.Action] = switch scenario {
        case .idle:
            []
        case .listening:
            connected + [.message(.partial(text: "What's the weather going to be like"), at: now),
                         .message(.backchannel(text: "Mm-hm."), at: now)]
        case .speaking:
            connected + [
                .message(.endpoint(transcript: "Will it rain in London tomorrow?"), at: now),
                .message(.reply(text: "Light showers in the afternoon, about a 60% chance, so take an umbrella."),
                         at: now),
                .message(.links([SourceLink(label: "Met Office", url: "https://www.metoffice.gov.uk")]), at: now),
                .playing(true, at: now),
            ]
        case .standby:
            connected + [.message(.wake(WakeState(on: true, awake: false, name: "Mira")), at: now)]
        }
        model.replayForPreview(actions, catalog: .preview)
        return model
    }
}

extension RootViewModel {

    /// The app mid-conversation, for previews.
    static func preview() -> RootViewModel {
        let settings = AppSettings(defaults: UserDefaults(suiteName: "preview") ?? .standard)
        return RootViewModel(settings: settings, conversation: .preview(.speaking))
    }
}
#endif
