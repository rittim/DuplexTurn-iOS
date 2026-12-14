//
//  ConversationStateTests.swift
//  VoiceAgentAppTests
//
//  The screen's reducer and phases, which must read every event as the web page's talk.ts does.
//

import Foundation
import Testing
@testable import VoiceAgentApp

// MARK: - Helpers

private extension ConversationState {
    /// Connected and ready, as after Start.
    static func connected() -> ConversationState {
        var state = ConversationState()
        state.reduce(.connecting)
        state.reduce(.opened)
        state.reduce(.message(.ready(ReadyInfo()), at: 0))
        return state
    }

    mutating func receive(_ message: ServerMessage, at time: TimeInterval = 0) {
        reduce(.message(message, at: time))
    }

    var texts: [String] {
        log.map { said in
            switch said {
            case .user(let turn): "user: \(turn.text)"
            case .agent(let turn): "agent: \(turn.text)"
            }
        }
    }
}

// MARK: - Reducer

@Suite("Conversation reducer")
struct ConversationStateTests {

    @Test("A turn: partial words, the endpoint, a growing reply, then turn_done")
    func wholeTurn() {
        var state = ConversationState.connected()
        state.receive(.partial(text: "what is the"))
        #expect(state.liveWords == "what is the")
        #expect(state.showsExchange)

        state.receive(.endpoint(transcript: " What is the capital of France? "), at: 10)
        #expect(state.texts == ["user: What is the capital of France?"])
        #expect(state.isAgentTurn && state.turnStartedAt == 10)
        #expect(state.liveWords.isEmpty)
        #expect(state.exchangeStart == 0)

        state.receive(.reply(text: "Paris"))
        state.receive(.reply(text: "Paris, of course."))
        #expect(state.texts == ["user: What is the capital of France?", "agent: Paris, of course."])
        #expect(state.isLineOpen)

        state.receive(.turnDone(barged: false), at: 12)
        #expect(!state.isAgentTurn && !state.isLineOpen)
    }

    @Test("Backchannels attach to the user's turn; an aborted one is taken back")
    func backchannels() {
        var state = ConversationState.connected()
        state.receive(.backchannel(text: "Mm-hm."))
        state.receive(.backchannel(text: "Right."))
        state.receive(.backchannelDone(text: "Right.", aborted: true))
        #expect(state.liveAcks == ["Mm-hm."])

        state.receive(.endpoint(transcript: "Go on"))
        guard case .user(let turn)? = state.log.last else { Issue.record("no user line"); return }
        #expect(turn.acks == ["Mm-hm."])

        // Aborted after the turn ended: taken back from the line it went into.
        state.receive(.backchannelDone(text: "Mm-hm.", aborted: true))
        guard case .user(let after)? = state.log.last else { Issue.record("no user line"); return }
        #expect(after.acks.isEmpty)
    }

    @Test("Links add to the open reply, without duplicates or non-web links")
    func links() {
        var state = ConversationState.connected()
        state.receive(.endpoint(transcript: "Weather?"))
        state.receive(.reply(text: "Showers."))
        let met = SourceLink(label: "Met Office", url: "https://metoffice.gov.uk")
        state.receive(.links([met, met, SourceLink(label: "x", url: "file:///etc/passwd")]))
        guard case .agent(let line)? = state.log.last else { Issue.record("no agent line"); return }
        #expect(line.links == [met])
    }

    @Test("A barge cuts the open line off; a turn finished after it stays the agent's")
    func barge() {
        var state = ConversationState.connected()
        state.receive(.endpoint(transcript: "Tell me a story"), at: 1)
        state.receive(.reply(text: "Once upon a time"))
        state.receive(.barge, at: 5)
        guard case .agent(let line)? = state.log.last else { Issue.record("no agent line"); return }
        #expect(line.wasCutOff)
        #expect(!state.isAgentTurn)

        // The user finished speaking before TTS halted: their turn came in after the barge.
        state.receive(.endpoint(transcript: "Actually, a joke"), at: 6)
        state.receive(.turnDone(barged: true), at: 7)
        #expect(state.isAgentTurn)
        #expect(state.turnStartedAt == 7)
    }

    @Test("An empty endpoint starts the agent's turn with nothing to show")
    func emptyEndpoint() {
        var state = ConversationState.connected()
        state.receive(.endpoint(transcript: "  "), at: 3)
        #expect(state.log.isEmpty)
        #expect(state.isAgentTurn)
        #expect(state.exchangeStart == 0)
    }

    @Test("A background task's result is a new exchange, labelled with its task")
    func task() {
        var state = ConversationState.connected()
        state.receive(.endpoint(transcript: "Look it up later"))
        state.receive(.reply(text: "Will do."))
        state.receive(.turnDone(barged: false))
        state.receive(.taskDone(task: 1), at: 20)
        state.receive(.reply(text: "Found it."))
        #expect(state.exchangeStart == 2)
        guard case .agent(let line)? = state.log.last else { Issue.record("no agent line"); return }
        #expect(line.task == 1)
    }

    @Test("Closing keeps the log and the reason; connecting again starts a new exchange")
    func closeAndReconnect() {
        var state = ConversationState.connected()
        state.receive(.endpoint(transcript: "Hello"))
        state.reduce(.closed(reason: "Nova went away."))
        #expect(state.connection == .off)
        #expect(state.note == "Nova went away.")
        #expect(state.log.count == 1)
        #expect(state.exchange.isEmpty)

        state.reduce(.connecting)
        #expect(state.note.isEmpty)
        #expect(state.exchangeStart == 1)
    }

