//
//  ConversationPhase.swift
//  VoiceAgentApp
//
//  The one word the screen says, and the state the orb takes: derived from the conversation and the time.
//

import Foundation

// MARK: - ConversationPhase

/// What the conversation is doing right now. The orb's state and the big label both follow it.
nonisolated enum ConversationPhase: String, Sendable, Equatable, CaseIterable {
    case off
    case connecting
    /// Wake mode, waiting to be called by name.
    case standby
    case listening
    /// The agent's turn, before its voice starts.
    case thinking
    /// The agent's turn, its voice quiet after it spoke: a tool or the expert (after a filler line).
    case lookup
    case speaking
    /// The user just cut in.
    case barge

    // MARK: Timing

    /// The constants behind the phases, as `talk.ts` has them.
    enum Timing {
        /// the server says SPEAK a hop or two after a turn goes to TTS (never, if nothing was heard).
        static let endpointGrace: TimeInterval = 1.0
        /// No SPEAK this long in a turn: the server isn't giving the agent the floor.
        static let speakStale: TimeInterval = 0.6
        /// The agent's voice quiet this long after it spoke, still in its turn: a lookup.
        static let lookupAfter: TimeInterval = 0.7
        /// How long "Go ahead" shows after a barge.
        static let bargeFlash: TimeInterval = 0.9
    }

    // MARK: Derivation

    /// The phase at `now`. A direct port of `phaseOf` in `talk.ts`.
    init(_ state: ConversationState, at now: TimeInterval) {
        switch state.connection {
        case .off: self = .off; return
        case .connecting: self = .connecting; return
        case .on: break
        }
        if now - state.bargeAt < Timing.bargeFlash { self = .barge; return }
        if state.isPlaying { self = .speaking; return }

        let live = state.isAgentTurn
            && (now - state.turnStartedAt < Timing.endpointGrace || now - state.speakAt < Timing.speakStale)
        if !live { self = state.wake.isOnStandby ? .standby : .listening; return }
        if !state.hasSpoken { self = .thinking; return }
        self = now - state.quietSince < Timing.lookupAfter ? .speaking : .lookup
    }

    // MARK: Presentation

    /// The orb's state for this phase.
    var orbState: OrbState {
        switch self {
        case .thinking, .lookup: .thinking
        case .speaking: .speaking
        case .off, .connecting, .standby, .listening, .barge: .idle
        }
    }

    /// Whether the user's voice drives the orb (their mic level) in this phase.
    var followsUser: Bool { self == .listening || self == .barge }
}

// MARK: - OrbState

/// The orb's three looks (OrbKit's states).
nonisolated enum OrbState: Int, Sendable, CaseIterable {
    case idle, thinking, speaking
}
