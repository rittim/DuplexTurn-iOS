//
//  OrbRenderer.swift
//  VoiceAgentApp
//
//  Draws the orb with Metal, at a frame rate and resolution the phone can keep up all evening.
//

import Foundation
import MetalKit
import QuartzCore
import Synchronization

// MARK: - OrbRenderer

/// Draws the orb into an `MTKView`, one full-view triangle and the style's fragment shader.
///
/// The orb runs for as long as the app is open, so it's built to stay cool:
/// - **Frame rate:** 60 fps in a conversation (never ProMotion's 120: the motion is slow and soft), 30 out of one;
///   30 (20 at rest) in Low Power Mode or when the phone is getting warm.
/// - **Resolution:** at most the style's scale (1.5 px per point for clouds, 2 for plasma), lowered by itself when
///   the GPU's time per frame runs high, and raised again when there's room. The orb's light is soft; nobody sees it.
/// - **No per-frame SwiftUI:** the view updates only when its inputs change; the frame loop reads live volumes
///   through a closure, packs uniforms without allocating, and encodes three vertices.
@MainActor
final class OrbRenderer: NSObject, MTKViewDelegate {

    // MARK: Inputs (set by OrbView)

    var style: OrbStyle = .cloud {
        didSet { if style != oldValue { animator = Self.animator(for: style); renderScale = nil } }
    }
    var state: OrbState = .idle
    var palette: OrbPalette = .mira
    var activity: OrbActivity = .resting {
        didSet { if activity != oldValue, let view { updateFrameRate(view) } }
    }
    /// Hold every value at its target (Reduce Motion).
    var holdsStill = false
    /// Live volumes, polled each frame.
    var volumes: () -> OrbVolumes? = { nil }

    // MARK: Metal

    private let commandQueue: any MTLCommandQueue
    private var pipelines: [String: any MTLRenderPipelineState] = [:]
    private var animator: any OrbAnimating
    private let device: any MTLDevice
    private let library: any MTLLibrary

    // MARK: Pacing

    /// Pixels per point now; `nil` until the first frame picks one.
    private var renderScale: CGFloat?
    /// Smoothed GPU time per frame (seconds), written by Metal's completion handler.
    private let gpuTime = GPUTimeMeter()
    private var framesSinceAdjust = 0
    private var observers: [any NSObjectProtocol] = []
    private weak var view: MTKView?

    // MARK: Init

    init?(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue(), let library = device.makeDefaultLibrary() else {
            return nil
        }
        self.device = device
        self.commandQueue = queue
        self.library = library
        self.animator = Self.animator(for: .cloud)
        super.init()
    }

    /// Sets a view up for the orb: transparent, paced, sized by hand (see `fitDrawable`).
    func configure(_ view: MTKView) {
        self.view = view
        view.device = device
        view.delegate = self
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        view.autoResizeDrawable = false
        view.presentsWithTransaction = false
        updateFrameRate(view)

        let center = NotificationCenter.default
        for name in [ProcessInfo.thermalStateDidChangeNotification, .NSProcessInfoPowerStateDidChange] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self, weak view] _ in
                MainActor.assumeIsolated {
                    guard let self, let view else { return }
                    self.updateFrameRate(view)
                }
            })
        }
    }

    isolated deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        fitDrawable(view)
        guard view.drawableSize.width > 0,
              let pipeline = pipeline(for: style),
              let pass = view.currentRenderPassDescriptor,
              let buffer = commandQueue.makeCommandBuffer(),
              let encoder = buffer.makeRenderCommandEncoder(descriptor: pass),
              let drawable = view.currentDrawable
        else { return }

        animator.advance(OrbFrame(time: CACurrentMediaTime(), state: state, volumes: volumes(), palette: palette,
                                  activity: activity, snap: holdsStill))
        var resolution = SIMD2<Float>(Float(view.drawableSize.width), Float(view.drawableSize.height))

        encoder.setRenderPipelineState(pipeline)
        animator.withUniforms { uniforms in
            encoder.setFragmentBytes(uniforms.baseAddress!, length: uniforms.count * MemoryLayout<Float>.stride,
                                     index: 0)
        }
        encoder.setFragmentBytes(&resolution, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()

        let meter = gpuTime
        buffer.addCompletedHandler { completed in
            meter.record(completed.gpuEndTime - completed.gpuStartTime)
        }
        buffer.present(drawable)
        buffer.commit()

        adaptResolution(view)
    }

    // MARK: Pacing

    /// 60 fps in a conversation, 30 at rest or on standby; and at most 30 (20 at rest) when the phone asks for
    /// restraint.
    private func updateFrameRate(_ view: MTKView) {
        let process = ProcessInfo.processInfo
        let constrained = process.isLowPowerModeEnabled
            || process.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
        let rate = activity.framesPerSecond
        view.preferredFramesPerSecond = constrained ? min(rate, activity == .resting ? 20 : 30) : rate
        if process.thermalState == .critical { renderScale = 1 }
    }

    /// The drawable follows the view's size at the current render scale.
    private func fitDrawable(_ view: MTKView) {
        let maximum = min(view.traitCollection.displayScale, style.maximumRenderScale)
        let scale = min(renderScale ?? maximum, maximum)
        renderScale = scale
        let size = CGSize(width: (view.bounds.width * scale).rounded(), height: (view.bounds.height * scale).rounded())
        if view.drawableSize != size { view.drawableSize = size }
    }

    /// Every half second: drop resolution if the GPU spends more than ~40% of a frame on the orb, raise it again
    /// when it's under ~15%.
    private func adaptResolution(_ view: MTKView) {
        framesSinceAdjust += 1
        guard framesSinceAdjust >= max(view.preferredFramesPerSecond / 2, 1), let scale = renderScale else { return }
        framesSinceAdjust = 0
        let budget = 1 / Double(max(view.preferredFramesPerSecond, 1))
        let spent = gpuTime.average
        let maximum = min(view.traitCollection.displayScale, style.maximumRenderScale)
        if spent > budget * 0.4, scale > 1 {
            renderScale = max(1, scale - 0.25)
        } else if spent < budget * 0.15, scale < maximum {
            renderScale = min(maximum, scale + 0.25)
        }
    }

    // MARK: Helpers

    private func pipeline(for style: OrbStyle) -> (any MTLRenderPipelineState)? {
        if let pipeline = pipelines[style.fragmentFunction] { return pipeline }
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "orbVertex")
        descriptor.fragmentFunction = library.makeFunction(name: style.fragmentFunction)
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }
        pipelines[style.fragmentFunction] = pipeline
        return pipeline
    }

    private static func animator(for style: OrbStyle) -> any OrbAnimating {
        switch style {
        case .cloud: CloudAnimator(palette: .cloud)
        case .sky: CloudAnimator(palette: .sky)
        case .plasma: PlasmaAnimator()
        }
    }
}

// MARK: - GPUTimeMeter

/// A smoothed GPU time per frame, written from Metal's completion handlers (any thread), read on the main thread.
nonisolated final class GPUTimeMeter: Sendable {
    private let bits = Atomic<UInt64>(0)

    /// Seconds.
    var average: Double { Double(bitPattern: bits.load(ordering: .relaxed)) }

    func record(_ seconds: Double) {
        guard seconds > 0, seconds < 1 else { return }
        let previous = average
        let next = previous == 0 ? seconds : previous * 0.9 + seconds * 0.1
        bits.store(next.bitPattern, ordering: .relaxed)
    }
}
