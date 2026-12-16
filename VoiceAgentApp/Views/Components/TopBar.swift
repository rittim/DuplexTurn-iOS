//
//  TopBar.swift
//  VoiceAgentApp
//
//  The top of the screen: a round button on each side, and a title between them.
//

import SwiftUI

// MARK: - TopBar

/// A button on the left (the transcript), a title in the middle, settings on the right.
struct TopBar<Leading: View, Center: View>: View {

    @ViewBuilder var leading: Leading
    @ViewBuilder var center: Center
    var onSettings: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            leading
                .frame(width: Theme.Metrics.topButton, height: Theme.Metrics.topButton)
            Spacer(minLength: 0)
            center
            Spacer(minLength: 0)
            RoundGlassButton(label: "Settings", action: onSettings) { SettingsGlyph() }
        }
        .padding(.horizontal, Theme.Metrics.margin)
        .padding(.top, 6)
    }
}

// MARK: - RoundGlassButton

/// A round glass button with a drawn glyph.
struct RoundGlassButton<Glyph: View>: View {

    var label: LocalizedStringKey
    var size: CGFloat = Theme.Metrics.topButton
    var action: () -> Void
    @ViewBuilder var glyph: Glyph

    var body: some View {
        Button(action: action) {
            glyph
                .foregroundStyle(Theme.primaryText)
                .frame(width: size, height: size)
                .adaptiveGlass(in: Circle())
                .contentShape(.circle)
        }
        .buttonStyle(PressableButtonStyle())
        .accessibilityLabel(Text(label))
    }
}

// MARK: - Glyphs

/// Two lines, the lower one shorter: the conversation as text.
struct TranscriptGlyph: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Capsule().frame(width: 20, height: 2.4)
            Capsule().frame(width: 13, height: 2.4)
        }
        .frame(width: 20, alignment: .leading)
        .accessibilityHidden(true)
    }
}

/// Two sliders: the settings.
struct SettingsGlyph: View {
    var body: some View {
        VStack(spacing: 6) {
            slider(knob: 0.68)
            slider(knob: 0.32)
        }
        .frame(width: 22)
        .accessibilityHidden(true)
    }

    private func slider(knob: CGFloat) -> some View {
        ZStack {
            Capsule().frame(height: 2.2)
            GeometryReader { proxy in
                Circle()
                    .strokeBorder(lineWidth: 2.2)
                    .background(Circle().fill(.black))
                    .frame(width: 8, height: 8)
                    .position(x: proxy.size.width * knob, y: proxy.size.height / 2)
            }
        }
        .frame(height: 8)
    }
}

/// The DuplexTurn overlapping two-circle Venn mark (lilac + coral + luminous overlap).
struct DuplexTurnMark: View {
    var size: CGFloat = 16

    var body: some View {
        Canvas { ctx, canvasSize in
            let r = canvasSize.height / 2
            let cy = r
            let left = Path(ellipseIn: CGRect(x: 0, y: 0, width: r * 2, height: r * 2))
            let right = Path(ellipseIn: CGRect(x: canvasSize.width - r * 2, y: 0, width: r * 2, height: r * 2))
            ctx.fill(left, with: .color(Theme.lilac))
            ctx.fill(right, with: .color(Theme.coral))
            ctx.clip(to: left)
            ctx.fill(right, with: .color(.white))
        }
        .frame(width: size * 1.6, height: size)
        .accessibilityHidden(true)
    }
}

#Preview {
    TopBar {
        RoundGlassButton(label: "Transcript", action: {}) { TranscriptGlyph() }
    } center: {
        HStack(spacing: 7) {
            DuplexTurnMark(size: 15)
            Text(verbatim: "DuplexTurn").font(.headline)
        }
    } onSettings: {}
    .frame(maxHeight: .infinity, alignment: .top)
    .background(.black)
}
