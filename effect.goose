// Effects: a fragment shader of the program's, run on a box as it is drawn.
//
// An effect draws in the pass it is in, like any shape, so it costs no pass
// and no texture, and runs of the same effect are one draw call. It makes
// its pixels from nothing but its values and, if drawn with one, an image:
// it can't read what is under it. For that, use a layer.
//
//   let FX = gfx2d::effect(embed_shader("frag", gfx2d::EFFECT_HEAD, """
//       vec4 effect(vec2 px, vec2 uv) { return vec4(uv, amount, 1.0); }
//   """, gfx2d::EFFECT_TAIL));
//
// `effect` returns a premultiplied color; the tail applies opacity and
// clips. Made once, as a pipeline is.
namespace gfx2d;
import std;
import vec;
import math;
import gfx;
import color;
import transform;
import paint;
import path;

let EFFECT_HEAD = """
// Shared with the shape shaders; test/api_check.py holds them the same.
float sd_rounded_box(vec2 p, vec2 b, vec4 r) {
    float radius = p.x > 0.0 ? (p.y > 0.0 ? r.z : r.y) : (p.y > 0.0 ? r.w : r.x);
    vec2 q = abs(p) - b + radius;
    return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - radius;
}

float sd_ellipse(vec2 p, vec2 ab) {
    if (abs(ab.x - ab.y) < 1e-4) return length(p) - ab.x;
    float k1 = length(p / ab);
    float k2 = length(p / (ab * ab));
    return k2 > 0.0 ? k1 * (k1 - 1.0) / k2 : -min(ab.x, ab.y);
}

struct Clip {
    vec4 m;         // pixels to the clip's local space: a, b, c, d
    vec2 t;
    uint kind;
    uint parent;
    vec4 geom;      // half extents (rounded box, ellipse); the mask's size, and the pixel at its corner
    vec4 radii;     // a rounded box's corner radii
};

const uint CLIP_NONE = 0u;
const uint CLIP_BOX = 1u;
const uint CLIP_ELLIPSE = 2u;
const uint CLIP_MASK = 3u;

const uint BLEND_ADD = 1u;
const uint BLEND_MULTIPLY = 2u;
vec4 blend_out(vec4 c, uint blend) {
    if (blend == BLEND_ADD) {
        // gfx's add: rgb * alpha + destination.
        return vec4(c.a > 0.0 ? c.rgb / c.a : vec3(0.0), c.a);
    }
    if (blend == BLEND_MULTIPLY) {
        // gfx's multiply: rgb x destination; partly covered, partly so.
        return vec4(c.rgb + (1.0 - c.a), 1.0);
    }
    return c;
}

// What shape.vert passes, all of it, so the stages' interfaces match on
// every backend.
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

layout(set = 2, binding = 0) uniform sampler2D image;
layout(set = 2, binding = 1) uniform sampler2D mask;
layout(std430, set = 2, binding = 2) readonly buffer Clips { Clip clips[]; };
struct EffectValues {
    vec4 box;           // x, y, w, h, where it was drawn
    vec4 radii;
    vec4 p0;
    vec4 p1;
    vec4 p2;
    vec4 p3;
    float time;
    float amount;
    float outset;
    float pad;
};
layout(std430, set = 2, binding = 3) readonly buffer Effects { EffectValues effects[]; };
layout(set = 3, binding = 0) uniform Blend {
    uint blend;
    vec2 origin;
};
layout(location = 0) out vec4 result;

float clip_coverage(uint i, vec2 pixel) {
    float c = 1.0;
    for (int n = 0; n < 16 && i != 0u; n++) {
        Clip k = clips[i];
        if (k.kind == CLIP_MASK) {
            c *= textureLod(mask, (pixel - k.geom.zw) / k.geom.xy, 0.0).r;
        } else {
            vec2 p = k.m.xy * pixel.x + k.m.zw * pixel.y + k.t;
            float d = k.kind == CLIP_ELLIPSE ? sd_ellipse(p, k.geom.xy)
                                             : sd_rounded_box(p, k.geom.xy, k.radii);
            // A pixel in the clip's units, from the transform's scale.
            float px = sqrt(max(abs(k.m.x * k.m.w - k.m.y * k.m.z), 1e-12));
            c *= clamp(0.5 - d / px, 0.0, 1.0);
        }
        i = k.parent;
    }
    return c;
}

// What an effect reads: the box's size, in pixels; its corners' radii; the
// time, the amount and the four params it was drawn with; and the tint.
vec2 size;
vec4 radii;
float time;
float amount;
vec4 params[4];
vec3 tint;

// How far px is outside the box's rounded edge (negative: inside it).
float box_distance(vec2 px) { return sd_rounded_box(px - size * 0.5, size * 0.5, radii); }

// The image drawn through this effect at this pixel, premultiplied; white
// for an effect drawn with none.
vec4 image_here() {
    vec2 t = v_local / max(v_geom.xy, vec2(1e-6)) * 0.5 + 0.5;
    vec2 inset = 0.5 / max(v_radii.zw, vec2(1.0));
    t = clamp(t, inset, 1.0 - inset);
    vec4 c = textureLod(image, (v_radii.xy + t * v_radii.zw) / vec2(textureSize(image, 0)), 0.0);
    return vec4(c.rgb * c.a, c.a);
}
""";
let EFFECT_TAIL = """
void main() {
    EffectValues e = effects[uint(v_geom.w)];
    size = e.box.zw;
    radii = e.radii;
    time = e.time;
    amount = e.amount;
    params[0] = e.p0;
    params[1] = e.p1;
    params[2] = e.p2;
    params[3] = e.p3;
    tint = v_color.rgb;
    // The piece's edge, as shape.frag has a rectangle's.
    vec2 p = v_local;
    vec2 b = v_geom.xy;
    vec2 lo = -b;
    vec2 hi = b;
    float away = 4.0 * v_px;
    float hard = 1.0;
    if ((v_flags & 2u) != 0u) { lo.x -= away; hard *= step(-b.x, p.x); }
    if ((v_flags & 4u) != 0u) { lo.y -= away; hard *= step(-b.y, p.y); }
    if ((v_flags & 8u) != 0u) { hi.x += away; hard *= 1.0 - step(b.x, p.x); }
    if ((v_flags & 16u) != 0u) { hi.y += away; hard *= 1.0 - step(b.y, p.y); }
    float d = sd_rounded_box(p - (lo + hi) * 0.5, (hi - lo) * 0.5, vec4(0.0));
    float coverage = clamp(0.5 - d / v_px, 0.0, 1.0) * hard;
    if ((v_flags & 32u) != 0u) coverage = d < 0.0 ? min(hard * 1e6, 1.0) : 0.0;
    // The whole's rounded corners, past any outset.
    if (any(greaterThan(radii, vec4(0.0)))) {
        vec4 r = step(vec4(1e-6), radii) * (radii + e.outset);
        vec2 half_size = size * 0.5 + e.outset;
        coverage *= clamp(0.5 - sd_rounded_box(v_user - e.box.xy - size * 0.5, half_size, r) / v_px, 0.0, 1.0);
    }
    vec2 pixel = gl_FragCoord.xy + origin;
    coverage *= clip_coverage(v_clip, pixel);
    vec2 px = v_user - e.box.xy;
    result = blend_out(effect(px, px / max(size, vec2(1e-6))) * v_color.a * coverage, blend);
}
""";

