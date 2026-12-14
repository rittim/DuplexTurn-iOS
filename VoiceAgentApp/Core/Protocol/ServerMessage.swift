//
//  ServerMessage.swift
//  VoiceAgentApp
//
//  The JSON half of DuplexTurn's WebSocket protocol: everything the server tells the app.
//

import Foundation

// MARK: - ServerMessage

/// One JSON message from the DuplexTurn voice server (`server/voice_assistant_server.py`), decoded by its `type`.
///
/// The cases mirror the web client's `onMessage` switch. Types the app doesn't use (`bc_cue`, …) decode to
/// `.other`, so a newer server never breaks an older app.
nonisolated enum ServerMessage: Sendable, Equatable {

    /// Connected: voices, labels, wake mode, the session limit and the turn-taking sliders.
    case ready(ReadyInfo)
    /// Every conversation slot is taken; the socket closes next.
    case busy
    /// The server is closing the conversation: `audio_too_fast`, `mouth_lost`.
    case error(code: String)
    /// The conversation ends (`time_limit`); the socket closes next.
    case sessionEnd(reason: String)

    /// The user's words so far, while they speak.
    case partial(text: String)
    /// The user's turn is over (`""` if nothing was heard): the agent's turn starts.
    case endpoint(transcript: String)
    /// Heard on standby but not called by name: nothing to show.
    case standbyTurn

    /// The agent's reply so far: each one replaces the last.
    case reply(text: String)
    /// The sources the reply cites: shown, never spoken.
    case links([SourceLink])
    /// The agent's "mm-hm" while the user speaks.
    case backchannel(text: String)
    /// A backchannel finished; `aborted` means it was dropped unvoiced because the user's turn ended first.
    case backchannelDone(text: String, aborted: Bool)
    /// The user cut in: the agent stops.
    case barge
    /// The agent's turn is over.
    case turnDone(barged: Bool)
    /// A background task's result is said next, as a new reply.
    case taskDone(task: Int?)

    /// Wake mode changed: on standby the agent waits for "Hey <name>".
    case wake(WakeState)
    /// The voice (and so the character) in use changed.
    case voice(String)

    /// Every hop (80 ms): the turn-taking model's state and its meters.
    case state(TurnMeters)
    /// A threshold's value, echoed back after the app set it.
    case threshold(name: String, value: Double)

    /// Any other type.
    case other(type: String)
}

// MARK: - Payloads

/// The `ready` message's start-up info.
nonisolated struct ReadyInfo: Sendable, Equatable, Decodable {
    /// Whether TTS (the replies) is running; without it DuplexTurn hears but can't answer.
    let mouth: Bool
    /// The voices on offer, and the server's default.
    let voices: [String]
    let voice: String?
    /// Each voice's picker entry: `"Mira (mira)"`.
    let labels: [String: String]
    /// The conversation's time limit in seconds; 0 for none.
    let maxSessionSeconds: Double
    /// Wake mode, as the conversation starts.
    let wake: WakeState?
    /// The turn-taking thresholds' current values, and the sliders that tune them.
    let thresholds: [String: Double]
    let sliders: [ThresholdSlider]

    private enum CodingKeys: String, CodingKey {
        case mouth, voices, voice, labels, wake, thresholds, sliders
        case maxSessionSeconds = "max_session_s"
    }

    init(mouth: Bool = true, voices: [String] = [], voice: String? = nil, labels: [String: String] = [:],
         maxSessionSeconds: Double = 0, wake: WakeState? = nil, thresholds: [String: Double] = [:],
         sliders: [ThresholdSlider] = []) {
        self.mouth = mouth; self.voices = voices; self.voice = voice; self.labels = labels
        self.maxSessionSeconds = maxSessionSeconds; self.wake = wake; self.thresholds = thresholds
        self.sliders = sliders
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mouth = try c.decodeIfPresent(Bool.self, forKey: .mouth) ?? false
        voices = try c.decodeIfPresent([String].self, forKey: .voices) ?? []
        voice = try c.decodeIfPresent(String.self, forKey: .voice)
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
        maxSessionSeconds = try c.decodeIfPresent(Double.self, forKey: .maxSessionSeconds) ?? 0
        wake = try c.decodeIfPresent(WakeState.self, forKey: .wake)
        thresholds = try c.decodeIfPresent([String: Double].self, forKey: .thresholds) ?? [:]
        sliders = try c.decodeIfPresent([ThresholdSlider].self, forKey: .sliders) ?? []
    }
}

