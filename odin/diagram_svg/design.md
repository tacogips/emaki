# Standalone diagram SVG export

Design for `emaki_diagram_svg` on Odin dev-2026-12, macOS. Export one immutable editor revision to compact UTF-8 SVG in memory. The Metal host supplies data only. Exclude UI, GPU calls, file I/O, JSONL loading, external libraries, sibling edits and task integration.

Reviewed the exporter and inline tests in `.raven/emaki-baseline/crates/emaki-diagram-core/src/svg.rs`, class resolution in `model.rs`, and the contracts in `../diagram_edit/{session,project,model}.odin`, `../diagram/{model,shape,eval,routing,spatial}.odin` and `../diagram_catalog/types.odin`. The following invariants are implementation requirements. Only the Rust baseline has been tested.

## Proposed API and ownership

- `export_svg(snapshot: edit.Snapshot, opts: Options, allocator: mem.Allocator) -> (Owned_Svg, Status)` borrows a live `edit.snapshot(session)` synchronously. Keep the session, catalog and options stable until return. No retained references or mutation. Reject missing doc or geo and mismatched record counts or IDs. A nil catalog is legal.
- Default options select the document default scene, padding 16 and no background. Use presence-aware fields so zero padding and empty strings survive. Allow an optional borrowed slice of (shape ID, edit.Visual_Style) defaults. The caller can extract these from aligned catalog metadata. Reject duplicate or unknown keys and inconsistent projected widths. Use the catalog's width alone for shapes without supplied full defaults. **Snapshot alone loses other shape defaults.** Byte parity with a richer Rust catalog requires supplying those fields. No dependency on the catalog loader.
- On success return one move-only byte slice plus its allocator. `svg_destroy(^Owned_Svg)` releases it once and zeros the value, safe after failure or repeat destruction. The allocator must support reclamation and outlive the result. On Invalid_Input, Invalid_XML, Capacity, Geometry or Out_Of_Memory return zero ownership and no partial bytes. Distinguish checked size overflow from allocation failure. Propagate geometry allocation failures, including false from flattening, without substituting a missing shape.
- Build only indices, obstacles and reusable workspace for the call. Fold bounds first, then repeat the same traversal into a checked growable byte buffer, allocating the exact final slice before commit. Check every size sum, product, reserve, append and copy length. Use explicit allocation throughout, including sorting, class traversal and formatting. Defer cleanup on every exit. Destroy each evaluated shape before advancing, reset flattened points and contours per path, reuse route storage and destroy Eval_Scratch at return. Keep peak temporary storage proportional to scene indices, style data, the largest item workspace and output bytes. No accumulating session region or implicit temp allocator.

## Reviewed invariants

### Selection and paint order

Join `snapshot.geo` to `snapshot.doc` by kind and original index. Use `dg.doc_default_scene_id` and `dg.element_in_scene` for both kinds. An absent record scene always means the document default, even when exporting another scene. Include visible elements (locked included) and all matching connectors. Build obstacles from those elements in document order with `dg.element_world_aabb(el, 0)`. Route against the entire projection and this obstacle slice.

Sort a separate list by ascending UTF-8 bytes of z, then ID, then element before connector, then source index for stability. Never enumerate a map for output. Clip IDs use zero-based sorted item rank including connectors and evaluated slot index including unlabeled slots. Session validation excludes duplicate item IDs, so test exact ties directly on the comparator.

### Geometry and bounds

Use `dg.catalog_get`, full `dg.evaluate_shape` or `dg.fallback_shape` on lookup miss. Emit world `paths`. Flatten their world commands with `dg.flatten_cmds` for bounds, since cached points belong to local paths. Preserve the evaluator's sampled world lines for transformed arcs. Use `dg.route_capacity` and `dg.route_connector`, consuming only the returned count. Retain routed geometry even with warnings. For nonempty routes use first and last tips with the corresponding returned directions and `dg.arrowhead_geometry` in ARROW_MAX_CMDS storage. Respect presence, count and filled flags.

After each item the optional rectangle equals the union of all nonempty contributions so far. Use `dg.rect_from_points`, `rect_expand` and `rect_union`. Expand each path's flattened bounds by half the nonnegative stroke width if stroked, otherwise zero. Width defaults to one. Expand route points and each flattened head separately by half the clamped width. Rust constructs heads with clamped width for bounds and original resolved width for painting. Ignore labels, clips, element boxes and background in this fold. If empty start at (0,0,0,0), then expand once by max(padding,0). Use min x, min y, width and height for both viewBox and background. Preserve operation order.

### Style and bytes

Resolve present fields from shape defaults (elements only), ancestor classes through leaf, then inline style. Follow first matching class in the full doc until missing or repeated ID, then overlay in reverse. Size traversal by document class count. The projection carries only width and `dg.resolve_style` stops at 256. Preserve explicit zero, empty and empty dash array. Ignore opaque extras and unused font or layout fields.

Emit exactly the Rust root with xmlns then viewBox, optional background rect, sorted items and closing svg, without declaration or final newline. Use double quotes and the literal whitespace of svg.rs. For each command write M/L/Q/C immediately followed by space-separated operands, or Z, with one trailing space per command. A uses absolute radii, rotation 0, large flag for |sweep| > π, sweep flag for sweep ≥ 0 and the endpoint. Routes use M then L.

