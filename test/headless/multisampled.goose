// Multisampled frames that layers, path clips and pixel canvases split into
// passes: what is drawn before one is there after it, with its samples, or
// where a mode that blends with the backdrop has it resolved, as a picture.
import std;
import math;
import gfx;
import gfx2d from "../..";

let W = 128;

var target: gfx::Texture;
var clip = gfx2d::Path {};

fn drawn<F>(samples: i64 = 4) -> u8[>..] {
    gfx2d::draw_into(target, gfx2d::rgba(0x204030, 0.75), samples) { F(); };
    gfx2d::check();
    gfx::read_pixels(target)
}

// How many channels of two pictures differ by more than a level.
fn differ(a: const u8[:], b: const u8[:]) -> i64 {
    var n = 0;
    for v, i in a { if abs(v - b[i] as i64) > 1 { n++; } }
    n
}

fn triangle(a: float2, b: float2, c: float2) { gfx2d::polygon([a, b, c], gfx2d::WHITE); }
fn star(x: f64, y: f64) { gfx2d::star(x, y, 14, 6, 5, gfx2d::ORANGE); }

fn main() {
    guard gfx::open_headless(W, W) else {
        print("gfx: no GPU device");
        return;
    };
    target = gfx::render_target(W, W, gfx::RGBA8);
    gfx2d::circle(clip, 100, 28, 12);

    // Two triangles that share an edge cover every sample along it between
    // them, if the second finds the first one's.
    fn seam<F>() -> i64 {
        let px = drawn() {
            triangle(float2 { 10, 40 }, float2 { 70, 40 }, float2 { 10, 117 });
            F();
            triangle(float2 { 70, 40 }, float2 { 70, 117 }, float2 { 10, 117 });
        };
        var n = 0;
        for y in 42..115 { for x in 12..68 { if px[(y * W + x) * 4] != 255 { n++; } } }
        n
    }
    print("a seam with nothing between: ", seam() { }, " pixels");
    print("with a layer: ", seam() { gfx2d::layer(0.5) { gfx2d::rect(90, 10, 20, 20, gfx2d::RED); }; });
    print("with a blurred one, and a shadow: ", seam() {
        gfx2d::layer(gfx2d::LayerDesc { blur: 2, shadow: gfx2d::BLACK, shadow_blur: 3 }) { gfx2d::rect(90, 10, 20, 20, gfx2d::RED); };
    });
    print("with a path clip: ", seam() { gfx2d::clip_path(clip) { gfx2d::rect(80, 0, 48, 48, gfx2d::RED); }; });

    // What does not touch can be drawn in any order.
    fn in_any_order<F>(name: const u8[:]) {
        let between = drawn() { star(20, 20); F(); star(20, 100); };
        let last = drawn() { star(20, 20); star(20, 100); F(); };
        print(name, ": ", differ(between, last), " channels differ");
    }
    in_any_order("a layer between") { gfx2d::layer(0.5) { star(100, 60); }; };
    in_any_order("a path clip") { gfx2d::clip_path(clip) { gfx2d::rect(80, 0, 48, 48, gfx2d::RED); }; };
    in_any_order("a backdrop") { gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_SCREEN }) { star(100, 60); }; };
    in_any_order("two of them, one on the other") {
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_OVERLAY }) { star(100, 60); };
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_DIFFERENCE }) { star(104, 64); };
    };
    in_any_order("one in a layer") {
        gfx2d::layer(0.5) {
            star(100, 60);
            gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_SCREEN }) { star(104, 64); };
        };
    };

    // A pass that draws nothing is left out, and the one before it resolves.
    let alone = drawn() { star(20, 20); };
    print("a clip around nothing, at the end: ", differ(drawn() { star(20, 20); gfx2d::clip_path(clip) { }; }, alone));
    print("a layer off the target: ", differ(drawn() { star(20, 20); gfx2d::layer(0.5) { star(-90, 20); }; }, alone));
    let nothing = drawn() {
        star(20, 20);
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_SOURCE_IN }) { };
    };
    print("nothing, in a mode that clears: ", nothing[(20 * W + 20) * 4 + 3]);

    // Squares on whole pixels look the same with samples and without.
    fn squares() {
        gfx2d::rect(10, 10, 60, 60, gfx2d::ORANGE);
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_MULTIPLY, opacity: 0.8 }) { gfx2d::rect(30, 30, 60, 60, gfx2d::rgb(0x80C0FF)); };
        gfx2d::layer(gfx2d::LayerDesc { blend: gfx2d::BLEND_OVERLAY }) { gfx2d::rect(50, 50, 60, 60, gfx2d::RED); };
        gfx2d::pixel_canvas(32, 32, gfx2d::TRANSPARENT) { gfx2d::rect(24, 2, 4, 4, gfx2d::GREEN); };
        gfx2d::rect(5, 100, 20, 20, gfx2d::WHITE);
    }
    let sampled = drawn(4) { squares(); };
    let plain = drawn(1) { squares(); };
    print("with samples and without: ", differ(sampled, plain), " channels differ");
    gfx::close();
}
