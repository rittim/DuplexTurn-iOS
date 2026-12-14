//
//  OrbStyle.swift
//  VoiceAgentApp
//
//  The orb's looks, and what they share: the input each frame, and the springs that make it glide.
//

import Foundation

// MARK: - OrbStyle

/// The orb's look, picked in Settings.
nonisolated enum OrbStyle: String, CaseIterable, Identifiable, Sendable {
    /// A ball of grey sky with a bank of cloud: calm and cheap to draw (the default).
    case cloud
    /// The same in daylight blue.
    case sky
    /// The web page's plasma globe, in the character's colours: beautiful, but many times the GPU work.
    case plasma

    var id: String { rawValue }

    var title: String {
        switch self {
        case .cloud: String(localized: "Prism Glow")
        case .sky: String(localized: "Ocean Glow")
        case .plasma: String(localized: "Sunset Glow")
        }
    }

    /// The Metal fragment function that draws it.
    var fragmentFunction: String {
        switch self {
        case .cloud, .sky: "cloudOrbFragment"
        case .plasma: "plasmaOrbFragment"
        }
    }

    /// The most pixels per point it's ever drawn at. Soft clouds look the same at 1.5×; the filaments want 2×.
    var maximumRenderScale: CGFloat {
        switch self {
        case .cloud, .sky: 1.5
        case .plasma: 2
        }
    }
}

// MARK: - OrbActivity

/// How awake the orb is: it should never look like it's listening when it isn't.
nonisolated enum OrbActivity: Sendable, Equatable {
    /// In a conversation: awake, following the voices.
    case live
    /// Wake mode, waiting to be called: dimmer and slower.
    case standby
    /// No conversation: dim and nearly still.
    case resting

    /// The frame rate it needs: a slow orb gains nothing from 60.
    var framesPerSecond: Int { self == .live ? 60 : 30 }
}

// MARK: - OrbFrame

/// Everything an orb needs to draw one frame.
nonisolated struct OrbFrame {
    /// Seconds, on any steady clock.
    var time: Double
    var state: OrbState
    /// Live volumes, or `nil` to let the orb make up its own.
    var volumes: OrbVolumes?
    var palette: OrbPalette
    /// Awake, on standby, or at rest.
    var activity: OrbActivity
    /// Land on the targets at once (Reduce Motion, or the first frame).
    var snap: Bool
}

// MARK: - OrbAnimating

/// Steps an orb's parameters frame by frame and packs them as its shader reads them.
protocol OrbAnimating: AnyObject {
    /// Moves to the frame's time and targets.
    func advance(_ frame: OrbFrame)
    /// The packed uniforms, valid during the call (no copy, no allocation).
    func withUniforms<Result>(_ body: (UnsafeBufferPointer<Float>) -> Result) -> Result
}

// MARK: - Spring

/// A critically damped spring, stepped implicitly (stable at any frame time): it starts at rest and accelerates, so
/// a change of look has no jolt at its start, and it arrives rather than only approaching. OrbKit's runtime uses the
/// same step.
nonisolated struct Spring {
    var value: Float
    var velocity: Float = 0

    init(_ value: Float) { self.value = value }

    mutating func step(toward target: Float, dt: Float, omega: Float = 4) {
        let f = 1 + 2 * dt * omega
        let hoo = dt * omega * omega
        let hhoo = dt * hoo
        let detInverse = 1 / (f + hhoo)
        let next = (f * value + dt * velocity + hhoo * target) * detInverse
        velocity = (velocity + hoo * (target - value)) * detInverse
        value = next
    }

    mutating func snap(to target: Float) { value = target; velocity = 0 }

    mutating func move(toward target: Float, dt: Float, snap: Bool) {
        if snap { self.snap(to: target) } else { step(toward: target, dt: dt) }
    }
}

// MARK: - Volumes

/// Volumes made up from the state when there are no live ones: a slow breath at idle, a restless murmur thinking, a
/// lively voice speaking (OrbKit's synthesis).
nonisolated func synthesizedVolumes(_ state: OrbState, at t: Double) -> (input: Float, output: Float) {
    func clamp01(_ x: Double) -> Float { Float(min(1, max(0, x))) }
    switch state {
    case .idle:
        return (0, 0.3)
    case .speaking:
        return (clamp01(0.65 + sin(t * 4.8) * 0.22), clamp01(0.75 + sin(t * 3.6) * 0.22))
    case .thinking:
        let base = 0.38 + 0.07 * sin(t * 0.7)
        let wander = 0.05 * sin(t * 2.1) * sin(t * 0.37 + 1.2)
        return (clamp01(base + wander), clamp01(0.48 + 0.12 * sin(t * 1.05 + 0.6)))
    }
}
