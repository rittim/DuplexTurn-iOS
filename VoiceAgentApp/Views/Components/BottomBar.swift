//
//  BottomBar.swift
//  VoiceAgentApp
//
//  The controls at the bottom: a status pill, and the round buttons beside it.
//

import SwiftUI

// MARK: - BottomBar

/// A pill, then mute, then the white button. Before a conversation the pill picks who to talk to and the white button
/// starts; during one the pill says what's happening (tap it for the transcript) and the white button ends. Mute is
/// there throughout: muted before Start, the conversation starts muted.
struct BottomBar: View {

    @Bindable var model: ConversationViewModel

    var body: some View {
        HStack(spacing: 10) {
            if model.isActive {
                Button { model.isTranscriptPresented = true } label: {
                    StatusPill(phase: model.phase, text: model.status, isMuted: model.isMuted)
                }
                .buttonStyle(PressableButtonStyle())
                .accessibilityHint(Text("Shows the transcript"))
            } else {
                CharacterMenu(model: model)
            }

            MuteButton(isMuted: model.isMuted, isInConversation: model.isActive, action: model.toggleMute)

            WhiteCircleButton(symbol: model.isActive ? "xmark" : "waveform",
                              label: model.isActive ? "End" : "Start talking",
                              action: model.isActive ? model.end : model.start)
        }
        .padding(.horizontal, Theme.Metrics.margin)
        .animation(Theme.Motion.snappy, value: model.isActive)
    }
}

// MARK: - StatusPill

/// What's happening, in a word or two, with an icon that moves while something is.
struct StatusPill: View {

    var phase: ConversationPhase
    var text: String
    var isMuted: Bool

    var body: some View {
        HStack(spacing: 12) {
            icon
                .font(.body.weight(.semibold))
                .frame(width: 24)
            Text(text)
                .font(.body.weight(.medium))
                .lineLimit(1)
                .contentTransition(.opacity)
            Spacer(minLength: 0)
        }
        .foregroundStyle(isMuted ? Theme.muted : Theme.primaryText.opacity(0.88))
        .padding(.horizontal, 20)
        .frame(height: Theme.Metrics.bottomControl)
        .frame(maxWidth: .infinity)
        .adaptiveGlass(in: Capsule())
        .animation(.easeInOut(duration: 0.2), value: text)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    @ViewBuilder
    private var icon: some View {
        if isMuted {
            Image(systemName: "mic.slash.fill")
        } else {
            switch phase {
            case .connecting:
                ProgressView().controlSize(.small).tint(.white)
            case .standby:
                Image(systemName: "ear")
            case .listening, .barge, .off:
                Image(systemName: "waveform")
                    .symbolEffect(.variableColor.iterative.dimInactiveLayers, isActive: phase == .listening)
            case .thinking, .lookup:
                Image(systemName: "sparkles")
                    .symbolEffect(.pulse, isActive: true)
            case .speaking:
                Image(systemName: "speaker.wave.2.fill")
                    .symbolEffect(.variableColor.iterative, isActive: true)
            }
        }
    }
}

// MARK: - CharacterMenu

/// Before a conversation: who to talk to, as a pill that opens the characters.
struct CharacterMenu: View {

    @Bindable var model: ConversationViewModel

    var body: some View {
        Menu {
            Picker(selection: Binding(get: { model.voice }, set: model.selectVoice)) {
                ForEach(model.characters) { character in
                    Text(character.name).tag(character.voice)
                }
            } label: {
                Text("Voice")
            }
        } label: {
            HStack(spacing: 10) {
                Circle()
                    .fill(model.palette.arcColor.gradient)
                    .frame(width: 12, height: 12)
                    .frame(width: 20)
                Text(model.status)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                if model.characters.count > 1 {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            .foregroundStyle(Theme.primaryText.opacity(0.88))
            .padding(.horizontal, 16)
            .frame(height: Theme.Metrics.bottomControl)
            .frame(maxWidth: .infinity)
            .adaptiveGlass(in: Capsule())
            .contentShape(.capsule)
        }
        .disabled(model.characters.count < 2)
        .accessibilityLabel(Text("Voice: \(model.characterName)"))
    }
}

// MARK: - MuteButton

/// Mutes the mic: glass when live, red when muted. Before a conversation it sets how the next one starts.
struct MuteButton: View {

    var isMuted: Bool
    var isInConversation: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isMuted ? "mic.slash.fill" : "mic.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Theme.Metrics.bottomControl, height: Theme.Metrics.bottomControl)
                .adaptiveGlass(in: Circle(), tint: isMuted ? Theme.muted : nil)
                .contentShape(.circle)
        }
        .buttonStyle(PressableButtonStyle())
        .sensoryFeedback(.selection, trigger: isMuted)
        .accessibilityLabel(Text(isMuted ? "Unmute" : "Mute"))
        .accessibilityHint(isInConversation ? Text("") : Text("Sets whether the next conversation starts muted"))
    }
}

// MARK: - WhiteCircleButton

/// The bar's main button: white, with a black symbol (start, or end).
struct WhiteCircleButton: View {

    var symbol: String
    var label: LocalizedStringKey
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.black)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: Theme.Metrics.bottomControl, height: Theme.Metrics.bottomControl)
                .background(.white, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(Text(label))
    }
}
