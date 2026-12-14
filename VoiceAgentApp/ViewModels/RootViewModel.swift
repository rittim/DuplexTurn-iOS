//
//  RootViewModel.swift
//  VoiceAgentApp
//
//  The app's one screen: a conversation with Nova, and the settings.
//

import Foundation
import Observation

// MARK: - RootViewModel

/// Holds the conversation and the settings sheet's state.
@Observable
final class RootViewModel {

    // MARK: State

    let settings: AppSettings
    let conversation: ConversationViewModel

    var isSettingsPresented = false

    // MARK: Init

    init(settings: AppSettings, conversation: ConversationViewModel) {
        self.settings = settings
        self.conversation = conversation
    }

    // MARK: Derived

    /// A conversation is open (the screen stays on while one is, if the user wants).
    var isBusy: Bool { conversation.isActive }

    // MARK: Intents

    /// Starts a conversation (debug launch option).
    func startConversation() {
        conversation.start()
    }

    /// The server's address changed in Settings: the conversation reconnects to the new one.
    func serverChanged() async {
        await conversation.serverChanged()
    }
}
