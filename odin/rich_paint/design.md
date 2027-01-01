# Rich text painting on macOS Metal

Design review for Odin dev-2026-12. The acceptance criteria below are pending implementation. The reference is commit `6937479572a8e8fa83aecd514469fa73a44d409d`, under `crates/emaki-gpui/src/kit/rich_editor`. In `rich_text_element.rs`, prepaint builds ordered collections and paint drains them under two masks. `text_rows.rs` resolves styles. `view.rs` adds media children after the text element. In Odin, `rich_layout/{plan_types,types,build,runs,native}.odin` already supplies the shaped plan and most prepaint output.

## Boundary and parent API

Keep implementation, tests, proofs and replay under `odin/rich_paint`. The parent owns document updates, layout, viewport and palette selection, base surface fill, event handling, IME queries, media decoding and presentation. No wrapping, measuring document strings, style cascade, hit testing, height cache, window or event loop here.

Proposed public operations, all fallible and serialized by the parent on its render thread:

- `painter_init(renderer, text_painter, allocator, limits)` borrows ready Gekko resources and owns reusable scratch and a bounded device cache. `painter_destroy` requires no pending frames. Keep owners at stable addresses.
- `begin_frame(painter, command_buffer, descriptor, target, logical_size)` validates the actual parent attachment and returns a unique frame handle. Use Gekko's pass validation before opening the encoder. Require the same device, single-sample BGRA8Unorm 2D render target, positive dimensions and finite scales. The parent controls clear/load, store, encoder boundaries and commit.
- `prepare_panel(frame, view, panel)` returns an immutable panel handle scoped to the frame. Panel parameters include target-space origin, bounds and ancestor clip, gutter flag, base label font and line height, gutter/background, selection, composition and cursor colors, paint metadata and media provider. The parent supplies current layout inputs and matching content/style revision. Reject stale or inconsistent combinations before emission.
- `encode_panel(frame, panel_handle, encoder)` borrows the active full-target encoder. Parent calls determine panel order and allow unrelated drawing between panels. Bind required pipeline, viewport, scissor, textures and constants on entry and after callbacks. Leave a documented full-target scissor and require the next user to rebind its pipeline. Never clear, close, submit or present inside a panel.
- `submit(frame)` transfers all encoded panel pins together to one completion token when the parent takes responsibility for commit. Reserve token storage before encoding so this transition cannot fail for allocation. `abort(frame)` discards unsubmitted work only after the parent guarantees the buffer will never execute. `complete(token, status)` retires submitted work once after terminal GPU success or failure. Queue completion notifications to the owner thread. A parent using Gekko's window cycle must distinguish abandonment from actual submission and retain pins until confirmed completion.

### Information missing from View

Two source distinctions cannot be reconstructed reliably from glyphs or colors. Carry the following alongside the borrowed View from the same build inputs. Validate lengths, indices, monotonic ranges and revision. Do not guess based on piece count, color equality or row height.

1. Rust collects ordinary wrapped lines separately from sized or justified fragments. Supply a per-text-segment class keyed by line and segment byte range, shared by all wraps. Use the source decision (justify alignment or active size fragments), including final justified rows. The same face size can occur in either class. A View alone supports one ordered piece stream but cannot guarantee cross-class overlap parity.
2. `build.odin` appends a segment fill, then row highlights, mark fills and a selection fill, including block selection. `Background` carries only rect and color. For native plans preserve that array literally by default. Never add `Row.selection` over it. For synthesized views with selection omitted, require an explicit mode and insertion offsets before the next row's backgrounds. For disjoint bidi selection replacing a single logical fill, supply its exact index and replacement count, then emit the ordered visual rectangles once at that position. Keep all unrelated fills, including identical translucent ones. These offsets must come from producer metadata or a caller-authored background stream. Without provenance exact substitution is unavailable. Reject requests for substitution without it.

These are integration requirements for exact parity. No change to the layout package is part of this design.

## Reviewed ordering invariant

Define the reference sequence for each panel before batching. Expand every span to its original operations. The result must equal this sequence after stable removal of empty or fully clipped operations. Equal keys never authorize moving an item across another draw.

