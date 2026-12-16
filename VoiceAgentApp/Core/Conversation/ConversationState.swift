//
//  ConversationState.swift
//  VoiceAgentApp
//
//  What the screen shows, from the conversation's events: a pure reducer, ported from the web page's
//  `web/lib/talk.ts` so the app and the page read every event the same way.
//

import Foundation

// MARK: - Lines

/// The user's turn: their words (the endpoint's), and the agent's backchannels while they spoke.
nonisolated struct UserTurn: Hashable, Sendable {
    var text: String
    var acks: [String]
}

/// The agent's turn: a reply (or a background task's result), the sources it cited, and whether the user cut it off.
nonisolated struct AgentTurn: Hashable, Sendable {
    var text: String
    var links: [SourceLink]
    /// The background task whose result this is, if it is one.
    var task: Int?
    var wasCutOff: Bool
}

/// One line of the conversation.
nonisolated enum Said: Hashable, Sendable {
    case user(UserTurn)
    case agent(AgentTurn)

    var isUser: Bool { if case .user = self { true } else { false } }
}

// MARK: - Connection

/// The conversation's connection, as the mic button shows it.
nonisolated enum ConnectionStatus: Sendable, Equatable {
    case off, connecting, on
}

// MARK: - ConversationState

/// Everything the conversation screen shows, and the timestamps its phase follows.
///
/// Times are seconds on one monotonic clock (`ProcessInfo.systemUptime`), passed in with each event, so the reducer
/// stays pure and testable.
nonisolated struct ConversationState: Sendable, Equatable {

    // MARK: Actions

    /// Everything that changes the state.
    enum Action: Sendable {
        case connecting
        case opened
        /// The conversation ended (`""` after the user stopped it) or couldn't start: why.
        case closed(reason: String)
        case message(ServerMessage, at: TimeInterval)
        /// Reply audio started (`true`) or all of it has played (`false`).
        case playing(Bool, at: TimeInterval)
    }

    // MARK: State

    var connection: ConnectionStatus = .off
    /// Why the conversation ended or couldn't start, or what's missing (no TTS).
    var note = ""
    /// The agent's turn: from an endpoint (or a task speaking up) to `turn_done` or a barge…
    var isAgentTurn = false
    /// …and when it began.
    var turnStartedAt: TimeInterval = -.infinity
    /// the server's last `state` SPEAK: every hop while the agent has the floor.
    var speakAt: TimeInterval = -.infinity
    /// When the user last cut in.
    var bargeAt: TimeInterval = -.infinity
    /// Reply audio is playing…
    var isPlaying = false
    /// …or last stopped then…
    var quietSince: TimeInterval = -.infinity
    /// …and has played at all in this turn.
    var hasSpoken = false
    /// The conversation so far, oldest first. Kept across Stop and Start.
    var log: [Said] = []
    /// The agent's last line is still being said: `reply` updates its text, `links` add to it.
    var isLineOpen = false
    /// The exchange on screen is `log[exchangeStart...]`: from the user's words to the next turn.
    var exchangeStart = 0
    /// The user's words so far in their turn (the server's partials; the whole of them come with the endpoint).
    var liveWords = ""
    /// Backchannels in the user's turn so far.
    var liveAcks: [String] = []
    /// The background task whose result is said next.
    var pendingTask: Int?
    /// Wake mode, as the server last said.
    var wake = WakeState.off

    // MARK: Derived

    /// The lines of the exchange on screen (only while connected).
    var exchange: ArraySlice<Said> {
        connection == .on ? log[min(exchangeStart, log.count)...] : []
    }

    /// The user's turn has shown on screen already: their words so far, or a backchannel to them.
    var isUserTurnShown: Bool { !liveWords.isEmpty || !liveAcks.isEmpty }

    /// Whether there's an exchange on screen (the orb shrinks to make room for it).
    var showsExchange: Bool { !exchange.isEmpty || (connection == .on && isUserTurnShown) }

    /// Equal in everything the screen shows. The timestamps only feed the phase, and one of them (`speakAt`) moves
    /// with every 80 ms hop while the agent has the floor: comparing without them lets a view model skip those.
    func looksTheSame(as other: ConversationState) -> Bool {
        var mine = self, theirs = other
        for state in [\Self.turnStartedAt, \.speakAt, \.bargeAt, \.quietSince] {
            mine[keyPath: state] = 0
            theirs[keyPath: state] = 0
        }
        return mine == theirs
    }

    // MARK: Reducer

    /// Applies one event. A direct port of `reduce` in `talk.ts`.
    mutating func reduce(_ action: Action) {
        switch action {
        case .connecting:
            self = ConversationState(connection: .connecting, log: log, exchangeStart: log.count)
        case .opened:
            connection = .on
        case .closed(let reason):
            self = ConversationState(note: reason, log: log, exchangeStart: log.count)
        case .playing(let on, let now):
            if on { isPlaying = true; hasSpoken = true } else { isPlaying = false; quietSince = now }
        case .message(let message, let now):
            apply(message, at: now)
        }
    }

    private mutating func apply(_ message: ServerMessage, at now: TimeInterval) {
        switch message {
        case .ready(let info):
            note = info.mouth ? "" : "DuplexTurn can't speak right now: the server has no voice."
            if let wake = info.wake { self.wake = wake }

        case .wake(let wake):
            self.wake = wake

        case .standbyTurn:                  // heard on standby, not called: nothing to show
            liveWords = ""; liveAcks = []

        case .state(let meters):
            if meters.agentHasFloor { speakAt = now }

        case .endpoint(let transcript):     // the user's turn is over: their words start the exchange on screen
            let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { log.append(.user(UserTurn(text: text, acks: liveAcks))) }
            isAgentTurn = true; turnStartedAt = now; hasSpoken = false; isLineOpen = false
            exchangeStart = text.isEmpty ? log.count : log.count - 1
            liveWords = ""; liveAcks = []

        case .partial(let text):            // the user's words so far: their turn takes the screen
            if !isUserTurnShown { exchangeStart = log.count }
            liveWords = text

        case .reply(let text):              // the reply so far
            if isLineOpen, case .agent(var line)? = log.last {
                line.text = text
                log[log.count - 1] = .agent(line)
            } else {
                log.append(.agent(AgentTurn(text: text, links: [], task: pendingTask, wasCutOff: false)))
            }
            isLineOpen = true

        case .links(let links):             // the sources a reply cited: shown, never spoken
            guard isLineOpen, case .agent(var line)? = log.last else { return }
            for link in links where link.webURL != nil && !line.links.contains(where: { $0.url == link.url }) {
                line.links.append(link)
            }
            log[log.count - 1] = .agent(line)

        case .backchannel(let text):        // the agent acks while the user speaks: their new turn takes the screen
            if !isUserTurnShown { exchangeStart = log.count }
            liveAcks.append(text)

        case .backchannelDone(let text, let aborted):
            guard aborted else { return }   // dropped unvoiced: take it back, wherever it went
            if let index = liveAcks.lastIndex(of: text) {
                liveAcks.remove(at: index)
            } else if let index = log.lastIndex(where: \.isUser), case .user(var turn) = log[index],
                      let ack = turn.acks.lastIndex(of: text) {
                turn.acks.remove(at: ack)
                log[index] = .user(turn)
            }

        case .turnDone(let barged):
            // After a barge the user may have finished speaking before TTS halted: the server sends that turn right after.
            let pending = barged && turnStartedAt > bargeAt
            isAgentTurn = pending
            if pending { turnStartedAt = now }
            isLineOpen = false; pendingTask = nil; hasSpoken = false

        case .taskDone(let task):           // a background task speaks up: a new exchange
            isAgentTurn = true; turnStartedAt = now; hasSpoken = false; isLineOpen = false
            pendingTask = task; exchangeStart = log.count

        case .barge:                        // the line being said is cut off (it stays open: its last text may come)
            if isLineOpen, case .agent(var line)? = log.last {
                line.wasCutOff = true
                log[log.count - 1] = .agent(line)
            }
            isAgentTurn = false; bargeAt = now

        case .busy, .error, .sessionEnd, .voice, .threshold, .other:
            break
        }
    }
}
