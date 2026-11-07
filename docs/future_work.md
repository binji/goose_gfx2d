# gfx2d: future work

Features to add, as a list of changes, each small enough to review as one
commit. Each item says what is missing, what to change, and how to check
it. Strike items out as they land.

The first sections are the work so far, by area. [Next](#next-by-value)
lists what is left, in the order it is worth doing.

## Paths

1. ~~**No `arc_to`.**~~ Done. There was no way to add a circular arc tangent to the
   line from the pen to (x1, y1) and to the line from there to (x2, y2),
   joined to the pen by a line, as the HTML canvas's `arcTo` does. It is
   how rounded corners on arbitrary polylines are drawn.
   *Change:* `arc_to(p: Path&, x1, y1, x2, y2, r)` in `path.goose`, built
   on `arc`: find the two tangent points and the center from the corner's
   half-angle, `line_to` the first, and arc to the second the short way
   round. With no pen, it is a `move_to(x1, y1)`; with the three points
   collinear, or `r` zero, a `line_to(x1, y1)`. *Check:* `test/pure/path.goose`:
   a square's corners rounded by `arc_to` have the area of
   `rounded_rect`'s, and the degenerate cases add one line.

2. ~~**`svg_path` refuses elliptical arcs (`A`, `a`).**~~ Done. Most SVG exported
   from editors uses them, so a real icon often fails to parse.
   *Change:* parse `rx ry rotation large-arc sweep x y`, the flags also
   packed without separators (`a1 1 0 00 1 1`), and convert from endpoint
   to center form as the SVG spec's appendix F.6.5 does: radii scaled up
   when too small to reach, a zero radius a line, a zero-length arc
   nothing. Emit cubics of at most a quarter turn, as `arc` does, through
   the rotation. *Check:* pure tests parsing arcs with each flag
   combination, compared with the same arcs built by `arc` and
   `transform`; a path of half-circle arcs with the area of a circle.

3. ~~**A path's rounded rect has one radius.**~~ Done. The shape `rounded_rect`
   takes a `float4` of radii for each corner, but
   `rounded_rect(p: Path&, …)` takes one, so a tab or a speech bubble
   can't be built as a path to stroke or clip by.
   *Change:* an overload taking `float4` radii in the shape's corner order,
   each clamped to half the shorter side, a zero radius a sharp corner.
   *Check:* pure area tests for mixed radii, and a headless test that the
   path's fill covers the pixels the analytic shape does.

## Text

4. ~~**No glyph positions.**~~ Done (with each character's line and its
   line's top as well). A text field needs each character's byte
   offset and x extent to place a caret, select and map a click to a
   character. `layout` (`text.goose`) has all of this in `placed_glyphs`
   but keeps it.
   *Change:* `glyph_positions(x, y, s, style) -> GlyphPosition[]`, with
   `{ byte, x, min_x, max_x }` for each character as drawn (alignment
   applied), and `byte_at(x, y, s, style, p: float2) -> i64` for the caret
   nearest a point. Keep the byte offset of each `PlacedGlyph` in `layout`
   to do it. *Check:* `test/pure/text.goose`: the extents are increasing,
   the last one ends at `measure_text`'s width, multi-byte UTF-8 offsets
   are right, and kerning and letter spacing move them as they move the
   drawing.

5. ~~**No line breaking of the program's own.**~~ Done. A program that lays out,
   scrolls or edits wrapped text itself needs the rows `text` would draw.
   `each_line` does the breaking but is internal.
   *Change:* `break_lines(s, style) -> TextRow[]`, with
   `{ start, end, next, width }` for each row (`next` past the spaces and
   newline that ended it), from `each_line`. `text` and `measure_text`
   keep using `each_line`, so the rows are the ones drawn. *Check:* a pure
   test that the rows with `wrap_width` agree with what `text` draws (via
   `layout`), that each row is no wider than the wrap width unless it is
   one word, and that newlines and runs of spaces end and start rows
   where they should.

6. ~~**`measure_text` gives a size, not where the text is.**~~ Done. With an
   alignment or a baseline other than the defaults, the program works out
   where the box lands itself.
   *Change:* `text_bounds(x, y, s, style) -> Rect`, the box `text(x, y, s,
   style, …)` draws in, from the same alignment and baseline code as
   `text`. *Check:* a headless test drawing text in each alignment and
   baseline and finding every lit pixel inside the bounds, and the bounds
   no more than a glyph's side bearing larger than the lit pixels.

7. ~~**Small text is soft.**~~ Done. Distance-field glyphs rasterized at a 48 px em
   are blurrier than glyphs rasterized at their size, below about 16 px.
   *Change:* when the text's transform is axis-aligned and the size in
   pixels is under a threshold, rasterize coverage glyphs at that size
   (stb already does, before the distance transform) into the same atlas,
   keyed by size, and draw them as images with pixel-snapped origins.
   *Check:* a headless test comparing a 12 px string's pixels with stb's
   rasterization at 12 px; `text_page` in the benchmark not slower.

## Compositing

8. ~~**Some Porter-Duff operators are missing.**~~ Done. There are source-over
   (`NORMAL`), lighter (`ADD`), copy (`REPLACE`), destination-out
   (`ERASE`) and destination-in (`KEEP`), but not source-in, source-out,
   source-atop, destination-over, destination-atop or xor.
   *Change:* `BLEND_SOURCE_IN`, `SOURCE_OUT`, `SOURCE_ATOP`,
   `DESTINATION_OVER`, `DESTINATION_ATOP` and `XOR` as layer modes in
   `layer.goose` and `composite.frag`. As with `KEEP`, the ones that clear
   the backdrop where the layer is not (`SOURCE_IN`, `SOURCE_OUT`,
   `DESTINATION_ATOP`) composite the whole target, not the layer's
   scissor. *Check:* `test/headless/layers.goose`: each mode against
   values worked out by hand, over a translucent backdrop, inside and
   outside the layer's shape.

## Platforms

9. **Tested on one machine.** gfx2d has run on Linux, Vulkan and an
   Intel UHD 620 only (the table in [gfx2d.md](gfx2d.md#platforms-tested)).
   *Change:* run `test/run_tests.py`, the showcase in a window and the
   benchmarks on Windows (D3D12 and Vulkan), macOS (Metal), and an AMD or
   NVIDIA GPU; fix what differs, and fill in the table. *Check:* the
   table, and the showcase's screenshots matching across platforms within
   a tolerance.
   *So far:* Windows 11 on an RTX 3070 Ti, with D3D12 and with Vulkan, and
   Arch Linux in WSL2 on it through Mesa's dzn: tests, the headless
   showcase (screenshots identical across the three) and benchmarks pass;
   the showcase ran in a window with Vulkan on Windows only. Still to do:
   macOS (Metal), an AMD GPU, a window with D3D12 (from the desktop
   session, not ssh) and in WSL2 (WSLg's display).

## Next, by value

What is left, ordered by what it is worth against what it costs: a
visible defect first, then the draw-call and memory costs every program
pays, then features with a cheap path through what is already built, and
last the ones that need a lot for a few programs. Each says why it sits
where it does.

10. ~~**A translucent stroke shows faint lines where it crosses itself.**~~ Done.
    Every edge of a tessellated outline gets a fringe, including the
    stretches inside the fill: where a translucent stroke crosses or
    overlaps itself (`chart_translucent` in the benchmark; any chart with
    translucent lines), its outline's inner edges draw their fringe over
    the fill, as faint lines. The convex and band fills are exact; only
    the fringe is wrong. *First because it is a defect a user sees, in a
    common drawing, and the band sweep already knows the answer.*
    *Change:* in `fill_triangles` (`path.goose`), fringe only the stretches
    of edges that bound the fill. `fill_bands` finds them: an edge bounds
    a span wherever it is the left or right side of a filled trapezoid.
    Have it record, per edge, the y-ranges where it bounded a span and on
    which side (a list of `{ edge, y0, y1, side }` in a tess array), and
    build the fringe quads from those ranges instead of from whole edges,
    the normal still `fringe_normal`'s at the ends and interpolated
    between. Edges that bounded nothing (fully inside, or on both sides
    filled) get none. The convex fill (`fill_convex`) is unchanged.
    *Check:* `test/pure/path.goose`: for a bow tie, a pentagram under
    NONZERO, and a translucent stroke's outline (`tessellate_stroke` with
    `once`), no fringe vertex of coverage 0 lies inside the fill (tested
    with `contains`), and the fringe's area is the fill boundary's length
    times half a pixel; the existing area and outside-fringe tests still
    pass. A headless test draws a half-transparent self-crossing stroke
    and finds the crossing's pixels the same as the stroke's elsewhere.
    `chart_translucent` not slower.
    *As done:* the stretches come from the trapezoids: a trapezoid's sides
    are the fill's edge from its top to its bottom, recorded as it is
    emitted, and an edge's pieces joined where they meet. Two spans in a
    band that meet with nothing between are one span, so an edge two
    contours share is no trapezoid's side and gets no fringe. Horizontal
    edges, which make no band, get it where the spans just above and below
    them differ. A stretch ends on the corner's miter where the fill's edge
    goes on into the next edge of its contour, and square to the edge at a
    crossing. The old fringe was worse than faint lines: it took one side
    for a whole contour, from a point beside its longest edge, so where
    that point had fill on both sides (a pentagram under nonzero, the
    tests' crossing polyline) the path had no fringe at all, and where the
    side changed along a contour (a bow tie, an even-odd pentagram) part of
    the fringe went inward. The tests check each of these.
    *Measured* (record, ms, Arch in WSL2 on the RTX 3070 Ti machine, three
    rounds): `many_contours` 5.8 to 0.8 and `stripes` 0.52 to 0.14, the
    side test's winding numbers gone; `big_path` 10.5 to 11.0;
    `self_crossing` 8.1 to 8.6, with 22,572 triangles for 9,976, a fringe
    it mostly lacked; `chart_translucent` 13.6 to 15.3, so the check is
    not met. Its 1,250 small fills a frame pay for sorting and joining
    each fill's stretches by edge; the fringe it had before was cheaper
    because it fringed every edge.

11. ~~**Shapes and paths break each other's batches.**~~ Done. Shapes are instances
    pulled from a storage buffer by the `shape` pipeline; paths are
    triangles from a vertex buffer by the `mesh` pipeline; a run of one
    ends the other's batch, so a UI of panels with a chart each draws
    twice per panel (`ui_scene`: 120 draw calls for 60 panels). *Second:
    every mixed scene pays it, every frame, and nothing else in the
    renderer is worth as much.*
    *Change:* one pipeline that pulls both. Its vertex stream is a `u32`
    reference per vertex, no attributes beyond it: for a shape, the
    instance's index and which of its quad's (or ring's) corners this
    vertex is; for a mesh, the index of a vertex in a mesh-vertex storage
    buffer (the vertex buffer as it is today, bound as storage). The
    vertex shader fetches from `Instances` or `MeshVertices` by the
    reference's top bit and emits the same varyings as the two shaders
    do today, with a flat kind telling the fragment shader which path to
    take (`mesh.frag`'s body becomes a branch of `shape.frag`'s, uniform
    per primitive). `Frame.base` goes, since references are absolute;
    `SHAPE_QUAD`/`RING`/`INTERIOR` become corner codes in the reference.
    `BATCH_SHAPES`, `RINGS` and `MESH` merge into one batch kind that
    splits on blend, image, mask and, for meshes, clip (or move the mesh
    clip into the mesh vertex, as the instance carries its own, so that
    it splits on nothing shapes do not). `BATCH_SOLIDS` keeps its
    pipeline (it exists to skip the fragment work). Uploads: a shape
    costs six references (24 bytes) on top of its instance; a mesh the
    same as today.
    *Check:* `ui_scene` draws fall from 120 to a handful (the text's
    glyph batches and the paths in one run); `circles` and `path_fills`
    within 10% in `record`, `end` and `gpu`; every headless test and the
    showcase's screenshots unchanged.
    *As done:* as above, with the mesh's paint and clip in a `MeshDraw`
    record (8 bytes, shared by a mesh's vertices and reused while it is
    the same) that each vertex names in place of its paint, so mesh
    vertices stay 24 bytes and meshes split on nothing shapes do not.
    `mesh.vert` and `mesh.frag` are gone; a mesh's alpha is a smooth
    varying of its own beside the flat color. The interior split
    (`BATCH_SOLIDS`) was what doubled `ui_scene`'s draws to 240 since
    the item was written; it now splits a rectangle that interrupts a
    batch only at 65,536 pixels or more (`solid_break_pixels`), so a
    background or a full-screen fill is still split and a panel is not.
    *Measured* (ms, before to after, medians of three rounds, alternating;
    the RTX 3070 Ti machine, Windows): `ui_scene` 240 draws to 2 and
    `mixed_shapes` 117 to 2. But the check is not met: `circles` `end`
    0.18 to 0.25 and `gpu` 0.26 to 0.28 on Vulkan, 0.37 to 0.50 and 0.45
    to 0.53 on D3D12; `path_fills` 0.35 to 0.38 and 0.40 to 0.48 on
    Vulkan, 0.68 to 0.81 and 0.64 to 0.82 on D3D12; and `ui_scene`, for
    all its draws saved, `end` 0.28 to 0.23 and `gpu` 0.31 to 0.38 on
    Vulkan, 0.55 to 0.62 and 0.54 to 0.63 on D3D12 (on Arch in WSL2,
    through dzn, where a draw costs more, its `end` 5.03 to 2.19). So
    the frame is cheaper for the driver but costs about 0.1 ms more to
    upload and draw. Run without uploading the references, `circles` is
    back to the old times: a shape's six references (24 bytes, 1.1 MB to
    1.4 MB for `circles`) and the upload call they add are the cost, with
    the heavier vertex shader. *Tried instead:* a slot of six vertices a
    `u32`, found from `gl_VertexIndex` and a base pushed per batch, a
    shape one slot (4 bytes) and a mesh one per two triangles of indices
    pulled from a storage buffer. It uploaded less for shapes (`circles`
    1.2 MB) but was no faster for them, and slower for paths (`path_fills`
    `gpu` 0.52 on Vulkan, 0.94 on D3D12; an index fetched a vertex, and
    the slots and padding 0.3 MB more), so it was dropped. What would
    win the time back is fewer, larger uploads (one buffer for the
    frame's storage, at offsets), not fewer bytes. The headless
    showcase's screenshots differ in 28 channels of 3.7 million, by one
    level.

12. ~~**No color filter on a layer.**~~ Done. Grayscale, sepia, hue rotation, a
    brightness or contrast change, or a tint of a whole group (a disabled
    panel, a damaged sprite flashing) take a layer each in other
    libraries and here take nothing: there is no way to run the layer's
    colors through a matrix. *Third: an afternoon in the composite
    shader, and a feature programs ask for early.*
    *Change:* `LayerDesc.color_matrix: ColorMatrix` (a `gfx::mat4` plus
    a `float4` offset, identity by default) applied in
    `composite.frag` to the layer's straight-alpha color before opacity
    and blending, alpha run through the matrix too so a matrix can fade.
    Constructors in `color.goose`: `grayscale(amount)`, `sepia(amount)`,
    `hue_rotate(radians)`, `saturate(k)`, `brightness(k)`, `contrast(k)`,
    `tint_matrix(c)`, and `mul(a, b)` to chain them; the SVG `feColorMatrix`
    numbers for grayscale and sepia, so results match browsers. An
    identity matrix skips the multiply (a flag in the uniforms).
    *Check:* `test/headless/layers.goose`: a red circle under `grayscale(1)`
    comes out its Rec. 709 luminance, under `hue_rotate(2π/3)` green,
    under a fading matrix at half alpha, and under the identity exactly
    as without; pure tests that `mul` composes and `grayscale(0)` is the
    identity.
    *As done:* `ColorMatrix` is four `float4` rows and a `float4` offset
    (feColorMatrix's 5×4), not a `gfx::mat4`, so `color.goose` stays free
    of gfx and its pure tests cover it (`apply(m, c)` runs one on a
    color). `hue_rotate` takes turns, as every hue in gfx2d does, not
    radians. Added `flash(c, t)`, the color moved toward c with alpha
    kept, since a tint (a multiply) can't turn a sprite white, and
    `is_identity`. The constructors compute in f64 and round once, so
    each is the identity exactly at its "none" and skips the multiply.
    The shadow isn't filtered. *Measured:* red under `grayscale(1)` is
    54,54,54 (0.2126); under `hue_rotate(1/3)` 0,113,0; at half alpha
    127; a matrix one millionth off the identity, through the multiply,
    differs from the plain layer in no channel, edges included.

13. ~~**No bitmap fonts, so pixel-art text has no way to be drawn.**~~ Done.
    `gfx2d.md` tells pixel-art programs to use a sprite sheet for text,
    and then leaves them to lay it out: coverage glyphs cut at half are
    illegible a few pixels high. *Fourth: the pixel-art audience is a
    main one for a library like this, and the layout code exists.*
    *Change:* `bitmap_font(tex, cell_w, cell_h, chars) -> Font` in
    `text.goose`: a sheet of equal cells read left to right, top to
    bottom, one per character of `chars` (and `bitmap_font(tex, glyphs:
    BitmapGlyph[])` with a rect and advance each, for proportional
    sheets). A `FontEntry` gains a kind; `metrics_of`, `advance_of`,
    `resolve_glyph` and `kern_of` answer from the cells (ascent the cell
    height, no kerning, a missing character the fallback's or a blank),
    so `measure_text`, `break_lines`, `glyph_positions`, `text_bounds`
    and `byte_at` work unchanged. `text` draws a bitmap glyph as an image
    instance of its cell, nearest-sampled, the size scaling the cell
    (`size` is the cell height), on whole pixels when the transform is
    whole. *Check:* a headless test under `pixel_canvas` with a 3x5 sheet
    of digits: each glyph's cell lands exactly, `measure_text` is the
    cells' width, alignment and wrapping work, a character not in the
    sheet is blank; `examples/pixel_art.goose` draws its HUD with it.
    *As done:* `BitmapGlyph`'s fields are `ch, x, y, w, h, advance, top`
    (advance 0 is w; top how far below the line's top it sits). The
    handle has bit 30 set to tell it from the C layer's; an entry holds
    the sheet and its glyphs' range in one array, compacted on
    `release`. A missing character in a grid font is a blank cell wide;
    in a proportional one a space's width if it has one, half its height
    if not. The outline style is ignored for it, and `text_glyphs` moves,
    turns and colors its glyphs as any. *Measured:*
    `test/headless/bitmap_font.goose`: every glyph of an 11-glyph sheet
    over two rows, under `pixel_canvas`, at 2x in the target from a
    fractional position, aligned right and center, on the alphabetic
    baseline, wrapped, with a missing character, moved by
    `text_glyphs`, and after another font's release: 0 pixels wrong in
    each; text in one is 2 draws under `pixel_canvas` (the text, and the
    canvas).

14. ~~**No text glow, and no soft text shadow.**~~ Done. An outline exists
    (`TextStyle.outline`); a glow (a soft halo, for game titles, HUD text
    over a scene, focused labels) does not, nor a soft drop shadow: a
    shadow today is the text drawn again, offset, with hard edges (as
    goose_imgui's `text_shadow` does), and a layer blur is a heavy way to
    get either. *Fifth: the distance field gives both nearly free, within
    a limit worth stating.*
    *Change:* `TextStyle.glow: f64` (its reach in pixels), `glow_color:
    Color` and `glow_offset: float2` (zero for a halo; a soft shadow is a
    glow offset down and right, in a dark color). `text` adds a second
    glyph instance under each glyph with `FLAG_GLOW`, at the offset, whose
    coverage in `shape.frag` is the distance mapped from 1 at the edge to
    0 at the reach (a smoothstep), its quad grown by the reach. The glow
    instances of a whole string go before its glyphs, so that one
    letter's shadow never covers the letter before it. The field reaches
    `GLYPH_PAD` texels at the 48 px em, so a glow is exact to an eighth of
    an em (4 px at 32 px) and is clamped there; past it, rasterize the
    glyph with a wider pad into a slot keyed by the pad, or say in the
    docs that larger glows are a layer with a blur. Small (coverage)
    glyphs draw a glow from the distance glyph at their size instead.
    `text_glyphs` moves, scales, turns and colors a glyph's glow with it.
    goose_imgui would then give `text_shadow` a softness, and outline,
    glow and shadow could be drawn in one pass in place of its three.
    *Check:* a headless test that a glowing glyph's pixels fall off
    monotonically from the edge to the reach and are untouched beyond it,
    the glyph's own pixels the text color; that an offset glow's pixels
    are the halo's moved by the offset; that a letter's shadow is under
    its neighbor, not over it. `text_labels` with a glow within twice its
    time.
    *As done:* as planned, the reach clamped to `GLYPH_PAD` (the docs
    say a wider glow is a layer with a blur). `GlyphEdit.glow` colors a
    glyph's glow in `text_glyphs`, whose block is still called once a
    glyph; its glyphs wait in an array until the string's glows are
    added. Bitmap fonts' glyphs have no glow. goose_imgui's
    `text_shadow` is not changed here. *Measured:*
    `test/headless/text_glow.goose`: red falls off monotonically from an
    I's edge and is 0 past the reach (and past 4 px when 100 is asked
    at 32 px), no red on the I's fully covered pixels; the offset glow
    is the halo moved, to the level; with a shadow cast left, the first
    l's stem keeps its fully covered pixels white (drawn glyph by glyph,
    2 of them went blue); small text keeps its glyphs' full pixels;
    `text_glyphs` moves the glow with its glyph to the level. New bench
    case `text_glow`, `text_labels` with a shadow on every glyph: 1.94
    ms a frame against 1.39 on Windows D3D12 (1.4x; 18,000 instances,
    still 1 draw).

15. ~~**Every layer in a frame holds a texture the size of the target.**~~ Done.
    A layer's texture comes from the pool for the whole frame (`pooled`
    marks it used until the next frame begins), so a frame with 20 small
    layers keeps 20 textures of 1920x1080x4 bytes, 166 MB, for the cards
    in `small_layers`; and the pool keeps them for eight frames. Clearing
    and compositing are already scissored, so the time is right; the
    memory is not. *Sixth: a real cost for a UI of many cards, but a
    change through the pass structure.*
    *Change:* two parts. First, hand a layer's texture back to the pool
    when its composite is recorded (`used = false` after the last pass
    that reads it), so sequential layers share one texture: that alone
    takes `small_layers` to a few textures and is a dozen lines. Second,
    size the texture to its contents: a layer's bounds are known when its
    block closes, before anything is uploaded, so `layer` can pick the
    pass's target then, sized to the drawn bounds (grown by the blur's
    reach, rounded up to 64) and give the pass an origin. `Frame` gets
    the origin, subtracted in the vertex shaders; `clip_coverage` and the
    paints that use `gl_FragCoord` add it back; the composite samples the
    layer from the origin. Nested layers and masks (`clip_path`) compose
    the same way. *Check:* `stats()` gains the pool's bytes; `layers`,
    `small_layers` and `blur` show a fraction of today's; every headless
    layer, clip and blur test unchanged, including a layer under a
    rotated clip and a blurred layer at the target's edge.
    *As done:* as planned, and blurs, backdrop copies and masks are fitted
    too. The layer's texture is picked when its block closes, so its
    passes draw into a placeholder until then, passes being records; a
    block that draws nothing on the target drops its passes outright, the
    pass it was opened over going on, batches and all. A texture is chosen
    among those free since the layer's first pass, so an outer layer never
    takes what a layer inside it used. `pooled_fit` takes the smallest
    that fits within twice the area: more, and a small layer would keep a
    large texture alive for good. Every layer now clears with the pass, so
    the clearing composite is gone, a draw call less a layer. Reads stop
    at the last texel a texture holds, as the sampler did at the target's
    edge, so a blurred layer there is the same to the pixel. Fixed on the
    way: a mode that composites the whole target (`BLEND_KEEP` and the
    like) read whatever the pool's textures held past what the layer drew
    (alpha 255 where it should be 0, a blurred `SOURCE_IN` after a frame
    with a full-target blur); it now finds nothing there. Fitted textures
    get `POOL_IDLE_OTHER` unless they are the target's size, so a small
    layer drawn only now and then makes its texture again.
    *Measured* (`pool_bytes`, 1080p, Windows D3D12, before to after):
    `small_layers` 622.1 MB to 1.7 MB, `layers` 165.9 to 8.3 (its circles
    cover the target, so one texture), `blend_layers` 165.9 to 67.6,
    `path_clips` 41.5 to under 0.1, `blur` 16.1 to 16.1 (a layer over
    most of the target has nothing to save, so that case does not show a
    fraction). Draws fall by one a layer: `small_layers` 100 to 80, `layers`
    60 to 40. Times alternated with the old code over two rounds showed
    no consistent change. `test/headless/layer_fit.goose` draws
    19 scenes fitted and at the target's size: no channel differs by more
    than a level.

16. **A layer can't blur what is behind it.** A frosted panel (a pause
    menu or a ping wheel over the game, a sheet over a scrolled page)
    shows the scene behind it blurred. A layer blurs its own contents; for
    a mode that blends with the backdrop, `composite_mode` copies what is
    under the layer (`blur_pass` with a sigma of 0), but never blurs it.
    *After the layer textures (15): a blurred backdrop is one more
    target-sized texture a layer, and what it wants is the same scissored,
    pooled passes.*
    *Change:* `LayerDesc.backdrop_blur: f64`, a sigma. Before the layer's
    contents are composited, the target under the layer's drawn bounds
    (grown by the blur's reach, and scissored to them) is copied out of
    the pass, from its resolve when multisampled, and blurred with
    `blur_plan` and `blurred`, at a lower resolution from
    `BLUR_DOWNSAMPLE_FROM` as a layer's own blur is. It is composited back
    masked by the layer's own alpha (a `backdrop` flag in
    `CompositeUniforms`: the blurred backdrop where the layer is, the
    target untouched where it is not), and then the layer over it in its
    own mode, so that a panel drawn at half opacity over it tints the
    blur. The mask is the layer's coverage, so a rounded panel blurs only
    inside its corners. The copy has to close the target's pass and open
    it again, as a blend mode's does; drawing a frosted panel costs a pass
    break, which the docs should say. `LayerDesc.backdrop_saturate` (a
    factor, 1 by default) would be a cheap addition in the same shader
    (frosted glass usually raises it), or the color filter (12) could take
    the backdrop.
    *Check:* `test/headless/layers.goose`: stripes under a layer with a
    `backdrop_blur` of 4 come out, inside the layer's shape, as the same
    stripes blurred by a layer's own `blur` of 4 (within the tolerance the
    blur's other tests use), and exactly as they were outside it; a
    rounded rect's corners leave the stripes sharp; a half-opaque white
    layer is the blurred stripes lightened by half; a multisampled target
    the same. A `backdrop_blur` benchmark of a few panels over a busy
    scene, with its pass count.

17. **Sprites from several sheets alternate draw calls.** A batch is one
    image, so sprites drawn in depth order from two sheets take a draw
    call each (`sprites_alternating`: 2,000 draws for 2,000 sprites). A
    game with a tileset, a character sheet and an effects sheet pays it
    all frame. *Seventh: it matters to one kind of program, and that
    program can pack its sheets into one texture itself today.*
    *Change:* a `SpriteAtlas` that packs textures the program adds into
    one pooled texture, shelf-packed as the glyph atlas is (`pack` in
    `text.goose`, shared), copied in with the blur pipeline's copy pass;
    `atlas_add(atlas, tex) -> Rect`, and `image(atlas, rect, …)` is the
    plain `image` with that source rect. No shader change, any sizes.
    A texture array (`gfx::texture_array`, a layer per sheet of one
    size, `sampler2DArray` as a second image binding and a layer index
    in the paint) would avoid the copy and the packing's waste; the
    atlas is simpler and serves more cases, and sheets of one size can
    be packed losslessly. *Check:* `sprites_alternating` with its two
    sheets in an atlas: 1 draw call; a headless test that an atlased
    sprite's pixels match the plain image's, and that an atlas that fills
    says so and keeps drawing from what it holds.

18. **A retained mesh is uploaded every frame.** `tessellate` makes a
    `Mesh` once, but `draw(mesh)` transforms every vertex on the CPU and
    writes it into the frame's vertex buffer again (`big_path_retained`:
    1 MB a frame for 20,000 triangles). A map or a large static drawing
    pays record and upload time in proportion to its size, every frame.
    *Eighth: the CPU side is already fast (0.06 ms for that mesh); the
    gain is upload bandwidth, for programs with large static geometry.*
    *Change:* `upload(mesh) -> GpuMesh` putting the vertices and indices
    in buffers of their own, and `draw(GpuMesh, paint)` as a batch kind
    that binds them and pushes the draw's transform, color, paint index
    and alpha in a uniform block (the vertex shader applies the transform;
    the fragment shader multiplies the vertex color by the uniform's).
    The fringe stays at the mesh's own scale, as `draw(mesh)`'s does. The
    one-pipeline change (11) makes this a reference range into another
    storage buffer rather than a new pipeline. `release(GpuMesh)`.
    *Check:* `big_path_retained` as a `GpuMesh` uploads 0 bytes and its
    `end` drops; a headless test that `draw(GpuMesh)` under a transform
    matches `draw(mesh)` pixel for pixel.

19. **Rectangle clips go through the shader.** An axis-aligned
    `clip_rect` is a clip-chain entry evaluated per fragment; a hardware
    scissor would discard the pixels outside before the fragment shader
    runs. *Ninth, and only in part: the chain is cheap, the shape batches
    carry their clip per instance so a scissor (per draw) would split
    them (`clips`: 100 clips in 1 draw today), and the scissor has no
    antialiasing at fractional edges. It wins only where most of what is
    drawn lies outside: a scrolled list.*
    *Change:* keep the chain, and add the scissor as an optimization a
    batch opts into: when a `clip_rect` is axis-aligned on whole pixels
    (or antialiasing is off) and is the only clip, mesh batches under it
    (which already split per clip) get a scissor instead of a chain
    entry, and shape batches get one when the block's instances are all
    under the same clip. *Check:* a new benchmark of a list ten times
    taller than its clip, scrolled; `clips` still 1 draw call; the clip
    tests unchanged.

20. **No complex-script shaping.** Text is laid out glyph by glyph with
    pair kerning: Arabic, Devanagari, Thai, and ligatures and contextual
    forms in any script come out wrong. *Last: HarfBuzz is a large C++
    dependency, the API has to grow runs and bidi, and most of this
    library's programs draw Latin, which is right already.*
    *Change:* `src/text/shape.c` over HarfBuzz (fetched by CMake, built
    as a static library, behind an option off by default), shaping a run
    into glyph ids, advances and offsets that `layout` places instead of
    `each_glyph`'s; line breaking from the shaped runs' cluster
    boundaries; and bidi (FriBidi, or HarfBuzz's own) for mixed direction.
    *Check:* pure tests shaping an Arabic word into its joined forms and
    an "fi" ligature in a font that has it, with the layout API's
    positions agreeing with the drawn glyphs.

~~**goose_gfx creates a transfer buffer per upload.**~~ Done in goose_gfx:
uploads up to 4 MB go through one upload buffer kept for the device's
life, mapped with cycling (`gfx_staging_map` in `gfx_resources.c`).
