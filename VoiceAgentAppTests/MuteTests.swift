//
//  MuteTests.swift
//  VoiceAgentAppTests
//
//  The mic mute: set before a conversation or during one, and kept until the user unmutes.
//

import Foundation
import Synchronization
import Testing
@testable import VoiceAgentApp

// MARK: - SpyClient

/// A client that records what the view model asks of it, and plays back whatever events a test sends.
nonisolated final class SpyClient: ConversationClient, @unchecked Sendable {

    let events: AsyncStream<ClientEvent>
    private let continuation: AsyncStream<ClientEvent>.Continuation
    private let calls = Mutex<(starts: Int, mutes: [Bool])>((0, []))

    init() {
        (events, continuation) = AsyncStream.makeStream(of: ClientEvent.self)
    }

    var starts: Int { calls.withLock { $0.starts } }
    var mutes: [Bool] { calls.withLock { $0.mutes } }

    func emit(_ event: ClientEvent) { continuation.yield(event) }

    func start(_ request: ConversationRequest) async {
        calls.withLock { $0.starts += 1 }
    }
    func stop() { continuation.yield(.closed(reason: "")) }
    func setVoice(_ voice: String) {}
    func setWake(_ on: Bool) {}
    func setThreshold(_ name: String, value: String) {}
    func setPreferredInput(id: String?) {}
    func setMuted(_ muted: Bool) { calls.withLock { $0.mutes.append(muted) } }
    var levels: ConversationAudio.Levels { .silent }
}

// MARK: - Tests

@Suite("Mute")
@MainActor
struct MuteTests {

    private func makeModel(_ name: String = #function) -> (ConversationViewModel, SpyClient) {
        let spy = SpyClient()
        let defaults = UserDefaults(suiteName: "MuteTests.\(name)")!
        defaults.removePersistentDomain(forName: "MuteTests.\(name)")
        let model = ConversationViewModel(settings: AppSettings(defaults: defaults), client: spy,
                                          catalogLoader: PreviewCatalogLoader())
        return (model, spy)
    }

    /// Waits (briefly) for the view model to catch up with the client's events.
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    @Test("Muted before Start: the client hears it first, and the conversation shows it")
    func muteBeforeStart() async throws {
        let (model, spy) = makeModel()
        model.toggleMute()
        #expect(model.isMuted)
        #expect(spy.mutes == [true])                    // set before the conversation, so it starts muted

        model.start()
        try await waitUntil { spy.starts == 1 }
        spy.emit(.opened)
        try await waitUntil { model.connection == .on }
        #expect(model.status == "Muted")
    }

    @Test("Mute outlasts the conversation, until the user unmutes")
    func muteIsKept() async throws {
        let (model, spy) = makeModel()
        model.start()
        try await waitUntil { spy.starts == 1 }
        spy.emit(.opened)
        try await waitUntil { model.connection == .on }
        model.toggleMute()

        model.end()
        try await waitUntil { model.connection == .off }
        #expect(model.isMuted)

        model.toggleMute()
        #expect(!model.isMuted)
        #expect(spy.mutes == [true, false])
    }

    @Test("Ending stops everything on screen: a message already in flight shows nothing")
    func endIsFinal() async throws {
        let (model, spy) = makeModel()
        model.start()
        try await waitUntil { spy.starts == 1 }
        spy.emit(.opened)
        try await waitUntil { model.connection == .on }
        #expect(model.orbActivity == .live)

        model.end()
        spy.emit(.message(.partial(text: "late words"), at: 1))      // arrived just after End
        spy.emit(.message(.endpoint(transcript: "late words"), at: 1))
        spy.emit(.playing(true, at: 1))
        try await waitUntil { model.connection == .off }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.phase == .off)
        #expect(model.orbActivity == .resting)
        #expect(model.conversation.log.isEmpty)
        #expect(model.caption == nil)
        #expect(model.status == "Talk to DuplexTurn")
    }

    @Test("Talking while muted says so")
    func talkingWhileMuted() async throws {
        let (model, spy) = makeModel()
        model.toggleMute()
        model.start()
        try await waitUntil { spy.starts == 1 }
        spy.emit(.opened)
        spy.emit(.mutedSpeech)
        try await waitUntil { model.isTalkingWhileMuted }
        #expect(model.status == "You're muted")
    }
}
