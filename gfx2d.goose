// gfx2d: 2D drawing on gfx. This file is the entry: frames and passes, the
// current transform, the shapes (rectangles, rounded rectangles, circles,
// ellipses, pies, arcs, rings, lines, box shadows), filled or outlined and
// antialiased by their signed distance in the fragment shader, images, the
// drawing of paths, pixel art, and the renderer that uploads a frame and
// draws it. Colors, transforms, paints, paths, text, clips and layers are
// the other modules', all in this namespace. docs/gfx2d.md is the
// reference; docs/design.md the plan and its reasoning.
//
// Drawing happens between begin and end, or in frame's block:
//
//   while gfx::frame() {
//       gfx2d::frame(gfx2d::WHITE) {
//           gfx2d::circle(400, 300, 100, gfx2d::RED);
//       };
//   }
//
// Draws are recorded and drawn at end(), in the order they were made, in a
// gfx pass of gfx2d's own: so begin/end go between a program's own passes,
// not inside one, and 2D drawing goes before or after 3D drawing and ui as
// the program likes.
//
// Coordinates are pixels, y down, as gfx's screen has them; angles are
// radians, clockwise on the screen. Colors are color.goose's; geometry is
// transform.goose's.
//
// Errors are gfx's two kinds. Using gfx2d wrongly (drawing outside begin and
// end, a pop with nothing pushed, begin twice) is printed as it happens and
// aborts the program at end().

namespace gfx2d;

import std;
import vec;
import math;
import os;
import gfx;
import color;
import transform;
import paint;
import path;
import text;
import layer;
import effect;

// --- instances: src/shaders/shape.glsl ------------------------------------------

let KIND_RECT: u32 = 0;
let KIND_ELLIPSE: u32 = 1;
let KIND_PIE: u32 = 2;
let KIND_ARC: u32 = 3;
let KIND_ARC_BUTT: u32 = 4;
let KIND_GLYPH: u32 = 5;
let KIND_SHADOW: u32 = 6;

let FLAG_STROKE: u32 = 1;
// A rectangle's sides drawn hard (shape.glsl): where pieces meet.
let FLAG_HARD_LEFT: u32 = 2;
let FLAG_HARD_TOP: u32 = 4;
let FLAG_HARD_RIGHT: u32 = 8;
let FLAG_HARD_BOTTOM: u32 = 16;
// No antialiasing: a pixel is covered or not, by its center (antialias()).
let FLAG_ALIASED: u32 = 32;
// A glyph's atlas texels are coverage, drawn one to a pixel (text.goose's
// small text), not a distance field.
let FLAG_COVERAGE: u32 = 64;
// A glyph's glow: its distance field's outside, from 1 at the edge to 0 at
// geom.z (local units), the quad grown by it.
let FLAG_GLOW: u32 = 128;

// One shape, as the shaders read it from a storage buffer: std430 lays
// these fields out with no padding, 112 bytes.
struct Instance {
    m: float4,              // a, b, c, d of the local-to-pixel transform
    t: float2,              // its translation
    kind: u32,
    flags: u32,
    geom: float4,
    radii: float4,
    color: float4,
    lm: float4,             // local space to the paint's space
    lt: float2,
    paint: u32,             // in paints; 0: the color alone
    clip: u32,              // in clips; 0: none
}

// One paint, as src/shaders/paint.glsl reads it: 96 bytes in std430.
struct PaintGPU {
    kind: u32,
    spread: u32,
    image_mode: u32,        // IMAGE_*, or IMAGE_NONE
    flags: u32,             // PAINT_SCREEN | wrap << 4
    g0: float4,
    g1: float4,             // radius, 0, the ramp's row, opacity
    im: float4,
    it: float4,             // tx, ty, 1 for a part of the texture, 0
    src: float4,
}

let IMAGE_NONE: u32 = 255;
let PAINT_SCREEN: u32 = 1;
let PAINT_SHAPE: u32 = 2;
let INSTANCE_SIZE = 112;
let PAINT_SIZE = 96;

// One vertex of a tessellated path, as src/shaders/shape.glsl reads it: 24
// bytes, since a frame of strokes can upload a million of them.
struct MeshVertex {
    pos: float2,            // pixels
    user: float2,           // the space it was drawn in, for its paint
    color: u8[4],           // sRGB, straight; alpha times the coverage there
    draw: u32,              // in mesh_draws
}

// What the vertices of one mesh drawn share: 8 bytes in std430. A mesh's
// clip is here, as a shape's is in its instance, so that meshes under
// different clips, and the shapes between them, are one batch.
struct MeshDraw {
    paint: u32,             // in paints; 0: the color alone
    clip: u32,              // in clips; 0: none
}
let MESH_DRAW_SIZE = 8;

// The vertex stream: a u32 a vertex, which shape.vert follows to a mesh
// vertex (REF_MESH and its index) or to an instance (its index from
// REF_SHIFT up, a SHAPE_* drawing of it and one of that drawing's
// vertices). So a frame holds at most 2^24 instances and 2^31 mesh vertices.
let REF_MESH: u32 = 0x80000000;
let REF_SHIFT: u32 = 7;
let MAX_INSTANCES = 1 << 24;
fn shape_ref(instance: i64, mode: u32, vertex: i64) -> u32 {
    ((instance as u32) << REF_SHIFT) | (mode << 5) | (vertex as u32)
}

// A clip, as src/shaders/clip.glsl reads it: 64 bytes in std430.
struct ClipGPU {
    m: float4,              // pixels to the clip's local space
    t: float2,
    kind: u32,              // CLIP_*
    parent: u32,
    geom: float4,           // half extents; a mask's size
    radii: float4,
}
let CLIP_NONE: u32 = 0;
let CLIP_BOX: u32 = 1;
let CLIP_ELLIPSE: u32 = 2;
let CLIP_MASK: u32 = 3;
let CLIP_SIZE = 64;

// The shaders' uniform blocks, rounded to 16 bytes as std140 does.
struct FrameUniforms { view: float4 }
struct BlendUniforms { blend: u32, pad 4, origin: float2 }     // origin: the pass's, the target pixel at its texture's corner
// origin: the pass's; scale: target pixels a texel of the layer; filtered: 1
// to run the layer's colors through matrix; valid: the pixels of the target
// the layer has anything for, nothing outside (x0, y0, x1, y1); area: where
// its texture holds them, in its texels, as if it were the whole target at
// its resolution (the same order).
struct CompositeUniforms { tint: float4, offset: float2, origin: float2, opacity: f32, blend: u32, shadow: u32,
                           clip: u32, scale: f32 = 1.0, filtered: u32 = 0, backdrop_origin: float2,
                           valid: float4, area: float4, matrix: ColorMatrix = COLOR_IDENTITY }
// scale: source texels a target texel, for a downsample; origin and
// src_origin: where the target's and the source's textures start, each in
// its own texels; src_end: where the source stops, from its texture's
// corner, which reads go no further than.
struct BlurUniforms { dir: float2, sigma: f32, scale: f32 = 1.0, origin: float2, src_origin: float2,
                      src_end: float2, pad 8 }

// How a line or an arc ends.
let CAP_BUTT = 0;       // at the end point
let CAP_ROUND = 1;      // a half circle past it
let CAP_SQUARE = 2;     // half the width past it

// --- state -------------------------------------------------------------------------

// What gfx2d keeps of the GPU, made again when gfx is opened again.
struct Renderer {
    opened: i64 = -1,                   // the gfx::open_count() these were made under
    pipelines: gfx::Pipeline[4] = [gfx::Pipeline { 0 }; 4],     // shapes and meshes, by BLEND_*
    solid_pipelines: gfx::Pipeline[4] = [gfx::Pipeline { 0 }; 4],   // rectangles' interiors
    refs: gfx::Buffer = gfx::Buffer { 0 },          // the vertex stream
    ref_bytes: i64 = 0,
    vertices: gfx::Buffer = gfx::Buffer { 0 },      // mesh vertices, as storage
    vertex_bytes: i64 = 0,
    mesh_draws: gfx::Buffer = gfx::Buffer { 0 },
    mesh_draw_bytes: i64 = 0,
    instances: gfx::Buffer = gfx::Buffer { 0 },
    instance_bytes: i64 = 0,
    paints: gfx::Buffer = gfx::Buffer { 0 },
    paint_bytes: i64 = 0,
    ramps: gfx::Texture = gfx::Texture { 0 },   // RAMP_WIDTH wide, a gradient a row
    ramp_rows: i64 = 0,                 // its height
    ramp_uploaded: i64 = 0,             // the rows of ramp_pixels it holds
    white: gfx::Texture = gfx::Texture { 0 },   // bound where a paint has no image
    // By filter * 3 + wrap: FILTER_* and gfx's REPEAT, MIRROR, CLAMP.
    samplers: gfx::Sampler[6] = [gfx::Sampler { 0 }; 6],
    clips: gfx::Buffer = gfx::Buffer { 0 },
    clip_bytes: i64 = 0,
    effect_values: gfx::Buffer = gfx::Buffer { 0 },
    effect_value_bytes: i64 = 0,
    // Layers composited, by gfx blend: the fixed-function modes, and NONE
    // for those the shader blends with the backdrop.
    composite: gfx::Pipeline[4] = [gfx::Pipeline { 0 }; 4],
    blur: gfx::Pipeline = gfx::Pipeline { 0 },
}
var renderer: Renderer;

// Textures a frame draws layers, masks and blurs in, kept from frame to
// frame and handed out again: taken from the pool, and handed back as soon
// as the last pass that reads them is recorded, so that layers one after
// another share a texture. One left unused goes after POOL_IDLE frames, or
// after POOL_IDLE_OTHER if it is not the target's size: a window resized
// leaves them behind by the dozen, and a small one is cheap to make again,
// while a program drawing into a texture and the screen by turns, each
// with layers, keeps both. used: taken and not handed back; drawn: taken
// this frame at all; released: how many passes the frame had when it was
// handed back, all of which may read it.
struct Pooled { texture: gfx::Texture, w: i64, h: i64, format: i32, samples: i32, used: bool,
                drawn: bool = false, idle: i64 = 0, released: i64 = 0 }
var pool: Pooled[>..<] = [];
var taken: i64[>..<] = [];      // pool indices, in the order taken, until handed back
let POOL_IDLE = 8;
let POOL_IDLE_OTHER = 2;
let FIT_WASTE = 2;

fn take(i: i64) -> gfx::Texture {
    let t .= pool[i];
    t.used = true;
    t.drawn = true;
    t.idle = 0;
    taken.push(i);
    t.texture
}
fn make_pooled(w: i64, h: i64, format: i32, samples: i32) -> i64 {
    let usage = if samples > 1 { gfx::COLOR_TARGET } else { gfx::COLOR_TARGET | gfx::SAMPLED };
    let t = gfx::texture(gfx::TextureDesc { format: format, usage: usage, width: w as i32,
                                            height: h as i32, samples: samples });
    pool.push(Pooled { t, w, h, format, samples, false, false, 0, 0 });
    pool.len - 1
}

// A texture of the pool of just this size, free now, made if there is none.
fn pooled(w: i64, h: i64, format: i32, samples: i32) -> gfx::Texture {
    for t, i in pool {
        if !t.used && t.w == w && t.h == h && t.format == format && t.samples == samples { return take(i); }
    }
    take(make_pooled(w, h, format, samples))
}

