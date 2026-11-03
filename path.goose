// gfx2d's paths: building them, flattening their curves, filling them by
// the nonzero or even-odd rule, and stroking them with joins, caps and
// dashes. Plain Goose, no GPU (test/pure/path.goose); gfx2d.goose draws the
// triangles this makes.
//
//   var p = gfx2d::Path {};
//   p.move_to(10, 10);
//   p.cubic_to(40, 0, 60, 80, 90, 40);
//   p.line_to(90, 90);
//   p.close();
//   gfx2d::fill(p, gfx2d::ORANGE);
//   gfx2d::stroke(p, 3, gfx2d::BLACK);
//
// A fill becomes triangles by bands: the path's edges are cut at every
// vertex's y and every crossing, and in each band the fill rule picks the
// spans between edges, each a trapezoid. That handles holes, any
// self-intersection and both fill rules in one way. A convex outline, the
// commonest case, is a fan instead. Either gets a fringe along the fill's
// edge, whose alpha falls to 0, for antialiasing: not along the parts of
// the outline inside the fill, where a path crosses itself.
//
// A stroke becomes an outline (one per open subpath, two per closed one),
// filled by the nonzero rule: so where a stroke crosses itself or its
// joins overlap, it is drawn once, and translucent strokes do not darken
// there.

namespace gfx2d;

import std;
import vec;
import math;
import transform;

enum PathEl {
    Move { p: float2 },
    Line { p: float2 },
    Quad { c: float2, p: float2 },
    Cubic { c1: float2, c2: float2, p: float2 },
    Close,
}

struct Path { els: PathEl[>..] = [] }

// Fill rules.
let NONZERO = 0;
let EVEN_ODD = 1;

// Stroke joins; the caps are gfx2d.goose's CAP_BUTT, CAP_ROUND, CAP_SQUARE.
let JOIN_MITER = 0;
let JOIN_ROUND = 1;
let JOIN_BEVEL = 2;

let MAX_DASHES = 8;

struct Stroke {
    width: f64 = 1.0,
    join: i32 = 0,                  // JOIN_MITER
    cap: i32 = 0,                   // CAP_BUTT
    miter_limit: f64 = 4.0,         // a miter longer than this many half widths is beveled
    dash: f64[..8] = [],            // on, off, on, off, ... lengths (a negative one counts as 0); empty: solid
    dash_offset: f64 = 0.0,         // how far into the pattern the path starts; any sign, wrapped
    pixels: bool = false,           // width and dashes in pixels, whatever the transform
}

// --- building ----------------------------------------------------------------------

fn pt(x: f64, y: f64) -> float2 { float2 { x as f32, y as f32 } }

fn move_to(p: Path&, x: f64, y: f64) { p.els.push(PathEl.Move { pt(x, y) }); }
fn line_to(p: Path&, x: f64, y: f64) { p.els.push(PathEl.Line { pt(x, y) }); }
fn quad_to(p: Path&, cx: f64, cy: f64, x: f64, y: f64) {
    p.els.push(PathEl.Quad { pt(cx, cy), pt(x, y) });
}
fn cubic_to(p: Path&, c1x: f64, c1y: f64, c2x: f64, c2y: f64, x: f64, y: f64) {
    p.els.push(PathEl.Cubic { pt(c1x, c1y), pt(c2x, c2y), pt(x, y) });
}
fn close(p: Path&) { p.els.push(PathEl.Close); }
fn clear(p: Path&) { p.els.resize(0); }
fn is_empty(p: const Path&) -> bool { p.els.len == 0 }

// Where the path's pen is: the end of its last element; (0, 0) if none.
fn current_point(p: const Path&) -> float2 {
    var i = p.els.len;
    var closing = false;
    while i > 0 {
        i--;
        match p.els[i] {
            Move m => { return m.p; },
            Line l => { if !closing { return l.p; } },
            Quad q => { if !closing { return q.p; } },
            Cubic c => { if !closing { return c.p; } },
            Close => { closing = true; },
        }
    }
    float2_0
}
fn is_drawing(p: const Path&) -> bool {
    p.els.len > 0 && (match p.els[p.els.len - 1] { Close => false, _ => true })
}

// An elliptical arc about (cx, cy) from angle a0 to a1 (radians, clockwise
// on the screen; a1 < a0 goes counterclockwise), as cubics of at most a
// quarter turn each. It is joined to the path by a line from the pen, or
// starts a subpath where none is being drawn.
fn arc(p: Path&, cx: f64, cy: f64, rx: f64, ry: f64, a0: f64, a1: f64) {
    let start = pt(cx + rx * cos(a0), cy + ry * sin(a0));
    if is_drawing(p) { p.line_to(start.x, start.y); } else { p.move_to(start.x, start.y); }
    arc_cubics(p, cx, cy, rx, ry, 0, a0, clamp(a1 - a0, -TAU, TAU));
}

// The cubics of an elliptical arc, of at most a quarter turn each, from
// angle a0 through `sweep`, its axes turned by `rotation` (radians): no
// line or move to its start, which must be the pen.
fn arc_cubics(p: Path&, cx: f64, cy: f64, rx: f64, ry: f64, rotation: f64, a0: f64, sweep: f64) {
    let n = max(1, ceil(abs(sweep) / (PI / 2) - 0.000001) as i64);
    let step = sweep / n;
    let k = 4.0 / 3.0 * tan(step / 4);
    let cr = cos(rotation);
    let sr = sin(rotation);
    // A point (u, v) in the ellipse's own axes, on the page.
    fn at(u: f64, v: f64) -> f64, f64 {
        return cx + cr * rx * u - sr * ry * v, cy + sr * rx * u + cr * ry * v;
    }
    for i in n {
        let s = a0 + step * i;
        let e = s + step;
        let c1x, c1y = at(cos(s) - k * sin(s), sin(s) + k * cos(s));
        let c2x, c2y = at(cos(e) + k * sin(e), sin(e) - k * cos(e));
        let ex, ey = at(cos(e), sin(e));
        p.cubic_to(c1x, c1y, c2x, c2y, ex, ey);
    }
}
fn arc(p: Path&, cx: f64, cy: f64, r: f64, a0: f64, a1: f64) { p.arc(cx, cy, r, r, a0, a1); }

// A circular arc of radius r tangent to the line from the pen to (x1, y1)
// and to the line from there to (x2, y2), joined to the pen by a line, as
// the HTML canvas's arcTo: a polyline's corner, rounded. With no pen it
// is a move_to(x1, y1); after a close, the pen is where the closed subpath
// began. With the three points collinear (or two the same), or r zero or
// less, it is a line_to(x1, y1).
fn arc_to(p: Path&, x1: f64, y1: f64, x2: f64, y2: f64, r: f64) {
    if p.els.len == 0 {
        p.move_to(x1, y1);
        return;
    }
    let pen = current_point(p);
    if !is_drawing(p) { p.move_to(pen.x, pen.y); }
    // Unit directions from the corner to the pen and to (x2, y2).
    var ax = pen.x - x1;
    var ay = pen.y - y1;
    var bx = x2 - x1;
    var by = y2 - y1;
    let la = sqrt(ax * ax + ay * ay);
    let lb = sqrt(bx * bx + by * by);
    if r <= 0.0 || la < 0.000001 || lb < 0.000001 {
        p.line_to(x1, y1);
        return;
    }
    ax /= la; ay /= la;
    bx /= lb; by /= lb;
    let sin_corner = ax * by - ay * bx;
    let cos_corner = ax * bx + ay * by;
    if abs(sin_corner) < 0.000001 {
        p.line_to(x1, y1);
        return;
    }
    // The corner's angle is θ; the tangent points are r / tan(θ/2) from it
    // along each line, and the center r / sin(θ/2) along the bisector.
    let half = atan2(abs(sin_corner), cos_corner) * 0.5;
    let t = r / tan(half);
    let mx = ax + bx;
    let my = ay + by;
    let lm = sqrt(mx * mx + my * my);
    let cx = x1 + mx / lm * r / sin(half);
    let cy = y1 + my / lm * r / sin(half);
    let a0 = atan2(y1 + ay * t - cy, x1 + ax * t - cx);
    var a1 = atan2(y1 + by * t - cy, x1 + bx * t - cx);
    // The arc turns through π - θ, less than half a turn: the short way.
    if a1 - a0 > PI { a1 -= TAU; }
    if a1 - a0 < -PI { a1 += TAU; }
    p.arc(cx, cy, r, a0, a1);
}

// Closed shapes, each a subpath of its own.
fn rect(p: Path&, x: f64, y: f64, w: f64, h: f64) {
    p.move_to(x, y);
    p.line_to(x + w, y);
    p.line_to(x + w, y + h);
    p.line_to(x, y + h);
    p.close();
}
fn rounded_rect(p: Path&, x: f64, y: f64, w: f64, h: f64, r: f64) {
    p.rounded_rect(x, y, w, h, float4 { r as f32, r as f32, r as f32, r as f32 });
}
// A radius for each corner, in the shape rounded_rect's order: top left,
// top right, bottom right, bottom left. Each is clamped to half the
// shorter side, as the shape's are; a zero radius is a sharp corner.
fn rounded_rect(p: Path&, x: f64, y: f64, w: f64, h: f64, radii: float4) {
    let most = min(abs(w), abs(h)) * 0.5;
    let tl = clamp(radii.x as f64, 0.0, most);
    let tr = clamp(radii.y as f64, 0.0, most);
    let br = clamp(radii.z as f64, 0.0, most);
    let bl = clamp(radii.w as f64, 0.0, most);
    if tl <= 0.0 && tr <= 0.0 && br <= 0.0 && bl <= 0.0 {
        p.rect(x, y, w, h);
        return;
    }
    // The corners are the ones on the screen, whatever the sizes' signs.
    let x0 = min(x, x + w);
    let y0 = min(y, y + h);
    let x1 = max(x, x + w);
    let y1 = max(y, y + h);
    p.move_to(x0 + tl, y0);
    if tr > 0.0 { p.arc(x1 - tr, y0 + tr, tr, -PI / 2, 0); } else { p.line_to(x1, y0); }
    if br > 0.0 { p.arc(x1 - br, y1 - br, br, 0, PI / 2); } else { p.line_to(x1, y1); }
    if bl > 0.0 { p.arc(x0 + bl, y1 - bl, bl, PI / 2, PI); } else { p.line_to(x0, y1); }
    if tl > 0.0 { p.arc(x0 + tl, y0 + tl, tl, PI, PI * 1.5); }
    p.close();
}
fn ellipse(p: Path&, cx: f64, cy: f64, rx: f64, ry: f64) {
    p.move_to(cx + rx, cy);
    p.arc(cx, cy, rx, ry, 0, TAU);
    p.close();
}
fn circle(p: Path&, cx: f64, cy: f64, r: f64) { p.ellipse(cx, cy, r, r); }
// Through the points in order; closed, or left open for a polyline.
fn polygon(p: Path&, points: const float2[:], closed: bool = true) {
    for q, i in points {
        if i == 0 { p.move_to(q.x, q.y); } else { p.line_to(q.x, q.y); }
    }
    if closed && points.len > 0 { p.close(); }
}
// n corners on the circle of radius r, the first at `angle`.
fn regular_polygon(p: Path&, cx: f64, cy: f64, r: f64, n: i64, angle: f64 = -PI / 2) {
    for i in n {
        let a = angle + TAU * i / n;
        if i == 0 { p.move_to(cx + r * cos(a), cy + r * sin(a)); }
        else { p.line_to(cx + r * cos(a), cy + r * sin(a)); }
    }
    p.close();
}
// n points at radius `outer`, the corners between them at `inner`.
fn star(p: Path&, cx: f64, cy: f64, outer: f64, inner: f64, n: i64, angle: f64 = -PI / 2) {
    for i in 2 * n {
        let a = angle + PI * i / n;
        let r = if i % 2 == 0 { outer } else { inner };
        if i == 0 { p.move_to(cx + r * cos(a), cy + r * sin(a)); }
        else { p.line_to(cx + r * cos(a), cy + r * sin(a)); }
    }
    p.close();
}

