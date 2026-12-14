//
//  VoiceGlowView.swift
//  VoiceAgentApp
//
//  Wraps Jakub Antalik's official MIT-licensed VoiceGlowKit Metal renderer (libraries.dev/voice)
//  and drives it directly from ConversationAudio's live mic/reply volumes + conversation phase
//  (breathing idle, voice-reactive bloom, side-to-side thinking sweep, and barge-in pulse).
//

import SwiftUI

// MARK: - VoiceGlowView

/// Full-bleed bottom-edge chromatic voice glow powered by the official `VoiceGlowKit` Metal stack
/// (`libraries.dev/voice`).
///
/// Uses `VoiceGlowType.mobile` with width-proportional scaling so it renders cleanly across both
/// regular iPhones and iPhone Duo (folded cover screen, book mode, and laptop mode).
struct VoiceGlowView: View {

    var phase: ConversationPhase
    var activity: OrbActivity
    var style: OrbStyle
    var bargeCount: Int
    var volumes: () -> OrbVolumes?

    @State private var engine = VoiceGlowEngine()
    @State private var driver = VoiceGlowPhaseDriver()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        let paused = scenePhase != .active
        let interval = 1.0 / Double(activity.framesPerSecond)

        GeometryReader { geo in
            TimelineView(.animation(minimumInterval: interval, paused: paused)) { timeline in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let driven = driver.step(
                    now: now,
                    phase: phase,
                    activity: activity,
                    volumes: volumes(),
                    reduceMotion: reduceMotion
                )

                let widthScale = max(0.75, min(1.30, Double(geo.size.width) / 390.0))
                let options = makeOptions(widthScale: widthScale, phase: phase, activity: activity)
                // Match continuous display corner curvature cleanly on both standard iPhone & iPhone Duo
                let cornerRadius = min(48.0, Double(min(geo.size.width, geo.size.height)) * 0.125)

                let config = VoiceGlowConfig(
                    type: .mobile,
                    options: options,
                    dark: true,
                    colorVariant: colorVariant,
                    cornerRadius: cornerRadius,
                    reducedMotion: reduceMotion
                )

                let input = VoiceGlowInput(
                    level: driven.level,
                    bands: nil,
                    motion: driven.motion,
                    active: true,
                    mood: nil
                )

                let frame = engine.step(
                    time: now,
                    input: input,
                    config: config,
                    size: geo.size
                )

                if frame.presence > 0.002 {
                    VoiceGlowLayers(frame: frame, config: config, size: geo.size)
                }
            }
        }
        .onChange(of: bargeCount) { _, _ in
            driver.triggerBargePulse()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var colorVariant: VoiceGlowColorVariant {
        switch style {
        case .cloud:  .colorful
        case .sky:    .ocean
        case .plasma: .sunset
        }
    }

    private func makeOptions(
        widthScale: Double,
        phase: ConversationPhase,
        activity: OrbActivity
    ) -> VoiceGlowOptions {
        var o = VoiceGlowOptions()
        // Responsive attack + silky liquid release tuned for live voice conversations
        o.attack = 0.09
        o.release = 0.42
        o.threshold = 0.012
        // Keep a rich, living chromatic glow at idle and even stronger presence when active
        o.idle = (activity == .live) ? 0.34 : 0.30
        o.breatheDuration = 4.6
        // Scale proportionally for narrow screens (e.g. iPhone Duo folded cover display)
        o.scale = 1.25 * widthScale
        // Reverse horizontal flow subtly when Nova speaks vs when you speak
        o.flow = (phase == .speaking) ? -68.0 : 62.0
        return o
    }
}

// MARK: - VoiceGlowPhaseDriver

/// Converts live `ConversationPhase`, `OrbVolumes`, and barge-in events into smooth
/// `VoiceGlowEngine` levels and `VoiceGlowMotion` (gathered sweeping beam while thinking).
@MainActor
private final class VoiceGlowPhaseDriver {

    struct Driven {
        var level: Double
        var motion: VoiceGlowMotion
    }

    private var lastNow: TimeInterval?
    private var elapsed: Double = 0
    private var gatherSpring = Spring(0)
    private var sweepPhase: Double = 0
    private var bargeBoost: Double = 0

    func triggerBargePulse() {
        bargeBoost = 0.75
    }

    func step(
        now: TimeInterval,
        phase: ConversationPhase,
        activity: OrbActivity,
        volumes: OrbVolumes?,
        reduceMotion: Bool
    ) -> Driven {
        let dt: Double
        if let last = lastNow {
            dt = min(max(now - last, 0.001), 0.05)
        } else {
            dt = 1.0 / 60.0
        }
        lastNow = now

        if !reduceMotion {
            elapsed += dt
        }

        // Decay barge-in swell smoothly over ~0.35 s
        if bargeBoost > 0 {
            bargeBoost = max(0, bargeBoost - dt * 2.4)
        }

        let isThinking = (phase == .thinking || phase == .lookup || phase == .connecting)
        let isSpeaking = (phase == .speaking)

        // Critically damped transition into & out of the gathered thinking sweep beam
        gatherSpring.move(toward: isThinking ? 1.0 : 0.0, dt: Float(dt), snap: reduceMotion)
        let gather = max(0.0, min(1.0, Double(gatherSpring.value)))

        let motion: VoiceGlowMotion
        if gather > 0.004 && !reduceMotion {
            sweepPhase += dt * 2.35
            let s = sin(sweepPhase)
            // Smooth turnaround cubic shaping + subtle velocity-coupled stretch
            let eased = s * (1.18 - 0.18 * s * s)
            let speed = abs(cos(sweepPhase))
            motion = VoiceGlowMotion(
                gather: gather,
                offset: eased * 0.92,
                stretch: speed * 0.85,
                heldLevel: 0.78,
                cornerFollow: 0.90
            )
        } else {
            sweepPhase = 0
            motion = .rest
        }

        // Drive voice level directly from ConversationAudio's live mic / reply RMS
        var level: Double
        if activity == .live {
            if let v = volumes {
                let mic = Double(v.input ?? 0)
                let reply = Double(v.output ?? 0)
                let active = isSpeaking ? max(reply, mic * 0.35) : max(mic, reply * 0.25)
                // Gentle perceptual curve so conversational speech blooms effortlessly
                let vocal = min(1.0, pow(max(0.0, active), 0.70) * 1.22)
                // Keep a soft living breath floor during pauses so the glow stays tactile
                let pauseBreath = reduceMotion ? 0.24 : 0.20 + 0.08 * (0.5 + 0.5 * sin(elapsed * 1.35))
                level = max(vocal, pauseBreath)
            } else if isSpeaking {
                // Smooth fallback cadence for SwiftUI previews / pre-buffer frames
                level = 0.58 + 0.22 * sin(elapsed * 4.4) + 0.12 * cos(elapsed * 7.1)
            } else if isThinking {
                level = 0.42
            } else {
                level = reduceMotion ? 0.24 : 0.20 + 0.08 * (0.5 + 0.5 * sin(elapsed * 1.35))
            }
        } else if isThinking {
            level = 0.42
        } else {
            // Calm, always-visible breathing aurora at rest (never fades completely dark)
            level = reduceMotion ? 0.26 : 0.22 + 0.12 * (0.5 + 0.5 * sin(elapsed * 1.15))
        }

        level = min(1.0, max(level, bargeBoost))

        return Driven(level: level, motion: motion)
    }
}
