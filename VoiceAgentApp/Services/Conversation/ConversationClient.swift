//
//  ConversationClient.swift
//  VoiceAgentApp
//
//  What the view model needs from a conversation with Nova, as a protocol (the live client, previews, tests).
//

import Foundation

// MARK: - ConversationClient

/// A conversation with Nova: start it, steer it, stop it, and hear what happens as `events`.
///
/// One client lives as long as the app; each `start()` is a new connection. `events` is a single stream for the
/// client's whole life, so the view model subscribes once.
nonisolated protocol ConversationClient: AnyObject, Sendable {

    /// Everything that happens in the conversation, in order.
    var events: AsyncStream<ClientEvent> { get }

    /// The mic, the audio, then the connection. Problems arrive as `.closed(reason:)`.
    func start(_ request: ConversationRequest) async
    /// Ends the conversation now; `.closed(reason: "")` follows.
    func stop()

    /// Switches voice (and with it the character) from the next turn; remembered for the next start too.
    func setVoice(_ voice: String)
    /// Wake mode on (standby until called by name) or off; at once, and at every start.
    func setWake(_ on: Bool)
    /// Sets a turn-taking threshold for this conversation (`set:<name>:<value>`).
    func setThreshold(_ name: String, value: String)
    /// Switches microphones, mid-conversation too.
    func setPreferredInput(id: String?)
    /// Mutes the mic (the agent hears silence) or unmutes it: at once in a conversation, and any time before one
    /// (a conversation starts with the last value set).
    func setMuted(_ muted: Bool)

    /// How loud each side is right now.
    var levels: ConversationAudio.Levels { get }
}

// MARK: - ConversationRequest

/// What a conversation starts with.
nonisolated struct ConversationRequest: Sendable {
    var endpoint: ServerEndpoint
    /// The voice to talk to; `nil` for the server's default.
    var voice: String?
    /// Wake mode; `nil` for the server's setting.
    var wake: Bool?
    var audio: ConversationAudio.Configuration
}

// MARK: - ClientEvent

/// What the conversation tells the view model. Times are `ProcessInfo.systemUptime` seconds, taken as each event
/// arrived (not when the main actor got to it).
nonisolated enum ClientEvent: Sendable {
    /// Connected; `ready` comes next.
    case opened
    /// Every JSON message from the server, as it came.
    case message(ServerMessage, at: TimeInterval)
    /// The agent's audio started (`true`) or all of it has played.
    case playing(Bool, at: TimeInterval)
    /// The user is talking while muted.
    case mutedSpeech
    /// The conversation is over: `""` after `stop()`, else why (busy, gone, the mic, time's up).
    case closed(reason: String)
}
