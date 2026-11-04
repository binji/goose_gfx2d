// gfx2d's bitmap fonts drawn headless and read back: a 3x5 sheet of digits
// in 4x6 cells, under pixel_canvas and in the target, scaled; each glyph's
// cell lands on exactly its pixels, measuring is the cells' widths,
// alignment and wrapping work, a character not in the sheet is blank; a
// proportional sheet, a fallback, a gradient, text_glyphs, and a release.
import std;
import vec;
import math;
import gfx;
import gfx2d from "../..";

let W = 128;
let C = 64;                 // the canvas, drawn 2x into the target

var target: gfx::Texture;
var px: u8[>..] = [];

// The digits and a colon, 3x5, a row of three bits each, top first.
let GLYPHS = "0123456789:";
let MASKS = ["111101101101111", "010110010010111", "111001111100111", "111001111001111", "101101111001001",
             "111100111001111", "111100111101111", "111001001001001", "111101111101111", "111101111001111",
             "000010000010000"];
fn lit(glyph: i64, x: i64, y: i64) -> bool { x < 3 && y < 5 && MASKS[glyph][y * 3 + x] == '1' }

// What a canvas should hold: white where s's glyphs are lit, each a cell
// of 4 x 6 texels `k` pixels each, from (x, y); a character not a digit
// or a colon blank.
fn expect(img: bool[>..]&, w: i64, s: const u8[:], x: i64, y: i64, k: i64) {
    for i in s.len {
        var g = -1;
        for j in GLYPHS.len { if GLYPHS[j] == s[i] { g = j; } }
        if g < 0 { continue; }
        for ty in 6 { for tx in 4 {
            if !lit(g, tx, ty) { continue; }
            for dy in k { for dx in k {
                let px_x = x + (i * 4 + tx) * k + dx;
                let px_y = y + ty * k + dy;
                if px_x >= 0 && px_x < w && px_y >= 0 && px_y < w { img[px_y * w + px_x] = true; }
            } }
        } }
    }
}
fn blank(w: i64) -> bool[>..] {
    var img: bool[>..] = [];
    img.resize(w * w, false);
    img
}

// Pixels of the canvas (read at the target's pixel for its top left) or of
// the target that are not what `want` says: white where true, black
// elsewhere.
fn wrong_canvas(want: const bool[:]) -> i64 {
    var n = 0;
    for y in C { for x in C {
        let v = px[((2 * y) * W + 2 * x) * 4];
        if (v == 255) != want[y * C + x] || (v != 255 && v != 0) { n++; }
    } }
    n
}
fn wrong_target(want: const bool[:]) -> i64 {
    var n = 0;
    for i in W * W {
        let v = px[i * 4];
        if (v == 255) != want[i] || (v != 255 && v != 0) { n++; }
    }
    n
}
fn on_canvas<F>() {
    gfx2d::draw_into(target, gfx2d::BLACK) { gfx2d::pixel_canvas(C, C, gfx2d::BLACK) { F(); }; };
    px = gfx::read_pixels(target);
}

