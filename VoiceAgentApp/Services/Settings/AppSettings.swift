//
//  AppSettings.swift
//  VoiceAgentApp
//
//  What the app remembers between launches.
//

import Foundation
import Observation

// MARK: - AppSettings

/// The user's choices, kept in `UserDefaults`.
@Observable
final class AppSettings {

    // MARK: Keys

    private enum Key {
        static let server = "duplexturn_server"
        static let voice = "duplexturn_voice"
        static let microphone = "duplexturn_mic"
        static let leadIn = "duplexturn_lead_in_ms"
        static let voiceProcessing = "duplexturn_voice_processing"
        static let keepAwake = "duplexturn_keep_awake"
        static let haptics = "duplexturn_haptics"
        static let orbStyle = "duplexturn_visualizer"
        static let captions = "duplexturn_captions"
    }

    // MARK: Defaults

    /// The playback jitter buffer: 250 ms of reply audio in hand before it plays, so a late chunk isn't a cut-out.
    static let defaultLeadInMilliseconds: Double = 250
    static let leadInRange: ClosedRange<Double> = 40...600

    // MARK: Settings

    /// The DuplexTurn server address, as the user typed it.
    var serverAddress: String { didSet { defaults.set(serverAddress, forKey: Key.server) } }
    /// The picked voice (and character); `nil` for the server's default.
    var voice: String? { didSet { defaults.set(voice, forKey: Key.voice) } }
    /// The picked microphone's id; `nil` for the system's choice.
    var microphoneID: String? { didSet { defaults.set(microphoneID, forKey: Key.microphone) } }
    /// The start buffer before a reply plays, in milliseconds.
    var leadInMilliseconds: Double { didSet { defaults.set(leadInMilliseconds, forKey: Key.leadIn) } }
    /// Echo cancellation, noise suppression and gain control (and the Mic Mode picker).
    var voiceProcessing: Bool { didSet { defaults.set(voiceProcessing, forKey: Key.voiceProcessing) } }
    /// Keeps the screen on while a conversation is open.
    var keepScreenAwake: Bool { didSet { defaults.set(keepScreenAwake, forKey: Key.keepAwake) } }
    var haptics: Bool { didSet { defaults.set(haptics, forKey: Key.haptics) } }
    /// The orb's look.
    var orbStyle: OrbStyle { didSet { defaults.set(orbStyle.rawValue, forKey: Key.orbStyle) } }
    /// Captions under the orb: the words as they're said.
    var showsCaptions: Bool { didSet { defaults.set(showsCaptions, forKey: Key.captions) } }

    // MARK: Derived

    /// The server, or the home one if the address doesn't parse.
    var endpoint: ServerEndpoint { ServerEndpoint(string: serverAddress) ?? .home }

    // MARK: Init

    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        serverAddress = defaults.string(forKey: Key.server) ?? ServerEndpoint.home.baseURL.absoluteString
        voice = defaults.string(forKey: Key.voice)
        microphoneID = defaults.string(forKey: Key.microphone)
        leadInMilliseconds = defaults.object(forKey: Key.leadIn) as? Double ?? Self.defaultLeadInMilliseconds
        voiceProcessing = defaults.object(forKey: Key.voiceProcessing) as? Bool ?? true
        keepScreenAwake = defaults.object(forKey: Key.keepAwake) as? Bool ?? true
        haptics = defaults.object(forKey: Key.haptics) as? Bool ?? true
        orbStyle = defaults.string(forKey: Key.orbStyle).flatMap(OrbStyle.init(rawValue:)) ?? .cloud
        showsCaptions = defaults.object(forKey: Key.captions) as? Bool ?? true
    }
}
