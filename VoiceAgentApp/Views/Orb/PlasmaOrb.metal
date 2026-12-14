//
//  PlasmaOrb.metal
//  VoiceAgentApp
//
//  The plasma orb: crawling lightning filaments inside a glass ball (the web page's orb).
//
//  A Metal port of OrbKit's "Ion" (shdr-13).
//  OrbKit — https://github.com/zzzzshawn/orbkit — MIT License, Copyright (c) 2026 zzzzshawn.
//  The construction, constants and parameters are the original's; only the language changed (GLSL → Metal) and the
//  uniforms arrive as one array. See PlasmaAnimator.swift for the parameter order.
//
//  How the filaments are built (from the original's notes):
//  - A curve in 3D is the intersection of two level surfaces. Two trig fields evaluated on the DIRECTION of each march
//    point have a joint zero set of directions: extruded radially, filaments from the nucleus to the glass.
//  - Each field drifts with its own time phases, so the curves crawl, merge and reconnect; the array precesses on an
//    integrated spin clock, and a radial writhe bends each filament while keeping it rooted at the nucleus.
//  - Brightness is the inverse of the distance to the curve in field space, accumulated over the exact ray/sphere
//    chord, front to back, with a tanh tone map and an analytic silhouette.
//
//  It's the expensive orb: 64 march steps per pixel. OrbRenderer keeps it affordable (frame-rate cap, adaptive
//  resolution); the cloud orb is the light one.
//

#include <metal_stdlib>
using namespace metal;

