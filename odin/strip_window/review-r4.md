# Carousel Window Host Review — Round 4 (`odin/strip_window`)

## Verdict: **APPROVED** *(pending coordinator native GUI `--smoke` and full `mise run test`)*

Both remaining items from `review-r3.md` are **resolved and independently verified** on the current sources (`efdbd39`, preserving all coordinator fixes in `1e086a3` and `3ed4a1c`):

- **Round 3 Finding 1 (High — `offscreen_overview_and_stack_treatment`)**: Preserved intact from `3ed4a1c` and passing in `-o:none`, `-o:speed`, and `MTL_DEBUG_LAYER=1`.
- **Round 3 Finding 2 (Medium — remaining `design.md:79-84` acceptance-matrix gaps)**: Closed by four new/updated test suites (`interaction_test.odin`, `example/example_test.odin`, `example/gpu_test.odin`, `consumer/consumer_test.odin`, and tightened readback assertions in `gpu_matrix_test.odin`). Every package compiles cleanly under `-vet` and passes **100%** with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (zero leaks, zero bad frees) in both `-o:none` and `-o:speed`, plus `MTL_DEBUG_LAYER=1` offscreen Metal API validation.
- **Proofs, model, replay, and package boundaries**: Unchanged production logic; Lean (`265 declarations, 156 theorems`, standard axioms only), Quint (`15/15` named runs, `1,000 × 60` `safe` samples), Raven replay (`15/15` driver/mutation tests, `15/15` named ITF traces, `100/100` generated traces, `leaks=0 bad_frees=0`), and `deps.py` boundary checks (`app`, `strip_window`, `strip_controller`, `consumer`, `example`) all pass.

Native GUI smoke (`MTL_DEBUG_LAYER=1 <bin> --smoke`) and full repository `mise run test` remain owned by the coordinator and were **not** launched during this review.

No source, test, proof, model, `mise.toml`, or sibling package files were modified during this review; only `odin/strip_window/review-r4.md` and foreground verification logs/binaries/traces under `.raven/strip-window-review-r4/` were written.

---

## Independent Verification Evidence

