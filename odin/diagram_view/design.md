# Diagram painting on macOS Metal

Design review for `emaki_diagram_view`, Odin dev-2026-12. This step delivers only this document. Future implementation, tests and `Paint.lean` belong in `odin/diagram_view`. No changes to dependencies, build tasks or other packages. The host owns the window, input, document edits, pass and submission. No Swift, GPUI linkage, SVG export, extra backend or GUI launch.

## Reviewed invariants

The visual reference is `.raven/emaki-baseline/crates/emaki-gpui/src/kit/diagram_canvas/render.rs`. The companion contracts are `emaki-diagram-core/src/{model,eval,shape,svg,camera,spatial,routing}.rs` under the same crates root. Use the actual types and procedures in `../diagram` and `../../vendor/gekko/{paths,text,metal}`. Canvas order, fallback colors and screen dimensions take precedence over SVG export conventions. Extend canvas strokes to include connector dashes and phase as requested.

### One visible item, one ordered group

Borrow a matching document, catalog, scene ID and spatial index at one revision. Require unique item IDs across kinds and matching index z values. Project the canvas size through `camera_visible_world_rect`. Use `index_query_rect_handles` with adequately sized query scratch, consume its borrowed slots before reuse and filter by `element_in_scene` and element visibility. Missing scene means the first scene or main. Keep ascending bytewise (z, id) across both kinds. Locked elements remain visible. Never use hit priority or hash iteration for paint.

Account for visual overhang. The hit scene's zero-width element boxes and obstacle routes alone cannot bound strokes, heads, labels or handles. At scene preparation maintain a view-owned diagram spatial index of conservative paint bounds where needed, union candidates by ID and restore the same total order. Include curve control hulls, full transformed ellipse bounds, stroke joins, actual routed geometry, label boxes and interaction extents. Expand for fixed screen sizes in world units using zoom. Recompute affected bounds when dependencies change. Final clipping always applies.

Use one tagged sequence with ranges into stable typed arrays. Only adjacent like operations may coalesce. Expanding spans must reproduce the following sequence exactly.

1. Draw the world grid with Gekko Metal quads. Start at multiples of 20 world units, doubling the step until it spans at least 8 logical points. Use ceil at the visible minimum, inclusive maxima and 1-point gray dots at alpha 0.35. Bound integer counts before iteration.
2. For each element, emit each evaluated path's fill then stroke in definition order. Follow with slot labels, missing-shape name, selection outline, single-selection adjustment diamonds, eight resize squares, rotate square and requested ports. Selection and ports stay inside this item's group.
3. A connector occupies its own sorted position. Emit shaft, label, start head and end head. Use `route_capacity` and `route_connector` with empty obstacles as in the canvas, including manual waypoints, attachment resolution, warnings and returned label offset. Consume only the returned count. Use `arrow_capacity` and `arrowhead_geometry` with first/last tips, returned directions and world width. Skip absent heads. Filled heads use nonzero fill and open heads use solid stroke.
4. Append preview elements in supplied order, marquee, then preview connector. Preview IDs do not replace committed items. Use blue fill at 0.2 and 1-point stroke at 0.7 where enabled. The marquee is closed and the connector bends via (to.x, from.y) only for orthogonal routing. Both use 1-point strokes with [4, 3] logical dashes.

### Coordinates and paint

