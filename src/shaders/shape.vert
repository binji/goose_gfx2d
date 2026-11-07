// The shape pipeline's vertex shader, for shapes and paths alike: each
// vertex is a reference (shape.glsl) to a shape instance's corner or to a
// mesh vertex, fetched from the storage buffers, so that shapes and paths
// drawn in turn are one draw.
//
// Each instance is a quad around its shape, grown by a pixel and a half for
// the edge's antialiasing, in local space; the fragment shader gets the
// local position and decides coverage. A large plain rectangle is drawn as
// two pieces instead: the quad less its interior (SHAPE_RING), 24 vertices,
// by shape.frag, and the interior (SHAPE_INTERIOR), six, by solid.frag. A
// mesh vertex is already in pixels; the fragment shader paints it as
// mesh.frag did, by its KIND_MESH.
#include "shape.glsl"

layout(location = 0) in uint a_ref;

layout(std430, set = 0, binding = 0) readonly buffer Instances { Instance inst[]; };
layout(std430, set = 0, binding = 1) readonly buffer MeshVertices { MeshVertex mesh_vertices[]; };
layout(std430, set = 0, binding = 2) readonly buffer MeshDraws { MeshDraw mesh_draws[]; };
// view: the target texture's size in pixels, and the pixel of the frame at
// its corner.
layout(set = 1, binding = 0) uniform Frame { vec4 view; };

layout(location = 0) out vec2 v_local;
layout(location = 1) flat out uint v_kind;
layout(location = 2) flat out uint v_flags;
layout(location = 3) flat out vec4 v_geom;
layout(location = 4) flat out vec4 v_radii;
layout(location = 5) flat out vec4 v_color;
layout(location = 6) out vec2 v_user;
layout(location = 7) flat out uint v_paint;
layout(location = 8) flat out uint v_clip;
layout(location = 9) flat out float v_px;      // one pixel in local units
layout(location = 10) flat out vec2 v_sc;      // the sine and cosine of a sector's half angle
layout(location = 11) out float v_cover;       // a mesh's: its alpha, interpolated; 1 for a shape

const vec2 corners[6] = vec2[6](vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(1.0, 1.0),
                                vec2(-1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, 1.0));

// gfx2d.goose's SHAPE_*, a shape reference's drawing: the quad, the ring
// (the quad less the interior) or the interior.
const uint SHAPE_QUAD = 0u;
const uint SHAPE_RING = 1u;
const uint SHAPE_INTERIOR = 2u;
// The ring: a strip along each side, between the quad's corners (outer) and
// the interior's, two triangles each, as a corner (0 to 3 around) and
// whether it is the interior's.
const vec2 around[4] = vec2[4](vec2(-1.0, -1.0), vec2(1.0, -1.0), vec2(1.0, 1.0), vec2(-1.0, 1.0));
const uint ring_corner[24] = uint[24](0u, 1u, 1u, 0u, 1u, 0u,  1u, 2u, 2u, 1u, 2u, 1u,
                                      2u, 3u, 3u, 2u, 3u, 2u,  3u, 0u, 0u, 3u, 0u, 3u);
const uint ring_inner[24] = uint[24](0u, 0u, 1u, 0u, 1u, 1u,  0u, 0u, 1u, 0u, 1u, 1u,
                                     0u, 0u, 1u, 0u, 1u, 1u,  0u, 0u, 1u, 0u, 1u, 1u);

vec4 to_clip(vec2 pixel) {
    vec2 p = pixel - view.zw;
    return vec4(p.x / view.x * 2.0 - 1.0, 1.0 - p.y / view.y * 2.0, 0.0, 1.0);
}

void main() {
    if ((a_ref & REF_MESH) != 0u) {
        MeshVertex v = mesh_vertices[a_ref & ~REF_MESH];
        MeshDraw d = mesh_draws[v.draw];
        vec4 color = unpackUnorm4x8(v.color);
        gl_Position = to_clip(v.pos);
        v_local = v.user;
        v_kind = KIND_MESH;
        v_flags = 0u;
        v_geom = vec4(0.0);
        v_radii = vec4(0.0);
        // The color is the same at every vertex of a mesh, its alpha not.
        v_color = vec4(color.rgb, 1.0);
        v_cover = color.a;
        v_user = v.user;
        v_paint = d.paint;
        v_clip = d.clip;
        v_px = 1.0;
        v_sc = vec2(0.0);
        return;
    }
    uint mode = (a_ref >> 5) & 3u;
    uint vertex = a_ref & 31u;
    Instance s = inst[a_ref >> REF_SHIFT];
    vec2 extent;
    if (s.kind == KIND_RECT || s.kind == KIND_ELLIPSE || s.kind == KIND_GLYPH) {
        extent = s.geom.xy;
    } else if (s.kind == KIND_PIE) {
        extent = vec2(s.geom.x);
    } else {
        extent = vec2(s.geom.x + s.geom.w);
    }
    if ((s.flags & FLAG_STROKE) != 0u) extent += vec2(s.geom.z * 0.5);
    if ((s.flags & FLAG_GLOW) != 0u) extent += vec2(s.geom.z);
    if (s.kind == KIND_SHADOW) extent = s.geom.xy + 3.0 * s.geom.z;
    // A pixel and a half in local units, along each local axis.
    vec2 scales = vec2(length(s.m.xy), length(s.m.zw));
    extent += 1.5 / max(scales, vec2(1e-6));

    // One pixel in local units: how far in local space a step to the next
    // pixel goes, along x and along y, averaged, so rotation leaves it
    // alone. The transform is affine, so it is the same over the quad, and
    // the fragment shader need not take derivatives for it.
    float det = s.m.x * s.m.w - s.m.y * s.m.z;
    float px = max(0.5 * (length(vec2(s.m.w, -s.m.y)) + length(vec2(-s.m.z, s.m.x))) / max(abs(det), 1e-12), 1e-6);
    // The interior (gfx2d.goose's has_interior): fully covered, a pixel or
    // more inside the corners' reach.
    float r = max(max(s.radii.x, s.radii.y), max(s.radii.z, s.radii.w));
    vec2 inner = max(s.geom.xy - r - px, vec2(0.0));
    vec2 p;
    if (mode == SHAPE_RING) {
        p = around[ring_corner[vertex]] * (ring_inner[vertex] != 0u ? inner : extent);
    } else if (mode == SHAPE_INTERIOR) {
        p = corners[vertex] * inner;
    } else {
        p = corners[vertex] * extent;
    }
    gl_Position = to_clip(s.m.xy * p.x + s.m.zw * p.y + s.t);

    v_local = p;
    v_kind = s.kind;
    v_flags = s.flags;
    v_geom = s.geom;
    v_radii = s.radii;
    v_color = s.color;
    v_user = s.lm.xy * p.x + s.lm.zw * p.y + s.lt;
    v_paint = s.paint;
    v_clip = s.clip;
    v_px = px;
    v_sc = vec2(sin(s.geom.y), cos(s.geom.y));
    v_cover = 1.0;
}
