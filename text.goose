// gfx2d's text: fonts, measuring and laying out text, and drawing it.
//
//   gfx2d::text(20, 20, "Hello, Goose", 32, gfx2d::BLACK);     // the built-in font
//   let f, ok = gfx2d::load_font("fonts/Serif.ttf");
//   gfx2d::text(20, 80, "Centered", gfx2d::TextStyle { font: f, size: 24,
//                                                      align: gfx2d::ALIGN_CENTER },
//               gfx2d::linear(0, 80, 0, 110, gfx2d::RED, gfx2d::BLUE));
//
// Glyphs are drawn from signed distance fields: each glyph is rasterized
// once, at BASE_SIZE, into an atlas texture as the distance to its outline,
// and drawn at any size, under any transform, as an instance of the shape
// pipeline, its coverage from that distance as a shape's is. So text scales
// and turns smoothly, takes any Paint (gradients, images, blend modes), and
// an outline is the same glyph drawn as a stroke of its distance field.
//
// Small text is the exception: below small_text_size pixels, where nothing
// turns it or scales it unevenly, a distance field rasterized at BASE_SIZE
// is blurrier than the glyph rasterized at its size, so each glyph is
// rasterized at its size as coverage, into the same atlas, and drawn texel
// for pixel at a whole-pixel pen.
//
// The fonts are TrueType or OpenType; the C layer under src/text/
// (stb_truetype, text_api.h) loads them and rasterizes glyphs, and
// everything else is here. The built-in font is a Latin subset of Inter
// Regular (third_party/fonts/, SIL Open Font License 1.1); text in other
// scripts needs a font of its own, given as a fallback (add_fallback).
// Each character is one glyph: there is no shaping, so scripts that need it
// (Arabic, Devanagari, ...) do not come out right.

namespace gfx2d;

import std;
import vec;
import math;
import os;
import gfx;
import color;
import transform;
import paint;

// --- the C layer: src/text/text_api.h ----------------------------------------------

struct Font { id: u32 }

// In font units; units_per_em of them make the font's em, its size.
struct FontMetrics { units_per_em: i32, ascent: i32, descent: i32, line_gap: i32 }
struct GlyphMetrics { advance: i32, lsb: i32, x0: i32, y0: i32, x1: i32, y1: i32 }
// A rasterized glyph: w x h, its top left (xoff, yoff) from the pen (y down).
struct GlyphBitmap { w: i32, h: i32, xoff: i32, yoff: i32 }

extern fn font_load(ttf: const u8[:], index: i64) -> Font = "gs_gfx2d_font_load";
extern fn font_release(f: Font) = "gs_gfx2d_font_release";
extern fn is_valid(f: Font) -> bool = "gs_gfx2d_font_is_valid";
// How many fonts a font file (a collection, .ttc, can have several) holds.
extern fn font_count(ttf: const u8[:]) -> i64 = "gs_gfx2d_font_count";
extern fn font_info_into(f: Font, out: FontMetrics&) -> bool = "gs_gfx2d_font_info";
extern fn glyph_index(f: Font, codepoint: u32) -> i32 = "gs_gfx2d_font_glyph";
extern fn glyph_info_into(f: Font, glyph: i32, out: GlyphMetrics&) -> bool = "gs_gfx2d_glyph_info";
extern fn kern(f: Font, glyph1: i32, glyph2: i32) -> i32 = "gs_gfx2d_font_kern";
extern fn glyph_sdf(f: Font, glyph: i32, scale: f32, padding: i32,
                    on_edge: u8, dist_scale: f32, out: u8[:],
                    info: GlyphBitmap&) -> bool = "gs_gfx2d_glyph_sdf";
extern fn glyph_coverage(f: Font, glyph: i32, scale: f32, out: u8[:],
                         info: GlyphBitmap&) -> bool = "gs_gfx2d_glyph_coverage";

// --- fonts -------------------------------------------------------------------------------

// What gfx2d knows of a loaded font. A bitmap font's sheet is its texture,
// its glyphs bitmap_glyphs[first..first + count] (glyph i + 1 is the i-th;
// 0 is a blank `blank` texels wide), and its metrics are in texels.
struct FontEntry { font: Font, metrics: FontMetrics, fallback: Font, sheet: gfx::Texture = gfx::Texture { 0 },
                   first: i64 = 0, count: i64 = 0, blank: i32 = 0 }
var font_entries: FontEntry[>..<] = [];
var default_font_handle = Font { 0 };
var builtin_font = Font { 0 };

fn entry_of(f: Font) -> i64 {
    for e, i in font_entries {
        if e.font == f { return i; }
    }
    -1
}

fn register(f: Font) -> Font {
    if f.id == 0 { return f; }
    var m = FontMetrics { 1000, 800, -200, 0 };
    font_info_into(f, m);
    font_entries.push(FontEntry { font: f, metrics: m, fallback: Font { 0 } });
    f
}

// A font from the bytes of a TrueType or OpenType file (the font at `index`
// of a collection), copied; a zero handle if they are not one.
fn font_from_memory(ttf: const u8[:], index: i64 = 0) -> Font { register(font_load(ttf, index)) }

// A font file, or a zero handle and false.
fn load_font(path: const u8[:], index: i64 = 0) -> Font, bool {
    var bytes: u8[>..] = [];
    if !read_file(path, bytes) { return Font { 0 }, false; }
    let f = font_from_memory(bytes, index);
    return f, f.id != 0;
}

// The built-in font: Inter Regular, Latin.
fn builtin() -> Font {
    if builtin_font.id == 0 {
        builtin_font = font_from_memory(embed_file("third_party/fonts/Inter-Regular-subset.ttf"));
    }
    builtin_font
}

// The font text is drawn in when its style names none: the built-in one
// until set_default_font.
fn default_font() -> Font { if default_font_handle.id != 0 { default_font_handle } else { builtin() } }
fn set_default_font(f: Font) { default_font_handle = f; }

// Characters `f` lacks are drawn in `fallback` (and in its fallback, and so
// on), so one font can cover what another does not.
fn add_fallback(f: Font, fallback: Font) {
    let i = entry_of(f);
    if i < 0 { return; }
    // To the end of the chain, not round it.
    var at = i;
    var steps = 0;
    while font_entries[at].fallback.id != 0 && steps < 16 {
        if font_entries[at].fallback == fallback { return; }
        let next = entry_of(font_entries[at].fallback);
        if next < 0 { break; }
        at = next;
        steps++;
    }
    if font_entries[at].font != fallback { font_entries[at].fallback = fallback; }
}

