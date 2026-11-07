// A layer composited onto the target it was opened over: its texture
// (premultiplied, of part of the target, at `scale` times less resolution
// each way when it was blurred at a lower resolution, and then upsampled
// here by the linear sampler) at an offset, times opacity, or for a shadow its
// alpha alone in the tint's color; its colors run through a color matrix
// when it has one; under the clip the layer was opened in;
// blended by a fixed-function mode (blend_out), or by one of the modes
// that need what is under it (backdrop, a copy of the target), which write
// the result whole. Outside the clip, those write the backdrop back: the
// clip limits what the layer changes, so a mode that clears where the
// layer is not clears inside the clip only.
#include "paint.glsl"
#include "sdf.glsl"
#include "clip.glsl"

layout(set = 2, binding = 0) uniform sampler2D layer;
layout(set = 2, binding = 1) uniform sampler2D backdrop;
layout(set = 2, binding = 2) uniform sampler2D mask;
layout(std430, set = 2, binding = 3) readonly buffer Clips { Clip clips[]; };
layout(set = 3, binding = 0) uniform Composite {
    vec4 tint;          // a shadow's color, straight
    vec2 offset;        // where the layer is drawn, from where it was
    vec2 origin;        // the pixel of the target at this pass's corner
    float opacity;
    uint blend;         // BLEND_*
    uint shadow;        // 1: draw the alpha in the tint
    uint clip;
    float scale;        // target pixels a texel of the layer's texture
    uint filtered;      // 1: run the layer's colors through the matrix
    vec2 backdrop_origin;   // the target pixel at the backdrop's corner
    vec4 valid;         // the target pixels the layer has anything for: x0, y0, x1, y1
    vec4 area;          // where its texture holds them, in its texels: its corner, and where they end
    // The color matrix: each straight-alpha channel out a row dotted with
    // the color in, plus its offset.
    vec4 m_r;
    vec4 m_g;
    vec4 m_b;
    vec4 m_a;
    vec4 m_offset;
};

layout(location = 0) out vec4 result;

#include "clip_coverage.glsl"

const uint BLEND_SCREEN = 4u;
const uint BLEND_OVERLAY = 5u;
const uint BLEND_DARKEN = 6u;
const uint BLEND_LIGHTEN = 7u;
const uint BLEND_COLOR_DODGE = 8u;
const uint BLEND_COLOR_BURN = 9u;
const uint BLEND_HARD_LIGHT = 10u;
const uint BLEND_SOFT_LIGHT = 11u;
const uint BLEND_DIFFERENCE = 12u;
const uint BLEND_EXCLUSION = 13u;
const uint BLEND_ERASE = 14u;
const uint BLEND_KEEP = 15u;
const uint BLEND_SOURCE_IN = 16u;
const uint BLEND_SOURCE_OUT = 17u;
const uint BLEND_SOURCE_ATOP = 18u;
const uint BLEND_DESTINATION_OVER = 19u;
const uint BLEND_DESTINATION_ATOP = 20u;
const uint BLEND_XOR = 21u;

