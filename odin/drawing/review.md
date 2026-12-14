# Review: `odin/drawing` (Embedded Vector Drawing Canvas)

- **Baseline:** `6937479` (`.raven/emaki-baseline/crates/emaki-core/src/canvas.rs`, `.raven/emaki-baseline/crates/emaki-core/src/palette.rs`, `.raven/emaki-baseline/crates/emaki-core/src/rich/persist_canvas.rs`, `.raven/emaki-baseline/proofs/Emaki/Canvas.lean`, cross-checked against `.raven/emaki-baseline/crates/emaki-core/tests/lean_oracle.rs` and `.raven/emaki-baseline/proofs/Main.lean`)
- **Targets reviewed:** `odin/drawing/design.md`, `odin/drawing/drawing.odin`, `odin/drawing/drawing_test.odin`, `odin/drawing/proofs/Canvas.lean`, `odin/drawing/drawing.qnt`, `odin/drawing/replay/main.odin`, `odin/drawing/implementation.md`, `odin/drawing/tests.md`; cross-checked against `odin/rich/rich.odin`, `vendor/raven/quint-odin/driver.odin`, `mise.toml`, and `tests/drawing_oracle/{check.py,reference.rs,main.odin}`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `Lean 4.36.0`, `quint 0.35.0` (macOS 64-bit)
- **Verdict:** **APPROVE** — No High or Medium blocking defects were found. Every automated verification gate was executed independently in the foreground from the repository root and passed cleanly: `odin check -vet`, `29/29` Odin unit/property/fault-injection tests across `-debug -vet`, `-o:speed -vet`, and `-disable-assert` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees), compiled-Rust differential parity (`40,000` history steps and `343` bit-exact `f32` camera projections in both `-o:none` and `-o:speed`), Raven Lean proof & axiom audit (`391` declarations, `174` theorems, standard axioms only), Quint typecheck, `500×60` `safe` invariant simulation (`30,500` states), all `5/5` directed `*_run` witnesses + real Odin replay in both debug and speed (`leaks=0 bad_frees=0`), and `100×60` random replay (`6,100` states, `leaks=0 bad_frees=0`). Seven non-blocking Low follow-up items are recorded below for optional cleanup.

---

## Independent verification results

