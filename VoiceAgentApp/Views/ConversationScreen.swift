//
//  ConversationScreen.swift
//  VoiceAgentApp
//
//  Talking with Nova: centered live words over a full-bleed bottom-edge chromatic voice glow
//  (inspired by libraries.dev/voice), with Liquid Glass controls floating in the light.
//

import SwiftUI

// MARK: - ConversationScreen

/// The voice screen. Pure OLED black with a 60 fps Metal volumetric glow rising from the bottom
/// bezel in sync with your voice (and sweeping side-to-side while thinking), centered editorial
/// live captions, and Liquid Glass controls resting above the glow.
struct ConversationScreen: View {

    @Bindable var model: ConversationViewModel

    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack(alignment: .bottom) {
            VoiceGlowView(
                phase: model.phase,
                activity: model.orbActivity,
                style: model.settings.orbStyle,
                bargeCount: model.bargeCount,
                volumes: { model.orbVolumes() }
            )
            .ignoresSafeArea(edges: .bottom)

            GeometryReader { proxy in
                switch Fold(proxy) {
                case .none:
                    flatLayout(size: proxy.size)
                case .vertical(let fold):
                    bookLayout(fold: fold, size: proxy.size)
                case .horizontal(let fold):
                    laptopLayout(fold: fold, size: proxy.size)
                }
            }
        }
        .animation(.smooth(duration: 0.35), value: model.note)
        .animation(.smooth(duration: 0.45), value: model.isActive)
        .task { await model.onAppear() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.onBecameActive() }
        }
        .sensoryFeedback(trigger: model.connection) { _, new in
            guard model.settings.haptics else { return nil }
            return switch new {
            case .on: .start
            case .off: .stop
            case .connecting: nil
            }
        }
        .sensoryFeedback(trigger: model.bargeCount) { _, _ in model.settings.haptics ? .impact(weight: .light) : nil }
        .sheet(isPresented: $model.isTranscriptPresented) {
            TranscriptSheet(lines: model.transcript, characterName: model.characterName)
        }
    }

    // MARK: Layouts

    /// Standard full-bleed phone layout: calm centered words, Liquid Glass controls floating over the bottom glow.
    private func flatLayout(size: CGSize) -> some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            editorialStage
                .padding(.horizontal, Theme.Metrics.margin + 10)
            Spacer(minLength: 24)
            controls
        }
        .frame(width: size.width, height: size.height)
    }

    /// Folded like a book (iPhone Duo): quiet state title on the leading page, words and controls on the trailing page.
    private func bookLayout(fold: ClosedRange<CGFloat>, size: CGSize) -> some View {
        let leading = fold.lowerBound, trailing = max(0, size.width - fold.upperBound)
        return HStack(spacing: 0) {
            VStack(spacing: 10) {
                phaseBadge
                Text(model.characterName)
                    .font(.largeTitle.weight(.medium))
                    .foregroundStyle(Theme.primaryText.opacity(0.9))
            }
            .frame(width: leading, height: size.height)
            Color.clear
                .frame(width: fold.upperBound - fold.lowerBound)
            VStack(spacing: 0) {
                Spacer(minLength: 16)
                editorialStage
                    .padding(.horizontal, Theme.Metrics.margin + 8)
                Spacer(minLength: 16)
                controls
            }
            .frame(width: trailing, height: size.height)
        }
    }

    /// Propped like a laptop (iPhone Duo): words on the top half, controls on the steady bottom half.
    private func laptopLayout(fold: ClosedRange<CGFloat>, size: CGSize) -> some View {
        let top = fold.lowerBound, bottom = max(0, size.height - fold.upperBound)
        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                Spacer(minLength: 8)
                editorialStage
                    .padding(.horizontal, Theme.Metrics.margin + 8)
                Spacer(minLength: 8)
            }
            .frame(width: size.width, height: top)
            Color.clear
                .frame(height: fold.upperBound - fold.lowerBound)
            VStack(spacing: 0) {
                Spacer(minLength: 8)
                controls
                Spacer(minLength: 8)
            }
            .frame(width: size.width, height: bottom)
        }
    }

    // MARK: Parts

    /// Center stage: subtle phase eyebrow + live fade-in captions (or a calm idle greeting before Start).
    private var editorialStage: some View {
        VStack(spacing: 18) {
            if model.isActive {
                phaseBadge
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))

                ZStack {
                    CaptionView(caption: model.caption)
                    if model.caption == nil {
                        Text(activePlaceholder)
                            .font(.title2.weight(.regular))
                            .foregroundStyle(Theme.tertiaryText)
                            .multilineTextAlignment(.center)
                            .contentTransition(.opacity)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.25), value: model.caption == nil)
                .animation(.easeInOut(duration: 0.25), value: activePlaceholder)
            } else {
                VStack(spacing: 10) {
                    Text("How can I help?")
                        .font(.title2.weight(.medium))
                        .foregroundStyle(Theme.primaryText.opacity(0.92))
                    if model.note.isEmpty {
                        Text("Tap \(Image(systemName: "waveform")) to talk with \(model.characterName)")
                            .font(.subheadline)
                            .foregroundStyle(Theme.tertiaryText)
                    }
                }
                .multilineTextAlignment(.center)
                .frame(height: CaptionView.visibleHeight, alignment: .center)
                .transition(.opacity.combined(with: .offset(y: 6)))
            }

            if !model.sources.isEmpty {
                SourcesChip(count: model.sources.count) { model.isTranscriptPresented = true }
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
        }
        .animation(.smooth(duration: 0.3), value: model.sources.count)
    }

    /// Minimalist uppercase phase indicator with a soft breathing dot.
    private var phaseBadge: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(phaseDotColor)
                .frame(width: 6, height: 6)
                .shadow(color: phaseDotColor.opacity(0.8), radius: 5)
            Text(phaseEyebrow)
                .font(.caption.weight(.semibold))
                .tracking(1.2)
                .textCase(.uppercase)
                .foregroundStyle(Theme.secondaryText)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.06), in: .capsule)
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5))
        .animation(.easeInOut(duration: 0.25), value: phaseEyebrow)
    }

    private var phaseEyebrow: String {
        if model.isMuted { return String(localized: "Muted") }
        return switch model.phase {
        case .off: model.characterName
        case .connecting: String(localized: "Connecting")
        case .standby: String(localized: "Standby")
        case .listening, .barge: String(localized: "Listening")
        case .thinking: String(localized: "Thinking")
        case .lookup: String(localized: "Searching")
        case .speaking: model.characterName
        }
    }

    private var phaseDotColor: Color {
        if model.isMuted { return Theme.muted }
        return switch model.phase {
        case .off, .standby: Color.white.opacity(0.35)
        case .connecting, .thinking, .lookup: Color(red: 0.62, green: 0.48, blue: 1.0)
        case .listening, .barge: Color(red: 0.22, green: 0.92, blue: 0.86)
        case .speaking: Color(red: 0.95, green: 0.44, blue: 0.78)
        }
    }

    private var activePlaceholder: String {
        if model.isMuted { return String(localized: "Microphone muted") }
        return switch model.phase {
        case .connecting: String(localized: "Connecting…")
        case .thinking, .lookup: String(localized: "Thinking…")
        case .standby: String(localized: "Say \"Hey \(model.wakeName)\"")
        default: String(localized: "Listening…")
        }
    }

    /// Why the last conversation ended (if it did), and the Liquid Glass bottom bar floating over the glow.
    private var controls: some View {
        VStack(spacing: 0) {
            if !model.note.isEmpty, !model.isActive {
                Text(model.note)
                    .font(.footnote)
                    .foregroundStyle(Theme.secondaryText)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, Theme.Metrics.margin + 8)
                    .padding(.bottom, 14)
                    .transition(.opacity)
            }
            BottomBar(model: model)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: Theme.Metrics.controlsWidth)
    }
}

#Preview("Idle") {
    ConversationScreen(model: .preview(.idle))
        .background(.black)
}

#Preview("Speaking") {
    ConversationScreen(model: .preview(.speaking))
        .background(.black)
}

#Preview("Standby") {
    ConversationScreen(model: .preview(.standby))
        .background(.black)
}