fn main() {
    guard gfx::open_headless(W, W) else {
        print("gfx: ", gfx::error());
        return;
    }
    target = gfx::render_target(W, W, gfx::RGBA8);

    // The sheet: 6 cells across, 2 down, white where lit.
    let sw = 24;
    let sh = 12;
    var texels: u8[>..] = [];
    texels.resize(sw * sh * 4, 0);
    for g in GLYPHS.len {
        let cx = (g % 6) * 4;
        let cy = (g / 6) * 6;
        for y in 6 { for x in 4 {
            if lit(g, x, y) {
                let i = ((cy + y) * sw + cx + x) * 4;
                for c in 4 { texels[i + c] = 255; }
            }
        } }
    }
    let sheet = gfx::texture2d(sw, sh);
    gfx::update_texture(sheet, texels);
    let font = gfx2d::bitmap_font(sheet, 4, 6, GLYPHS);
    let style = gfx2d::TextStyle { font: font, size: 6 };
    let white = gfx2d::WHITE;

    // Every glyph, both rows of the sheet, a texel a canvas pixel.
    on_canvas() { gfx2d::text(3, 2, "0123456789:", style, white); };
    var want = blank(C);
    expect(want, C, "0123456789:", 3, 2, 1);
    print("each cell under pixel_canvas: ", wrong_canvas(want), " pixels wrong, ", gfx2d::stats().draws, " draws");

    // Measured as the cells; the metrics are the cell's.
    let m = gfx2d::measure_text("0123", style);
    print("measure: ", m.x, " x ", m.y, "; ascent ", gfx2d::font_ascent(font, 6), " descent ",
          gfx2d::font_descent(font, 6), " at 12 ", gfx2d::measure_text("0123", gfx2d::TextStyle { font: font, size: 12 }).x);

    // Twice the cell height in the target, antialiasing on, and at a
    // fractional position: on whole pixels, two by two.
    gfx2d::draw_into(target, gfx2d::BLACK) {
        gfx2d::text(10.3, 20.6, "8:5", gfx2d::TextStyle { font: font, size: 12 }, white);
    };
    px = gfx::read_pixels(target);
    var big = blank(W);
    expect(big, W, "8:5", 10, 21, 2);
    print("scaled 2x in the target: ", wrong_target(big), " pixels wrong");

    // Alignment, the baselines, and wrapping at the blank a space is.
    on_canvas() {
        gfx2d::text(60, 2, "42", gfx2d::TextStyle { font: font, size: 6, align: gfx2d::ALIGN_RIGHT as i32 }, white);
        gfx2d::text(32, 10, "123", gfx2d::TextStyle { font: font, size: 6, align: gfx2d::ALIGN_CENTER as i32 }, white);
        gfx2d::text(2, 30, "7", gfx2d::TextStyle { font: font, size: 6, baseline: gfx2d::BASELINE_ALPHABETIC as i32 }, white);
        gfx2d::text(2, 40, "12 34 56", gfx2d::TextStyle { font: font, size: 6, wrap_width: 20 }, white);
    };
    want = blank(C);
    expect(want, C, "42", 52, 2, 1);
    expect(want, C, "123", 26, 10, 1);
    expect(want, C, "7", 2, 24, 1);
    expect(want, C, "12 34", 2, 40, 1);
    expect(want, C, "56", 2, 46, 1);
    let rows = gfx2d::break_lines("12 34 56", gfx2d::TextStyle { font: font, size: 6, wrap_width: 20 });
    print("aligned, on the baseline and wrapped: ", wrong_canvas(want), " pixels wrong; ", rows.len, " rows, ",
          rows[0].width, " wide");

    // A character not in the sheet: a blank cell.
    on_canvas() { gfx2d::text(2, 2, "1A2", style, white); };
    want = blank(C);
    expect(want, C, "1A2", 2, 2, 1);
    print("missing: ", wrong_canvas(want), " pixels wrong, measured ", gfx2d::measure_text("1A2", style).x);

    // A proportional sheet: a narrow 1 (its 3 columns' middle one, and an
    // advance of 2), placed glyph by glyph, and no space in it.
    let narrow = gfx2d::bitmap_font(sheet, [gfx2d::BitmapGlyph { ch: '1', x: 5, y: 0, w: 1, h: 5, advance: 2 },
                                            gfx2d::BitmapGlyph { ch: '7', x: 4, y: 6, w: 3, h: 5, advance: 4 }]);
    let ns = gfx2d::TextStyle { font: narrow, size: 5 };
    print("proportional: ", gfx2d::measure_text("117", ns).x, " wide, ", gfx2d::measure_text("1 7", ns).x,
          " with a space of half its height, ", gfx2d::font_line_height(narrow, 5), " high");

    // Characters the sheet lacks from a fallback font: drawn, from the atlas.
    let both = gfx2d::bitmap_font(sheet, 4, 6, GLYPHS);
    gfx2d::add_fallback(both, gfx2d::builtin());
    on_canvas() { gfx2d::text(2, 2, "1x", gfx2d::TextStyle { font: both, size: 6 }, white); };
    var ink = 0;
    for y in 8 { for x in 6..16 { if px[((2 * y) * W + 2 * x) * 4] > 0 { ink++; } } }
    print("fallback: ink past the cell ", ink > 0, ", wider than one ", gfx2d::measure_text("1x", gfx2d::TextStyle { font: both, size: 6 }).x > 4);

    // A gradient paints across the text; text_glyphs moves its glyphs.
    on_canvas() {
        gfx2d::text(2, 2, "8888888888", style,
                    gfx2d::linear(2, 0, 42, 0, gfx2d::rgb(0x000000), gfx2d::rgb(0xFFFFFF)));
    };
    let left = px[((2 * 2) * W + 2 * 2) * 4];
    let right = px[((2 * 2) * W + 2 * 38) * 4];
    print("gradient: dark at the left ", left < 40, ", bright at the right ", right > 200);
    on_canvas() {
        gfx2d::text_glyphs(2, 2, "123", style, white) { g => if g.byte == 1 { g.offset.y = 3; g.color = gfx2d::RED; } };
    };
    // White where 1 and 3 are, red where the 2 is, 3 pixels lower.
    var whites = blank(C);
    expect(whites, C, "1 3", 2, 2, 1);
    var reds = blank(C);
    expect(reds, C, " 2", 2, 5, 1);
    var off = 0;
    for y in C { for x in C {
        let i = ((2 * y) * W + 2 * x) * 4;
        let is_white = px[i] == 255 && px[i + 1] == 255;
        let is_red = px[i] == 255 && px[i + 1] == 0;
        let is_black = px[i] == 0 && px[i + 1] == 0;
        let want_white = whites[y * C + x];
        let want_red = reds[y * C + x];
        if is_white != want_white || is_red != want_red || is_black != (!want_white && !want_red) { off++; }
    } }
    print("text_glyphs, the 2 moved down 3 and red: ", off, " pixels wrong");

    // Released, its glyphs go; a font made after it still draws.
    gfx2d::release(font);
    gfx2d::release(narrow);
    on_canvas() { gfx2d::text(3, 2, "0123456789:", gfx2d::TextStyle { font: both, size: 6 }, white); };
    want = blank(C);
    expect(want, C, "0123456789:", 3, 2, 1);
    print("after a release: ", wrong_canvas(want), " pixels wrong, ", gfx2d::bitmap_glyphs.len, " glyphs kept");
    gfx::close();
}