// Frees the font. Glyphs of it already in the atlas stay until it fills.
// A bitmap font's sheet is the program's, and stays.
fn release(f: Font) {
    let i = entry_of(f);
    if i >= 0 && is_bitmap(f) {
        // Its glyphs out, and the later fonts' moved down over them.
        let e = font_entries[i];
        for j in e.first..bitmap_glyphs.len - e.count { bitmap_glyphs[j] = bitmap_glyphs[j + e.count]; }
        bitmap_glyphs.resize(bitmap_glyphs.len - e.count);
        for &o in font_entries { if o.first > e.first { o.first -= e.count; } }
    }
    if i >= 0 {
        // Its entry out (the last one takes its place), so that no entry
        // answers to a zero handle.
        font_entries[i] = font_entries[font_entries.len - 1];
        font_entries.resize(font_entries.len - 1);
        for &e in font_entries { if e.fallback == f { e.fallback = Font { 0 }; } }
    }
    if default_font_handle == f { default_font_handle = Font { 0 }; }
    reset_font_caches();
    if !is_bitmap(f) { font_release(f); }
}

fn metrics_of(f: Font) -> FontMetrics {
    let i = entry_of(f);
    if i < 0 { return FontMetrics { 1000, 800, -200, 0 }; }
    font_entries[i].metrics
}

// A font's vertical metrics at `size` pixels: how far above the baseline
// its letters go, how far below (negative), and the distance between
// baselines.
fn font_ascent(f: Font, size: f64) -> f64 {
    let m = metrics_of(f);
    m.ascent * size / m.units_per_em
}
fn font_descent(f: Font, size: f64) -> f64 {
    let m = metrics_of(f);
    m.descent * size / m.units_per_em
}
fn font_line_height(f: Font, size: f64) -> f64 {
    let m = metrics_of(f);
    (m.ascent - m.descent + m.line_gap) * size / m.units_per_em
}

// --- bitmap fonts ----------------------------------------------------------------------

// A glyph of a bitmap font: the character it is, the texels of the sheet it
// is (x, y, w, h), how far the pen moves after it (0: w), and how far below
// the line's top it is drawn.
struct BitmapGlyph { ch: u32, x: i32, y: i32, w: i32, h: i32, advance: i32 = 0, top: i32 = 0 }
var bitmap_glyphs: BitmapGlyph[>..<] = [];
var bitmap_fonts_made: u32 = 0;
// Bitmap fonts' handles have this bit, the C layer's never do.
let BITMAP_FONT: u32 = 0x40000000;

fn is_bitmap(f: Font) -> bool { f.id & BITMAP_FONT != 0 }

// A font drawn from a sprite sheet, for pixel-art text: `sheet` cut into
// cells of cell_w x cell_h texels, read left to right and top to bottom, one
// for each character of `chars` (UTF-8), each as wide as its cell. Its size
// is the cell height: text at size cell_h draws a texel a pixel, at twice
// that two. A character not in it is its fallback's (add_fallback), or a
// blank cell. The sheet is the program's, and must outlive the font.
//   let digits = gfx2d::bitmap_font(sheet, 4, 6, "0123456789:");
//   gfx2d::text(2, 2, str(score), gfx2d::TextStyle { font: digits, size: 6 }, gfx2d::WHITE);
fn bitmap_font(sheet: gfx::Texture, cell_w: i64, cell_h: i64, chars: const u8[:]) -> Font {
    let cols = max(gfx::texture_info(sheet).width / max(cell_w, 1), 1);
    var glyphs: BitmapGlyph[>..] = [];
    var i = 0;
    while i < chars.len {
        let cp, next = decode_utf8(chars, i);
        i = next;
        let n = glyphs.len;
        glyphs.push(BitmapGlyph { cp, ((n % cols) * cell_w) as i32, ((n / cols) * cell_h) as i32,
                                  cell_w as i32, cell_h as i32 });
    }
    bitmap_font(sheet, glyphs, cell_w, cell_h)
}
// One from glyphs placed in the sheet as they are, for a proportional font:
// its size the height they reach (the most of top + h). A character it
// lacks is a blank as wide as a space if it has one, and half its height
// if not.
fn bitmap_font(sheet: gfx::Texture, glyphs: const BitmapGlyph[:]) -> Font {
    var height = 1;
    var blank = -1;
    for g in glyphs {
        height = max(height, g.top + g.h);
        if g.ch == ' ' { blank = (if g.advance > 0 { g.advance } else { g.w }) as i64; }
    }
    bitmap_font(sheet, glyphs, if blank >= 0 { blank } else { (height + 1) / 2 }, height)
}
fn bitmap_font(sheet: gfx::Texture, glyphs: const BitmapGlyph[:], blank: i64, height: i64) -> Font {
    bitmap_fonts_made++;
    let f = Font { BITMAP_FONT | bitmap_fonts_made };
    let first = bitmap_glyphs.len;
    for g in glyphs {
        var b = g;
        if b.advance <= 0 { b.advance = b.w; }
        bitmap_glyphs.push(b);
    }
    font_entries.push(FontEntry { font: f, metrics: FontMetrics { height as i32, height as i32, 0, 0 },
                                  fallback: Font { 0 }, sheet: sheet, first: first, count: glyphs.len,
                                  blank: blank as i32 });
    f
}

// The glyph of f for a character, 0 if it has none.
fn glyph_of(f: Font, cp: u32) -> i32 {
    guard is_bitmap(f) else { return glyph_index(f, cp); }
    let i = entry_of(f);
    if i < 0 { return 0; }
    let e = font_entries[i];
    for j in e.count {
        if bitmap_glyphs[e.first + j].ch == cp { return (j + 1) as i32; }
    }
    0
}

// The sheet and glyph of a bitmap font's glyph: glyph 0, or one of a font
// released, is a blank (w 0) of the blank's advance.
fn bitmap_glyph(f: Font, glyph: i32) -> gfx::Texture, BitmapGlyph {
    let i = entry_of(f);
    if i < 0 { return gfx::Texture { 0 }, BitmapGlyph { 0, 0, 0, 0, 0 }; }
    let e = font_entries[i];
    if glyph <= 0 || glyph > e.count { return e.sheet, BitmapGlyph { 0, 0, 0, 0, 0, e.blank }; }
    return e.sheet, bitmap_glyphs[e.first + glyph - 1];
}

// --- the glyph atlas ---------------------------------------------------------------------

