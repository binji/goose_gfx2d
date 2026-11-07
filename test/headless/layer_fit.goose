// Layers and masks fitted to what they draw, against the same scenes drawn
// with the target's size: the textures start elsewhere and stop short, and
// no pixel may tell. And what the pool holds for layers one after another.
import std;
import vec;
import math;
import gfx;
import gfx2d from "../..";

let W = 256;
let H = 192;

var target: gfx::Texture;

fn stripes() {
    for i in 16 {
        gfx2d::rect(i * 16, 0, 8, H, gfx2d::rgb(0x305080));
        gfx2d::rect(0, i * 12, W, 6, gfx2d::rgba(0xD08030, 0.5));
    }
}
fn disc(x: f64, y: f64, r: f64, c: gfx2d::Color) { gfx2d::circle(x, y, r, c); }

// The scene drawn with layers fitted and not: how many channels differ by
// more than a level, on a transparent, or a striped, background.
fn compare<F>(name: const u8[:], samples: i64 = 1) {
    fn drawn(fitted: bool) -> u8[>..] {
        gfx2d::FIT_LAYERS = fitted;
        gfx2d::begin(target, gfx2d::rgba(0x204030, 0.75), samples);
        stripes();
        F();
        gfx2d::end();
        gfx2d::check();
        gfx2d::FIT_LAYERS = true;
        gfx::read_pixels(target)
    }
    let a = drawn(true);
    let b = drawn(false);
    var wrong = 0;
    for v, i in a { if abs(v as i64 - b[i] as i64) > 1 { wrong++; } }
    print(name, ": ", wrong, " channels differ");
}