// Every point of the path moved by m.
fn transform(p: Path&, m: Affine) {
    for &e in p.els {
        match e {
            Move v => { e = PathEl.Move { apply(m, v.p) }; },
            Line v => { e = PathEl.Line { apply(m, v.p) }; },
            Quad v => { e = PathEl.Quad { apply(m, v.c), apply(m, v.p) }; },
            Cubic v => { e = PathEl.Cubic { apply(m, v.c1), apply(m, v.c2), apply(m, v.p) }; },
            Close => {},
        }
    }
}

// Every point of the path, control points included, moved by the block:
// `warp(p) { q => q + offset_at(q) }`. For animating a path's shape.
fn warp<F>(p: Path&) {
    for &e in p.els {
        match e {
            Move v => { e = PathEl.Move { F(v.p) }; },
            Line v => { e = PathEl.Line { F(v.p) }; },
            Quad v => { e = PathEl.Quad { F(v.c), F(v.p) }; },
            Cubic v => { e = PathEl.Cubic { F(v.c1), F(v.c2), F(v.p) }; },
            Close => {},
        }
    }
}

// SVG path data (the `d` of a <path>) appended to p: M, L, H, V, C, S, Q,
// T, A and Z, absolute and relative (lower case), with a command's
// arguments repeated as SVG allows, and numbers as SVG writes them
// ("-217-29", ".5.5", "1e-3"), and A's flags packed ("a1 1 0 00 1 1").
// For data that is not a path, false, and the path as far as it was read.
fn svg_path(p: Path&, d: const u8[:]) -> bool {
    var i = 0;
    var cmd: u8 = 0;
    var cur = float2_0;
    var start = float2_0;
    var ctrl = float2_0;            // the last curve's last control point, for S and T
    var last: u8 = 0;               // the command before, upper case
    fn skip() {
        while i < d.len && (d[i] == ' ' || d[i] == ',' || d[i] == '\n' || d[i] == '\r' || d[i] == '\t') { i++; }
    }
    fn digits() -> f64, i64 {
        var v = 0.0;
        var n = 0;
        while i < d.len && d[i] >= '0' && d[i] <= '9' {
            v = v * 10 + (d[i] - '0');
            i++;
            n++;
        }
        return v, n;
    }
    // The next number, or false.
    fn number() -> f64, bool {
        skip();
        var sign = 1.0;
        if i < d.len && (d[i] == '-' || d[i] == '+') {
            if d[i] == '-' { sign = -1.0; }
            i++;
        }
        var v, n = digits();
        if i < d.len && d[i] == '.' {
            i++;
            var scale = 0.1;
            while i < d.len && d[i] >= '0' && d[i] <= '9' {
                v += (d[i] - '0') * scale;
                scale *= 0.1;
                i++;
                n++;
            }
        }
        if n == 0 { return 0.0, false; }
        if i < d.len && (d[i] == 'e' || d[i] == 'E') {
            i++;
            var esign = 1.0;
            if i < d.len && (d[i] == '-' || d[i] == '+') {
                if d[i] == '-' { esign = -1.0; }
                i++;
            }
            let e, en = digits();
            if en == 0 { return 0.0, false; }
            v *= pow(10.0, esign * e);
        }
        return sign * v, true;
    }
    // Whether another number follows: the command repeats.
    fn more() -> bool {
        skip();
        i < d.len && ((d[i] >= '0' && d[i] <= '9') || d[i] == '-' || d[i] == '+' || d[i] == '.')
    }
    // An arc's flag: one character, 0 or 1, needing no separator after it.
    fn flag() -> bool, bool {
        skip();
        if i < d.len && (d[i] == '0' || d[i] == '1') {
            i++;
            return d[i - 1] == '1', true;
        }
        return false, false;
    }
    fn point(relative: bool) -> float2, bool {
        let x, okx = number();
        let y, oky = number();
        let q = float2 { x as f32, y as f32 };
        return if relative { cur + q } else { q }, okx && oky;
    }
    loop {
        skip();
        if i >= d.len { break; }
        let c = d[i];
        if (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') {
            cmd = c;
            i++;
        } else if cmd == 0 || cmd == 'Z' || cmd == 'z' {
            return false;           // a number with no command to take it
        }
        let rel = cmd >= 'a';
        let up: u8 = if rel { cmd - 32 } else { cmd };
        match up {
            'Z' => {
                p.close();
                cur = start;
                last = up;
                continue;
            },
            'M' => {
                let q, ok = point(rel);
                if !ok { return false; }
                p.move_to(q.x, q.y);
                cur = q;
                start = q;
                // Pairs after a moveto are linetos.
                cmd = if rel { 'l' } else { 'L' };
            },
            'L' => {
                let q, ok = point(rel);
                if !ok { return false; }
                p.line_to(q.x, q.y);
                cur = q;
            },
            'H' => {
                let x, ok = number();
                if !ok { return false; }
                cur = float2 { (if rel { cur.x + x } else { x }) as f32, cur.y };
                p.line_to(cur.x, cur.y);
            },
            'V' => {
                let y, ok = number();
                if !ok { return false; }
                cur = float2 { cur.x, (if rel { cur.y + y } else { y }) as f32 };
                p.line_to(cur.x, cur.y);
            },
            'C' => {
                let c1, ok1 = point(rel);
                let c2, ok2 = point(rel);
                let q, ok3 = point(rel);
                if !(ok1 && ok2 && ok3) { return false; }
                p.cubic_to(c1.x, c1.y, c2.x, c2.y, q.x, q.y);
                ctrl = c2;
                cur = q;
            },
            'S' => {
                // The first control point mirrors the last curve's second.
                let c1 = if last == 'C' || last == 'S' { cur * float2 { 2, 2 } - ctrl } else { cur };
                let c2, ok1 = point(rel);
                let q, ok2 = point(rel);
                if !(ok1 && ok2) { return false; }
                p.cubic_to(c1.x, c1.y, c2.x, c2.y, q.x, q.y);
                ctrl = c2;
                cur = q;
            },
            'Q' => {
                let c1, ok1 = point(rel);
                let q, ok2 = point(rel);
                if !(ok1 && ok2) { return false; }
                p.quad_to(c1.x, c1.y, q.x, q.y);
                ctrl = c1;
                cur = q;
            },
            'T' => {
                let c1 = if last == 'Q' || last == 'T' { cur * float2 { 2, 2 } - ctrl } else { cur };
                let q, ok = point(rel);
                if !ok { return false; }
                p.quad_to(c1.x, c1.y, q.x, q.y);
                ctrl = c1;
                cur = q;
            },
            'A' => {
                let rx0, ok1 = number();
                let ry0, ok2 = number();
                let degrees, ok3 = number();
                let large, ok4 = flag();
                let sweep, ok5 = flag();
                let q, ok6 = point(rel);
                if !(ok1 && ok2 && ok3 && ok4 && ok5 && ok6) { return false; }
                p.svg_arc(cur, q, abs(rx0), abs(ry0), degrees * PI / 180, large, sweep);
                cur = q;
            },
            _ => { return false; },     // not a command
        }
        last = up;
        if !more() && i < d.len && !((d[i] >= 'A' && d[i] <= 'Z') || (d[i] >= 'a' && d[i] <= 'z')) {
            return false;
        }
    }
    true
}

// An SVG arc from the pen, `from`, to `to`, converted from endpoint to
// center form as the SVG spec's appendix F.6.5 does: radii too small to
// reach scaled up until they do, a zero radius a line, and a zero-length
// arc nothing.
fn svg_arc(p: Path&, from: float2, to: float2, rx0: f64, ry0: f64, rotation: f64, large: bool, sweep: bool) {
    if from.x == to.x && from.y == to.y { return; }
    if rx0 == 0.0 || ry0 == 0.0 {
        p.line_to(to.x, to.y);
        return;
    }
    var rx = rx0;
    var ry = ry0;
    let cr = cos(rotation);
    let sr = sin(rotation);
    // The midpoint of the chord, in the ellipse's axes, from (F.6.5.1).
    let hx: f64 = (from.x - to.x) * 0.5;
    let hy: f64 = (from.y - to.y) * 0.5;
    let x1 = cr * hx + sr * hy;
    let y1 = -sr * hx + cr * hy;
    // Radii scaled up to reach (F.6.6.2).
    let lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry);
    if lambda > 1.0 {
        rx *= sqrt(lambda);
        ry *= sqrt(lambda);
    }
    // The center, on the side the flags pick (F.6.5.2, F.6.5.3).
    let rx2 = rx * rx;
    let ry2 = ry * ry;
    let den = rx2 * y1 * y1 + ry2 * x1 * x1;
    var co = sqrt(max(0.0, (rx2 * ry2 - den) / den));
    if large == sweep { co = -co; }
    let ux = co * rx * y1 / ry;
    let uy = -co * ry * x1 / rx;
    let cx = cr * ux - sr * uy + (from.x + to.x) * 0.5;
    let cy = sr * ux + cr * uy + (from.y + to.y) * 0.5;
    // The angles (F.6.5.5, F.6.5.6): sweep set is clockwise on the screen,
    // as arc's increasing angles are.
    let a0 = atan2((y1 - uy) / ry, (x1 - ux) / rx);
    let a1 = atan2((-y1 - uy) / ry, (-x1 - ux) / rx);
    var turn = a1 - a0;
    if sweep && turn < 0.0 { turn += TAU; }
    if !sweep && turn > 0.0 { turn -= TAU; }
    arc_cubics(p, cx, cy, rx, ry, rotation, a0, turn);
    // Ending exactly at `to`, where the data's next relative command starts.
    match p.els[p.els.len - 1] {
        Cubic c => { p.els[p.els.len - 1] = PathEl.Cubic { c.c1, c.c2, to }; },
        _ => {},
    }
}

