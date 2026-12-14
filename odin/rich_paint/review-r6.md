# Independent Review (Round 6): `odin/rich_paint`

## Verdict: **Approved**

Round 6 cleanly resolves all four blocking findings from [review-r5.md](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/review-r5.md) (**R5-1**, **R5-2**, **R5-3**, **R5-4**) as well as the documentation/comment items in **R5-5**, with zero regressions across all prior rounds (Rounds 1–5).

Every verification gate ran to terminal exit in the foreground on the actual untouched worktree:
- **`odin check odin/rich_paint -vet -no-entry-point`** and **`odin check odin/rich_editor -no-entry-point`**: pass cleanly (exit `0`).
- **Odin/Metal test suite (79/79 tests)** in **`-debug`**, **`-o:speed`**, and **`MTL_DEBUG_LAYER=1 -debug`** with `ODIN_TEST_TRACK_MEMORY=true` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: all **79/79 pass** with **0 leaks**, **0 bad frees**, and **0 Metal API validation errors** — including Group 5's full allocation-failure sweep across every allocation point at 1× and 2× (including the previously failing `k=54` and `k=74` map-growth boundaries).
- **Lean 4 proofs (`proofs/Paint.lean`)**: `330` declarations, `164` theorems, standard axioms only (`propext`/`Classical.choice`/`Quot.sound`).
- **Quint (`paint.qnt`) & real Odin replay (`replay/main.odin`)**: typecheck passes, 4/4 witness traces pass and replay (`leaks=0 bad_frees=0`), all **9/9 mutation checks** are rejected at the expected transitions, **100×60** ITF traces replay cleanly (`leaks=0 bad_frees=0`), and **1000×60** invariant simulation passes with no violation of `safe`.

No blocking findings remain. `odin/rich_paint` is verified correct and ready for coordinator integration and subsequent Neon optimization.

---

## Independent Verification Evidence (Foreground Runs)

All commands were executed directly in the foreground from the repository root with complete stdout/stderr logs stored under `.raven/`. Observed toolchain: `odin version dev-2026-12-nightly:709b1cf`, `raven-cli 1`, `quint 0.35.0`.

