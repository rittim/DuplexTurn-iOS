//
//  PresentationTests.swift
//  VoiceAgentAppTests
//
//  What keeps the screen cheap and correct: the re-render gate, captions, and the orbs' uniform layouts.
//

import Foundation
import Testing
@testable import VoiceAgentApp

// MARK: - Re-render gate

@Suite("Re-render gate")
struct RenderGateTests {

    @Test("A hop's SPEAK moves only a timestamp: the screen has nothing new to show")
    func speakIsInvisible() {
        var state = ConversationState()
        state.reduce(.connecting)
        state.reduce(.opened)
        state.reduce(.message(.endpoint(transcript: "Hello"), at: 1))
        let shown = state
        state.reduce(.message(.state(TurnMeters(state: "SPEAK", endOfTurn: 0, yield: 0, backchannel: 0)), at: 1.08))
        #expect(state != shown)                          // the phase needs it…
        #expect(state.looksTheSame(as: shown))           // …the screen doesn't
    }

    @Test("New words are something to show")
    func wordsAreVisible() {
        var state = ConversationState()
        state.reduce(.connecting)
        state.reduce(.opened)
        let shown = state
        state.reduce(.message(.partial(text: "what is"), at: 1))
        #expect(!state.looksTheSame(as: shown))
    }
}

// MARK: - Captions

@Suite("Captions")
struct CaptionTests {

    @Test("New words are a new piece; the words on screen keep theirs")
    func appends() {
        let first = CaptionPiece.merge([], into: "Light showers", at: 10)
        #expect(first == [CaptionPiece(text: "Light showers", start: 10)])

        let second = CaptionPiece.merge(first, into: "Light showers in the afternoon", at: 10.2)
        #expect(second == [CaptionPiece(text: "Light showers", start: 10),
                           CaptionPiece(text: " in the afternoon", start: 10.2)])
    }

    @Test("Pieces that have finished fading settle into one")
    func settles() {
        let pieces = [CaptionPiece(text: "Light ", start: 10), CaptionPiece(text: "showers", start: 10.1)]
        let later = CaptionPiece.merge(pieces, into: "Light showers today", at: 20)
        #expect(later == [CaptionPiece(text: "Light showers", start: CaptionPiece.settled),
                          CaptionPiece(text: " today", start: 20)])
    }

    @Test("A revised word fades in whole")
    func revises() {
        let pieces = [CaptionPiece(text: "what's the whether", start: CaptionPiece.settled)]
        let next = CaptionPiece.merge(pieces, into: "what's the weather like", at: 5)
        #expect(next == [CaptionPiece(text: "what's the ", start: CaptionPiece.settled),
                         CaptionPiece(text: "weather like", start: 5)])
    }

    @Test("Chinese keeps every shared character")
    func chinese() {
        #expect(CaptionPiece.sharedPrefix("今晚會落雨", "今晚會唔會落雨") == 3)
        #expect(CaptionPiece.sharedPrefix("abc", "xyz") == 0)
    }
}

// MARK: - Orb animators

@Suite("Orb animators")
@MainActor
struct OrbAnimatorTests {

    private func frame(_ time: Double, _ state: OrbState = .idle, activity: OrbActivity = .live,
                       snap: Bool = false) -> OrbFrame {
        OrbFrame(time: time, state: state, volumes: nil, palette: .mira, activity: activity, snap: snap)
    }

    @Test("The cloud orb packs as many uniforms as its shader reads, palette last")
    func cloudLayout() {
        let animator = CloudAnimator(palette: .cloud)
        animator.advance(frame(0))
        animator.withUniforms { uniforms in
            #expect(uniforms.count == CloudAnimator.uniformCount)
            #expect(Array(uniforms[9..<12]) == [0.15, 0.15, 0.16])       // the sky's colour
        }
    }

    @Test("The plasma orb packs Ion's parameters, two volumes and three colours")
    func plasmaLayout() {
        let animator = PlasmaAnimator()
        animator.advance(frame(0))
        animator.withUniforms { uniforms in
            #expect(uniforms.count == PlasmaAnimator.uniformCount)
            #expect(uniforms[PlasmaAnimator.Parameter.camDist.rawValue] == 7)
            #expect(uniforms[PlasmaAnimator.Parameter.coreGain.rawValue] == 0)   // no nucleus, as on the page
            #expect(Array(uniforms.suffix(3)) == [1, 1, 1])                       // white tint
        }
    }

    /// How far the cloud orb's flow clock moves in a second.
    private func flow(_ state: OrbState, _ activity: OrbActivity) -> Float {
        let animator = CloudAnimator(palette: .cloud)
        var start: Float = 0
        animator.advance(frame(0, state, activity: activity, snap: true))
        animator.withUniforms { start = $0[0] }
        for step in 1...60 { animator.advance(frame(Double(step) / 60, state, activity: activity)) }
        return animator.withUniforms { $0[0] } - start
    }

    @Test("The flow clock only moves forward, faster while thinking")
    func clock() {
        let idle = flow(.idle, .live), thinking = flow(.thinking, .live)
        #expect(idle > 0)
        #expect(thinking > idle)
    }

    @Test("At rest the orb is nearly still and dim: it doesn't look like it's listening")
    func resting() {
        #expect(flow(.idle, .resting) < flow(.idle, .live) * 0.2)
        let animator = CloudAnimator(palette: .cloud)
        animator.advance(frame(0, activity: .resting, snap: true))
        animator.withUniforms { #expect($0[8] < 0.5) }                     // brightness
    }
}
