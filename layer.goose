// gfx2d's clips and layers, each around a block.
//
//   gfx2d::clip_rounded_rect(20, 20, 200, 120, 16) {
//       gfx2d::image(photo, gfx2d::rect_of(0, 0, 240, 160));     // only inside the rounded rect
//   };
//   gfx2d::layer(gfx2d::LayerDesc { opacity: 0.5, blend: gfx2d::BLEND_SCREEN,
//                                   shadow: gfx2d::rgba(0x000000, 0.4),
//                                   shadow_offset: float2 { 4, 6 }, shadow_blur: 6 }) {
//       gfx2d::circle(100, 100, 40, gfx2d::RED);     // drawn together, then composited
//       gfx2d::circle(130, 100, 40, gfx2d::BLUE);
//   };
//
// A clip limits what the draws in its block cover, antialiased at its edge,
// and nested clips limit each other. A rectangle, rounded rectangle, circle
// or ellipse clip is worked out in the fragment shader, under any transform,
// for nothing but a few instructions a pixel. A path clip is drawn into a
// mask texture first, in a pass of its own.
//
// A layer draws its block into a texture of its own, and then composites it
// where it was opened: at an opacity, as one (overlaps inside it do not
// show through each other), by a blend mode, blurred, with a drop shadow.
// The fixed-function modes (NORMAL, ADD, MULTIPLY, REPLACE) composite in one
// draw; the others need what is under the layer, so the target is copied
// first, and the copy blended with in the shader. Each layer costs passes:
// the layer's, one for the target after it, and two per blur.
//
// Layers and masks are textures of the size of what they drew (the target's
// at most), from a pool kept between frames, and each goes back to it once
// it has been composited, so layers one after another share one.

namespace gfx2d;

import std;
import vec;
import math;
import gfx;
import color;
import transform;
import paint;
import path;

// --- clips ---------------------------------------------------------------------------

fn add_clip(c: ClipGPU, mask: gfx::Texture) -> u32 {
    clips.push(c);
    clip_masks.push(mask);
    (clips.len - 1) as u32
}

// The block drawn under a clip of `kind`: a box or ellipse of half extents
// `half`, centered on the origin of `local`, under the current transform.
fn clip_shape<F>(kind: u32, local: Affine, half: float2, radii: float4) {
    guard drawing();
    let parent = state.clip;
    let m = mul(state.transform, local);
    let inv, ok = invert(m);
    // A transform that flattens the clip to nothing leaves nothing inside.
    let h = if ok { half } else { float2_0 };
    state.clip = add_clip(ClipGPU { m: float4 { inv.a, inv.b, inv.c, inv.d }, t: float2 { inv.tx, inv.ty },
                                    kind: kind, parent: parent, geom: float4 { h.x, h.y, 0.0, 0.0 },
                                    radii: radii }, clip_masks[parent]);
    F();
    state.clip = parent;
}

fn clip_rect<F>(x: f64, y: f64, w: f64, h: f64) {
    clip_shape(CLIP_BOX, box_at(x, y, w, h), float2 { (abs(w) * 0.5) as f32, (abs(h) * 0.5) as f32 },
               float4_0) { F(); };
}
fn clip_rect<F>(r: Rect) { clip_rect(r.x, r.y, r.w, r.h) { F(); }; }
fn clip_rounded_rect<F>(x: f64, y: f64, w: f64, h: f64, r: f64) {
    clip_rounded_rect(x, y, w, h, radii(r)) { F(); };
}
// Each corner its own radius: top left, top right, bottom right, bottom left.
fn clip_rounded_rect<F>(x: f64, y: f64, w: f64, h: f64, corner_radii: float4) {
    clip_shape(CLIP_BOX, box_at(x, y, w, h), float2 { (abs(w) * 0.5) as f32, (abs(h) * 0.5) as f32 },
               fit_radii(w, h, corner_radii)) { F(); };
}
fn clip_ellipse<F>(cx: f64, cy: f64, rx: f64, ry: f64) {
    clip_shape(CLIP_ELLIPSE, translation(cx, cy), float2 { abs(rx) as f32, abs(ry) as f32 },
               float4_0) { F(); };
}
fn clip_circle<F>(cx: f64, cy: f64, r: f64) { clip_ellipse(cx, cy, r, r) { F(); }; }

