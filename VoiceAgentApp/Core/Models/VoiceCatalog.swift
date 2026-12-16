//
//  VoiceCatalog.swift
//  VoiceAgentApp
//
//  The voices the server offers. Each voice speaks as its own character.
//

import Foundation

// MARK: - VoiceCatalog

/// The voices on offer (`GET /voices`, and again in `ready`), the server's default, and each one's label.
nonisolated struct VoiceCatalog: Sendable, Equatable, Decodable {

    let voices: [String]
    /// The server's default voice.
    let defaultVoice: String?
    /// Each voice's picker entry, `"Mira (mira)"`: the character's name, then the voice.
    let labels: [String: String]

    static let empty = VoiceCatalog(voices: [], defaultVoice: nil, labels: [:])

    private enum CodingKeys: String, CodingKey {
        case voices, labels
        case defaultVoice = "voice"
    }

    init(voices: [String], defaultVoice: String?, labels: [String: String]) {
        self.voices = voices; self.defaultVoice = defaultVoice; self.labels = labels
    }

    init(_ info: ReadyInfo) {
        self.init(voices: info.voices, defaultVoice: info.voice, labels: info.labels)
    }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        voices = try c.decodeIfPresent([String].self, forKey: .voices) ?? []
        defaultVoice = try c.decodeIfPresent(String.self, forKey: .defaultVoice)
        labels = try c.decodeIfPresent([String: String].self, forKey: .labels) ?? [:]
    }

    // MARK: Characters

    /// The characters, in the server's order.
    var characters: [AgentCharacter] {
        voices.map { AgentCharacter(voice: $0, name: AgentCharacter.name(fromLabel: labels[$0], voice: $0)) }
    }

    /// The voice to use: the saved pick if it's still offered, else the server's default, else the first.
    func resolve(saved: String?) -> String? {
        if let saved, voices.contains(saved) { return saved }
        return defaultVoice.flatMap { voices.contains($0) ? $0 : nil } ?? voices.first
    }
}

// MARK: - AgentCharacter

/// A voice and the character it speaks as.
nonisolated struct AgentCharacter: Hashable, Sendable, Identifiable {
    /// The voice's id on the server: `"mira"`.
    let voice: String
    /// The character's name: `"Mira"`.
    let name: String

    var id: String { voice }

    /// The character's name from its picker label: `"Mira (mira)"` → `"Mira"`. Without a label, the voice's id.
    static func name(fromLabel label: String?, voice: String) -> String {
        let text = label ?? voice
        let trimmed = text.replacing(#/\s*\([^)]*\)$/#, with: "")
        return trimmed.isEmpty ? voice : trimmed
    }

    /// Before the voice list arrives, the app talks to "DuplexTurn".
    static let fallbackName = "DuplexTurn"
}
