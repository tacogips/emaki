# Independent Review (Round 5): `odin/rich_paint`

## Verdict: **Changes Requested**

Round 5 closed all coordinator-fixed items from Round 4 (**R4-1**, **R4-2**, **R4-3**), completed **R4-5** (Lean lifting lemmas, warm/cold fixture `scissor_sets`/`page_switches` telemetry, and doc sync), and implemented all five **R4-4** acceptance test groups across `round5_test.odin` (10 tests) and `round5b_test.odin` (2 tests), bringing the suite to 79 tests total. Lean proofs (`330` declarations, `164` theorems) and Quint checks (`paint.qnt` typecheck, 4/4 witness runs, 1000×60 invariant simulation) all pass cleanly.

However, because both the Round 5 implementer and tester turns had no shell compiler access, **one compile-breaking syntax error** blocks every Odin target in the actual worktree, and a read-only diagnostic probe under `.raven/` (renaming only that reserved keyword on an isolated copy) uncovered **one genuine production OOM bug in `cache.odin`** (caught directly by Group 5's allocation-failure sweep!) plus **two test assertion bugs** in `round5_test.odin` and `round5b_test.odin`:

1. **Blocking (High) — Syntax error on Odin reserved keyword `distinct` (`round5_test.odin:198,201,203`):** `has32, distinct := false, false` breaks `odin check odin/rich_paint`, `odin check odin/rich_editor`, `odin build odin/rich_paint/replay`, Quint ITF replay, and all `odin test odin/rich_paint` runs.
2. **Blocking (High) — Genuine production bug: silent map-insert drop on OOM in `cache.odin:145-183`:** Group 5's allocation-failure sweep fails at `k=54` and `k=74` (both 1× and 2×, across `-debug`, `-o:speed`, and `MTL_DEBUG_LAYER=1`). `cache_reserve` calls `reserve(&p.index, len(p.index) + 1)`, which checks bucket capacity (`cap = 8, 16, ...`) rather than Odin's 75% load-factor grow threshold (`6, 12, ...`). As a result, `reserve` is a no-op at `len == 6` and `len == 12`, and `p.index[rec.key] = id` in `cache_insert` triggers a grow whose `.Out_Of_Memory` is silently ignored — dropping the key, returning `.None` from `prepare_panel`, and leaving `19` live entries vs `18` index keys without rolling back slabs or pins.
3. **Blocking (Medium) — Block-row end-caret assertion bug (`round5_test.odin:517`):** `marker_edge_carets_fill_the_block_row_height_at_both_edges` checks the end caret against `100 * scale` (`element.metrics.width`), whereas `rich_layout`'s `layout_block` (`odin/rich_layout/build.odin:426`) sizes block slots to `viewport.w` (`200`), placing the end caret at `x = 198..200`.
4. **Blocking (Medium) — `begin_frame` scale-rejection assertion & missing failure cleanup (`round5b_test.odin:50-54,170`):** `"inconsistent scale"` passes `logical = {37, 40}` for a `100 × 40` texture expecting `.Bad_Input`, but Gekko's `scale_for_target` (`vendor/gekko/text/line.odin:593-605`) intentionally accepts positive finite non-uniform scales (`{100/37, 1.0}`) and returns `.None`. Because `reject()` does not abort an unexpectedly accepted handle, the `max_frames = 1` slot stays occupied, cascading into `.Busy` on subsequent checks and `.Pinned` + 9 leaks on `rig_destroy`.

Aside from these 4 items, **all 76 other tests** (including all 67 Round 1–4 tests, 9/10 tests in `round5_test.odin`, and every other allocation point in Group 5's sweep) pass across `-debug`, `-o:speed`, and `MTL_DEBUG_LAYER=1` with **0 leaks and 0 bad frees**, and replay + 9/9 mutation checks pass cleanly.

---

## Independent Verification Evidence (Foreground Runs)

All checks were executed in the foreground from the repository root with complete stdout/stderr logs saved under `.raven/`. Toolchain observed: `odin version dev-2026-12-nightly:709b1cf`, `raven-cli 1`, `quint 0.35.0`.

### 1. Actual Worktree Verification (Untouched Tree)

| Check | Command | Exit | Log | Summary |
| --- | --- | --- | --- | --- |
| Package check (`-vet`) | `odin check odin/rich_paint -vet -no-entry-point` | **`1`** | `.raven/rich-paint-r5-check.log` | **FAIL:** `round5_test.odin(198:18) Syntax Error` (`distinct` keyword) |
| Downstream API check | `odin check odin/rich_editor -no-entry-point` | **`1`** | `.raven/rich-paint-r5-rich-editor-check.log` | **FAIL:** blocked by `round5_test.odin(198:18)` |
| Lean proofs | `.raven/raven lean prove odin/rich_paint/proofs/Paint.lean` | **`0`** | `.raven/rich-paint-r5-lean.log` | **PASS:** `330 declarations, 164 theorems`, standard axioms only (`propext`/`Classical.choice`/`Quot.sound`) |
| Quint typecheck | `.raven/raven quint check odin/rich_paint/paint.qnt` | **`0`** | `.raven/rich-paint-r5-quint-check.log` | **PASS:** clean |
| Quint witness runs | `quint test odin/rich_paint/paint.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/rich-paint-r5-traces/{test}.itf.json'` | **`0`** | `.raven/rich-paint-r5-quint-runs.log` | **PASS:** 4/4 passing (`lifecycle_run`, `reset_run`, `write_run`, `poison_run`) |
| Quint invariant run | `quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | **`0`** | `.raven/rich-paint-r5-quint-run.log` | **PASS:** 1000 traces × 60 steps, no violation |
| Replay build (scoped `-vet`) | `odin build odin/rich_paint/replay -vet -vet-packages:main,rich_paint -out:.raven/rich-paint-r5-replay` | **`1`** | `.raven/rich-paint-r5-replay-build.log` | **FAIL:** blocked by `round5_test.odin(198:18)` |
| Quint ITF replay | `RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345` | **`1`** | `.raven/rich-paint-r5-quint-replay.log` | Quint trace gen `[ok]`, runner compile blocked by `round5_test.odin(198:18)` |
| Odin tests (`-debug`, tracked) | `odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r5-debug` | **`1`** | `.raven/rich-paint-r5-test-debug.log` | **FAIL:** blocked by `round5_test.odin(198:18)` |
| Odin tests (`-o:speed`, tracked) | `odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r5-speed` | **`1`** | `.raven/rich-paint-r5-test-speed.log` | **FAIL:** blocked by `round5_test.odin(198:18)` |
| Odin tests (`MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r5-mtl-debug` | **`1`** | `.raven/rich-paint-r5-test-mtl-debug.log` | **FAIL:** blocked by `round5_test.odin(198:18)` |

### 2. Diagnostic Probe (Isolated `.raven` Copy with Only `distinct` -> `other_size`, Zero Repo Edits)

To avoid stopping at the first syntax error, `odin/rich_paint` was copied into a temporary directory under `.raven/r5-probe` (removed after the run; zero repository files touched) with only `distinct` renamed to `other_size` at `round5_test.odin:198,201,203`:

| Probe Check | Exit | Log | Summary |
| --- | --- | --- | --- |
| `odin check ... -vet -no-entry-point` | `0` | `.raven/rich-paint-r5-probe-check.log` | Clean (zero other syntax/type/`-vet` errors across all files) |
| Replay build + 4 witness replays + 9 mutations | `0` | `.raven/rich-paint-r5-probe-replay-build.log`, `.raven/rich-paint-r5-probe-witness-replay.log`, `.raven/rich-paint-r5-probe-mutations.log` | Replayed 4 traces (`leaks=0`, `bad_frees=0`); rejected all 9 altered states at expected transitions |
| `odin test ... -vet -debug` (tracked) | `1` | `.raven/rich-paint-r5-probe-debug.log` | **76/79 passed**; 3 failures (R5-2, R5-3, R5-4); 0 leaks on all other 78 tests |
| `odin test ... -vet -o:speed` (tracked) | `1` | `.raven/rich-paint-r5-probe-speed.log` | **76/79 passed**; exact same 3 failures (R5-2, R5-3, R5-4) |
| `MTL_DEBUG_LAYER=1 odin test ... -vet -debug` (tracked) | `1` | `.raven/rich-paint-r5-probe-mtl-debug.log` | **76/79 passed** under Metal API validation; exact same 3 failures (R5-2, R5-3, R5-4) |

Measured metrics logged during the Metal probe runs (confirming R4-5 fixture telemetry and unchanged pixel hashes):
- Warm/cold Neon baseline fixture (`atlas_test.odin:696`):
  - `1×`: `draws=45 flushes=1 scissor_sets=0 page_switches=0 regions=42 upload_bytes=31564 cold_allocs=154 hash=3fd7576d52feea7c`
  - `2×`: `draws=45 flushes=1 scissor_sets=0 page_switches=0 regions=43 upload_bytes=84240 cold_allocs=97 hash=8b6015912e390e39`
- CoreText direct-draw delta (`gpu_test.odin:383`):
  - `1× origin=[0, 0]`: `mean=8.560 ink_pixels=1777`
  - `1× origin=[3.4, 2.7]`: `mean=19.472 ink_pixels=1842`
  - `2× origin=[0, 0]`: `mean=13.380 ink_pixels=5592`
  - `2× origin=[3.4, 2.7]`: `mean=17.091 ink_pixels=5666`

---

## Round 4 Finding Resolution Audit (`review-r4.md` R4-1 – R4-5)

| # | Severity | Status | Verified Worktree Evidence |
| --- | --- | --- | --- |
| R4-1 | High | **Resolved** | `proofs/Paint.lean:674-679` (`reset_implies_writable`) uses `Classical.byContradiction`; `.raven/raven lean prove` exits `0` (`330` declarations, `164` theorems, standard axioms only). |
| R4-2 | High | **Resolved** | `round4_test.odin:265-284` clears `params.cursor = {}`, asserts `ink_in == 0` at 1×/2×, `glyph_misses > 0`, and `sprite_draws == 0`; passes in probe across debug, `-o:speed`, and `MTL_DEBUG_LAYER=1`. |
| R4-3 | Medium | **Resolved** | `raster.odin:97-111` uses core `CT.FontCreateCopyWithSymbolicTraits` and `CT.FontSymbolicTraits`; `grep -rn "foreign" odin/rich_paint/` confirms zero local `foreign` blocks in any `.odin` file. |
| R4-4 | Medium | **Partially Resolved (4 Blocking Findings)** | All 5 acceptance groups are present (`round5_test.odin`, `round5b_test.odin`). Groups 1 and 3 pass in probe once R5-1 is fixed; Group 1 is blocked in the worktree by R5-1 (`distinct` keyword), Group 2 fails at `round5_test.odin:517` (R5-3), Group 4 fails at `round5b_test.odin:170` (R5-4), and Group 5 caught a real production OOM bug in `cache.odin` (R5-2). |
| R4-5 | Low | **Resolved** | `atlas.odin:356-361` guards `r.x < 0`, `r.y < 0`, and `i64(r.x)+i64(r.w) > i64(p.dim)` / `i64(r.y)+i64(r.h) > i64(p.dim)`; `proofs/Paint.lean:362-383,575-626` adds and proves `foldl_ok`, `accOk_empty`, `build_ok`, `advance`, `inshelf_preserves`, `newshelf_preserves`; `atlas_test.odin:694-706` asserts `scissor_sets == 0` and logs `scissor_sets` and `page_switches`; `implementation.md` and `tests.md` removed stale Round 3 claims. (Minor leftover nits in R5-5.) |

---

## Actionable Findings (Round 5)

### High Severity (Blocking)

#### R5-1. Syntax error in `round5_test.odin:198,201,203`: Odin reserved keyword `distinct` used as identifier
- **Where:** `odin/rich_paint/round5_test.odin:198-203`
- **Observed error (`.raven/rich-paint-r5-check.log`, exit 1):**
  ```text
  odin/rich_paint/round5_test.odin(198:18) Syntax Error: Expected a type, got ':'
      has32, distinct := false, false
                     ^
  ```
- **Impact:** Breaks compilation of `odin/rich_paint`, `odin/rich_paint/replay`, and downstream `odin/rich_editor`.
- **Fix:** Rename `distinct` to a non-keyword identifier (e.g. `other_size`) on lines 198, 201, and 203.

#### R5-2. Production OOM bug in `cache.odin`: `cache_reserve` ignores Odin's 75% map load factor and `cache_insert` silently drops keys on map-grow OOM
- **Where:** `odin/rich_paint/cache.odin:145-183,221`
- **Observed failure (`.raven/rich-paint-r5-probe-debug.log`, `.raven/rich-paint-r5-probe-speed.log`, `.raven/rich-paint-r5-probe-mtl-debug.log`):**
  ```text
  [round5b_test.odin:297:sweep_step()] k=54 (scale 1): failed allocation reported as None
  [round5b_test.odin:301:sweep_step()] k=54: frame slabs not rolled back
  [round5b_test.odin:303:sweep_step()] k=54: ledger kept a panel or page of the failed prepare
  [round5b_test.odin:305:sweep_step()] k=54: page 0 still pinned
  [round5b_test.odin:314:sweep_step()] k=54: 19 live entries but 18 index keys
  ```
  (Repeated at `k=74` at 1×, and at `k=54` and `k=74` at 2×.)
- **Root cause (verified against `$(odin root)/base/runtime/dynamic_map_internal.odin:43,160-167,559-567,901-906,914-932`):**
  - Odin's `map_reserve_dynamic(m, new_capacity)` compares `new_capacity` against raw bucket capacity `map_cap(m)` (`8, 16, 32, ...`) and returns `nil` without resizing whenever `map_cap(m) >= new_capacity`.
  - Meanwhile, `__dynamic_map_check_grow` triggers a grow whenever `m.len >= map_resize_threshold(m) = (map_cap(m) * 75) / 100` (`6` for `cap=8`, `12` for `cap=16`).
  - Therefore, at `len(p.index) == 6` (`k=54`) and `len(p.index) == 12` (`k=74`), `cache_reserve`'s `reserve(&p.index, len(p.index) + 1)` returns `nil` without allocating. Then `cache_insert` executes `p.index[rec.key] = id`, which attempts to grow the map, receives `.Out_Of_Memory` inside `__dynamic_map_set`, and **discards the error** (Odin's index-assign syntax ignores the allocator error).
  - `cache_insert` still leaves `rec` in `p.entries`, increments `p.pages[rec.page].regions`, and returns `.None` — so `prepare_panel` succeeds with an orphaned unindexed `Entry` (`19` live entries, `18` index keys) and breaks the atomic rollback contract.
- **Fix (two-part, in `odin/rich_paint/cache.odin`):**
  1. In `cache_reserve` (`cache.odin:176`), reserve bucket capacity strictly past Odin's 75% load factor so `p.index` grows *before* `atlas_place`/`atlas_write`:
     ```odin
     // Odin maps grow when len >= (cap * 75) / 100, while reserve() checks bucket cap.
     // Reserve enough buckets so (cap * 75) / 100 > len(p.index).
     index_cap := ((len(p.index) + 1) * 100 + 74) / 75
     if reserve(&p.index, index_cap) != nil {
         return .Out_Of_Memory
     }
     ```
  2. In `cache_insert` (`cache.odin:145-165`) and `cache_store` (`cache.odin:221`), never ignore map insertion errors (belt-and-suspenders against any future runtime load-factor change): use builtin `map_insert(&p.index, rec.key, id)` (`base/runtime/core_builtin.odin:1819`), rollback `p.entries`/`p.free_ids` on `merr != nil` and return `.Out_Of_Memory`, and propagate the error from `cache_insert(p, rec)` in `cache_store` (freeing `rec`).

---

### Medium Severity (Blocking Test Failures)

#### R5-3. `marker_edge_carets_fill_the_block_row_height_at_both_edges` asserts wrong block right edge (`round5_test.odin:517`)
- **Where:** `odin/rich_paint/round5_test.odin:485-518`
- **Observed failure (`.raven/rich-paint-r5-probe-debug.log`):**
  ```text
  [round5_test.odin:517:marker_edge_carets_fill_the_block_row_height_at_both_edges()] the end caret sits at the right edge of the slot
  ```
  (Fails at both 1× and 2×.)
- **Root cause:** `odin/rich_layout/build.odin:426` lays out block media slots across the full viewport width (`push_block(stack, b.viewport.x, b.viewport.w, element.metrics.height)` -> `rect.w = 200`, not `element.metrics.width = 100`), and `marker_caret_rect` (`odin/rich_layout/source.odin:196`) places the `.End` caret at `x = rect.x + rect.w - stroke = 198`, so `box.right == 200 * scale`. The test hardcoded `100 * scale`.
- **Fix:** Check `len(view.raw_media) == 1` and compare `box.right` against the actual block slot's right edge `int(math.round(f64(slot.x + slot.w) * scale))` (which is `200 * scale` for `viewport.w = 200`), or set `viewport.w = 100` if a 100-pt slot width is intended.

#### R5-4. `begin_frame_validates_the_pass_descriptor_matrix_without_reserving_a_slot` expects non-uniform scale rejection and leaks the frame slot on unexpected `.None` (`round5b_test.odin:50-54,170`)
- **Where:** `odin/rich_paint/round5b_test.odin:48-54,163-171`
- **Observed failure (`.raven/rich-paint-r5-probe-debug.log`):**
  ```text
  [round5b_test.odin:52:reject()] inconsistent scale: got None, want Bad_Input
  [round5b_test.odin:53:reject()] inconsistent scale: a rejected begin_frame reserved the slot
  ...
  [round5b_test.odin:67:accepts()] Load action with clear_pass: got Busy
  [harness_test.odin:42:rig_destroy()] expected painter_destroy(&r.painter) to be None, got Pinned
  Memory failure ... with 9 leaks and 0 bad frees.
  ```
- **Root cause:**
  1. Gekko's `scale_for_target` (`vendor/gekko/text/line.odin:593-605`, explicitly tested in `vendor/gekko/text/tests.md:24`) accepts any positive finite `logical_w`/`logical_h` producing positive finite `scale = {pixel_w / logical_w, pixel_h / logical_h}` — including non-uniform and non-integer scales such as `{100/37, 1.0}`. So `logical = {37, 40}` on a `100 × 40` target is valid and returns `.None`.
  2. `reject()` discards the returned `Frame_Handle` without aborting it when `err == .None`, leaving the single `max_frames = 1` slot occupied for all subsequent assertions and causing `painter_destroy` to return `.Pinned` and leak the painter allocations.
- **Note on `clear_pass` vs load action:** `round5b_test.odin:180-186` and `tests.md:303-310` accurately reflect `design.md:12` and Gekko's `validate_pass_descriptor` (`vendor/gekko/text/interleave.odin:62-67,121-126`): the parent controls load/store actions and `clear_pass` only gates clear-color finiteness. No production change to `begin_frame` is required here.
- **Fix:**
  1. Replace the `"inconsistent scale"` rejection at line 170 with an actually rejected scale input from `scale_for_target` (e.g., `{math.inf_f64(1), 40}` and an overflowing subnormal `{1e-308, 40}` where `100 / 1e-308 = +Inf`), and optionally check `{37, 40}` under `accepts(...)` to pin non-uniform scale acceptance.
  2. In `reject()` (`round5b_test.odin:50-54`), capture `h, err := begin_frame(...)`, record the failed expectations, and then `if err == .None { _ = abort(p, h) }` so an unexpected acceptance does not cascade into false `.Busy`/`.Pinned`/leak noise.

---

### Low Severity / Notes

#### R5-5. Minor doc, comment, and formatting nits
- **`tests.md:217`:** The Round 3 replay build command says `odin build odin/rich_paint/replay -vet-packages:main,rich_paint` (missing `-vet` before `-vet-packages`; line 113 is correct).
- **`round5b_test.odin:240-241`:** The comment above `prepare_panel_rolls_back_atomically_for_every_failing_allocation` says "and a selection fill", whereas `layout_build` uses a collapsed `0..0` selection (and no media element). The sweep still exercises quads, draws, spans, fonts, label_fonts, entries, index, pages, shelves, scratch_pages, and ledger frames/panels/pages; updating the comment (or optionally adding a non-empty selection + media slot) keeps comment and fixture in sync.
- **`atlas_test.odin:694-695,701-702`:** One extra tab of indentation on the added `scissor_sets`/`page_switches` lines (cosmetic).
- **`atlas_write` defensive bitmap check (`atlas.odin:356-361`):** Region coordinate and dimension bounds against `p.dim` are now checked; `bm.stride < bm.width * 4 || len(bm.pixels) < bm.stride * bm.height` is checked upstream in `cache_store` via `text.bitmap_validate` (safe for all production callers, optional defensive check for direct callers; `round4_test.odin:335` can also assert `r.x + r.w > dim`).
- **Doc refresh after fixes:** Once R5-1 – R5-4 are fixed and all foreground gates pass (including `odin check`, `odin test` in debug/`-o:speed`/`MTL_DEBUG_LAYER=1`, Lean, Quint, replay, mutations, and `odin check odin/rich_editor`), update the "not compiled, not run" notes in `implementation.md` and `tests.md` with the final verified counts (79 tests).

---

## Scope & Preservation Check

- `review.md`, `review-r2.md`, `review-r3.md`, `review-r4.md`, `independent_test.odin`, and `vendor/**` have zero diff against the index.
- Coordinator Round 4 fixes (`proofs/Paint.lean`, `raster.odin`, `atlas.odin`, `round4_test.odin`) are intact.
- `mise.toml` changes in the repo are exclusively unrelated `verify:hop` entries; `test:rich-paint` was untouched.
- All verification logs and binaries were written strictly under `.raven/`; no code files were modified by this review.