// The bounds of the path's points, control points included.
fn bounds(p: const Path&) -> Rect {
    var lo = float2 { 1e30, 1e30 };
    var hi = float2 { -1e30, -1e30 };
    fn take(q: float2) {
        lo = float2 { min(lo.x, q.x), min(lo.y, q.y) };
        hi = float2 { max(hi.x, q.x), max(hi.y, q.y) };
    }
    for e in p.els {
        match e {
            Move v => take(v.p),
            Line v => take(v.p),
            Quad v => { take(v.c); take(v.p); },
            Cubic v => { take(v.c1); take(v.c2); take(v.p); },
            Close => {},
        }
    }
    if lo.x > hi.x { return Rect { 0.0, 0.0, 0.0, 0.0 }; }
    Rect { lo.x, lo.y, hi.x - lo.x, hi.y - lo.y }
}

// --- flattening ----------------------------------------------------------------------

// A run of points in a flattened path: pts[first .. first + count].
// A stroke's outline marks up to two runs of edges (edge i runs from point i
// to the next), skip_a_n from skip_a and skip_b_n from skip_b, as inside the
// stroke, where one piece of it meets another, to get no antialiasing
// fringe; and numbers its pieces, each tessellated alone.
struct Contour { first: i64, count: i64, closed: bool, skip_a: i64 = 0, skip_a_n: i64 = 0,
                 skip_b: i64 = 0, skip_b_n: i64 = 0, group: i64 = 0 }

fn has_inner_edges(c: Contour) -> bool { c.skip_a_n > 0 || c.skip_b_n > 0 }
fn is_inner_edge(c: Contour, i: i64) -> bool {
    (i >= c.skip_a && i < c.skip_a + c.skip_a_n) || (i >= c.skip_b && i < c.skip_b + c.skip_b_n)
}

// Straight-line segments for the path after m, none further than
// `tolerance` from the curve: appended to pts and contours. Bézier curves
// keep their shape under an affine transform, so the control points are
// transformed and the curve flattened in the transformed space, where the
// tolerance is measured. Repeated points are dropped.
fn flatten(path: const Path&, m: Affine, tolerance: f32, pts: float2[>..<]&, contours: Contour[>..<]&) {
    var start = pts.len;
    var pen = float2_0;
    fn end_contour(closed: bool) {
        if pts.len - start >= 1 {
            contours.push(Contour { first: start, count: pts.len - start, closed: closed });
        } else {
            pts.resize(start);
        }
        start = pts.len;
    }
    fn add(q: float2) {
        if pts.len > start {
            let last = pts[pts.len - 1];
            if abs(last.x - q.x) < 0.00001 && abs(last.y - q.y) < 0.00001 { return; }
        }
        pts.push(q);
    }
    // Wang's formula: the segments a curve of this degree needs.
    fn segments(dd: f32, factor: f32) -> i64 {
        clamp(ceil(sqrt(factor * dd / tolerance)) as i64, 1, 500)
    }
    for e in path.els {
        match e {
            Move v => {
                end_contour(false);
                pen = apply(m, v.p);
                add(pen);
            },
            Line v => {
                if pts.len == start { add(pen); }
                pen = apply(m, v.p);
                add(pen);
            },
            Quad v => {
                if pts.len == start { add(pen); }
                let p0 = pen;
                let c = apply(m, v.c);
                let p1 = apply(m, v.p);
                let n = segments(length(p0 - c * float2 { 2, 2 } + p1), 0.25);
                for i in 1..n + 1 {
                    let t: f32 = i / (n as f32);
                    let u = 1.0 - t;
                    add(p0 * float2 { u * u, u * u } + c * float2 { 2 * u * t, 2 * u * t } +
                        p1 * float2 { t * t, t * t });
                }
                pen = p1;
            },
            Cubic v => {
                if pts.len == start { add(pen); }
                let p0 = pen;
                let c1 = apply(m, v.c1);
                let c2 = apply(m, v.c2);
                let p1 = apply(m, v.p);
                let dd = max(length(p0 - c1 * float2 { 2, 2 } + c2), length(c1 - c2 * float2 { 2, 2 } + p1));
                let n = segments(dd, 0.75);
                for i in 1..n + 1 {
                    let t: f32 = i / (n as f32);
                    let u = 1.0 - t;
                    let a = u * u * u;
                    let b = 3 * u * u * t;
                    let c = 3 * u * t * t;
                    let d = t * t * t;
                    add(p0 * float2 { a, a } + c1 * float2 { b, b } + c2 * float2 { c, c } +
                        p1 * float2 { d, d });
                }
                pen = p1;
            },
            Close => {
                // A closed contour does not repeat its first point at its end.
                if pts.len - start >= 2 {
                    let first = pts[start];
                    let last = pts[pts.len - 1];
                    if abs(last.x - first.x) < 0.00001 && abs(last.y - first.y) < 0.00001 {
                        pts.resize(pts.len - 1);
                    }
                    pen = first;
                }
                end_contour(true);
            },
        }
    }
    end_contour(false);
}

// --- filling ---------------------------------------------------------------------------

// A vertex of a tessellated path: where it is, in the space it was
// flattened in, and the coverage there (1 inside, falling to 0 across the
// fringe).
struct TessVertex { p: float2, alpha: f32 }

fn perp(d: float2) -> float2 { float2 { d.y, -d.x } }
fn cross2(a: float2, b: float2) -> f32 { a.x * b.y - a.y * b.x }
fn unit(d: float2) -> float2 {
    let l = length(d);
    if l > 0.0 { d / float2 { l, l } } else { float2_0 }
}

fn filled(winding: i64, rule: i64) -> bool {
    if rule == EVEN_ODD { winding % 2 != 0 } else { winding != 0 }
}

// The winding number of the closed contours about q.
fn winding_at(pts: const float2[:], contours: const Contour[:], q: float2) -> i64 {
    var w = 0;
    for c in contours { w += winding_of(pts, c, q); }
    w
}
fn winding_of(pts: const float2[:], c: Contour, q: float2) -> i64 {
    var w = 0;
    for i in c.count {
        let a = pts[c.first + i];
        let b = pts[c.first + (i + 1) % c.count];
        if a.y <= q.y {
            if b.y > q.y && cross2(b - a, q - a) > 0.0 { w++; }
        } else if b.y <= q.y && cross2(b - a, q - a) < 0.0 {
            w--;
        }
    }
    w
}
// Whether q is inside the path, by `rule`.
fn contains(path: const Path&, q: float2, rule: i64 = NONZERO) -> bool {
    var pts: float2[>..<] = [];
    var contours: Contour[>..<] = [];
    flatten(path, IDENTITY, 0.1, pts, contours);
    filled(winding_at(pts, contours, q), rule)
}

// The signed area of a contour: positive when it turns clockwise on the
// screen (y down).
fn signed_area(pts: const float2[:], c: Contour) -> f32 {
    var a: f32 = 0.0;
    for i in c.count {
        let p = pts[c.first + i];
        let q = pts[c.first + (i + 1) % c.count];
        a += p.x * q.y - q.x * p.y;
    }
    a * 0.5
}

// Whether a closed contour is convex: every corner turns the same way, and
// it turns once around, not twice as a pentagram does.
fn is_convex(pts: const float2[:], c: Contour) -> bool {
    if c.count < 3 { return false; }
    var sign = 0;
    var turned: f32 = 0.0;
    for i in c.count {
        let a = pts[c.first + i];
        let b = pts[c.first + (i + 1) % c.count];
        let d = pts[c.first + (i + 2) % c.count];
        let e0 = b - a;
        let e1 = d - b;
        let x = cross2(e0, e1);
        if abs(x) > 0.000001 * (length(e0) * length(e1) + 0.000001) {
            let s = if x > 0.0 { 1 } else { -1 };
            if sign == 0 { sign = s; } else if s != sign { return false; }
        }
        turned += atan2(x, dot(e0, e1));
    }
    abs(abs(turned) - TAU) < 0.01
}

// For each point of a closed contour, the direction its fringe goes out:
// the miter of its edges' normals, pointing away from the fill, of length
// such that it moves each edge by 1 (capped at 4 where corners are sharp).
// `side` is +1 when the fill is on the edges' left (perp's side), -1 on
// their right.
fn fringe_normal(pts: const float2[:], c: Contour, i: i64, side: f32) -> float2 {
    let p = pts[c.first + i];
    let prev = pts[c.first + (i + c.count - 1) % c.count];
    let next = pts[c.first + (i + 1) % c.count];
    let n0 = perp(unit(p - prev));
    let n1 = perp(unit(next - p));
    let k = 1.0 + dot(n0, n1);
    var m = if k > 0.125 { (n0 + n1) / float2 { k, k } } else { unit(n0 + n1) * float2 { 4, 4 } };
    if k <= 0.125 && length(m) < 0.5 { m = n0; }
    // perp() is the left normal, so the fill's side, negated, is out.
    m * float2 { -side, -side }
}

fn add_vertex(out: TessVertex[>..<]&, p: float2, alpha: f32) -> u32 {
    out.push(TessVertex { p, alpha });
    (out.len - 1) as u32
}
fn add_quad(idx: u32[>..<]&, a: u32, b: u32, c: u32, d: u32) {
    idx.append([a, b, c, a, c, d]);
}

// An edge going down, from y0 to y1 > y0, with the direction the contour
// went it: +1 down, -1 up; and which contour edge it is (`local`, counting
// the edges of the contours fill_bands fills, in order), for the fringe.
struct Edge { x0: f32, y0: f32, x1: f32, y1: f32, dir: i32, id: i32, local: i32 }
fn x_at(e: Edge, y: f32) -> f32 { e.x0 + (e.x1 - e.x0) * (y - e.y0) / (e.y1 - e.y0) }

// An edge across one band: x at its top and bottom.
struct Crossing { xa: f32, xb: f32, dir: i32, edge: i32 }

// A trapezoid still growing down: between two edges, from `top`, for as
// long as the same two edges bound a span in each band.
struct OpenTrap { left: i32, right: i32, top: f32, seen: bool }

var tess_edges: Edge[>..<] = [];
var tess_ys: f32[>..<] = [];
var tess_active: Edge[>..<] = [];
var tess_band: Crossing[>..<] = [];
var tess_open: OpenTrap[>..<] = [];
var tess_trap_of: i32[>..<] = [];       // by edge id: the open trapezoid it is the left of, or -1

