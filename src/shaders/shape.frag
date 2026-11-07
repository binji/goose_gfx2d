// The shape pipeline's fragment shader: the shape's signed distance at this
// pixel (negative inside, in local units), turned into coverage over about
// one pixel, whatever the transform, times the paint's color; or a mesh's
// paint, its alpha carrying the coverage the tessellation gave its vertices
// (1 inside, falling to 0 across the fringe). The output suits the batch's
// blend mode (Blend.blend). The distance functions are Inigo Quilez's.
#include "shape.glsl"
#include "paint.glsl"
#include "sdf.glsl"
#include "clip.glsl"

layout(location = 0) in vec2 v_local;
layout(location = 1) flat in uint v_kind;
layout(location = 2) flat in uint v_flags;
layout(location = 3) flat in vec4 v_geom;
layout(location = 4) flat in vec4 v_radii;
layout(location = 5) flat in vec4 v_color;
layout(location = 6) in vec2 v_user;
layout(location = 7) flat in uint v_paint;
layout(location = 8) flat in uint v_clip;
layout(location = 9) flat in float v_px;
layout(location = 10) flat in vec2 v_sc;
layout(location = 11) in float v_cover;

layout(set = 2, binding = 0) uniform sampler2D ramp;
layout(set = 2, binding = 1) uniform sampler2D image;
layout(set = 2, binding = 2) uniform sampler2D glyphs;
layout(set = 2, binding = 3) uniform sampler2D mask;
layout(std430, set = 2, binding = 4) readonly buffer Paints { Paint paints[]; };
layout(std430, set = 2, binding = 5) readonly buffer Clips { Clip clips[]; };

// text.goose's glyph atlas: a value of GLYPH_ON_EDGE on the outline, more
// inside, GLYPH_DIST_SCALE per pixel of distance.
const float GLYPH_ON_EDGE = 128.0 / 255.0;
const float GLYPH_DIST_SCALE = 128.0 / 6.0 / 255.0;
layout(set = 3, binding = 0) uniform Blend {
    uint blend;
    vec2 origin;        // the pixel of the frame at this pass's corner
};

layout(location = 0) out vec4 result;

#include "clip_coverage.glsl"

void main() {
    // v_kind is flat, so each branch is uniform over a primitive, and the
    // derivatives the image's sampling takes stay defined.
    if (v_kind == KIND_MESH) {
        vec4 tint = vec4(v_color.rgb, v_cover);
        vec4 c;
        if (v_paint == 0u && v_clip == 0u) {
            c = vec4(tint.rgb * tint.a, tint.a);
        } else {
            vec2 pixel = gl_FragCoord.xy + origin;
            c = paint_color(paints[v_paint], tint, v_user, v_user, pixel, ramp, image)
                * clip_coverage(v_clip, pixel);
        }
        result = blend_out(c, blend);
        return;
    }
    vec2 p = v_local;
    float px = v_px;
    vec2 sc = v_sc;
    float d;
    float hard = 1.0;
    if (v_kind == KIND_RECT) {
        // Hard sides are moved out of antialiasing's reach, and tested by
        // the pixel's center instead.
        vec2 b = v_geom.xy;
        vec2 lo = -b;
        vec2 hi = b;
        float away = 4.0 * px;
        if ((v_flags & FLAG_HARD_LEFT) != 0u) { lo.x -= away; hard *= step(-b.x, p.x); }
        if ((v_flags & FLAG_HARD_TOP) != 0u) { lo.y -= away; hard *= step(-b.y, p.y); }
        if ((v_flags & FLAG_HARD_RIGHT) != 0u) { hi.x += away; hard *= 1.0 - step(b.x, p.x); }
        if ((v_flags & FLAG_HARD_BOTTOM) != 0u) { hi.y += away; hard *= 1.0 - step(b.y, p.y); }
        d = sd_rounded_box(p - (lo + hi) * 0.5, (hi - lo) * 0.5, v_radii);
    } else if (v_kind == KIND_ELLIPSE) {
        d = sd_ellipse(p, v_geom.xy);
    } else if (v_kind == KIND_PIE) {
        d = sd_pie(p, sc, v_geom.x);
    } else if (v_kind == KIND_ARC) {
        d = sd_arc(p, sc, v_geom.x, v_geom.w);
    } else if (v_kind == KIND_SHADOW) {
        d = 0.0;
    } else if (v_kind == KIND_GLYPH && (v_flags & FLAG_COVERAGE) != 0u) {
        // Coverage, the texel under the pixel's center (the quad is on
        // whole pixels, a texel to a pixel), none outside the glyph's own:
        // as a distance, the one that gives that coverage below.
        vec2 t = floor(p + v_geom.xy);
        float value = all(greaterThanEqual(t, vec2(0.0))) && all(lessThan(t, v_radii.zw))
            ? texelFetch(glyphs, ivec2(v_radii.xy + t), 0).r : 0.0;
        d = (0.5 - value) * px;
    } else if (v_kind == KIND_GLYPH) {
        // Kept to the glyph's own texels: the quad reaches past them, by
        // more atlas pixels the smaller the text.
        vec2 size = vec2(textureSize(glyphs, 0));
        vec2 t = clamp(p + v_geom.xy, vec2(0.5), v_radii.zw - 0.5);
        float value = textureLod(glyphs, (v_radii.xy + t) / size, 0.0).r;
        d = (GLYPH_ON_EDGE - value) / GLYPH_DIST_SCALE;
    } else {
        d = max(abs(length(p) - v_geom.x) - v_geom.w, sd_pie(p, sc, v_geom.x + v_geom.w + 1.0));
    }

    float k = hard;
    if ((v_flags & FLAG_STROKE) != 0u) {
        // A stroke thinner than a pixel is drawn a pixel wide, as faint as
        // it is thin, so it neither vanishes nor flickers as it moves.
        float width = v_geom.z;
        k = min(width / px, 1.0);
        d = abs(d) - max(width, px) * 0.5;
    }
    float coverage = clamp(0.5 - d / px, 0.0, 1.0) * k;
    if ((v_flags & FLAG_ALIASED) != 0u) coverage = d < 0.0 ? min(k * 1e6, 1.0) : 0.0;
    // A glow fades from the edge to its reach, soft even with
    // antialiasing off.
    if ((v_flags & FLAG_GLOW) != 0u) coverage = 1.0 - smoothstep(0.0, max(v_geom.z, px), d);
    if (v_kind == KIND_SHADOW) coverage = box_shadow(p, v_geom.xy, v_radii.x, max(v_geom.z, 1e-3));
    vec4 c;
    if (v_paint == 0u && v_clip == 0u) {
        // The color alone, unclipped: most shapes, with none of the below.
        c = vec4(v_color.rgb * v_color.a, v_color.a) * coverage;
    } else {
        // These are per instance (flat), so the branch is uniform over a
        // primitive, and the derivatives the image's sampling takes stay
        // defined.
        vec2 pixel = gl_FragCoord.xy + origin;
        coverage *= clip_coverage(v_clip, pixel);
        c = paint_color(paints[v_paint], v_color, v_user, v_local, pixel, ramp, image) * coverage;
    }
    result = blend_out(c, blend);
}