namespace ion {

// MARK: - Parameters

/// Indices into the uniform array (keep in step with `PlasmaAnimator.Parameter`).
enum Uniform : int {
    speedClock = 0, spinClock, camDist, focal, envRadius, swell, tilt, fils, writhe, writheFreq,
    sharp, soft, whiten, coreGain, tipGain, fill, stepClamp, scatter, exposure, contrast,
    saturation, alphaGain, edge, input, output,
    innerR, innerG, innerB, arcR, arcG, arcB, tintR, tintG, tintB,
    count
};

constant int STEPS = 64;

// MARK: - Helpers

float hash(float2 p) {
    return fract(sin(dot(p, float2(127.1, 311.7))) * 43758.5453123);
}

/// GLSL's `mat2(c, -s, s, c)`, column by column.
float2x2 rotation(float a) {
    float c = cos(a), s = sin(a);
    return float2x2(float2(c, -s), float2(s, c));
}

/// tanh, clamped against exp() overflow (as OrbKit ships it).
float3 tanh3(float3 x) {
    x = clamp(x, -10.0, 10.0);
    float3 e = exp(2.0 * x);
    return (e - 1.0) / (e + 1.0);
}

// MARK: - Render

/// The light gathered along one pixel's ray through the globe.
float3 march(float2 fragCoord, float2 resolution, constant float *u,
             float sharpness, float writhe, float core, float radius) {
    float t = u[speedClock];
    float2x2 spin = rotation(u[spinClock]);
    float2x2 tilt = rotation(u[Uniform::tilt]);
    float3 innerColor = float3(u[innerR], u[innerG], u[innerB]);
    float3 arcColor = float3(u[arcR], u[arcG], u[arcB]);

    float2 uv = (2.0 * fragCoord - resolution) / min(resolution.x, resolution.y);
    float3 ro = float3(0.0, 0.0, u[camDist]);
    float3 rd = normalize(float3(uv, -u[focal]));

    // The exact ray/sphere chord: the march never leaves the globe, and every step length is meaningful.
    float proj = dot(-ro, rd);
    float b2 = dot(ro, ro) - proj * proj;
    float halfChord = sqrt(max(radius * radius - b2, 0.0));
    if (halfChord <= 0.0) { return float3(0.0); }           // the ray misses the globe: nothing to gather
    float zNear = proj - halfChord;
    float stepLength = 2.0 * halfChord / float(STEPS);
    // Jitter the start per pixel, so a grazed filament reads as plasma grain rather than a dotted chain.
    zNear += (hash(fragCoord) - 0.5) * stepLength;

    float3 accumulated = float3(0.0);
    float transmittance = 1.0;

    for (int i = 0; i < STEPS; i++) {
        float3 p = ro + rd * (zNear + (float(i) + 0.5) * stepLength);

        // Precess the filament array; a static tilt keeps the spin axis off vertical so the motion reads in 3D.
        float3 pr = p;
        pr.xz = spin * pr.xz;
        pr.yz = tilt * pr.yz;

        float r = length(pr);
        float3 direction = pr / max(r, 1e-4);
        float rr = r / max(radius, 1e-3);

        // Writhe: bend the sampling direction with radius and time, rooted at the nucleus.
        float wr = writhe * smoothstep(0.0, radius * 0.35, r);
        float3 q = direction * u[fils];
        float freq = u[writheFreq];
        q += wr * float3(sin(r * freq        - t * 1.2 + q.y * 1.8),
                         sin(r * freq * 0.83 + t * 1.0 + q.z * 1.8),
                         sin(r * freq * 1.19 - t * 0.7 + q.x * 1.8));

        // Two independent fields over the direction sphere: their joint zero set is the filaments.
        float f1 = sin(q.x + t * 0.70) + sin(q.y * 1.31 - t * 0.50) + sin(q.z * 1.13 + t * 0.90);
        float f2 = sin(q.y * 1.21 + t * 0.60 + 1.7) + sin(q.z * 1.43 - t * 0.80 + 3.1)
                 + sin(q.x * 0.87 + t * 0.40 + 5.0);
        float d2 = f1 * f1 + f2 * f2;
        float g = 1.0 / (d2 * sharpness + u[soft]);

        // A flare where a streamer lands on the glass, and the nucleus.
        g *= 1.0 + u[tipGain] * smoothstep(0.55, 0.95, rr);
        float nucleus = core / (r * r * 8.0 + 0.05);

        // The inner colour near the nucleus, the arc colour at the glass, cores whitened by their own intensity.
        float3 filament = mix(innerColor, arcColor, smoothstep(0.1, 0.75, rr));
        float3 w = (filament + float3(u[whiten]) * g) * g + innerColor * nucleus + float3(u[fill]);
        w = min(w, float3(u[stepClamp]));
        w *= stepLength;                    // length-fair: limb chords are short and dim correctly

        accumulated += transmittance * w;
        transmittance *= exp(-dot(w, float3(0.299, 0.587, 0.114)) * u[scatter]);
        if (transmittance < 0.004) break;
    }
    return accumulated;
}

/// One pixel of the orb, premultiplied. `fragCoord` is in pixels with GL's origin (bottom left).
half4 shade(float2 fragCoord, float2 resolution, constant float *u) {
    // Louder agent output softens and thickens the arcs and quickens the writhe; the user's voice flares the
    // nucleus and swells the globe: it answers being spoken to the way the real toy answers a fingertip.
    float input = u[Uniform::input], output = u[Uniform::output];
    float sharpness = u[sharp] * (1.0 - 0.25 * output);
    float writheAmount = u[writhe] * (1.0 + 0.6 * output);
    float core = u[coreGain] * (1.0 + 1.6 * input + 0.4 * output);
    float exposureLevel = u[exposure] * (1.0 - 0.35 * output);
    float radius = u[envRadius] + u[swell] * input;

    float3 light = march(fragCoord, resolution, u, sharpness, writheAmount, core, radius);

    // Tone map with a tunable knee, then contrast, saturation and tint.
    float3 col = tanh3(light / max(exposureLevel, 0.01));
    col = pow(clamp(col, 0.0, 1.0), float3(u[contrast]));
    float luminance = dot(col, float3(0.299, 0.587, 0.114));
    col = mix(float3(luminance), col, u[saturation]);
    col *= float3(u[tintR], u[tintG], u[tintB]);

    // Alpha from the brightest channel: a saturated violet streamer has low luminance but mustn't go transparent.
    float peak = max(col.r, max(col.g, col.b));
    float alpha = clamp(peak * u[alphaGain], 0.0, 1.0);

    // The analytic silhouette: each ray's closest approach to the centre against the radius, colour and alpha.
    float2 uv = (2.0 * fragCoord - resolution) / min(resolution.x, resolution.y);
    float3 rayDirection = normalize(float3(uv, -u[focal]));
    float closest = length(cross(float3(0.0, 0.0, u[camDist]), rayDirection));
    float band = mix(0.35, 0.012, clamp(u[edge], 0.0, 1.0));
    float mask = 1.0 - smoothstep(radius * (1.0 - band), radius * 1.005, closest);

    // Emitted light: the colour is already premultiplied.
    return half4(half3(col * mask), half(alpha * mask));
}

} // namespace ion

// MARK: - Entry point

/// The plasma orb's fragment shader (see OrbRenderer). `position` is in drawable pixels, origin top left.
fragment half4 plasmaOrbFragment(float4 position [[position]],
                                 constant float *u [[buffer(0)]],
                                 constant float2 &resolution [[buffer(1)]]) {
    return ion::shade(float2(position.x, resolution.y - position.y), resolution, u);
}