// The smallest texture of the pool at least w by h, free since the frame's
// pass `since` (nothing reads it from there on, though that may be passes
// ago: a layer's texture is picked when its block has closed), made if
// there is none. One of more than FIT_WASTE times the area won't do: taking
// it every frame would keep it from ever going. Its index in the pool.
fn pooled_fit(w: i64, h: i64, format: i32, since: i64) -> i64 {
    var best = -1;
    for t, i in pool {
        if !t.used && t.samples == 1 && t.format == format && t.w >= w && t.h >= h && t.released <= since &&
           t.w * t.h <= FIT_WASTE * w * h && (best < 0 || t.w * t.h < pool[best].w * pool[best].h) {
            best = i;
        }
    }
    if best < 0 { best = make_pooled(w, h, format, 1); }
    take(best);
    best
}

// Everything taken since `mark` (taken.len then) goes back to the pool: the
// passes so far are the last to read it.
fn give_back(mark: i64) {
    for i in taken[mark..taken.len] {
        let t .= pool[i];
        t.used = false;
        t.released = passes.len;
    }
    taken.resize(mark);
}

// What the pool holds, in bytes. A format other than R8 is taken for four
// bytes a texel: the targets' are.
fn pool_bytes() -> i64 {
    var n = 0;
    for t in pool { n += t.w * t.h * t.samples * (if t.format == gfx::R8 { 1 } else { 4 }); }
    n
}

// At a frame's end: the pool's textures the frame left unused are counted
// idle, and the ones that have outstayed their welcome released.
fn sweep_pool() {
    var keep = 0;
    for t in pool {
        var p = t;
        if !p.drawn { p.idle++; }
        let limit = if p.w == state.width && p.h == state.height { POOL_IDLE } else { POOL_IDLE_OTHER };
        if p.idle >= limit {
            gfx::release(p.texture);
        } else {
            pool[keep] = p;
            keep++;
        }
    }
    pool.resize(keep);
}

// What one draw call draws: a run of references (refs: first and count),
// shapes and meshes in any mix, in one blend mode, with one image and one
// clip mask; or a layer composited (first: its index in composites).
let BATCH_DRAW = 0;
let BATCH_COMPOSITE = 2;
// A large plain rectangle drawn as two pieces that meet without a seam: the
// ring between its edge and where it is fully covered, by the shape shader
// in a BATCH_DRAW, and that interior, by a shader that only writes the
// color. Every pixel of the shape shader fetches the instance's many values
// from the vertex shader, which made a full-screen fill cost about four
// times a plain one.
let BATCH_SOLIDS = 4;

// shape.vert's drawings of an instance, in its references.
let SHAPE_QUAD: u32 = 0;        // its quad: six vertices
let SHAPE_RING: u32 = 1;        // the quad less the interior: 24
let SHAPE_INTERIOR: u32 = 2;    // the interior: six

// The least interior, in pixels each way, worth drawing apart: below it the
// ring's extra vertices and batches cost more than the pixels save. And the
// least area, in pixels, worth a split that interrupts a batch (drawing
// after another BATCH_DRAW of its pass), which costs two draw calls (the
// interior's, and the batch's going on after it) where a rectangle at a
// pass's start (a background) costs one: a UI's panels stay one batch, a
// full-screen fill is still split. Vars, so test/headless/interiors.goose
// can turn the split off, or force it, to compare.
var solid_min_pixels: f32 = 48.0;
var solid_break_pixels: f32 = 65536.0;
struct Batch { kind: i64, first: i64, count: i64, blend: i32, texture: gfx::Texture, sampler: i64,
               mask: gfx::Texture, effect: i32 = 0 }

// A layer's compositing: its texture (or its blur's) onto the target, with
// a copy of what was under it where its blend mode needs one.
struct Composite { layer: gfx::Texture, backdrop: gfx::Texture, u: CompositeUniforms,
                   scissor: Scissor }

// The pixels a draw is limited to: a layer's passes and composites to what
// the layer drew, not the whole target. w 0: all of it.
struct Scissor { x: i64 = 0, y: i64 = 0, w: i64 = 0, h: i64 = 0 }

// The bounds, in pixels, of what a layer's block has drawn: empty while
// lo > hi.
struct Bounds { lo: float2 = float2 { 1e30, 1e30 }, hi: float2 = float2 { -1e30, -1e30 } }
fn is_empty(b: Bounds) -> bool { b.lo.x > b.hi.x || b.lo.y > b.hi.y }
fn extend(b: Bounds&, p: float2) {
    b.lo = float2 { min(b.lo.x, p.x), min(b.lo.y, p.y) };
    b.hi = float2 { max(b.hi.x, p.x), max(b.hi.y, p.y) };
}
fn inflate(b: Bounds, by: float2) -> Bounds { Bounds { b.lo - by, b.hi + by } }
fn offset(b: Bounds, by: float2) -> Bounds { Bounds { b.lo + by, b.hi + by } }
fn union(b: Bounds, c: Bounds) -> Bounds {
    Bounds { float2 { min(b.lo.x, c.lo.x), min(b.lo.y, c.lo.y) }, float2 { max(b.hi.x, c.hi.x), max(b.hi.y, c.hi.y) } }
}
// The bounds as whole pixels within the target; w 0 if none are.
fn scissor_of(b: Bounds) -> Scissor { scissor_in(b, state.width, state.height) }
// The same within a texture of w by h.
fn scissor_in(b: Bounds, w: i64, h: i64) -> Scissor {
    if is_empty(b) { return Scissor { 0, 0, 0, 0 }; }
    let x0 = clamp(floor(b.lo.x) as i64, 0, w);
    let y0 = clamp(floor(b.lo.y) as i64, 0, h);
    let x1 = clamp(ceil(b.hi.x) as i64, 0, w);
    let y1 = clamp(ceil(b.hi.y) as i64, 0, h);
    if x1 <= x0 || y1 <= y0 { return Scissor { 0, 0, 0, 0 }; }
    Scissor { x0, y0, x1 - x0, y1 - y0 }
}
// Whether the scissor lets nothing through (an empty Bounds's).
fn is_nothing(s: Scissor) -> bool { s.w == 0 && s.x == 0 && s.y == 0 && s.h == 0 }

// One Bounds per layer being drawn (layer.goose), the innermost last:
// what its block has drawn so far. Empty while no layer is open.
var layer_bounds: Bounds[>..<] = [];
fn in_layer() -> bool { layer_bounds.len > 0 }
fn note_bounds(lo: float2, hi: float2) {
    let b .= layer_bounds[layer_bounds.len - 1];
    extend(b, lo);
    extend(b, hi);
}

// A texture holding part of the target (of the frame's current size), or a
// lower resolution of it: it starts at (x, y) of the target at that
// resolution, and what was put there stops at (right, bottom). w and h: the
// texture's own size, which may be more than that.
struct Area { tex: gfx::Texture, x: i64, y: i64, w: i64, h: i64, right: i64, bottom: i64 }
// The target's size, all of it.
fn whole(t: gfx::Texture) -> Area { Area { t, 0, 0, state.width, state.height, state.width, state.height } }

// Whether layers and masks fit what they draw, or are the target's size. A
// test turns it off, to compare the two.
var FIT_LAYERS = true;
// Layers' textures are this many pixels at a time, so that one a little
// larger than the last takes the same texture.
let FIT_STEP = 64;

// A texture of the pool for the pixels `s` of the target, at 1 / factor of
// its resolution, free since pass `since`.
fn fit(s_in: Scissor, factor: i64, format: i32, since: i64) -> Area {
    let s = if FIT_LAYERS { s_in } else { Scissor { 0, 0, state.width, state.height } };
    let x = s.x / factor;
    let y = s.y / factor;
    let right = (s.x + s.w + factor - 1) / factor;
    let bottom = (s.y + s.h + factor - 1) / factor;
    fn stepped(n: i64, most: i64) -> i64 { min((n + FIT_STEP - 1) / FIT_STEP * FIT_STEP, most) }
    let w = stepped(right - x, (state.width + factor - 1) / factor);
    let h = stepped(bottom - y, (state.height + factor - 1) / factor);
    let i = pooled_fit(w, h, format, since);
    Area { pool[i].texture, x, y, pool[i].w, pool[i].h, right, bottom }
}

// Stands for the texture of a layer or mask being drawn, which is only
// picked when what it drew is known; one for each open at once.
fn placeholder() -> gfx::Texture { gfx::Texture { 0xF0000000 + layer_bounds.len as u32 } }

// The passes from `first` on drawing into or reading the placeholder get
// the real texture.
fn settle(first: i64, slot: gfx::Texture, a: Area) {
    var i = first;
    while i < passes.len {
        let p .= passes[i];
        if p.target.id == slot.id {
            p.target = a.tex;
            p.x = a.x;
            p.y = a.y;
            p.width = a.w;
            p.height = a.h;
        }
        if p.src.tex.id == slot.id { p.src = a; }
        i++;
    }
}

// A frame is passes, in order. A draw pass draws a run of batches into a
// target, multisampled and resolved into `resolve` where that is given (in
// the end only by some: resolve_where_read); a blur pass draws `src` blurred
// one way (or copied, sigma 0) into a target.
let PASS_DRAW = 0;
let PASS_BLUR = 1;
struct Pass {
    kind: i64,
    target: gfx::Texture,
    resolve: gfx::Texture,
    samples: i32,
    clear: bool,
    clear_color: float4,
    first_batch: i64,
    end_batch: i64,
    width: i64,             // the target texture's size
    height: i64,
    x: i64,                 // the target pixel at its corner, which draws are placed from
    y: i64,
    src: Area,
    blur: BlurUniforms,
    scissor: Scissor,       // a blur pass's: the pixels it writes, as the target's at its resolution
}

// The frame being recorded.
struct FrameState {
    drawing: bool,
    target: gfx::Texture,
    width: i64,
    height: i64,
    transform: Affine,
    base: f64,              // the base scale the transform starts from: pixels a unit (1 in a pixel canvas)
    pass: i64,              // the draw pass draws go into now
    clip: u32,              // the clip they are under; 0: none
    aliased: bool,          // antialiasing off
}
var state = FrameState { transform: IDENTITY, base: 1.0, .. };

// The base scale: pixels per unit of the frame's coordinates, under every
// transform block, so that a program on a high-density display draws in
// logical units (gfx works in pixels). to_local and mouse_local divide it
// back out. Kept between frames.
var frame_scale = 1.0;
fn set_scale(s: f64) {
    if !(s > 0.0) { misuse("set_scale: the scale must be positive"); return; }
    frame_scale = s;
}
fn current_scale() -> f64 { frame_scale }

var passes: Pass[>..<] = [];
var composites: Composite[>..<] = [];
var clips: ClipGPU[>..<] = [];
var clip_masks: gfx::Texture[>..<] = [];    // by clip: the mask texture its chain samples

var instances: Instance[>..<] = [];
var mesh_vertices: MeshVertex[>..<] = [];
var mesh_draws: MeshDraw[>..<] = [];
var mesh_triangles = 0;
var refs: u32[>..<] = [];
var warned_instances = false;
var batches: Batch[>..<] = [];
var paints: PaintGPU[>..<] = [];
var paint_hashes: u64[>..<] = [];          // by paint; the frame's paints are shared by a hash table
var paint_table: i64[>..<] = [];           // open addressing: paint + 1, 0 empty
var saved: Affine[>..<] = [];               // push()'s transforms

