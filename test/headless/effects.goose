// Effects: a program's fragment shader run on a box in the pass it is in.
// What it is given, past the box by its outset, under clips and opacity;
// run on a nine-slice; only its border drawn; no pass and one draw for many;
// and made again when gfx is opened again.
import std;
import vec;
import math;
import gfx;
import gfx2d from "../..";

let W = 128;

var target: gfx::Texture;
var px: u8[>..] = [];

fn draw<F>(clear: gfx2d::Color) {
    gfx2d::draw_into(target, clear) { F(); };
    px = gfx::read_pixels(target);
}
fn at(x: i64, y: i64) -> u8[>..] {
    let i = (y * W + x) * 4;
    str(px[i], ",", px[i + 1], ",", px[i + 2], ",", px[i + 3])
}
fn channel(x: i64, y: i64, c: i64) -> i64 { px[(y * W + x) * 4 + c] }

fn main() {
    guard gfx::open_headless(W, W) else {
        print("gfx: no device");
        return;
    }
    target = gfx::render_target(W, W, gfx::RGBA8);
    let black = gfx2d::BLACK;
    let values = gfx2d::effect(embed_shader("frag", gfx2d::EFFECT_HEAD, """
        vec4 effect(vec2 px, vec2 uv) { return vec4(uv.x, amount, params[1].y, 1.0); }
    """, gfx2d::EFFECT_TAIL));
    let glow = gfx2d::effect(embed_shader("frag", gfx2d::EFFECT_HEAD, """
        vec4 effect(vec2 px, vec2 uv) {
            float d = box_distance(px);
            return d <= 0.0 ? vec4(0.0, 0.0, 1.0, 1.0) : vec4(1.0, 0.0, 0.0, 1.0);
        }
    """, gfx2d::EFFECT_TAIL));
    let picture = gfx2d::effect(embed_shader("frag", gfx2d::EFFECT_HEAD, """
        vec4 effect(vec2 px, vec2 uv) { return image_here() * vec4(uv.x < 0.5 ? 1.0 : 0.5, 1.0, 1.0, 1.0); }
    """, gfx2d::EFFECT_TAIL));

    // Its values: uv across the box, the amount, and a param.
    var look = gfx2d::EffectLook { amount: 0.5, .. };
    look.params[1] = float4 { 0.0, 0.25, 0.0, 0.0 };
    draw(black) { gfx2d::effect_rect(values, gfx2d::rect_of(10, 10, 100, 20), look); };
    print("values: left ", channel(10, 15, 0), " middle ", channel(60, 15, 0), " right ", channel(109, 15, 0),
          ", amount ", channel(60, 15, 1), ", param ", channel(60, 15, 2), ", outside ", at(9, 15), " ", at(110, 15));

    // Past the box by its outset, and no further.
    draw(black) { gfx2d::effect_rect(glow, gfx2d::rect_of(20, 20, 20, 20), gfx2d::EffectLook { outset: 6.0, .. }); };
    print("outset: box ", at(30, 30), ", past it ", at(16, 30), ", beyond ", at(12, 30));

    // Rounded corners, the whole's.
    draw(black) { gfx2d::effect_rect(glow, gfx2d::rect_of(20, 20, 40, 40), gfx2d::EffectLook { radii: float4 { 12, 12, 12, 12 }, .. }); };
    print("rounded: corner ", at(20, 20), ", edge ", at(40, 20));

    // Clips and opacity.
    draw(black) {
        gfx2d::clip_rect(0, 0, 30, W) { gfx2d::effect_rect(glow, gfx2d::rect_of(20, 20, 20, 20)); };
    };
    print("rect clip: in ", at(25, 30), ", out ", at(35, 30));
    draw(black) {
        gfx2d::clip_rounded_rect(20, 20, 20, 20, float4 { 8, 8, 8, 8 }) { gfx2d::effect_rect(glow, gfx2d::rect_of(20, 20, 20, 20)); };
    };
    print("rounded clip: corner ", at(20, 20), ", middle ", at(30, 30));
    draw(black) {
        gfx2d::effect_rect(glow, gfx2d::rect_of(20, 20, 20, 20), gfx2d::EffectLook { color: gfx2d::rgba(0xFFFFFF, 0.5), .. });
    };
    print("opacity 0.5: blue ", abs(channel(30, 30, 2) - 128) <= 1);

    // Under a transform, px is where it was drawn.
    draw(black) {
        gfx2d::transform(gfx2d::translation(40, 0)) { gfx2d::effect_rect(values, gfx2d::rect_of(10, 10, 40, 20), look); };
    };
    print("moved: left ", channel(50, 15, 0), " middle ", channel(70, 15, 0));

    // On a nine-slice: px runs over the whole, the image from each piece.
    let tex = gfx::texture2d(6, 6);
    var data: u8[>..] = [];
    for y in 6 { for x in 6 { data.append([255 as u8, if x < 2 { 0 as u8 } else { 200 as u8 }, 0, 255]); } }
    gfx::update_texture(tex, data);
    draw(black) {
        gfx2d::nine_slice(picture, tex, gfx2d::rect_of(10, 10, 40, 20), gfx2d::rect_of(0, 0, 6, 6), float4 { 2, 2, 2, 2 },
                          gfx2d::SliceDesc { .. }, gfx2d::EffectLook { .. }, gfx2d::FILTER_NEAREST);
    };
    print("nine-slice: left ", at(11, 20), ", left of middle ", at(25, 20), ", right ", at(45, 20));

    // Only the border.
    draw(gfx2d::rgb(0x00FF00)) {
        gfx2d::effect_rect(glow, gfx2d::rect_of(20, 20, 60, 60), gfx2d::EffectLook { ring: 5.0, .. });
    };
    print("ring: edge ", at(22, 50), ", top ", at(50, 22), ", in ", at(50, 50), ", instances ", gfx2d::stats().instances);
    var gaps = 0;
    for y in 20..80 { for x in 20..25 { if channel(x, y, 2) != 255 { gaps++; } } }
    print("ring gaps: ", gaps);

    // No pass, and a run of them one draw call.
    draw(black) { gfx2d::rect(0, 0, 8, 8, gfx2d::RED); };
    let plain = gfx2d::stats();
    draw(black) {
        gfx2d::rect(0, 0, 8, 8, gfx2d::RED);
        for i in 100 {
            var l = look;
            l.amount = i / 100.0;
            gfx2d::effect_rect(values, gfx2d::rect_of(i, 20, 1, 8), l);
        }
    };
    let many = gfx2d::stats();
    print("100 effects: passes +", many.passes - plain.passes, ", draws +", many.draws - plain.draws);
    draw(black) {
        for i in 4 {
            gfx2d::effect_rect(values, gfx2d::rect_of(i * 10, 20, 8, 8), look);
            gfx2d::effect_rect(glow, gfx2d::rect_of(i * 10, 40, 8, 8));
        }
    };
    print("two effects in turn: ", gfx2d::stats().draws, " draws, ", gfx2d::stats().passes, " passes");

    // In a layer, it counts as what the layer drew.
    draw(black) { gfx2d::layer(1.0) { gfx2d::effect_rect(glow, gfx2d::rect_of(20, 20, 20, 20), gfx2d::EffectLook { outset: 6.0, .. }); }; };
    print("in a layer: box ", at(30, 30), ", past it ", at(16, 30));

    print("misuses: ", gfx2d::misuse_count);
    gfx::close();

    // Opened again, its pipeline is made again.
    guard gfx::open_headless(W, W) else { return; };
    target = gfx::render_target(W, W, gfx::RGBA8);
    draw(black) { gfx2d::effect_rect(glow, gfx2d::rect_of(20, 20, 20, 20)); };
    print("opened again: ", at(30, 30));
    gfx::close();
}