// Glyphs are rasterized at this em size, in pixels, with their distance
// field reaching GLYPH_PAD pixels out: an outline can be up to about
// GLYPH_PAD * size / BASE_SIZE pixels wide.
let BASE_SIZE: f32 = 48.0;
let GLYPH_PAD = 6;
let GLYPH_ON_EDGE: u8 = 128;
let GLYPH_DIST_SCALE: f32 = 128.0 / 6.0;     // atlas value per pixel of distance
let ATLAS_W = 1024;
// Text smaller than this, in pixels, is drawn from coverage glyphs
// rasterized at its size (when its transform allows: text()), unless
// set_small_text_size says another size.
let SMALL_TEXT_SIZE = 16.0;
var small_text_size = SMALL_TEXT_SIZE;
// Text smaller than `pixels` is drawn from glyphs rasterized at its size, a
// texel to a pixel, which is sharper than a distance field; from there up it
// is drawn from distance fields, which any size and transform can share. A
// program whose text keeps to a few sizes, as a reader of text does, can
// raise it past all of them: each size takes room in the atlas of its own.
// 0 draws all text from distance fields.
fn set_small_text_size(pixels: f64) { small_text_size = pixels; }
// A coverage glyph's size is kept in steps of 1/SIZE_STEPS pixel.
let SIZE_STEPS = 64.0;
// How tall the atlas may grow; a variable so a test can fill it.
var atlas_max_h = 4096;

// A glyph of a font: its advance (font units), and once it is `placed`,
// where in the atlas, and where its bitmap goes from the pen at
// BASE_SIZE. Placed with w == 0: nothing to draw (a space). A slot is made
// the first time the glyph is measured, and placed the first time it is
// drawn. A coverage glyph of small text has a slot of its own for each
// size, its key's `size` (glyph_key), its bitmap's place from the pen in
// pixels at that size.
struct GlyphSlot { key: u64, x: i32, y: i32, w: i32, h: i32, xoff: f32, yoff: f32,
                   advance: i32 = 0, placed: bool = false }

var glyph_slots: GlyphSlot[>..<] = [];      // open addressing; key 0 is empty
var glyph_count = 0;
var atlas_pixels: u8[>..<] = [];           // ATLAS_W x atlas_h, R8
var atlas_h = 0;
var shelf_x = 0;
var shelf_y = 0;
var shelf_h = 0;
// The rows changed since they were last uploaded, and the texture.
var atlas_dirty_lo = 0;
var atlas_dirty_hi = 0;
var atlas_texture = gfx::Texture { 0 };
var atlas_texture_h = 0;
var atlas_opened: i64 = -1;
var sdf_scratch: u8[>..<] = [];
// Set when a glyph found no room: no more are placed this frame (instances
// drawn so far name places in the atlas as it is, so it cannot start over
// until they are drawn), and it starts over at the next begin().
var atlas_full = false;
var warned_full = false;

// The font, the size in SIZE_STEPS (0 for the distance field) and the
// glyph (a TrueType glyph index is 16 bits).
fn glyph_key(f: Font, glyph: i32, size: u64 = 0) -> u64 {
    (((f.id as u64) << 32) | (size << 16) | ((glyph as u32 as u64) & 0xFFFF)) + 1
}

fn slot_hash(key: u64, n: i64) -> i64 { (((key * 0x9E3779B97F4A7C15) >> 32) as i64) & (n - 1) }

fn find_slot(key: u64) -> i64 {
    let n = glyph_slots.len;
    if n == 0 { return -1; }
    var i = slot_hash(key, n);
    loop {
        let k = glyph_slots[i].key;
        if k == key { return i; }
        if k == 0 { return -1; }
        i = (i + 1) & (n - 1);
    }
}

fn insert_slot(s: GlyphSlot) {
    if (glyph_count + 1) * 2 > glyph_slots.len {
        // Twice the room, everything put in again.
        var old: GlyphSlot[>..<] = [];
        for g in glyph_slots { if g.key != 0 { old.push(g); } }
        let n = max(glyph_slots.len * 2, 256);
        glyph_slots.resize(0);
        glyph_slots.resize(n, GlyphSlot { 0, 0, 0, 0, 0, 0.0, 0.0 });
        glyph_count = 0;
        for g in old { place_slot(g); }
    }
    place_slot(s);
}

fn place_slot(s: GlyphSlot) {
    let n = glyph_slots.len;
    var i = slot_hash(s.key, n);
    while glyph_slots[i].key != 0 { i = (i + 1) & (n - 1); }
    glyph_slots[i] = s;
    glyph_count++;
}

// Forgets every glyph: the atlas starts empty again.
fn reset_atlas() {
    glyph_slots.resize(0);
    glyph_count = 0;
    atlas_pixels.resize(0);
    atlas_h = 0;
    shelf_x = 0;
    shelf_y = 0;
    shelf_h = 0;
    atlas_dirty_lo = 0;
    atlas_dirty_hi = 0;
    atlas_full = false;
}

// At a frame's start (gfx2d.goose's begin): an atlas that filled last
// frame starts over, now that what named its glyphs has been drawn.
fn begin_atlas_frame() {
    if atlas_full { reset_atlas(); }
}

// Room for a w x h glyph, on the current shelf or a new one, the atlas
// grown taller if need be: its top left, or false if the atlas is full.
// Full, it stays as it is (its shelves included) until it starts over.
fn pack(w: i64, h: i64) -> i64, i64, bool {
    var x = shelf_x;
    var y = shelf_y;
    var sh = shelf_h;
    if x + w + 1 > ATLAS_W {
        y += sh + 1;
        x = 0;
        sh = 0;
    }
    if y + h + 1 > atlas_h {
        let need = y + h + 1;
        var grown = max(atlas_h, 256);
        while grown < need { grown *= 2; }
        if grown > atlas_max_h { return 0, 0, false; }
        atlas_pixels.resize(ATLAS_W * grown, 0);
        atlas_h = grown;
    }
    shelf_x = x + w + 1;
    shelf_y = y;
    shelf_h = max(sh, h);
    return x, y, true;
}

// The index of the glyph's slot (of a coverage glyph `size` steps big),
// made with its advance if it has none.
fn slot_index(f: Font, glyph: i32, size: u64 = 0) -> i64 {
    let key = glyph_key(f, glyph, size);
    let found = find_slot(key);
    if found >= 0 { return found; }
    insert_slot(GlyphSlot { key, 0, 0, 0, 0, 0.0, 0.0, advance_of(f, glyph), false });
    find_slot(key)
}

// The glyph's advance, in font units, from its slot: one call into the
// font for each glyph ever seen.
fn glyph_advance(f: Font, glyph: i32) -> i32 {
    let at = slot_index(f, glyph);
    glyph_slots[at].advance
}

