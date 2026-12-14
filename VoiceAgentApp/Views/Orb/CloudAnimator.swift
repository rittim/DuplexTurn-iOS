//
//  CloudAnimator.swift
//  VoiceAgentApp
//
//  The cloud orb's motion: calm at rest, restless while thinking, rising and swelling with the voices.
//

import Foundation

// MARK: - CloudAnimator

/// Steps the cloud orb's parameters frame by frame and packs them for its shader (`CloudOrb.metal`).
///
/// - The flow is a rate integrated into a clock: the clouds drift faster while the agent thinks or speaks, slower on
///   standby, and never jump.
/// - The agent's voice lifts the cloud tops; the user's voice swells the ball; thinking adds a shimmer.
/// - Everything glides on critically damped springs, so a change of state is a change of weather, not a cut.
/// - Out of a conversation it rests: dim and nearly still, so it never looks like it's listening.
final class CloudAnimator: OrbAnimating {

    // MARK: Palettes

    /// The sky above the clouds, the cloud tops in full light, and the bank further down.
    struct Palette {
        var top: SIMD3<Float>
        var band: SIMD3<Float>
        var bottom: SIMD3<Float>

        /// Greys: a moonlit cloud bank.
        static let cloud = Palette(top: [0.15, 0.15, 0.16], band: [0.95, 0.95, 0.95], bottom: [0.56, 0.56, 0.57])
        /// Daylight: a blue sky over white cloud.
        static let sky = Palette(top: [0.08, 0.30, 0.78], band: [0.97, 0.98, 1.0], bottom: [0.50, 0.70, 0.95])
    }

    /// The shader's uniform count (`cloud::Uniform::count`).
    static let uniformCount = 18

    // MARK: State

    private let palette: Palette
    private var clock = Double.random(in: 0..<500)
    private var speed = Spring(1)
    private var horizon = Spring(0.1)
    private var roughness = Spring(0.9)
    private var warp = Spring(0.55)
    private var softness = Spring(0.07)
    private var shimmer = Spring(0)
    private var brightness = Spring(1)
    private var pulse: Float = 0
    private var volumeOut: Float = 0.3
    private var lastTime: Double?
    private var uniforms = [Float](repeating: 0, count: CloudAnimator.uniformCount)

    init(palette: Palette) {
        self.palette = palette
    }

    // MARK: OrbAnimating

    func advance(_ frame: OrbFrame) {
        let dt = Float(min(max(frame.time - (lastTime ?? frame.time), 0), 0.1))
        let snap = frame.snap || lastTime == nil
        lastTime = frame.time

        // Volumes, eased: the agent's (or the state's made-up one) lifts the tops; the user's swells the ball.
        let synthetic = synthesizedVolumes(frame.state, at: frame.time)
        let k = snap ? 1 : 1 - exp(-dt * 10)
        volumeOut += ((frame.volumes?.output ?? synthetic.output) - volumeOut) * k
        pulse += ((frame.volumes?.input ?? 0) * 0.06 - pulse) * k

        // Each state's weather.
        let (targetSpeed, targetRoughness, targetWarp, targetShimmer): (Float, Float, Float, Float) =
            switch frame.state {
            case .idle: (1.0, 0.9, 0.55, 0)
            case .thinking: (2.6, 1.15, 0.95, 1)
            case .speaking: (1.7, 1.0, 0.7, 0)
            }
        let (activitySpeed, activityBrightness): (Float, Float) = switch frame.activity {
            case .live: (targetSpeed, 1 + 0.06 * volumeOut)
            case .standby: (0.35, 0.55)
            case .resting: (0.12, 0.42)
            }
        speed.move(toward: activitySpeed, dt: dt, snap: snap)
        horizon.move(toward: 0.02 + 0.32 * volumeOut, dt: dt, snap: snap)
        roughness.move(toward: targetRoughness, dt: dt, snap: snap)
        warp.move(toward: targetWarp, dt: dt, snap: snap)
        softness.move(toward: frame.state == .thinking ? 0.1 : 0.07, dt: dt, snap: snap)
        shimmer.move(toward: targetShimmer, dt: dt, snap: snap)
        brightness.move(toward: activityBrightness, dt: dt, snap: snap)
        clock += Double(dt * speed.value)

        uniforms[0] = Float(clock.truncatingRemainder(dividingBy: 20_000))
        uniforms[1] = 0.94                            // radius: leaves room for the swell and the anti-aliased edge
        uniforms[2] = pulse
        uniforms[3] = horizon.value
        uniforms[4] = roughness.value
        uniforms[5] = warp.value
        uniforms[6] = softness.value
        uniforms[7] = shimmer.value
        uniforms[8] = brightness.value
        for (offset, color) in [palette.top, palette.band, palette.bottom].enumerated() {
            uniforms[9 + offset * 3] = color.x
            uniforms[10 + offset * 3] = color.y
            uniforms[11 + offset * 3] = color.z
        }
    }

    func withUniforms<Result>(_ body: (UnsafeBufferPointer<Float>) -> Result) -> Result {
        uniforms.withUnsafeBufferPointer(body)
    }
}