// The ramp atlas: the gradients' ramps, a row each, kept from frame to
// frame (a gradient drawn every frame is baked once) and uploaded as rows
// are added. Full, it places no more that frame (the frame's paints name
// its rows), and starts over at the next begin().
var ramp_gradients: Gradient[>..<] = [];    // by row
var ramp_pixels: u8[>..<] = [];            // RAMP_WIDTH x 4 bytes a row
var ramp_hashes: u64[>..<] = [];           // by row
var ramp_table: i64[>..<] = [];            // open addressing: row + 1, 0 empty
var RAMP_MAX_ROWS = 4096;                   // 4 MB; a variable so a test can fill it
var ramps_full = false;
var ramps_baked = 0;                        // rows added this frame
var warned_ramps = false;

// What the last end() drew.
struct Stats { instances: i64, triangles: i64, draws: i64, paints: i64,
               ramps: i64,      // gradient ramps baked this frame (ones kept from before are not counted)
               bytes: i64,      // uploaded: instances, mesh vertices and draws, references, paints, clips
               passes: i64, clips: i64,
               pool_bytes: i64 }    // held by the pool of layer, mask, blur and canvas textures
var last_stats: Stats;

var misuse_count = 0;
var last_misuse: u8[>..] = [];

fn misuse(what: const u8[:]) {
    misuse_count++;
    last_misuse.resize(0);
    last_misuse.append(what);
    write_stderr(str("gfx2d: ", what, "\n"));
}

// Aborts, saying why, if gfx2d has been used wrongly.
fn check() {
    if misuse_count > 0 { abort(str("gfx2d: ", last_misuse)); }
}

fn stats() -> Stats { last_stats }

// --- frames --------------------------------------------------------------------------

// Starts drawing into `target`, a color target, cleared to `clear`;
// multisampled `samples` times (2, 4 or 8) and resolved into it, with paths
// antialiased by the samples instead of a fringe.
fn begin(target: gfx::Texture, clear: Color, samples: i64 = 1) {
    begin_into(target, true, clear, samples);
}
// Over what `target` holds.
fn begin(target: gfx::Texture) { begin_into(target, false, TRANSPARENT, 1); }
// Into gfx's screen.
fn begin_screen(clear: Color, samples: i64 = 1) { begin(gfx::screen(), clear, samples); }
fn begin_screen() { begin(gfx::screen()); }

fn begin_into(target: gfx::Texture, clear: bool, clear_color: Color, samples: i64) {
    if state.drawing { misuse("begin: already drawing; end() the last frame first"); }
    ensure_renderer();
    begin_atlas_frame();
    begin_ramp_frame();
    let info = gfx::texture_info(target);
    state = FrameState { drawing: true, target: target, width: info.width, height: info.height,
                         transform: scaling(frame_scale), base: frame_scale, pass: 0, clip: 0,
                         aliased: false };
    for &t in pool {
        t.used = false;
        t.drawn = false;
        t.released = 0;
    }
    taken.resize(0);
    passes.resize(0);
    composites.resize(0);
    clips.resize(0);
    clip_masks.resize(0);
    clips.push(ClipGPU { kind: CLIP_NONE, .. });
    clip_masks.push(gfx::Texture { 0 });
    if samples > 1 {
        // Drawn into a multisampled texture, resolved into the target; over
        // the target's contents, copied in first, if it is not cleared.
        let msaa = pooled(info.width, info.height, info.format, samples as i32);
        if !clear { refill(msaa, target); }
        passes.push(Pass { kind: PASS_DRAW, target: msaa, resolve: target, samples: samples as i32,
                           clear: clear, clear_color: premultiplied(clear_color), width: info.width,
                           height: info.height, .. });
    } else {
        passes.push(Pass { kind: PASS_DRAW, target: target, samples: 1, clear: clear,
                           clear_color: premultiplied(clear_color), width: info.width,
                           height: info.height, .. });
    }
    state.pass = passes.len - 1;
    instances.resize(0);
    mesh_vertices.resize(0);
    mesh_draws.resize(0);
    mesh_triangles = 0;
    refs.resize(0);
    batches.resize(0);
    saved.resize(0);
    paints.resize(0);
    effect_values.resize(0);
    paint_hashes.resize(0);
    paint_table.resize(0);
    // Paint 0: the instance's color alone.
    paints.push(PaintGPU { image_mode: IMAGE_NONE, g1: float4 { 0.0, 0.0, 0.0, 1.0 }, .. });
    paint_hashes.push(0);
}

// Draws everything recorded since begin.
fn end() {
    if !state.drawing { misuse("end: not drawing; begin() first"); }
    if saved.len > 0 { misuse(str("end: ", saved.len, " push() without a pop()")); }
    check();
    state.drawing = false;
    close_pass();
    resolve_where_read();
    flush_batches();
    sweep_pool();
}

// --- passes ---------------------------------------------------------------------------

// The current draw pass ends at the batches so far.
fn close_pass() { passes[state.pass].end_batch = batches.len; }

// Draws go into `target`, of the frame's current size, from now on, in a
// pass of its own; cleared to clear_color (premultiplied) if `clear`.
fn open_pass(target: gfx::Texture, resolve: gfx::Texture, samples: i32, clear: bool,
             clear_color: float4 = float4_0) {
    close_pass();
    passes.push(Pass { kind: PASS_DRAW, target: target, resolve: resolve, samples: samples,
                       clear: clear, clear_color: clear_color, first_batch: batches.len,
                       end_batch: batches.len, width: state.width, height: state.height, .. });
    state.pass = passes.len - 1;
}

// `src` blurred along dir (a texel, (1, 0) or (0, 1)) by sigma, or copied
// for 0, into `target`, in a pass of its own between the draw passes. A
// copy into a target `scale` times smaller each way (2 or 4) averages the
// source's texels into each of the target's.
fn blur_pass(src: Area, target: Area, dir: float2, sigma: f32,
             scissor: Scissor = Scissor { .. }, scale: f32 = 1.0) {
    passes.push(Pass { kind: PASS_BLUR, target: target.tex, samples: 1, first_batch: batches.len,
                       end_batch: batches.len, width: target.w, height: target.h, x: target.x, y: target.y,
                       src: src, blur: BlurUniforms { dir: dir, sigma: sigma, scale: scale, .. },
                       scissor: scissor, .. });
}

// The multisampled `msaa` filled with what it was resolved into, all the
// samples of a pixel alike, to draw on over that. Between draw passes.
fn refill(msaa: gfx::Texture, resolved: gfx::Texture) {
    blur_pass(whole(resolved), whole(msaa), float2_0, 0.0);
    passes[passes.len - 1].clear = true;        // its samples are gone, and gfx won't load them
}

// Whether a pass does nothing: a draw pass with nothing to draw that clears
// nothing.
fn is_idle(p: const Pass&) -> bool { p.kind == PASS_DRAW && p.end_batch == p.first_batch && !p.clear }

// A pass that resolves is the last to have the samples: gfx drops them then,
// and keeps them from any other pass to the next. So of the passes into the
// multisampled target only those resolve whose picture is read before another
// draws on: the last, and the last before what is under a layer is copied.
fn resolve_where_read() {
    var is_read = true;
    var i = passes.len;
    while i > 0 {
        i--;
        let p = &passes[i];
        if p.resolve.id != 0 && !is_idle(p) {
            if !is_read { p.resolve = gfx::Texture { 0 }; }
            is_read = false;
        }
        if p.kind == PASS_BLUR && p.src.tex.id == state.target.id { is_read = true; }
    }
}

// Whether the current pass antialiases by samples, so paths need no fringe.
fn multisampled() -> bool { passes[state.pass].samples > 1 }

// The screen cleared to `clear`, the block drawn, and end(); multisampled
// `samples` times, if more than 1.
fn frame<F>(clear: Color, samples: i64 = 1) {
    begin_screen(clear, samples);
    F();
    end();
}
// The same at a base scale (set_scale), which stays set.
fn frame<F>(clear: Color, samples: i64, scale: f64) {
    set_scale(scale);
    frame(clear, samples) { F(); };
}
// Into a target of the program's.
fn draw_into<F>(target: gfx::Texture, clear: Color, samples: i64 = 1) {
    begin(target, clear, samples);
    F();
    end();
}
fn draw_into<F>(target: gfx::Texture, clear: Color, samples: i64, scale: f64) {
    set_scale(scale);
    draw_into(target, clear, samples) { F(); };
}

fn ensure_renderer() {
    if renderer.opened == gfx::open_count() { return; }
    let vs = embed_shader("src/shaders/shape.vert");
    let fs = embed_shader("src/shaders/shape.frag");
    let solid_fs = embed_shader("src/shaders/solid.frag");
    renderer = Renderer { opened: gfx::open_count() };
    let modes: i32[4] = [gfx::BLEND_PREMULTIPLIED, gfx::BLEND_ADD, gfx::BLEND_MULTIPLY,
                         gfx::BLEND_NONE];
    for mode, i in modes {
        renderer.pipelines[i] = gfx::pipeline(vs, fs, gfx::PipelineDesc { blend: mode });
        renderer.solid_pipelines[i] = gfx::pipeline(vs, solid_fs, gfx::PipelineDesc { blend: mode });
    }
    let filters: i32[2] = [gfx::LINEAR, gfx::NEAREST];
    let wraps: i32[3] = [gfx::REPEAT, gfx::MIRROR, gfx::CLAMP];
    for f, i in filters {
        for w, j in wraps { renderer.samplers[i * 3 + j] = gfx::sampler(f, w); }
    }
    renderer.white = gfx::texture2d(1, 1);
    let white: u8[4] = [255, 255, 255, 255];
    gfx::update_texture(renderer.white, white);
    let full = embed_shader("src/shaders/fullscreen.vert");
    let comp = embed_shader("src/shaders/composite.frag");
    for mode, i in modes {
        renderer.composite[i] = gfx::pipeline(full, comp, gfx::PipelineDesc { blend: mode });
    }
    renderer.blur = gfx::pipeline(full, embed_shader("src/shaders/blur.frag"),
                                  gfx::PipelineDesc { blend: gfx::BLEND_NONE });
    // The pool's textures went with the device.
    pool.resize(0);
}

// Puts `data` in a buffer of at least its size, made again larger when it
// has outgrown the one there. With no data, the buffer is made all the
// same if there is none, since the shape pipeline binds every one.
fn upload(b: gfx::Buffer&, capacity: i64&, usage: i64, data: const u8[:]) {
    if data.len == 0 && capacity > 0 { return; }
    if data.len > capacity || capacity == 0 {
        if capacity > 0 { gfx::release(b); }
        capacity = max(data.len, max(capacity * 2, 16384));
        b = gfx::buffer(usage, capacity, data);
    } else {
        gfx::update_buffer(b, data);
    }
}

