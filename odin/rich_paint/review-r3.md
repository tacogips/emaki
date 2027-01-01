# Independent Review (Round 3): `odin/rich_paint`

## Verdict: **Changes Requested**

Round 3 is a substantial step forward and **compiles, proves, replays, and passes all 60 tests cleanly in foreground runs** on real macOS Metal hardware — including default and `-o:speed` builds with `ODIN_TEST_TRACK_MEMORY=true` + `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `MTL_DEBUG_LAYER=1` (Metal API Validation), 149 Raven Lean theorems with zero `sorry`/custom axioms, Quint invariant/witness/ITF replay over `ledger_reset` epochs (`leaks=0`, `bad_frees=0`), and downstream `odin/rich_editor` API compatibility.

The real bounded Metal atlas (`shelf.odin`, `atlas.odin`, `atlas.metal`, `cache.odin`, `encode.odin`) cleanly replaces whole-sprite caching with square BGRA8 page textures, exact integer region sampling (`page.read`), page-granular pinning and whole-page reset/trim, ordered contiguous A/B/A batching (`ATLAS_BATCH_CAP = 85`, 4080 B < 4096 B), expanded `Stats` / `Atlas_Info` counters, and a deterministic warm/cold fixture with zero warm-path painter allocations. `review.md`, `review-r2.md`, and the coordinator's fixes in `independent_test.odin` are preserved intact, and no vendor files, sibling packages, or `mise.toml` were modified by `rich_paint`.

However, independent source and contract audit found **one High-severity Metal CPU/GPU synchronization hazard** in the new atlas writer, **two Medium-severity functional/batching defects** (bold/italic default system UI faces failing with `.Face_Substituted`; per-glyph hardware scissor thrashing defeating batching), **remaining acceptance-matrix test gaps** from Finding 10, and **minor FFI/proof/doc cleanup items**.

---

## Independent Verification Evidence (Foreground Runs)

All 11 checks were executed in the foreground from the repository root with complete stdout/stderr logs saved under `.raven/`. Toolchain observed: `odin version dev-2026-12-nightly:709b1cf`, `raven-cli 1`, `quint 0.35.0`.

| Check | Command | Exit | Log | Summary |
| --- | --- | --- | --- | --- |
| Package check (`-vet`) | `odin check odin/rich_paint -vet -no-entry-point` | `0` | `.raven/rich-paint-r3-check.log` | Clean (no warnings/errors) |
| Downstream API check | `odin check odin/rich_editor -no-entry-point` | `0` | `.raven/rich-paint-r3-rich-editor-check.log` | Clean against concurrent `rich_editor` integration |
| Lean proofs | `.raven/raven lean prove odin/rich_paint/proofs/Paint.lean` | `0` | `.raven/rich-paint-r3-lean.log` | 313 declarations, 149 theorems; only `propext`/`Classical.choice`/`Quot.sound` |
| Quint typecheck | `.raven/raven quint check odin/rich_paint/paint.qnt` | `0` | `.raven/rich-paint-r3-quint-check.log` | Clean |
| Quint invariant run | `quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | `.raven/rich-paint-r3-quint-run.log` | 1000 traces × 60 steps, no violation |
| Quint witness runs | `quint test odin/rich_paint/paint.qnt --match='.*_run$'` | `0` | `.raven/rich-paint-r3-quint-runs.log` | 3/3 passing (`lifecycle_run`, `reset_run`, `poison_run`) |
| Replay build (scoped `-vet`) | `odin build odin/rich_paint/replay -vet-packages:main,rich_paint -out:.raven/rich-paint-r3-replay` | `0` | `.raven/rich-paint-r3-replay-build.log` | Clean for `main` and `rich_paint` |
| Quint ITF replay | `RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345` | `0` | `.raven/rich-paint-r3-quint-replay.log` | Replayed 100 traces (`rich_paint`), `leaks=0`, `bad_frees=0` |
| Odin tests (default, tracked) | `odin test odin/rich_paint -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r3-default` | `0` | `.raven/rich-paint-r3-test-default.log` | 60/60 passed in 289.3ms, 0 leaks, 0 bad frees |
| Odin tests (`-o:speed`, tracked) | `odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r3-speed` | `0` | `.raven/rich-paint-r3-test-speed.log` | 60/60 passed in 478.15ms, 0 leaks, 0 bad frees |
| Odin tests (`MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_paint -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r3-mtl-debug` | `0` | `.raven/rich-paint-r3-test-mtl-debug.log` | 60/60 passed in 414.445ms with Metal API Validation Enabled, 0 leaks, 0 bad frees |

Warm/cold Neon baseline fixture logged identically across all three test runs (`atlas_test.odin:694`):
- `1×`: `draws=45 flushes=1 regions=42 upload_bytes=31564 cold_allocs=154 warm2_allocs=0 hash=3fd7576d52feea7c`
- `2×`: `draws=45 flushes=1 regions=43 upload_bytes=84240 cold_allocs=97 warm2_allocs=0 hash=8b6015912e390e39`

---

## Round 1 Finding Resolution Audit (`review.md` Findings 1–11)

| # | Severity | Status | Verified Worktree Evidence |
| --- | --- | --- | --- |
| 1 | High | **Resolved** | `plan.odin:259` skips `row.block.present` in `build_gutter`; regression covered by `atlas_test.odin:452`. |
| 2 | High | **Resolved** | `plan.odin:459-461` skips block rows before `class_sized`; `plan.odin:172` rejects `c.bytes.from > c.bytes.to`; covered by `atlas_test.odin:452` and `extra_test.odin:56`. |
| 3 | High | **Resolved** | `cache.odin:21-32,53-66` stores canonical `u64` `f64` scale bits (`size_of(Cache_Key) == 48`) and canonicalizes `-0.0` in scale and color; `independent_test.odin:285-290` verifies `1e-8` separation and signed-zero equality. |
| 4 | High | **Partially Resolved** | Real bounded Metal atlas, shelf allocator, integer region-sampling shader, A/B/A contiguous batching, Lean atlas proofs, Quint epoch replay, counters, and warm/cold fixture are all implemented and pass. **Open:** CPU `replaceRegion` writes into pages pinned by in-flight GPU frames (Finding R3-1 below) and per-glyph scissor thrashing (Finding R3-3 below). |
| 5 | Medium | **Resolved** | `plan.odin:529-610` runs full ID, duplicate (`O(M log M)`), containment, and `!rect_empty(published)` validation regardless of `provider.draw`; covered by `atlas_test.odin:497`. |
| 6 | Medium | **Partially Resolved** | `raster.odin:241` handles `CG.RectIsNull(rect)` as inkless, and regular `.System` UI faces resolve (`atlas_test.odin:618`). **Open:** bold/italic system UI faces (`.SFNS-Bold`, `.SFNS-RegularItalic`, `.SFNS-BoldItalic`) still fail with `.Face_Substituted` (Finding R3-2 below), and `CGRectNull` has no dedicated test. |
| 7 | Medium | **Resolved** | `plan.odin:227-230` validates `g.size <= 4096` and `len(g.family) <= text.MAX_FAMILY_BYTES` whenever `g.enabled`; `plan.odin:265,271,365,490` explicitly reject non-finite `row.y`/`height`/`baseline` before `min`/culling; covered by `atlas_test.odin:526`. |
| 8 | Medium | **Resolved** | `plan.odin:40,417-422` merges contiguous `f32` glyphs within relative `DECO_JOIN` (`4 * 2^-23`) without bridging whitespace gaps; covered by `atlas_test.odin:567`. |
| 9 | Medium | **Resolved** | `atlas.odin:171` uses overflow-free `u64(live_pages + 1) > max_cache_bytes / page_bytes` (proved in `Paint.lean:555`); `painter.odin:90,142` caps `max_cache_entries <= MAX_CACHE_ENTRIES` (`1 << 20`) and reserves full `free_ids`; `cache.odin:125-127` checks `free_ids` append error; `painter.odin:21,111` uses monotonic atomic `owner_counter`; covered by `atlas_test.odin:401`. |
| 10 | Medium | **Partially Resolved** | Strengthened gutter blue-ink check (`gpu_test.odin:494-503`) and concurrent commit + pixel readback of two outstanding frames (`gpu_test.odin:719-767`); added 18 new tests across `atlas_test.odin` and `extra_test.odin`. Several `design.md` acceptance-matrix cases remain uncovered (Finding R3-4 below). |
| 11 | Low | **Partially Resolved** | Added `appendOp_ok`, Section 6 (atlas bounds/disjointness/budget), and Section 7 (`resetPage`) to `proofs/Paint.lean`; added `epochs`/`reset`/`inv_epoch` to `paint.qnt` + `replay/main.odin`; fixed signed zero, `O(M log M)` media dedup, and `-vet-packages:main,rich_paint`. Minor proof-lifting, FFI, and stale-doc items remain (Finding R3-5 below). |

---

## Actionable Findings (Round 3)

### High Severity

#### R3-1. CPU `replaceRegion` writes into atlas page textures currently pinned by in-flight GPU frames (Metal synchronization hazard)
- **Where:** `odin/rich_paint/atlas.odin:18-21,155,294-306,357`, `odin/rich_paint/paint.qnt:328-343`, `odin/rich_paint/gpu_test.odin:719-740`
- **Reference:** `odin/rich_paint/design.md:53` ("Pin pages for pending and submitted frames. Never overwrite storage still in use."); `vendor/gekko/text/painter.odin:258-332` (never mutates a live texture after upload; uses `.Private` + blit on discrete GPUs).
- **Problem:**
  1. `atlas_place` (`atlas.odin:294-306`) scans all live pages without checking whether a page is pinned by a submitted, in-flight GPU command buffer. When Frame 1 is committed and executing on the GPU (pinning page 0), Frame 2's `prepare_panel` can allocate a new shelf region on that same page 0 and immediately call `texture->replaceRegion_mipmapLevel_withBytes_bytesPerRow(...)` from the CPU (`atlas.odin:357`).
  2. Although the newly allocated `[x, x + w) × [y, y + h)` texels do not overlap earlier regions logically, `MTLTexture.replaceRegion` is an unsynchronized CPU write into a live `MTLTexture` resource:
     - On Apple Silicon (`.Shared`), 2D `MTLTexture` backing storage uses hardware tile swizzling and lossless compression blocks (larger than `SHELF_ALIGN :: 8` and 1-texel horizontal packing), so writing an adjacent region on the CPU can touch the same hardware tile/cache line that Frame 1's fragment shader is concurrently reading.
     - On discrete macOS GPUs (`.Managed`, `atlas.odin:155`), calling `replaceRegion` mutates the managed CPU mirror / driver upload state of a texture already referenced by an in-flight command buffer.
  3. Neither `paint.qnt` (whose `inv_epoch` guards only `reset`/`evict`, not texture writes) nor `gpu_test.odin:687` (`two_outstanding_frames_complete_out_of_order_and_pins_hold_until_then`, which renders the identical already-cached `view` in all three frames so frames 1 and 2 have zero cache misses) exercises this hazard.
- **Fix:** Ensure no CPU `replaceRegion` ever mutates a page pinned by a submitted frame:
  - **Option A (page-level write exclusion, simplest and preserves zero-blit fast path):** Track submitted pins separately from open-frame pins in `Ledger` (or treat pages with `submitted_pins > 0` as read-only in `atlas_place`). Multiple panels in the *same* open frame can still pack into the same page before `submit`, while once a frame is submitted, new misses allocate into another page (or create/reset an unpinned page) until the submitted frame completes.
  - **Option B (GPU-ordered staging upload):** Record region uploads into a staging buffer + blit command encoder on the frame's command buffer before the render pass (also allowing `.Private` storage on discrete GPUs, matching Gekko).
  - Extend `paint.qnt` + `replay/main.odin` to track write/upload safety against submitted pins, and add a real two-in-flight-frames Metal test where Frame 2 misses and uploads new glyphs while Frame 1 is committed and in flight, verifying both readbacks pixel-for-pixel under `MTL_DEBUG_LAYER=1`.

---

### Medium Severity

#### R3-2. Default system UI font resolution fails on Bold, Italic, and Bold-Italic faces (residual Finding 6)
- **Where:** `odin/rich_paint/raster.odin:103-122` (`font_resolve`), `odin/rich_paint/plan.odin:149-153` (`ensure_font`)
- **Reference:** `odin/rich_layout/native.odin:145-148,308-326` (base font construction and `font_for` at the time of this review)
- **Problem:** When `rich_layout` builds with an empty font family (default system UI font) and bold (`weight >= 700` or bold `Rich_Span`) or italic styling, `rich_layout/native.odin:313-325` derives `.SFNS-Bold`, `.SFNS-RegularItalic`, or `.SFNS-BoldItalic` (and bold/italic hidden script fallbacks) via `CTFontCreateCopyWithSymbolicTraits`. `raster.odin:108-119` creates only the regular `.System` UI font (`CT.FontCreateUIFontForLanguage(.System, size, nil)`) and calls `ct_font_for_string` on that regular base. For ASCII `"B"` in bold system UI, `ct_font_for_string` returns `.SFNS-Regular`, which fails `cf_string_equals(psn, ".SFNS-Bold")` and returns `.Face_Substituted`.
- **Fix:** For hidden faces (`name[0] == '.'`), probe the symbolic-trait variants of the `.System` UI font (`0`, `Bold`, `Italic`, `Bold|Italic`) via `CT.FontCreateCopyWithSymbolicTraits`, checking exact PostScript name + size directly first and falling back to `CT.FontCreateForString(variant, sample, range)` only when `len(cluster) > 0` and the base variant does not match. Add a real `rich_layout` + Metal test with empty family + bold and italic spans (Latin + Japanese) at 1× and 2×, plus a unit test verifying `CG.RectIsNull` handling in `raster_glyph`.

#### R3-3. `Sprite_Draw.scissor` stores per-glyph bounds instead of the panel clip box, thrashing `setScissorRect` on every glyph
- **Where:** `odin/rich_paint/plan.odin:123-129` (`push_draw`), `odin/rich_paint/encode.odin:52-59` (`flush_atlas_batch`)
- **Reference:** `vendor/gekko/text/painter.odin:644,656-658` ("Hardware scissor is set to `scissor` (`clip ∩ target`) only on change, while vertex bounds and fragment bounds check enforce sprite extents."); `odin/rich_paint/atlas.metal:45-49`.
- **Problem:** `push_draw` copies `pl.scissor` (`clip ∩ sprite ∩ target`) into `Sprite_Draw.scissor`. Because every glyph has a distinct `[ox, ox + width)` sprite box, `sc != bound_scissor^` in `flush_atlas_batch` is true on virtually every glyph, issuing `scissor_sets ≈ sprite_draws` redundant `setScissorRect` calls per panel (e.g., ~45 scissor changes for 45 glyphs in the single-clip warm/cold fixture instead of 1). `atlas.metal:45-48` already enforces `[0, in.size)` in the fragment shader and vertex geometry covers `[origin, origin + size)`, so intersecting hardware scissor with individual glyph extents is unnecessary and hinders subsequent Neon draw-call batching.
- **Fix:** Keep `text.plan_draw` for visibility culling and snapped `origin`, but store the panel clip's pixel box (`rect_pixel_box(mask, fr.logical.x, fr.logical.y, fr.pixels.x, fr.pixels.y)`) in `Sprite_Draw.scissor` (just as Gekko's `plan_draw_with_clip` / `Draw_Bind.scissor` does). Log `scissor_sets` in `warm_and_cold_frames_match_pixels_and_the_warm_path_allocates_nothing` and assert `scissor_sets == 1` for a single-clip panel.

