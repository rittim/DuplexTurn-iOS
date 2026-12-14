//
//  OrbPalette.swift
//  VoiceAgentApp
//
//  Each character's colours, as the web page's orb has them.
//

import SwiftUI

// MARK: - OrbPalette

/// The orb's filament colours for one character: near the middle (`inner`) and at the glass (`arc`).
/// The values are the web page's (`web/components/orb.tsx`), in sRGB.
nonisolated struct OrbPalette: Hashable, Sendable {

    var inner: SIMD3<Float>
    var arc: SIMD3<Float>

    // MARK: Characters

    static let mira = OrbPalette(inner: 0xA78BFA, arc: 0x5A5CFF)     // violet
    static let aria = OrbPalette(inner: 0xF9A8D4, arc: 0xE0367A)     // rose
    static let kai = OrbPalette(inner: 0x67E8F9, arc: 0x0E8FD6)      // cyan
    static let rex = OrbPalette(inner: 0xFCD34D, arc: 0xF05A14)      // amber
    static let nova = OrbPalette(inner: 0xFCA5A5, arc: 0xDC2626)     // scarlet

    /// The palette for a voice. Any other voice speaks as Mira, the default.
    static func forVoice(_ voice: String) -> OrbPalette {
        switch voice {
        case "aria": .aria
        case "kai": .kai
        case "rex": .rex
        case "nova": .nova
        default: .mira
        }
    }

    // MARK: SwiftUI

    var innerColor: Color { Color(.sRGB, red: Double(inner.x), green: Double(inner.y), blue: Double(inner.z)) }
    var arcColor: Color { Color(.sRGB, red: Double(arc.x), green: Double(arc.y), blue: Double(arc.z)) }

    // MARK: Init

    init(inner: SIMD3<Float>, arc: SIMD3<Float>) {
        self.inner = inner; self.arc = arc
    }

    private init(inner: UInt32, arc: UInt32) {
        self.init(inner: Self.rgb(inner), arc: Self.rgb(arc))
    }

    private static func rgb(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float((hex >> 16) & 0xFF), Float((hex >> 8) & 0xFF), Float(hex & 0xFF)) / 255
    }
}
