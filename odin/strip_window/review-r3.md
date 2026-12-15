# Carousel Window Host Review — Round 3 (`odin/strip_window`)

## Verdict: **CHANGES REQUESTED**

Round 2 Finding 1 (**nested trailing blur in `host_focus`**) is **resolved** and verified by 4 new passing tests in `round2_test.odin`, all coordinator fixes in `1e086a3` are preserved intact, and every non-GPU verification check (Lean, Quint, replay, deps, `odin check`, `app` build, and 64/65 `strip_window` tests including 3 of 4 new offscreen Metal GPU matrix tests) compiles and passes cleanly with 0 leaks and 0 bad frees.

Approval is withheld for **one High test-failure blocker** and **one remaining Medium scope item**:

1. **[High — Failing Test Blocker] `offscreen_overview_and_stack_treatment` fails (`stack divider pixels 0 > 0`) in both `-o:none` and `-o:speed` (`gpu_matrix_test.odin:258-264`)**: Immediately after `cmd_consume_right_into_focused()`, `strip_layout` restarts a 180 ms layout transition at `dprog = 0.0`, placing the new stack divider at `y = 600.0` (outside the 600-point viewport) on frame 2. The test asserts `st_div > base_div` on that single restart frame without stepping the transition, causing `odin test odin/strip_window` to fail (64/65 pass, 1/65 fail).
2. **[Medium — Remaining Unwaived Acceptance-Matrix Gaps (`design.md:79-84`)]**: Round 3 closed a substantial portion of the offscreen Metal readback gap (asymmetric rounding, Japanese title reference masks, focus header movement, overview header colors, fractional nonzero-origin clip guards) and added `enqueued_action_runs_on_leave`, but the remaining items acknowledged in `implementation.md:165-169` and `tests.md:190-192` (`Editor_Pane`/`Canvas_Pane` content pixels, external-consumer `_test` package, example pane & `parse_cli` unit tests, divider drag, overview reorder, pinch, extra pan triggers, glide/wheel takeover, `.Busy` text-cache deferral) remain unimplemented and require either implementation or explicit coordinator waiver.

Native GUI smoke (`MTL_DEBUG_LAYER=1 <bin> --smoke`) and `mise run test` remain owned by the coordinator and were not launched during this review.

No source, test, proof, model, `mise.toml`, or sibling package files were modified during this review; only `odin/strip_window/review-r3.md` and foreground verification logs/binaries/traces under `.raven/strip-window-review-r3/` were written.

---

## Independent Verification Evidence

All non-GUI checks were executed in the foreground from the repository root with `MISE_JOBS=2`. Complete stdout/stderr logs live under `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/`. GUI smoke (`--smoke`) was **not** launched per review policy.