// The glyph's distance field at BASE_SIZE (size 0), or its coverage at
// `size` steps, in sdf_scratch, grown to fit it.
fn rasterize(f: Font, glyph: i32, size: u64, info: GlyphBitmap&) -> bool {
    let em = metrics_of(f).units_per_em as f32;
    if sdf_scratch.len < 256 * 256 { sdf_scratch.resize(256 * 256, 0); }
    for attempt in 2 {
        let ok = if size == 0 {
            glyph_sdf(f, glyph, BASE_SIZE / em, GLYPH_PAD, GLYPH_ON_EDGE, GLYPH_DIST_SCALE, sdf_scratch, info)
        } else {
            glyph_coverage(f, glyph, (size as f32) / SIZE_STEPS / em, sdf_scratch, info)
        };
        if ok || info.w * info.h <= sdf_scratch.len { return ok; }
        sdf_scratch.resize(info.w * info.h, 0);
    }
    false
}

// Glyph `glyph` of font f in the atlas (its distance field, or its coverage
// at `size` steps), rasterized the first time; with nothing to draw (w 0)
// if the atlas is full, until it starts over at the next frame.
fn glyph_slot(f: Font, glyph: i32, size: u64 = 0) -> GlyphSlot {
    let at = slot_index(f, glyph, size);
    if glyph_slots[at].placed { return glyph_slots[at]; }
    let key = glyph_slots[at].key;
    let advance = glyph_slots[at].advance;
    if atlas_full { return GlyphSlot { key, 0, 0, 0, 0, 0.0, 0.0, advance, false }; }
    var info = GlyphBitmap { 0, 0, 0, 0 };
    let ok = rasterize(f, glyph, size, info);
    var s = GlyphSlot { key, 0, 0, 0, 0, info.xoff, info.yoff, advance, true };
    if ok && info.w > 0 && info.h > 0 {
        let x, y, room = pack(info.w, info.h);
        if !room {
            // Full. Not placed, so it is at the next frame, once the atlas
            // has started over; unless it would not fit even an empty
            // atlas, which is remembered as nothing to draw.
            if shelf_x == 0 && shelf_y == 0 { glyph_slots[at] = s; return s; }
            atlas_full = true;
            if !warned_full {
                write_stderr("gfx2d: the glyph atlas is full; text needing new glyphs is missing this frame, and the atlas starts over next frame\n");
                warned_full = true;
            }
            s.placed = false;
            return s;
        }
        if room {
            for row in info.h {
                let to = (y + row) * ATLAS_W + x;
                for col in info.w { atlas_pixels[to + col] = sdf_scratch[row * info.w + col]; }
            }
            s.x = x as i32;
            s.y = y as i32;
            s.w = info.w;
            s.h = info.h;
            if atlas_dirty_hi <= atlas_dirty_lo { atlas_dirty_lo = y; atlas_dirty_hi = y + info.h; }
            else {
                atlas_dirty_lo = min(atlas_dirty_lo, y);
                atlas_dirty_hi = max(atlas_dirty_hi, y + info.h);
            }
        }
    }
    glyph_slots[at] = s;
    s
}

// The atlas's texture, with every glyph rasterized so far in it: made
// again when it has grown or gfx was opened again.
fn upload_atlas() -> gfx::Texture {
    if atlas_h == 0 { return gfx::Texture { 0 }; }
    if atlas_opened != gfx::open_count() || atlas_texture_h != atlas_h {
        if atlas_opened == gfx::open_count() && atlas_texture.id != 0 { gfx::release(atlas_texture); }
        atlas_texture = gfx::texture2d(ATLAS_W, atlas_h, gfx::R8, gfx::SAMPLED);
        atlas_texture_h = atlas_h;
        atlas_opened = gfx::open_count();
        gfx::update_texture(atlas_texture, atlas_pixels);
        atlas_dirty_lo = 0;
        atlas_dirty_hi = 0;
    } else if atlas_dirty_hi > atlas_dirty_lo {
        gfx::update_texture(atlas_texture,
                            gfx::Region { y: atlas_dirty_lo as i32, w: ATLAS_W,
                                          h: (atlas_dirty_hi - atlas_dirty_lo) as i32 },
                            atlas_pixels[atlas_dirty_lo * ATLAS_W .. atlas_dirty_hi * ATLAS_W]);
        atlas_dirty_lo = 0;
        atlas_dirty_hi = 0;
    }
    atlas_texture
}

// --- layout --------------------------------------------------------------------------------

// TextStyle.align.
let ALIGN_LEFT = 0;
let ALIGN_CENTER = 1;
let ALIGN_RIGHT = 2;

// TextStyle.baseline: what the y a text is drawn at is.
let BASELINE_TOP = 0;           // the top of the first line
let BASELINE_MIDDLE = 1;        // the middle of all the lines
let BASELINE_ALPHABETIC = 2;    // the first line's baseline
let BASELINE_BOTTOM = 3;        // the bottom of the last line

struct TextStyle {
    font: Font = Font { 0 },        // none: default_font()
    size: f64 = 16.0,               // the em, in pixels
    align: i32 = 0,                 // ALIGN_LEFT: lines from x; CENTER about it; RIGHT to it; with a
                                    // wrap_width, within the box from x to x + wrap_width
    baseline: i32 = 0,              // BASELINE_TOP
    line_spacing: f64 = 1.0,        // times the font's own line height
    letter_spacing: f64 = 0.0,      // pixels added after each character
    wrap_width: f64 = 0.0,          // lines broken at spaces to fit; 0: only at newlines
    outline: f64 = 0.0,             // > 0: the glyphs' outline, this many pixels wide, not the glyphs
    glow: f64 = 0.0,                // > 0: a glow under the glyphs, reaching this many pixels past
                                    // their edges (at most an eighth of the em)
    glow_color: Color = Color { 0.0, 0.0, 0.0, 1.0 },
    glow_offset: float2 = float2 { 0.0, 0.0 },  // the glow moved: down and right, in a dark
                                                // color, a soft drop shadow
}

// The UTF-8 character at s[i], and where the next starts. A byte that does
// not begin a valid character is U+FFFD on its own.
fn decode_utf8(s: const u8[:], i: i64) -> u32, i64 {
    let b0 = s[i] as u32;
    if b0 < 0x80 { return b0, i + 1; }
    var n = 0;
    var cp: u32 = 0;
    if b0 & 0xE0 == 0xC0 { n = 1; cp = b0 & 0x1F; }
    else if b0 & 0xF0 == 0xE0 { n = 2; cp = b0 & 0x0F; }
    else if b0 & 0xF8 == 0xF0 { n = 3; cp = b0 & 0x07; }
    else { return 0xFFFD, i + 1; }
    for k in 1..n + 1 {
        if i + k >= s.len { return 0xFFFD, i + 1; }
        let b = s[i + k] as u32;
        if b & 0xC0 != 0x80 { return 0xFFFD, i + 1; }
        cp = (cp << 6) | (b & 0x3F);
    }
    return cp, i + n + 1;
}