// The fringe goes only where the fill has an edge: along the stretches of
// the contours' edges with fill on one side and none on the other. Where
// a path crosses or overlaps itself, as a translucent stroke's outline
// does, the edges inside the fill get none (drawn over the fill, it would
// show as faint lines); and where two contours meet edge to edge, the
// edges they share get none. fill_bands finds the stretches as it sweeps:
// a trapezoid's sides are the fill's edge from its top to its bottom (two
// spans meeting with nothing between are one, so a shared edge is no
// trapezoid's side); and a horizontal edge, which makes no band, is the
// fill's edge where the spans just above and just below it differ.
//
// A stretch of a contour edge bounding the fill: from t0 to t1 along it
// (0 at its point, 1 at the next; exactly so at the ends), with the fill
// on its left (side +1, as fringe_normal's) or its right (-1).
struct FringeRun { edge: i32, t0: f32, t1: f32, side: f32 }
// A horizontal contour edge, which the sweep has no Edge for: at y, from
// x0 to x1 in the contour's direction.
struct Flat { y: f32, x0: f32, x1: f32, edge: i32 }
// A stretch of a horizontal line with fill on one side of it only: below
// (+y) or above.
struct OneSided { x0: f32, x1: f32, below: bool }

var tess_fringing = false;              // fill_bands finds the fringe's stretches
var tess_eps: f32 = 0.0;                // span ends closer than this are at the same place (0: equal)
var tess_runs: FringeRun[>..<] = [];
var tess_sorted_runs: FringeRun[>..<] = [];
var tess_run_first: i64[>..<] = [];     // by contour edge: where its runs start in tess_sorted_runs
var tess_start_side: f32[>..<] = [];    // by contour edge: the side of its run from its start, or 0
var tess_end_side: f32[>..<] = [];      // and of its run to its end
var tess_flats: Flat[>..<] = [];
var tess_next_flat = 0;
var tess_above: f32[>..<] = [];         // the spans at the bottom of the band before, as x pairs
var tess_below: f32[>..<] = [];         // and at the top of this one
var tess_pairs: float2[>..<] = [];
var tess_one_sided: OneSided[>..<] = [];

// Past this much work (edges looked at, band after band) or this many
// vertices out, a fill gives up, drawing what it has, rather than take
// minutes or run out of memory: what a path of thousands of points crossing
// each other everywhere would need. Ordinary paths, a 5,000-point outline
// included, need a small fraction of it. tess_gave_up says it did.
let MAX_WORK = 20000000;
let MAX_VERTICES = 4000000;
var tess_gave_up = false;

// The closed contours' fill by `rule`, as triangles appended to out and
// idx. `fringe` is how wide the antialiasing fringe is, in the units of pts
// (a pixel; 0 for none).
fn fill_triangles(pts: const float2[:], contours: const Contour[:], rule: i64, fringe: f32,
                  out: TessVertex[>..<]&, idx: u32[>..<]&) {
    var live = 0;
    for c in contours { if c.count >= 3 { live++; } }
    if live == 0 { return; }
    if live == 1 {
        for c in contours {
            // Not one with inner edges: the convex fill moves its outline in,
            // which would leave a gap where it meets another piece.
            if c.count >= 3 && !has_inner_edges(c) && is_convex(pts, c) {
                fill_convex(pts, c, fringe, out, idx);
                return;
            }
        }
    }
    tess_fringing = fringe > 0.0;
    tess_eps = fringe * 0.001;
    fill_bands(pts, contours, rule, out, idx);
    if tess_fringing { fringe_runs(pts, contours, fringe, out, idx); }
    tess_fringing = false;
}

// The fringe along the stretches fill_bands found: from the edge, where
// the fill's own triangles stop and a pixel is half covered, to half a
// pixel out, uncovered. Where a stretch goes on round a corner into the
// next edge's, both end on the corner's miter (fringe_normal), so that
// they meet; elsewhere (where the fill's edge goes on along another
// contour, past a crossing) square to the edge.
fn fringe_runs(pts: const float2[:], contours: const Contour[:], fringe: f32, out: TessVertex[>..<]&,
               idx: u32[>..<]&) {
    // The runs by contour edge, by a counting sort.
    var edges = 0;
    for c in contours { if c.count >= 3 { edges += c.count; } }
    tess_run_first.resize(0);
    tess_run_first.resize(edges + 1, 0);
    for r in tess_runs { tess_run_first[r.edge + 1]++; }
    for i in edges { tess_run_first[i + 1] += tess_run_first[i]; }
    tess_sorted_runs.resize(tess_runs.len, FringeRun { 0, 0.0, 0.0, 0.0 });
    for r in tess_runs {
        tess_sorted_runs[tess_run_first[r.edge]] = r;
        tess_run_first[r.edge]++;
    }
    // Each start has moved on to the next edge's: back by one.
    var e = edges;
    while e > 0 {
        tess_run_first[e] = tess_run_first[e - 1];
        e--;
    }
    tess_run_first[0] = 0;
    // An edge's runs that meet, with the fill on the same side, as one: a
    // trapezoid ends where the edge across from it changes, and its sides
    // go on in the next. They come in order down the edge. And the sides of
    // the runs from each edge's start and to its end.
    tess_start_side.resize(0);
    tess_start_side.resize(edges, 0.0);
    tess_end_side.resize(0);
    tess_end_side.resize(edges, 0.0);
    var w = 0;
    var from = 0;
    for i in edges {
        let to = tess_run_first[i + 1];
        tess_run_first[i] = w;
        for k in from..to {
            let r = tess_sorted_runs[k];
            if w > tess_run_first[i] {
                let q .= tess_sorted_runs[w - 1];
                if q.side == r.side && (q.t1 == r.t0 || q.t0 == r.t1) {
                    q.t0 = min(q.t0, r.t0);
                    q.t1 = max(q.t1, r.t1);
                    if q.t0 == 0.0 { tess_start_side[i] = q.side; }
                    if q.t1 == 1.0 { tess_end_side[i] = q.side; }
                    continue;
                }
            }
            if r.t0 == 0.0 { tess_start_side[i] = r.side; }
            if r.t1 == 1.0 { tess_end_side[i] = r.side; }
            tess_sorted_runs[w] = r;
            w++;
        }
        from = to;
    }
    tess_run_first[edges] = w;

    let h = float2 { fringe * 0.5, fringe * 0.5 };
    // The fringe vertices the last run ended on, mitered, at point
    // shared_at, for the next run to start on.
    var shared_at = -1;
    var shared_side: f32 = 0.0;
    var shared_in: u32 = 0;
    var shared_out: u32 = 0;
    var base = 0;
    for c in contours {
        if c.count < 3 { continue; }
        for i in c.count {
            if is_inner_edge(c, i) { continue; }
            let j = (i + 1) % c.count;
            let a = pts[c.first + i];
            let b = pts[c.first + j];
            for k in tess_run_first[base + i]..tess_run_first[base + i + 1] {
                let r = tess_sorted_runs[k];
                // The last run ended on this corner, mitered: it starts on
                // the same vertices.
                let shared = r.t0 == 0.0 && shared_at == c.first + i && shared_side == r.side;
                let from_corner = shared || (r.t0 == 0.0 && run_reaches(c, base, (i + c.count - 1) % c.count, r.side, true));
                let to_corner = r.t1 == 1.0 && run_reaches(c, base, j, r.side, false);
                var square = float2_0;
                if !from_corner || !to_corner { square = perp(unit(b - a)) * float2 { -r.side, -r.side }; }
                var v0: u32 = 0;
                var v3: u32 = 0;
                if shared {
                    v0 = shared_in;
                    v3 = shared_out;
                } else {
                    let p0 = if r.t0 == 0.0 { a } else { a + (b - a) * float2 { r.t0, r.t0 } };
                    let n0 = if from_corner { fringe_normal(pts, c, i, r.side) } else { square };
                    v0 = add_vertex(out, p0, 0.5);
                    v3 = add_vertex(out, p0 + n0 * h, 0.0);
                }
                let p1 = if r.t1 == 1.0 { b } else { a + (b - a) * float2 { r.t1, r.t1 } };
                let n1 = if to_corner { fringe_normal(pts, c, j, r.side) } else { square };
                let v1 = add_vertex(out, p1, 0.5);
                let v2 = add_vertex(out, p1 + n1 * h, 0.0);
                add_quad(idx, v0, v1, v2, v3);
                shared_at = if to_corner { c.first + j } else { -1 };
                shared_side = r.side;
                shared_in = v1;
                shared_out = v2;
            }
        }
        base += c.count;
    }
}

// Whether edge i of contour c (whose edges are counted from base) has a
// stretch with the fill on `side` reaching its end (at_end) or its start.
fn run_reaches(c: Contour, base: i64, i: i64, side: f32, at_end: bool) -> bool {
    (if at_end { tess_end_side[base + i] } else { tess_start_side[base + i] }) == side && !is_inner_edge(c, i)
}

// A convex contour: a fan over its outline moved in by half the fringe,
// and the fringe from there (covered) to half out (uncovered).
fn fill_convex(pts: const float2[:], c: Contour, fringe: f32, out: TessVertex[>..<]&,
               idx: u32[>..<]&) {
    // Clockwise on the screen (positive area) has the fill on the right.
    let side: f32 = if signed_area(pts, c) > 0.0 { -1.0 } else { 1.0 };
    let half = fringe * 0.5;
    let base = out.len as u32;
    for i in c.count {
        let p = pts[c.first + i];
        let n = if fringe > 0.0 { fringe_normal(pts, c, i, side) } else { float2_0 };
        add_vertex(out, p - n * float2 { half, half }, 1.0);
        if fringe > 0.0 { add_vertex(out, p + n * float2 { half, half }, 0.0); }
    }
    let stride: u32 = if fringe > 0.0 { 2 } else { 1 };
    for i in 1..c.count - 1 {
        idx.append([base, base + stride * i as u32, base + stride * (i + 1) as u32]);
    }
    if fringe > 0.0 {
        for i in c.count {
            let j = (i + 1) % c.count;
            add_quad(idx, base + 2 * i as u32, base + 2 * j as u32, base + 2 * j as u32 + 1,
                     base + 2 * i as u32 + 1);
        }
    }
}