// The ramp atlas's texture holds every row baked so far: the rows added
// since the last upload go up, into a taller texture (every row again)
// when they have outgrown it.
fn upload_ramps() {
    let rows = ramp_gradients.len;
    if rows == 0 { return; }
    if rows > renderer.ramp_rows {
        if renderer.ramp_rows > 0 { gfx::release(renderer.ramps); }
        renderer.ramp_rows = min(max(rows, max(renderer.ramp_rows * 2, 16)), RAMP_MAX_ROWS);
        renderer.ramps = gfx::texture2d(RAMP_WIDTH, renderer.ramp_rows);
        renderer.ramp_uploaded = 0;
    }
    let from = renderer.ramp_uploaded;
    if from < rows {
        gfx::update_texture(renderer.ramps, gfx::Region { y: from as i32, w: RAMP_WIDTH, h: (rows - from) as i32 },
                            ramp_pixels[from * RAMP_WIDTH * 4 .. rows * RAMP_WIDTH * 4]);
        renderer.ramp_uploaded = rows;
    }
}

// Forgets every ramp: the atlas starts empty again. Between frames only;
// a frame's paints name rows.
fn reset_ramps() {
    ramp_gradients.resize(0);
    ramp_hashes.resize(0);
    ramp_table.resize(0);
    ramp_pixels.resize(0);
    renderer.ramp_uploaded = 0;
    ramps_full = false;
}

// At a frame's start: an atlas that filled last frame starts over.
fn begin_ramp_frame() {
    if ramps_full { reset_ramps(); }
    ramps_baked = 0;
}

// What the pass being recorded has bound so far, so that a batch binds
// only what it changes. gfx hands every bind on: a pipeline bound again
// has SDL rebuild every descriptor set at the next draw, and a uniform
// block pushed again is copied again, the same or not. A fragment uniform
// block of another shape than a batch's (a composite's) is noted so the
// next batch pushes its own.
struct Bound {
    pipeline: u32 = 0,
    textures: u32[4] = [0; 4],      // the fragment stage's, by slot, with their samplers
    samplers: u32[4] = [0; 4],
    storage: u32[5] = [0; 5],       // VERTEX 0 to 2, FRAGMENT 0 and 1
    geometry: u32 = 0,              // the reference (vertex) buffer
    frame: FrameUniforms = FrameUniforms { .. },
    has_frame: bool = false,
    blend: BlendUniforms = BlendUniforms { .. },
    has_blend: bool = false,
}
var bound = Bound { .. };

fn bind_pipeline(p: gfx::Pipeline) {
    if bound.pipeline != p.id {
        gfx::bind(p);
        bound.pipeline = p.id;
    }
}
fn bind_fragment_texture(slot: i64, t: gfx::Texture, s: gfx::Sampler) {
    if bound.textures[slot] != t.id || bound.samplers[slot] != s.id {
        gfx::bind_texture(gfx::FRAGMENT, slot, t, s);
        bound.textures[slot] = t.id;
        bound.samplers[slot] = s.id;
    }
}
fn bind_storage(stage: i64, slot: i64, b: gfx::Buffer) {
    let i = if stage == gfx::VERTEX { slot } else { 3 + slot };
    if bound.storage[i] != b.id {
        gfx::bind_storage_buffer(stage, slot, b);
        bound.storage[i] = b.id;
    }
}
// What shape.vert reads, for both the shape pipelines.
fn bind_vertex_stage(view: float4) {
    if bound.geometry != renderer.refs.id {
        gfx::bind_vertex_buffer(renderer.refs);
        bound.geometry = renderer.refs.id;
    }
    bind_storage(gfx::VERTEX, 0, renderer.instances);
    bind_storage(gfx::VERTEX, 1, renderer.vertices);
    bind_storage(gfx::VERTEX, 2, renderer.mesh_draws);
    push_frame(FrameUniforms { view: view });
}
fn push_frame(u: FrameUniforms) {
    if !bound.has_frame || bound.frame.view != u.view {
        gfx::uniforms(gfx::VERTEX, 0, u);
        bound.frame = u;
        bound.has_frame = true;
    }
}
// The scissor `s`, in the target's pixels, within pass p's texture; its
// width 0 if none of it is.
fn in_pass(s: Scissor, p: const Pass&) -> Scissor {
    let x0 = max(s.x - p.x, 0);
    let y0 = max(s.y - p.y, 0);
    let x1 = min(s.x + s.w - p.x, p.width);
    let y1 = min(s.y + s.h - p.y, p.height);
    if x1 <= x0 || y1 <= y0 { return Scissor { 0, 0, 0, 0 }; }
    Scissor { x0, y0, x1 - x0, y1 - y0 }
}
fn push_blend(u: BlendUniforms) {
    if !bound.has_blend || bound.blend.blend != u.blend {
        gfx::uniforms(gfx::FRAGMENT, 0, u);
        bound.blend = u;
        bound.has_blend = true;
    }
}

fn flush_batches() {
    last_stats = Stats { instances: instances.len, triangles: mesh_triangles,
                         draws: batches.len, paints: paints.len - 1, ramps: ramps_baked,
                         bytes: instances.len * INSTANCE_SIZE + bytes_of(mesh_vertices).len +
                                mesh_draws.len * MESH_DRAW_SIZE + refs.len * 4 + paints.len * PAINT_SIZE +
                                clips.len * CLIP_SIZE,
                         passes: passes.len, clips: clips.len - 1, pool_bytes: pool_bytes() };
    ensure_renderer();
    if batches.len > 0 {
        upload(renderer.refs, renderer.ref_bytes, gfx::BUFFER_VERTEX, bytes_of(refs));
        upload(renderer.instances, renderer.instance_bytes, gfx::BUFFER_STORAGE, bytes_of(instances));
        upload(renderer.vertices, renderer.vertex_bytes, gfx::BUFFER_STORAGE, bytes_of(mesh_vertices));
        upload(renderer.mesh_draws, renderer.mesh_draw_bytes, gfx::BUFFER_STORAGE, bytes_of(mesh_draws));
        upload(renderer.paints, renderer.paint_bytes, gfx::BUFFER_STORAGE, bytes_of(paints));
        upload(renderer.clips, renderer.clip_bytes, gfx::BUFFER_STORAGE, bytes_of(clips));
        if effect_values.len > 0 {
            upload(renderer.effect_values, renderer.effect_value_bytes, gfx::BUFFER_STORAGE, bytes_of(effect_values));
        }
        upload_ramps();
    }
    let atlas = upload_atlas();
    let ramps = if renderer.ramp_rows > 0 { renderer.ramps } else { renderer.white };
    let glyphs = if atlas.id != 0 { atlas } else { renderer.white };
    let linear = renderer.samplers[2];      // linear, clamped
    var run = 0;
    for p in passes {
        let view = float4 { p.width, p.height, p.x, p.y };
        let origin = float2 { p.x, p.y };
        if is_idle(p) { continue; }
        run++;
        var desc = gfx::PassDesc { clear_color: p.clear, color_value: p.clear_color, .. };
        desc.color[0] = p.target;
        desc.resolve[0] = p.resolve;
        guard gfx::begin_pass(desc) else { return; }
        bound = Bound { .. };
        if p.kind == PASS_BLUR {
            gfx::bind(renderer.blur);
            gfx::bind_texture(gfx::FRAGMENT, 0, p.src.tex, linear);
            var u = p.blur;
            u.origin = origin;
            u.src_origin = float2 { p.src.x, p.src.y };
            u.src_end = float2 { p.src.right - p.src.x, p.src.bottom - p.src.y };
            gfx::uniforms(gfx::FRAGMENT, 0, u);
            if p.scissor.w > 0 {
                let s = in_pass(p.scissor, p);
                gfx::scissor(s.x, s.y, s.w, s.h);
            }
            gfx::draw(3);
            gfx::end_pass();
            continue;
        }
        for b in batches[p.first_batch..p.end_batch] {
            let mask = if b.mask.id != 0 { b.mask } else { renderer.white };
            if b.kind == BATCH_COMPOSITE {
                let c = composites[b.first];
                let s = in_pass(c.scissor, p);
                if s.w == 0 { continue; }
                bind_pipeline(renderer.composite[b.blend]);
                bind_fragment_texture(0, c.layer, linear);
                bind_fragment_texture(1, if c.backdrop.id != 0 { c.backdrop } else { renderer.white }, linear);
                bind_fragment_texture(2, mask, linear);
                bind_storage(gfx::FRAGMENT, 0, renderer.clips);
                var u = c.u;
                u.origin = origin;
                gfx::uniforms(gfx::FRAGMENT, 0, u);
                bound.has_blend = false;
                gfx::scissor(s.x, s.y, s.w, s.h);
                gfx::draw(3);
                // Back to the whole target (gfx passes the rectangle on as
                // it is, whatever its comment says of a width of 0).
                gfx::scissor(0, 0, p.width, p.height);
                continue;
            }
            if b.kind == BATCH_SOLIDS {
                bind_pipeline(renderer.solid_pipelines[b.blend]);
                bind_vertex_stage(view);
                push_blend(BlendUniforms { blend: b.blend as u32, origin: origin });
                gfx::draw(b.count, 1, b.first, 0);
                continue;
            }
            let image = if b.texture.id == 0 { renderer.white } else { b.texture };
            if b.effect != 0 {
                bind_pipeline(effect_pipeline(b.effect, b.blend));
                bind_vertex_stage(view);
                bind_fragment_texture(0, image, renderer.samplers[b.sampler]);
                bind_fragment_texture(1, mask, linear);
                bind_storage(gfx::FRAGMENT, 0, renderer.clips);
                bind_storage(gfx::FRAGMENT, 1, renderer.effect_values);
                push_blend(BlendUniforms { blend: b.blend as u32, origin: origin });
                gfx::draw(b.count, 1, b.first, 0);
                continue;
            }
            bind_pipeline(renderer.pipelines[b.blend]);
            bind_vertex_stage(view);
            bind_fragment_texture(0, ramps, linear);
            bind_fragment_texture(1, image, renderer.samplers[b.sampler]);
            bind_fragment_texture(2, glyphs, linear);
            bind_fragment_texture(3, mask, linear);
            bind_storage(gfx::FRAGMENT, 0, renderer.paints);
            bind_storage(gfx::FRAGMENT, 1, renderer.clips);
            push_blend(BlendUniforms { blend: b.blend as u32, origin: origin });
            // References are absolute, and read as a vertex attribute, so
            // the first vertex offsets them alike on every backend.
            gfx::draw(b.count, 1, b.first, 0);
        }
        gfx::end_pass();
    }
    last_stats.passes = run;
}

// The row of the ramp atlas holding g's ramp, added if no gradient so far
// has the same one; or -1 if the atlas is full, until the next frame.
fn ramp_row(g: Gradient) -> i64 {
    let h = ramp_hash(g);
    if ramps_full { return -1; }
    if (ramp_gradients.len + 1) * 2 > ramp_table.len {
        // Twice the room, the rows so far put in again.
        let n = max(ramp_table.len * 2, 64);
        ramp_table.resize(0);
        ramp_table.resize(n, 0);
        for other, row in ramp_hashes { place_ramp(other, row); }
    }
    let mask = ramp_table.len - 1;
    var i = (h as i64) & mask;
    while ramp_table[i] != 0 {
        let row = ramp_table[i] - 1;
        if ramp_hashes[row] == h && same_ramp(ramp_gradients[row], g) { return row; }
        i = (i + 1) & mask;
    }
    if ramp_gradients.len >= RAMP_MAX_ROWS {
        ramps_full = true;
        if !warned_ramps {
            write_stderr("gfx2d: the gradient ramp atlas is full; new gradients are drawn as their middle color this frame, and the atlas starts over next frame\n");
            warned_ramps = true;
        }
        return -1;
    }
    ramp_gradients.push(g);
    ramp_hashes.push(h);
    append_ramp(g, ramp_pixels);
    ramps_baked++;
    let row = ramp_gradients.len - 1;
    ramp_table[i] = row + 1;
    row
}

