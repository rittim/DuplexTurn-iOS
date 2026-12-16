//
//  Theme.swift
//  VoiceAgentApp
//
//  The app's colours and measures, in one place.
//

import SwiftUI

// MARK: - Theme

/// The look: a black night, white type at a few strengths, round glass controls, and the orb in the middle.
enum Theme {

    // MARK: Colours

    static let background = Color.black

    static let primaryText = Color.white
    static let secondaryText = Color.white.opacity(0.62)
    static let tertiaryText = Color.white.opacity(0.42)

    /// The user's bubbles in the transcript.
    static let userBubble = Color.white.opacity(0.12)
    /// The agent's cards in the transcript.
    static let agentCard = Color.white.opacity(0.05)
    static let hairline = Color.white.opacity(0.10)
    /// The lit segment of a switcher.
    static let selection = Color.white.opacity(0.18)

    /// The accent: DuplexTurn coral (matches the asset catalog's AccentColor). `Color.accentColor` would follow the
    /// app's white tint instead.
    static let accent = Color(.sRGB, red: 240 / 255, green: 91 / 255, blue: 47 / 255)
    static let coral = Color(.sRGB, red: 224 / 255, green: 71 / 255, blue: 27 / 255)
    static let lilac = Color(.sRGB, red: 233 / 255, green: 228 / 255, blue: 255 / 255)

    /// Muted.
    static let muted = Color(.sRGB, red: 1, green: 69 / 255, blue: 58 / 255)

    /// The tuning view's thresholds (the classic page's orange).
    static let threshold = Color(.sRGB, red: 251 / 255, green: 146 / 255, blue: 60 / 255)

    /// Live translation's speakers, each in its own colour (the web page's: sky, rose, amber, emerald, violet,
    /// orange), then round again.
    static func speaker(_ number: Int) -> SpeakerColour {
        speakerPalette[(max(number, 1) - 1) % speakerPalette.count]
    }

    private static let speakerPalette = [
        SpeakerColour(text: Color(hex: 0x7DD3FC), fill: Color(hex: 0x38BDF8)),
        SpeakerColour(text: Color(hex: 0xFDA4AF), fill: Color(hex: 0xFB7185)),
        SpeakerColour(text: Color(hex: 0xFCD34D), fill: Color(hex: 0xFBBF24)),
        SpeakerColour(text: Color(hex: 0x6EE7B7), fill: Color(hex: 0x34D399)),
        SpeakerColour(text: Color(hex: 0xC4B5FD), fill: Color(hex: 0xA78BFA)),
        SpeakerColour(text: Color(hex: 0xFDBA74), fill: Color(hex: 0xFB923C)),
    ]

    /// A speaker's label colour, and the stronger one its chip is tinted with.
    struct SpeakerColour {
        var text: Color
        var fill: Color
    }

    // MARK: Measures

    enum Metrics {
        /// The orb's diameter.
        static let orb: CGFloat = 216
        /// The round buttons: the top ones, and the bottom bar's (and the pill's height).
        static let topButton: CGFloat = 48
        static let bottomControl: CGFloat = 58
        /// The widest the bottom controls get, on a wide screen (an open iPhone Duo, an iPad).
        static let controlsWidth: CGFloat = 560
        /// Side margins.
        static let margin: CGFloat = 20
    }

    // MARK: Motion

    enum Motion {
        static let layout = Animation.spring(response: 0.5, dampingFraction: 0.86)
        static let snappy = Animation.spring(response: 0.32, dampingFraction: 0.78)
    }
}

// MARK: - Color

private extension Color {
    /// An sRGB colour from `0xRRGGBB`.
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

// MARK: - PressableButtonStyle

/// Shrinks a little under the finger.
struct PressableButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.93 : 1)
            .animation(Theme.Motion.snappy, value: configuration.isPressed)
    }
}

// MARK: - Adaptive Glass (iOS 26+ Liquid Glass / iOS 18–25 frosted fallback)

extension View {
    /// Applies interactive Liquid Glass on iOS 26+ and falls back to dark frosted glass on iOS 18–25.
    @ViewBuilder
    func adaptiveGlass<S: InsettableShape>(in shape: S, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            if let tint {
                self.glassEffect(.regular.tint(tint).interactive(), in: shape)
            } else {
                self.glassEffect(.regular.interactive(), in: shape)
            }
        } else {
            self.fallbackGlass(in: shape, tint: tint)
        }
        #else
        self.fallbackGlass(in: shape, tint: tint)
        #endif
    }

    private func fallbackGlass<S: InsettableShape>(in shape: S, tint: Color?) -> some View {
        self
            .background {
                shape.fill(.ultraThinMaterial)
                    .overlay {
                        if let tint {
                            shape.fill(tint.opacity(0.28))
                        }
                    }
            }
            .overlay {
                shape.strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
            }
            .clipShape(shape)
    }
}