// The block drawn only inside the path, filled by `rule`: the path is drawn
// into a mask texture (under the clips already in effect, so it carries
// them), and everything in the block multiplied by it.
fn clip_path<F>(p: const Path&, rule: i64 = NONZERO) {
    guard drawing();
    let parent = state.clip;
    let back = passes[state.pass];
    let mark = taken.len;
    let slot = placeholder();
    open_pass(slot, gfx::Texture { 0 }, 1, true);
    let mask_pass = state.pass;
    // The mask is not drawn on the target: a layer around the clip notes
    // what the block draws inside it, not the mask.
    layer_bounds.push(Bounds { .. });
    fill(p, WHITE, rule);
    // The mask has a border of nothing wherever it stops inside the target,
    // for the sampler to clamp to, outside it.
    var sc = scissor_of(inflate(layer_bounds.pop(), float2 { 2.0, 2.0 }));
    if is_nothing(sc) { sc = Scissor { 0, 0, 1, 1 }; }
    let mask = fit(sc, 1, gfx::R8, mask_pass);
    settle(mask_pass, slot, mask);
    open_pass(back.target, back.resolve, back.samples, false);
    state.clip = add_clip(ClipGPU { kind: CLIP_MASK, parent: 0,
                                    geom: float4 { mask.w, mask.h, mask.x, mask.y }, .. }, mask.tex);
    F();
    state.clip = parent;
    give_back(mark);
}

// --- layers --------------------------------------------------------------------------

// Paint.blend's fixed-function modes are paint.goose's BLEND_NORMAL, ADD,
// MULTIPLY and REPLACE. These are for layers only: the W3C's separable
// blend modes, and the Porter-Duff operators that source-over (NORMAL),
// lighter (ADD) and copy (REPLACE) are not. In a clip, a layer changes the
// target inside the clip only, whatever its mode.
let BLEND_SCREEN = 4;
let BLEND_OVERLAY = 5;
let BLEND_DARKEN = 6;
let BLEND_LIGHTEN = 7;
let BLEND_COLOR_DODGE = 8;
let BLEND_COLOR_BURN = 9;
let BLEND_HARD_LIGHT = 10;
let BLEND_SOFT_LIGHT = 11;
let BLEND_DIFFERENCE = 12;
let BLEND_EXCLUSION = 13;
let BLEND_ERASE = 14;       // what is under the layer, cleared where the layer is (destination-out)
let BLEND_KEEP = 15;        // what is under the layer, kept only where the layer is (destination-in)
let BLEND_SOURCE_IN = 16;           // the layer where something is under it, and nothing else
let BLEND_SOURCE_OUT = 17;          // the layer where nothing is under it, and nothing else
let BLEND_SOURCE_ATOP = 18;         // the layer over what is under it, only where that is
let BLEND_DESTINATION_OVER = 19;    // the layer under what is under it
let BLEND_DESTINATION_ATOP = 20;    // what is under the layer over it, only where the layer is
let BLEND_XOR = 21;                 // each where the other is not
let BLEND_LAST = 21;

// The modes that clear the target where the layer is not (inside the clip
// the layer is in): they composite all of it, not only where the layer
// drew, and a layer that drew nothing clears it.
fn clears_outside(blend: i64) -> bool {
    blend == BLEND_KEEP || blend == BLEND_SOURCE_IN || blend == BLEND_SOURCE_OUT ||
    blend == BLEND_DESTINATION_ATOP
}