1. Fill the optional 40-point gutter, then draw decimal labels in the gutter mask. The Rust rich host defaults to gutter off. Use text rows with `visual.wrap_index == 0` only, including empty text lines. A leading block consumes index zero. Never relabel a continuation when scrolling. Shape only the new one-based line number with the base font, using checked addition, Gekko label metrics, x = max(0, 40 − measured width − 5), row y and base line height.
2. Under the text mask emit the complete background sequence above, including selected media markers. No global sorting by fill type.
3. Draw ordinary text, then sized/justified text. Preserve row, piece and glyph iteration order within each group. Keep each line's synthesized underline and strike with its text, after its ink and before the next line. Rust delegates those details to GPUI. Use `Piece.style` colors, opacity already resolved, optional decoration colors and thickness in points. Use the union of visual advance intervals from x to x + advance.x, normalizing endpoints, keeping gaps and spaces, and merging only touching or overlapping equal strips within a contiguous style run. Never stretch a strip across a bidi gap. Zero thickness or empty extent emits nothing.
4. Draw composition strips over the supplied `Row.marked` fragments, then all present `Row.caret` quads in row order. Preserve exact bar, block, underline and marker-edge rectangles. No extra caret from the selection head. Explicit composition ink extends the Rust element, which records composing geometry without a separate paint pass. Follow `odin/metalview/paint.odin` for strip placement. Underline and two-point composition start at min(baseline + 1, row bottom − thickness). Center strike at baseline − 0.35 × face ascent.
5. Invoke visible media draws last, as siblings in `view.rs`. Match `raw_media` and `media` by ID from the same snapshot, preserving provider child order (plan order by default). Pass ID, translated **full** slot and effective visible clip to a synchronous callback. Use the intersection of raw slot, published clipped slot, text mask and parent clip. Skip empty intersections. The callback must enforce this scissor even when switching pipelines. Preserve source crop and scale when the raw top is negative. No shrinking to fit the visible slot. Missing content may explicitly leave a slot empty. Reject mismatched pairs.

## Geometry and raster contract

`View.rows` carries paint data. `visible` contains clipped interaction geometry and lacks glyphs. All coordinates already include layout scroll, alignment and viewport offset. Translate by panel origin exactly once. Use the published viewport for text and the adjacent left gutter when enabled. Intersect each with panel, ancestor and target. Do not clip glyph overhang to integer IME rows or cull solely by row top.

For each glyph use `faces[glyph.face].postscript_name`, its point size, the u16 ID and the absolute, y-down baseline pen `glyph.origin`. `emit_pieces` already applies justification and subtracts native y offsets. Never add piece origin, reconstruct a pen from advances, reverse RTL runs, sort by byte, reapply traits or reshape document text. Resolve the exact CTFont and verify returned name and size. Fail explicitly on substitution or invalid face index. Draw the supplied IDs with CTFontDrawGlyphs in a correctly flipped/scaled bitmap context, retaining ink bearings, fractional pen phase and color glyphs. Use existing Darwin bindings, `CF.Range` for every CF range, matching signed CFIndex and compatible foreign signatures across linked packages. Release every owned CF/CG object on all paths.

Use `metal.edge_to_pixel` on each logical edge e for logical length L and actual attachment dimension N, independently per axis:

    E(e) = clamp(ceil((e / L) * N - 0.5), 0, N)
    pixels([a,b)) = [E(a), E(b))

Use the same shared edge for adjacent masks. Intersect integer sprite bounds with this box without moving the original sampling origin. Empty or reversed intervals never reach Metal. Quads use `metal.quad_pixel_box` with straight normalized RGBA. Text textures use premultiplied source-over. Widen integer sums before arithmetic, validate finite edges, sizes, colors and scales, check counts, strides, byte products, device limits and narrowing before allocation or upload.

## Batching and ownership

Follow `odin/diagram_view/{frame,view}.odin` for typed slabs, adjacent spans and retained submissions. Use `metal.emit_quads` and Gekko text validation and borrowed emission for sprites. The inspected `vendor/gekko/text/{painter,interleave}.odin` exposes immutable whole-texture sprites and batched constants. It exposes no glyph atlas or subtexture coordinates. Reuse a compatible parent atlas through a borrowed provider if supplied. Otherwise the target needs a shared, bounded page cache and region sampling path on the same Gekko device and encoder. Whole-sprite upload alone does not implement atlas reuse. Keep this difference visible in acceptance results.

Key entries by device, exact face and size, glyph ID, both scales, raster phase and rendering mode, plus color if baked. Cache immutable regions with guard pixels. Pin pages for pending and submitted frames. Never overwrite storage still in use. Flush on incompatible page, mask, pipeline, callback or batch capacity. Preserve order across page switches, including A/B/A. Reuse slab capacity, store indices across growth and bound retained bytes including retired pages. Measure warm allocations, uploads and draw calls. Avoid per-glyph heap objects and per-panel encoder creation.