* Evaluate once per changed shape with `evaluate_shape` in Full mode or `fallback_shape`. Read `local_paths.cmds` for exact curves. World paths already sample arcs. Preserve Move, Line, Quadratic, Cubic and Close with controls first. Keep all subpaths of one fill together. Transform local points with `element_world` (reflect around center, then rotate). Ports, adjustment points, text AABBs, routes and heads are already world data.
* Gekko has no arc verb. For local center/radii and signed radian sweep, split into chords before transforming. With R = max radius × zoom × max target scale, choose a count covering the entire sweep with angular step d ≤ π/2 and R d² / 8 ≤ 1/16 physical pixel by the interpolation error bound. Preserve the evaluated final endpoint, full turns and sweep sign. Skip zero sweep and nonpositive radii per canvas degeneracy policy. Reject nonfinite data and excess subdivisions before conversion or looping.
* Logical position is canvas origin plus `camera_world_to_screen_f64`, or origin + (world − pan/100) × z with z = `camera_zoom_f64` positive. Multiply world width, dash lengths, phase and font size by z once. Pass absolute logical commands to `paths.prepare` with the full logical and physical target. Device scale enters through that target and text raster scale. Intersect target, host clip and canvas, then intersect label bounds for text. Use Gekko's half-open path sample clips and sprite/quad pixel rounding. Empty intersections draw nothing.
* Use `selection_handles_world` unchanged. Connect resize indices 0,2,4,6 and close at width 1. Paint 9-point squares, rotate center 24 points beyond north along rotated up, adjustment diamonds of radius 5 and 16-segment port rings of radius 5 and width 2. Use nonzero overlay fills. Show the requested element's ports plus any hovered port. Blue HSL (0.6,0.8,0.5) changes to orange (0.1,0.9,0.5) for hover and adjustments. Flips affect evaluated content. Resize names follow the rotated box. Invert pointer position by removing canvas origin then calling `camera_screen_to_world_f64`. Delegate to `hit_selection_handles` with the displayed adjustments. Its 8-point hit radius, lock guard and adjustment/rotate/resize precedence are independent of painted size.
* Keep optional rendering fields in ID-keyed shape, class and item tables, with element labels keyed further by slot and connector text by ID. Match `resolve_style` presence semantics, defaults then ancestors then child then inline, stopping on missing/repeated classes or STYLE_CHAIN_MAX. Use `resolved_stroke_width` directly. An explicit empty dash overrides presets. Support dashed [6,4], dotted [1,3], missing-shape [6,4], odd arrays, signed phase, butt/round/square caps and miter/round/bevel joins with default limit 4. Invalid nonpositive dash entries select solid. Reject nonfinite numeric inputs.
* Parse #RGB, #RGBA, #RRGGBB and #RRGGBBAA. Multiply alpha once by clamped opacity and pass straight RGBA to paths. Invalid or absent fill is omitted. Default stroke is 15% gray with element opacity, opaque for the canvas connector fallback. Shape and preview fills use even-odd. None suppresses fill. Norm keeps HSL lightness L, Lighten and LightenLess add 40% and 20% of 1−L, Darken and DarkenLess multiply by 0.6 and 0.8. Preserve alpha.

### Real labels in the mixed pass

Editing text overrides each matching element slot, including an empty draft. Use projected text AABBs, the unrotated element box for the fallback shape name and a 200 × 24 logical box centered at routed label position. Keep text upright. Default to 14 world units, 12 for fallback, minimum 1 logical point. Use canvas dark gray and host font by default. Split hard lines, wrap by measured width at whitespace then grapheme stops, consuming at least one cluster. Center lines with Gekko metrics, `centered_pen_x`, `baseline_y` and 1.2 × size line spacing. Bound repeated shaping work.

Use `text.line_init`, `rasterize` at `scale_for_target`, and `upload` during preparation. Cache the resulting premultiplied sprites. Gekko's `emit_sprites` is private and `encode_composite` owns a pass. Use public `text.plan_draw` for snapped origin and scissor. Precompute `text.Sprite_Constants` from the full sprite rectangle with `metal.ndc_x/y`. Bind the existing text painter pipeline, one 32-byte vertex record at slot 0 and sprite texture at fragment slot 0. Draw a four-vertex triangle strip starting at zero under the planned scissor. Clipping never stretches the glyphs. No new shader.

## Ownership, limits and publication

The host lends a ready renderer for the lifetime of both painters. Serialize preparation, publication and encoding. Borrow input slices and strings only during preparation, copying retained keys and data. Destroy evaluation scratch, successful shapes, lines and bitmaps after consumption. A candidate owns its arrays and references to immutable, stable-address prepared paths and sprites. Release each last owner with the corresponding destroy procedure. Retire generations only after host completion notification for outstanding submissions. Never wait for a free slot.

Key geometry by content revision including dependent endpoints, catalog and style, camera, origin, target and device. Key sprites by text, font, size, color and both scales. Clip or color changes can reuse compatible paths. Rebuild only invalidated records outside encode. Gekko paths bake absolute placement, so changed projection requires fresh preparation. Repeated frames at unchanged inputs perform no evaluation, shaping, allocation, upload or pipeline creation.

Proposed inclusive ceilings are three live generations including staging, 65,536 scene items, 262,144 grid dots, 8,192 mixed spans, 4,096 sprites, 1 MiB of label bytes, 16 MiB cumulative shaped input, 1,048,576 expanded commands, 64 MiB live preparation scratch and 256 MiB retained payload across generations. Count array capacity, copied keys, texture payload and Metal buffers, charging shared resources once. Reserve conservative creation headroom before allocating. Apply Gekko per-object limits and its whole-pass 4,096 path draws and 2³⁰ sample tests. Use checked u64 sums, products and alignment before narrowing to int, u32 or i32. Exceeding capacity returns a limit or busy result without truncation.