struct LayerDesc {
    opacity: f64 = 1.0,
    blend: i32 = 0,                             // BLEND_NORMAL
    blur: f64 = 0.0,                            // the layer blurred: a gaussian's sigma, pixels
    shadow: Color = Color { 0.0, 0.0, 0.0, 0.0 },   // a drop shadow's color; transparent: none
    shadow_offset: float2 = float2 { 0.0, 0.0 },
    shadow_blur: f64 = 0.0,                     // the shadow's sigma, pixels
    color_matrix: ColorMatrix = COLOR_IDENTITY, // the layer's colors run through it (not the shadow's)
}

// A blur of sigma at least this (pixels) runs at half resolution, and of
// twice it at a quarter: the layer is box-downsampled, blurred there with
// the sigma scaled, and upsampled by the composite's linear sampler. The
// blur's cost falls by the square of the factor; what the box and the
// upsample add to the blur is taken off the sigma, so the result keeps
// the gaussian's width. A test may raise it to compare the two.
var BLUR_DOWNSAMPLE_FROM: f32 = 5.0;

// How a blur of some sigma runs: at 1 / factor of the target's resolution,
// with `sigma` there, reaching `reach` texels there past what was drawn
// (3 sigma and a texel; at a lower resolution a texel more each for the
// rounding to texels and the upsample's interpolation).
struct BlurPlan { factor: i64, sigma: f32, reach: f32 }
fn blur_plan(sigma_in: f64) -> BlurPlan {
    let sigma = sigma_in as f32;
    var f = 1;
    if sigma >= BLUR_DOWNSAMPLE_FROM { f = 2; }
    if sigma >= 2.0 * BLUR_DOWNSAMPLE_FROM { f = 4; }
    if f == 1 { return BlurPlan { 1, sigma, 3.0 * sigma + 1.0 }; }
    // The box over f texels has variance (f^2 - 1) / 12, the linear
    // upsample's tent f^2 / 6: the gaussian supplies the rest.
    let added = (3.0 * f * f - 1.0) / 12.0;
    let low = sqrt(max(sigma * sigma - added, 1.0)) / f;
    BlurPlan { f, low, ceil((3.0 * sigma + 1.0) / f) + 2.0 }
}
// How far past what was drawn (target pixels) the layer's texture must be
// cleared for the blur's reads to see nothing but the layer: the first
// pass reads its reach beyond what it writes, which is the reach beyond
// what the second reads; a downsample reads its taps' box further.
fn clear_reach(p: BlurPlan) -> f32 {
    if p.factor == 1 { 2.0 * p.reach } else { p.factor * (2.0 * p.reach + 3.0) }
}
fn low_size(factor: i64) -> i64, i64 {
    return (state.width + factor - 1) / factor, (state.height + factor - 1) / factor;
}
fn low_bounds(b: Bounds, factor: i64) -> Bounds {
    let k = 1.0 / factor;
    Bounds { b.lo * k, b.hi * k }
}

// `src` downsampled by `factor` into a texture of the pool for the pixels
// `room`, over `b` (what was drawn) grown by what a blur of `reach` there
// reads.
fn downsampled(src: Area, factor: i64, reach: f32, b: Bounds, room: Scissor) -> Area {
    let w, h = low_size(factor);
    let down = fit(room, factor, gfx::RGBA8, passes.len);
    let by = 2.0 * reach + 1.0;
    blur_pass(src, down, float2_0, 0.0, scissor_in(inflate(low_bounds(b, factor), float2 { by, by }), w, h),
              factor);
    down
}

// `src` blurred both ways as `p` plans, into a texture of the pool for the
// pixels `room`, at the target's resolution or the plan's fraction of it:
// within `b`, what was drawn, grown by the blur's reach. At a lower
// resolution `down` is `src` already downsampled by the plan's factor, and
// is what is blurred. The first pass reads the reach across and writes what
// the second reads, the reach further up and down; outside what either
// writes the pool's textures hold whatever they did.
fn blurred(src: Area, p: BlurPlan, b: Bounds, down: Area, room: Scissor) -> Area {
    let w, h = low_size(p.factor);
    let bl = low_bounds(b, p.factor);
    let from = if p.factor == 1 { src } else { down };
    let across = fit(room, p.factor, gfx::RGBA8, passes.len);
    let out = fit(room, p.factor, gfx::RGBA8, passes.len);
    let reach = p.reach;
    blur_pass(from, across, float2 { 1.0, 0.0 }, p.sigma,
              scissor_in(inflate(bl, float2 { reach, 2.0 * reach }), w, h));
    blur_pass(across, out, float2 { 0.0, 1.0 }, p.sigma, scissor_in(inflate(bl, float2 { reach, reach }), w, h));
    out
}