struct Effect { id: i32 = 0 }
struct EffectEntry { fs: const u8[:], pipelines: gfx::Pipeline[4], opened: i64 }
var effect_entries: EffectEntry[>..] = [];

// src/shaders' EffectValues (std430: 112 bytes).
struct EffectGPU { box: float4, radii: float4, params: float4[4], time: f32, amount: f32, outset: f32, spare: f32 }
var effect_values: EffectGPU[>..] = [];

// What an effect is drawn with.
struct EffectLook {
    time: f64 = 0.0,
    amount: f64 = 1.0,
    params: float4[4] = [float4_0; 4],
    radii: float4 = float4_0,                   // the box's corners
    outset: f64 = 0.0,                          // how far past the box it may draw
    ring: f64 = 0.0,                            // > 0: only this far in from the box's edge, and the outset
    color: Color = WHITE,                       // its alpha the opacity; its color the shader's `tint`
    blend: i32 = 0,                             // BLEND_NORMAL, ADD, MULTIPLY or REPLACE
}

fn effect(fs: const u8[:]) -> Effect {
    effect_entries.push(EffectEntry { fs, [gfx::Pipeline { 0 }; 4], -1 });
    Effect { effect_entries.len as i32 }
}

// The effect's pipeline for a batch's blend, made when first used, and
// again when gfx was opened again.
fn effect_pipeline(id: i32, blend: i32) -> gfx::Pipeline {
    let entry .= effect_entries[(id - 1) as i64];
    if entry.opened != gfx::open_count() {
        entry.pipelines = [gfx::Pipeline { 0 }; 4];
        entry.opened = gfx::open_count();
    }
    if entry.pipelines[blend].id == 0 {
        let modes: i32[4] = [gfx::BLEND_PREMULTIPLIED, gfx::BLEND_ADD, gfx::BLEND_MULTIPLY, gfx::BLEND_NONE];
        entry.pipelines[blend] = gfx::pipeline(embed_shader("src/shaders/shape.vert"), entry.fs,
                                               gfx::PipelineDesc { blend: modes[blend] });
    }
    entry.pipelines[blend]
}

