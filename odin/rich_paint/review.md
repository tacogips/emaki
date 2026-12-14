# Independent Review: `odin/rich_paint`

## Verdict: **Changes Requested**

Core compilation, Lean proofs, Quint model checking + real ITF replay, and all 42 Odin tests (including real offscreen Metal readback at 1× and 2× with memory tracking in default and `-o:speed` builds) pass as of the current tree. The FFI layer (`CF.Range`, no custom `foreign` declarations), discrete clipping math, quarter-pixel pen quantization, ledger state machine, and warm-frame zero-allocation behavior are solid.

However, independent audit against `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/rich_editor/{rich_text_element,view}.rs`, `odin/rich_layout`, `odin/metalview/paint.odin`, `vendor/gekko/{metal,text}`, and `odin/rich_paint/design.md` found **functional parity bugs**, a **scale-key vs Gekko preflight mismatch** that causes runtime `.Metal` encode failures, an **unimplemented atlas / page-cache path**, several **validation/ownership edge-case bugs**, and **large gaps in the acceptance matrix tests**.

---

## Verification Evidence (Foreground Runs)

All checks were run from the repository root with complete logs saved under `.raven/`.

> **Timeline note:** The initial check at `05:58` failed (`EXIT=1`, `.raven/rich-paint-review-check.log`, `.raven/rich-paint-review-test-default.log`, `.raven/rich-paint-review-test-speed.log`, `.raven/rich-paint-review-quint-test.log`) on `odin/rich_paint/independent_test.odin(306:2)` because `foreign` is a reserved keyword in Odin (`foreign := f`). At `05:59:51`, `independent_test.odin:306` was updated in the workspace to `other_frame := f`, and every check was re-run to terminal exit below.

