//
//  PlasmaAnimator.swift
//  VoiceAgentApp
//
//  The plasma orb's motion: every parameter glides between the states' looks, the way OrbKit's runtime does it.
//

import Foundation

// MARK: - PlasmaAnimator

/// Steps the plasma orb's parameters frame by frame and packs them for its shader (`PlasmaOrb.metal`).
///
/// A port of OrbKit's runtime (`core.tsx`), so it moves like the web page's orb:
/// - Each state (idle, thinking, speaking) has a preset; parameters, colours and the flow speed glide to it on
///   critically damped springs.
/// - `speed` and `spin` are rates, integrated into clocks, so changing them never makes the orb jump.
/// - Volumes (the user's voice in, the agent's out) come live from the meters, or are made up from the state.
/// - Out of a conversation it slows and dims, so it never looks like it's listening.
final class PlasmaAnimator: OrbAnimating {

    // MARK: Parameters

    /// The shader's parameters, in uniform order (`ion::Uniform`).
    enum Parameter: Int, CaseIterable {
        case speed, spin, camDist, focal, envRadius, swell, tilt, fils, writhe, writheFreq
        case sharp, soft, whiten, coreGain, tipGain, fill, stepClamp, scatter, exposure, contrast
        case saturation, alphaGain, edge

        /// Ion's defaults (`shdr-13.tsx`).
        var defaultValue: Float {
            switch self {
            case .speed: 1
            case .spin: 0.2
            case .camDist: 7
            case .focal: 2.25
            case .envRadius: 2.6
            case .swell: 0.15
            case .tilt: 0.4
            case .fils: 6
            case .writhe: 0.9
            case .writheFreq: 1.6
            case .sharp: 4
            case .soft: 0.06
            case .whiten: 0.008
            case .coreGain: 1.6
            case .tipGain: 1.8
            case .fill: 0.02
            case .stepClamp: 40
            case .scatter: 0.012
            case .exposure: 11
            case .contrast: 1
            case .saturation: 1.2
            case .alphaGain: 2.5
            case .edge: 1
            }
        }

        /// Rates, integrated into clocks.
        var isIntegrated: Bool { self == .speed || self == .spin }
    }

    /// Ion's state presets: the parameters each state changes.
    private static func preset(for state: OrbState) -> [Parameter: Float] {
        switch state {
        case .idle:         // a full globe of swooping arcs
            [.speed: 1, .spin: 0.2, .fils: 6, .writhe: 0.9, .sharp: 4, .soft: 0.06, .whiten: 0.008,
             .tipGain: 1.8, .coreGain: 1.6, .exposure: 11]
        case .thinking:     // hunting: more filaments, softer and more nebular, a restless writhe
            [.speed: 1.8, .spin: 0.45, .fils: 7, .writhe: 1.2, .sharp: 3, .soft: 0.08, .whiten: 0.012,
             .tipGain: 1.5, .coreGain: 1.2, .exposure: 10]
        case .speaking:     // discharge: the densest, brightest state, arcs flaring hard on the glass
            [.speed: 2.6, .spin: 0.3, .fils: 8, .writhe: 1.3, .sharp: 3.5, .soft: 0.05, .whiten: 0.012,
             .tipGain: 2.4, .coreGain: 2, .exposure: 8.5]
        }
    }

    /// Overrides for every state, as the page sets them: no glowing nucleus (it read as a red dot in the middle).
    private static let overrides: [Parameter: Float] = [.coreGain: 0]

    /// The uniform array's length (`ion::Uniform::count`): the parameters, two volumes, three colours.
    static let uniformCount = Parameter.allCases.count + 2 + 9

    // MARK: State

    private var parameters = Parameter.allCases.map { Spring($0.defaultValue) }
    /// The integrated clocks, started somewhere random so two launches don't look the same.
    private var clocks: [Double] = [.random(in: 0..<100), .random(in: 0..<100)]
    /// The flow-speed multiplier: it follows the output volume.
    private var flow = Spring(0.1)
    private var volumeIn: Float = 0
    private var volumeOut: Float = 0.3
    private var colors = (0..<6).map { _ in Spring(0) }
    /// The tint's strength: 1 live, less on standby and at rest.
    private var glow = Spring(1)
    private var lastTime: Double?
    private var uniforms = [Float](repeating: 0, count: PlasmaAnimator.uniformCount)

    // MARK: OrbAnimating

    func advance(_ frame: OrbFrame) {
        let dt = Float(min(max(frame.time - (lastTime ?? frame.time), 0), 0.1))   // a stall isn't a leap
        let snap = frame.snap || lastTime == nil
        lastTime = frame.time

        // Volumes: live when given, else made up from the state; eased either way.
        let synthetic = synthesizedVolumes(frame.state, at: frame.time)
        let targetIn = frame.volumes?.input ?? synthetic.input
        let calm: Float = switch frame.activity {        // out of a conversation it slows, and dims (below)
        case .live: 1
        case .standby: 0.4
        case .resting: 0.1
        }
        let targetOut = (frame.volumes?.output ?? synthetic.output) * calm
        let k = snap ? 1 : 1 - exp(-dt * 12)
        volumeIn += (targetIn - volumeIn) * k
        volumeOut += (targetOut - volumeOut) * k

        // Flow speed follows the output volume, on the same spring as the look so a state change doesn't lurch.
        flow.move(toward: 0.1 + (1 - (volumeOut - 1) * (volumeOut - 1)) * 0.9, dt: dt, snap: snap)

        let preset = Self.preset(for: frame.state)
        for parameter in Parameter.allCases {
            let index = parameter.rawValue
            let target = Self.overrides[parameter] ?? preset[parameter] ?? parameter.defaultValue
            parameters[index].move(toward: target, dt: dt, snap: snap)
            if parameter.isIntegrated {
                clocks[index] += Double(dt * flow.value * parameters[index].value)
                // Wrapped far out, where float precision is still fine and nobody waits for the seam.
                uniforms[index] = Float(clocks[index].truncatingRemainder(dividingBy: 10_000))
            } else {
                uniforms[index] = parameters[index].value
            }
        }
        uniforms[Parameter.allCases.count] = volumeIn
        uniforms[Parameter.allCases.count + 1] = volumeOut

        // Colours: the character's palette, gliding when the pick changes; a white tint, dimmed out of a conversation.
        let target = [frame.palette.inner.x, frame.palette.inner.y, frame.palette.inner.z,
                      frame.palette.arc.x, frame.palette.arc.y, frame.palette.arc.z]
        let base = Parameter.allCases.count + 2
        for index in target.indices {
            colors[index].move(toward: target[index], dt: dt, snap: snap)
            uniforms[base + index] = colors[index].value
        }
        let targetGlow: Float = switch frame.activity {
        case .live: 1
        case .standby: 0.6
        case .resting: 0.45
        }
        glow.move(toward: targetGlow, dt: dt, snap: snap)
        uniforms[base + 6] = glow.value; uniforms[base + 7] = glow.value; uniforms[base + 8] = glow.value
    }

    func withUniforms<Result>(_ body: (UnsafeBufferPointer<Float>) -> Result) -> Result {
        uniforms.withUnsafeBufferPointer(body)
    }
}