Although `implementation.md` and `tests.md` recorded the package as uncompiled/unrun because earlier turns' shells refused tool invocations, every gate was executed directly in the foreground during this review with complete logs retained under `.raven/drawing-review-logs/`. No source files, `mise.toml`, or files outside `odin/drawing/review.md` were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`drawing`, `-vet`) | `odin check odin/drawing -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/drawing-review-logs/odin-check-vet.log`) |
| Odin tests (`-debug -vet`, strict mem) | `odin test odin/drawing -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-debug` | `0` | **29/29 passed** in 4.076ms, 0 leaks, 0 bad frees (`.raven/drawing-review-logs/odin-test-debug.log`) |
| Odin tests (`-o:speed -vet`, strict mem) | `odin test odin/drawing -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-speed` | `0` | **29/29 passed** in 941µs, 0 leaks, 0 bad frees (`.raven/drawing-review-logs/odin-test-speed.log`) |
| Odin tests (`-disable-assert`, strict mem) | `odin test odin/drawing -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-noassert` | `0` | **29/29 passed** in 6.482ms, 0 leaks, 0 bad frees (`.raven/drawing-review-logs/odin-test-noassert.log`) |
| Rust differential parity | `mise exec -- python -B tests/drawing_oracle/check.py` | `0` | Matched `40,000` history steps and `343` bit-exact `f32` camera projections against compiled Rust `canvas.rs` in both `-o:none` and `-o:speed` (`.raven/drawing-review-logs/parity-drawing.log`) |
| Lean proofs & axiom audit | `mise exec -- .raven/raven lean prove odin/drawing/proofs/Canvas.lean` | `0` | `axiom audit ok: odin/drawing/proofs/Canvas.lean (391 declarations, 174 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/drawing-review-logs/lean-prove.log`) |
| Quint typecheck | `mise exec -- .raven/raven quint check odin/drawing/drawing.qnt` | `0` | Clean (`.raven/drawing-review-logs/quint-check.log`) |
| Quint invariant simulation | `mise exec -- quint run odin/drawing/drawing.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across `500×60` traces (`max=61, min=61, avg=61.00`) (`.raven/drawing-review-logs/quint-run-500.log`) |
| Quint directed witnesses | `mise exec -- quint test odin/drawing/drawing.qnt --match '_run$' --backend typescript --seed=12345 --out-itf ".raven/drawing-review.k9lK2zqb/{test}.itf.json"` | `0` | **5/5 passing** (`restore_run`, `bounds_run`, `overlap_run`, `history_run`, `camera_run`) in 42ms (`.raven/drawing-review-logs/quint-named-runs.log`) |
| Replay build (debug, `-vet-packages:main`) | `odin build odin/drawing/replay -debug -vet -vet-packages:main -out:.raven/drawing-replay-debug` | `0` | Clean build (`.raven/drawing-review-logs/replay-build-debug.log`) |
| Replay build (speed, `-vet-packages:main`) | `odin build odin/drawing/replay -o:speed -vet -vet-packages:main -out:.raven/drawing-replay-speed` | `0` | Clean build (`.raven/drawing-review-logs/replay-build-speed.log`) |
| Replay build (scoped `-vet-packages:main,drawing`) | `odin build odin/drawing/replay -debug -vet -vet-packages:main,drawing -out:.raven/drawing-replay-debug-vet` | `0` | Clean build across both `main` and `drawing` (`.raven/drawing-review-logs/replay-build-vet-both.log`) |
| Replay build (unscoped `-vet`, diagnostic) | `odin build odin/drawing/replay -debug -vet -out:.raven/drawing-replay-debug-allvet` | `1` | 0 diagnostics in `odin/drawing` or `odin/drawing/replay`; fails only on 4 pre-existing `-vet` diagnostics in `vendor/raven/quint-odin/{replay,contract,itf}.odin` (`.raven/drawing-review-logs/replay-build-allvet.log`) |
| Directed witness ITF replay (debug) | `.raven/drawing-replay-debug .raven/drawing-review.k9lK2zqb/*_run.itf.json` | `0` | `Replayed 5 traces (drawing) leaks=0 bad_frees=0` (`.raven/drawing-review-logs/replay-named-debug.log`) |
| Directed witness ITF replay (speed) | `.raven/drawing-replay-speed .raven/drawing-review.k9lK2zqb/*_run.itf.json` | `0` | `Replayed 5 traces (drawing) leaks=0 bad_frees=0` (`.raven/drawing-review-logs/replay-named-speed.log`) |
| Quint random replay (`safe`) | `RAVEN_RUNNER=odin/drawing/replay mise exec -- .raven/raven quint test odin/drawing/drawing.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (drawing) leaks=0 bad_frees=0` across `6,100` states (`.raven/traces.9815034691`, `.raven/drawing-review-logs/raven-quint-test.log`, `.raven/drawing-review-logs/trace-stats.log`) |

---

## Independent audit summary

### 1. Frozen public API & functional parity (`drawing.odin`, `design.md`)
- **Public surface & dependencies:** All 16 public types (`Rgba`, `Opt`, `Pt`, `BBox`, `Draw_Tool`, `Freehand`, `Rect`, `Ellipse`, `Line`, `Arrow`, `Text`, `Shape_Kind`, `Shape`, `Canvas_Camera`, `Canvas_Doc`, `Error`) and all 19 frozen public procedures match `design.md:26-86` verbatim. `Rgba :: [4]f32` aligns with `odin/rich/rich.odin:48` with zero dependency on `rich` (imports only `base:runtime`, `core:math`, `core:slice`, `core:unicode/utf8`). Persistence fields required by `rich/persist_canvas.rs` (`c.id`, `c.title`, `c.camera`, `shapes(&c)`, `canvas_restore` returning `(err, duplicate_id)`) are exposed directly. (One non-frozen constant `ID_MAX` is exported; see **Low #1**.)
- **Identity & restoration (`check_ids`, `canvas_restore`, `add_shape`):**
  - `check_ids` (`drawing.odin:592-631`) handles empty (`next = 1`), single (`ID_MAX -> .Id_Exhausted`, else `id + 1`), and `n >= 2` by sorting `(id, index)` pairs and selecting the minimum second-occurrence index across all duplicate groups before checking `top == ID_MAX`. This matches Rust `canvas.rs:183-194`'s `BTreeSet::insert` scan order identically, including `[M, 3, 3] -> .Duplicate_Id(3)`, `[M, M] -> .Duplicate_Id(M)`, `[1, 2, 2, 1] -> .Duplicate_Id(2)`, and ID `0` acceptance.
  - `add_shape` checks `s.next_id == ID_MAX` first (preventing overflow across debug and speed builds; last issuable ID is `2^64 - 2`), checks ID constraints before value validation (`design.md:182`), canonicalizes absent `fill` to `{}`, clamps `stroke_width` with `max(c.stroke_width, f32(1))`, leaves `selected_id` untouched, and does not restrict `kind` by `tool`.
  - `canvas_init` sets defaults matching Rust (`Pen`, `Rgba{f32(136)/255, f32(192)/255, f32(208)/255, f32(255)/255}`, `stroke_width = 2.5`, `camera = {0, 0, 1}`, `selected_id = {}`, `next_id = 1`). `canvas_restore` preserves finite camera/colors/widths/dimensions verbatim (including negative widths, zero/negative zoom, inverted text) and canonicalizes absent `fill` to `{}`.
- **Geometry, hit testing & camera (`drawing.odin:162-307, 768-777`):**
  - `finite(x)` (`abs(x) <= math.F32_MAX`) cleanly rejects NaN and `±Inf` while accepting `±0`, subnormals, and `±F32_MAX`.
  - `bbox_from_corners`, `bbox`, and `bbox_contains` match `canvas.rs:28-42, 83-107` on the finite wire domain, rejecting nonfinite inputs and overflowing sums/padded bounds while preserving unnormalized text extents (`origin` to `origin + (w, h)`).
  - `hit_test` scans reverse z-order at zero padding in world space, skipping absent/invalid boxes, returning `{true, 0}` distinctly from `{}` for ID `0`, and ignoring stroke width, fill, and camera.
  - `set_zoom` rejects nonfinite values without mutating `camera` and clamps finite inputs to `[0.2, 4.0]`. `world_to_screen` and `screen_to_world` evaluate `(p - pan) * zoom` and `s / zoom + pan` in `f32`, checking inputs, intermediates, and outputs, handling forward zero zoom (when intermediates are finite) and rejecting inverse `±0` zoom with `{}, false`. Bit-exact parity with Rust `canvas.rs` is confirmed across `343` camera cases in both `-o:none` and `-o:speed`.
- **History semantics (`drawing.odin:784-919`):**
  - `delete_shape` removes the exact ID preserving survivor order, clears `selected_id` only on exact match, and returns `(false, .None)` as a full no-op on missing ID (preserving redo and stale selection).
  - `clear` empties `shapes` and clears `selected_id` when nonempty, and returns `(false, .None)` as a full no-op when empty (preserving redo and stale selection).
  - `undo`/`redo` preserve `next_id` and all metadata (including stale `selected_id`), and return `false` on empty stack. Confirmed across `40,000` compiled-Rust history steps in both `-o:none` and `-o:speed`.

### 2. Ownership, cursor-history capacity invariant & OOM atomicity
- **Single-sequence cursor history (`Store`, `Edit`, `list_insert`, `list_remove`, `swap_list`):**
  - Partitioning `edits[0 ..< edit_count]` at `.Clear` entries separates the timeline into contiguous segments, each owning one backing `[]Shape` buffer (`s.items` for the active segment, `e.items` in bordering `.Clear` entries for inactive segments).
  - Within every segment, buffer capacity never shrinks (removals keep capacity, `commit_items` only replaces with a strictly larger buffer), and `.Clear` swaps the entire segment buffer intact in both directions. Hence reverse inserts in `undo`/`redo` always fit without allocating, and `undo`/`redo` are provably allocation-free.
  - Payload ownership is partitioned cleanly with no double ownership: every live `Shape` belongs to exactly one of `s.items[0 ..< s.count]`, an `.Add`/`.Delete` entry with `holds == true`, or a `.Clear` entry's `items[0 ..< count]`. `prune_redo` frees only `s.edits[s.cursor ..< s.edit_count]`; `canvas_destroy` walks live items, all `0 ..< edit_count` entries (including zero-count retained `.Clear` buffers), `s.edits`, and `c.title` exactly once, then resets `c^ = {}`.
- **Deep copies & UTF-8:** `title`, `Text.label`, and `Freehand.points` are deep-copied independently in `canvas_init`, `canvas_restore`, and `add_shape` (`clone_kind` runs before `commit_items`/`prune_redo`, safely supporting self-borrows from `shapes(c)` and aliased inputs). Zero-length slices/strings are stored as `nil`/`""` with zero allocations. UTF-8 is checked via `utf8.valid_string` (preserving embedded NUL and rejecting malformed sequences with `.Invalid_Utf8`).
- **Stage-then-commit atomicity:** All validation and fallible allocations (`clone_kind`, `stage_items`, `stage_edits`, `check_ids`, `canvas_restore` buffer/child clones) complete off-owner before any live state is mutated. Rollback frees only newly staged buffers/children, leaving prior pointers, contents, counters, and redo intact. Zero leaks and zero bad frees across all test and replay runs.

### 3. Lean proof correspondence (`proofs/Canvas.lean`)
- Lines `1..206` retain `.raven/emaki-baseline/proofs/Emaki/Canvas.lean` byte-for-byte verbatim (all baseline types, `BBox.fromCorners_wf`, `foldl_bbox_wf`, `pointsBBox_wf`, `ShapeKind.bbox_wf`, `clampZoomPct_bounds`, `Camera.clamp_wf`, integer hundredth-pixel projections, `hitTest_mem`, `addShape_undo_roundtrip`, `deleteShape_undo_roundtrip`).
- Additions (`Canvas.lean:207-557`) cover every theorem required by `design.md:221-231`: unit-zoom projections (`worldToScreen_unit`, `screenToWorld_unit`), topmost hit (`hitTest_last`), guarded delete (`deleteChecked`, `deleteChecked_missing`, `deleteChecked_present`), `clear` no-op and round-trip (`clear_empty`, `clear_nonempty`, `clear_undo_roundtrip`), empty-stack no-ops and exact undo/redo inverses (`undo_empty`, `redo_empty`, `undo_redo_exact`, `redo_undo_exact`), and fresh-ID / distinct-ID preservation across current, undo, and redo snapshots (`IdDoc.Inv`, `IdDoc.next_fresh`, `IdDoc.{add,del,clr,undo,redo}_inv`, `Reachable.inv`).
- Abstract-model scope caveats (natural text dimensions, `Shape.Wf` for added vs restored shapes, f32/allocation/correspondence boundaries) are stated explicitly (`Canvas.lean:209-214`). Axiom audit confirms zero `sorry`/`admit`/extra axioms.

### 4. Quint model & replay (`drawing.qnt`, `replay/main.odin`)
- `drawing.qnt` models `shapes`, `undo_s`, and `redo_s` as independent snapshot lists (decoupled from the Odin cursor/edit-log implementation), records `op`, all inputs, results, probes, and pre-state witnesses, and verifies `safe` across all invariants (`inv_ids`, independent filter-based `inv_hit`, `inv_projection`, per-op transition invariants).
- `replay/main.odin` uses strict exact-field decoding (`decode_action` reads inputs only), dispatches solely to production `drawing` procedures (using the build-destroy-move-zero handshake for `restore`), copies retained log slices out of the per-step arena, verifies all public fields, probes, pre-state witnesses, and checks exact `undo_s`/`redo_s` snapshot contents by replaying the input prefix on a second owner and traversing undo/redo without disturbing the primary document. Tolerance (`1e-5`) is restricted strictly to `cam_z == 20` (`0.2_f32`); all other zooms compare exact `==`.
- Across the `100×60` random replay (`6,100` states, `.raven/drawing-review-logs/trace-stats.log`), every op in `step` is well-exercised (`add`: 484, `camera`: 492, `clear`: 512 [227 ok / 285 no-op], `color`: 522, `delete`: 525 [44 ok / 481 no-op], `probe`: 485, `redo`: 510 [114 ok / 396 no-op], `select`: 453, `tool`: 480, `undo`: 499 [369 ok / 130 no-op], `width`: 514, `zoom`: 524; `627` hits / `5,473` misses).

### 5. Native tests (`drawing_test.odin`)
- All 3 baseline Rust unit tests (`canvas_restore_ids`, `hit_test_excludes_outside_bbox`, `canvas_add_hit_test_and_undo_redo`) are faithfully ported (`drawing_test.odin:203-260`).
- All 29 tests cover restore ID ordering/exhaustion (`M-2`, `M-1`, `M`), init defaults, all 6 shape kinds, padding/subnormals/signed zero/nonfinite/overflow bounds, camera clamping/degenerate zoom/nonfinite intermediates, UTF-8/NUL/verbatim restore/IDs above `2^53`, deep ownership/poisoning/self-borrowing/aliasing/replacement handshake, allocation failure injection for init/restore/add/delete/clear, zero-allocation undo/redo, and a `4,000`-step randomized differential run against a snapshot-stack reference.
- Minor non-blocking gaps in two directed tests are noted in **Low #2–#3** below.

---

## Actionable findings

### High (blocking)

None.

### Medium (blocking)

None.

### Low (non-blocking)

1. **Non-frozen constant `ID_MAX` is exported (`odin/drawing/drawing.odin:32`)**
   - **Detail:** `ID_MAX :: max(u64)` is declared without `@(private)`, so it leaks into the package's public namespace outside the frozen API in `design.md:26-86` (all other internal declarations in `drawing.odin` are marked `@(private)`).
   - **Action:** Mark `ID_MAX` as `@(private)` in `odin/drawing/drawing.odin:32`.

2. **Zero-allocation Case 3 in `fail_every_allocation_in_delete_and_clear` and unchecked history paths in `fail_each` (`odin/drawing/drawing_test.odin:1110-1138, 1151-1196`)**
   - **Detail:**
     - In `fail_every_allocation_in_delete_and_clear` Case 3 (`drawing_test.odin:1182-1195`), the setup runs `fill_to_capacity` (4 adds, `edits` cap 4) followed by `clear` (grows `edits` to cap 8, `cursor = 5`), `undo`, `delete_shape(1)`, `undo`, leaving `cursor = 4 < len(s.edits) = 8`. Consequently the target `clear(c)` performs **0 allocations** (`stage_edits` returns early), so `fail_each` exits on `n = 1` with zero failures injected. (Every actual allocation site in `drawing.odin` is already covered by Cases 1–2 and `fail_every_allocation_in_{init,restore,add}`, because `delete_shape` and `clear` cannot allocate when `cursor < edit_count <= len(s.edits)`.)
     - `fail_each` (`drawing_test.odin:1110-1138`) checks `finished` (reaching a passing run) without asserting that at least one failure ordinal fired (`n > 1`), and checks `snap_equal` (current shapes, pointers, counters, selection) without walking `undo`/`redo` on the post-failure document to verify both history paths (`design.md:263`).
     - `fail_every_allocation_in_add` Case 2 (`drawing_test.odin:1158-1169`) exercises `clone_kind` failure on a branching edit (`redo_n = 2`), but does not test a branching `add_shape` that also triggers `stage_items` growth (e.g., `canvas_restore` with 2 shapes → `delete_shape` → `undo` → `add_shape`, where `count == len(s.items) == 2` and `redo_n == 1`).
   - **Action:** Assert `injected > 0` inside `fail_each`, add a post-failure undo/redo walk verifying both history paths stay intact, replace Case 3 with a growth-forcing branching `add_shape` case (e.g., restored capacity-full list with pending redo), and keep an explicit `always_fail` test confirming branching `delete_shape`/`clear` succeed with zero allocations.

3. **Directed empty-`clear` tests run only when `redo` and `selected_id` are already empty (`odin/drawing/drawing.qnt:705-708`, `odin/drawing/drawing_test.odin:573-580`)**
   - **Detail:** `design.md:155, 259` calls out empty `clear` preserving pending redo and stale selection. In both `history_run` (`drawing.qnt:707`) and `history_semantics` (`drawing_test.odin:578`), the empty `clear` runs immediately after a nonempty `clear` (so `redo` is already empty and `selected_id` is already absent). Behavior is confirmed in code (`drawing.odin:857-859`), in the `4,000`-step randomized test, and across `285` no-op clears in the `100×60` Quint replay, so this is a directed-test polish gap only.
   - **Action:** In `history_run` and `history_semantics`, also call `clear` after unwinding to an empty list with `redo_count > 0` and a stale `selected_id` set, asserting `(false, .None)` with redo and selection preserved.

4. **Stale "not run" status, test count, and replay `-vet` command in docs (`odin/drawing/implementation.md:8-15, 132-164`, `odin/drawing/tests.md:6-23, 35`, `odin/drawing/design.md:280, 282`)**
   - **Detail:**
     - `implementation.md` and `tests.md` still state that no check has been compiled or executed, and `tests.md:35` reports `28` tests in `drawing_test.odin` (actual count is `29`).
     - `design.md:280, 282` and `implementation.md:159, 161` list `odin build odin/drawing/replay ... -vet` without `-vet-packages:main,drawing`, which fails on 4 pre-existing diagnostics in `vendor/raven/quint-odin` (`mise.toml:512-513` and `tests.md:66, 68` already scope `-vet-packages:main`).
   - **Action:** Refresh verification status/counts in `implementation.md` and `tests.md` and use `-vet -vet-packages:main,drawing` in the replay build commands.

5. **Theoretical premature `.Overflow` in `grown_cap` (`odin/drawing/drawing.odin:429-439`)**
   - **Detail:** `grown_cap` doubles `cur` and checks `newcap > max(int) / size`, which would report `.Overflow` if `cur + 1 <= max(int) / size < cur * 2` (unreachable on 64-bit hardware with `size_of(Shape)` / `size_of(Edit)`).
   - **Action:** Optionally compute `max_elems := max(int) / size`, reject `cur >= max_elems` with `.Overflow`, and clamp `newcap = min(max(4, cur * 2), max_elems)` (guarded against `cur > max(int) / 2`).

6. **Minor Lean proof & Quint model coverage polish (`odin/drawing/proofs/Canvas.lean:332, 534-540`, `odin/drawing/drawing.qnt:350-356, 434-447`)**
   - **Detail:**
     - In `Canvas.lean`, `Reachable` (`534-540`) starts only from `IdDoc.init` without a `restore` constructor (though `IdDoc.{add,del,clr,undo,redo}_inv` already hold for any `d` satisfying `d.Inv`), and `Distinct` (`332`) is not explicitly linked by a lemma to `List.Nodup` used in baseline `CanvasDoc.UniqueIds` (`177-178`).
     - In `drawing.qnt`, `step` omits `restore_a` and guards `add_any` with `next_id < 8`, so `inv_restore` and the `next_id == M` exhaustion branch of `inv_add` are checked via `restore_run` + replay rather than `quint run --invariant=safe`.
   - **Action:** Optionally add a `Reachable.restore` constructor and `Distinct_iff_Nodup` bridge lemma in `Canvas.lean`, and optionally add a bounded `restore_any` or exhaustion seed in `drawing.qnt`.

7. **Baseline `lean_oracle.rs::canvas` (240 cases) not ported (`odin/drawing/drawing_test.odin`)**
   - **Detail:** `.raven/emaki-baseline/crates/emaki-core/tests/lean_oracle.rs:334-386` tests 240 xorshift64 cases against `proofs/Main.lean::runCanvas`. This was not listed in `design.md`'s scope or acceptance matrix, and `tests/drawing_oracle` already covers `40,000` history steps and `343` bit-exact camera projections against Rust.
   - **Action:** Optional: add a small native test reproducing the 240 `runCanvas` rows if full baseline test-suite parity is desired.