The layout Plan owns every borrowed slice until successful rebuild or destruction. Finish reading during prepare, copy any retained names and draw data, and retain provider resources explicitly. A failed prepare releases tentative references and leaves earlier panels usable. Preflight all draws before emission. After an encode or callback failure poison the frame and require parent abandonment. Reject foreign, stale, duplicate and wrong-phase handles without changing ownership. Generation counters must never wrap into live identities. Evict only unpinned entries. Allow out-of-order completion across frames. No saved pointer into a moved slab, borrowed View, temporary allocator or callback stack.

## Verification obligations

In `proofs/Paint.lean` prove by induction that appending an operation by extending the last compatible span or starting a new one expands to the previous list followed by exactly that operation. Lift to stable filtering, ordered phase concatenation and panel concatenation, including capacity splits. Use distinguishable IDs even for identical draws. Prove integer half-open intersection membership iff membership in every operand, emptiness at touching edges, target containment, idempotence and disjoint adjacent masks in both axes. Establish the quantized intersection result for a bounded monotone edge map. Treat finite floating-point conversion, Odin correspondence, native rasterization and GPU blending as separate test obligations. No admits or new axioms.

The proposed cache and submission API is stateful. Model two panels, multiple frames, shared pages, capacity, failed prepare/encode, submit, abort, terminal success/failure, stale tokens, eviction and teardown in `paint.qnt`. Invariant `safe` requires unique live handles, exclusive phases, exact pin counts from live references, no reuse while pinned, unchanged state on rejected operations and no double retirement. Record operation and inputs starting at init. Replay ITF through production transitions, comparing actual status, phase, generations, panel order and pins after init and every step. Never assign expected outputs to actual state. Retain seed and minimize a divergence under `.raven` before promoting a regression under target tests.

## Acceptance matrix

Run every visual case on real offscreen Metal at both 1× and 2×. Use a known clear color, wait for completed command status, read back BGRA bytes and compare against independent expected coverage and source-over samples. Require positive ink inside and unchanged sentinel pixels outside. Missing Metal, skipped cases and incomplete logs do not pass.

| Case | Observable result |
| --- | --- |
| Japanese 日本語, Latin, Arabic/Hebrew and digits, combining marks, emoji, mixed point sizes | Compare against independent direct CoreText draws of the same IDs and pens. Verify fallback names, visual order, color, bearings and deliberately shifted x/y offsets. Changing source text alone in a fixture cannot change body pixels. |
| Wrapped, justified, aligned and overlapping normal/sized rows | Compare unbatched reference order with expanded spans and readback, including A/B/A textures, translucent overlaps, batch boundaries and nonzero panel origins. |
| Gutter on/off, leading block, empty line, continuation and wide number | One eligible label per line, correct inset and base baseline, no ink across the gutter seam. |
| Line, highlight, mark, native and synthesized selection, block and disjoint RTL | Exact blend and multiplicity, including coincident identical colors. Missing replacement metadata fails explicitly. |
| Underline, strike, marked ranges and all caret shapes | Check thickness, separated intervals, zero width, composition overlap and caret above ink. Include both marker edges. |
| Fractional ancestor clips, half-pixel ties, negative origin, adjacent panels and empty masks | Compare every edge with a pixel-center oracle. No seams, overflow, outside writes or shifted sprite sampling. |
| Partially hidden media, missing and stale IDs, callback failure | Record callback order, raw and clipped rectangles. Read a cropped patterned slot above caret. Verify state handoff to next panel and mandatory abort after failure. |
| Two panels, two outstanding buffers, layout destroyed after prepare, cache pressure | Read both results, reverse completion order, abort one pending frame, reject duplicate/foreign tokens, verify pinned resources and final zero ownership. |
| Invalid target, nonfinite bounds, bad face, allocation/upload failures and repeated warm frames | No partial publication or leak. Check capped cache growth, no repeated raster/upload for resident entries and no per-glyph allocation on warm encode. |

### Planned foreground checks from the repository root

These commands require future implementation files and the existing local toolchain. Run each separately, capturing combined output to a complete log under `.raven` and recording its path and final exit status. The coordinator owns full-suite integration.

```sh
.raven/raven lean prove odin/rich_paint/proofs/Paint.lean
.raven/raven quint check odin/rich_paint/paint.qnt
quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345
RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345
odin test odin/rich_paint -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-default
odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-speed
```


## Pipe tables and editor geometry

A text bar paints before the insertion x when there are two points available. At the left clip edge it paints a one-point bar. Block and underline shapes use their layout rectangles.