fn place_ramp(h: u64, row: i64) {
    let mask = ramp_table.len - 1;
    var i = (h as i64) & mask;
    while ramp_table[i] != 0 { i = (i + 1) & mask; }
    ramp_table[i] = row + 1;
}

// A hash of what makes a ramp: the space and the stops, each quantized
// finer than a ramp can show.
fn ramp_hash(g: Gradient) -> u64 {
    var h: u64 = 14695981039346656037;
    fn mix(v: i64) {
        h ^= v as u64;
        h *= 1099511628211;
    }
    mix(g.space);
    for s in g.stops {
        mix(round(s.offset * 65536.0) as i64);
        mix(to_u32(s.color));
    }
    h ^ (h >> 29)
}

// p's index in the frame's paints, added unless it is the last one added;
// `row` is its gradient's in the ramp atlas, or -1 for none (the atlas
// full), which leaves the gradient out.
fn paint_index(p: const Paint&, row: i64) -> u32 {
    var gpu = PaintGPU {
        kind: p.gradient.kind as u32,
        spread: p.gradient.spread as u32,
        image_mode: IMAGE_NONE,
        flags: if p.space == SPACE_SCREEN { PAINT_SCREEN } else if p.space == SPACE_SHAPE { PAINT_SHAPE } else { 0 },
        g1: float4 { p.gradient.radius, 0.0, 0.0, p.opacity },
        ..
    };
    if p.gradient.kind != GRADIENT_NONE {
        if row < 0 { gpu.kind = GRADIENT_NONE; }
        gpu.g1.z = max(row, 0);
        if p.gradient.kind == GRADIENT_LINEAR {
            gpu.g0 = float4 { p.gradient.p0.x, p.gradient.p0.y, p.gradient.p1.x, p.gradient.p1.y };
        } else if p.gradient.kind == GRADIENT_RADIAL {
            // The focal point inside the circle, where the gradient is
            // defined everywhere.
            var f = p.gradient.p1;
            let off = f - p.gradient.p0;
            let d = length(off);
            if d > p.gradient.radius * 0.99 && d > 0.0 { f = p.gradient.p0 + off * (p.gradient.radius * 0.99 / d); }
            gpu.g0 = float4 { p.gradient.p0.x, p.gradient.p0.y, f.x, f.y };
        } else {
            gpu.g0 = float4 { p.gradient.p0.x, p.gradient.p0.y, p.gradient.angle, 0.0 };
        }
    }
    if p.image.texture.id != 0 {
        let inv, ok = invert(p.image.placement);
        if ok {
            gpu.image_mode = p.image_mode as u32;
            gpu.flags |= ((p.image.wrap as u32) & 3) << 4;
            gpu.im = float4 { inv.a, inv.b, inv.c, inv.d };
            let part = p.image.src.w != 0.0 && p.image.src.h != 0.0;
            gpu.it = float4 { inv.tx, inv.ty, if part { 1.0 } else { 0.0 }, 0.0 };
            gpu.src = float4 { p.image.src.x, p.image.src.y, p.image.src.w, p.image.src.h };
        } else {
            // Placed with no area: none of it shows.
            gpu.g1.w = 0.0;
        }
    }
    // The same record already in the frame, wherever it was added: a few
    // paints taking turns make a few records, not one a shape.
    let h = paint_hash(gpu);
    if (paints.len + 1) * 2 > paint_table.len {
        let n = max(paint_table.len * 2, 64);
        paint_table.resize(0);
        paint_table.resize(n, 0);
        for other, i in paint_hashes { if i > 0 { place_paint(other, i); } }
    }
    let mask = paint_table.len - 1;
    var i = (h as i64) & mask;
    while paint_table[i] != 0 {
        let at = paint_table[i] - 1;
        if paint_hashes[at] == h && paints[at] == gpu { return at as u32; }
        i = (i + 1) & mask;
    }
    paints.push(gpu);
    paint_hashes.push(h);
    let n = paints.len - 1;
    paint_table[i] = n + 1;
    n as u32
}

fn place_paint(h: u64, at: i64) {
    let mask = paint_table.len - 1;
    var i = (h as i64) & mask;
    while paint_table[i] != 0 { i = (i + 1) & mask; }
    paint_table[i] = at + 1;
}

fn paint_hash(p: PaintGPU) -> u64 {
    fn v4(seed: u64, v: float4) -> u64 {
        hash_combine(hash_combine(hash_combine(hash_combine(seed, hash(v.x)), hash(v.y)), hash(v.z)), hash(v.w))
    }
    var h = hash_combine(hash_combine(hash_combine(hash(p.kind), hash(p.spread)), hash(p.image_mode)), hash(p.flags));
    h = v4(h, p.g0);
    h = v4(h, p.g1);
    h = v4(h, p.im);
    h = v4(h, p.it);
    v4(h, p.src)
}

// Records one shape: `local` places its local space under the current
// transform. A Color paints it alone; a Paint as paint.goose says.
// How a Color or a Paint is drawn: its color, its paint record, and what
// its batch needs.
struct PaintKey { color: float4, paint: u32, blend: i32, texture: gfx::Texture, sampler: i64, effect: i32 = 0 }

fn paint_key(c: Color) -> PaintKey {
    PaintKey { color: to_float4(c), paint: 0, blend: BLEND_NORMAL, texture: gfx::Texture { 0 },
               sampler: 2 }
}
fn paint_key(p: const Paint&) -> PaintKey {
    let img .= p.image;
    let has_image = img.texture.id != 0;
    let wrap = if img.wrap == WRAP_REPEAT { 0 } else if img.wrap == WRAP_MIRROR { 1 } else { 2 };
    let sampler = (if img.filter == FILTER_NEAREST { 3 } else { 0 }) + wrap;
    if p.blend > BLEND_REPLACE {
        misuse("a Paint's blend mode can be NORMAL, ADD, MULTIPLY or REPLACE; the others need a layer");
    }
    var color = to_float4(p.color);
    var row = -1;
    if p.gradient.kind != GRADIENT_NONE {
        row = ramp_row(p.gradient);
        // No row for it: its middle color, tinted, stands in.
        if row < 0 { color *= to_float4(gradient_at(p.gradient, 0.5)); }
    }
    // A color alone, at an opacity: paint 0, the opacity in the color.
    let plain = row < 0 && !has_image;
    if plain { color.w *= p.opacity; }
    PaintKey { color: color, paint: if plain { 0 } else { paint_index(p, row) }, blend: clamp(p.blend, 0, 3),
               texture: if has_image { img.texture } else { gfx::Texture { 0 } },
               sampler: if has_image { sampler } else { 2 } }
}

fn drawing() -> bool {
    if !state.drawing { misuse("drawing outside a frame: begin() first"); }
    state.drawing
}

// Records one shape: `local` places its local space under the current
// transform. A Color paints it alone; a Paint as paint.goose says.
fn add(kind: u32, shape_flags: u32, local: Affine, geom: float4, radii: float4, c) {
    guard drawing();
    let flags = if state.aliased { shape_flags | FLAG_ALIASED } else { shape_flags };
    if instances.len >= MAX_INSTANCES {
        if !warned_instances {
            write_stderr(str("gfx2d: more than ", MAX_INSTANCES, " shapes in a frame; the rest are not drawn\n"));
            warned_instances = true;
        }
        return;
    }
    let k = paint_key(c);
    let m = mul(state.transform, local);
    if in_layer() { note_instance(kind, flags, geom, m); }
    instances.push(Instance { m: float4 { m.a, m.b, m.c, m.d }, t: float2 { m.tx, m.ty },
                              kind: kind, flags: flags, geom: geom, radii: radii, color: k.color,
                              lm: float4 { local.a, local.b, local.c, local.d },
                              lt: float2 { local.tx, local.ty }, paint: k.paint, clip: state.clip });
    let i = instances.len - 1;
    if has_interior(kind, flags, geom, radii, k, m) {
        batch(BATCH_SOLIDS, shape_refs(i, SHAPE_INTERIOR, 6), 6, k);
        batch(BATCH_DRAW, shape_refs(i, SHAPE_RING, 24), 24, k);
    } else {
        batch(BATCH_DRAW, shape_refs(i, SHAPE_QUAD, 6), 6, k);
    }
}

// The references to n vertices of instance i drawn as `mode`, added to
// refs; where they start.
fn shape_refs(i: i64, mode: u32, n: i64) -> i64 {
    let first = refs.len;
    for v in n { refs.push(shape_ref(i, mode, v)); }
    first
}

// Whether a shape is drawn as a ring and an interior: a rectangle with the
// color alone, unclipped, not stroked, antialiased and not turned, whose
// interior (where shape.frag's coverage is 1: a pixel, shape.vert's v_px, or
// more inside its corners' reach) is solid_min_pixels or more each way, and
// solid_break_pixels or more in all if the split would interrupt a batch.
// shape.vert finds the interior again, the same way, for both pieces. The
// ring's triangles interpolate the local position a little differently from
// the whole quad, which only an aliased shape's pixel exactly on its edge
// could tell.
fn has_interior(kind: u32, flags: u32, geom: float4, radii: float4, k: PaintKey, m: Affine) -> bool {
    if kind != KIND_RECT || (flags & (FLAG_STROKE | FLAG_ALIASED)) != 0 || k.paint != 0 || state.clip != 0 { return false; }
    if m.b != 0.0 || m.c != 0.0 || m.a == 0.0 || m.d == 0.0 { return false; }
    let sx = abs(m.a);
    let sy = abs(m.d);
    let px = 0.5 * (sx + sy) / (sx * sy);
    let r = max(max(radii.x, radii.y), max(radii.z, radii.w));
    let w = (geom.x - r - px) * sx * 2.0;
    let h = (geom.y - r - px) * sy * 2.0;
    if w < solid_min_pixels || h < solid_min_pixels { return false; }
    let n = batches.len;
    let interrupts = n > passes[state.pass].first_batch && batches[n - 1].kind == BATCH_DRAW;
    !interrupts || w * h >= solid_break_pixels
}

// The pixels an instance's quad covers (as shape.vert makes it), into the
// layer's bounds.
fn note_instance(kind: u32, flags: u32, geom: float4, m: Affine) {
    var e = float2 { geom.x, geom.y };
    if kind == KIND_PIE { e = float2 { geom.x, geom.x }; }
    else if kind == KIND_ARC || kind == KIND_ARC_BUTT { e = float2 { geom.x + geom.w, geom.x + geom.w }; }
    if (flags & FLAG_STROKE) != 0 { e = e + float2 { geom.z * 0.5, geom.z * 0.5 }; }
    if kind == KIND_SHADOW { e = float2 { geom.x + 3.0 * geom.z, geom.y + 3.0 * geom.z }; }
    let scales = axis_scales(m);
    e = e + float2 { 1.5 / max(scales.x, 0.000001), 1.5 / max(scales.y, 0.000001) };
    let a = apply(m, float2 { -e.x, -e.y });
    let b = apply(m, float2 { e.x, -e.y });
    let c = apply(m, float2 { e.x, e.y });
    let d = apply(m, float2 { -e.x, e.y });
    note_bounds(float2 { min(min(a.x, b.x), min(c.x, d.x)), min(min(a.y, b.y), min(c.y, d.y)) },
                float2 { max(max(a.x, b.x), max(c.x, d.x)), max(max(a.y, b.y), max(c.y, d.y)) });
}