// Any fill: in bands between the ys where edges start, end or cross, the
// spans the rule fills, as trapezoids. Exact, with no fringe of its own;
// with tess_fringing, it finds where the fringe goes (tess_runs).
fn fill_bands(pts: const float2[:], contours: const Contour[:], rule: i64,
              out: TessVertex[>..<]&, idx: u32[>..<]&) {
    tess_edges.resize(0);
    tess_ys.resize(0);
    tess_flats.resize(0);
    tess_runs.resize(0);
    var local = 0;
    for c in contours {
        if c.count < 3 { continue; }
        for i in c.count {
            let a = pts[c.first + i];
            let b = pts[c.first + (i + 1) % c.count];
            let e = (local + i) as i32;
            if a.y == b.y {
                if tess_fringing && a.x != b.x { tess_flats.push(Flat { a.y, a.x, b.x, e }); }
                continue;
            }
            if a.y < b.y { tess_edges.push(Edge { a.x, a.y, b.x, b.y, 1, 0, e }); }
            else { tess_edges.push(Edge { b.x, b.y, a.x, a.y, -1, 0, e }); }
            tess_ys.push(a.y);
        }
        local += c.count;
    }
    if tess_edges.len == 0 { return; }
    sort(tess_edges) { a, b => a.y0 < b.y0 };
    for &e, i in tess_edges { e.id = i as i32; }
    sort(tess_ys);
    tess_active.resize(0);
    tess_open.resize(0);
    tess_trap_of.resize(0);
    tess_trap_of.resize(tess_edges.len, -1);
    if tess_fringing {
        sort(tess_flats) { a, b => a.y < b.y };
        tess_next_flat = 0;
    }
    var work = 0;
    var next = 0;
    var k = 0;
    while k < tess_ys.len {
        let y_top = tess_ys[k];
        // The next distinct y below.
        var k2 = k + 1;
        while k2 < tess_ys.len && tess_ys[k2] <= y_top { k2++; }
        if k2 >= tess_ys.len { break; }
        let y_end = tess_ys[k2];
        k = k2;
        // Edges starting by now join; ones ended leave.
        while next < tess_edges.len && tess_edges[next].y0 <= y_top {
            tess_active.push(tess_edges[next]);
            next++;
        }
        var w = 0;
        for e in tess_active {
            if e.y1 > y_top {
                tess_active[w] = e;
                w++;
            }
        }
        tess_active.resize(w);
        var ya = y_top;
        while ya < y_end {
            if work > MAX_WORK || out.len > MAX_VERTICES {
                tess_gave_up = true;
                close_traps(ya, out, idx);
                return;
            }
            // The band, cut short at a crossing until none is left in it.
            // Sorted by x at its middle, which orders a band without
            // crossings the same everywhere in it; where that order differs
            // at the top or bottom of the band, two neighbors in it cross.
            var yb = y_end;
            loop {
                work += tess_active.len + 1;
                tess_band.resize(0);
                for e in tess_active {
                    tess_band.push(Crossing { x_at(e, ya), x_at(e, yb), e.dir, e.id });
                }
                sort(tess_band) { a, b => a.xa + a.xb < b.xa + b.xb };
                var cut = yb;
                for i in 0..tess_band.len - 1 {
                    let da = tess_band[i + 1].xa - tess_band[i].xa;
                    let db = tess_band[i + 1].xb - tess_band[i].xb;
                    if (da < -0.0001 && db > 0.0001) || (da > 0.0001 && db < -0.0001) {
                        let y = ya + (yb - ya) * da / (da - db);
                        if y > ya + 0.0001 && y < cut - 0.0001 { cut = y; }
                    }
                }
                if cut >= yb { break; }
                yb = cut;
            }
            band_spans(rule, ya, out, idx);
            ya = yb;
        }
    }
    let last = tess_ys[tess_ys.len - 1];
    if tess_fringing && tess_next_flat < tess_flats.len {
        // The horizontal edges along the bottom: nothing below them.
        open_spans_at(last);
        tess_below.resize(0);
        flats_at(last);
    }
    close_traps(last, out, idx);
}

// The band from ya's filled spans: each continues the open trapezoid
// of the same two edges, or starts one; open trapezoids no span continued
// end at ya. An edge is the left of at most one span in a band, so the
// open trapezoid a span continues is found through its left edge
// (tess_trap_of), not by searching them all. A span that starts where the
// one before ended (as where two contours meet edge to edge) goes on from
// it, and one of no width is none: closer than tess_eps at the band's top
// and bottom.
fn band_spans(rule: i64, ya: f32, out: TessVertex[>..<]&, idx: u32[>..<]&) {
    // A horizontal edge along the band's top: the spans above it, and
    // below it as they come.
    let flat_here = tess_fringing && tess_next_flat < tess_flats.len && tess_flats[tess_next_flat].y <= ya;
    if flat_here {
        open_spans_at(ya);
        tess_below.resize(0);
    }
    for &t in tess_open { t.seen = false; }
    var winding = 0;
    var left: i32 = -1;
    var left_at = Crossing { 0.0, 0.0, 0, 0 };
    // A span's end, until the next span's start shows whether it goes on.
    var ending = false;
    var end_at = Crossing { 0.0, 0.0, 0, 0 };
    fn same_place(a: Crossing, b: Crossing) -> bool {
        abs(a.xa - b.xa) <= tess_eps && abs(a.xb - b.xb) <= tess_eps
    }
    fn end_span(c: Crossing) {
        let t = tess_trap_of[left];
        if t >= 0 && tess_open[t].right == c.edge {
            tess_open[t].seen = true;
        } else {
            tess_open.push(OpenTrap { left, c.edge, ya, true });
            tess_trap_of[left] = (tess_open.len - 1) as i32;
        }
        if flat_here {
            tess_below.push(left_at.xa);
            tess_below.push(c.xa);
        }
    }
    for c in tess_band {
        let was = filled(winding, rule);
        winding += c.dir;
        let now = filled(winding, rule);
        if !was && now {
            if ending && same_place(end_at, c) {
                ending = false;
            } else {
                if ending {
                    end_span(end_at);
                    ending = false;
                }
                left = c.edge;
                left_at = c;
            }
        } else if was && !now && !same_place(left_at, c) {
            ending = true;
            end_at = c;
        }
    }
    if ending { end_span(end_at); }
    if flat_here { flats_at(ya); }
    // The ones not continued, out; the rest kept, in order, and found
    // where they are now.
    var w = 0;
    for t, i in tess_open {
        if t.seen {
            tess_open[w] = t;
            tess_trap_of[t.left] = w as i32;
            w++;
        } else {
            if tess_trap_of[t.left] == i as i32 { tess_trap_of[t.left] = -1; }
            emit_trap(t, ya, out, idx);
        }
    }
    tess_open.resize(w);
}

// The spans of the open trapezoids at y, in order, into tess_above: the
// band before's, at its bottom.
fn open_spans_at(y: f32) {
    tess_pairs.resize(0);
    for t in tess_open { tess_pairs.push(float2 { x_at(tess_edges[t.left], y), x_at(tess_edges[t.right], y) }); }
    sort(tess_pairs) { a, b => a.x < b.x };
    tess_above.resize(0);
    for q in tess_pairs {
        tess_above.push(q.x);
        tess_above.push(q.y);
    }
}

// The horizontal edges at y, between the spans above it (tess_above) and
// below it (tess_below): an edge's stretches with fill on one side only.
// A horizontal edge is at a band's top or the last band's bottom; one not
// (an outline of no area, lying along a line) is left out.
fn flats_at(y: f32) {
    while tess_next_flat < tess_flats.len && tess_flats[tess_next_flat].y < y { tess_next_flat++; }
    if tess_next_flat >= tess_flats.len || tess_flats[tess_next_flat].y != y { return; }
    one_sided();
    while tess_next_flat < tess_flats.len && tess_flats[tess_next_flat].y == y {
        let f = tess_flats[tess_next_flat];
        tess_next_flat++;
        let lo = min(f.x0, f.x1);
        let hi = max(f.x0, f.x1);
        // The first stretch ending past lo.
        var a = 0;
        var b = tess_one_sided.len;
        while a < b {
            let m = (a + b) / 2;
            if tess_one_sided[m].x1 <= lo { a = m + 1; } else { b = m; }
        }
        // Going +x, the edge's left (perp's side) is up.
        let side_below: f32 = if f.x1 > f.x0 { -1.0 } else { 1.0 };
        while a < tess_one_sided.len && tess_one_sided[a].x0 < hi {
            let o = tess_one_sided[a];
            a++;
            let x0 = max(o.x0, lo);
            let x1 = min(o.x1, hi);
            if x1 - x0 <= tess_eps { continue; }
            // Along the edge from f.x0, the ends exact.
            var t0 = (x0 - f.x0) / (f.x1 - f.x0);
            var t1 = (x1 - f.x0) / (f.x1 - f.x0);
            if abs(x0 - f.x0) <= tess_eps { t0 = 0.0; } else if abs(x0 - f.x1) <= tess_eps { t0 = 1.0; }
            if abs(x1 - f.x0) <= tess_eps { t1 = 0.0; } else if abs(x1 - f.x1) <= tess_eps { t1 = 1.0; }
            tess_runs.push(FringeRun { f.edge, min(t0, t1), max(t0, t1), if o.below { side_below } else { -side_below } });
        }
    }
}

// Where the spans above a line (tess_above) and below it (tess_below)
// differ: the stretches with fill on one side only, in order, into
// tess_one_sided.
fn one_sided() {
    tess_one_sided.resize(0);
    var i = 0;
    var j = 0;
    var in_above = false;
    var in_below = false;
    var x: f32 = 0.0;
    while i < tess_above.len || j < tess_below.len {
        let from_above = j >= tess_below.len || (i < tess_above.len && tess_above[i] <= tess_below[j]);
        let nx = if from_above { tess_above[i] } else { tess_below[j] };
        if in_above != in_below && nx > x {
            let n = tess_one_sided.len;
            if n > 0 && tess_one_sided[n - 1].x1 == x && tess_one_sided[n - 1].below == in_below {
                tess_one_sided[n - 1].x1 = nx;
            } else {
                tess_one_sided.push(OneSided { x, nx, in_below });
            }
        }
        if from_above {
            in_above = !in_above;
            i++;
        } else {
            in_below = !in_below;
            j++;
        }
        x = nx;
    }
}

fn close_traps(y: f32, out: TessVertex[>..<]&, idx: u32[>..<]&) {
    for t in tess_open { emit_trap(t, y, out, idx); }
    tess_open.resize(0);
}

// A trapezoid between its edges from its top to y.
fn emit_trap(t: OpenTrap, y: f32, out: TessVertex[>..<]&, idx: u32[>..<]&) {
    if y <= t.top { return; }
    let l = tess_edges[t.left];
    let r = tess_edges[t.right];
    let lt = x_at(l, t.top);
    let rt = x_at(r, t.top);
    let lb = x_at(l, y);
    let rb = x_at(r, y);
    if rt - lt <= 0.000001 && rb - lb <= 0.000001 { return; }
    let a = add_vertex(out, float2 { lt, t.top }, 1.0);
    let b = add_vertex(out, float2 { rt, t.top }, 1.0);
    let d = add_vertex(out, float2 { rb, y }, 1.0);
    let e = add_vertex(out, float2 { lb, y }, 1.0);
    add_quad(idx, a, b, d, e);
    if tess_fringing {
        side_run(l, t.top, y, 1.0);
        side_run(r, t.top, y, -1.0);
    }
}