Validate every range, tag, clip, color, target, device, resource and sprite placement, including the final invisible record. Call `paths.validate_draws` on the entire ordered path array so text cannot reset the work budget. On any failure unwind the candidate and preserve the previous generation and cache. Publish by one owner swap after success.

Borrow one active compatible single-sample BGRA8Unorm encoder with full viewport and default raster state. The host guarantees the attachment matches the supplied target. Recheck generation, device, painter readiness and all spans before the first setter. With immutable inputs, each `paths.emit_paths` subrange passes the same checks. Interleave with `metal.emit_quads` and the sprite bindings above. Set full scissor before grid work and restore full after visible work. Empty work touches nothing. Leave bindings dirty. Never open, end, retain or submit the encoder. No production readback or synchronous waits.

## Proof obligations and acceptance matrix

Future `Paint.lean` must prove that filtering ordered unique item ranks and expanding contiguous spans preserves lexicographic item and within-item order, including the grid prefix and preview suffix. Prove checked append and product guards bound every prefix, range end and aggregate cost, and rejection preserves the published sequence. Prove inverse projection for each handle center and the constant 24-point displacement using exact arithmetic, positive zoom and a unit rotation pair. Subtract origin, divide by zoom, restore pan, subtract center and apply transpose rotation to recover local box offsets. Tie hypotheses to Odin guards. No sorry, admits or new axioms. Numerical accuracy, hit ties, Metal ownership and pixels require tests.

| Gate | Fixtures and required evidence |
| --- | --- |
| CPU ordering and visibility | Compare the expanded stream with hand-written expectations for mixed equal-z IDs, lexical z, hidden/default/other scenes, negative cells, overhanging heads and handles, selected items occluded by later items, previews and empty clips. |
| CPU geometry and style | Check controls and endpoints, both flips, arbitrary rotation, positive/negative full ellipses, multiple contours, missing shapes, all routing and head kinds, inheritance cycles, explicit zero, dash phase, shorthand alpha and every shade. Round-trip handles at zoom extremes, tied centers and locked items. |
| CPU failure and reuse | Inject exact and one-over limits, overflow, NaN, allocation/upload failure, stale device, bad last sprite and aggregate path excess across text. Require unchanged generation, zero encoder mutations, no leaks and successful retry. Count zero warm allocations and stable resource identities across 1,000 encodes with bounded in-flight submissions. |
| Metal composition | Exercise overlapping translucent paths, holes under both rules, curved and reflected outlines, dashed routes and heads, grid, selections, ports and previews. Reverse order and verify changed overlap. Include prior narrow scissor, fractional origin and all four clip edges. |
| Metal text and rollback | Compare real wrapped Unicode, draft, fallback and connector glyphs between paths against independently placed Gekko bitmap bytes. Check untouched exterior, later path coverage, empty labels and a seeded target after late rejection. |

Run every Metal family at 1× and 2× backing scale with camera zoom 1 and 1.375 at each, plus unequal rounded target ratios. Use the production borrowed encoder on a private offscreen texture. Only the harness blits to shared storage with 256-byte aligned rows, waits, checks completion and decodes BGRA. Compare every pixel to independent fixture geometry and source-over on the 4 × 4 path lattice. Require exact untouched bytes and at most two byte levels per channel for exact coverage. For curves allow only the additional coverage of samples within 1/8 physical pixel of the analytic edge. Report worst coordinates, expected and actual channels, scale and zoom. Missing Metal, skipped cases or incomplete logs fail acceptance.

## Verification handoff

Run from the repository root in the foreground. Retain complete combined output and final process status for each gate under `.raven`. The coordinator owns full-suite execution and task integration.

| Command | Status for this design step | Future complete log |
| --- | --- | --- |
| `odin test odin/diagram_view -vet -out:.raven/diagram-view` | Not run, no Odin sources or tests yet | `.raven/diagram-view-test.log` |
| `.raven/raven lean prove odin/diagram_view/Paint.lean` | Not run, theorem file pending | `.raven/diagram-view-proof.log` |


## Pipe tables and editor geometry

A connector label interrupts its own shaft with a three-point margin around the shaped label. A short connector keeps its shaft and places the label beside it.