// Puts `count` more references from `first` in the last batch, or a new
// one.
fn batch(kind: i64, first: i64, count: i64, k: PaintKey) {
    let blend = k.blend;
    let texture = k.texture;
    let sampler = k.sampler;
    let mask = clip_masks[state.clip];
    // A batch is one blend mode and one image. A shape with no image fits
    // any batch of its blend mode (it samples the white texture, or
    // whatever is bound, and ignores it), and a batch with no image yet
    // takes the first image to come.
    let n = batches.len;
    if n > passes[state.pass].first_batch {
        let last .= batches[n - 1];
        if last.kind == kind && last.blend == blend && last.mask == mask && last.effect == k.effect {
            if texture.id == 0 || (last.texture == texture && last.sampler == sampler) {
                last.count += count;
                return;
            }
            if last.texture.id == 0 {
                last.texture = texture;
                last.sampler = sampler;
                last.count += count;
                return;
            }
        }
    }
    batches.push(Batch { kind: kind, first: first, count: count, blend: blend, texture: texture,
                         sampler: sampler, mask: mask, effect: k.effect });
}

// --- the current transform -------------------------------------------------------------

fn current_transform() -> Affine { state.transform }
fn set_transform(m: Affine) { state.transform = m; }
// Back to what the frame started from: the base scale (set_scale), or the
// identity in a pixel canvas.
fn reset_transform() { state.transform = scaling(state.base); }
// m applied before the current transform: what follows is drawn in m's space.
fn transform(m: Affine) { state.transform = mul(state.transform, m); }
fn translate(x: f64, y: f64) { transform(translation(x, y)); }
fn rotate(angle: f64) { transform(rotation(angle)); }
fn rotate_about(angle: f64, cx: f64, cy: f64) { transform(rotation_about(angle, cx, cy)); }
fn scale(sx: f64, sy: f64) { transform(scaling(sx, sy)); }
fn scale(s: f64) { transform(scaling(s)); }
fn skew(ax: f64, ay: f64) { transform(skewing(ax, ay)); }

// Saves the current transform, for pop() to restore.
fn push() { saved.push(state.transform); }
fn pop() {
    guard saved.len > 0 else {
        misuse("pop: nothing pushed");
        return;
    }
    state.transform = saved[saved.len - 1];
    saved.resize(saved.len - 1);
}

// The same, around a block: the transform is changed for the block, and
// restored after it.
fn transform<F>(m: Affine) {
    push();
    transform(m);
    F();
    pop();
}
fn translate<F>(x: f64, y: f64) { transform(translation(x, y)) { F(); }; }
fn rotate<F>(angle: f64) { transform(rotation(angle)) { F(); }; }
fn rotate_about<F>(angle: f64, cx: f64, cy: f64) {
    transform(rotation_about(angle, cx, cy)) { F(); };
}
fn scale<F>(sx: f64, sy: f64) { transform(scaling(sx, sy)) { F(); }; }
fn scale<F>(s: f64) { transform(scaling(s)) { F(); }; }
fn skew<F>(ax: f64, ay: f64) { transform(skewing(ax, ay)) { F(); }; }

// A point in pixels (the mouse's, say) in the current transform's space,
// and back.
fn to_local(p: float2) -> float2 {
    let inv, ok = invert(state.transform);
    if !ok { return p; }
    apply(inv, p)
}
fn to_pixels(p: float2) -> float2 { apply(state.transform, p) }
// The mouse in the current transform's space: under a camera, the world.
fn mouse_local() -> float2 { to_local(gfx::mouse_pos()) }

// The block drawn under the camera: the world as it shows in the target.
// The viewport is the target in the frame's units: its pixels over the
// base scale, since the camera's transform goes under it.
fn camera<F>(cam: Camera2D) {
    transform(camera_transform(cam, rect_of(0, 0, state.width / state.base, state.height / state.base))) { F(); };
}

// --- antialiasing and pixel art -----------------------------------------------------------

// Antialiasing on or off for what is drawn from now on (it is on at
// begin()). Off, a pixel is covered or not by its center: shapes, text
// and paths have hard edges, paths no fringe, and images not told
// otherwise are sampled nearest. Clips keep theirs.
fn set_antialias(on: bool) { state.aliased = !on; }
fn antialias<F>(on: bool) {
    let was = state.aliased;
    state.aliased = !on;
    F();
    state.aliased = was;
}

// How a pixel canvas of w x h fits the current target: scaled by the
// largest whole number that fits (or shrunk to fit, if none does) and
// centered; this takes the canvas's pixels to the target's.
fn pixel_canvas_fit(w: i64, h: i64) -> Affine { pixel_canvas_fit(w, h, state.width, state.height) }
fn pixel_canvas_fit(w: i64, h: i64, target_w: i64, target_h: i64) -> Affine {
    let fit = min(target_w / (w as f64), target_h / (h as f64));
    let k = if fit >= 1.0 { floor(fit) } else { fit };
    Affine { k as f32, 0.0, 0.0, k as f32, floor((target_w - w * k) * 0.5) as f32,
             floor((target_h - h * k) * 0.5) as f32 }
}
// A point in the target's pixels (the mouse's) in a pixel canvas's.
fn to_canvas(p: float2, w: i64, h: i64) -> float2 {
    let inv, ok = invert(pixel_canvas_fit(w, h, gfx::screen_size().x, gfx::screen_size().y));
    if ok { apply(inv, p) } else { p }
}

// The block drawn at w x h pixels, with antialiasing off, cleared to
// `clear`, and then drawn into the target scaled up by a whole number with
// no smoothing, centered (pixel_canvas_fit): a pixel-art game's screen.
// Inside, the target is the canvas: its size is w x h, and transforms, clips
// and layers start afresh.
fn pixel_canvas<F>(w: i64, h: i64, clear: Color) {
    guard drawing();
    let back = passes[state.pass];
    let outer = state;
    let canvas = pooled(w, h, gfx::RGBA8, 1);
    state.width = w;
    state.height = h;
    state.transform = IDENTITY;
    state.base = 1.0;
    state.clip = 0;
    state.aliased = true;
    open_pass(canvas, gfx::Texture { 0 }, 1, true, premultiplied(clear));
    // What the block draws is in the canvas's pixels, not the target's: it
    // is noted for a layer around the canvas when the canvas is drawn.
    layer_bounds.push(Bounds { .. });
    F();
    layer_bounds.pop();
    close_pass();
    state.width = outer.width;
    state.height = outer.height;
    state.base = outer.base;
    state.clip = outer.clip;
    state.aliased = outer.aliased;
    open_pass(back.target, back.resolve, back.samples, false);
    let fit = pixel_canvas_fit(w, h);
    state.transform = IDENTITY;
    draw_image(canvas, Rect { fit.tx, fit.ty, w * fit.a, h * fit.d }, rect_of(0, 0, w, h), false,
               WHITE, FILTER_NEAREST, 0);
    state.transform = outer.transform;
}

// --- shapes ------------------------------------------------------------------------------
//
// Scalars are f64, so that numbers of any type pass, f64 locals included;
// gfx2d draws in f32. Every shape takes a Color or a Paint (paint.goose)
// as `c`. An outline is `width` wide and centered on the shape's edge.

fn no_radii() -> float4 { float4_0 }
// An instance's geom, in the shaders' f32.
fn geom(x: f64, y: f64, z: f64, w: f64) -> float4 { float4 { x as f32, y as f32, z as f32, w as f32 } }
fn radii(r: f64) -> float4 { geom(r, r, r, r) }

// A box from (x, y), w by h, in local space centered on the origin, and its
// geom: half its size, and the stroke's width.
fn box_at(x: f64, y: f64, w: f64, h: f64) -> Affine { translation(x + w * 0.5, y + h * 0.5) }
fn box_geom(w: f64, h: f64, stroke: f64) -> float4 { geom(abs(w) * 0.5, abs(h) * 0.5, stroke, 0.0) }

// Corner radii no larger than the box allows.
fn fit_radii(w: f64, h: f64, r: float4) -> float4 {
    let most = (min(abs(w), abs(h)) * 0.5) as f32;
    float4 { clamp(r.x, 0.0, most), clamp(r.y, 0.0, most), clamp(r.z, 0.0, most),
             clamp(r.w, 0.0, most) }
}

fn rect(x: f64, y: f64, w: f64, h: f64, c) {
    add(KIND_RECT, 0, box_at(x, y, w, h), box_geom(w, h, 0.0), no_radii(), c);
}
fn rect(r: Rect, c) { rect(r.x, r.y, r.w, r.h, c); }
fn rect_outline(x: f64, y: f64, w: f64, h: f64, width: f64, c) {
    add(KIND_RECT, FLAG_STROKE, box_at(x, y, w, h), box_geom(w, h, width), no_radii(), c);
}
fn rect_outline(r: Rect, width: f64, c) { rect_outline(r.x, r.y, r.w, r.h, width, c); }

fn rounded_rect(x: f64, y: f64, w: f64, h: f64, r: f64, c) {
    rounded_rect(x, y, w, h, radii(r), c);
}
// Each corner its own radius: top left, top right, bottom right, bottom left.
fn rounded_rect(x: f64, y: f64, w: f64, h: f64, radii: float4, c) {
    add(KIND_RECT, 0, box_at(x, y, w, h), box_geom(w, h, 0.0), fit_radii(w, h, radii), c);
}
fn rounded_rect(r: Rect, radius: f64, c) { rounded_rect(r.x, r.y, r.w, r.h, radius, c); }
fn rounded_rect_outline(x: f64, y: f64, w: f64, h: f64, r: f64, width: f64, c) {
    rounded_rect_outline(x, y, w, h, radii(r), width, c);
}
fn rounded_rect_outline(x: f64, y: f64, w: f64, h: f64, radii: float4, width: f64, c) {
    add(KIND_RECT, FLAG_STROKE, box_at(x, y, w, h), box_geom(w, h, width),
        fit_radii(w, h, radii), c);
}
fn rounded_rect_outline(r: Rect, radius: f64, width: f64, c) {
    rounded_rect_outline(r.x, r.y, r.w, r.h, radius, width, c);
}

fn circle(cx: f64, cy: f64, r: f64, c) { ellipse(cx, cy, r, r, c); }
fn circle(center: float2, r: f64, c) { ellipse(center.x, center.y, r, r, c); }
fn circle_outline(cx: f64, cy: f64, r: f64, width: f64, c) {
    ellipse_outline(cx, cy, r, r, width, c);
}
fn circle_outline(center: float2, r: f64, width: f64, c) {
    ellipse_outline(center.x, center.y, r, r, width, c);
}

fn ellipse(cx: f64, cy: f64, rx: f64, ry: f64, c) {
    add(KIND_ELLIPSE, 0, translation(cx, cy), geom(abs(rx), abs(ry), 0.0, 0.0), no_radii(), c);
}
fn ellipse_outline(cx: f64, cy: f64, rx: f64, ry: f64, width: f64, c) {
    add(KIND_ELLIPSE, FLAG_STROKE, translation(cx, cy), geom(abs(rx), abs(ry), width, 0.0),
        no_radii(), c);
}

