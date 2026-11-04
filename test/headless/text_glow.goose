// gfx2d's text glow and soft shadow drawn headless and read back: a glow
// falls off from the glyph's edge to its reach and leaves the glyph its
// color; an offset glow is the halo moved; a letter's shadow is under its
// neighbor, not over it; small text glows; the reach is clamped to an
// eighth of the em; text_glyphs moves and colors a glyph's glow with it.
import std;
import vec;
import math;
import gfx;
import gfx2d from "../..";

let W = 128;

var target: gfx::Texture;
var px: u8[>..] = [];

fn draw<F>() {
    gfx2d::draw_into(target, gfx2d::BLACK) { F(); };
    px = gfx::read_pixels(target);
}
fn ch(x: i64, y: i64, c: i64) -> i64 { px[(y * W + x) * 4 + c] }

// The row through the middle of the glyph's core (green at full), and the
// first column right of it where the glyph is less than half: its edge.
fn core_row() -> i64 {
    var lo = W;
    var hi = -1;
    for y in W { for x in W { if ch(x, y, 1) >= 250 { lo = min(lo, y); hi = max(hi, y); } } }
    (lo + hi) / 2
}
fn right_edge(y: i64) -> i64 {
    var last = -1;
    for x in W { if ch(x, y, 1) >= 128 { last = x; } }
    last + 1
}
// Whether red falls off monotonically from x0 rightward along row y, and
// is 0 from x0 + reach on.
fn falls_off(y: i64, x0: i64, reach: i64) -> bool, bool {
    var mono = true;
    for x in x0..x0 + reach { if ch(x + 1, y, 0) > ch(x, y, 0) { mono = false; } }
    var gone = true;
    for x in x0 + reach..W { if ch(x, y, 0) != 0 { gone = false; } }
    return mono, gone;
}
fn biggest_difference(a: const u8[:], b: const u8[:], dx: i64, dy: i64) -> i64 {
    var worst = 0;
    for y in W { for x in W {
        let sx = x - dx;
        let sy = y - dy;
        if sx < 0 || sy < 0 || sx >= W || sy >= W { continue; }
        for c in 4 {
            let va: i64 = a[(y * W + x) * 4 + c];
            let vb: i64 = b[(sy * W + sx) * 4 + c];
            worst = max(worst, abs(va - vb));
        }
    } }
    worst
}

fn main() {
    guard gfx::open_headless(W, W) else {
        print("gfx: ", gfx::error());
        return;
    }
    target = gfx::render_target(W, W, gfx::RGBA8);
    let halo = gfx2d::TextStyle { size: 32, glow: 4, glow_color: gfx2d::RED };

    // A halo: red falling off from the edge of a green I to 4 px (and a
    // pixel of the edge's antialiasing), none past it; the I green.
    draw() { gfx2d::text(40, 30, "I", halo, gfx2d::LIME); };
    let draws = gfx2d::stats().draws;
    let row = core_row();
    let edge = right_edge(row);
    let mono, gone = falls_off(row, edge, 6);
    var red_on_core = 0;
    for y in W { for x in W { if ch(x, y, 1) == 255 && ch(x, y, 0) > 0 { red_on_core++; } } }
    print("halo: falls off ", mono, ", none past the reach ", gone, ", glowing at the edge ", ch(edge, row, 0) > 100,
          ", the glyph's own pixels red ", red_on_core, "; ", draws, " draw");

    // An offset glow is the halo moved by the offset, to a level.
    let glow_only = gfx2d::TextStyle { size: 32, glow: 4, glow_color: gfx2d::RED };
    draw() { gfx2d::text(40, 30, "I", glow_only, gfx2d::TRANSPARENT); };
    let alone = copy(px);
    draw() {
        gfx2d::text(40, 30, "I", gfx2d::TextStyle { size: 32, glow: 4, glow_color: gfx2d::RED,
                                                    glow_offset: float2 { 10, 8 } }, gfx2d::TRANSPARENT);
    };
    print("offset: the halo moved, within ", biggest_difference(px, alone, 10, 8));

    // A letter's shadow under its neighbor: with the shadow cast left, onto
    // the letter before, the first l's stem (its pixels fully covered)
    // stays white where the second l's shadow falls on it, and the first
    // l's own shadow shows left of it. Drawn glyph after glyph, the second
    // shadow would be over the first l.
    draw() { gfx2d::text(20, 30, "ll", 32, gfx2d::WHITE); };
    let unshadowed = copy(px);
    let r = core_row();
    var starts: i64[>..] = [];
    for x in 1..W { if ch(x, r, 1) >= 250 && ch(x - 1, r, 1) < 250 { starts.push(x); } }
    let d = starts[1] - starts[0];
    draw() {
        gfx2d::text(20, 30, "ll", gfx2d::TextStyle { size: 32, glow: 2, glow_color: gfx2d::BLUE,
                                                     glow_offset: float2 { -d, 0 } }, gfx2d::WHITE);
    };
    var covered = 0;
    for x in starts[0]..starts[0] + d / 2 {
        if unshadowed[(r * W + x) * 4] == 255 && (ch(x, r, 0) != 255 || ch(x, r, 2) != 255) { covered++; }
    }
    print("shadow: ", starts.len, " stems ", d, " apart; the first stem shadowed ", covered,
          ", its own shadow left of it ", ch(starts[0] - d + 1, r, 2) > 100 && ch(starts[0] - d + 1, r, 0) == 0);

    // Small text (coverage glyphs) glows from the distance glyph, under it.
    draw() { gfx2d::text(20, 30, "Glow", 12, gfx2d::LIME); };
    let plain = copy(px);
    draw() { gfx2d::text(20, 30, "Glow", gfx2d::TextStyle { size: 12, glow: 2, glow_color: gfx2d::RED }, gfx2d::LIME); };
    var kept = true;
    var reds = 0;
    for i in W * W {
        if plain[i * 4 + 1] == 255 && (px[i * 4 + 1] != 255 || px[i * 4] != 0) { kept = false; }
        if px[i * 4] > 0 && plain[i * 4 + 1] == 0 { reds++; }
    }
    print("small: its glyphs' full pixels kept ", kept, ", glowing around them ", reds > 50);

    // The reach is clamped to an eighth of the em: 4 px at 32.
    draw() { gfx2d::text(40, 30, "I", gfx2d::TextStyle { size: 32, glow: 100, glow_color: gfx2d::RED }, gfx2d::LIME); };
    let wide_mono, wide_gone = falls_off(row, edge, 6);
    print("clamped: falls off ", wide_mono, ", none past 4 px ", wide_gone);

    // text_glyphs moves a glyph's glow with it, and colors it.
    draw() {
        gfx2d::text_glyphs(40, 30, "I", glow_only, gfx2d::TRANSPARENT) { g => g.offset.y = 6; };
    };
    let moved = biggest_difference(px, alone, 0, 6);
    draw() {
        gfx2d::text_glyphs(40, 30, "I", glow_only, gfx2d::TRANSPARENT) { g => g.glow = gfx2d::BLUE; };
    };
    print("text_glyphs: the glow moved with its glyph, within ", moved, "; colored blue ",
          ch(edge, row, 2) > 100 && ch(edge, row, 0) == 0);
    gfx::close();
}