| Check | Command | Exit | Log | Summary |
| --- | --- | --- | --- | --- |
| Package check (`-vet`) | `odin check odin/rich_paint -vet -no-entry-point` | `0` | `.raven/rich-paint-review-check2.log` | Clean (no warnings/errors) |
| Lean proofs | `.raven/raven lean prove odin/rich_paint/proofs/Paint.lean` | `0` | `.raven/rich-paint-review-lean.log` | 181 decls, 88 theorems; only `propext`/`Classical.choice`/`Quot.sound` |
| Quint typecheck | `.raven/raven quint check odin/rich_paint/paint.qnt` | `0` | `.raven/rich-paint-review-quint-check.log` | Clean |
| Quint invariant run | `quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | `.raven/rich-paint-review-quint-run.log` | 1000 traces × 60 steps, no violation |
| Quint witness runs | `quint test odin/rich_paint/paint.qnt --match='.*_run$'` | `0` | `.raven/rich-paint-review-quint-runs.log` | `lifecycle_run`, `poison_run` both pass (2/2) |
| Replay build (`-vet`) | `odin build odin/rich_paint/replay -vet -out:.raven/rich-paint-review-replay` | `1` | `.raven/rich-paint-review-replay-build2.log` | Fails only in `vendor/raven/quint-odin` (`replay.odin:5`, `contract.odin:23-24`, `itf.odin:338`) |
| Replay build (scoped `-vet`) | `odin build odin/rich_paint/replay -vet-packages:main,rich_paint -out:.raven/rich-paint-review-replay-vetpkg` | `0` | `.raven/rich-paint-review-replay-vetpkg.log` | Clean for `main` and `rich_paint` |
| Quint ITF replay | `RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345` | `0` | `.raven/rich-paint-review-quint-test2.log` | Replayed 100 traces (`rich_paint`), `leaks=0`, `bad_frees=0` |
| Odin tests (default, tracked) | `odin test odin/rich_paint -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-review-default` | `0` | `.raven/rich-paint-review-test-default2.log` | 42/42 tests passed in 317.354ms, 0 leaks, 0 bad frees |
| Odin tests (`-o:speed`, tracked) | `odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-review-speed` | `0` | `.raven/rich-paint-review-test-speed2.log` | 42/42 tests passed in 101.34ms, 0 leaks, 0 bad frees |

---

## Actionable Findings

### High Severity

#### 1. Gutter labels are emitted for leading block rows (parity bug)
- **Where:** `odin/rich_paint/plan.odin:227-234` (`build_gutter`)
- **Reference:** `rich_text_element.rs:242-300,365-379`, `odin/rich_layout/build.odin:475-484`, `odin/rich_paint/design.md:30`
- **Problem:** In `rich_text_element.rs`, a leading `Segment::Block` consumes `row_index = 0` (`row_index += 1; continue`) without emitting a gutter label; only `Segment::Text` with `row_index == 0` emits a line number. In `rich_layout/build.odin`, `layout_block` produces a `Row` with `visual.wrap_index == 0` and `block.present == true`. `build_gutter` checks only `if row.visual.wrap_index != 0 { continue }` and never checks `row.block.present`, so a leading media block incorrectly receives a gutter line-number label.
- **Fix:** Skip block rows in `build_gutter`: `if row.block.present || row.visual.wrap_index != 0 { continue }`. Add a real `rich_layout` + Metal test with a leading block element and gutter enabled.

#### 2. `Paint_Meta.classes` fails with `.Bad_Meta` whenever a `View` contains block rows
- **Where:** `odin/rich_paint/plan.odin:409-420` (`build_text`), `odin/rich_paint/plan.odin:388-406` (`class_sized`)
- **Reference:** `odin/rich_paint/design.md:21`, `odin/rich_paint/types.odin:70-76`
- **Problem:** `Segment_Class` is defined as a per-**text**-segment classification. When `len(meta.classes) > 0`, `build_text` calls `class_sized(classes, &row)` for every `row in b.view.rows`, including embedded media block rows (`row.block.present == true`, `len(row.pieces) == 0`). Because block segments are not text segments, `class_sized` returns `.Bad_Meta` and aborts `prepare_panel`.
- **Fix:** Guard `if row.block.present { continue }` at the top of the `for &row in b.view.rows` loop in `build_text` (before `class_sized`). Also validate `c.bytes.from <= c.bytes.to` in `validate_meta`. Add tests exercising `Paint_Meta.classes` with ordinary, sized/justified, and block rows together.

#### 3. `Cache_Key` truncates `f64` scales to `f32`, causing `.Metal` (`.Stale_Scale`) encode failures
- **Where:** `odin/rich_paint/cache.odin:27-28,55-56` (`Cache_Key`, `make_key`), `odin/rich_paint/encode.odin:48-50` (`encode_panel`)
- **Reference:** `vendor/gekko/text/painter.odin:591,759-761` (`preflight_draws`, `scale_matches`)
- **Problem:** `make_key` casts `scale.x` and `scale.y` from `f64` to `f32` (`~1.19e-7` relative ULP), whereas `gekko_text.scale_matches` enforces `abs(a - b) <= 1e-9 * max(1.0, abs(b))` (~100× tighter). When two targets have `f64` scales differing by e.g. `1e-8` (possible after fractional window resizes), both produce the same `Cache_Key`:
  1. `prepare_panel` gets a cache hit returning the old sprite with the old `f64` `sp.scale`.
  2. `push_draw` calls `text.plan_draw`, which does **not** check `scale_matches`, so `prepare_panel` succeeds.
  3. `encode_panel` calls `text.validate_draws` → `preflight_draws` → `scale_matches` fails with `.Stale_Scale`, mapped to `.Metal` (without poisoning the frame, leaving a prepared panel that can never encode).
- **Fix:** Store full `u64` `f64` bits for `sx, sy` in `Cache_Key` (canonicalizing `-0.0` to `+0.0`, updating the `size_of(Cache_Key)` assert accordingly), and update `independent_test.odin:283-286` which currently codifies the `f32` aliasing behavior. Also consider verifying `scale_matches` or preflight invariants during `prepare_panel`.

#### 4. No glyph atlas / page cache or borrowed parent atlas provider
- **Where:** `odin/rich_paint/cache.odin`, `odin/rich_paint/painter.odin`, `odin/rich_paint/encode.odin`
- **Reference:** User requirement ("Reuse Gekko frame lifecycle and atlas, allocation-conscious batching without reordering"), `odin/rich_paint/design.md:51-53`
- **Problem:** `cache.odin` uploads one independent `MTLTexture` per `(font, glyph_id, phase_x, phase_y, scale_x, scale_y, rgba)` through `gekko_text.upload`, with no atlas page packing, no subtexture UV/region sampling, and no borrowed parent atlas provider. As `implementation.md:82-86` openly notes, every distinct glyph/phase/color switches `MTLTexture` binds, and the A/B/A page-switch case degenerates to per-sprite textures.
- **Fix:** Either implement a bounded atlas page cache + region sampling pipeline (or borrowed parent atlas provider) on the shared Gekko `MTLDevice`/encoder as specified in `design.md:51-53`, or obtain explicit coordinator sign-off on whole-sprite caching as an accepted deviation.

---

### Medium Severity

#### 5. `build_media` skips mismatch validation when `provider.draw == nil` and accepts negative-size published rects
- **Where:** `odin/rich_paint/plan.odin:476-481,520-525` (`build_media`)
- **Reference:** `odin/rich_paint/design.md:34` ("Missing content may explicitly leave a slot empty. Reject mismatched pairs.")
- **Problem:**
  1. When `provider.draw == nil`, lines 476–481 return `.None` as long as `len(view.media) <= len(view.raw_media)`. Mismatched IDs (e.g. `raw_media = [{id=1}]`, `media = [{id=99}]`), duplicate IDs, and out-of-bounds published rects are silently accepted instead of returning `.Mismatch`.
  2. At line 523, a `published` rect with negative width/height (e.g. `pub.rect = {10, 10, -5, -5}` inside `slot = {0, 0, 50, 50}`) passes all four inequality checks and is silently skipped as invisible instead of returning `.Mismatch`.
- **Fix:** Always run full ID/duplicate/containment validation over `view.raw_media` and `view.media` (only gating the `Media_Op` emission on `provider.draw != nil`), and require `!rect_empty(published)` at line 520.

#### 6. `raster.odin` does not handle `CGRectNull` from CoreText and fails on default system UI faces
- **Where:** `odin/rich_paint/raster.odin:92-108` (`font_resolve`), `odin/rich_paint/raster.odin:154-161,205-207` (`glyph_box`, `raster_glyph`)
- **Reference:** `vendor/gekko/text/raster.odin:75`, `odin/rich_layout/native.odin:145-148,351-367`
- **Problem:**
  1. `CT.FontGetBoundingRectsForGlyphs` can return `CGRectNull` (`origin = {+inf, +inf}`) for empty/control glyphs. Unlike `vendor/gekko/text/raster.odin:75`, `raster_glyph` does not check `CG.RectIsNull(rect)`, so `glyph_box` rejects `+inf` with `.Native` instead of treating the glyph as inkless (`ok = false, err = .None`).
  2. When `rich_layout` builds with the default empty font family (`t.Text_Style_Spec{}`), CoreText resolves the system UI font whose PostScript name is a dot-prefixed hidden name (e.g. `.SFNS-Regular`). Calling `CT.FontCreateWithName` on hidden system UI PostScript names causes CoreText substitution, so `font_resolve` returns `.Face_Substituted` (already noted in `implementation.md:93-96`). All current tests avoid this by hardcoding `"Helvetica"`.
- **Fix:** Check `if CG.RectIsNull(rect) { return bm, .None }` before `glyph_box`. Decide how system UI faces from `rich_layout` should be resolved (e.g., recreating the UI font via `CTFontCreateUIFontForLanguage` / descriptor match when `name` starts with `.` and verifying returned PostScript name + size) and add a test with empty family.

#### 7. Silent swallowing of non-finite row coordinates and unvalidated empty-gutter font params
- **Where:** `odin/rich_paint/plan.odin:219-225,237` (`build_gutter`), `odin/rich_paint/plan.odin:332` (`flush_strip`), `odin/rich_paint/plan.odin:446` (`build_overlays`)
- **Problem:**
  1. In `build_gutter:237`, `!finite64(top)` triggers `continue` instead of returning `.Bad_Input`.
  2. In `flush_strip:332` and `build_overlays:446`, Odin's `min(a, b)` evaluates `a < b ? a : b`. If `row.baseline` is `NaN` while `bottom - t` is finite, `min(NaN, bottom - t)` returns `bottom - t`, silently masking corrupt `NaN` baselines instead of returning `.Bad_Input`.
  3. In `build_gutter:219-225`, if `b.gutter_mask` is empty, `build_gutter` returns `.None` before calling `label_font(b.p, g.family, g.size)`, so invalid `g.size > 4096` or `len(g.family) > text.MAX_FAMILY_BYTES` is only rejected when the gutter is visible.
- **Fix:** Check `finite32(row.y)`, `finite32(row.height)`, `finite32(row.baseline)` explicitly before `min(...)` and culling; validate `g.size <= 4096` and `len(g.family) <= text.MAX_FAMILY_BYTES` in `validate_params`.

#### 8. Decoration strip merging can split contiguous `f32` glyphs due to 1-ULP rounding
- **Where:** `odin/rich_paint/plan.odin:356-377` (`build_decorations`)
- **Reference:** `odin/rich_layout/build.odin:1042-1043` (`Glyph.origin` and `Glyph.advance` are `f32`)
- **Problem:** `build_decorations` merges consecutive glyph intervals `[a, z]` only when `a <= s.x1 && z >= s.x0` using exact `f64(g.origin.x) + f64(g.advance.x)`. Because `rich_layout` stores `g.origin.x` and `g.advance.x` as `f32`, `f64(g[k].origin.x) + f64(g[k].advance.x)` can fall ~1 `f32` ULP (`~1e-6`) short of `f64(g[k+1].origin.x)`, splitting a contiguous word's underline/strike into separate quads and risking a 1-pixel gap whenever that `1e-6` split straddles a pixel center.
- **Fix:** Verify on real `rich_layout` shaped runs (including fractional widths and translucent decorations) and either add a small ULP merge tolerance within the same piece/run or merge by piece advance intervals within contiguous runs while preserving true bidi/whitespace gaps.

#### 9. Cache byte-budget overflow, ignored `free_ids` append error, and `Painter` address-reuse ABA
- **Where:** `odin/rich_paint/cache.odin:108,121`, `odin/rich_paint/painter.odin:76,88,116`
- **Problem:**
  1. `cache.odin:121`: `p.cache_bytes + need > p.limits.max_cache_bytes` can overflow `u64` if `limits.max_cache_bytes` is close to `max(u64)` (accepted by `painter_init:77`). Use `need > p.limits.max_cache_bytes - p.cache_bytes`.
  2. `painter.odin:76,116` + `cache.odin:108`: `painter_init` allows `max_cache_entries` up to `1 << 30`, reserves only `min(max_cache_entries, 1 << 20)` slots in `free_ids`, and `cache_evict:108` discards the error from `append(&p.free_ids, id)`. Above `1 << 20`, an allocation failure during eviction permanently leaks the evicted page ID. Either cap `max_cache_entries` at `1 << 20` (matching the reserve) or reserve the full `max_cache_entries`.
  3. `painter.odin:88`: `owner := u64(uintptr(p))` reuses the same owner ID if a `Painter` is destroyed and re-initialized at the same address, allowing stale handles/tokens from the previous instance to match the new one. Use a monotonic atomic owner ID (or mix it with `uintptr(p)`).

#### 10. Major acceptance-matrix test gaps & weak assertions in `gpu_test.odin`
- **Where:** `odin/rich_paint/gpu_test.odin`, `odin/rich_paint/independent_test.odin`
- **Reference:** `odin/rich_paint/design.md:67-77` (Acceptance matrix)
- **Missing coverage:**
  - **Zero tests** for `Paint_Meta.classes` / `Segment_Class` (two-pass ordinary-before-sized/justified ordering).
  - **Zero tests** for mixed point sizes (`Rich_Span.font_size`), justified/centered/right-aligned rows, and overlapping normal/sized rows.
  - **Zero tests** for strikethrough (`Piece.style.strike`), Metal readback of underlines on real shaped `rich_layout.View`, Metal readback of `Row.marked` composition strips, Block and Underline caret shapes, marker-edge carets (start and end), and caret-over-ink ordering.
  - **Zero tests** for leading block + gutter, wide gutter line numbers (e.g. `10000` clamping `x` to `0`), media-callback state handoff to a second panel, cropped **patterned** (non-solid) media when raw top `< 0`, `begin_frame` invalid target/descriptor rejection, and allocation/upload failure injection.
  - **Weak existing assertions:**
    - `gpu_test.odin:491` (`gutter_labels_one_per_logical_line_and_never_cross_the_seam`) checks `ink_in(img, {0, 0, seam, img.h}) > 0` against `CLEAR`, which passes solely from the grey gutter background fill (`{0.8, 0.8, 0.8, 1}`) even if zero blue label pixels are rendered.
    - `gpu_test.odin:709-718` (`two_outstanding_frames_complete_out_of_order_and_pins_hold_until_then`) encodes readbacks for both frames but never calls `readback_decode` or checks their pixels, and commits/waits on frame 0 before encoding frame 1.
    - `gpu_test.odin:381` (`japanese_mixed_direction_text_matches_direct_coretext`) uses an unmeasured loose tolerance (`mean < 24`).

---

### Low Severity / Notes

#### 11. Proof & model correspondence notes (`proofs/Paint.lean`, `paint.qnt`, `replay/main.odin`)
- **`proofs/Paint.lean`:** Clean, zero `sorry`, zero custom axioms, 88 theorems proved. `appendOp` matches `span_append`, `In` matches half-open `rect_intersect`/`box_intersect`, `pixEdge` matches `metal.edge_to_pixel`, and `strip_merge` matches `build_decorations` in exact integer arithmetic. Minor correspondence gaps:
  - `Paint.lean` does not prove the per-span capacity bound (`1 ≤ s.count ≤ limit` when `limit ≥ 1`).
  - `pen_quantization` proves Euclidean `q / 4` and `q % 4` rather than the `floor(pen)` + rollover branch in `geometry.odin:95-104` (mathematically equivalent for finite exact reals, though `quantize_pen` itself lacks a finiteness/range guard if called directly).
- **`paint.qnt` + `replay/main.odin`:** Faithful, implementation-independent replay over the production `ledger_*` procedures with zero leaks/bad frees across 100 traces. Scope is strictly `ledger.odin` — it does not model `cache.odin` (`e.hold`, byte-budget LRU eviction, failed `prepare_panel` leaving newly uploaded unpinned cache entries) or `encode_panel`'s preflight `.Metal` failure (non-poisoning) vs mid-encode `.Metal` failure (poisoning).
- **Replay `-vet` command:** `implementation.md:157` and `tests.md:108` list `odin build odin/rich_paint/replay -vet -out:.raven/rich-paint-replay`, which fails on pre-existing `-vet` issues inside `vendor/raven/quint-odin`. Use `-vet-packages:main,rich_paint` (which passes) when vetting the replay target.
- **Stale docs:** `implementation.md` and `tests.md` still claim nothing has been compiled/run, and `implementation.md:128` still refers to hand-written CoreText foreign declarations that were already removed from `raster.odin`. Update both once fixes are in.
- **`Cache_Key` signed zero:** `cache.odin:58` transmutes `color[i]` directly, so `-0.0` and `+0.0` hash to distinct keys (harmless miss; normalize `0.0`).
- **`build_media` duplicate check:** `plan.odin:498-502` checks duplicate `raw_media` IDs in $O(M^2)$ time (fine for small $M$, trivial to make $O(M \log M)$).

---

## Summary of What Verified Cleanly

- **No second layout engine:** `View.text` is never read; glyph IDs, faces, pens, rects, and media come directly from `rich_layout.View`.
- **FFI hygiene:** Zero custom `foreign` blocks in `odin/rich_paint`; all CoreFoundation ranges use `CF.Range`; `-o:speed` links and passes with zero symbol collisions.
- **Coordinate & clipping math:** `raster_glyph` CTM translation/scale + quarter-pixel phase math is exact; `tiled_panels_reproduce_the_single_panel_exactly_including_the_seam` and `whole_device_pixel_origin_shift_translates_the_image_exactly` pass with 0 pixel differences at both 1× and 2×.
- **Ownership & warm-frame memory:** Ledger pins, poison-on-encode-failure, generation ceiling retirement, layout destruction after `prepare_panel`, and zero painter allocations on warm frames all verified with `Tracking_Allocator` and `ODIN_TEST_TRACK_MEMORY=true` (`0` leaks, `0` bad frees).