// The band between radii r0 and r1.
fn ring(cx: f64, cy: f64, r0: f64, r1: f64, c) {
    circle_outline(cx, cy, (r0 + r1) * 0.5, abs(r1 - r0), c);
}

// The local space of a sector from angle a0 to a1 (radians, clockwise),
// whose middle is +y, and half the angle it spans, PI for a whole circle
// or more. (The sector's distance function has a seam where a whole
// circle closes, so callers draw a circle for one.)
fn sector(cx: f64, cy: f64, a0: f64, a1: f64) -> Affine, f64 {
    let lo = min(a0, a1);
    let hi = max(a0, a1);
    let half_span = min((hi - lo) * 0.5, PI);
    return mul(translation(cx, cy), rotation((lo + hi) * 0.5 - PI * 0.5)), half_span;
}

// A slice of the circle of radius r, from angle a0 to angle a1.
fn pie(cx: f64, cy: f64, r: f64, a0: f64, a1: f64, c) {
    let m, h = sector(cx, cy, a0, a1);
    if h >= PI {
        circle(cx, cy, r, c);
        return;
    }
    add(KIND_PIE, 0, m, geom(abs(r), h, 0.0, 0.0), no_radii(), c);
}
fn pie_outline(cx: f64, cy: f64, r: f64, a0: f64, a1: f64, width: f64, c) {
    let m, h = sector(cx, cy, a0, a1);
    if h >= PI {
        circle_outline(cx, cy, r, width, c);
        return;
    }
    add(KIND_PIE, FLAG_STROKE, m, geom(abs(r), h, width, 0.0), no_radii(), c);
}

// Part of the circle of radius r, from angle a0 to a1, `width` wide and
// centered on the circle.
fn arc(cx: f64, cy: f64, r: f64, a0: f64, a1: f64, width: f64, c, cap: i64 = CAP_BUTT) {
    var m, h = sector(cx, cy, a0, a1);
    let hw = abs(width) * 0.5;
    // A whole circle has no ends to cap.
    if h >= PI {
        circle_outline(cx, cy, r, width, c);
        return;
    }
    if cap == CAP_ROUND {
        add(KIND_ARC, 0, m, geom(abs(r), h, 0.0, hw), no_radii(), c);
        return;
    }
    // A square cap is a butt cap half the width further on, measured along
    // the circle.
    if cap == CAP_SQUARE && r > 0.0 { h = min(h + hw / r, PI); }
    add(KIND_ARC_BUTT, 0, m, geom(abs(r), h, 0.0, hw), no_radii(), c);
}

// From (x0, y0) to (x1, y1), `width` wide.
fn line(x0: f64, y0: f64, x1: f64, y1: f64, width: f64, c, cap: i64 = CAP_BUTT) {
    let dx = x1 - x0;
    let dy = y1 - y0;
    let len = sqrt(dx * dx + dy * dy);
    let hw = abs(width) * 0.5;
    let m = mul(translation((x0 + x1) * 0.5, (y0 + y1) * 0.5), rotation(atan2(dy, dx)));
    let along = if cap == CAP_BUTT { len * 0.5 } else { len * 0.5 + hw };
    let r = if cap == CAP_ROUND { hw } else { 0.0 };
    add(KIND_RECT, 0, m, geom(along, hw, 0.0, 0.0), radii(r), c);
}
fn line(a: float2, b: float2, width: f64, c, cap: i64 = CAP_BUTT) {
    line(a.x, a.y, b.x, b.y, width, c, cap);
}

// A shadow: the rounded rectangle blurred by `blur` pixels (as CSS's
// box-shadow blur: twice the gaussian's sigma), grown by `spread` first. One
// instance, worked out in closed form; drawn under the box it shadows,
// usually offset.
fn box_shadow(x: f64, y: f64, w: f64, h: f64, r: f64, blur: f64, c, spread: f64 = 0.0) {
    let sw = abs(w) + 2 * spread;
    let sh = abs(h) + 2 * spread;
    let rr = clamp(r + spread, 0.0, min(sw, sh) * 0.5);
    add(KIND_SHADOW, 0, box_at(x - spread, y - spread, sw, sh),
        geom(sw * 0.5, sh * 0.5, max(blur * 0.5, 0.01), 0.0), radii(rr), c);
}

// --- images ----------------------------------------------------------------------------
//
// An image is a rectangle painted with a texture: so it takes the current
// transform and antialiased edges like any shape. `tint` is a Color, which
// multiplies the image, or a Paint: its color (or gradient) multiplies the
// image, and its blend mode and opacity apply, with the paint's own image
// replaced by this one and its space local (the image is placed where the
// call says, under the current transform). `filter` is FILTER_LINEAR or,
// for pixel art, FILTER_NEAREST.

fn texture_rect(t: gfx::Texture) -> Rect {
    let info = gfx::texture_info(t);
    rect_of(0, 0, info.width, info.height)
}

// The whole texture at (x, y), at its size in pixels.
fn image(t: gfx::Texture, x: f64, y: f64, tint: Color = WHITE, filter: i64 = FILTER_DEFAULT) {
    let whole = texture_rect(t);
    draw_image(t, rect_of(x, y, whole.w, whole.h), whole, false, tint, filter, 0);
}
fn image(t: gfx::Texture, x: f64, y: f64, tint: Paint, filter: i64 = FILTER_DEFAULT) {
    let whole = texture_rect(t);
    draw_image(t, rect_of(x, y, whole.w, whole.h), whole, false, tint, filter, 0);
}
// The whole texture, stretched over dst.
fn image(t: gfx::Texture, dst: Rect, tint: Color = WHITE, filter: i64 = FILTER_DEFAULT) {
    draw_image(t, dst, texture_rect(t), false, tint, filter, 0);
}
fn image(t: gfx::Texture, dst: Rect, tint: Paint, filter: i64 = FILTER_DEFAULT) {
    draw_image(t, dst, texture_rect(t), false, tint, filter, 0);
}
// The part `src` of the texture (pixels: a sprite in a sheet) over dst. A
// negative dst.w or dst.h flips it.
fn image(t: gfx::Texture, dst: Rect, src: Rect, tint: Color = WHITE,
         filter: i64 = FILTER_DEFAULT) {
    draw_image(t, dst, src, true, tint, filter, 0);
}
fn image(t: gfx::Texture, dst: Rect, src: Rect, tint: Paint, filter: i64 = FILTER_DEFAULT) {
    draw_image(t, dst, src, true, tint, filter, 0);
}

// FILTER_LINEAR, or FILTER_NEAREST with antialiasing off: what images are
// drawn with when a call does not say.
let FILTER_DEFAULT = -1;

// The paint an image is drawn with over dst: the tint's, with the image
// in it. A Color tint places the image in the shape's own space (the
// box's center at the origin), so that every image of this size from this
// part of the texture is one paint record, wherever it is drawn. A Paint
// tint keeps the space the shape is drawn in, where its gradient is.
fn placed_image(t: gfx::Texture, src: Rect, part: bool, filter: i64, placement: Affine) -> Image {
    Image { texture: t, placement: placement, src: if part { src } else { Rect { 0.0, 0.0, 0.0, 0.0 } },
            wrap: WRAP_CLAMP, filter: filter as i32 }
}
fn image_paint(t: gfx::Texture, dst: Rect, src: Rect, part: bool, filter: i64, tint: Color) -> Paint {
    let placement = Affine { dst.w / src.w, 0.0, 0.0, dst.h / src.h, -dst.w * 0.5, -dst.h * 0.5 };
    Paint { color: tint, image: placed_image(t, src, part, filter, placement), space: SPACE_SHAPE }
}
fn image_paint(t: gfx::Texture, dst: Rect, src: Rect, part: bool, filter: i64, tint: Paint) -> Paint {
    var p = tint;
    p.image = placed_image(t, src, part, filter, Affine { dst.w / src.w, 0.0, 0.0, dst.h / src.h, dst.x, dst.y });
    p.space = SPACE_LOCAL;
    p
}
fn draw_image(t: gfx::Texture, dst: Rect, src: Rect, part: bool, tint, chosen: i64, hard: u32) {
    let filter = if chosen != FILTER_DEFAULT { chosen } else if state.aliased { FILTER_NEAREST }
                 else { FILTER_LINEAR };
    guard src.w != 0.0 && src.h != 0.0 else { return; }
    add(KIND_RECT, hard, box_at(dst.x, dst.y, dst.w, dst.h), box_geom(dst.w, dst.h, 0.0),
        no_radii(), image_paint(t, dst, src, part, filter, tint));
}

// A nine-slice (nine-patch): `src`, a part of the texture, cut by `insets`
// (pixels in from its left, top, right and bottom), drawn over dst with
// the corners at their size, the edges stretched along their length and
// the middle both ways. For panels and buttons whose borders must not
// stretch. `tint` is a Color or a Paint, as image's.
fn nine_slice(t: gfx::Texture, dst: Rect, src: Rect, insets: float4, tint: Color = WHITE,
              filter: i64 = FILTER_DEFAULT) {
    nine_slice_with(t, dst, src, insets, tint, filter);
}
fn nine_slice(t: gfx::Texture, dst: Rect, src: Rect, insets: float4, tint: Paint,
              filter: i64 = FILTER_DEFAULT) {
    nine_slice_with(t, dst, src, insets, tint, filter);
}
// The whole texture as the nine-slice.
fn nine_slice(t: gfx::Texture, dst: Rect, insets: float4, tint: Color = WHITE,
              filter: i64 = FILTER_DEFAULT) {
    nine_slice_with(t, dst, texture_rect(t), insets, tint, filter);
}
fn nine_slice(t: gfx::Texture, dst: Rect, insets: float4, tint: Paint, filter: i64 = FILTER_DEFAULT) {
    nine_slice_with(t, dst, texture_rect(t), insets, tint, filter);
}

// How a nine-slice is drawn, past its corners keeping their size and its
// edges stretching.
struct SliceDesc {
    // The corners' size on the screen (left, top, right, bottom), when it
    // is not their size in the image: any part < 0, the insets as they are.
    dst_insets: float4 = float4 { -1.0, -1.0, -1.0, -1.0 },
    // The edges and the middle repeated rather than stretched, at the scale
    // of the corners beside them, a whole number of times, squeezed or
    // spread a little to fit: a motif is never cut.
    tile_edges: bool = false,
    center: bool = true,        // false: the frame, with nothing in its middle
}
fn nine_slice(t: gfx::Texture, dst: Rect, src: Rect, insets: float4, desc: SliceDesc, tint: Color = WHITE,
              filter: i64 = FILTER_DEFAULT) {
    nine_slice_with(t, dst, src, insets, desc, tint, filter);
}
fn nine_slice(t: gfx::Texture, dst: Rect, src: Rect, insets: float4, desc: SliceDesc, tint: Paint,
              filter: i64 = FILTER_DEFAULT) {
    nine_slice_with(t, dst, src, insets, desc, tint, filter);
}

// How many times a part `unit` long repeats along `length`: the nearest
// whole number, at least once.
fn tile_count(length: f32, unit: f32) -> i64 {
    if unit <= 0.0 { return 1; }
    max(round(length / unit) as i64, 1)
}

