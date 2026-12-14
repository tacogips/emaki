# Review: `odin/drawing_input` (Drawing Canvas Interaction Controller)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/draw_canvas.rs` (read via `git show`), reviewed against `odin/drawing/drawing.odin`
- **Targets reviewed:** `odin/drawing_input/design.md`, `odin/drawing_input/input.odin`, `odin/drawing_input/input_test.odin`, `odin/drawing_input/differential_test.odin`, `odin/drawing_input/proofs/Input.lean`, `odin/drawing_input/input.qnt`, `odin/drawing_input/replay/main.odin`, `odin/drawing_input/implementation.md`, `odin/drawing_input/tests.md`; cross-checked against `tests/drawing_input_oracle/{check.py,reference.rs}` and `tests/regression/drawing-pen.itf.json`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `Lean 4.36.0`, `quint 0.35.0` (macOS 64-bit)
- **Verdict:** **REQUEST CHANGES** — Production `odin/drawing_input/input.odin` has **zero** functional, invariant, numeric, or memory-ownership defects, and every automated verification gate passes when executed independently in the foreground (`odin check -vet`, `37/37` Odin tests across `-debug -vet`, `-o:speed -vet`, and `-disable-assert` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and zero leaks/bad frees; `864/864` compiled-Rust differential gestures in both `-o:none` and `-o:speed`; Lean proof & axiom audit; Quint check + `8/8` directed `*_run` witnesses + `drawing-pen.itf.json` regression + `100×60` random replay with `leaks=0 bad_frees=0`). However, **two concrete Medium (blocking) verification defects** remain before approval:
  1. In `input.qnt`, the random `step` distribution leaves the entire `100×60` (`6,100`-state) randomized Quint model-check and Odin replay **100% vacuous** on left captures (`0`), shape additions (`0`), `Changed` events (`0`), active previews (`0`), selection hits (`0`), simultaneous captures (`0`), and non-empty undo/redo traversal (`0`), so `inv_add`, active `inv_preview`, active-left `inv_capture`, non-empty `inv_history`/`inv_ids`, left-capture `inv_tokens`, and `replay/main.odin`'s random `walk_stacks` comparisons are never exercised once in random traces.
  2. In `proofs/Input.lean`, `LeftOk` is assumed as an unproved precondition of `readonly_frozen` without proving `leftOk_step`, and three explicit obligations from `design.md:275-280` are missing: general counter monotonicity across `step`, navigation history identity (`downM`/`moveM`/`upM`/`setBounds` preserving `shapes`/`undo`/`redo`/`next` when `editable = true`), and `redo_empty`.

Six non-blocking Low follow-up items are also recorded below.

---

## Independent verification results