// A side of a trapezoid, from y0 to y1 along edge e, as a stretch of the
// fill's edge along its contour edge, the fill toward +x (fill_x 1) or -x.
fn side_run(e: Edge, y0: f32, y1: f32, fill_x: f32) {
    let h = e.y1 - e.y0;
    // The same expressions as the edge's own ends give exactly 0 and 1.
    let ta = if e.dir > 0 { (y0 - e.y0) / h } else { (e.y1 - y0) / h };
    let tb = if e.dir > 0 { (y1 - e.y0) / h } else { (e.y1 - y1) / h };
    tess_runs.push(FringeRun { e.local, min(ta, tb), max(ta, tb), fill_x * e.dir });
}

// --- stroking --------------------------------------------------------------------------

// A stroke longer than this many segments is outlined in pieces of about
// this many, each tessellated alone: the band tessellator's work grows with
// the square of an outline's length, which a chart's thousand-point line, as
// one outline, makes ruinous. Pieces meet across the middle of a segment,
// where both have the same butt end, so they leave no gap; the longest
// segment in the second half of each piece is the one cut, and they do not
// overlap either unless even it is too short for the stroke's width (shorter
// than about the width, with sharp joins beside it), which only a
// translucent stroke shows.
let STROKE_CHUNK = 16;

var piece_pts: float2[>..<] = [];
// stroke_triangles' scratch: a piece's segment directions and lengths, and
// its stations.
var piece_dirs: float2[>..<] = [];
var piece_lens: f32[>..<] = [];
var st_before: u32[>..<] = [];
var st_after: u32[>..<] = [];
var st_apex: u32[>..<] = [];

// The outline of a stroke of `half` half width along the contours, as closed
// contours appended to out_pts and out_contours, to be filled by the
// nonzero rule, each group of them (Contour.group) on its own. Round joins
// and caps are flattened to `tolerance`.
fn stroke_outline(pts: const float2[:], contours: const Contour[:], half: f32, join: i64,
                  cap: i64, miter_limit: f32, tolerance: f32, out_pts: float2[>..<]&,
                  out_contours: Contour[>..<]&) {
    // Points on a circular arc about c of radius `half`, from direction d0
    // to d1 turning the short way, both ends left out.
    fn arc_points(c: float2, d0: float2, d1: float2) {
        let a0 = atan2(d0.y, d0.x);
        var sweep = atan2(cross2(d0, d1), dot(d0, d1));
        let step = 2.0 * acos(clamp(1.0 - tolerance / max(half, 0.0001), -1.0, 1.0));
        let n = clamp(ceil(abs(sweep) / max(step, 0.01)) as i64, 1, 256);
        for i in 1..n {
            let a = a0 + sweep * i / n;
            out_pts.push(c + float2 { cos(a) * half, sin(a) * half });
        }
    }
    // A join at p from direction a into direction b, on side s (+1 left,
    // -1 right of travel), between segments la and lb long: the outer side
    // gets the join; the inner side the point where the two sides' edges
    // meet, or, where that is past the end of either segment (a sharp turn,
    // short segments), a pivot through p, which the nonzero rule fills over.
    fn add_join(p: float2, a: float2, b: float2, s: f32, la: f32, lb: f32) {
        let na = perp(a) * float2 { s, s };
        let nb = perp(b) * float2 { s, s };
        let h = float2 { half, half };
        let p0 = p + na * h;
        let p1 = p + nb * h;
        let turn = cross2(a, b);
        // Turning toward the right (clockwise on the screen) makes the
        // left side the outer one.
        let outer = (turn > 0.0) == (s > 0.0);
        if abs(turn) < 0.00001 && dot(a, b) > 0.0 {
            out_pts.push(p0);
            return;
        }
        if !outer {
            let k = 1.0 + dot(na, nb);
            // How far back along each segment the sides meet.
            let back = half * abs(turn) / max(k, 0.000001);
            if k > 0.0001 && back <= min(la, lb) {
                out_pts.push(p + (na + nb) * float2 { half / k, half / k });
            } else {
                out_pts.push(p0);
                out_pts.push(p);
                out_pts.push(p1);
            }
            return;
        }
        out_pts.push(p0);
        if join == JOIN_ROUND {
            arc_points(p, na, nb);
        } else if join == JOIN_MITER {
            let k = 1.0 + dot(na, nb);
            // The miter's length over the half width is sqrt(2 / k).
            if k > 0.0001 && 2.0 / k <= miter_limit * miter_limit {
                out_pts.push(p + (na + nb) * float2 { half / k, half / k });
            }
        }
        out_pts.push(p1);
    }
    // A cap at p, the end of travel in direction d, from the left side to
    // the right; `kind` a CAP_*, or -1 for where pieces meet, a butt end.
    fn add_cap(p: float2, d: float2, kind: i64) {
        let n = perp(d);
        let h = float2 { half, half };
        if kind == 1 {              // CAP_ROUND
            out_pts.push(p + n * h);
            arc_points(p, n, d);
            out_pts.push(p + d * h);
            arc_points(p, d, n * float2 { -1, -1 });
            out_pts.push(p - n * h);
        } else if kind == 2 {       // CAP_SQUARE
            out_pts.push(p + n * h + d * h);
            out_pts.push(p - n * h + d * h);
        } else {
            out_pts.push(p + n * h);
            out_pts.push(p - n * h);
        }
    }
    fn start_outline() -> i64 { out_pts.len }
    var group = 0;
    // The outline from `first` on, a contour of its own group; its inner
    // edges skip_a_n from skip_a and skip_b_n from skip_b, counted from
    // first.
    fn finish(first: i64, skip_a: i64, skip_a_n: i64, skip_b: i64, skip_b_n: i64) {
        // The last point is often the first again.
        if out_pts.len - first >= 2 {
            let a = out_pts[first];
            let b = out_pts[out_pts.len - 1];
            if abs(a.x - b.x) < 0.00001 && abs(a.y - b.y) < 0.00001 { out_pts.resize(out_pts.len - 1); }
        }
        let count = out_pts.len - first;
        if count >= 3 {
            out_contours.push(Contour { first: first, count: count, closed: true,
                                        skip_a: skip_a, skip_a_n: if skip_a < count { skip_a_n } else { 0 },
                                        skip_b: skip_b, skip_b_n: if skip_b < count { skip_b_n } else { 0 },
                                        group: group });
            group++;
        } else {
            out_pts.resize(first);
        }
    }

    // An open stroke along piece_pts, with a cap of `start` and `end`
    // (CAP_*, or -1 for a butt end where the stroke goes on in another
    // piece, an edge inside the stroke): out along the left side, round the
    // end, back along the right, round the start.
    fn outline_piece(start: i64, end: i64) {
        let m = piece_pts.len;
        fn p(i: i64) -> float2 { piece_pts[i] }
        fn d(i: i64) -> float2 { unit(piece_pts[i + 1] - piece_pts[i]) }
        fn l(i: i64) -> f32 { length(piece_pts[i + 1] - piece_pts[i]) }
        let f = start_outline();
        let h = float2 { half, half };
        out_pts.push(p(0) + perp(d(0)) * h);
        for i in 1..m - 1 { add_join(p(i), d(i - 1), d(i), 1.0, l(i - 1), l(i)); }
        let end_edge = out_pts.len - f;
        add_cap(p(m - 1), d(m - 2), end);
        var i = m - 2;
        while i >= 1 {
            add_join(p(i), d(i) * float2 { -1, -1 }, d(i - 1) * float2 { -1, -1 }, 1.0, l(i), l(i - 1));
            i--;
        }
        let start_edge = out_pts.len - f;
        add_cap(p(0), d(0) * float2 { -1, -1 }, start);
        finish(f, end_edge, if end < 0 { 1 } else { 0 }, start_edge, if start < 0 { 1 } else { 0 });
    }

    for c in contours {
        let n = c.count;
        if n == 0 { continue; }
        if n == 1 || (n == 2 && c.closed && length(pts[c.first + 1] - pts[c.first]) < 0.00001) {
            // A dot: a round cap's circle, a square cap's square, else nothing.
            let p = pts[c.first];
            if cap == 0 { continue; }
            let f = start_outline();
            add_cap(p, float2 { 1, 0 }, cap);
            add_cap(p, float2 { -1, 0 }, cap);
            finish(f, 0, 0, 0, 0);
            continue;
        }
        fn at(i: i64) -> float2 { pts[c.first + (i % n + n) % n] }
        fn dir(i: i64) -> float2 { unit(at(i + 1) - at(i)) }   // the segment from point i
        fn len(i: i64) -> f32 { length(at(i + 1) - at(i)) }
        let looped = c.closed && n >= 3;
        let segs = if looped { n } else { n - 1 };
        if looped && segs <= STROKE_CHUNK {
            // Two loops: along the left side, and back along the right.
            var f = start_outline();
            for i in n { add_join(at(i), dir(i - 1), dir(i), 1.0, len(i - 1), len(i)); }
            finish(f, 0, 0, 0, 0);
            group--;        // the two loops are one outline
            f = start_outline();
            var i = n;
            while i > 0 {
                add_join(at(i), dir(i) * float2 { -1, -1 }, dir(i - 1) * float2 { -1, -1 }, 1.0,
                         len(i), len(i - 1));
                i--;
            }
            finish(f, 0, 0, 0, 0);
            continue;
        }
        // Pieces of about STROKE_CHUNK segments, cut across the middle of a
        // segment: a butt end both pieces share, point for point, so they
        // neither overlap nor leave a gap. An open line's first and last
        // pieces have its caps; a loop's pieces go round from the middle of
        // its first segment.
        fn mid(i: i64) -> float2 { (at(i) + at(i + 1)) * float2 { 0.5, 0.5 } }
        var from = if looped { 0 } else { -1 };     // the segment cut at the start; -1: point 0
        loop {
            // The segment cut at the end; an open line's last piece ends at
            // its last point instead, a loop's at the middle of its first
            // segment again (segment segs).
            var to = from + STROKE_CHUNK;
            let last = if looped { to >= segs } else { to >= segs - 1 };
            if last {
                to = segs;
            } else {
                // The longest segment in the second half of the piece: the
                // joins beside a cut must not reach across it, or the pieces
                // overlap there, which shows in a translucent stroke.
                var best = to;
                for k in from + STROKE_CHUNK / 2 + 1..to + 1 {
                    if len(k) > len(best) { best = k; }
                }
                to = best;
            }
            piece_pts.resize(0);
            piece_pts.push(if from < 0 { at(0) } else { mid(from) });
            for v in max(from + 1, 1)..to + 1 { piece_pts.push(at(v)); }
            if looped || !last { piece_pts.push(mid(to)); }
            outline_piece(if from < 0 { cap } else { -1 }, if last && !looped { cap } else { -1 });
            if last { break; }
            from = to;
        }
    }
}

// --- stroking, directly -------------------------------------------------------------

