// gfx2d's text without a GPU: the built-in font and its metrics, UTF-8,
// glyphs and kerning, measuring, wrapping and alignment's line widths, and
// fallback fonts. Widths are rounded to a hundredth of a pixel.
import std;
import vec;
import math;
import gfx2d from "../..";

fn r(x: f64) -> f64 { round(x * 100) / 100 }

fn main() {
    let f = gfx2d::default_font();
    print("built-in: valid ", gfx2d::is_valid(f), ", metrics ", gfx2d::metrics_of(f));
    print("at 32px: ascent ", r(gfx2d::font_ascent(f, 32)), ", descent ", r(gfx2d::font_descent(f, 32)),
          ", line height ", r(gfx2d::font_line_height(f, 32)));

    // UTF-8: one to four bytes, and bytes that begin nothing.
    let s = "aé—😀";
    var cps: u32[>..] = [];
    var i = 0;
    while i < s.len {
        let cp, next = gfx2d::decode_utf8(s, i);
        cps.push(cp);
        i = next;
    }
    print("decoded: ", cps);
    let bad: u8[4] = [0x61, 0xC3, 0x28, 0xFF];
    cps.resize(0);
    i = 0;
    while i < bad.len {
        let cp, next = gfx2d::decode_utf8(bad, i);
        cps.push(cp);
        i = next;
    }
    print("invalid: ", cps);

    // Glyphs: the font has Latin, not CJK.
    print("glyphs: A ", gfx2d::glyph_index(f, 'A') != 0, ", é ", gfx2d::glyph_index(f, 0xE9) != 0,
          ", 中 ", gfx2d::glyph_index(f, 0x4E2D) != 0);
    // Kerning pulls A and V together.
    let a = gfx2d::glyph_index(f, 'A');
    let v = gfx2d::glyph_index(f, 'V');
    print("kerning AV: ", gfx2d::kern(f, a, v) < 0, ", AA: ", gfx2d::kern(f, a, a));

    // Measuring.
    let one = gfx2d::measure_text("Hello", 32);
    let two = gfx2d::measure_text("Hello\nworld", 32);
    print("Hello at 32: ", r(one.x), " x ", r(one.y), "; two lines: ", r(two.y), " high");
    print("twice the size, twice as wide: ", r(gfx2d::measure_text("Hello", 64).x) == r(2 * one.x));
    let av = gfx2d::measure_text("AV", 32).x;
    let a_alone = gfx2d::measure_text("A", 32).x;
    let v_alone = gfx2d::measure_text("V", 32).x;
    print("AV narrower than A and V: ", av < a_alone + v_alone);
    let spaced = gfx2d::measure_text("Hello", gfx2d::TextStyle { size: 32, letter_spacing: 2 }).x;
    print("letter spacing adds 4 x 2: ", r(spaced - one.x));
    print("empty: ", gfx2d::measure_text("", 32));

    // Wrapping at spaces, to fit.
    let style = gfx2d::TextStyle { size: 16, wrap_width: 100 };
    let text = "the quick brown fox jumps over the lazy dog";
    var lines: u8[][>..] = [];
    gfx2d::each_line(text, style) { from, to => lines.push(text[from..to]); };
    print("wrapped: ", lines.len, " lines: ", lines);
    var fits = true;
    for line in lines {
        if gfx2d::line_width(line, 0, line.len, style) > 100 { fits = false; }
    }
    print("each fits: ", fits, "; measured height ", r(gfx2d::measure_text(text, style).y), " = ",
          lines.len, " x ", r(gfx2d::font_line_height(f, 16)));
    // A long paragraph, greedily: every line fits, and none could take the
    // next line's first word too.
    var para: u8[>..] = [];
    for k in 30 { para.append("Sphinx of black quartz, judge my vow; waltz, nymph, for quick jigs vex Bud. "); }
    let narrow = gfx2d::TextStyle { size: 15, wrap_width: 230, letter_spacing: 0.5 };
    var starts: i64[>..] = [];
    var ends: i64[>..] = [];
    gfx2d::each_line(para, narrow) { from, to => starts.push(from); ends.push(to); };
    var greedy = true;
    for k in starts.len {
        if gfx2d::line_width(para, starts[k], ends[k], narrow) > 230 { greedy = false; }
        if k + 1 < starts.len {
            var next_end = starts[k + 1];
            while next_end < para.len && para[next_end] != ' ' { next_end++; }
            if gfx2d::line_width(para, starts[k], next_end, narrow) <= 230 { greedy = false; }
        }
    }
    print("long paragraph: ", starts.len, " lines, each full and fitting ", greedy);
    var long_word: u8[>..] = [];
    gfx2d::each_line("a supercalifragilistic b", gfx2d::TextStyle { size: 16, wrap_width: 30 }) { from, to =>
        long_word.append(str(to - from, " "));
    };
    print("a word wider than the wrap: line lengths ", long_word);

    // break_lines: the rows text draws. With a wrap width they agree with
    // layout's lines, bytes and widths; each is no wider than the wrap
    // unless it is one word; and each row's next is where the next starts.
    fn rows_ok(s: const u8[:], st: gfx2d::TextStyle) -> bool {
        let rows = gfx2d::break_lines(s, st);
        gfx2d::layout(s, st);
        if rows.len != gfx2d::laid_lines.len { return false; }
        for row, k in rows {
            let l = gfx2d::laid_lines[k];
            if row.start != l.from || row.end != l.to || row.width != l.width { return false; }
            let next = if k + 1 < rows.len { rows[k + 1].start } else { s.len };
            if row.next != next { return false; }
            var one_word = true;
            for c in s[row.start..row.end] { if c == ' ' { one_word = false; } }
            if st.wrap_width > 0.0 && row.width > st.wrap_width && !one_word { return false; }
        }
        true
    }
    print("break_lines agrees with layout: wrapped ", rows_ok(text, style), ", paragraph ", rows_ok(para, narrow),
          ", unwrapped ", rows_ok("one\ntwo  \n\n  three", gfx2d::TextStyle { size: 32 }), ", a long word ",
          rows_ok("a supercalifragilistic b", gfx2d::TextStyle { size: 16, wrap_width: 30 }));
    fn rows_of(s: const u8[:], st: gfx2d::TextStyle) -> u8[] {
        var out: u8[>..] = [];
        for row in gfx2d::break_lines(s, st) { out.append(str(" ", row.start, "-", row.end, ">", row.next)); }
        out
    }
    // Newlines end rows (an empty one between two), and without a wrap a
    // row keeps its spaces; with one, a run of spaces where a row breaks is
    // on neither row, and one at a row's start is on it.
    let word_wide = gfx2d::TextStyle { size: 16, wrap_width: 40 };
    print("rows: newlines", rows_of("x\n\ny\n", gfx2d::TextStyle { size: 32 }), "; spaces kept", rows_of("x  \n  y", gfx2d::TextStyle { size: 32 }),
          "; a break at a run of spaces", rows_of("aaa    bbb", word_wide), "; leading spaces",
          rows_of("  aaa bbb", word_wide), "; empty", rows_of("", gfx2d::TextStyle { size: 32 }));

    // Glyph positions: one for each character as drawn, with its byte, its
    // pen, and a stretch of the line; the stretches meet, rise, and end at
    // the line's width.
    fn stretches_ok(ps: const gfx2d::GlyphPosition[:], left: f64, width: f64) -> bool {
        if ps.len == 0 { return false; }
        if r(ps[0].min_x) != r(left) || r(ps[0].min_x) != r(ps[0].x) { return false; }
        for q, k in ps {
            if q.max_x <= q.min_x { return false; }
            if k + 1 < ps.len && (q.max_x != ps[k + 1].min_x || ps[k + 1].x <= q.x) { return false; }
        }
        r(ps[ps.len - 1].max_x) == r(left + width)
    }
    let big = gfx2d::TextStyle { size: 32 };
    let hello = gfx2d::glyph_positions(0, 0, "Hello", big);
    var bytes: i64[>..] = [];
    for q in hello { bytes.push(q.byte); }
    print("positions of Hello: ", hello.len, ", bytes ", bytes, ", stretches meet and end at the width ",
          stretches_ok(hello, 0, one.x), ", line ", hello[4].line, " at y ", hello[4].y);
    // Multi-byte characters: their first bytes.
    bytes.resize(0);
    for q in gfx2d::glyph_positions(0, 0, "aé—😀b", big) { bytes.push(q.byte); }
    print("UTF-8 bytes: ", bytes);
    // Kerning pulls V's pen back under A; letter spacing moves each pen by
    // it once per character before.
    let av_pos = gfx2d::glyph_positions(0, 0, "AV", big);
    print("kerned: V's pen before A's width ", av_pos[1].x < a_alone, ", stretches end at AV's width ",
          stretches_ok(av_pos, 0, av));
    let spaced_pos = gfx2d::glyph_positions(0, 0, "Hello", gfx2d::TextStyle { size: 32, letter_spacing: 2 });
    var moved = true;
    for q, k in spaced_pos { if r(q.x - hello[k].x) != r(2.0 * k) { moved = false; } }
    print("letter spacing: each pen moved 2 per character before ", moved, ", stretches end at the width ",
          stretches_ok(spaced_pos, 0, spaced));
    // Alignment and baseline as text draws them: right-aligned at x 200,
    // centered about 100, centered in a wrap box; the alphabetic baseline
    // at y 50 puts the line's top an ascent above it.
    let right_pos = gfx2d::glyph_positions(200, 0, "Hello", gfx2d::TextStyle { size: 32, align: gfx2d::ALIGN_RIGHT });
    let center_pos = gfx2d::glyph_positions(100, 0, "Hello", gfx2d::TextStyle { size: 32, align: gfx2d::ALIGN_CENTER });
    let boxed = gfx2d::glyph_positions(10, 0, "Hello", gfx2d::TextStyle { size: 32, align: gfx2d::ALIGN_CENTER, wrap_width: 300 });
    let alpha = gfx2d::glyph_positions(0, 50, "Hello", gfx2d::TextStyle { size: 32, baseline: gfx2d::BASELINE_ALPHABETIC });
    print("aligned: right ", stretches_ok(right_pos, 200 - one.x, one.x), ", center ",
          stretches_ok(center_pos, 100 - one.x / 2, one.x), ", in a wrap box ", stretches_ok(boxed, 160 - one.x / 2, one.x),
          "; alphabetic baseline: top ", r(alpha[0].y), " = 50 - ", r(gfx2d::font_ascent(f, 32)));
    // Lines: the newline and the spaces a wrap breaks at have no position.
    var lines_of: u8[>..] = [];
    for q in gfx2d::glyph_positions(0, 0, "ab\ncd", big) { lines_of.append(str(" ", q.byte, "@", q.line, ":", r(q.y))); }
    print("two lines:", lines_of);
    bytes.resize(0);
    for q in gfx2d::glyph_positions(0, 0, text, style) { if q.line == 1 { bytes.push(q.byte); } }
    print("wrapped, the second line's bytes: ", bytes, " (", text[bytes[0]..bytes[bytes.len - 1] + 1], ")");

    // byte_at: the caret nearest a point, in "Hello" drawn at (10, 20) and
    // "ab\ncd" below it. Before the text, 0; past it, its length; in the
    // first half of e's stretch, before e (1); in the second, after it (2).
    let e = gfx2d::glyph_positions(10, 20, "Hello", big)[1];
    let mid_y = (20 + 19) as f32;
    print("byte_at: left ", gfx2d::byte_at(10, 20, "Hello", big, float2 { 0, mid_y }),
          ", right ", gfx2d::byte_at(10, 20, "Hello", big, float2 { 500, mid_y }),
          ", e's first half ", gfx2d::byte_at(10, 20, "Hello", big, float2 { e.min_x + 1, mid_y }),
          ", its second ", gfx2d::byte_at(10, 20, "Hello", big, float2 { e.max_x - 1, mid_y }),
          ", far above ", gfx2d::byte_at(10, 20, "Hello", big, float2 { 500, -100 }));
    let lh32 = gfx2d::font_line_height(f, 32) as f32;
    print("byte_at, two lines: the first's end ", gfx2d::byte_at(0, 0, "ab\ncd", big, float2 { 500, 5 }),
          ", the second's start ", gfx2d::byte_at(0, 0, "ab\ncd", big, float2 { -5, lh32 + 5 }),
          ", far below and right ", gfx2d::byte_at(0, 0, "ab\ncd", big, float2 { 500, 1000 }),
          "; empty text ", gfx2d::byte_at(0, 0, "", big, float2 { 50, 50 }),
          "; an empty line ", gfx2d::byte_at(0, 0, "ab\n\ncd", big, float2 { 50, lh32 * 1.5 }));

    // Fallbacks: the same font as its own fallback is refused; a second
    // copy of it is a fallback, and its glyphs are found through it.
    let copy = gfx2d::font_from_memory(embed_file("../../third_party/fonts/Inter-Regular-subset.ttf"));
    gfx2d::add_fallback(f, f);
    gfx2d::add_fallback(f, copy);
    let gf, g = gfx2d::resolve_glyph(copy, 'x');
    print("fallback: ", gfx2d::font_entries[gfx2d::entry_of(f)].fallback == copy, ", resolved in ",
          if gf == copy { "itself" } else { "another" }, ", ", g != 0);
    let missing_font, missing = gfx2d::resolve_glyph(f, 0x4E2D);
    print("missing everywhere: .notdef of the first, ", missing == 0 && missing_font == f);
    let nothing, ok = gfx2d::load_font("no such font.ttf");
    print("no file: ", ok, " ", nothing.id);
    print("not a font: ", gfx2d::font_from_memory("not a font").id, ", count ", gfx2d::font_count("not a font"));
    gfx2d::release(copy);
    print("released: ", gfx2d::is_valid(copy), ", fallback cleared ",
          gfx2d::font_entries[gfx2d::entry_of(f)].fallback.id == 0);

    // The atlas, kept small: once full, it keeps every glyph where it is
    // (the frame's instances name those places) and places no more, and at
    // the next frame it starts over and places what was missing.
    gfx2d::atlas_max_h = 256;
    gfx2d::reset_atlas();
    let a = gfx2d::glyph_slot(f, gfx2d::glyph_index(f, 'A'));
    var placed = 0;
    var missing: i32 = 0;
    var cp: u32 = 0x21;
    while !gfx2d::atlas_full && cp < 0x180 {
        let g = gfx2d::glyph_index(f, cp);
        if g != 0 {
            if gfx2d::glyph_slot(f, g).w > 0 { placed++; } else { missing = g; }
        }
        cp++;
    }
    var later: i32 = 0;
    while later == 0 && cp < 0x180 {
        later = gfx2d::glyph_index(f, cp);
        cp++;
    }
    let again = gfx2d::glyph_slot(f, gfx2d::glyph_index(f, 'A'));
    fn unplaced(g: i32) -> bool {
        let at = gfx2d::find_slot(gfx2d::glyph_key(f, g));
        at >= 0 && !gfx2d::glyph_slots[at].placed && gfx2d::glyph_slots[at].advance > 0
    }
    print("atlas full: ", gfx2d::atlas_full, " after more than 50 glyphs ", placed > 50, "; A kept ",
          again.x == a.x && again.y == a.y && again.w == a.w, "; the one that did not fit not placed ",
          unplaced(missing), ", nor one after it ", gfx2d::glyph_slot(f, later).w == 0 && unplaced(later));
    gfx2d::begin_atlas_frame();
    print("next frame: starts over ", gfx2d::atlas_h == 0 && !gfx2d::atlas_full, ", the missing glyph placed ",
          gfx2d::glyph_slot(f, missing).w > 0, ", and the later one ", gfx2d::glyph_slot(f, later).w > 0);
    gfx2d::atlas_max_h = 4096;
    gfx2d::reset_atlas();
}