Although `implementation.md` and `tests.md` recorded the package as uncompiled/unrun because earlier turns' shells refused tool invocations, every gate was executed directly in the foreground from the repository root during this review with complete logs retained under `.raven/drawing-input-review/`. No code, `mise.toml`, `odin/drawing`, or files outside `odin/drawing_input/review.md` (plus generated logs/binaries/traces under `.raven`) were modified.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`drawing_input`, `-vet`) | `odin check odin/drawing_input -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/drawing-input-review/odin-check-vet.log`) |
| Odin tests (`-debug -vet`, strict mem) | `odin test odin/drawing_input -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-debug` | `0` | **37/37 passed** (`32` in `input_test.odin` + `5` in `differential_test.odin`) in 35.576ms, 0 leaks, 0 bad frees (`.raven/drawing-input-review/odin-test-debug.log`) |
| Odin tests (`-o:speed -vet`, strict mem) | `odin test odin/drawing_input -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-speed` | `0` | **37/37 passed** in 3.263ms, 0 leaks, 0 bad frees (`.raven/drawing-input-review/odin-test-speed.log`) |
| Odin tests (`-disable-assert`, strict mem) | `odin test odin/drawing_input -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-noassert` | `0` | **37/37 passed** in 9.775ms, 0 leaks, 0 bad frees (`.raven/drawing-input-review/odin-test-noassert.log`) |
| Coordinator Rust differential parity | `mise exec -- python3 -B tests/drawing_input_oracle/check.py` | `0` | Matched `864/864` Rust gestures (all 6 tools, read-only, cancellation, duplicate releases, selection) in both `-o:none` and `-o:speed` (`.raven/drawing-input-review/oracle-check.log`) |
| Lean proofs & axiom audit | `.raven/raven lean prove odin/drawing_input/proofs/Input.lean` | `0` | `axiom audit ok: odin/drawing_input/proofs/Input.lean (350 declarations, 164 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/drawing-input-review/lean.log`) |
| Quint typecheck | `.raven/raven quint check odin/drawing_input/input.qnt` | `0` | Clean (`.raven/drawing-input-review/quint-check.log`) |
| Quint invariant simulation (default Rust backend) | `quint run odin/drawing_input/input.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` | `1` | **Fails** with `[QNT516] Rust evaluator exited with code 1: Error: recursion limit exceeded` — see **Low #1** (`.raven/drawing-input-review/quint-run-500.log`) |
| Quint invariant simulation (`--backend=typescript`) | `quint run odin/drawing_input/input.qnt --invariant=safe --backend=typescript --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across `500×60` traces (`max=61, min=61, average=61.00`) (`.raven/drawing-input-review/quint-run-500-ts.log`) |
| Quint directed witnesses | `quint test odin/drawing_input/input.qnt --match '_run$' --backend typescript --seed=12345 --out-itf ".raven/drawing-input-review/traces/{test}.itf.json"` | `0` | **8/8 passing** (`corners_run`, `pen_run`, `tools_run`, `history_run`, `readonly_run`, `camera_run`, `toolbar_run`, `capture_run`) in 114ms (`.raven/drawing-input-review/quint-runs.log`) |
| Replay build (debug, `-vet-packages:main`) | `odin build odin/drawing_input/replay -debug -vet -vet-packages:main -out:.raven/drawing-input-replay-debug` | `0` | Clean build (`.raven/drawing-input-review/replay-build-debug.log`) |
| Replay build (speed, `-vet-packages:main`) | `odin build odin/drawing_input/replay -o:speed -vet -vet-packages:main -out:.raven/drawing-input-replay-speed` | `0` | Clean build (`.raven/drawing-input-review/replay-build-speed.log`) |
| Replay build (scoped `-vet-packages:main,drawing_input,drawing`) | `odin build odin/drawing_input/replay -debug -vet -vet-packages:main,drawing_input,drawing -out:.raven/drawing-input-replay-vet` | `0` | Clean build across `main`, `drawing_input`, and `drawing` (`.raven/drawing-input-review/replay-build-vet-all.log`) |
| Directed witness ITF replay (debug & speed) | `.raven/drawing-input-replay-{debug,speed} .raven/drawing-input-review/traces/*_run.itf.json` | `0` | `Replayed 8 traces (drawing_input) leaks=0 bad_frees=0` in both modes (`.raven/drawing-input-review/replay-runs-{debug,speed}.log`) |
| Checked-in regression ITF replay (debug & speed) | `.raven/drawing-input-replay-{debug,speed} tests/regression/drawing-pen.itf.json` | `0` | `Replayed 1 traces (drawing_input) leaks=0 bad_frees=0` in both modes (`.raven/drawing-input-review/replay-regression-{debug,speed}.log`) |
| Quint random replay (`safe`) | `RAVEN_RUNNER=odin/drawing_input/replay .raven/raven quint test odin/drawing_input/input.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (drawing_input) leaks=0 bad_frees=0` across `6,100` states (`.raven/traces.0743494788`, `.raven/drawing-input-review/raven-quint-test.log`), **but 0 left captures / 0 adds / 0 previews / 0 undo-redo moves occurred** — see **Medium #1** (`.raven/drawing-input-review/trace-stats.log`) |

---

## Independent audit summary

### 1. Frozen Odin surface & functional parity (`input.odin` vs `draw_canvas.rs`, `drawing.odin`, `design.md`)
- **Public surface & imports:** Every frozen type (`Bounds`, `Set_Bounds`, `Set_Editable`, `Set_Tool`, `Swatch`, `Set_Color`, `Action`, `Toolbar`, `Button`, `Down`, `Move`, `Up`, `Cancel`, `Focus_Lost`, `Command`, `Event`, `Events`, `Result`, `Preview`, `State`, `Controller`) and all 7 frozen procedures (`init`, `destroy`, `dispatch`, `state`, `world`, `preview`, `gesture_to_shape`) match `design.md:26-85` verbatim. Imports are strictly `base:runtime`, `core:math`, and `../drawing` (zero UI, paint, window, file, or callback code). Five non-frozen constants (`POINT_LIMIT`, `INITIAL_CAPACITY`, `ZOOM_STEP`, `PREVIEW_ALPHA`, `FILL_ALPHA`) are exported without `@(private)` (**Low #2**).
- **Document binding (`init`, `destroy`):** `init` rejects `doc == nil`, uninitialized/destroyed documents via `d.next_shape_id(doc) == 0` (without touching `drawing`'s private `store`), invalid `doc.tool`, nonfinite `active_color`/`stroke_width`/`camera`, and `!(camera.zoom > 0)`, preserving positive zooms outside toolbar limits and keeping `c` zero on error. Live misuse traps via `ensure(c != nil && !c.ready, ...)`. `destroy` frees only `c.buf`, resets `c^ = {}`, and is repeatable on zero.
- **Tool, conversion, style, and preview parity:**
  - `shape_for` / `gesture_to_shape` match Rust `draw_canvas.rs:26-39` exactly across all 6 tools (`Select` → nil, `Pen` → `Freehand` iff `len >= 2`, `Rect`/`Ellipse` → iff `start.x != end.x && start.y != end.y`, `Line`/`Arrow` → always including coincident endpoints). Standalone `gesture_to_shape` validates tool, endpoints, and every path point; internal `preview` reuses already-validated samples in `O(1)` without rescanning.
  - Swatches use runtime `f32(v) / 255` matching Rust `Rgba::from_u8` (`Cyan (136,192,208)`, `Green (163,190,140)`, `Red (191,97,106)`, alpha `255`). `Thin`/`Thick` add `±1` clamped to `[1, 20]`; `Zoom_Out`/`Zoom_In` add `±0.2` via `d.set_zoom` clamped to `[0.2, 4.0]`.
  - `preview` replaces alpha with `0.85` (not multiplied), leaves `fill` absent, and keeps raw world `stroke_width`. Committed `Rect` and `Ellipse` replace alpha with `0.18` for `fill` and pass original `active_color` + drawing's width floor of `1` through `d.add_shape`.
- **Pointer, capture, camera, and notification semantics:**
  - `dispatch` validates `c`, `cmd == nil`, enum tag ranges, present bounds (`size > 0`, finite strictly increasing far edges), and pointer finiteness before routing or emitting `Request_Focus`.
  - `Down{.Left}` emits `Request_Focus` even when read-only, already left-captured, or missing bounds, stopping there; on numeric conversion failure, token overflow, or Pen allocation failure, all effects (including `Request_Focus`) are suppressed. `Select` calls `d.hit_test` directly without issuing a token or acquiring capture.
  - `Down{.Middle}` acquires an independent nonzero token even while read-only or without bounds, silently ignoring duplicates. `Move` gives priority to active `middle` over `left` (matching Rust `draw_canvas.rs:106-114`), stages both pan axes (`dx`, `dy`, `qx`, `qy`, `nx`, `ny`) with finiteness checks before writing either, and appends every Pen move including duplicates.
  - `Up{.Left}` matches only nonzero `c.left` (even during middle pan), falls back to `c.current` only when `!c.bounds.present` (never after a numeric conversion failure), appends a distinct Pen endpoint via `stage_append`, calls `d.add_shape` at most once, clears left even on ordinary degeneracy, and emits `{.Changed, .Redraw}` + `added_id` iff added. `Set_Tool` (different tool), `Toolbar{.Undo/.Redo}`, `Set_Editable{false}`, `Cancel`, and `Focus_Lost` all drop left cleanly without resetting the monotonic `counter`.
  - Independent parity with the pinned Rust handlers is confirmed across `864/864` gestures in `tests/drawing_input_oracle/check.py` (both `-o:none` and `-o:speed`).

### 2. Ownership, allocator safety, OOM atomicity, & amortized complexity (`input.odin`)
- **Single-buffer staging & rollback:** `next_capacity_in` checks `used == max(int)`, doubles from `INITIAL_CAPACITY = 8`, saturates at `POINT_LIMIT = max(int) / size_of(d.Pt)`, and returns `.Overflow` beyond without integer or byte-product overflow.
- `stage_append` writes into unpublished spare capacity `c.buf[c.used]` or allocates a replacement buffer `nb`, copying `c.buf[:c.used]` without mutating `c.buf` or `c.used`.
- On `do_down`, `do_move`, and `do_up`:
  - Token issuance (`issue_token`) and conversion precede `stage_append`.
  - If `stage_append` fails, nothing was mutated.
  - In `do_up`, if `d.add_shape` fails (e.g., `.Out_Of_Memory` or `.Id_Exhausted`), only `staged` is freed; `c.buf`, `c.used`, `c.left`, `c.start`, `c.current`, redo stack, and existing borrows remain byte-for-byte identical, keeping the original token retryable or cancellable with zero allocations.
  - On success, `adopt(c, staged)` frees the previous buffer and retains the grown capacity for reuse while `drop_left` resets `c.used = 0` (`d.add_shape` deep-copies the candidate `Freehand.points` into `doc`'s allocator, so buffer reuse never aliases committed shapes).
- Non-Pen tools never allocate `c.buf`. `100,000` Pen moves with a `preview` query each step complete in `≤ 20` allocations, linear copied bytes, zero leaks, and zero bad frees.

### 3. Lean proof correspondence (`proofs/Input.lean`)
- `proofs/Input.lean` compiles and passes `.raven/raven lean prove` (`350` declarations, `164` theorems, standard axioms `propext`/`Classical.choice`/`Quot.sound` only, zero `sorry`/`admit`).
- Conversion (`convert_*`, `convert_rect_symm`), path helpers (`finish_*`, `addSamples_reverse`, `addSamples_first`, `addSamples_last`), geometric copy bound (`copied_closed`, `copied_linear`), `TokOk` preservation (`tokOk_step`), `stale_upL`/`stale_moveL`, `cancel_clears`/`cancel_keeps_counter`/`cancel_then_fresh_old_stale`, `disable_keeps_middle`, `release_success`/`release_none`, `undo_step`/`redo_step`/`undo_empty`, and `undo_redo_after_release` are clean and match `input.odin`'s control flow.
- However, `LeftOk` is assumed in `readonly_frozen` without proving `leftOk_step`, and general counter monotonicity, navigation history identity, and `redo_empty` are missing (**Medium #2**).

### 4. Quint model & replay (`input.qnt`, `replay/main.odin`)
- `input.qnt` models `shapes`, `undo_s`, and `redo_s` as independent snapshot lists, checks all five invariants in `safe`, and provides all 8 required directed `*_run` witnesses (`corners_run`, `pen_run`, `tools_run`, `history_run`, `readonly_run`, `camera_run`, `toolbar_run`, `capture_run`).
- `replay/main.odin` decodes only `row.inp` via strict exact-field checks, drives production exclusively through the public surface, validates all post-state fields, previews (including `raw_data` borrow equality), world probes, and pre-state witnesses, and verifies exact undo/redo stack snapshots by replaying each prefix on a second binding, detaching before calling `drawing.undo`/`drawing.redo`. Cleanup destroys controller before document on every path (`leaks=0 bad_frees=0` across all 109 replayed traces).
- **Critical verification gap:** In `input.qnt:329-359`, random `step` never reaches a single left capture or shape addition across all `100×60` (`6,100`) states of the official seed `12345` run (**Medium #1**), and default `quint run` (Rust evaluator) crashes with `QNT516: recursion limit exceeded` due to long chained `.then` runs (**Low #1**).

### 5. Native & differential tests (`input_test.odin`, `differential_test.odin`, `tests.md`, `implementation.md`)
- All 9 original Rust regressions from `draw_canvas.rs:425-524` are ported and passing (`input_test.odin:209-353`).
- `input_test.odin` (`32` tests) and `differential_test.odin` (`5` tests) cover capture/permission safety, numeric/overflow/bounds guards, token exhaustion, restored ID exhaustion, init/destroy/rebind, OOM recovery in both controller and drawing, 100k-move linear storage, and an 8-seed × 400-step randomized naive-oracle differential test — all 37/37 passing under `-debug -vet`, `-o:speed -vet`, and `-disable-assert` with strict memory tracking.
- Minor acceptance-matrix directed-test gaps and test-hygiene polish items are listed in **Low #3–#4**, and stale "not run" records in **Low #6**.

---

## Actionable findings

### High (blocking)

None.

### Medium (blocking)

1. **Random `step` in `odin/drawing_input/input.qnt:329-359` is 100% vacuous on left captures, shape creation, previews, selection hits, and undo/redo traversal**
   - **Evidence:** Analyzing the 100 traces (`6,100` states) generated by `RAVEN_RUNNER=odin/drawing_input/replay .raven/raven quint test odin/drawing_input/input.qnt safe 100 60 12345` (`.raven/drawing-input-review/trace-stats.log`):
     - `left_active = 0`, `added = 0`, `changed = 0`, `pv_on = 0`, `both_active = 0`, `undo_moved = 0`, `redo_moved = 0`, `select_hits = 0` (`mid_active = 223`, `focus = 47`, `errs = 647`).
     - All 47 valid left `down` steps happened with `b_on == false`.
   - **Root cause:** `init` starts with `b_on = false`, `rebind` (1/16 of steps) resets `b_on = false` and `counter = 0`, `bounds` sets `b_on = true` with probability `1/16 × 1/2 × 1/2 = 1/64`, and `zoom_in`/`zoom_out` (2/16) immediately make `ptr_ok` false (disabling `down`/`move`/`up` until `rebind`, which clears `b_on`). Consequently `b_on && ptr_ok` holds in only `260/6,100` states (`4.3%`). Even if a left down occurred, `move`/`up` draw `tok` uniformly from `TOKS = {0..6}` and `bad` uniformly from `{false, true}` while cancelling/resetting actions fire on >45% of steps.
   - **Impact:** In the `100×60` random verification and Odin replay run, `inv_add`, active `inv_preview`, active-left `inv_capture`, non-empty `inv_history` and `inv_ids`, left-capture `inv_tokens`, and `replay/main.odin`'s `walk_stacks` stack-content comparison on random traces are all **100% vacuously satisfied**.
   - **Action:** Rebalance `step` in `odin/drawing_input/input.qnt:329-359` so random traces routinely establish bounds, complete left gestures across all tools (including Pen multi-move, Rect/Ellipse, Line/Arrow, Select hits/misses), overlap left and middle captures, and traverse non-empty undo/redo stacks while still exercising stale/zero tokens, absent bounds, invalid inputs, read-only mode, zoom, and `rebind`. For example:
     - Split valid pointer branches (`bad = false`, targeting live `row.ctl.left` / `row.ctl.middle` alongside stale/zero tokens) from a dedicated smaller invalid-input branch (`bad = true`, out-of-range tool/color).
     - Bias `bounds(on = true)` higher when `!row.ctl.b_on` and reduce the relative frequency of `rebind` and zoom drift (or keep `rebind` rare) so `b_on && ptr_ok` holds frequently.
     - Re-run `RAVEN_RUNNER=odin/drawing_input/replay .raven/raven quint test odin/drawing_input/input.qnt safe 100 60 12345` and confirm non-trivial counts for `left_active`, `added`, `pv_on`, `both_active`, `undo_moved`, `redo_moved`, and `select_hits` with `leaks=0 bad_frees=0`.

2. **Missing step invariants and required proof obligations in `odin/drawing_input/proofs/Input.lean`**
   - **Detail:** Compared against `design.md:275-280`:
     - `LeftOk` (`Input.lean:541`) is a hypothesis of `readonly_frozen` (`Input.lean:544`), but preservation of `LeftOk` across `step` (`leftOk_step : LeftOk s → LeftOk (step s c)`) is never proved (so `readonly_frozen` is not closed inductively over reachable states).
     - General counter monotonicity (`counter_mono : s.counter ≤ (step s c).counter`) is not proved across `step` (only `cancel_keeps_counter`, `disable_keeps_middle`, and `issue_fresh` individually).
     - **Navigation history identity** (`design.md:278`) is missing: no theorem proves that pan/layout actions (`downM`, `moveM`, `upM`, `setBounds`) preserve `shapes`, `undo`, `redo`, and `next` regardless of `s.editable` (and zoom is not represented in `Cmd`).
     - Empty-source history identity is proved only for undo (`undo_empty`, `Input.lean:692`), omitting `redo_empty`.
     - The path invariant (`left ≠ 0 → (tool = .pen → path.reverse.head? = some start ∧ path.head? = some cur) ∧ (tool ≠ .pen → path = [])`) is proved only on the standalone `addSamples` helper, not as an invariant of `step`.
   - **Action:** Add and prove `leftOk_step`, `counter_mono`, `redo_empty`, a `navigation_preserves_history` theorem covering `downM`, `moveM`, `upM`, `setBounds` (and an abstract `zoom` constructor if added to `Cmd`), and a `pathOk_step` invariant (or join `TokOk ∧ LeftOk ∧ PathOk` into a single `Inv` proved across `step`), then re-verify with `.raven/raven lean prove odin/drawing_input/proofs/Input.lean`.

### Low (non-blocking)

1. **`quint run` crashes under Quint 0.35.0's default Rust evaluator (`odin/drawing_input/input.qnt:793-838`)**
   - **Detail:** Running `quint run odin/drawing_input/input.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` without `--backend=typescript` exits `1` with `[QNT516] Rust evaluator exited with code 1: Error: recursion limit exceeded` (`.raven/drawing-input-review/quint-run-500.log`). The long chained `.then`/`.expect` runs (notably `toolbar_run` with 19 consecutive `.then(thick)` calls and ~45 chained steps total) nest the JSON AST beyond `serde_json`'s 128-level limit. Passing `--backend=typescript` (used by `.raven/raven quint test` and `mise.toml`) succeeds (`500×60` states, 0 violations).
   - **Action:** Collapse repeated steps in `toolbar_run` (e.g. `reps(19, _ => thick)` or helper `thick5` actions) and keep `_run` chains shallow so `input.qnt` works under both Quint's default Rust evaluator and `--backend=typescript`.

2. **Five non-frozen constants exported in `odin/drawing_input/input.odin:148-153`**
   - **Detail:** `POINT_LIMIT`, `INITIAL_CAPACITY`, `ZOOM_STEP`, `PREVIEW_ALPHA`, and `FILL_ALPHA` are declared without `@(private)`, leaking outside the frozen API in `design.md:26-85`. Nothing outside `package drawing_input` imports them (`input_test.odin` is in the same package, and `replay/main.odin:37-38` defines its own constants).
   - **Action:** Mark those five constants `@(private)` in `odin/drawing_input/input.odin:148-153` and update `implementation.md:64-68`.

3. **Directed acceptance-matrix test gaps (`odin/drawing_input/input_test.odin`, `odin/drawing_input/input.qnt`)**
   - **Detail:** Four specific cases listed in `design.md:332, 336, 337, 339` lack direct tests inside `odin/drawing_input` (production logic handles all four cleanly):
     - `design.md:332`: Restoring overlapping shapes including top ID `0`, `Text`, an empty `Freehand` path, and an `Ellipse` corner, then hitting/selecting them via `Down{.Left}` under `Select`.
     - `design.md:336`: Initializing a document with a non-opaque `active_color` (e.g., alpha `0.5`) and verifying `preview` replaces alpha with `0.85`, committed `Rect`/`Ellipse` fill replaces alpha with `0.18`, and committed `stroke` retains the original `0.5` alpha.
     - `design.md:337`: Acquiring `Middle` down *before* `Left` down, then resuming `Left` drawing moves after `Middle` up.
     - `design.md:339`: Issuing `Cancel` after an allocation failure while `always_fail = true` (allocations disabled).
   - **Action:** Add focused tests in `input_test.odin` (and add the `Middle`-before-`Left` + resume sequence to `capture_run` in `input.qnt`).

4. **Test assertion and coverage polish (`odin/drawing_input/differential_test.odin`, `odin/drawing_input/input_test.odin`)**
   - **Detail:**
     - In `allocation_sweep_over_whole_pen_gesture` (`differential_test.odin:388-446`), `failed` and `tok_idx` are discarded (`_ = failed`, `_ = tok_idx`). Because the setup's `drag(A, B)` pre-warms `c.buf` (cap 8), `doc.store.items` (cap 4), and `doc.store.edits` (cap 4), only `n = 1, 2, 3` inject failures (`buf` 8→16, `buf` 16→32, `clone_slice`), while `n = 4..40` execute with zero failures and never exercise `drawing.stage_items` or `drawing.stage_edits` growth over a redo branch.
     - `o_push_pen` (`differential_test.odin:73-78`) silently truncates beyond `OMAX_PTS = 40` rather than guarding or failing loudly if a future seed generates a >40-point Pen stroke.
     - Several tests in `input_test.odin` (`339, 712, 716, 808, 812, 818, 829, 838, 844`) mutate `r.doc.camera` or `r.doc.stroke_width` directly while `r.c` is bound instead of rebinding (`design.md:102`).
   - **Action:** Assert `failures >= 3` (and set up a capacity-full `items` list via `canvas_restore` + undo so `Up` also exercises `stage_items` growth over a redo branch), remove unused `tok_idx`, guard `o.npts < OMAX_PTS` in `o_push_pen`, and optionally rebind after direct doc edits in `input_test.odin`.

5. **Minor invariant & replay assertion tightening (`odin/drawing_input/input.qnt:427`, `odin/drawing_input/replay/main.odin:878, 933`)**
   - **Detail:**
     - `inv_events` (`input.qnt:427`) permits `row.out.err != "none" or not(row.pre_ctl.editable)` on undo/redo even though `row.ctl.left == 0` always holds on undo/redo (already noted in `implementation.md:154-155`).
     - `replay/main.odin:878, 933` verifies `st.bounds.present == false` and `pv_ok == false` without checking zero payloads (`st.bounds.value == {}`, `pv == {}`), and checks `d.hit_test` only via `Select` `Down` rather than a separate per-step hit probe (`design.md:312`).
   - **Action:** Tighten `input.qnt:427` to `(row.inp.op == "undo" or row.inp.op == "redo") implies row.ctl.left == 0`, and check zero payloads for absent `bounds` and failed `preview` in `replay/main.odin`.

6. **Stale "nothing compiled or run" status in `odin/drawing_input/implementation.md` and `odin/drawing_input/tests.md`**
   - **Detail:** `implementation.md:9-16` and `tests.md:5-14, 46-47` still state that nothing has been compiled, proved, model-checked, or run and predict first-run compile errors, whereas all checks compile cleanly and pass.
   - **Action:** Update `implementation.md` and `tests.md` with the actual passing verification results after addressing Medium #1 and #2.

---

## Round 2 Review (Neon)

- **Verdict:** **APPROVE** — Both Round 1 blocking findings (**Medium #1** and **Medium #2**) and all core non-blocking items (**Low #1–#5**) have been resolved and independently verified in the foreground with complete logs retained under `.raven/drawing-input-review-r2/`. Production code (`input.odin`), coordinator changes (freehand endpoint handling, `input.qnt` select-hit bias and `ed0`, `tests/drawing_input_oracle/{check.py,replay.py}`, `tests/regression/drawing-pen.itf.json`), and all 8 original `*_run` witnesses are preserved intact. Zero files outside `odin/drawing_input/review.md` (and generated logs/binaries/traces under `.raven`) were modified during this review.

### Blocker & finding resolution audit

| Round 1 item | Status | Round 2 verification evidence |
| --- | --- | --- |
| **Medium #1** (Blocking): Vacuous random `step` in `input.qnt` | **Resolved** | `input.qnt:334-415` rebalances `step` with weighted branches targeting live `left`/`middle` tokens, `bounds`, `editable`, and exact zoom lattice while preserving coordinator's select-hit bias (`goal`/`hasGoal`/`click`) and `ed0 = Set(true, false)`, plus stale/zero tokens, invalid inputs, free zoom, and `rebind`. Under seed `12345` (`100×60` = `6,100` states), `coverage.py` reports non-zero counts on every required lifecycle event (`left_captures=108`, `left_active=276`, `middle_captures=135`, `mid_active=830`, `both_active=57`, `preview_on=108` including `preview_kind_0=30` Pen, `preview_kind_1=5` Rect, `preview_kind_3=36` Line, `preview_kind_4=37` Arrow; `added=18` including `added_tool_1=9` Pen, `added_tool_2=1` Rect, `added_tool_4=4` Line, `added_tool_5=4` Arrow; `changed=45`, `undo_moved=17`, `undo_stack_nonempty=390`, `redo_moved=10`, `redo_stack_nonempty=132`, `select_hits=10`, `select_misses=20`, `cancel_dropped_left=13`, `read_only_states=1122`, `errors=327`, `stale_or_ignored_pointer=1413`). All 100 random traces replay cleanly in Odin with `leaks=0 bad_frees=0`, coordinator's `tests/drawing_input_oracle/replay.py` exits `0` with identical deterministic counts, and all 8 `never_*` witnesses (`never_left`, `never_both`, `never_preview`, `never_added`, `never_changed`, `never_undo`, `never_redo`, `never_select`) exit `1` with genuine `Invariant violated` counterexamples. |
| **Medium #2** (Blocking): Missing step invariants & proof obligations in `proofs/Input.lean` | **Resolved** | `proofs/Input.lean` adds and proves `redo_empty` (`L781`), `counter_mono` (`L897`) & `reach_counter_mono` (`L1270`), `Navigation` & `navigation_preserves_history` (`L922-968` for `setBounds`/`downM`/`moveM`/`upM`), `leftOk_step` (`L1063`), `PathOk` & `pathOk_step` (`L1082-1238`), joint `Inv := TokOk ∧ LeftOk ∧ PathOk` & `inv_step` (`L1242-1245`), inductive `Reach` & `reach_inv` (`L1249-1261`), and `readonly_reachable` (`L1264-1267`, closing read-only safety over all reachable states without assuming `LeftOk`). `.raven/raven lean prove` exits `0` (`412 declarations, 210 theorems`, standard axioms `propext`/`Classical.choice`/`Quot.sound` only, zero `sorry`/`admit`). |
| **Low #1**: Default Rust Quint evaluator `QNT516` recursion crash | **Resolved** | `toolbar_run` (`input.qnt:907`) replaces 19 chained `.then(thick)` with `.then(reps(19, _ => thick))` (confirmed 46 states, 21 `thick` ops, width clamping `[10, 200]`). Default Rust evaluator `quint run --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` exits `0` (`[ok] No violation found`, 26 traces/s, `max=61, min=61, average=61.00`). |
| **Low #2**: Five non-frozen constants exported in `input.odin` | **Resolved** | `POINT_LIMIT`, `INITIAL_CAPACITY`, `ZOOM_STEP`, `PREVIEW_ALPHA`, `FILL_ALPHA` marked `@(private)` (`input.odin:150-160`). Public exports of `input.odin` are now strictly the 21 frozen types and 7 frozen procedures from `design.md`. |
| **Low #3**: Acceptance-matrix directed tests (`input_test.odin`, `input.qnt`) | **Resolved** | Four new tests added to `input_test.odin:1132-1274` (`select_hits_restored_zero_id_text_empty_path_and_ellipse_corner`, `nonopaque_style_preview_fill_and_stroke_alpha`, `middle_before_left_then_left_resumes_after_middle_release`, `cancel_after_allocation_failure_with_allocations_disabled`; total `41/41` passing) and `order_run` added to `input.qnt:966-984` (total `9/9` `*_run` witnesses passing and replaying cleanly with `leaks=0 bad_frees=0`). |
| **Low #4**: Test assertion & coverage polish (`differential_test.odin`) | **Resolved (core)** | `allocation_sweep_over_whole_pen_gesture` asserts `failing_runs >= 3` and removes unused discards; `o_push_pen` guards `o.npts < OMAX_PTS` with `ensure`. (Documented minor note: store-list growth in `stage_items`/`stage_edits` remains covered by `odin/drawing`'s tests.) |
| **Low #5**: Minor invariant & replay tightening (`input.qnt`, `replay/main.odin`) | **Resolved** | `inv_events` (`input.qnt:483`) requires `row.ctl.left == 0` on undo/redo; `replay/main.odin:878-882, 938-943` checks `bounds_zero_payload` and `preview_zero_payload` when absent/inactive. |
| **Low #6**: Stale "not run" records in `implementation.md` / `tests.md` | **Non-blocking note** | Both files honestly record that Round 2 edits were not executed in the implement/test turns due to shell approval refusal and claim no unmeasured numbers. They may optionally be refreshed with the verified Round 2 figures below. |

### Independent Round 2 verification results

All commands were executed directly in the foreground from the repository root and ran to terminal exit with complete logs retained under `.raven/drawing-input-review-r2/`.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`drawing_input`, `-vet`) | `odin check odin/drawing_input -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/drawing-input-review-r2/odin-check-vet.log`) |
| Odin tests (`-debug -vet`, strict mem) | `odin test odin/drawing_input -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-r2-debug` | `0` | **41/41 passed** (`36` in `input_test.odin` + `5` in `differential_test.odin`) in 27.754ms, 0 leaks, 0 bad frees (`.raven/drawing-input-review-r2/odin-test-debug.log`) |
| Odin tests (`-o:speed -vet`, strict mem) | `odin test odin/drawing_input -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-r2-speed` | `0` | **41/41 passed** in 3.193ms, 0 leaks, 0 bad frees (`.raven/drawing-input-review-r2/odin-test-speed.log`) |
| Odin tests (`-disable-assert`, strict mem) | `odin test odin/drawing_input -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-r2-noassert` | `0` | **41/41 passed** in 16.406ms, 0 leaks, 0 bad frees (`.raven/drawing-input-review-r2/odin-test-noassert.log`) |
| Coordinator Rust differential parity | `mise exec -- python3 -B tests/drawing_input_oracle/check.py` | `0` | Matched `864/864` compiled Rust gestures in both `-o:none` and `-o:speed` (`.raven/drawing-input-review-r2/oracle-check.log`) |
| Lean proofs & axiom audit | `.raven/raven lean prove odin/drawing_input/proofs/Input.lean` | `0` | `axiom audit ok: odin/drawing_input/proofs/Input.lean (412 declarations, 210 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/drawing-input-review-r2/lean.log`) |
| Quint typecheck | `.raven/raven quint check odin/drawing_input/input.qnt` | `0` | Clean (`.raven/drawing-input-review-r2/quint-check.log`) |
| Quint simulation (default Rust backend) | `quint run odin/drawing_input/input.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across `500×60` traces (`max=61, min=61, average=61.00`, 26 traces/s, no `QNT516`) (`.raven/drawing-input-review-r2/quint-run-500-rust.log`) |
| Quint simulation (`--backend=typescript`) | `quint run odin/drawing_input/input.qnt --invariant=safe --backend=typescript --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across `500×60` traces (`max=61, min=61, average=61.00`) (`.raven/drawing-input-review-r2/quint-run-500-ts.log`) |
| Quint directed witnesses | `quint test odin/drawing_input/input.qnt --match '_run$' --backend typescript --seed=12345 --out-itf ".raven/drawing-input-review-r2/traces/{test}.itf.json"` | `0` | **9/9 passing** (all 8 original `*_run` + `order_run`) in 872ms (`.raven/drawing-input-review-r2/quint-runs.log`) |
| Replay builds & full vet | `odin build odin/drawing_input/replay {-debug,-o:speed} -vet -vet-packages:main` & `-vet-packages:main,drawing_input,drawing` | `0` | All clean builds + `odin check` clean (`.raven/drawing-input-review-r2/replay-build-{debug,speed,vet-all}.log`, `replay-check-vet-all.log`) |
| Directed witness ITF replay (debug & speed) | `.raven/drawing-input-r2-replay-{debug,speed} .raven/drawing-input-review-r2/traces/*_run.itf.json` | `0` | `Replayed 9 traces (drawing_input) leaks=0 bad_frees=0` in both modes (`.raven/drawing-input-review-r2/replay-runs-{debug,speed}.log`) |
| Regression ITF replay (debug & speed) | `.raven/drawing-input-r2-replay-{debug,speed} tests/regression/drawing-pen.itf.json` | `0` | `Replayed 1 traces (drawing_input) leaks=0 bad_frees=0` in both modes (`.raven/drawing-input-review-r2/replay-regression-{debug,speed}.log`) |
| Quint random replay (`safe`, seed `12345`) | `RAVEN_RUNNER=odin/drawing_input/replay .raven/raven quint test odin/drawing_input/input.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (drawing_input) leaks=0 bad_frees=0` (`.raven/traces.3329881632`, `.raven/drawing-input-review-r2/raven-quint-test.log`) |
| Measured random trace coverage | `python3 -I odin/drawing_input/coverage.py .raven/traces.3329881632` | `0` | `all required counts are nonzero` (`6,100` states; `left_captures=108`, `added=18`, `preview_on=108`, `preview_kind_0=30`, `preview_kind_1=5`, `both_active=57`, `undo_moved=17`, `redo_moved=10`, `select_hits=10`, `cancel_dropped_left=13`) (`.raven/drawing-input-review-r2/coverage.log`, `trace-audit.log`) |
| Coordinator replay + coverage check | `mise exec -- python3 -B tests/drawing_input_oracle/replay.py` | `0` | `Replayed 100 traces (drawing_input) leaks=0 bad_frees=0` + `all required counts are nonzero` (`.raven/drawing-input-review-r2/oracle-replay.log`) |
| Eight reachability witnesses (`never_*`) | `quint run odin/drawing_input/input.qnt --invariant=$w --max-samples=100 --max-steps=60 --seed=12345 --backend=typescript` for all 8 `w` | `1` (each) | **8/8 violated** (`[violation] Found an issue` for `never_left`, `never_both`, `never_preview`, `never_added`, `never_changed`, `never_undo`, `never_redo`, `never_select`) (`.raven/drawing-input-review-r2/witnesses-summary.log`, `witness-never_*.log`) |

### Residual non-blocking observations (informational only)

- In the `100×60` seed-`12345` random sample, `Pen`, `Rect`, `Line`, and `Arrow` previews and shape additions are all reached (`preview_kind_0=30`, `preview_kind_1=5`, `preview_kind_3=36`, `preview_kind_4=37`; `added_tool_1=9`, `added_tool_2=1`, `added_tool_4=4`, `added_tool_5=4`), while `Ellipse` (`tool=3`) happened to hit `0` in that specific 100-trace slice (Ellipse shares Rect's corner-eligibility logic and is directly covered by `corners_run`, `input_test.odin`, `differential_test.odin`, and the 864-gesture Rust oracle).
- `implementation.md` and `tests.md` still carry the "Round 2 edits are unverified" note from the shell-restricted turns; they can optionally be updated with the verified Round 2 results above. Neither blocks approval.