// Two tables of what the fonts answered, so that a line is laid out
// without calling into them: the glyph a character resolves to (through
// the fallbacks), and the kerning of a pair of glyphs. Open addressing,
// u64 keys with 0 empty, u64 values.
var cmap_keys: u64[>..<] = [];
var cmap_vals: u64[>..<] = [];
var cmap_count = 0;
var kern_keys: u64[>..<] = [];
var kern_vals: u64[>..<] = [];
var kern_count = 0;

fn cache_find(keys: const u64[:], key: u64) -> i64 {
    let n = keys.len;
    if n == 0 { return -1; }
    var i = slot_hash(key, n);
    loop {
        let k = keys[i];
        if k == key { return i; }
        if k == 0 { return -1; }
        i = (i + 1) & (n - 1);
    }
}
fn cache_place(keys: u64[>..<]&, vals: u64[>..<]&, key: u64, val: u64) {
    let n = keys.len;
    var i = slot_hash(key, n);
    while keys[i] != 0 { i = (i + 1) & (n - 1); }
    keys[i] = key;
    vals[i] = val;
}
fn cache_insert(keys: u64[>..<]&, vals: u64[>..<]&, count: i64&, key: u64, val: u64) {
    if (count + 1) * 2 > keys.len {
        let old_keys = copy(keys);
        let old_vals = copy(vals);
        let n = max(keys.len * 2, 256);
        keys.resize(0);
        keys.resize(n, 0);
        vals.resize(0);
        vals.resize(n, 0);
        for k, i in old_keys { if k != 0 { cache_place(keys, vals, k, old_vals[i]); } }
    }
    cache_place(keys, vals, key, val);
    count++;
}
// Forgets what the fonts answered: when a font is released, since its id
// may be given to another.
fn reset_font_caches() {
    cmap_keys.resize(0);
    cmap_vals.resize(0);
    cmap_count = 0;
    kern_keys.resize(0);
    kern_vals.resize(0);
    kern_count = 0;
}

// The font of a chain that has the character, and its glyph there: the
// first font's .notdef (glyph 0) if none does.
fn resolve_glyph(f: Font, cp: u32) -> Font, i32 {
    let key = ((f.id as u64) << 32) | (cp as u64) + 1;
    let found = cache_find(cmap_keys, key);
    if found >= 0 {
        let v = cmap_vals[found];
        return Font { (v >> 32) as u32 }, (v & 0xFFFFFFFF) as i32;
    }
    let gf, g = resolve_glyph_slow(f, cp);
    cache_insert(cmap_keys, cmap_vals, cmap_count, key, ((gf.id as u64) << 32) | (g as u32));
    return gf, g;
}
fn resolve_glyph_slow(f: Font, cp: u32) -> Font, i32 {
    var at = f;
    var steps = 0;
    while at.id != 0 && steps < 16 {
        let g = glyph_of(at, cp);
        if g != 0 { return at, g; }
        let i = entry_of(at);
        if i < 0 { break; }
        at = font_entries[i].fallback;
        steps++;
    }
    return f, 0;
}

fn advance_of(f: Font, glyph: i32) -> i32 {
    if is_bitmap(f) {
        let sheet, g = bitmap_glyph(f, glyph);
        return g.advance;
    }
    var gm = GlyphMetrics { 0, 0, 0, 0, 0, 0 };
    glyph_info_into(f, glyph, gm);
    gm.advance
}

// The kerning between two glyphs of f (font units), from the table.
fn kern_of(f: Font, g1: i32, g2: i32) -> i32 {
    let key = ((f.id as u64) << 32) | ((g1 as u32 as u64) << 16) | (g2 as u32 as u64) + 1;
    let found = cache_find(kern_keys, key);
    if found >= 0 { return (kern_vals[found] as u32) as! i32; }
    let k = if is_bitmap(f) { 0 } else { kern(f, g1, g2) };
    cache_insert(kern_keys, kern_vals, kern_count, key, k as u32);
    k
}

fn style_font(style: TextStyle) -> Font { if style.font.id != 0 { style.font } else { default_font() } }

// Every glyph of s[from..to] on one line, from pen x 0: F(font, glyph, x,
// byte) for each, with x in pixels and byte where its character starts in
// s; the line's width.
fn each_glyph<F>(s: const u8[:], from: i64, to: i64, style: TextStyle) -> f64 {
    let f = style_font(style);
    var x = 0.0;
    var prev_font = Font { 0 };
    var prev_glyph: i32 = -1;
    var k = 0.0;            // pixels per font unit of prev_font
    var i = from;
    while i < to {
        let at = i;
        let cp, next = decode_utf8(s, i);
        i = next;
        let gf, g = resolve_glyph(f, cp);
        if gf != prev_font { k = style.size / metrics_of(gf).units_per_em; }
        if prev_glyph >= 0 && prev_font == gf { x += kern_of(gf, prev_glyph, g) * k; }
        F(gf, g, x, at);
        x += glyph_advance(gf, g) * k + style.letter_spacing;
        prev_font = gf;
        prev_glyph = g;
    }
    // No spacing after the last character.
    if to > from { x -= style.letter_spacing; }
    x
}

fn line_width(s: const u8[:], from: i64, to: i64, style: TextStyle) -> f64 {
    let w = each_glyph(s, from, to, style) { f, g, x, at => };
    w
}

