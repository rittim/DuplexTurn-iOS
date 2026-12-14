//
//  VoiceAgentApp.swift
//  VoiceAgentApp
//
//  DuplexTurn iOS: a native full-duplex voice client with sample-accurate playback tagging.
//

import SwiftUI

// MARK: - VoiceAgentApp

/// Full-duplex voice assistant client for DuplexTurn servers. Captures 16 kHz microphone audio tagged with the exact
/// 24 kHz reply sample playing on the speaker so DuplexTurn can separate real barge-ins from speakerphone echo.
@main
struct VoiceAgentApp: App {

    @State private var dependencies = AppDependencies.live()

    var body: some Scene {
        WindowGroup {
            RootView(model: dependencies.root)
                .preferredColorScheme(.dark)
                .tint(.white)
                .task { applyLaunchOptions() }
        }
    }

    /// Debug builds' launch arguments (`DebugLaunchOptions`); nothing in a release build.
    private func applyLaunchOptions() {
        let root = dependencies.root
        if DebugLaunchOptions.autoStart { root.startConversation() }
        switch DebugLaunchOptions.sheet {
        case "transcript": root.conversation.isTranscriptPresented = true
        case "settings": root.isSettingsPresented = true
        default: break
        }
    }
}