// A composite of `layer` (the blur's scale, if it was blurred, in u), which
// has something for the pixels `valid`, as a batch.
fn composite(layer: Area, backdrop: Area, u: CompositeUniforms, valid: Scissor, scissor: Scissor) {
    var u = u;
    u.valid = float4 { valid.x, valid.y, valid.x + valid.w, valid.y + valid.h };
    u.area = float4 { layer.x, layer.y, layer.right, layer.bottom };
    u.backdrop_origin = float2 { backdrop.x, backdrop.y };
    composites.push(Composite { layer: layer.tex, backdrop: backdrop.tex, u: u, scissor: scissor });
    let pipeline = if u.blend <= BLEND_REPLACE { u.blend as i32 } else { BLEND_REPLACE as i32 };
    batches.push(Batch { kind: BATCH_COMPOSITE, first: composites.len - 1, count: 1, blend: pipeline,
                         texture: gfx::Texture { 0 }, sampler: 2, mask: clip_masks[u.clip] });
}

// A layer's contents composited onto the pass `back` (open) in `blend`,
// with what is under them copied first for a mode that blends with it.
fn composite_mode(back: Pass, content: Area, valid: Scissor, blend: i64, opacity: f64, clip: u32, scale: f32,
                  sc: Scissor, matrix: ColorMatrix = COLOR_IDENTITY) {
    var backdrop = Area { .. };
    if blend > BLEND_REPLACE {
        // What is under the layer, copied, to blend with: from the target, or
        // where a multisampled one resolves.
        backdrop = fit(sc, 1, gfx::RGBA8, passes.len);
        close_pass();
        blur_pass(whole(if back.resolve.id != 0 { back.resolve } else { back.target }), backdrop, float2_0, 0.0, sc);
        if back.resolve.id != 0 { refill(back.target, back.resolve); }
        open_pass(back.target, back.resolve, back.samples, false);
    }
    composite(content, backdrop, CompositeUniforms { opacity: opacity as f32, blend: clamp(blend, 0, BLEND_LAST) as u32,
                                                     clip: clip, scale: scale,
                                                     filtered: if is_identity(matrix) { 0 } else { 1 },
                                                     matrix: matrix, .. }, valid, sc);
}