#### R3-4. Remaining acceptance-matrix test gaps (residual Finding 10)
- **Where:** `odin/rich_paint/gpu_test.odin`, `odin/rich_paint/atlas_test.odin`, `odin/rich_paint/extra_test.odin`
- **Reference:** `odin/rich_paint/design.md:67-77` (Acceptance matrix); also noted in `implementation.md:100-103` and `tests.md:203-205`.
- **Remaining uncovered matrix items:**
  1. **Real `rich_layout` shaped readback tests** for mixed point sizes (`Rich_Span.font_size`), justified/centered/right-aligned rows, overlapping normal vs. sized rows, leading block + gutter (`rl.build` + Metal readback rather than synthetic `prepare_panel` inspection only), and wide gutter line numbers (e.g. `10000` clamping `x` to `0`).
  2. **Caret variants & z-order:** Block and Underline caret shapes, marker-edge carets (start and end), and caret-over-ink overlap readback (`extra_test.odin:200` tests only a bar caret on an invisible-glyph row with no overlap).
  3. **Media edge cases:** Cropped **patterned** (non-solid) media when `raw.y < 0` to verify source crop/scale is preserved without shrinking to the visible slot, and media callback pipeline/scissor state handoff to a subsequent panel on the same encoder.
  4. **`begin_frame` descriptor validation:** Wrong target pixel format / sample count / missing `.RenderTarget` usage / `clear_pass` mismatch with load action (`extra_test.odin:14` tests only nil pointers and zero logical width).
  5. **Allocation-failure injection** (failing `runtime.Allocator` during `prepare_panel` verifying atomic rollback and zero leaks).
  6. **Unmeasured CoreText tolerance:** `gpu_test.odin:381` still uses `mean < 24` without recording the actual measured delta.