// The separable blend functions of the W3C's Compositing and Blending, on
// unpremultiplied colors: b the backdrop, s the source.
vec3 hard_light(vec3 b, vec3 s) {
    return mix(b * 2.0 * s, 1.0 - (1.0 - b) * (1.0 - (2.0 * s - 1.0)), step(0.5, s));
}
vec3 soft_light(vec3 b, vec3 s) {
    vec3 d = mix(sqrt(b), ((16.0 * b - 12.0) * b + 4.0) * b, step(b, vec3(0.25)));
    return mix(b + (2.0 * s - 1.0) * (d - b), b - (1.0 - 2.0 * s) * b * (1.0 - b), step(s, vec3(0.5)));
}
vec3 blend_fn(uint mode, vec3 b, vec3 s) {
    if (mode == BLEND_SCREEN) return b + s - b * s;
    if (mode == BLEND_OVERLAY) return hard_light(s, b);
    if (mode == BLEND_DARKEN) return min(b, s);
    if (mode == BLEND_LIGHTEN) return max(b, s);
    if (mode == BLEND_COLOR_DODGE) {
        return mix(min(vec3(1.0), b / max(1.0 - s, vec3(1e-5))), vec3(1.0), step(1.0, s)) * step(1e-5, b);
    }
    if (mode == BLEND_COLOR_BURN) {
        vec3 r = 1.0 - min(vec3(1.0), (1.0 - b) / max(s, vec3(1e-5)));
        return mix(mix(r, vec3(0.0), step(s, vec3(0.0))), vec3(1.0), step(1.0, b));
    }
    if (mode == BLEND_HARD_LIGHT) return hard_light(b, s);
    if (mode == BLEND_SOFT_LIGHT) return soft_light(b, s);
    if (mode == BLEND_DIFFERENCE) return abs(b - s);
    return b + s - 2.0 * b * s;     // BLEND_EXCLUSION
}

// A mode that needs the backdrop, on premultiplied colors: s the layer, d
// the backdrop. The Porter-Duff operators, then the separable modes,
// source-over with the blend function where both are.
vec4 blended(uint mode, vec4 s, vec4 d) {
    if (mode == BLEND_ERASE) return d * (1.0 - s.a);
    if (mode == BLEND_KEEP) return d * s.a;
    if (mode == BLEND_SOURCE_IN) return s * d.a;
    if (mode == BLEND_SOURCE_OUT) return s * (1.0 - d.a);
    if (mode == BLEND_SOURCE_ATOP) return s * d.a + d * (1.0 - s.a);
    if (mode == BLEND_DESTINATION_OVER) return s * (1.0 - d.a) + d;
    if (mode == BLEND_DESTINATION_ATOP) return s * (1.0 - d.a) + d * s.a;
    if (mode == BLEND_XOR) return s * (1.0 - d.a) + d * (1.0 - s.a);
    vec3 cs = s.a > 0.0 ? s.rgb / s.a : vec3(0.0);
    vec3 cb = d.a > 0.0 ? d.rgb / d.a : vec3(0.0);
    vec3 mixed = (1.0 - d.a) * s.rgb + (1.0 - s.a) * d.rgb + s.a * d.a * blend_fn(mode, cb, cs);
    return vec4(mixed, s.a + d.a - s.a * d.a);
}

void main() {
    vec2 pixel = gl_FragCoord.xy + origin;
    vec2 p = pixel - offset;                // where in the layer, target pixels
    // Reads stop at the last texel it holds: the texture may be larger.
    vec2 texel = min(p / scale, area.zw - 0.5) - area.xy;
    vec4 s = textureLod(layer, texel / vec2(textureSize(layer, 0)), 0.0);
    // Past the layer's edge there is nothing, not its edge pixels again: a
    // shadow offset inward from the target's edge, a mode composited all
    // over the target.
    if (any(lessThan(p, valid.xy)) || any(greaterThan(p, valid.zw))) s = vec4(0.0);
    if (shadow != 0u) s = vec4(tint.rgb, 1.0) * tint.a * s.a;
    if (filtered != 0u) {
        vec4 c = s.a > 0.0 ? vec4(s.rgb / s.a, s.a) : vec4(0.0);
        c = clamp(vec4(dot(m_r, c), dot(m_g, c), dot(m_b, c), dot(m_a, c)) + m_offset, 0.0, 1.0);
        s = vec4(c.rgb * c.a, c.a);
    }
    s *= opacity;
    float inside = clip_coverage(clip, pixel);
    if (blend < BLEND_SCREEN) {
        result = blend_out(s * inside, blend);
        return;
    }
    vec4 d = textureLod(backdrop, (pixel - backdrop_origin) / vec2(textureSize(backdrop, 0)), 0.0);
    result = mix(d, blended(blend, s, d), inside);
}