fn main() {
    guard gfx::open_headless(W, H) else {
        print("gfx: no GPU device");
        return;
    };
    target = gfx::render_target(W, H, gfx::RGBA8);

    compare("small") { gfx2d::layer(0.5) { disc(60, 50, 20, gfx2d::RED); disc(75, 50, 20, gfx2d::BLUE); }; };
    compare("fractional opacity and color matrix") {
        gfx2d::layer(gfx2d::LayerDesc { opacity: 0.7, color_matrix: gfx2d::sepia(1.0) }) {
            disc(101.3, 77.7, 13.1, gfx2d::GREEN);
        };
    };
    compare("blur at each edge") {
        for b in [1.5, 4.0, 7.0, 15.0] {
            gfx2d::layer(gfx2d::LayerDesc { blur: b }) { gfx2d::rect(0, 0, 40, 30, gfx2d::RED); };
            gfx2d::layer(gfx2d::LayerDesc { blur: b }) { gfx2d::rect(W - 41, 0, 41, 33, gfx2d::GREEN); };
            gfx2d::layer(gfx2d::LayerDesc { blur: b }) { gfx2d::rect(0, H - 35, 37, 35, gfx2d::BLUE); };
            gfx2d::layer(gfx2d::LayerDesc { blur: b }) { gfx2d::rect(W - 39, H - 29, 39, 29, gfx2d::WHITE); };
        }
    };
    compare("blur and shadow, at two resolutions") {
        gfx2d::layer(gfx2d::LayerDesc { blur: 6, shadow: gfx2d::rgba(0x000000, 0.6),
                                        shadow_offset: float2 { 9.5, 7.25 }, shadow_blur: 12 }) {
            gfx2d::rounded_rect(90, 60, 50, 40, 8, gfx2d::YELLOW);
        };
    };
    compare("shadow inward from the edge") {
        gfx2d::layer(gfx2d::LayerDesc { shadow: gfx2d::rgba(0x000000, 0.8), shadow_offset: float2 { -30, -20 } }) {
            gfx2d::rect(W - 20, H - 20, 20, 20, gfx2d::RED);
        };
    };
    compare("under a rotated clip") {
        gfx2d::translate(128, 96) { gfx2d::rotate(0.6) {
            gfx2d::clip_rounded_rect(-50, -30, 100, 60, 12) {
                gfx2d::layer(gfx2d::LayerDesc { opacity: 0.8, blur: 3 }) { disc(10, 0, 45, gfx2d::RED); };
            };
        }; };
    };
    compare("screen-space gradient and a clip inside") {
        let g = gfx2d::linear_gradient(0, 0, W, 0, [gfx2d::stop(0, gfx2d::RED), gfx2d::stop(1, gfx2d::BLUE)]);
        gfx2d::layer(0.75) {
            gfx2d::clip_circle(150, 100, 30) {
                gfx2d::rect(100, 60, 120, 90, gfx2d::Paint { gradient: g, space: gfx2d::SPACE_SCREEN });
            };
        };
    };
    compare("nested, each mode") {
        for mode, i in [gfx2d::BLEND_SCREEN, gfx2d::BLEND_DIFFERENCE, gfx2d::BLEND_XOR] {
            let x = 20.0 + i * 70.0;
            gfx2d::layer(gfx2d::LayerDesc { opacity: 0.8, blur: 1 }) {
                disc(x + 20, 60, 25, gfx2d::RED);
                gfx2d::layer(gfx2d::LayerDesc { blend: mode as i32 }) {
                    disc(x + 35, 70, 25, gfx2d::GREEN);
                    gfx2d::layer(0.5) { disc(x + 35, 80, 12, gfx2d::BLUE); };
                };
            };
        }
    };
    compare("modes that clear outside it, small and blurred") {
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_KEEP }) { disc(60, 60, 30, gfx2d::WHITE); };
    };
    // The blur's textures, not cleared, full of the layer before: what is
    // past the blur must read as nothing.
    compare("the same, blurred") {
        gfx2d::layer(gfx2d::LayerDesc { blur: 8 }) { gfx2d::rect(0, 0, W, H, gfx2d::rgba(0xFFFFFF, 0.25)); };
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_SOURCE_IN, blur: 8 }) { disc(60, 60, 30, gfx2d::RED); };
    };
    compare("the same, in a layer") {
        gfx2d::layer(0.75) {
            disc(50, 50, 40, gfx2d::RED);
            disc(150, 120, 30, gfx2d::GREEN);
            gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_KEEP }) { disc(60, 60, 20, gfx2d::WHITE); };
        };
    };
    compare("nothing of it on the target") {
        disc(30, 30, 10, gfx2d::RED);
        gfx2d::layer(gfx2d::LayerDesc { blur: 2 }) {
            gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_SCREEN }) { disc(-500, -500, 10, gfx2d::RED); };
            disc(-400, 40, 10, gfx2d::RED);
        };
        disc(45, 30, 10, gfx2d::BLUE);
    };
    var star = gfx2d::Path {};
    gfx2d::star(star, 100, 90, 50, 20, 5);
    compare("a path clip") { gfx2d::clip_path(star) { stripes(); disc(100, 90, 30, gfx2d::RED); }; };
    compare("a path clip around a layer, and one in it") {
        gfx2d::clip_path(star) {
            gfx2d::layer(gfx2d::LayerDesc { blur: 2 }) { disc(100, 90, 40, gfx2d::RED); };
            gfx2d::layer(0.5) {
                var c = gfx2d::Path {};
                gfx2d::circle(c, 120, 100, 25);
                gfx2d::clip_path(c) { gfx2d::rect(60, 40, 120, 120, gfx2d::GREEN); };
            };
        };
    };
    compare("a path clip past the target's edge") {
        var c = gfx2d::Path {};
        gfx2d::circle(c, 0, H, 60);
        gfx2d::clip_path(c) { gfx2d::rect(0, 0, W, H, gfx2d::RED); };
    };
    compare("a path clip off the target") {
        var c = gfx2d::Path {};
        gfx2d::circle(c, -300, -300, 60);
        gfx2d::clip_path(c) { gfx2d::rect(0, 0, W, H, gfx2d::RED); };
    };
    // Nothing antialiases a path in a pixel canvas, so the mask is full up
    // to where it ends.
    compare("a path clip in a pixel canvas") {
        gfx2d::pixel_canvas(64, 48, gfx2d::BLUE) {
            var c = gfx2d::Path {};
            gfx2d::rect(c, 10, 10, 20, 20);
            gfx2d::clip_path(c) { gfx2d::rect(0, 0, 64, 48, gfx2d::RED); };
        };
    };
    compare("a pixel canvas in a layer") {
        gfx2d::layer(0.5) {
            gfx2d::pixel_canvas(64, 48, gfx2d::BLUE) {
                gfx2d::layer(0.5) { gfx2d::rect(4, 4, 20, 20, gfx2d::RED); };
            };
        };
    };
    compare("multisampled, with a backdrop", 4) {
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_OVERLAY, blur: 2 }) {
            gfx2d::star(120, 90, 60, 25, 5, gfx2d::RED);
        };
    };

    // Past what a blurred layer holds, a mode that clears finds nothing,
    // whatever its textures held before.
    gfx2d::draw_into(target, gfx2d::BLACK) {
        gfx2d::layer(gfx2d::LayerDesc { blur: 8 }) { gfx2d::rect(0, 0, W, H, gfx2d::WHITE); };
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_SOURCE_IN, blur: 8 }) { disc(60, 60, 30, gfx2d::RED); };
    };
    let cleared = gfx::read_pixels(target);
    print("past a blurred source-in: ", cleared[(150 * W + 200) * 4 + 3]);

    // A layer left out altogether leaves the batch around it whole.
    gfx2d::draw_into(target, gfx2d::BLACK) {
        disc(30, 30, 10, gfx2d::RED);
        gfx2d::layer(1.0) { disc(-400, 40, 10, gfx2d::RED); };
        disc(60, 30, 10, gfx2d::RED);
    };
    let dropped = gfx::read_pixels(target);
    print("after a layer off the target: ", dropped[(30 * W + 60) * 4], ", ", gfx2d::stats().draws, " draw");

    // An inner layer and the one around it can't share a texture, though
    // the inner one is back in the pool when the outer one's is picked:
    // the outer one's passes run before and after it.
    gfx2d::draw_into(target, gfx2d::BLACK) {
        gfx2d::layer(1.0) {
            gfx2d::rect(10, 10, 40, 40, gfx2d::RED);
            gfx2d::layer(1.0) { gfx2d::rect(20, 20, 20, 20, gfx2d::GREEN); };
        };
    };
    let px = gfx::read_pixels(target);
    fn at(x: i64, y: i64) -> u8[>..] {
        let i = (y * W + x) * 4;
        str(px[i], ",", px[i + 1], ",", px[i + 2])
    }
    print("nested: ", at(15, 15), " ", at(30, 30));

    // Cards one after another share a texture, each of them smaller than
    // the target; a layer that is the target's takes the target's size.
    fn cards(n: i64) {
        gfx2d::draw_into(target, gfx2d::BLACK) {
            for i in n { gfx2d::layer(0.5) { gfx2d::rect(10 + i * 2, 10, 30, 20, gfx2d::RED); }; }
        };
    }
    for i in gfx2d::POOL_IDLE + 1 { gfx2d::draw_into(target, gfx2d::BLACK) { }; }
    cards(1);
    let one = gfx2d::stats().pool_bytes;
    cards(20);
    print("20 cards: pool ", gfx2d::pool.len, " texture, ", gfx2d::stats().pool_bytes, " bytes, as one card's ",
          gfx2d::stats().pool_bytes == one, "; the target is ", W * H * 4);
    gfx2d::draw_into(target, gfx2d::BLACK) { gfx2d::layer(0.5) { gfx2d::rect(0, 0, W, H, gfx2d::RED); }; };
    var full = 0;
    for t in gfx2d::pool { if t.w == W && t.h == H { full++; } }
    print("a full layer: ", full, " of the target's size");

    // A texture handed back within every frame is still in use: it stays.
    for i in gfx2d::POOL_IDLE + 2 { cards(1); }
    print("a card a frame, ", gfx2d::POOL_IDLE + 2, " frames: ", gfx2d::pool.len, " textures kept, the first idle for ",
          gfx2d::pool[0].idle);
    gfx::close();
}