// The block drawn into a layer, composited as `d` says. The layer's texture
// is picked when the block has closed, the size of what it drew, grown by
// the blur's and the shadow's reach; until then its passes draw into a
// placeholder. Blurs and the backdrop's copy are fitted the same way. All of
// it goes back to the pool once composited. A block that draws nothing
// leaves no passes behind.
fn layer<F>(d: LayerDesc) {
    guard drawing();
    let back = passes[state.pass];
    let back_pass = state.pass;
    let clip = state.clip;
    let mark = taken.len;
    let first_batch = batches.len;
    let first_ref = refs.len;
    let slot = placeholder();
    open_pass(slot, gfx::Texture { 0 }, 1, true);
    let layer_pass = state.pass;
    layer_bounds.push(Bounds { .. });
    // The layer's contents are clipped where it is composited.
    state.clip = 0;
    F();
    state.clip = clip;
    close_pass();
    let drawn = layer_bounds.pop();
    let shadowed = d.shadow.a > 0.0;
    let bp = blur_plan(d.blur);
    let sp = blur_plan(if shadowed { d.shadow_blur } else { 0.0 });
    let reach = max(clear_reach(bp), clear_reach(sp));
    let cleared = scissor_of(inflate(drawn, float2 { reach, reach }));
    if is_empty(drawn) || is_nothing(cleared) {
        // Nothing drawn, or nothing in the target: the layer's passes, and
        // those of the layers in it, are dropped, and the pass it was opened
        // over goes on; but for a mode that clears where the layer is not,
        // nothing at all is composited over the whole target. (References go
        // too: batches go on as if they ran on from the last.)
        passes.resize(layer_pass);
        batches.resize(first_batch);
        refs.resize(first_ref);
        state.pass = back_pass;
        if clears_outside(d.blend) {
            composite_mode(back, Area { renderer.white, 0, 0, 1, 1, 0, 0 }, Scissor { 0, 0, 0, 0 }, d.blend, 0.0,
                           clip, 1.0, Scissor { 0, 0, state.width, state.height });
        }
        give_back(mark);
        return;
    }
    let tex = fit(cleared, 1, gfx::RGBA8, layer_pass);
    settle(layer_pass, slot, tex);
    let content_reach = (3.0 * d.blur + 1.0) as f32;
    let content_bounds = inflate(drawn, float2 { content_reach, content_reach });
    // A blur at a lower resolution starts from the layer downsampled: once
    // for both the blur and the shadow when they run at the same one.
    var down = Area { .. };
    var shadow_down = Area { .. };
    if bp.factor > 1 {
        let r = if shadowed && sp.factor == bp.factor { max(bp.reach, sp.reach) } else { bp.reach };
        down = downsampled(tex, bp.factor, r, drawn, cleared);
    }
    if shadowed && sp.factor > 1 {
        shadow_down = if sp.factor == bp.factor { down } else { downsampled(tex, sp.factor, sp.reach, drawn, cleared) };
    }
    let content = if d.blur > 0.0 { blurred(tex, bp, drawn, down, cleared) } else { tex };
    var shadow = Area { .. };
    var shadow_bounds = Bounds { .. };
    let shadow_reach = (3.0 * d.shadow_blur + 1.0) as f32;
    if shadowed {
        shadow = if d.shadow_blur > 0.0 { blurred(tex, sp, drawn, shadow_down, cleared) } else { tex };
        shadow_bounds = offset(inflate(drawn, float2 { shadow_reach, shadow_reach }),
                               d.shadow_offset);
    }
    open_pass(back.target, back.resolve, back.samples, false);
    if shadowed {
        let sc = scissor_of(shadow_bounds);
        if !is_nothing(sc) {
            composite(shadow, Area { .. },
                      CompositeUniforms { tint: to_float4(d.shadow), offset: d.shadow_offset,
                                          opacity: d.opacity as f32, blend: BLEND_NORMAL as u32, shadow: 1,
                                          clip: clip, scale: if d.shadow_blur > 0.0 { sp.factor } else { 1.0 },
                                          .. },
                      scissor_of(inflate(drawn, float2 { shadow_reach, shadow_reach })), sc);
        }
    }
    // KEEP and the like change the target wherever the layer is not, so
    // they need all of it.
    let valid = scissor_of(content_bounds);
    let sc = if clears_outside(d.blend) { Scissor { 0, 0, state.width, state.height } } else { valid };
    if !is_nothing(sc) {
        composite_mode(back, content, valid, d.blend, d.opacity, clip, if d.blur > 0.0 { bp.factor as f32 } else { 1.0 },
                       sc, d.color_matrix);
    }
    // What this layer puts on the target counts as drawn by the one around it.
    if in_layer() {
        let outer .= layer_bounds[layer_bounds.len - 1];
        let mine = if shadowed { union(content_bounds, shadow_bounds) } else { content_bounds };
        extend(outer, mine.lo);
        extend(outer, mine.hi);
    }
    give_back(mark);
}
fn layer<F>(opacity: f64) { layer(LayerDesc { opacity: opacity as f32 }) { F(); }; }