| Check | Command | Exit | Log | Summary |
| --- | --- | --- | --- | --- |
| Package check (`-vet`) | `odin check odin/rich_paint -vet -no-entry-point` | **`0`** | `.raven/rich-paint-r6-check.log` | **PASS:** clean under `-vet` |
| Downstream API check | `odin check odin/rich_editor -no-entry-point` | **`0`** | `.raven/rich-paint-r6-rich-editor-check.log` | **PASS:** clean |
| Replay build (scoped `-vet`) | `odin build odin/rich_paint/replay -vet -vet-packages:main,rich_paint -out:.raven/rich-paint-r6-replay` | **`0`** | `.raven/rich-paint-r6-replay-build.log` | **PASS:** clean |
| Lean proofs | `.raven/raven lean prove odin/rich_paint/proofs/Paint.lean` | **`0`** | `.raven/rich-paint-r6-lean.log` | **PASS:** `330 declarations, 164 theorems`, standard axioms only (`propext`/`Classical.choice`/`Quot.sound`) |
| Quint typecheck | `.raven/raven quint check odin/rich_paint/paint.qnt` | **`0`** | `.raven/rich-paint-r6-quint-check.log` | **PASS:** clean |
| Quint witness runs | `quint test odin/rich_paint/paint.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/rich-paint-r6-traces/{test}.itf.json'` | **`0`** | `.raven/rich-paint-r6-quint-runs.log` | **PASS:** 4/4 (`lifecycle_run`, `reset_run`, `write_run`, `poison_run`) |
| Witness ITF replay | `.raven/rich-paint-r6-traces/replay .raven/rich-paint-r6-traces/*_run.itf.json` | **`0`** | `.raven/rich-paint-r6-witness-replay.log` | **PASS:** `Replayed 4 traces (rich_paint) leaks=0 bad_frees=0` |
| Replay mutation checks | `python -B tests/rich_layout_oracle/paint_mutations.py .raven/rich-paint-r6-traces` | **`0`** | `.raven/rich-paint-r6-mutations.log` | **PASS:** `Rejected all nine altered paint states at the expected transition` |
| Quint 100×60 ITF replay | `RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345` | **`0`** | `.raven/rich-paint-r6-quint-replay.log` | **PASS:** `[ok] No violation found`; `Replayed 100 traces (rich_paint) leaks=0 bad_frees=0` |
| Quint 1000×60 invariant run | `quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | **`0`** | `.raven/rich-paint-r6-quint-run.log` | **PASS:** `[ok] No violation found` (`max=61, min=61, average=61.00`) |
| Odin tests (`-debug`, tracked) | `odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r6-debug` | **`0`** | `.raven/rich-paint-r6-test-debug.log` | **PASS:** `Finished 79 tests in 13.263548s`, 0 leaks, 0 bad frees |
| Odin tests (`-o:speed`, tracked) | `odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r6-speed` | **`0`** | `.raven/rich-paint-r6-test-speed.log` | **PASS:** `Finished 79 tests in 5.721342s`, 0 leaks, 0 bad frees |
| Odin tests (`MTL_DEBUG_LAYER=1`, tracked) | `MTL_DEBUG_LAYER=1 odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r6-mtl-debug` | **`0`** | `.raven/rich-paint-r6-test-mtl-debug.log` | **PASS:** `Finished 79 tests in 18.948384s` under Metal API Validation, 0 leaks, 0 bad frees |

### Measured Baseline Telemetry (Verified Unchanged Pixel Hashes)

From `.raven/rich-paint-r6-test-speed.log` (identical hashes and counts across `-debug`, `-o:speed`, and `MTL_DEBUG_LAYER=1`):
- **Warm/cold Neon baseline fixture** ([atlas_test.odin:696](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/atlas_test.odin#L696)):
  - `1×`: `draws=45 flushes=1 scissor_sets=0 page_switches=0 regions=42 upload_bytes=31564 cold=4.798125ms warm1=792.083µs warm2=624µs cold_allocs=154 hash=3fd7576d52feea7c`
  - `2×`: `draws=45 flushes=1 scissor_sets=0 page_switches=0 regions=43 upload_bytes=84240 cold=1.844042ms warm1=932.75µs warm2=676.959µs cold_allocs=97 hash=8b6015912e390e39`
- **CoreText direct-draw delta** ([gpu_test.odin:383](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/gpu_test.odin#L383)):
  - `1× origin=[0, 0]`: `mean=8.560 ink_pixels=1777`
  - `1× origin=[3.4, 2.7]`: `mean=19.472 ink_pixels=1842`
  - `2× origin=[0, 0]`: `mean=13.380 ink_pixels=5592`
  - `2× origin=[3.4, 2.7]`: `mean=17.091 ink_pixels=5666`

---

## Round 5 Finding Resolution Audit (`review-r5.md` R5-1 – R5-5)

| # | Severity | Status | Verified Worktree Evidence |
| --- | --- | --- | --- |
| R5-1 | High | **Resolved** | [round5_test.odin:198-203](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/round5_test.odin#L198-L203) renamed `distinct` to `has_distinct_size`. `odin check odin/rich_paint -vet`, `odin check odin/rich_editor`, `replay` build, and all 79 tests compile cleanly. |
| R5-2 | High | **Resolved** | [cache.odin:148-199,237-240](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/cache.odin#L148-L199): `cache_reserve` reserves `((len(p.index) + 1) * 100 + 74) / 75 + 1` buckets (strictly past Odin's 75% map grow threshold `cap * 75 / 100` before `atlas_place`/`atlas_write`); `cache_insert` checks `append(&p.entries, rec)`, verifies `got, ok := p.index[rec.key]; !ok || got != id`, rolls back `p.entries` / `p.free_ids` on failure, increments `p.pages[rec.page].regions` only after verified insert, and uses `_ = pop(...)` / `_, _ = append(...)` cleanly under `-vet`; `cache_store` frees `rec` and propagates `ierr`. Group 5's full allocation-failure sweep passes every `k` at 1× and 2× across `-debug`, `-o:speed`, and `MTL_DEBUG_LAYER=1` with 0 leaks. |
| R5-3 | Medium | **Resolved** | [round5_test.odin:517-524](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/round5_test.odin#L517-L524) checks `len(view.raw_media) == 1` and compares the end caret against `int(math.round(f64(slot.x + slot.w) * scale))` from `view.raw_media[0].rect`. Passes at 1× and 2× in all three test modes. |
| R5-4 | Medium | **Resolved** | [round5b_test.odin:50-58,173-176,190](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/round5b_test.odin#L50-L58): `reject()` aborts any unexpectedly accepted `Frame_Handle` to prevent cascading `.Busy`/`.Pinned`/leaks; non-uniform finite `{37, 40}` is pinned under `accepts(...)`; `{math.inf_f64(1), 40}` and overflowing `{1e-308, 40}` are verified as `.Bad_Input` rejections. Passes in all three test modes with 0 leaks. |
| R5-5 | Low | **Resolved (minor cosmetic nits noted below)** | [tests.md:217](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/tests.md#L217) now includes `-vet` before `-vet-packages:main,rich_paint`; [round5b_test.odin:247-248](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/round5b_test.odin#L247-L248) matches the actual sweep fixture. |

---

## Code Audit of Round 6 Changes

### 1. `cache_reserve`, `cache_insert`, and `cache_store` ([cache.odin:143-242](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/cache.odin#L143-L242))
- **Load-factor reserve math:** For any `L = len(p.index)` (`0 <= L <= MAX_CACHE_ENTRIES = 1 << 20`), `req = ((L + 1) * 100 + 74) / 75 + 1` cannot overflow 64-bit `int` (`<= 1.05e8 / 75 + 1`). Because `reserve(&p.index, req)` ensures `cap(p.index) >= req`, Odin's grow threshold `(cap * 75) / 100 >= L + 1 > L`, so `p.index[rec.key] = id` never triggers a map grow during `cache_insert`. All allocation failures for index growth occur inside `cache_reserve` *before* `new(Entry)`, `atlas_place`, or `atlas_write` run, keeping page state untouched on OOM.
- **Explicit insert check & rollback:** Both callers of `cache_store` (`cache_glyph` and `cache_label`) only invoke it after confirming `key` is absent from `p.index`, and intermediate page resets can only delete keys. Thus if a future runtime change lowered the map load factor and `p.index[rec.key] = id` dropped on OOM, `got, ok := p.index[rec.key]` sees `!ok`, restores `p.entries` (via `_ = pop(&p.entries)` when `fresh`, or `p.entries[id] = nil` + `_, _ = append(&p.free_ids, id)` using the slot just popped from the pre-reserved `free_ids`), skips incrementing `p.pages[rec.page].regions`, and returns `.Out_Of_Memory`. `cache_store` frees `rec` and propagates the error; `prepare_panel` rolls back slabs and releases holds without pinning or publishing a panel.
- **Safety note on `free_ids`:** `painter_init` reserves `limits.max_cache_entries` in `p.free_ids`, and `cache_insert` only appends `id` back to `p.free_ids` immediately after popping it, so rollback cannot allocate.

### 2. Test Fixes ([round5_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/round5_test.odin), [round5b_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/round5b_test.odin))
- `marker_edge_carets_fill_the_block_row_height_at_both_edges` accurately verifies that the start caret sits at `<= 1 px` from the left edge and the end caret sits within `1 px` of `view.raw_media[0].rect`'s right edge (which `rich_layout`'s `layout_block` spans across the full viewport width `200`).
- `begin_frame_validates_the_pass_descriptor_matrix_without_reserving_a_slot` thoroughly tests pixel format, multisampling, missing `.RenderTarget` usage, wrong/missing color attachment 0, all 10 attachment overrides (resolve, color 1, level, slice, depth plane, render-target width/height/array length, depth, stencil), committed command buffer, NaN/zero/negative/infinite/overflowing logical sizes, NaN/Inf clear colors with `clear_pass = true`, and pins Gekko's real acceptance semantics for non-uniform finite scales and `clear_pass` vs load action.

---

## Non-Blocking Notes (Informational Only)

1. **`atlas_test.odin:694-695,701-702` indentation:** Cosmetic extra tab on the two `scissor_sets`/`page_switches` lines added in Round 5.
2. **Optional `runtime.map_insert` cleanup:** During the upcoming Neon optimization pass, `cache_insert` can optionally switch from `p.index[rec.key] = id` + read-back lookup to `_, merr := runtime.map_insert(&p.index, rec.key, id)` to avoid the extra hash lookup on cold misses. Current code is already sound and verified.
3. **Doc status lines:** [implementation.md](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/implementation.md) and [tests.md](file:///Users/taco/gits/tacogips/emaki/odin/rich_paint/tests.md) still note "written without a shell; nothing compiled or run" from the Round 5/6 author turns; the coordinator may optionally refresh those status headers with this review's passing 79-test results when integrating.

---

## Scope & Preservation Check

- **Zero code edits by reviewer:** Only `odin/rich_paint/review-r6.md` was created; no `.odin`, `.metal`, `.lean`, `.qnt`, or `mise.toml` files were touched.
- **Historical records & vendor preserved:** `review.md`, `review-r2.md`, `review-r3.md`, `review-r4.md`, `review-r5.md`, `independent_test.odin`, and `vendor/**` have zero diff against the index.
- **FFI hygiene:** `grep -rn "foreign" odin/rich_paint/` confirms zero local `foreign` blocks in any `.odin` file; all CoreFoundation ranges use `CF.Range`.
- **Generated files:** All test binaries, traces, and verification logs were written strictly under `.raven/`.
