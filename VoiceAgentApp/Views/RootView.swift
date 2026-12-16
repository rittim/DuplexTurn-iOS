//
//  RootView.swift
//  VoiceAgentApp
//
//  The top bar, and under it the conversation with Nova.
//

import SwiftUI
import UIKit

// MARK: - RootView

/// The app's one window: the top bar (the transcript, the name, settings) over the voice screen, and the settings
/// sheet.
struct RootView: View {

    @Bindable var model: RootViewModel

    /// Folded like a book (iPhone Duo): the title would sit in the fold, so it's left out.
    @State private var isFoldedLikeABook = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar {
                RoundGlassButton(label: "Transcript", action: { model.conversation.isTranscriptPresented = true }) {
                    TranscriptGlyph()
                }
            } center: {
                VStack(spacing: 1) {
                    HStack(spacing: 7) {
                        DuplexTurnMark(size: 15)
                        Text(verbatim: "DuplexTurn")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(Theme.primaryText)
                    }
                    if model.conversation.characterName != AgentCharacter.fallbackName {
                        Text(model.conversation.characterName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Theme.secondaryText)
                    }
                }
                .lineLimit(1)
                .opacity(isFoldedLikeABook ? 0 : 1)
            } onSettings: {
                model.isSettingsPresented = true
            }

            ConversationScreen(model: model.conversation)
                .frame(maxHeight: .infinity)
        }
        .background(Theme.background.ignoresSafeArea())
        .onGeometryChange(for: Bool.self) { Fold($0).isVertical } action: { isFoldedLikeABook = $0 }
        .onChange(of: model.isBusy) { _, busy in
            UIApplication.shared.isIdleTimerDisabled = busy && model.settings.keepScreenAwake
        }
        .sheet(isPresented: $model.isSettingsPresented) {
            SettingsSheet(model: SettingsViewModel(settings: model.settings), root: model)
        }
    }
}

#Preview {
    RootView(model: .preview())
}