All non-GUI checks were executed in the foreground from the repository root with `MISE_JOBS=2`. Note that the prior test step could not run shell commands due to session approval limits and left Round 4 tests unverified; every Round 4 check has now been compiled and executed directly below against commit `efdbd39` (whose `odin/strip_window/` tree matches the working tree tested). Complete stdout/stderr logs live under `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/`.

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Package deps (`app`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window/app --require odin/strip_controller --require vendor/gekko/metal` | `0` | **PASS** — required deps present | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/deps-app.log` |
| Package deps (`strip_window`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window --require odin/strip_controller --forbid odin/drawing --forbid odin/drawing_view --forbid odin/editor --forbid vendor/raven` | `0` | **PASS** — headless/library boundary clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/deps-host.log` |
| Package deps (`strip_controller`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_controller --forbid vendor/gekko` | `0` | **PASS** — controller has zero Gekko dependency | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/deps-ctl.log` |
| Package deps (`consumer`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window/consumer --require odin/strip_window --forbid odin/drawing --forbid odin/drawing_view --forbid odin/editor --forbid vendor/raven` | `0` | **PASS** — external consumer depends only on public host surface | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/deps-consumer.log` |
| Package deps (`example`) | `MISE_JOBS=2 mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_window/example --require odin/strip_window --require odin/editor --require odin/drawing_view --forbid vendor/raven` | `0` | **PASS** — example boundary clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/deps-example.log` |
| Odin check (`strip_window`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window -no-entry-point -vet -vet-packages:emaki_strip_window` | `0` | **PASS** — clean under `-vet` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/check-host.log` |
| Odin check (`example`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window/example -no-entry-point -vet -vet-packages:emaki_strip_window_example` | `0` | **PASS** — clean under `-vet` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/check-example.log` |
| Odin check (`consumer`) | `MISE_JOBS=2 mise exec -- odin check odin/strip_window/consumer -no-entry-point -vet -vet-packages:emaki_strip_window_consumer` | `0` | **PASS** — clean under `-vet` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/check-consumer.log` |
| Odin build (`app`) | `MISE_JOBS=2 mise exec -- odin build odin/strip_window/app -vet -vet-packages:main,emaki_strip_window,emaki_strip_window_example -o:speed -out:"$d/strip-window"` | `0` | **PASS** — builds cleanly | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/build-app.log` |
| Odin tests (`strip_window`, `-o:none`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-host-none"` | `0` | **PASS (74/74)** — 3.64s, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/test-host-none.log` |
| Odin tests (`strip_window`, `-o:speed`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-host-speed"` | `0` | **PASS (74/74)** — 248ms, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/test-host-speed.log` |
| Odin tests (`strip_window`, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-host-mtl"` | `0` | **PASS (74/74)** — Metal API Validation Enabled, 327ms, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/test-host-mtl-debug.log` |
| Odin tests (`example`, `-o:none`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window/example -vet -vet-packages:emaki_strip_window_example -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-example-none"` | `0` | **PASS (5/5)** — 1.08s, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/test-example-none.log` |
| Odin tests (`example`, `-o:speed`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window/example -vet -vet-packages:emaki_strip_window_example -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-example-speed"` | `0` | **PASS (5/5)** — 73ms, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/test-example-speed.log` |
| Odin tests (`example`, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 MISE_JOBS=2 mise exec -- odin test odin/strip_window/example -vet -vet-packages:emaki_strip_window_example -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-example-mtl"` | `0` | **PASS (5/5)** — Metal API Validation Enabled, 136ms, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/test-example-mtl-debug.log` |
| Odin tests (`consumer`, `-o:none`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window/consumer -vet -vet-packages:emaki_strip_window_consumer -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-consumer-none"` | `0` | **PASS (3/3)** — 359µs, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/test-consumer-none.log` |
| Odin tests (`consumer`, `-o:speed`) | `MISE_JOBS=2 mise exec -- odin test odin/strip_window/consumer -vet -vet-packages:emaki_strip_window_consumer -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-consumer-speed"` | `0` | **PASS (3/3)** — 213µs, 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/test-consumer-speed.log` |
| Lean proof & axiom audit | `MISE_JOBS=2 mise exec -- .raven/raven lean prove odin/strip_window/proofs/Window.lean` | `0` | **PASS** — `265 declarations, 156 theorems`, only `propext`/`Classical.choice`/`Quot.sound`, 0 `sorry` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/lean-prove.log` |
| Quint typecheck | `MISE_JOBS=2 mise exec -- .raven/raven quint check odin/strip_window/window.qnt` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/quint-check.log` |
| Quint named runs | `MISE_JOBS=2 mise exec -- quint test odin/strip_window/window.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"` | `0` | **PASS** — 15/15 passing; 15 `.itf.json` traces generated | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/quint-test.log` |
| Quint randomized invariant | `MISE_JOBS=2 mise exec -- quint run odin/strip_window/window.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | **PASS** — `[ok] No violation found`, 1,000 samples × 60 steps (`max=61, min=61`) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/quint-run.log` |
| Replay tests | `MISE_JOBS=2 mise exec -- odin test odin/strip_window/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"` | `0` | **PASS (15/15)** — 17ms (21 ITF mutations + 6 malformed rows), 0 leaks / 0 bad frees | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/replay-test.log` |
| Replay build | `MISE_JOBS=2 mise exec -- odin build odin/strip_window/replay -vet -vet-packages:main -out:"$d/replay"` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/replay-build.log` |
| Replay named ITF traces | `for f in "$d"/*Test.itf.json; do test -s "$f"; "$d/replay" "$f"; done` | `0` | **PASS (15/15)** — all 15 traces replayed cleanly (`leaks=0 bad_frees=0`) | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/replay-named.log` |
| Raven Quint trace replay | `RAVEN_RUNNER=odin/strip_window/replay MISE_JOBS=2 mise exec -- .raven/raven quint test odin/strip_window/window.qnt safe 100 60 12345` | `0` | **PASS** — `[ok] No violation found`, `Replayed 100 traces (window) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/strip-window-review-r4/raven-quint-test.log` |
| Native GUI `--smoke` & `mise run test` | `MTL_DEBUG_LAYER=1 "$d/strip-window" --smoke`, `mise run test` | N/A | **NOT RUN** — owned by coordinator (no GUI launch in review) | — |

---

## Reassessment of Round 3 Findings (`review-r3.md`)

| # | Severity | Round 3 Finding | Round 4 Status | Verification & Source Review |
| --- | --- | --- | --- | --- |
| 1 | High | `offscreen_overview_and_stack_treatment` failed at `dprog = 0.0` (`gpu_matrix_test.odin:258-264`) | **RESOLVED** | Fixed on `3ed4a1c` (`gpu_matrix_test.odin:298-308`, advancing frames `2..14` at 16 ms intervals and passing monotone timestamp `209` to `cmd_toggle_overview`). Preserved intact in `efdbd39`; passes in `-o:none`, `-o:speed`, and `MTL_DEBUG_LAYER=1`. |
| 2a | Medium | `Editor_Pane` / `Canvas_Pane` offscreen GPU readback (`design.md:83`) | **RESOLVED** | `example/gpu_test.odin` (`offscreen_example_panes_render_real_content`) runs real CoreText + `paths.Painter` + Metal offscreen readback through production `host_begin_attempt`/`host_encode_slot`/`host_encoded`/`host_end_attempt`/`host_reconcile`/`host_complete`. Verifies editor background, seed text ink, caret, key-typed pixel changes (`host_key` `"Z"`), zero bleed into canvas column, canvas background, dragged rectangle pixel changes (`canvas_shapes == 1`, `> 100` changed pixels), zero bleed beyond canvas column, rendered Japanese header title differences, and focused vs plain header distinction. Passes in `-o:none`, `-o:speed`, and `MTL_DEBUG_LAYER=1`. |
| 2b | Medium | Real rendered header comparison & full outside-clip clear-color check (`gpu_matrix_test.odin`) | **RESOLVED** | `gpu_matrix_test.odin:220-225` replaces reference-only comparison with `mask_diff` between rendered plain header title boxes of columns 1 ("図形") and 2 ("概要") plus zero-noise self-comparison. `gpu_matrix_test.odin:355-358` checks `count_not_near == 0` (tolerance 2 against `BG_COLOR`) across all four bands beyond a 2 px margin outside the fractional clip. `gpu_matrix_test.odin:250-276` also removes the unused `x1`/`plain` hygiene issues and derives focus/plain bands from delivered placements. |
| 2c | Medium | External-consumer `_test` package & example/`parse_cli` unit tests (`design.md:79,81`) | **RESOLVED** | `consumer/consumer_test.odin` (`emaki_strip_window_consumer`) uses only exported `emaki_strip_window` symbols, registering heterogeneous panes (ID `0`, full callbacks, draw+destroy, destroy-only) and verifying end-to-end draw/reconcile/complete, key/pointer/focus routing, ordered strip events, `host_close_pane`, rejected registration under `limits.panes`, orderly `host_close`, exact once-per-pane destroy, and balanced text sprites (`3/3` pass). `example/example_test.odin` covers `parse_cli`, `Editor_Pane` edit/undo/redo/select-all/delete/pointer-capture/wheel/cancel/blur/offscreen-survival, and `Canvas_Pane` headless rectangle drag/undo/redo/tool-selection/synthetic-ignore/cancel/offscreen-survival (`4/4` unit tests pass). |
| 2d | Medium | Missing host interaction & `.Busy` cache-deferral tests (`design.md:81-82,84`) | **RESOLVED** | `interaction_test.odin` adds 9 passing fake-clock tests covering stack divider drag & release termination, overview header drag reorder with suppressed click + subsequent click exit, pinch enter/exit/small-noop/nested-busy rejection, Option-Left pan/replay with modifier preservation, default non-pan Middle click, custom Middle trigger replacing defaults, disabled trigger list, fast Right-drag glide with wheel takeover & settle deadline, and `.Busy` text-cache deferral through `host_begin_attempt` recovering cleanly after slot completion. |

---

## Scope, Preservation & Invariant Audit

- **Production code & proof correspondence**: Zero production `.odin`, Lean, Quint, or `replay/` files changed in Round 4. All Round 2 / `1e086a3` and Round 3 / `3ed4a1c` fixes remain intact.
- **Coordinator `mise.toml` integration**: In `efdbd39`, the coordinator already extended `test:strip-window` in `mise.toml` to loop over `.`, `consumer`, and `example` in both `none` and `speed` modes.
- **No second model / clean boundaries**: `interaction_test.odin` reads geometry back from delivered probe placements (`Probe.last.bounds`) and queries only public `strip_controller` APIs (`snapshot`, `pane_ids`, `pan_phase`). `deps.py` confirms `strip_controller` has zero Gekko dependency, `strip_window` and `consumer` remain decoupled from `editor`/`drawing`/`drawing_view`/`raven`, and only `replay/` imports Raven.

---

## Non-Blocking Observations (Low)

1. **Test-harness cleanup paths in `example/gpu_test.odin`**:
   - `example/gpu_test.odin:115-117`: `testing.fail_now(t, "pane allocation")` on a nil pane would skip `rig_destroy(g)` (not hit on normal allocation).
   - `example/gpu_test.odin:182-190`: early returns when `buffer == nil` or `blit == nil` occur after `sw.host_encoded(h, idx)` succeeded without calling `sw.host_complete`, which would leave slot `idx` unfinished if Metal resource creation failed in-test.
2. **Dead struct field in `consumer/consumer_test.odin:18`**: `Child.has_draw: bool` is declared but never read or written.
3. **Stale unverified note in `tests.md`**: `tests.md:201-202` still states the Round 4 tests have not been compiled or run (because the test step hit the session shell-approval block); this review supplies the executed verification record above.
4. **Carried-over Low observations from Rounds 2–3**: `render_offscreen` implicit clock `u64(seq - 1) * 16` (`gpu_test.odin:58`); `::proc` spacing / test name in `round2_test.odin:521,539`; `slot_retire` running outside `h.busy` during live `host_complete`/`host_reconcile` (`compose.odin:207,231`); replay lifecycle direct `lc_*` calls (`replay/main.odin:568-602`); `smoke_check` `.Blur` window sensitivity (`example/smoke.odin:257-261`); missing `@(private)` on internal host helpers; per-pane `paths.Painter` in `example/canvas_pane.odin`; unused `example/` helpers; external `vendor/gekko/text/line.odin:196:2` `-strict-style` brace diagnostic.

---

## Coordinator Handoff Commands

All non-GUI checks passed cleanly. Remaining coordinator-owned checks from the repository root on a graphical Mac:

```sh
MTL_DEBUG_LAYER=1 .raven/strip-window-review-r4/strip-window --smoke
mise run test
```