Note: During this review window, coordinator hot-fixes were present in the working tree on `gpu_matrix_test.odin:304-305` (replacing untyped float casts to `int`) and `gpu_test.odin:58` (advancing `now := u64(seq - 1) * 16` in `render_offscreen`); the table below reflects the final re-run against the current working tree.

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Package deps (`app`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window/app --require odin/strip_controller --require vendor/gekko/metal` | `0` | **PASS** — required deps present | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/deps-app.log` |
| Package deps (`strip_window`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window --require odin/strip_controller --forbid odin/drawing --forbid odin/drawing_view --forbid odin/editor --forbid vendor/raven` | `0` | **PASS** — headless/library boundary clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/deps-host.log` |
| Package deps (`strip_controller`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller --forbid vendor/gekko` | `0` | **PASS** — controller has zero Gekko dependency | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/deps-ctl.log` |
| Odin check (`strip_window`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window -no-entry-point -vet -vet-packages:emaki_strip_window` | `0` | **PASS** — clean under `-vet` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/check-host.log` |
| Odin check (`-strict-style`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window -no-entry-point -vet -strict-style -vet-packages:emaki_strip_window` | `1` | **EXTERNAL FAIL** — fails only on pre-existing `vendor/gekko/text/line.odin:196:2` brace style; zero diagnostics in `odin/strip_window` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/check-host-strict.log` |
| Odin check (`example`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window/example -no-entry-point -vet -vet-packages:emaki_strip_window_example` | `0` | **PASS** — clean under `-vet` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/check-example.log` |
| Odin build (`app`) | `MISE_JOBS=2 mise exec -- odin build odin/strip_window/app -vet -vet-packages:main,emaki_strip_window,emaki_strip_window_example -o:speed -out:"$d/strip-window"` | `0` | **PASS** — builds cleanly | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/build-app.log` |
| Odin tests (`-o:none`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-none"` | `1` | **FAIL (64/65 passed, 1 failed)** — `offscreen_overview_and_stack_treatment` failed at `gpu_matrix_test.odin:264` (`stack divider pixels 0 > 0`); 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/test-none.log` |
| Odin tests (`-o:speed`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-speed"` | `1` | **FAIL (64/65 passed, 1 failed)** — same failure at `gpu_matrix_test.odin:264` (`stack divider pixels 0 > 0`); 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/test-speed.log` |
| Lean proof & axiom audit | `MISE_JOBS=2 mise exec -- .raven/raven lean prove odin/strip_window/proofs/Window.lean` | `0` | **PASS** — `265 declarations, 156 theorems`, standard axioms only (`propext`, `Classical.choice`, `Quot.sound`), 0 `sorry` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/lean-prove.log` |
| Quint typecheck | `MISE_JOBS=2 mise exec -- .raven/raven quint check odin/strip_window/window.qnt` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/quint-check.log` |
| Quint named runs | `MISE_JOBS=2 mise exec -- quint test odin/strip_window/window.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"` | `0` | **PASS** — 15/15 passing; 15 `.itf.json` traces generated | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/quint-test.log` |
| Quint randomized invariant | `MISE_JOBS=2 mise exec -- quint run odin/strip_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | **PASS** — `[ok] No violation found`, 1,000 samples × 60 steps (`max=61, min=61`) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/quint-run.log` |
| Replay tests | `MISE_JOBS=2 mise exec -- odin test odin/strip_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"` | `0` | **PASS** — 15/15 tests passed in 11ms (21 ITF mutation checks + 6 malformed-row checks), 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/replay-test.log` |
| Replay build | `MISE_JOBS=2 mise exec -- odin build odin/strip_window/replay -vet -vet-packages:main -out:"$d/replay"` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/replay-build.log` |
| Replay named ITF traces | `for f in "$d"/*Test.itf.json; do "$d/replay" "$f"; done` | `0` | **PASS** — 15/15 traces replayed cleanly (`leaks=0 bad_frees=0`) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/replay-named.log` |
| Raven Quint trace replay | `RAVEN_RUNNER=odin/strip_window/replay MISE_JOBS=2 mise exec -- .raven/raven quint test odin/strip_window/window.qnt safe 100 60 12345` | `0` | **PASS** — `[ok] No violation found`, `Replayed 100 traces (window) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r3/raven-quint-test.log` |
| Native GUI `--smoke` & `mise run test` | `MTL_DEBUG_LAYER=1 "$d/strip-window" --smoke`, `mise run test` | N/A | **NOT RUN** — owned by coordinator (no GUI launch in review) | — |

---

## Reassessment of Round 2 Findings (`review-r2.md`)

| # | Severity | Round 2 Finding | Round 3 Status | Evidence & Notes |
| --- | --- | --- | --- | --- |
| 1 | Medium | Trailing nested blur overwritten by earlier latched gain (`host.odin:831-835`) | **RESOLVED** | `host.odin:833` now clears `h.pend_gain = false` when latching `!active` while `h.busy`. Exhaustive case analysis over initial `h.active ∈ {true, false}` and all nested sequences (`F`, `T`, `F->T`, `F->T->F`, `F->T->F->T`, `T->F`, `T->F->T`) confirms intervening blurs from active are preserved and the final requested state always wins without duplicate blurs or repaints. Verified by `nested_trailing_blur_wins_from_active`, `nested_trailing_blur_wins_from_inactive`, and `nested_gain_blur_gain_ends_active` (`round2_test.odin:461-536`), all passing in `-o:none` and `-o:speed`. |
| 2 | Medium | GPU readback matrix and acceptance-matrix test gaps (`gpu_test.odin`, `design.md:79-84`) | **PARTIALLY RESOLVED (1 test failing + remaining unwaived gaps)** | Added `gpu_matrix_test.odin` (4 offscreen Metal readback tests) and `enqueued_action_runs_on_leave` (`round2_test.odin:502-518`). 3 of 4 new GPU tests pass (`offscreen_asymmetric_rounding_and_title_ink`, `offscreen_focus_change_moves_the_focus_header`, `offscreen_fractional_host_clip_guards_outside_pixels`); `offscreen_overview_and_stack_treatment` fails at `gpu_matrix_test.odin:264` (see Finding 1 below). Remaining `design.md:79-84` matrix items are still unimplemented and unwaived (see Finding 2 below). |

### Preservation of Coordinator Fixes (`1e086a3`) and Scope

- Confirmed via `git diff --stat HEAD -- odin/ mise.toml`: only files under `odin/strip_window/` were modified (`host.odin`, `round2_test.odin`, `gpu_test.odin`, `gpu_matrix_test.odin`, `implementation.md`, `tests.md`). Zero edits to `mise.toml` or sibling packages.
- All Round 2 / `1e086a3` fixes (`host_leave` unwind order, `host_destroy` guards, `compose.odin` failure handling, `native.odin` `Class_Installer`, `routing.odin` capture/replay/stale geometry, `lifecycle.odin` atomic overflow checks, `Window.lean`, `window.qnt`, `replay/`) are intact.

---

## Actionable Findings

### 1. [High — Blocker] `offscreen_overview_and_stack_treatment` fails because stack divider is sampled at `dprog = 0.0` (`gpu_matrix_test.odin:258-264`)
- **Source**: `odin/strip_window/gpu_matrix_test.odin:258-281`; `odin/strip_window/gpu_test.odin:57-63`; `odin/strip_layout/frame.odin:256-308, 342-356`.
- **Failure**: Both `-o:none` and `-o:speed` fail with:
  ```
  [gpu_matrix_test.odin:264:offscreen_overview_and_stack_treatment()] stack divider pixels 0 > 0
  ```
- **Root Cause**:
  1. `host_command(&f.host, strip.cmd_consume_right_into_focused(), 5)` stacks pane 1 into column 0 and sets `layout_changed = true`.
  2. On the very next render (`seq = 2`, `now = 16`), `strip_layout/frame.odin:256-291` restarts a 180 ms transition (`restarted = true`, `dprog = 0.0`), so pane 0's interpolated rect is still its pre-stack `from` rect (`y = 24, h = 576`).
  3. `strip_layout/frame.odin:347-355` places the stack divider at `dy = row.display.y + row.display.h = 600.0`, which is completely outside the 600-point viewport (`rect_intersect({0, 600, 320, 4}, {0, 0, 960, 600})` is empty). Zero `DIVIDER_COLOR` pixels are painted on frame 2.
- **Fix**:
  1. Step frames after `cmd_consume_right_into_focused()` until `st_div > base_div` (within a bounded frame budget covering the 180 ms transition, e.g., 20 frames at 16 ms each) so the transition advances past `dprog = 0.0` and moves the 4-point `DIVIDER_COLOR` bar into view.
  2. **Monotone clock safety**: Once frames advance past `now = 20` while settling the stack transition, the subsequent `host_command(&f.host, strip.cmd_toggle_overview(45), ...)` at `gpu_matrix_test.odin:266` **must** pass a timestamp `>= last_render_now` (not hardcoded `20`), or `strip_controller/frame.odin:70` (`clock_ok`) will reject it. Passing an explicit `now: u64` into `render_offscreen` / `fixture_render` (or tracking `f.seq` and `f.now` inside `Gpu_Fixture`) is strongly recommended over the implicit `now := u64(seq - 1) * 16` in `gpu_test.odin:58` (which also underflows if `seq == 0`).

### 2. [Medium] Remaining unwaived `design.md:79-84` acceptance-matrix gaps
- **Source**: `odin/strip_window/design.md:79-84`; `odin/strip_window/implementation.md:165-169`; `odin/strip_window/tests.md:190-192`; `odin/strip_window/gpu_matrix_test.odin:190-191, 312-315`.
- **Issue**: The following acceptance-matrix items remain unimplemented (acknowledged in `implementation.md:165-169`):
  1. **GPU pixel coverage**: `Editor_Pane` editable text pixels and `Canvas_Pane` changed shape pixels (`design.md:83`). Also note two easy tightenings in `gpu_matrix_test.odin`:
     - Line `190-191` compares `ref_b != ref_a` on the reference bitmaps rather than comparing the rendered column header pixels in `img` (e.g., `ink[2] != ink[0]` or pixel-wise inequality between column 0 and column 2 headers).
     - Lines `312-315` check only that `PANE_FILL` is absent outside the clip; checking that all outside pixels equal `BG_COLOR` (within tolerance) would also catch leaked headers, borders, or glyph ink.
  2. **External consumer & example tests**: An external-consumer `_test` package (`design.md:79`, verifying public API usability without package-private access) and unit tests for `example/editor_pane.odin`, `example/canvas_pane.odin`, and `example/app.odin` (`parse_cli`).
  3. **Host interaction & cache deferral tests**: Headless tests for divider drag, overview header drag reorder + suppressed click, pinch exit, Option-Left / custom middle / disabled pan triggers, glide + wheel takeover, and `.Busy` text-cache deferral through `host_begin_attempt`.
- **Fix**: Either implement the remaining items or obtain explicit coordinator sign-off/waiver before merge once Finding 1 is fixed and coordinator GUI `--smoke` + `mise run test` pass.

---

## Non-Blocking Observations (Low)

1. **`render_offscreen` implicit clock (`gpu_test.odin:58`)**: `now := u64(seq - 1) * 16` underflows `u32` if `seq == 0` and implicitly ties frame timestamps to `seq`, making tests brittle whenever commands use literal timestamps between renders. Prefer an explicit `now: u64` argument.
2. **Minor test hygiene (`gpu_matrix_test.odin`, `round2_test.odin`)**:
   - `gpu_matrix_test.odin:214-217, 239` declare unused `x1` and `plain` silenced with `_ = x1` / `_ = plain`; line `231` counts focus color across `0..img.w` instead of specifically column 1 (`third..2*third`).
   - `round2_test.odin:521, 539` omit the space in `::proc`; `nested_gain_blur_gain_ends_active` (`round2_test.odin:521-536`) starts from active and exercises `blur -> gain -> blur -> gain` (strong coverage, slightly misnamed).
3. **Carried-over Round 2 Low observations**: `slot_retire` running outside `h.busy` during live `host_complete`/`host_reconcile` (`compose.odin:207, 231`); replay lifecycle direct `lc_*` calls (`replay/main.odin:568-602`); `smoke_check` `.Blur` window sensitivity (`example/smoke.odin:257-261`); missing `@(private)` on internal host helpers; per-pane `paths.Painter` initialization in `example/canvas_pane.odin`; unused `example/` helpers; external `vendor/gekko/text/line.odin:196:2` `-strict-style` error.

---

## Commands for Next Verification / Coordinator Handoff

From the repository root with `MISE_JOBS=2`:

```sh
d=$(mktemp -d "$PWD/.raven/strip-window-r4.XXXXXXXX")
deps=.agents/skills/odin-package-design/scripts/deps.py
MISE_JOBS=2 mise exec -- python "$deps" odin/strip_window/app --require odin/strip_controller --require vendor/gekko/metal
MISE_JOBS=2 mise exec -- python "$deps" odin/strip_window --require odin/strip_controller --forbid odin/drawing --forbid odin/drawing_view --forbid odin/editor --forbid vendor/raven
MISE_JOBS=2 mise exec -- python "$deps" odin/strip_controller --forbid vendor/gekko
MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-none"
MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-speed"
MISE_JOBS=2 mise exec -- .raven/raven lean prove odin/strip_window/proofs/Window.lean
MISE_JOBS=2 mise exec -- .raven/raven quint check odin/strip_window/window.qnt
MISE_JOBS=2 mise exec -- quint test odin/strip_window/window.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
MISE_JOBS=2 mise exec -- quint run odin/strip_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
MISE_JOBS=2 mise exec -- odin test odin/strip_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
MISE_JOBS=2 mise exec -- odin build odin/strip_window/replay -vet -vet-packages:main -out:"$d/replay"
for f in "$d"/*Test.itf.json; do test -s "$f" && "$d/replay" "$f"; done
RAVEN_RUNNER=odin/strip_window/replay MISE_JOBS=2 mise exec -- .raven/raven quint test odin/strip_window/window.qnt safe 100 60 12345
MISE_JOBS=2 mise exec -- odin build odin/strip_window/app -vet -vet-packages:main,emaki_strip_window,emaki_strip_window_example -o:speed -out:"$d/strip-window"
# Coordinator on graphical Mac:
MTL_DEBUG_LAYER=1 "$d/strip-window" --smoke
mise run test
```