// The lines of s as `style` breaks them: F(from, to) for each, in order.
// Newlines end lines; with a wrap width, so does the last space before a
// line would be wider, and the spaces there are on neither line. A word
// wider than the wrap width has a line of its own and is not broken.
//
// Each word is measured once, and a line's width summed from its words and
// the spaces between them; that leaves out kerning across the spaces, so a
// line that comes within a margin of the wrap width is measured whole.
fn each_line<F>(s: const u8[:], style: TextStyle) {
    let margin = style.size * 0.1 + 2.0;
    var start = 0;
    while start <= s.len {
        var end = start;
        while end < s.len && s[end] != '\n' { end++; }
        if style.wrap_width <= 0.0 {
            F(start, end);
        } else {
            var a = start;          // the line's start
            var fit = -1;           // the end of its last word, -1 before its first
            var w = 0.0;            // the width of s[a..fit], near enough
            var j = start;
            loop {
                var ws = j;
                while ws < end && s[ws] == ' ' { ws++; }
                if ws >= end { break; }
                var we = ws;
                while we < end && s[we] != ' ' { we++; }
                // Each piece's width less the letter spacing after its last
                // character, which the line has.
                let gap_from = if fit < 0 { a } else { fit };
                let gap = if ws > gap_from { line_width(s, gap_from, ws, style) + style.letter_spacing } else { 0.0 };
                let ww = line_width(s, ws, we, style);
                let wider = w + gap + ww;
                if fit >= 0 && wider > style.wrap_width - margin &&
                   (wider > style.wrap_width + margin || line_width(s, a, we, style) > style.wrap_width) {
                    F(a, fit);
                    a = ws;
                    w = ww;
                } else {
                    w = wider;
                }
                fit = we;
                j = we;
            }
            F(a, if fit < 0 { end } else { fit });
        }
        start = end + 1;
    }
}

// The rows text(…, s, style, …) draws s in, for a program that lays out,
// scrolls or edits wrapped text itself: each row's bytes s[start..end],
// where the next row starts (`next`, past the newline or the spaces that
// ended this one; s.len for the last), and its width in pixels. These are
// each_line's rows, the ones text and measure_text draw and measure. With
// a wrap width a row ends at its last word, the spaces after it on
// neither row; without one, at the newline, spaces and all.
struct TextRow { start: i64, end: i64, next: i64, width: f32 }

fn break_lines(s: const u8[:], style: TextStyle) -> TextRow[] {
    var rows: TextRow[>..] = [];
    each_line(s, style) { a, b =>
        if rows.len > 0 { rows[rows.len - 1].next = a; }
        rows.push(TextRow { a, b, s.len, line_width(s, a, b, style) as f32 });
    };
    rows
}

// s laid out in `style`, once: its lines, each a run of placed glyphs
// (from pen x 0, with the byte their character starts at), the bytes of s
// it shows and a width, in the two arrays below until the next layout.
struct PlacedGlyph { font: Font, glyph: i32, x: f32, byte: i64 }
struct LaidLine { first: i64, end: i64, width: f32, from: i64, to: i64 }
var placed_glyphs: PlacedGlyph[>..<] = [];
var laid_lines: LaidLine[>..<] = [];
fn layout(s: const u8[:], style: TextStyle) {
    placed_glyphs.resize(0);
    laid_lines.resize(0);
    each_line(s, style) { a, b =>
        let first = placed_glyphs.len;
        let w = each_glyph(s, a, b, style) { gf, g, gx, at =>
            placed_glyphs.push(PlacedGlyph { gf, g, gx as f32, at });
        };
        laid_lines.push(LaidLine { first, placed_glyphs.len, w as f32, a, b });
    };
}

// Where text(x, y, …) puts a laid line's pen x 0: at x, about it or ending
// at it; within the wrap box when there is one.
fn line_left(x: f64, width: f64, style: TextStyle) -> f64 {
    if style.align == ALIGN_LEFT { return x; }
    let right = if style.wrap_width > 0.0 { x + style.wrap_width } else { x };
    if style.align == ALIGN_CENTER { (x + right - width) * 0.5 } else { right - width }
}
// The first line's baseline for text(x, y, …) of `lines` lines.
fn first_baseline(y: f64, lines: i64, style: TextStyle) -> f64 {
    let f = style_font(style);
    let lh = font_line_height(f, style.size) * style.line_spacing;
    let ascent = font_ascent(f, style.size);
    let height = lines * lh;
    match style.baseline {
        BASELINE_MIDDLE => y - height * 0.5 + ascent,
        BASELINE_ALPHABETIC => y,
        BASELINE_BOTTOM => y - height + ascent,
        _ => y + ascent,
    }
}

// How big s is drawn in `style`: the widest line's width, and the lines'
// height.
fn measure_text(s: const u8[:], style: TextStyle) -> float2 {
    layout(s, style);
    var w: f32 = 0.0;
    for l in laid_lines { w = max(w, l.width); }
    let lh = font_line_height(style_font(style), style.size) * style.line_spacing;
    float2 { w, (laid_lines.len * lh) as f32 }
}
fn measure_text(s: const u8[:], size: f64) -> float2 {
    measure_text(s, TextStyle { size: size })
}

// Each character of s as text(x, y, s, style, …) draws it, alignment and
// baseline applied, for placing a caret, selecting and hit testing: where
// its character starts in s (`byte`), its line (`line`, from 0, and `y`,
// the line's top), where its glyph's pen is (`x`), and the stretch of the
// line it owns (`min_x` to `max_x`). The stretches of a line meet: they
// part halfway between one glyph's advance and the next glyph's pen, so
// kerning and letter spacing share out between neighbours. The first
// starts at its pen, the last ends at its advance, so a line's run from
// its left to its width. Newlines, and spaces a wrap broke a line at, are
// not drawn and have none.
struct GlyphPosition { byte: i64, line: i64, x: f32, y: f32, min_x: f32, max_x: f32 }

fn glyph_positions(x: f64, y: f64, s: const u8[:], style: TextStyle) -> GlyphPosition[] {
    layout(s, style);
    var out: GlyphPosition[>..] = [];
    let lh = font_line_height(style_font(style), style.size) * style.line_spacing;
    let top = first_baseline(y, laid_lines.len, style) - font_ascent(style_font(style), style.size);
    for l, li in laid_lines {
        let left = line_left(x, l.width, style);
        let line_y = (top + li * lh) as f32;
        var min_x = left as f32;
        for j in l.first..l.end {
            let p = placed_glyphs[j];
            let pen = left as f32 + p.x;
            let k = style.size / metrics_of(p.font).units_per_em;
            let advance_end = pen + (glyph_advance(p.font, p.glyph) * k) as f32;
            let max_x = if j + 1 < l.end { (advance_end + left as f32 + placed_glyphs[j + 1].x) * 0.5 } else { advance_end };
            out.push(GlyphPosition { p.byte, li, pen, line_y, min_x, max_x });
            min_x = max_x;
        }
    }
    out
}

