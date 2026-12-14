//
//  CloudOrb.metal
//  VoiceAgentApp
//
//  The cloud orb: a ball of sky, dark above, with a bank of cloud rolling across it.
//
//  How it's built:
//  - The disc is read as the front of a sphere: each pixel samples a sky plane through a gentle bulge, so the clouds
//    seem to curve away at the rim.
//  - The clouds are 3D value-noise fbm, domain-warped by two more fbm fields: they drift sideways on the wind (x) and
//    reshape slowly (the third dimension is time).
//  - A horizon, roughened by the noise, splits the dark sky above from the cloud bank below; the cloud is brightest
//    just under its tops and settles into a softer grey (or blue) further down.
//  - The voice moves it: the agent's voice lifts the cloud tops, the user's swells the ball; thinking adds a shimmer.
//
//  Cheap by design: no ray march, ~25 noise lookups a pixel.
//

#include <metal_stdlib>
using namespace metal;

namespace cloud {

// MARK: - Parameters

/// Indices into the uniform array (keep in step with `CloudAnimator.Uniform`).
enum Uniform : int {
    time = 0,           // the flow clock (integrated, so speed changes never jump)
    radius,             // the ball's radius, as a fraction of half the view
    pulse,              // extra radius from the user's voice
    horizon,            // the cloud tops' height, -1 (bottom) … 1 (top)
    roughness,          // how far the noise lifts and drops the tops
    warp,               // domain-warp strength: how billowy the clouds are
    softness,           // the tops' edge width
    shimmer,            // highlights while thinking
    brightness,
    topR, topG, topB,           // the sky above the clouds
    bandR, bandG, bandB,        // the cloud tops, in full light
    bottomR, bottomG, bottomB,  // the cloud bank further down
    count
};

// MARK: - Noise

float hash(float3 p) {
    p = fract(p * 0.3183099 + 0.1);
    p *= 17.0;
    return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

/// Smooth 3D value noise in 0…1.
float noise(float3 x) {
    float3 i = floor(x);
    float3 f = fract(x);
    f = f * f * (3.0 - 2.0 * f);
    return mix(mix(mix(hash(i + float3(0, 0, 0)), hash(i + float3(1, 0, 0)), f.x),
                   mix(hash(i + float3(0, 1, 0)), hash(i + float3(1, 1, 0)), f.x), f.y),
               mix(mix(hash(i + float3(0, 0, 1)), hash(i + float3(1, 0, 1)), f.x),
                   mix(hash(i + float3(0, 1, 1)), hash(i + float3(1, 1, 1)), f.x), f.y), f.z);
}

/// Four octaves of it.
float fbm(float3 p) {
    float value = 0.0, amplitude = 0.5;
    for (int octave = 0; octave < 4; octave++) {
        value += amplitude * noise(p);
        p = p * 2.03 + float3(1.7, 9.2, 3.1);
        amplitude *= 0.5;
    }
    return value;
}

// MARK: - Render

/// One pixel of the orb, premultiplied. `fragCoord` is in pixels, origin top left.
half4 shade(float2 fragCoord, float2 resolution, constant float *u) {
    float scale = min(resolution.x, resolution.y);
    float2 uv = (2.0 * fragCoord - resolution) / scale;
    uv.y = -uv.y;                                            // y up

    float radius = u[Uniform::radius] * (1.0 + u[pulse]);
    float r = length(uv);
    float pixel = 2.0 / scale;
    float mask = 1.0 - smoothstep(radius - 1.5 * pixel, radius + 0.5 * pixel, r);   // an anti-aliased edge
    if (mask <= 0.0) { return half4(0.0); }

    // The front of a sphere: z is the surface's depth, and the sky plane bulges toward the rim.
    float2 p = uv / radius;
    float z = sqrt(max(0.0, 1.0 - dot(p, p)));
    float2 q = p / (0.6 + 0.4 * z);

    // Wind and change: x drifts with time, the third dimension reshapes the clouds.
    float t = u[Uniform::time];
    float3 s = float3(q * 1.25 + float2(t * 0.045, 0.0), t * 0.06);
    float2 warpField = float2(fbm(s + float3(0.0, 0.0, 3.1)), fbm(s + float3(5.2, 1.3, 0.0))) - 0.5;
    float3 warped = s + float3(warpField * u[warp], 0.0);
    float n = fbm(warped);

    // The cloud tops: a horizon roughened by the noise. Above it the sky, below it the cloud.
    float tops = u[Uniform::horizon] + (n - 0.5) * u[roughness];
    float soft = u[softness];
    float coverage = smoothstep(-soft, soft, tops - p.y);

    // Light: brightest just under the tops, settling toward the bottom colour deeper down, with billows inside.
    float3 top = float3(u[topR], u[topG], u[topB]);
    float3 band = float3(u[bandR], u[bandG], u[bandB]);
    float3 bottom = float3(u[bottomR], u[bottomG], u[bottomB]);
    float depth = max(tops - p.y, 0.0);
    float billow = fbm(warped * 2.2 + float3(7.0, 3.0, 0.0)) - 0.5;
    float3 cloudColor = mix(band, bottom, smoothstep(0.08, 0.85, depth + billow * 0.35)) * (1.0 + billow * 0.2);
    float3 skyColor = top * (0.8 + 0.45 * n);
    float3 col = mix(skyColor, cloudColor, coverage);

    // Thinking: soft highlights drifting through the cloud.
    float glint = max(0.0, fbm(warped * 3.0 + float3(0.0, t * 0.35, 1.0)) - 0.48);
    col += u[shimmer] * coverage * glint * glint * 6.0 * band;

    // A little roundness: the limb darkens, as a ball's would.
    col *= mix(0.72, 1.0, pow(z, 0.45));
    col = clamp(col * u[brightness], 0.0, 1.0);

    return half4(half3(col * mask), half(mask));
}

} // namespace cloud

// MARK: - Entry point

/// The cloud orb's fragment shader (see OrbRenderer). `position` is in drawable pixels, origin top left.
fragment half4 cloudOrbFragment(float4 position [[position]],
                                constant float *u [[buffer(0)]],
                                constant float2 &resolution [[buffer(1)]]) {
    return cloud::shade(position.xy, resolution, u);
}