// The stroke of `half` half width along the contours, as triangles
// appended to out and idx with no outline and no sweep: a quad a segment,
// a fan at the outer corner of each join, caps, and a fringe `fringe` wide
// (0: none) along the edges, exact along a straight one. Where the stroke
// overlaps itself (the inner side of a sharp join between short segments,
// a crossing) it is drawn twice, which only a translucent paint shows: so
// gfx2d.goose strokes opaque paints this way, the rest through
// stroke_outline. Round joins and caps are flattened to `tolerance`.
fn stroke_triangles(pts: const float2[:], contours: const Contour[:], half: f32, join: i64,
                    cap: i64, miter_limit: f32, tolerance: f32, fringe: f32,
                    out: TessVertex[>..<]&, idx: u32[>..<]&) {
    // The body reaches w_in from the line, covered; the fringe goes on to
    // w_out, uncovered there.
    let w_in: f32 = max(half - fringe * 0.5, 0.0);
    let w_out: f32 = half + fringe * 0.5;
    let fringed = fringe > 0.0 && w_out > w_in;
    fn v(p: float2, alpha: f32) -> u32 { add_vertex(out, p, alpha) }
    fn tri(a: u32, b: u32, c: u32) { idx.append([a, b, c]); }
    // Directions on the arc from d0 round to d1 the short way, n steps.
    fn arc_n(d0: float2, d1: float2) -> i64 {
        let sweep = abs(atan2(cross2(d0, d1), dot(d0, d1)));
        let step = 2.0 * acos(clamp(1.0 - tolerance / max(half, 0.0001), -1.0, 1.0));
        clamp(ceil(sweep / max(step, 0.01)) as i64, 1, 256)
    }
    fn arc_dir(d0: float2, d1: float2, i: i64, n: i64) -> float2 {
        let a = atan2(d0.y, d0.x) + atan2(cross2(d0, d1), dot(d0, d1)) * i / n;
        float2 { cos(a), sin(a) }
    }
    // A fan from vertex `apex` over the arc about c from direction d0 round
    // to d1, and its fringe: from the vertices in0 (at w_in) and out0 (at
    // w_out) at d0 to in1 and out1 at d1, the arc's points between made
    // here.
    fn fan(apex: u32, c: float2, d0: float2, d1: float2, in0: u32, out0: u32, in1: u32, out1: u32) {
        let n = arc_n(d0, d1);
        var i0 = in0;
        var o0 = out0;
        for k in n {
            let last = k == n - 1;
            let q = arc_dir(d0, d1, k + 1, n);
            let i1 = if last { in1 } else { v(c + q * w_in, 1.0) };
            tri(apex, i0, i1);
            if fringed {
                let o1 = if last { out1 } else { v(c + q * w_out, 0.0) };
                add_quad(idx, i0, i1, o1, o0);
                o0 = o1;
            }
            i0 = i1;
        }
    }
    // The same with its ends made here too.
    fn fan_from(apex: u32, c: float2, d0: float2, d1: float2) {
        let in0 = v(c + d0 * w_in, 1.0);
        let in1 = v(c + d1 * w_in, 1.0);
        let out0 = if fringed { v(c + d0 * w_out, 0.0) } else { in0 };
        let out1 = if fringed { v(c + d1 * w_out, 0.0) } else { in1 };
        fan(apex, c, d0, d1, in0, out0, in1, out1);
    }
    // A butt or square end at e, the stroke leaving in direction u: the
    // fringe across it, and at its corners.
    fn flat_cap(e: float2, u: float2) {
        if !fringed { return; }
        let n = perp(u);
        let f = u * fringe;
        let li = v(e + n * w_in, 1.0);
        let ri = v(e - n * w_in, 1.0);
        add_quad(idx, li, ri, v(e - n * w_in + f, 0.0), v(e + n * w_in + f, 0.0));
        add_quad(idx, li, v(e + n * w_out, 0.0), v(e + n * w_out + f, 0.0), v(e + n * w_in + f, 0.0));
        add_quad(idx, ri, v(e - n * w_out, 0.0), v(e - n * w_out + f, 0.0), v(e - n * w_in + f, 0.0));
    }
    fn round_cap(e: float2, u: float2) {
        let apex = v(e, 1.0);
        let n = perp(u);
        fan_from(apex, e, n, u);
        fan_from(apex, e, u, n * float2 { -1, -1 });
    }
    // A vertex's stations: its four edge vertices, L_OUT (left of travel,
    // at w_out), L_IN, R_IN and R_OUT, for the segment ending there
    // (st_before) and the one starting there (st_after): the same four
    // where the edges meet, going straight on or on the inner side of a
    // turn, else each segment's own.
    let L_OUT = 0;
    let L_IN = 1;
    let R_IN = 2;
    let R_OUT = 3;
    let NO_APEX: u32 = 0xFFFFFFFF;

    for c in contours {
        let n = c.count;
        if n == 0 { continue; }
        if n == 1 || (n == 2 && c.closed && length(pts[c.first + 1] - pts[c.first]) < 0.00001) {
            // A dot: a round cap's circle, a square cap's square, else nothing.
            let p = pts[c.first];
            if cap == 1 {
                round_cap(p, float2 { 1, 0 });
                round_cap(p, float2 { -1, 0 });
            } else if cap == 2 {
                let x = float2 { 1, 0 };
                let y = float2 { 0, 1 };
                let o = p - x * w_in - y * w_in;
                add_quad(idx, v(o, 1.0), v(o + x * (2.0 * w_in), 1.0), v(o + x * (2.0 * w_in) + y * (2.0 * w_in), 1.0),
                         v(o + y * (2.0 * w_in), 1.0));
                flat_cap(p + x * w_in, x);
                flat_cap(p - x * w_in, x * float2 { -1, -1 });
                flat_cap(p + y * w_in, y);
                flat_cap(p - y * w_in, y * float2 { -1, -1 });
            }
            continue;
        }
        let looped = c.closed && n >= 3;
        // The contour's points, repeats dropped, and an open one's ends
        // moved for the cap: in by half the fringe for a butt cap, out by
        // the half width less that for a square one.
        piece_pts.resize(0);
        for i in n {
            let q = pts[c.first + i];
            if piece_pts.len > 0 {
                let last = piece_pts[piece_pts.len - 1];
                if abs(last.x - q.x) < 0.00001 && abs(last.y - q.y) < 0.00001 { continue; }
            }
            piece_pts.push(q);
        }
        let m = piece_pts.len;
        if m < 2 { continue; }
        if !looped && cap != 1 {
            let shift = if cap == 2 { fringe * 0.5 - half } else { fringe * 0.5 };
            let d0 = unit(piece_pts[1] - piece_pts[0]);
            let d1 = unit(piece_pts[m - 1] - piece_pts[m - 2]);
            piece_pts[0] = piece_pts[0] + d0 * shift;
            piece_pts[m - 1] = piece_pts[m - 1] - d1 * shift;
        }
        let segs = if looped { m } else { m - 1 };
        piece_dirs.resize(0);
        piece_lens.resize(0);
        for j in segs {
            let d = piece_pts[(j + 1) % m] - piece_pts[j];
            piece_lens.push(length(d));
            piece_dirs.push(unit(d));
        }
        fn dir(j: i64) -> float2 { piece_dirs[(j % segs + segs) % segs] }   // the segment from point j
        fn len(j: i64) -> f32 { piece_lens[(j % segs + segs) % segs] }
        fn interior(i: i64) -> bool { looped || (i > 0 && i < m - 1) }

        st_before.resize(0);
        st_before.resize(m * 4, 0);
        st_after.resize(0);
        st_after.resize(m * 4, 0);
        st_apex.resize(0);
        st_apex.resize(m, NO_APEX);     // the inner corner, where a join's edges meet
        for i in m {
            let p = piece_pts[i];
            if !interior(i) {
                let nl = perp(if i == 0 { dir(0) } else { dir(m - 2) });
                let lin = v(p + nl * w_in, 1.0);
                let rin = v(p - nl * w_in, 1.0);
                let lout = if fringed { v(p + nl * w_out, 0.0) } else { lin };
                let rout = if fringed { v(p - nl * w_out, 0.0) } else { rin };
                st_before[i * 4 + L_OUT] = lout;
                st_before[i * 4 + L_IN] = lin;
                st_before[i * 4 + R_IN] = rin;
                st_before[i * 4 + R_OUT] = rout;
                st_after[i * 4 + L_OUT] = lout;
                st_after[i * 4 + L_IN] = lin;
                st_after[i * 4 + R_IN] = rin;
                st_after[i * 4 + R_OUT] = rout;
                continue;
            }
            let a = dir(i - 1);
            let b = dir(i);
            let turn = cross2(a, b);
            let straight = abs(turn) < 0.00001 && dot(a, b) > 0.0;
            for side in 2 {
                let s: f32 = if side == 0 { 1.0 } else { -1.0 };
                let na = perp(a) * s;
                let nb = perp(b) * s;
                let role_in = if side == 0 { L_IN } else { R_IN };
                let role_out = if side == 0 { L_OUT } else { R_OUT };
                let inner = !straight && (turn > 0.0) != (s > 0.0);
                var met = straight;
                var m_in = p + na * w_in;
                var m_out = p + na * w_out;
                if inner {
                    // Where the edges meet, if within both segments.
                    let k = 1.0 + dot(na, nb);
                    let back = w_out * abs(turn) / max(k, 0.000001);
                    if k > 0.0001 && back <= min(len(i - 1), len(i)) {
                        met = true;
                        m_in = p + (na + nb) * (w_in / k);
                        m_out = p + (na + nb) * (w_out / k);
                    }
                }
                if met {
                    let vi = v(m_in, 1.0);
                    let vo = if fringed { v(m_out, 0.0) } else { vi };
                    st_before[i * 4 + role_in] = vi;
                    st_after[i * 4 + role_in] = vi;
                    st_before[i * 4 + role_out] = vo;
                    st_after[i * 4 + role_out] = vo;
                    if inner { st_apex[i] = vi; }
                } else {
                    let bi = v(p + na * w_in, 1.0);
                    let ai = v(p + nb * w_in, 1.0);
                    st_before[i * 4 + role_in] = bi;
                    st_after[i * 4 + role_in] = ai;
                    st_before[i * 4 + role_out] = if fringed { v(p + na * w_out, 0.0) } else { bi };
                    st_after[i * 4 + role_out] = if fringed { v(p + nb * w_out, 0.0) } else { ai };
                }
            }
        }
        // The body, a quad a segment between its stations, and the fringe
        // beside it.
        for j in segs {
            let f = j * 4;
            let t = ((j + 1) % m) * 4;
            add_quad(idx, st_after[f + L_IN], st_before[t + L_IN], st_before[t + R_IN], st_after[f + R_IN]);
            if fringed {
                add_quad(idx, st_after[f + L_IN], st_before[t + L_IN], st_before[t + L_OUT], st_after[f + L_OUT]);
                add_quad(idx, st_before[t + R_IN], st_after[f + R_IN], st_after[f + R_OUT], st_before[t + R_OUT]);
            }
        }
        // The joins: the outer corner of each turn, as a fan from the inner
        // corner (the bodies end there on that side, so the fan must reach
        // it), or from the point where the edges do not meet.
        for i in m {
            if !interior(i) { continue; }
            let p = piece_pts[i];
            let a = dir(i - 1);
            let b = dir(i);
            let turn = cross2(a, b);
            if abs(turn) < 0.00001 && dot(a, b) > 0.0 { continue; }
            let s: f32 = if turn > 0.0 { 1.0 } else { -1.0 };
            let na = perp(a) * s;
            let nb = perp(b) * s;
            let role_in = if s > 0.0 { L_IN } else { R_IN };
            let role_out = if s > 0.0 { L_OUT } else { R_OUT };
            let a_in = st_before[i * 4 + role_in];
            let b_in = st_after[i * 4 + role_in];
            let a_out = st_before[i * 4 + role_out];
            let b_out = st_after[i * 4 + role_out];
            let apex = if st_apex[i] != NO_APEX { st_apex[i] } else { v(p, 1.0) };
            if join == JOIN_ROUND {
                fan(apex, p, na, nb, a_in, a_out, b_in, b_out);
                continue;
            }
            if join == JOIN_MITER {
                let k = 1.0 + dot(na, nb);
                // The miter's length over the half width is sqrt(2 / k).
                if k > 0.0001 && 2.0 / k <= miter_limit * miter_limit {
                    let mi = v(p + (na + nb) * (w_in / k), 1.0);
                    tri(apex, a_in, mi);
                    tri(apex, mi, b_in);
                    if fringed {
                        let mo = v(p + (na + nb) * (w_out / k), 0.0);
                        add_quad(idx, a_in, mi, mo, a_out);
                        add_quad(idx, mi, b_in, b_out, mo);
                    }
                    continue;
                }
            }
            tri(apex, a_in, b_in);
            if fringed { add_quad(idx, a_in, b_in, b_out, a_out); }
        }
        if !looped {
            let u0 = dir(0) * float2 { -1, -1 };
            let u1 = dir(m - 2);
            if cap == 1 {
                round_cap(piece_pts[0], u0);
                round_cap(piece_pts[m - 1], u1);
            } else {
                flat_cap(piece_pts[0], u0);
                flat_cap(piece_pts[m - 1], u1);
            }
        }
    }
}