// The box text(x, y, s, style, …) draws s in, alignment and baseline
// applied, in the space x and y are in: from the leftmost line's start to
// the rightmost line's end (so as wide as measure_text), and from the first
// line's top to the last line's bottom, a line height each. The ink is
// inside it but for a pixel of antialiasing and any glyph that reaches
// past its advance, and an outline's half width.
fn text_bounds(x: f64, y: f64, s: const u8[:], style: TextStyle) -> Rect {
    layout(s, style);
    let lh = font_line_height(style_font(style), style.size) * style.line_spacing;
    let top = first_baseline(y, laid_lines.len, style) - font_ascent(style_font(style), style.size);
    var lo = 1e30;
    var hi = -1e30;
    for l in laid_lines {
        let left = line_left(x, l.width, style);
        lo = min(lo, left);
        hi = max(hi, left + l.width);
    }
    rect_of(lo, top, hi - lo, laid_lines.len * lh)
}

// The caret nearest p in s drawn by text(x, y, s, style, …): the byte
// offset in s it goes before, from 0 to s.len. The line is the one p is
// across from (the first above them all, the last below), the caret
// before the character whose stretch p is in the first half of, and after
// it in the second half; past a line's ends, at its start or its end.
fn byte_at(x: f64, y: f64, s: const u8[:], style: TextStyle, p: float2) -> i64 {
    let ps = glyph_positions(x, y, s, style);       // one for each placed glyph, in order
    let lh = font_line_height(style_font(style), style.size) * style.line_spacing;
    let top = first_baseline(y, laid_lines.len, style) - font_ascent(style_font(style), style.size);
    let l = laid_lines[clamp(floor((p.y - top) / lh) as i64, 0, laid_lines.len - 1)];
    for q in ps[l.first..l.end] {
        if p.x < (q.min_x + q.max_x) * 0.5 { return q.byte; }
    }
    l.to
}

// --- drawing ------------------------------------------------------------------------------

// s at (x, y), the top left of its first line, `size` pixels, in the
// default font.
fn text(x: f64, y: f64, s: const u8[:], size: f64, c) {
    text(x, y, s, TextStyle { size: size }, c);
}

// The glyphs of a glowing string, kept to be added after all its glows.
struct HeldGlyph { q: GlyphQuad, color: Color }
var held_glyphs: HeldGlyph[>..<] = [];

// s at (x, y) as `style` lays it out, painted with a Color or a Paint. A
// glow is drawn under the whole string, so that no letter's covers the
// letter before it.
fn text(x: f64, y: f64, s: const u8[:], style: TextStyle, c) {
    if !glowing(style) {
        place_glyphs(x, y, s, style) { byte, line, q, glow => add_glyph(q, c); };
        return;
    }
    held_glyphs.resize(0);
    place_glyphs(x, y, s, style) { byte, line, q, glow =>
        if glow.flags != 0 { add_glyph(glow, style.glow_color); }
        held_glyphs.push(HeldGlyph { q, WHITE });
    };
    for h in held_glyphs { add_glyph(h.q, c); }
}

fn glowing(style: TextStyle) -> bool { style.glow > 0.0 && style.glow_color.a > 0.0 }

// A glyph text_glyphs is about to draw, and what its block may change:
// moved by `offset`, scaled by `scale` and turned by `turn` (radians,
// clockwise) about its middle, its color, and its glow's color (the
// style's glow_color; the glow moves with it). `byte` is where its
// character starts in s, `line` the line it is on.
struct GlyphEdit {
    byte: i64 = 0,
    line: i64 = 0,
    offset: float2 = float2 { 0.0, 0.0 },
    scale: f32 = 1.0,
    turn: f32 = 0.0,
    color: Color = Color { 0.0, 0.0, 0.0, 0.0 },
    glow: Color = Color { 0.0, 0.0, 0.0, 0.0 },
}

// s drawn as text(x, y, s, style, c) draws it, each glyph changed first by
// the block, which gets a GlyphEdit: for text that shakes, waves, pulses
// or shifts its hue a character at a time. The layout is text's: the
// changes move only what is drawn. The block is called once a glyph.
//   gfx2d::text_glyphs(x, y, s, style, ink) { g => g.offset.y = sin(t * 4.0 + g.byte * 0.5) * 3.0; };
fn text_glyphs<F>(x: f64, y: f64, s: const u8[:], style: TextStyle, c: Color) {
    let glows = glowing(style);
    held_glyphs.resize(0);
    place_glyphs(x, y, s, style) { byte, line, q, glow =>
        var e = GlyphEdit { byte: byte, line: line, color: c, glow: style.glow_color, .. };
        F(&e);
        var edited = q;
        var edited_glow = glow;
        if e.offset.x != 0.0 || e.offset.y != 0.0 || e.scale != 1.0 || e.turn != 0.0 {
            // About the glyph's middle: where its quad is centered. The
            // glow's offset is kept as it is, unturned.
            let cx = q.local.tx;
            let cy = q.local.ty;
            let change = mul(translation(cx + e.offset.x, cy + e.offset.y),
                             mul(rotation(e.turn), mul(scaling(e.scale), translation(-cx, -cy))));
            edited.local = mul(change, q.local);
            let o = style.glow_offset;
            edited_glow.local = mul(translation(o.x, o.y), mul(change, mul(translation(-o.x, -o.y), glow.local)));
        }
        if glows {
            if glow.flags != 0 { add_glyph(edited_glow, e.glow); }
            held_glyphs.push(HeldGlyph { edited, e.color });
        } else {
            add_glyph(edited, e.color);
        }
    };
    if glows { for h in held_glyphs { add_glyph(h.q, h.color); } }
}

// A glyph's quad, as place_glyphs gives it: its transform, flags, two
// geometry words, and a bitmap font's sheet, or none.
struct GlyphQuad { local: Affine, flags: u32, g1: float4, g2: float4, sheet: gfx::Texture }

// A glyph's quad added: from the atlas, or with a sheet, a bitmap font's
// cell as an image of it, nearest-sampled (g1 its half size and g2 its
// texels, local placing it).
fn add_glyph(q: GlyphQuad, c) {
    if q.sheet.id == 0 {
        add(KIND_GLYPH, q.flags, q.local, q.g1, q.g2, c);
        return;
    }
    add(KIND_RECT, 0, q.local, q.g1, no_radii(), cell_paint(q.sheet, q.local, q.g1, q.g2, c));
}

// A Color places the cell in the glyph's own space, in texels, as
// text_glyphs moves and turns it; a Paint in the space the text is drawn
// in, where its gradient is.
fn cell_paint(sheet: gfx::Texture, local: Affine, g1: float4, g2: float4, c: Color) -> Paint {
    image_paint(sheet, rect_of(0, 0, 2.0 * g1.x, 2.0 * g1.y), Rect { g2.x, g2.y, g2.z, g2.w }, true, FILTER_NEAREST, c)
}
fn cell_paint(sheet: gfx::Texture, local: Affine, g1: float4, g2: float4, c: Paint) -> Paint {
    image_paint(sheet, rect_of(local.tx - g1.x * local.a, local.ty - g1.y * local.d, 2.0 * g1.x * local.a,
                               2.0 * g1.y * local.d), Rect { g2.x, g2.y, g2.z, g2.w }, true, FILTER_NEAREST, c)
}