    @Test("With no voice on the server, the note says so")
    func earsOnly() {
        var state = ConversationState()
        state.reduce(.connecting)
        state.reduce(.opened)
        state.receive(.ready(ReadyInfo(mouth: false)))
        #expect(state.note.contains("no voice"))
    }
}

// MARK: - Phases

@Suite("Phases")
struct ConversationPhaseTests {

    @Test("Off and connecting follow the connection")
    func connection() {
        #expect(ConversationPhase(ConversationState(), at: 0) == .off)
        var state = ConversationState()
        state.reduce(.connecting)
        #expect(ConversationPhase(state, at: 0) == .connecting)
    }

    @Test("Listening, then thinking, speaking, looking it up, and back")
    func turnPhases() {
        var state = ConversationState.connected()
        #expect(ConversationPhase(state, at: 0) == .listening)

        state.receive(.endpoint(transcript: "Weather in London?"), at: 10)
        #expect(ConversationPhase(state, at: 10.5) == .thinking)
        // No SPEAK within the grace period: the server isn't giving the agent the floor.
        #expect(ConversationPhase(state, at: 11.2) == .listening)

        state.receive(.state(TurnMeters(state: "SPEAK", endOfTurn: 0, yield: 0, backchannel: 0)), at: 11.1)
        #expect(ConversationPhase(state, at: 11.2) == .thinking)

        state.reduce(.playing(true, at: 11.3))
        #expect(ConversationPhase(state, at: 11.4) == .speaking)

        state.reduce(.playing(false, at: 12))
        state.receive(.state(TurnMeters(state: "SPEAK", endOfTurn: 0, yield: 0, backchannel: 0)), at: 12.5)
        #expect(ConversationPhase(state, at: 12.3) == .speaking)        // a breath between sentences
        #expect(ConversationPhase(state, at: 12.8) == .lookup)          // quiet for longer: a lookup

        state.receive(.turnDone(barged: false), at: 13)
        #expect(ConversationPhase(state, at: 13.1) == .listening)
    }

    @Test("A barge flashes “Go ahead”")
    func bargeFlash() {
        var state = ConversationState.connected()
        state.receive(.barge, at: 5)
        #expect(ConversationPhase(state, at: 5.5) == .barge)
        #expect(ConversationPhase(state, at: 6) == .listening)
    }

    @Test("Wake mode on standby until called")
    func standby() {
        var state = ConversationState.connected()
        state.receive(.wake(WakeState(on: true, awake: false, name: "Mira")))
        #expect(ConversationPhase(state, at: 1) == .standby)
        state.receive(.wake(WakeState(on: true, awake: true, name: "Mira")))
        #expect(ConversationPhase(state, at: 1) == .listening)
    }

    @Test("Orb states", arguments: [
        (ConversationPhase.thinking, OrbState.thinking), (.lookup, .thinking), (.speaking, .speaking),
        (.listening, .idle), (.standby, .idle),
    ])
    func orbStates(_ phase: ConversationPhase, _ orb: OrbState) {
        #expect(phase.orbState == orb)
    }
}

// MARK: - Tuning

@Suite("Tuning")
struct TuningStateTests {

    private static let slider = ThresholdSlider(name: "bc_thr", label: "Backchannel", lo: 0.1, hi: 1, step: 0.01,
                                                meter: .backchannel, off: 1)

    @Test("ready brings the sliders and values; meters come with every state")
    func ready() {
        var tuning = TuningState()
        tuning.reduce(.message(.ready(ReadyInfo(thresholds: ["bc_thr": 0.6], sliders: [Self.slider])), at: 0))
        tuning.reduce(.message(.state(TurnMeters(state: "", endOfTurn: 0.3, yield: 0.1, backchannel: 0.7)), at: 0))
        #expect(tuning.value(of: Self.slider) == 0.6)
        #expect(tuning.mark(for: .backchannel) == 0.6)
        #expect(tuning.level(of: .backchannel) == 0.7)
    }

    @Test("While a drag's echoes come back, only the last value counts")
    func echoes() {
        var tuning = TuningState()
        tuning.reduce(.message(.ready(ReadyInfo(thresholds: ["bc_thr": 0.6], sliders: [Self.slider])), at: 0))
        tuning.set("bc_thr", to: 0.7)
        tuning.set("bc_thr", to: 0.8)
        tuning.reduce(.message(.threshold(name: "bc_thr", value: 0.7), at: 0))     // stale echo: ignored
        #expect(tuning.values["bc_thr"] == 0.8)
        tuning.reduce(.message(.threshold(name: "bc_thr", value: 0.8), at: 0))
        #expect(tuning.sent.isEmpty)
    }

    @Test("A threshold at its off value reads as off, and marks nothing")
    func off() {
        var tuning = TuningState()
        tuning.reduce(.message(.ready(ReadyInfo(thresholds: ["bc_thr": 1], sliders: [Self.slider])), at: 0))
        #expect(Self.slider.formatted(1) == "off")
        #expect(tuning.mark(for: .backchannel) == nil)
    }

    @Test("Int thresholds go over the wire without a decimal point")
    func wireValues() {
        let gap = ThresholdSlider(name: "min_gap", kind: .int, label: "Gap", lo: 1, hi: 10, step: 1)
        #expect(gap.wireValue(3.4) == "3")
        #expect(Self.slider.wireValue(0.75) == "0.75")
    }

    @Test("Ending the conversation resets tuning")
    func reset() {
        var tuning = TuningState()
        tuning.reduce(.message(.ready(ReadyInfo(sliders: [Self.slider])), at: 0))
        tuning.reduce(.closed(reason: ""))
        #expect(tuning.sliders.isEmpty)
    }
}