// One rectangle of an effect: `values` its index in effect_values, `src`
// the part of the image it shows, in texels.
fn effect_piece(e: Effect, d: Rect, hard: u32, values: i64, src: float4, texture: gfx::Texture, sampler: i64,
                color: float4, blend: i32) {
    guard drawing();
    if instances.len >= MAX_INSTANCES { return; }
    let flags = if state.aliased { hard | FLAG_ALIASED } else { hard };
    let local = box_at(d.x, d.y, d.w, d.h);
    let m = mul(state.transform, local);
    let g = float4 { d.w * 0.5, d.h * 0.5, 0.0, values };
    if in_layer() { note_instance(KIND_RECT, flags, g, m); }
    instances.push(Instance { m: float4 { m.a, m.b, m.c, m.d }, t: float2 { m.tx, m.ty },
                              kind: KIND_RECT, flags: flags, geom: g, radii: src, color: color,
                              lm: float4 { local.a, local.b, local.c, local.d },
                              lt: float2 { local.tx, local.ty }, paint: 0, clip: state.clip });
    batch(BATCH_DRAW, shape_refs(instances.len - 1, SHAPE_QUAD, 6), 6,
          PaintKey { color: color, paint: 0, blend: blend, texture: texture, sampler: sampler, effect: e.id });
}

fn effect_values_of(box: Rect, look: EffectLook) -> i64 {
    effect_values.push(EffectGPU { float4 { box.x, box.y, box.w, box.h }, look.radii, look.params, look.time as f32,
                                   look.amount as f32, look.outset as f32, 0.0 });
    effect_values.len - 1
}

// The effect over the box, and as far past it as look.outset says.
fn effect_rect(e: Effect, box: Rect, look: EffectLook = EffectLook { .. }) {
    guard drawing();
    if e.id == 0 { misuse("effect_rect: no effect"); return; }
    let v = effect_values_of(box, look);
    let c = to_float4(look.color);
    let o = look.outset as f32;
    let outer = Rect { box.x - o, box.y - o, box.w + o * 2.0, box.h + o * 2.0 };
    let none = float4_0;
    let white = gfx::Texture { 0 };
    let band = (look.ring as f32) + o;
    if look.ring <= 0.0 || band * 2.0 >= min(outer.w, outer.h) {
        effect_piece(e, outer, 0, v, none, white, 2, c, look.blend);
        return;
    }
    // Four strips, the top and bottom the whole width, meeting hard.
    effect_piece(e, Rect { outer.x, outer.y, outer.w, band }, FLAG_HARD_BOTTOM, v, none, white, 2, c, look.blend);
    effect_piece(e, Rect { outer.x, outer.y + outer.h - band, outer.w, band }, FLAG_HARD_TOP, v, none, white, 2, c, look.blend);
    let side_y = outer.y + band;
    let side_h = outer.h - band * 2.0;
    effect_piece(e, Rect { outer.x, side_y, band, side_h }, FLAG_HARD_TOP | FLAG_HARD_BOTTOM | FLAG_HARD_RIGHT, v, none, white, 2, c, look.blend);
    effect_piece(e, Rect { outer.x + outer.w - band, side_y, band, side_h }, FLAG_HARD_TOP | FLAG_HARD_BOTTOM | FLAG_HARD_LEFT, v, none, white, 2, c, look.blend);
}

// A nine-slice run through an effect: what image_here() gives the shader.
// `px` and `uv` run over dst as a whole, across the pieces.
struct EffectTint { effect: Effect, values: i64, color: float4, blend: i32 }
fn draw_image(t: gfx::Texture, dst: Rect, src: Rect, part: bool, tint: EffectTint, chosen: i64, hard: u32) {
    let filter = if chosen != FILTER_DEFAULT { chosen } else if state.aliased { FILTER_NEAREST } else { FILTER_LINEAR };
    guard src.w != 0.0 && src.h != 0.0 else { return; }
    // Clamped, linear or nearest: gfx2d.goose's samplers.
    let sampler = (if filter == FILTER_NEAREST { 3 } else { 0 }) + 2;
    effect_piece(tint.effect, dst, hard, tint.values, float4 { src.x, src.y, src.w, src.h }, t, sampler, tint.color, tint.blend);
}
fn nine_slice(e: Effect, t: gfx::Texture, dst: Rect, src: Rect, insets: float4, desc: SliceDesc,
              look: EffectLook = EffectLook { .. }, filter: i64 = FILTER_DEFAULT) {
    guard drawing();
    if e.id == 0 { misuse("nine_slice: no effect"); return; }
    nine_slice_with(t, dst, src, insets, desc,
                    EffectTint { e, effect_values_of(dst, look), to_float4(look.color), look.blend }, filter);
}
