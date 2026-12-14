//
//  DebugLaunchOptions.swift
//  VoiceAgentApp
//
//  Launch arguments for testing a conversation end to end without anyone speaking.
//

import Foundation

// MARK: - DebugLaunchOptions

/// Switches for automated testing, read from launch arguments (which land in `UserDefaults`' argument domain).
/// Debug builds only: in a release build every one is off.
///
/// ```text
/// -DuplexTurnMicrophoneFile /path/to/speech.wav   a recording speaks instead of the mic, once the conversation is ready
///                                            (a relative path is in the app's Documents, for a real phone)
/// -DuplexTurnMuteOutput YES                       replies play silently (timing, tags and reports unchanged)
/// -DuplexTurnAutoStart YES                        starts a conversation at launch
/// -DuplexTurnSheet transcript|settings            opens a sheet at launch (screenshots)
/// -DuplexTurnDiagnostics YES                      logs playback timings to Documents/diagnostics (PlaybackDiagnostics)
/// ```
nonisolated enum DebugLaunchOptions {

    #if DEBUG
    static var microphoneFile: URL? {
        UserDefaults.standard.string(forKey: "DuplexTurnMicrophoneFile").map { path in
            path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL.documentsDirectory.appending(path: path)
        }
    }
    static var mutesOutput: Bool { UserDefaults.standard.bool(forKey: "DuplexTurnMuteOutput") }
    static var autoStart: Bool { UserDefaults.standard.bool(forKey: "DuplexTurnAutoStart") }
    static var sheet: String? { UserDefaults.standard.string(forKey: "DuplexTurnSheet") }
    static var diagnostics: Bool { UserDefaults.standard.bool(forKey: "DuplexTurnDiagnostics") }
    #else
    static let microphoneFile: URL? = nil
    static let mutesOutput = false
    static let autoStart = false
    static let sheet: String? = nil
    static let diagnostics = false
    #endif
}