// A bitmap font's glyph placed on a line whose pen x 0 is at `left` and
// whose baseline is at `baseline`: its cell, a texel a pixel at the font's
// height and scaled by the size over it, its top the line's top (the
// baseline less the font's ascent) and its pen on whole pixels where the
// transform is plain. No sheet for a blank.
fn bitmap_quad(p: PlacedGlyph, left: f64, baseline: f64, style: TextStyle, m: Affine,
               plain: bool) -> gfx::Texture, Affine, float4, float4 {
    let sheet, g = bitmap_glyph(p.font, p.glyph);
    if g.w <= 0 || g.h <= 0 { return gfx::Texture { 0 }, IDENTITY, float4_0, float4_0; }
    let met = metrics_of(p.font);
    let k = style.size / met.units_per_em;
    var pen = left + p.x;
    var top = baseline - met.ascent * k;
    if plain {
        pen = (round(pen * m.a + m.tx) - m.tx) / m.a;
        top = (round(top * m.a + m.ty) - m.ty) / m.a;
    }
    let hw = g.w * 0.5;
    let hh = g.h * 0.5;
    let local = mul(translation(pen + hw * k, top + (g.top + hh) * k), scaling(k));
    return sheet, local, geom(hw, hh, 0.0, 0.0), geom(g.x, g.y, g.w, g.h);
}

// Each glyph of s as text draws it: where its character starts in s, its
// line, its quad, and its glow's (flags 0: none), for the block to add.
//
// A glow is the glyph's distance field drawn with FLAG_GLOW at
// glow_offset, its reach style.glow pixels: as far as the field reaches,
// GLYPH_PAD texels at BASE_SIZE, an eighth of the em, past which it is
// clamped. Small text's coverage glyphs glow from the distance glyph, its
// pen where theirs is; bitmap fonts' glyphs have no field, and no glow.
fn place_glyphs<F>(x: f64, y: f64, s: const u8[:], style: TextStyle) {
    guard drawing();
    let f = style_font(style);
    let lh = font_line_height(f, style.size) * style.line_spacing;
    layout(s, style);
    var baseline = first_baseline(y, laid_lines.len, style);
    // On whole pixels where nothing turns the text or scales it unevenly
    // (the base scale is allowed), so its horizontal strokes stay sharp.
    let m = current_transform();
    let plain = m.b == 0.0 && m.c == 0.0 && m.a == m.d && m.a > 0.0;
    let k = (style.size / BASE_SIZE) as f32;
    let stroke = style.outline > 0.0;
    // Small, so drawn from coverage glyphs rasterized at its size in pixels.
    let pixels = style.size * m.a;
    let small = plain && !stroke && pixels < small_text_size;
    let size_steps = if small { max(round(pixels * SIZE_STEPS), 1.0) as u64 } else { 0 };
    let glows = glowing(style);
    let reach = min((style.glow as f32) / k, GLYPH_PAD as f32);
    let none = GlyphQuad { IDENTITY, 0, float4_0, float4_0, gfx::Texture { 0 } };
    // The glow of the distance glyph whose pen is at (pen, line_y).
    fn glow_of(p: PlacedGlyph, pen: f64, line_y: f64, k: f32, reach: f32, style: TextStyle) -> GlyphQuad {
        let slot = glyph_slot(p.font, p.glyph);
        if slot.w <= 0 { return GlyphQuad { IDENTITY, 0, float4_0, float4_0, gfx::Texture { 0 } }; }
        let hw = slot.w * 0.5;
        let hh = slot.h * 0.5;
        let o = style.glow_offset;
        let local = mul(translation(pen + (slot.xoff + hw) * k + o.x, line_y + (slot.yoff + hh) * k + o.y),
                        scaling(k));
        GlyphQuad { local, FLAG_GLOW, geom(hw, hh, reach, 0.0), geom(slot.x, slot.y, slot.w, slot.h),
                    gfx::Texture { 0 } }
    }
    for l, li in laid_lines {
        let left = line_left(x, l.width, style);
        var line_y = baseline;
        if plain { line_y = (round(line_y * m.a + m.ty) - m.ty) / m.a; }
        for p in placed_glyphs[l.first..l.end] {
            if is_bitmap(p.font) {
                let sheet, local, g1, g2 = bitmap_quad(p, left, line_y, style, m, plain);
                if sheet.id != 0 { F(p.byte, li, GlyphQuad { local, 0, g1, g2, sheet }, none); }
                continue;
            }
            if small {
                // Each glyph's bitmap texel for pixel, its pen on the
                // nearest whole pixel, the quad placed in pixels and taken
                // back to the space the text is drawn in.
                let slot = glyph_slot(p.font, p.glyph, size_steps);
                if slot.w > 0 {
                    let pen_px = round((left + p.x) * m.a + m.tx);
                    let hw = slot.w * 0.5;
                    let hh = slot.h * 0.5;
                    let cx = pen_px + slot.xoff + hw;
                    let cy = round(line_y * m.a + m.ty) + slot.yoff + hh;
                    let local = mul(translation((cx - m.tx) / m.a, (cy - m.ty) / m.a), scaling(1.0 / m.a));
                    let glow = if glows { glow_of(p, (pen_px - m.tx) / m.a, line_y, k, reach, style) } else { none };
                    F(p.byte, li, GlyphQuad { local, FLAG_COVERAGE, geom(hw, hh, 0.0, 0.0),
                                              geom(slot.x, slot.y, slot.w, slot.h), gfx::Texture { 0 } }, glow);
                }
                continue;
            }
            let slot = glyph_slot(p.font, p.glyph);
            if slot.w > 0 {
                let hw = slot.w * 0.5;
                let hh = slot.h * 0.5;
                let local = mul(translation(left + p.x + (slot.xoff + hw) * k, line_y + (slot.yoff + hh) * k),
                                scaling(k));
                let glow = if glows { glow_of(p, left + p.x, line_y, k, reach, style) } else { none };
                F(p.byte, li, GlyphQuad { local, if stroke { FLAG_STROKE } else { 0 },
                                          geom(hw, hh, if stroke { (style.outline as f32) / k } else { 0.0 }, 0.0),
                                          geom(slot.x, slot.y, slot.w, slot.h), gfx::Texture { 0 } }, glow);
            }
        }
        baseline += lh;
    }
}
