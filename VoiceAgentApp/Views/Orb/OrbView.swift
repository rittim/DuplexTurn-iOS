//
//  OrbView.swift
//  VoiceAgentApp
//
//  The orb in the middle of the screen.
//

import MetalKit
import SwiftUI

// MARK: - OrbView

/// The orb: its look (cloud, sky or plasma), its state following the conversation, and the voices moving it.
///
/// While the user talks their voice drives it; while the agent talks, the agent's does; otherwise it makes up its
/// own motion. It pauses whenever the app isn't in front, and with Reduce Motion on it holds still (redrawn only when
/// something changes). Drawing is `OrbRenderer`'s, in Metal, outside SwiftUI's update cycle.
struct OrbView: UIViewRepresentable {

    var style: OrbStyle
    var state: OrbState
    var palette: OrbPalette
    /// Awake in a conversation, on standby, or at rest.
    var activity: OrbActivity
    /// Polled every frame: live volumes, or `nil` to let the orb breathe by itself.
    var volumes: () -> OrbVolumes?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func makeCoordinator() -> OrbRenderer? { OrbRenderer() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero)
        context.coordinator?.configure(view)
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {
        guard let renderer = context.coordinator else { return }
        renderer.style = style
        renderer.state = state
        renderer.palette = palette
        renderer.activity = activity
        renderer.holdsStill = reduceMotion
        renderer.volumes = volumes

        // Animate only in front and without Reduce Motion; otherwise draw on demand, once per change.
        let animates = scenePhase == .active && !reduceMotion
        view.enableSetNeedsDisplay = !animates
        view.isPaused = !animates
        if !animates { view.setNeedsDisplay() }
    }
}

#Preview("Orb styles", traits: .fixedLayout(width: 402, height: 200)) {
    HStack(spacing: 8) {
        ForEach(OrbStyle.allCases) { style in
            OrbView(style: style, state: .speaking, palette: .mira, activity: .live, volumes: { nil })
                .frame(width: 124, height: 124)
        }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(.black)
}
