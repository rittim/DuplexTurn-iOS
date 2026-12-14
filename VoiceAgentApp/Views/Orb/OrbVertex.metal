//
//  OrbVertex.metal
//  VoiceAgentApp
//
//  The one triangle every orb is drawn on.
//

#include <metal_stdlib>
using namespace metal;

struct OrbVertexOut {
    float4 position [[position]];
};

/// A single triangle that covers the whole view (and some), so each orb is purely a fragment shader.
vertex OrbVertexOut orbVertex(uint vertexID [[vertex_id]]) {
    float2 corner = float2((vertexID << 1) & 2, vertexID & 2);     // (0, 0), (2, 0), (0, 2)
    OrbVertexOut out;
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    return out;
}