---

### Low Severity / Notes

#### R3-5. Redundant local CoreText `foreign` block, minor Lean lifting, `View.text` slicing guard, and stale docs
- **Redundant `foreign` block (`raster.odin:17-25`):** `CT.FontCreateForString` already exists in Odin's core binding (`core:sys/darwin/CoreText/CoreText.odin:491-492`) with the exact same signature (`CT.FontRef, CF.StringRef, CF.Range -> CT.FontRef`). Replace the local `foreign rp_coretext` block with `CT.FontCreateForString` to keep zero custom `foreign` blocks in `odin/rich_paint`.
- **`View.text` slice safety (`plan.odin:150`, `gpu_test.odin:382`):** `ensure_font` now reads `b.view.text[glyph.bytes.from:glyph.bytes.to]` solely for hidden `.`-prefixed fallback lookup (not reshaping). Update the comment at `gpu_test.odin:382` to reflect this narrow exception, and if `cf_string_new(cluster)` returns `nil` (e.g. non-UTF-8 synthetic slice), skip `CT.FontCreateForString` rather than failing with `.Native`.
- **`atlas_write` zero-dimension guard & failed-write region waste (`atlas.odin:350`, `cache.odin:214`):** Guard `r.w <= 0 || r.h <= 0` explicitly in `atlas_write` (defensive against direct callers passing an empty bitmap), and note that a failed `atlas_write` leaves the allocated shelf region unused until page reset (bounded, optionally reversible by rolling back `s.x`).
- **Lean proof lifting (`proofs/Paint.lean:325,530-551`):** `appendOp_ok` proves single-step span-capacity preservation without a 5-line `foldl` corollary (`build_ok`), and `inshelf_sound`/`newshelf_sound` assume the shelf-containment invariant `hA` without a short preservation lemma showing advancing `s.x` / appending `newShelf` preserves `hA`. Both are easy to close and make the inductive story complete.
- **Stale documentation (`implementation.md`, `tests.md`):** Both documents still report that nothing from Round 3 has been compiled or run (due to shell refusal in those turns), `implementation.md:100-103` omits tests subsequently added in `extra_test.odin`, `implementation.md:170` references the deleted nested `undo` proc, and `tests.md:113` still lists the un-scoped `-vet` replay build command (Round 3 section at `tests.md:215` uses the working `-vet-packages:main,rich_paint`). Refresh once Round 4 fixes are verified.

---

## Summary of What Verified Cleanly

- **Atlas architecture & memory hygiene:** Bounded square BGRA8 `MTLTexture` pages on the shared Gekko `MTLDevice`, pure shelf allocator (`shelf.odin`), zero-bleed integer region-sampling shader (`atlas.metal`), exact A/B/A batch ordering, page-granular pinning, whole-page reset/trim, and zero leaks / zero bad frees across all 60 tests in default, `-o:speed`, and `MTL_DEBUG_LAYER=1` runs.
- **Proofs & replay:** 149 Lean theorems (including atlas bounds, shelf stacking/disjointness, overflow-free budget guard, span capacity, and `resetPage`) pass `.raven/raven lean prove` with only standard axioms; `paint.qnt` + `replay/main.odin` pass 1000×60 invariant checking, 3/3 witness runs, and 100×60 ITF replay on production `ledger.odin` with zero leaks.
- **Boundary & API preservation:** `odin/rich_editor` compiles cleanly against Round 3 `odin/rich_paint`; `review.md`, `review-r2.md`, and `independent_test.odin` fixes are preserved; no vendor, sibling, or `mise.toml` files were altered.