/// Wake mode as the server last said: on standby (`on && !awake`) the agent answers only a turn that calls it by name.
nonisolated struct WakeState: Sendable, Equatable, Decodable {
    var on: Bool
    var awake: Bool
    /// The name that wakes it: the current character's ("Mira").
    var name: String

    static let off = WakeState(on: false, awake: false, name: "")

    /// On standby: waiting to be called.
    var isOnStandby: Bool { on && !awake }

    private enum CodingKeys: String, CodingKey { case on, awake, name }

    init(on: Bool, awake: Bool, name: String) {
        self.on = on; self.awake = awake; self.name = name
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = try c.decodeIfPresent(Bool.self, forKey: .on) ?? false
        awake = try c.decodeIfPresent(Bool.self, forKey: .awake) ?? false
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
}

/// A source the reply cited.
nonisolated struct SourceLink: Hashable, Sendable, Decodable, Identifiable {
    let label: String
    let url: String

    var id: String { url }

    /// The address, if it's a web page (`http(s)://` only: anything else is never opened).
    var webURL: URL? {
        guard url.range(of: "^https?://", options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return URL(string: url)
    }

    private enum CodingKeys: String, CodingKey { case label, url }

    init(label: String, url: String) {
        self.label = label; self.url = url
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        let label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        self.label = label.isEmpty ? url : label
    }
}

/// The turn-taking model's meters, sent every hop.
nonisolated struct TurnMeters: Sendable, Equatable {
    /// `"SPEAK"` while the server gives the agent the floor.
    var state: String
    /// End-of-turn probability, barge-in ("yield") probability, backchannel probability: each 0…1.
    var endOfTurn: Double
    var yield: Double
    var backchannel: Double

    static let zero = TurnMeters(state: "", endOfTurn: 0, yield: 0, backchannel: 0)

    var agentHasFloor: Bool { state == "SPEAK" }
}

// MARK: - Decoding

nonisolated extension ServerMessage: Decodable {

    private enum CodingKeys: String, CodingKey {
        case type, text, transcript, links, aborted, barged, task, voice, error, reason
        case on, awake, name, state, yield, bc, attr, value
        case pEnd = "p_end"
    }

    /// Decodes one text frame. Malformed JSON is `nil` (the frame is ignored, as the web client would throw on it).
    static func decode(_ text: String) -> ServerMessage? {
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(ServerMessage.self, from: data)
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        func string(_ key: CodingKeys) throws -> String { try c.decodeIfPresent(String.self, forKey: key) ?? "" }
        func flag(_ key: CodingKeys) throws -> Bool { try c.decodeIfPresent(Bool.self, forKey: key) ?? false }
        func number(_ key: CodingKeys) throws -> Double { try c.decodeIfPresent(Double.self, forKey: key) ?? 0 }

        switch type {
        case "ready": self = .ready(try ReadyInfo(from: decoder))
        case "busy": self = .busy
        case "error": self = .error(code: try string(.error))
        case "session_end": self = .sessionEnd(reason: try string(.reason))
        case "partial": self = .partial(text: try string(.text))
        case "endpoint": self = .endpoint(transcript: try string(.transcript))
        case "standby_turn": self = .standbyTurn
        case "reply": self = .reply(text: try string(.text))
        case "links": self = .links(try c.decodeIfPresent([SourceLink].self, forKey: .links) ?? [])
        case "backchannel": self = .backchannel(text: try string(.text))
        case "backchannel_done": self = .backchannelDone(text: try string(.text), aborted: try flag(.aborted))
        case "barge": self = .barge
        case "turn_done": self = .turnDone(barged: try flag(.barged))
        case "task_done": self = .taskDone(task: try c.decodeIfPresent(Int.self, forKey: .task))
        case "wake": self = .wake(try WakeState(from: decoder))
        case "voice": self = .voice(try string(.voice))
        case "state":
            self = .state(TurnMeters(state: try string(.state), endOfTurn: try number(.pEnd),
                                     yield: try number(.yield), backchannel: try number(.bc)))
        case "threshold":
            self = .threshold(name: try string(.attr), value: try number(.value))
        default: self = .other(type: type)
        }
    }
}
