#!/usr/bin/env swift
//
//  render-app-icon.swift
//  VoiceAgentApp tools
//
//  Renders the app icon from the app's own plasma orb shader (PlasmaOrb.metal), so the icon is the orb.
//
//      swift Tools/render-app-icon.swift VoiceAgentApp/Views/Orb/PlasmaOrb.metal \
//            VoiceAgentApp/Assets.xcassets/AppIcon.appiconset/AppIcon.png
//
//  The shader is compiled at runtime with a compute kernel around its `ion::shade`, and rendered once at
//  1024 × 1024 over the app's night background, supersampled 2× for clean filaments.
//

import AppKit
import Metal

// MARK: - Arguments

let arguments = CommandLine.arguments
guard arguments.count == 3 else {
    print("usage: render-app-icon.swift <PlasmaOrb.metal> <output.png>")
    exit(1)
}
let shaderURL = URL(fileURLWithPath: arguments[1])
let outputURL = URL(fileURLWithPath: arguments[2])

// MARK: - Shader

/// The app's plasma shader, plus a kernel that calls it per pixel and composites the premultiplied orb over the
/// background with a soft glow in the arc colour.
var source = try String(contentsOf: shaderURL, encoding: .utf8)
source += """

kernel void renderIcon(texture2d<float, access::write> output [[texture(0)]],
                       constant float *u [[buffer(0)]],
                       constant float4 &frame [[buffer(1)]],
                       uint2 gid [[thread_position_in_grid]]) {
    float size = frame.x, orbSize = frame.y;
    float2 p = float2(gid) + 0.5;
    float2 offset = (size - orbSize) * 0.5;
    float2 local = p - offset;
    half4 orb = half4(0.0);
    if (all(local >= 0.0) && all(local < orbSize)) {
        orb = ion::shade(float2(local.x, orbSize - local.y), float2(orbSize), u);
    }
    float3 background = float3(5.0, 6.0, 10.0) / 255.0;
    float3 arc = float3(u[ion::arcR], u[ion::arcG], u[ion::arcB]);
    float glow = exp(-pow(length(p - size * 0.5) / (size * 0.42), 2.0)) * 0.30;
    float3 base = background + arc * glow;
    float3 color = float3(orb.rgb) + base * (1.0 - float(orb.a));
    output.write(float4(color, 1.0), gid);
}
"""

// MARK: - Uniforms

/// Ion at rest with a little of its speaking energy, in Mira's violet (OrbAnimator's order).
let parameters: [Float] = [
    37.0, 11.0,                 // speed and spin clocks: a pleasing moment of the crawl
    7, 2.25, 2.6, 0.15, 0.4,    // camDist, focal, envRadius, swell, tilt
    7.2, 1.15, 1.6,             // fils, writhe, writheFreq
    3.6, 0.055, 0.011,          // sharp, soft, whiten
    0, 2.2, 0.02, 40, 0.012,    // coreGain (none, as on the page), tipGain, fill, stepClamp, scatter
    9.5, 1, 1.25, 2.5, 1,       // exposure, contrast, saturation, alphaGain, edge
    0, 0.55,                    // input, output volumes
]
let palette: [Float] = [0xA7, 0x8B, 0xFA, 0x5A, 0x5C, 0xFF].map { Float($0) / 255 } + [1, 1, 1]
let uniforms = parameters + palette

// MARK: - Render

let device = MTLCreateSystemDefaultDevice()!
let library = try device.makeLibrary(source: source, options: nil)
let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "renderIcon")!)

let finalSize = 1024, supersample = 2, size = finalSize * supersample
let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba32Float, width: size, height: size,
                                                          mipmapped: false)
descriptor.usage = [.shaderWrite]
descriptor.storageMode = .shared
let texture = device.makeTexture(descriptor: descriptor)!

var frame = SIMD4<Float>(Float(size), Float(size) * 0.8, Float(uniforms.count), 0)
let commands = device.makeCommandQueue()!.makeCommandBuffer()!
let encoder = commands.makeComputeCommandEncoder()!
encoder.setComputePipelineState(pipeline)
encoder.setTexture(texture, index: 0)
encoder.setBytes(uniforms, length: uniforms.count * MemoryLayout<Float>.size, index: 0)
encoder.setBytes(&frame, length: MemoryLayout<SIMD4<Float>>.size, index: 1)
encoder.dispatchThreads(MTLSize(width: size, height: size, depth: 1),
                        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
encoder.endEncoding()
commands.commit()
commands.waitUntilCompleted()

// MARK: - Downsample and save

var pixels = [Float](repeating: 0, count: size * size * 4)
texture.getBytes(&pixels, bytesPerRow: size * 16, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)

var bytes = [UInt8](repeating: 255, count: finalSize * finalSize * 4)
for y in 0..<finalSize {
    for x in 0..<finalSize {
        for channel in 0..<3 {
            var sum: Float = 0
            for dy in 0..<supersample {
                for dx in 0..<supersample {
                    sum += pixels[((y * supersample + dy) * size + (x * supersample + dx)) * 4 + channel]
                }
            }
            let value = sum / Float(supersample * supersample)
            bytes[(y * finalSize + x) * 4 + channel] = UInt8(max(0, min(255, (value * 255).rounded())))
        }
    }
}

let image = bytes.withUnsafeMutableBytes { raw -> CGImage in
    let context = CGContext(data: raw.baseAddress, width: finalSize, height: finalSize, bitsPerComponent: 8,
                            bytesPerRow: finalSize * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    return context.makeImage()!
}
let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
try png.write(to: outputURL)
print("wrote \(outputURL.path)")