- Elements emit paths in evaluation order, then each matched slot's clipPath rect from its world AABB immediately followed by centered text referencing `clip-{order}-{slot_index}`. Look up the exact slot key in full labels. Connectors emit route, start head, end head, then optional label at route.label_pos without clipping.
- Path attributes follow d in order of fill, stroke, optional stroke-width, stroke-linecap, stroke-linejoin, stroke-miterlimit, stroke-dasharray (comma only), stroke-dashoffset and opacity. Append missing-shape dash "4,4" last only when no dash array is present. Default fill #ffffff and stroke #000000. Disabled paint uses none. Routes and unfilled heads use none for fill, filled heads use stroke.
- Mirror shade's # prefix and six ASCII byte radix-16 parse, including Rust's accepted leading plus. On failure or normal fill preserve input. Lighten channels toward 255 and darken toward zero by 0.4 or 0.2 for Less, round half away from zero and emit lowercase two-digit hex per channel. Text uses fill from color or #000000, middle anchor and dominant baseline, then optional font-size and font-family.
- One bounded formatter must match Rust f64 Display for every numeric field. Use shortest round-tripping decimal digits with Rust's halfway choice, expand positional zeros without exponent, omit integral .0 and preserve -0. Compare exact bits as inputs to formatter tests. Reject nonfinite inputs used in export and nonfinite computed coordinates or sizes. Do not mask geometry drift by rounding or using tolerance.

### XML safety and parity boundary

Scan original text once, preserving valid UTF-8. Encode ampersand, less-than, greater-than, double quote and apostrophe respectively as `&amp;`, `&lt;`, `&gt;`, `&quot;`, `&apos;` in both text and attributes, including background, shaded or unchanged paints, cap, join, color and font family. Existing entity-looking text receives the same treatment. Only fixed markup, internal decimal indices and formatted numbers bypass escaping. Never interpolate arbitrary IDs or opaque bytes.

Accept XML 1.0 characters U+0009, U+000A, U+000D, U+0020–D7FF, U+E000–FFFD and U+10000–10FFFF. Reject malformed UTF-8 and forbidden characters in emitted values atomically with Invalid_XML. Rust strings cannot contain malformed UTF-8 and svg.rs passes forbidden scalars through. This deliberate exception avoids malformed XML. Escaping protects markup structure. It does not sanitize CSS or authorize external resource loading.

## Acceptance matrix

Use paired typed fixtures built through edit.session_init and snapshot and the equivalent Rust DiagramDoc and ShapeCatalog. A test-only Rust driver calls the original export_svg. Compare complete bytes, length and first differing offset without XML normalization. Keep generated drivers, oracle outputs, binaries and logs under `.raven`. No runtime Rust dependency.

| Case | Required evidence |
| --- | --- |
| svg_is_deterministic_and_escapes_clipped_labels | Reproduce the 100×100 diagonal and main slot, all five metacharacters, clip-0-0, repeated identical bytes and Rust equality. |
| svg_viewbox_uses_shape_and_arrowhead_geometry | With zero padding require 20 30 20 20 for the inset unstroked line. Separately union the width-2 route (0,0) to (100,0) with the expanded bar head, height greater than 2. Compare both full outputs. |
| Scene and order | Empty/default/explicit scenes, absent scenes, hidden and locked records, equal z with mixed kinds, bytewise Unicode IDs, shuffled storage, skipped slots, negative padding and background. Verify obstacle order separately. |
| Geometry | Rotations, flips, curves, arc flags at ±π and beyond, multiple contours, missing shape, attached and free endpoints, avoidance, waypoints, degenerate routes, both ends and every head kind. Compare world commands, flattened bounds, label positions and final SVG. |
| Styles and numbers | Rich defaults, cyclic, missing and >256 classes, inline overrides, dash presence, all shades, invalid hex, signed zero, halfway cases, subnormals, extrema and seeded finite bit patterns against Rust Display. |
| XML | Inject all five characters, entity-like text, attribute breakout strings, Unicode and legal whitespace into every string sink. Compare safe bytes to Rust and parse for expected nodes and attributes. Reject NUL, forbidden controls, U+FFFE/FFFF and malformed UTF-8 with no result. |
| Ownership | Fail each allocation and resize in turn through final commit on a mixed scene. Require explicit failure, zero leaks, unchanged snapshot and successful retry. Check overflow paths, repeated exports, output after session/catalog destruction, double destroy and bounded scratch across many items. |
| Svg.lean | Prove escaping distributes over concatenation and emits only safe literals or complete predefined entities for valid input. Prove the optional rectangle fold encloses every contributed expanded rectangle and empty input uses the origin fallback. Use exact ordered coordinates and nonnegative padding. No admits or new axioms. Native fixtures cover floating arithmetic, flattening, sorting, allocation and correspondence to Odin. |

## Verification evidence

From repository root the existing isolated Rust workspace matched the baseline core src tree by recursive diff. Both named Rust tests passed, 2 passed and 28 filtered, exit 0. Complete log `.raven/diagram-svg-session-28-design-rust-final.log`. Reproduce in the foreground with

```sh
MISE_OFFLINE=1 mise x rust@1.100.1 -- cargo --config "build.build-dir='$PWD/.raven/diagram-rust/target'" test --offline --locked --manifest-path .raven/diagram-rust/Cargo.toml --target-dir .raven/diagram-rust/target -p emaki-diagram-core --lib svg::tests::
```

Earlier attempts exited 1 (unselected Cargo shim, `.raven/diagram-svg-session-28-design-rust.log`), 101 (external build lock, `.raven/diagram-svg-session-28-design-rust-retry.log`) and 101 (target directory alone left the same lock, `.raven/diagram-svg-session-28-design-rust-local.log`).

Pending implementation, no exit status or logs yet for the following foreground checks. Include fixture comparisons and allocator sweeps in the package tests. Record each final exit and complete log path. Incomplete logs cannot pass.

```sh
mise exec -- odin test odin/diagram_svg -vet -out:.raven/diagram-svg-tests
.raven/raven lean prove odin/diagram_svg/Svg.lean
```

The coordinator owns mise integration and the full `mise run test` suite.
