// gfx2d's text drawn headless and read back: where its ink lands against
// what measure_text says, alignment and baselines, outlines, a gradient
// across text, turned text, glyphs shared across sizes in the atlas, and
// glyphs each changed by text_glyphs.
import std;
import vec;
import math;
import gfx;
import gfx2d from "../..";

let W = 256;
let H = 128;

var target: gfx::Texture;
var px: u8[>..] = [];

// The bounds of the ink (any pixel not white) drawn by the block on white:
// x0, y0, x1, y1, and how many pixels.
struct Box { x: i64, y: i64, z: i64, w: i64 }

fn ink<F>() -> Box, i64 {
    gfx2d::draw_into(target, gfx2d::WHITE) { F(); };
    px = gfx::read_pixels(target);
    var b = Box { W, H, -1, -1 };
    var n = 0;
    for y in H {
        for x in W {
            let i = (y * W + x) * 4;
            if px[i] < 250 || px[i + 1] < 250 || px[i + 2] < 250 {
                b = Box { min(b.x, x), min(b.y, y), max(b.z, x), max(b.w, y) };
                n++;
            }
        }
    }
    return b, n;
}

fn main() {
    guard gfx::open_headless(W, H) else {
        print("gfx: ", gfx::error());
        return;
    }
    target = gfx::render_target(W, H, gfx::RGBA8);
    let black = gfx2d::BLACK;

    // The ink is inside the measured box (a pixel of antialiasing aside),
    // and fills most of its width.
    let size = gfx2d::measure_text("Hello, world", 32);
    let b, n = ink() { gfx2d::text(10, 10, "Hello, world", 32, black); };
    print("ink: ", n > 500, "; inside the box: ", b.x >= 9 && b.y >= 9 && b.z <= 10 + size.x + 1 &&
          b.w <= 10 + size.y + 1, "; most of its width: ", b.z - b.x > size.x * 0.9);

    // Centered on x 128; right-aligned to x 246.
    let cb, cn = ink() {
        gfx2d::text(128, 10, "centered", gfx2d::TextStyle { size: 24, align: gfx2d::ALIGN_CENTER }, black);
    };
    print("centered: ", abs((cb.x + cb.z) / 2.0 - 128) <= 2);
    let rb, rn = ink() {
        gfx2d::text(246, 10, "right", gfx2d::TextStyle { size: 24, align: gfx2d::ALIGN_RIGHT }, black);
    };
    print("right-aligned: ", abs(rb.z - 246) <= 3);
    // With a wrap width, aligned within the box from x to x + wrap_width.
    let wc, wcn = ink() {
        gfx2d::text(20, 10, "aa bb", gfx2d::TextStyle { size: 24, align: gfx2d::ALIGN_CENTER, wrap_width: 200 }, black);
    };
    let wr, wrn = ink() {
        gfx2d::text(20, 10, "aa bb", gfx2d::TextStyle { size: 24, align: gfx2d::ALIGN_RIGHT, wrap_width: 200 }, black);
    };
    print("in the wrap box: centered ", abs((wc.x + wc.z) / 2.0 - 120) <= 2, ", right-aligned ", abs(wr.z - 220) <= 3);

    // Baselines: at the alphabetic baseline, letters without descenders sit
    // just above y; at the middle, the ink straddles it; at the bottom, it is
    // all above.
    let ab, an = ink() {
        gfx2d::text(10, 80, "Hxe", gfx2d::TextStyle { size: 40, baseline: gfx2d::BASELINE_ALPHABETIC }, black);
    };
    print("alphabetic: the ink ends at y 80 ", abs(ab.w - 80) <= 1);
    let mb, mn = ink() {
        gfx2d::text(10, 64, "Hxe", gfx2d::TextStyle { size: 40, baseline: gfx2d::BASELINE_MIDDLE }, black);
    };
    print("middle: straddles ", mb.y < 64 && mb.w > 64);
    let bb, bn = ink() {
        gfx2d::text(10, 100, "Hxe", gfx2d::TextStyle { size: 40, baseline: gfx2d::BASELINE_BOTTOM }, black);
    };
    print("bottom: above ", bb.w <= 100);

    // text_bounds: in each alignment and baseline, every pixel of ink is
    // inside the bounds (a pixel of antialiasing aside), they are no more
    // than a side bearing (and that pixel) wider than the ink, and a line
    // height high for each line.
    let two = "Hgjy\nfx";
    let style24 = gfx2d::TextStyle { size: 24 };
    let f = gfx2d::default_font();
    let k = 24.0 / gfx2d::metrics_of(f).units_per_em;
    var bearing = 0.0;
    for c in two {
        if c == '\n' { continue; }
        var gm = gfx2d::GlyphMetrics { 0, 0, 0, 0, 0, 0 };
        gfx2d::glyph_info_into(f, gfx2d::glyph_index(f, c), gm);
        bearing = max(bearing, max(gm.lsb, gm.advance - gm.x1) * k);
    }
    var inside = 0;
    var tight = 0;
    var cases = 0;
    for align in [gfx2d::ALIGN_LEFT, gfx2d::ALIGN_CENTER, gfx2d::ALIGN_RIGHT] {
        for baseline in [gfx2d::BASELINE_TOP, gfx2d::BASELINE_MIDDLE, gfx2d::BASELINE_ALPHABETIC, gfx2d::BASELINE_BOTTOM] {
            let st = gfx2d::TextStyle { size: 24, align: align as i32, baseline: baseline as i32 };
            let r = gfx2d::text_bounds(128, 64, two, st);
            let ib, inn = ink() { gfx2d::text(128, 64, two, st, black); };
            cases++;
            // Pixel x covers [x, x + 1).
            if ib.x >= r.x - 1 && ib.z + 1 <= r.x + r.w + 1 && ib.y >= r.y - 1 && ib.w + 1 <= r.y + r.h + 1 { inside++; }
            if ib.x - r.x <= bearing + 1 && r.x + r.w - (ib.z + 1) <= bearing + 1 { tight++; }
        }
    }
    let r2 = gfx2d::text_bounds(0, 0, two, style24);
    let m2 = gfx2d::measure_text(two, style24);
    print("text_bounds: ink inside ", inside, " of ", cases, ", within a side bearing ", tight, " of ", cases,
          "; as measure_text ", r2.w == m2.x && r2.h == m2.y, ", two line heights ",
          abs(r2.h - 2 * gfx2d::font_line_height(f, 24)) < 0.001);

    // An outline of glyphs whose strokes are wider than it covers less than
    // they do, around the same place.
    let ob, on = ink() {
        gfx2d::text(10, 0, "OIO", gfx2d::TextStyle { size: 96, outline: 1 }, black);
    };
    let fb, fn_ = ink() { gfx2d::text(10, 0, "OIO", 96, black); };
    print("outline: less ink ", on < fn_, ", same place ", abs(ob.x - fb.x) <= 2 && abs(ob.z - fb.z) <= 2);

    // A gradient across the text: red at its left, blue at its right.
    gfx2d::draw_into(target, gfx2d::WHITE) {
        gfx2d::text(10, 10, "IIIIIIIIIIIIIIIIIIII", 48, gfx2d::linear(10, 0, 230, 0, gfx2d::RED, gfx2d::BLUE));
    };
    px = gfx::read_pixels(target);
    var left = Box { 0, 0, 0, 0 };
    var right = Box { 0, 0, 0, 0 };
    for y in H {
        for x in W {
            let i = (y * W + x) * 4;
            if px[i] < 250 || px[i + 2] < 250 {
                if x < 60 && px[i] > px[i + 2] { left.x++; }
                if x < 60 { left.y++; }
                if x > 180 && px[i + 2] > px[i] { right.x++; }
                if x > 180 { right.y++; }
            }
        }
    }
    print("gradient: red on the left ", left.x * 10 > left.y * 9, ", blue on the right ", right.x * 10 > right.y * 9);

    // Turned a quarter, a line of text stands up.
    let tb, tn = ink() {
        gfx2d::translate(128, 10) { gfx2d::rotate(PI / 2) { gfx2d::text(0, 0, "standing", 16, black); }; };
    };
    print("turned: taller than wide ", tb.w - tb.y > (tb.z - tb.x) * 2);

    // A glyph is rasterized once, whatever size it is drawn at, from the
    // smallest drawn from its distance field up.
    let before = gfx2d::glyph_count;
    gfx2d::draw_into(target, gfx2d::WHITE) {
        for k in 3..9 { gfx2d::text(0, 0, "QQQQ", k * 6, black); }
    };
    print("one Q in the atlas for 24 drawn: ", gfx2d::glyph_count - before);
    // Smaller, once for each size in pixels: at 24 scaled by half, the same
    // glyph as at 12; turned, the distance field's again.
    let small_before = gfx2d::glyph_count;
    gfx2d::draw_into(target, gfx2d::WHITE) {
        gfx2d::text(0, 0, "QQ", 10, black);
        gfx2d::text(0, 20, "QQ", 12, black);
        gfx2d::scale(0.5) { gfx2d::text(0, 80, "QQ", 24, black); };
        gfx2d::translate(100, 50) { gfx2d::rotate(0.5) { gfx2d::text(0, 0, "QQ", 12, black); }; };
    };
    print("small Qs: ", gfx2d::glyph_count - small_before, " more, for 10 px and 12 px");
    // What counts as small is the program's to say.
    let raised_before = gfx2d::glyph_count;
    gfx2d::set_small_text_size(40);
    gfx2d::draw_into(target, gfx2d::WHITE) {
        gfx2d::text(0, 0, "QQ", 26, black);
        gfx2d::text(0, 50, "QQ", 40, black);
    };
    gfx2d::set_small_text_size(gfx2d::SMALL_TEXT_SIZE);
    print("small up to 40 px: ", gfx2d::glyph_count - raised_before, " more, for 26 px");

    // Small text is drawn from glyphs rasterized at its size: pixel for
    // pixel what stb_truetype rasterizes at 12 px, each glyph at its pen
    // rounded to a whole pixel, on the baseline rounded to one.
    let s12 = "Hello, small world!";
    let st12 = gfx2d::TextStyle { size: 12 };
    gfx2d::draw_into(target, gfx2d::WHITE) { gfx2d::text(10.3, 20.6, s12, st12, black); };
    px = gfx::read_pixels(target);
    var white: f64[>..] = [];
    white.resize(W * H, 1.0);
    gfx2d::layout(s12, st12);
    let base12 = round(gfx2d::first_baseline(20.6, 1, st12));
    var bitmap: u8[>..] = [];
    bitmap.resize(64 * 64, 0);
    var glyphs12 = 0;
    for p in gfx2d::placed_glyphs {
        var info = gfx2d::GlyphBitmap { 0, 0, 0, 0 };
        let scale = (12.0 / gfx2d::metrics_of(p.font).units_per_em) as f32;
        if !gfx2d::glyph_coverage(p.font, p.glyph, scale, bitmap, info) || info.w == 0 { continue; }
        glyphs12++;
        let ox = round(10.3 + p.x) as i64 + info.xoff;
        let oy = base12 as i64 + info.yoff;
        for r in info.h {
            for c in info.w {
                let i = (oy + r) * W + ox + c;
                white[i] *= 1.0 - bitmap[r * info.w + c] / 255.0;
            }
        }
    }
    var off = 0;
    var inked = 0;
    for i in W * H {
        let want = white[i] * 255.0;
        if want < 250 { inked++; }
        for ch in 3 {
            let diff = abs(px[i * 4 + ch] - want);
            if diff > 1.0 { off++; }
        }
    }
    print("12 px as stb rasterizes it: ", glyphs12, " glyphs, ", inked > 200, " inked, ", off,
          " channels more than 1 off");
    // Spaces take room but draw nothing.
    let sb, sn = ink() { gfx2d::text(10, 10, "    ", 32, black); };
    print("spaces: ", sn, " pixels of ink");
    // text_glyphs: unchanged, as text draws it; one glyph moved down, one
    // scaled up, one recolored, each where its byte says.
    let style = gfx2d::TextStyle { size: 32, .. };
    let pb, pn = ink() { gfx2d::text(10, 10, "MMM", style, black); };
    let gb, gn = ink() { gfx2d::text_glyphs(10, 10, "MMM", style, black) { g => }; };
    let mb, mn = ink() { gfx2d::text_glyphs(10, 10, "MMM", style, black) { g => if g.byte == 1 { g.offset.y = 30.0; } }; };
    let zb, zn = ink() { gfx2d::text_glyphs(10, 10, "MMM", style, black) { g => if g.byte == 2 { g.scale = 2.0; } }; };
    gfx2d::draw_into(target, gfx2d::WHITE) {
        gfx2d::text_glyphs(10, 10, "MMM", style, black) { g => if g.byte == 0 { g.color = gfx2d::rgb(0xFF0000); } };
    };
    px = gfx::read_pixels(target);
    var reds = 0;
    var blacks = 0;
    for i in W * H {
        if px[i * 4] > 200 && px[i * 4 + 1] < 60 { reds++; }
        if px[i * 4] < 60 && px[i * 4 + 1] < 60 { blacks++; }
    }
    print("text_glyphs: unchanged as text ", gb == pb && gn == pn, "; one moved down ", mb.w > pb.w + 25, " ", mn == pn,
          "; one scaled ", zn > pn + pn / 3, "; one recolored ", reds > pn / 5, ", the others not ", blacks > reds);
    gfx::close();
}
