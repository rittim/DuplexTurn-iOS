//
//  AppDependencies.swift
//  VoiceAgentApp
//
//  Where the app's objects are made and wired together.
//

import Foundation

// MARK: - AppDependencies

/// The composition root: builds the services once and hands them to the view models. Views never construct services
/// themselves, so previews and tests can swap any of them (see `PreviewSupport.swift`).
@MainActor
final class AppDependencies {

    let settings: AppSettings
    let root: RootViewModel

    init(settings: AppSettings, client: any ConversationClient, catalogLoader: any VoiceCatalogLoading) {
        self.settings = settings
        let conversation = ConversationViewModel(settings: settings, client: client, catalogLoader: catalogLoader)
        self.root = RootViewModel(settings: settings, conversation: conversation)
    }

    /// The real thing: the live client and the server's voice list.
    static func live() -> AppDependencies {
        AppDependencies(settings: AppSettings(), client: DuplexTurnClient(), catalogLoader: VoiceCatalogService())
    }
}