// The scale of a column or row of a nine-slice: its own for the corners'
// (0 and 2), and for the middle (1) that of the corners either side.
fn band_scale(screen: f32[4], image: f32[4], k: i64) -> f32 {
    let at: i64[3] = [k, 0, 2];
    for b in at {
        if b == 1 { continue; }
        let size = image[b + 1] - image[b];
        if size > 0.0 { return (screen[b + 1] - screen[b]) / size; }
    }
    1.0
}

fn nine_slice_with(t: gfx::Texture, dst: Rect, src: Rect, insets: float4, tint, filter: i64) {
    nine_slice_with(t, dst, src, insets, SliceDesc { .. }, tint, filter);
}
fn nine_slice_with(t: gfx::Texture, dst: Rect, src: Rect, insets: float4, desc: SliceDesc, tint, filter: i64) {
    let di = if desc.dst_insets.x < 0.0 || desc.dst_insets.y < 0.0 || desc.dst_insets.z < 0.0 || desc.dst_insets.w < 0.0 {
        insets
    } else {
        desc.dst_insets
    };
    let sx: f32[4] = [src.x, src.x + insets.x, src.x + src.w - insets.z, src.x + src.w];
    let sy: f32[4] = [src.y, src.y + insets.y, src.y + src.h - insets.w, src.y + src.h];
    let dx: f32[4] = [dst.x, dst.x + di.x, dst.x + dst.w - di.z, dst.x + dst.w];
    let dy: f32[4] = [dst.y, dst.y + di.y, dst.y + dst.h - di.w, dst.y + dst.h];
    for j in 3 {
        for i in 3 {
            if i == 1 && j == 1 && !desc.center { continue; }
            let s = Rect { sx[i], sy[j], sx[i + 1] - sx[i], sy[j + 1] - sy[j] };
            let d = Rect { dx[i], dy[j], dx[i + 1] - dx[i], dy[j + 1] - dy[j] };
            if s.w <= 0.0 || s.h <= 0.0 || d.w <= 0.0 || d.h <= 0.0 { continue; }
            // Along an edge, a repeat is as long as the corners' scale across
            // that edge makes it.
            let nx = if desc.tile_edges && i == 1 { tile_count(d.w, s.w * band_scale(dy, sy, j)) } else { 1 };
            let ny = if desc.tile_edges && j == 1 { tile_count(d.h, s.h * band_scale(dx, sx, i)) } else { 1 };
            for b in ny {
                let y0 = d.y + d.h * b / ny;
                let y1 = if b == ny - 1 { d.y + d.h } else { d.y + d.h * (b + 1) / ny };
                for a in nx {
                    let x0 = d.x + d.w * a / nx;
                    let x1 = if a == nx - 1 { d.x + d.w } else { d.x + d.w * (a + 1) / nx };
                    // Sides inside the whole are hard, so the pieces meet seamlessly.
                    var hard: u32 = 0;
                    if i > 0 || a > 0 { hard |= FLAG_HARD_LEFT; }
                    if j > 0 || b > 0 { hard |= FLAG_HARD_TOP; }
                    if i < 2 || a < nx - 1 { hard |= FLAG_HARD_RIGHT; }
                    if j < 2 || b < ny - 1 { hard |= FLAG_HARD_BOTTOM; }
                    draw_image(t, Rect { x0, y0, x1 - x0, y1 - y0 }, s, true, tint, filter, hard);
                }
            }
        }
    }
}

// --- paths -------------------------------------------------------------------------------
//
// Fills and strokes of paths (path.goose), and the shapes made of straight
// lines: polygons, polylines, triangles, regular polygons and stars. They
// are tessellated each time they are drawn, into triangles with an
// antialiasing fringe, in pixels; or once, into a Mesh (path.goose's
// tessellate), drawn with draw().

var tess_out: TessVertex[>..<] = [];
var tess_idx: u32[>..<] = [];

// How wide a fringe paths get: a pixel, or none where samples antialias.
fn fringe() -> f32 { if multisampled() || state.aliased { 0.0 } else { 1.0 } }

// The current transform's scale: how many pixels a unit is, on average.
fn pixel_scale() -> f32 { sqrt(abs(determinant(state.transform))) }

var warned_complex = false;

// Triangles as a mesh painted with c, its alpha multiplied by k: in pixels,
// or (`local`) in the current transform's space, which is the paint's.
fn add_mesh(verts: const TessVertex[:], tris: const u32[:], c, k: f32, local: bool) {
    if tess_gave_up && !warned_complex {
        write_stderr("gfx2d: a path too complex to fill whole (millions of crossings) was drawn in part\n");
        warned_complex = true;
    }
    tess_gave_up = false;
    if tris.len == 0 { return; }
    let key = paint_key(c);
    let m = state.transform;
    let inv, ok = invert(m);
    let base = mesh_vertices.len as u32;
    // A record for what the vertices share, unless the last mesh's is the same.
    let d = MeshDraw { paint: key.paint, clip: state.clip };
    if mesh_draws.len == 0 || mesh_draws[mesh_draws.len - 1] != d { mesh_draws.push(d); }
    let draw = (mesh_draws.len - 1) as u32;
    fn byte(x: f32) -> u8 { (saturate(x) * 255.0 + 0.5) as u8 }
    let r = byte(key.color.x);
    let g = byte(key.color.y);
    let b = byte(key.color.z);
    let noting = in_layer();
    var lo = float2 { 1e30, 1e30 };
    var hi = float2 { -1e30, -1e30 };
    for v in verts {
        let color: u8[4] = [r, g, b, byte(key.color.w * v.alpha * k)];
        let pos = if local { apply(m, v.p) } else { v.p };
        if noting {
            lo = float2 { min(lo.x, pos.x), min(lo.y, pos.y) };
            hi = float2 { max(hi.x, pos.x), max(hi.y, pos.y) };
        }
        if local {
            mesh_vertices.push(MeshVertex { pos: pos, user: v.p, color: color, draw: draw });
        } else {
            mesh_vertices.push(MeshVertex { pos: pos, user: if ok { apply(inv, v.p) } else { v.p },
                                            color: color, draw: draw });
        }
    }
    if noting { note_bounds(lo, hi); }
    let first = refs.len;
    for i in tris { refs.push(REF_MESH | (base + i)); }
    mesh_triangles += tris.len / 3;
    batch(BATCH_DRAW, first, tris.len, key);
}

// The flattened contours in flat_pts, in pixels, filled.
fn fill_flat(c, rule: i64) {
    tess_out.resize(0);
    tess_idx.resize(0);
    fill_triangles(flat_pts, flat_contours, rule, fringe(), tess_out, tess_idx);
    add_mesh(tess_out, tess_idx, c, 1.0, false);
}

// The path filled by `rule`, NONZERO or EVEN_ODD.
fn fill(p: const Path&, c, rule: i64 = NONZERO) {
    guard drawing();
    flat_pts.resize(0);
    flat_contours.resize(0);
    flatten(p, state.transform, TOLERANCE, flat_pts, flat_contours);
    fill_flat(c, rule);
}

// The path stroked `width` wide, with miter joins and butt caps.
fn stroke(p: const Path&, width: f64, c) { stroke(p, Stroke { width: width as f32 }, c); }

// Whether a stroke in this paint can be drawn twice where it overlaps
// itself without showing: an opaque color, blended normally.
fn stroke_opaque(c: Color) -> bool { c.a >= 1.0 }
fn stroke_opaque(p: Paint) -> bool {
    if p.blend != BLEND_NORMAL || p.opacity < 1.0 || p.color.a < 1.0 || p.image.texture.id != 0 {
        return false;
    }
    if p.gradient.kind != GRADIENT_NONE {
        if p.gradient.stops.len == 0 { return false; }
        for s in p.gradient.stops { if s.color.a < 1.0 { return false; } }
    }
    true
}

// The path stroked as `s` says. The stroke is made in the space the path is
// drawn in, so under a stretching transform it stretches too, as a pen
// would; with s.pixels, in pixels, the same width whatever the transform.
// An opaque stroke is emitted straight from the line (stroke_triangles);
// a translucent one is outlined and filled by the nonzero rule, so that
// where it overlaps itself it is drawn once.
fn stroke(p: const Path&, s: Stroke, c) {
    guard drawing();
    let scale = if s.pixels { 1.0 } else { max(pixel_scale(), 0.000001) };
    // Thinner than a pixel: a pixel wide, as faint as it is thin.
    let k = min((abs(s.width) as f32) * scale, 1.0);
    let once = !(k >= 1.0 && stroke_opaque(c));
    tess_out.resize(0);
    tess_idx.resize(0);
    if s.pixels {
        // In pixels, under the transform, so the width is the same whatever
        // it does.
        flat_pts.resize(0);
        flat_contours.resize(0);
        flatten(p, state.transform, TOLERANCE, flat_pts, flat_contours);
        stroke_contours(flat_pts, flat_contours, s, (max(abs(s.width), 1.0) * 0.5) as f32, 1.0, TOLERANCE,
                        fringe(), once, tess_out, tess_idx);
        add_mesh(tess_out, tess_idx, c, k, false);
    } else {
        stroke_mesh(p, s, scale, fringe(), once, tess_out, tess_idx);
        add_mesh(tess_out, tess_idx, c, k, true);
    }
}

// A mesh (path.goose's tessellate) drawn under the current transform,
// painted with c. It was made for mesh.scale pixels a unit: under a
// transform of another scale its edges come out softer or harder than a
// pixel.
fn draw(m: const Mesh&, c) {
    guard drawing();
    add_mesh(m.vertices, m.indices, c, m.alpha, true);
}

// Through the points, closed, filled by the nonzero rule.
fn polygon(points: const float2[:], c) {
    guard drawing();
    flat_pts.resize(0);
    flat_contours.resize(0);
    for q in points { flat_pts.push(apply(state.transform, q)); }
    flat_contours.push(Contour { first: 0, count: points.len, closed: true });
    fill_flat(c, NONZERO);
}
fn triangle(x0: f64, y0: f64, x1: f64, y1: f64, x2: f64, y2: f64, c) {
    polygon([pt(x0, y0), pt(x1, y1), pt(x2, y2)], c);
}
fn triangle(a: float2, b: float2, d: float2, c) { polygon([a, b, d], c); }
fn quad(a: float2, b: float2, d: float2, e: float2, c) { polygon([a, b, d, e], c); }

// Strokes through points: open, or closed back to the first.
fn polyline(points: const float2[:], width: f64, c, cap: i64 = CAP_BUTT, join: i64 = JOIN_MITER) {
    var p = Path {};
    p.polygon(points, false);
    stroke(p, Stroke { width: width as f32, join: join as i32, cap: cap as i32 }, c);
}
fn polygon_outline(points: const float2[:], width: f64, c, join: i64 = JOIN_MITER) {
    var p = Path {};
    p.polygon(points, true);
    stroke(p, Stroke { width: width as f32, join: join as i32 }, c);
}

// n corners on the circle of radius r about (cx, cy), the first at `angle`.
fn regular_polygon(cx: f64, cy: f64, r: f64, n: i64, c, angle: f64 = -PI / 2) {
    var p = Path {};
    p.regular_polygon(cx, cy, r, n, angle);
    fill(p, c);
}
// n points at radius `outer`, the corners between them at `inner`.
fn star(cx: f64, cy: f64, outer: f64, inner: f64, n: i64, c, angle: f64 = -PI / 2) {
    var p = Path {};
    p.star(cx, cy, outer, inner, n, angle);
    fill(p, c);
}