// --- strokes and meshes ----------------------------------------------------------------

// Pixels the curves of paths may be off by. Flattened points lie on the
// curve, so a flattened outline is inside it, by up to this much: small
// enough that the area lost is a fraction of what antialiasing blurs.
let TOLERANCE: f32 = 0.1;

// Scratch for flattening and stroking, grown once.
var flat_pts: float2[>..<] = [];
var flat_contours: Contour[>..<] = [];
var dash_pts: float2[>..<] = [];
var dash_cs: Contour[>..<] = [];
var outline_pts: float2[>..<] = [];
var outline_cs: Contour[>..<] = [];

// The flattened contours stroked as `s` says, `half` their half width in
// their units, dashed by s.dash (times dash_scale, for a pattern in other
// units), with a fringe `fringe` wide (0: none), as triangles appended to
// out and idx: straight from the lines (stroke_triangles), or, with
// `once`, outlined and filled by the nonzero rule, so that the stroke is
// drawn once where it overlaps itself, as a translucent paint needs.
fn stroke_contours(pts: const float2[:], contours: const Contour[:], s: Stroke, half: f32,
                   dash_scale: f32, tolerance: f32, fringe: f32, once: bool,
                   out: TessVertex[>..<]&, idx: u32[>..<]&) {
    fn emit(p: const float2[:], cs: const Contour[:]) {
        if !once {
            stroke_triangles(p, cs, half, s.join, s.cap, s.miter_limit as f32, tolerance, fringe, out, idx);
            return;
        }
        outline_pts.resize(0);
        outline_cs.resize(0);
        stroke_outline(p, cs, half, s.join, s.cap, s.miter_limit as f32, tolerance, outline_pts, outline_cs);
        // Each piece of the outline tessellated alone (stroke_outline's
        // STROKE_CHUNK).
        var a = 0;
        while a < outline_cs.len {
            var b = a + 1;
            while b < outline_cs.len && outline_cs[b].group == outline_cs[a].group { b++; }
            fill_triangles(outline_pts, outline_cs[a..b], NONZERO, fringe, out, idx);
            a = b;
        }
    }
    if s.dash.len == 0 {
        emit(pts, contours);
        return;
    }
    var pattern: f32[..8] = [];
    for d in s.dash { pattern.push((d * dash_scale) as f32); }
    dash_pts.resize(0);
    dash_cs.resize(0);
    dash_contours(pts, contours, pattern, (s.dash_offset * dash_scale) as f32, dash_pts, dash_cs);
    emit(dash_pts, dash_cs);
}

// The path's fill by `rule`, as triangles in the path's own space, for
// drawing at `scale` pixels a unit: the curves flattened as that needs,
// with a fringe `fringe_px` pixels wide there (0: none).
fn fill_mesh(p: const Path&, rule: i64, scale: f32, fringe_px: f32, out: TessVertex[>..<]&,
             idx: u32[>..<]&) {
    let px = 1.0 / max(scale, 0.000001);
    flat_pts.resize(0);
    flat_contours.resize(0);
    flatten(p, IDENTITY, TOLERANCE * px, flat_pts, flat_contours);
    fill_triangles(flat_pts, flat_contours, rule, fringe_px * px, out, idx);
}

// The path's stroke as `s` says, the same way (a stroke in pixels is that
// wide at `scale`); `once` as stroke_contours'. The alpha to draw it at:
// under 1 for a stroke thinner than a pixel, which is drawn a pixel wide.
fn stroke_mesh(p: const Path&, s: Stroke, scale: f32, fringe_px: f32, once: bool,
               out: TessVertex[>..<]&, idx: u32[>..<]&) -> f32 {
    let sc = max(scale, 0.000001);
    let px = 1.0 / sc;
    let width_px = (abs(s.width) as f32) * (if s.pixels { 1.0 } else { sc });
    let k = min(width_px, 1.0);
    let half = max(width_px, 1.0) * 0.5 * px;
    flat_pts.resize(0);
    flat_contours.resize(0);
    flatten(p, IDENTITY, TOLERANCE * px, flat_pts, flat_contours);
    stroke_contours(flat_pts, flat_contours, s, half, if s.pixels { px } else { 1.0 }, TOLERANCE * px,
                    fringe_px * px, once, out, idx);
    k
}

// A path tessellated once, to be drawn every frame with gfx2d.goose's
// draw(mesh, c) under any transform: its triangles in the path's own
// space, made for `scale` pixels a unit (the curves are flattened and the
// fringe sized for that scale: drawn at another, the edges come out
// softer or harder than a pixel, and at a very different one, make it
// again), and the alpha to draw it at (under 1 for a stroke thinner than
// a pixel, drawn a pixel wide).
struct Mesh {
    scale: f32 = 1.0,
    alpha: f32 = 1.0,
    indices: u32[],
    vertices: TessVertex[>..] = [],
}

fn mesh_of(out: const TessVertex[:], idx: const u32[:], scale: f32, alpha: f32) -> Mesh {
    var m = Mesh { scale: scale, alpha: alpha, indices: idx };
    for v in out { m.vertices.push(v); }
    return m;
}

// The path filled by `rule`, tessellated once for drawing at `scale`
// pixels a unit, with an antialiasing fringe unless `antialias` is false
// (for a multisampled frame, which needs none).
fn tessellate(p: const Path&, rule: i64 = NONZERO, scale: f64 = 1.0, antialias: bool = true) -> Mesh {
    var out: TessVertex[>..<] = [];
    var idx: u32[>..<] = [];
    fill_mesh(p, rule, scale as f32, if antialias { 1.0 } else { 0.0 }, out, idx);
    return mesh_of(out, idx, scale as f32, 1.0);
}

// The path's stroke as `s` says, the same; with `once`, drawn once where
// it overlaps itself, as a translucent paint needs (slower to make).
fn tessellate_stroke(p: const Path&, s: Stroke, scale: f64 = 1.0, once: bool = false,
                     antialias: bool = true) -> Mesh {
    var out: TessVertex[>..<] = [];
    var idx: u32[>..<] = [];
    let alpha = stroke_mesh(p, s, scale as f32, if antialias { 1.0 } else { 0.0 }, once, out, idx);
    return mesh_of(out, idx, scale as f32, alpha);
}

// The contours cut into dashes by an on/off pattern starting `offset` into
// it, as open contours appended to out_pts and out_contours. A negative
// length counts as 0: walked as it is, it would move the pen back and
// never reach the end.
fn dash_contours(pts: const float2[:], contours: const Contour[:], pattern: const f32[:],
                 offset: f32, out_pts: float2[>..<]&, out_contours: Contour[>..<]&) {
    fn dash(k: i64) -> f32 { max(pattern[k], 0.0) }
    var total: f32 = 0.0;
    for k in pattern.len { total += dash(k); }
    if total <= 0.0 { return; }
    for c in contours {
        let segs = if c.closed { c.count } else { c.count - 1 };
        // Where in the pattern the contour starts.
        var k = 0;
        var left = dash(0);
        // The offset wrapped into the pattern, whichever way it goes.
        var phase = offset % total;
        if phase < 0.0 { phase += total; }
        while phase > 0.0 {
            if phase >= left {
                phase -= left;
                k = (k + 1) % pattern.len;
                left = dash(k);
            } else {
                left -= phase;
                phase = 0.0;
            }
        }
        var start = -1;
        if k % 2 == 0 {
            start = out_pts.len;
            out_pts.push(pts[c.first]);
        }
        for s in segs {
            let a = pts[c.first + s];
            let b = pts[c.first + (s + 1) % c.count];
            var len = length(b - a);
            var at: f32 = 0.0;
            while len > 0.0 {
                let step = min(left, len);
                at += step;
                len -= step;
                left -= step;
                let t = at / length(b - a);
                let q = a + (b - a) * float2 { t, t };
                if left <= 0.0 {
                    if k % 2 == 0 {
                        out_pts.push(q);
                        out_contours.push(Contour { first: start, count: out_pts.len - start,
                                                    closed: false });
                        start = -1;
                    } else {
                        start = out_pts.len;
                        out_pts.push(q);
                    }
                    k = (k + 1) % pattern.len;
                    left = dash(k);
                } else if k % 2 == 0 && len <= 0.0 {
                    out_pts.push(q);
                }
            }
        }
        if start >= 0 {
            if out_pts.len - start >= 2 {
                out_contours.push(Contour { first: start, count: out_pts.len - start, closed: false });
            } else {
                out_pts.resize(start);
            }
        }
    }
}
