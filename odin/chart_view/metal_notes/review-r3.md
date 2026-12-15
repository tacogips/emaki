# Review (Round 3): `odin/chart_view` Metal Painter, Example, and Lifetime Verification

- **Targets reviewed:** `odin/chart_view/{lifetime,painter,measure,sprites,build,draw_chart,draw_gauge,prepare,encode,painter_test,lifetime_boundary_test}.odin`, `odin/chart_view/example/{main,app,adapter,data,smoke,adapter_test}.odin`, `odin/chart_view/tests/render_consumer/render_test.odin`, `odin/chart_view/metal_notes/{design,implementation,tests}.md`, `odin/chart_view/metal_notes/{Lifetime.lean,lifetime.qnt,replay/main.odin}`
- **Contracts & reference:** `odin/chart_view/design.md`, `odin/chart_view/metal_notes/design.md`, `odin/chart_view/metal_notes/review.md` & `review-r2.md` (both preserved unchanged), `.raven/chart-reference/crates/emaki-gpui/src/kit/charts/{donut_gauge,quota_bar,stacked_bar,stacked_bar_tooltip}.rs`, `odin/chart_view/interaction/*`, `odin/charts/arc.odin`, `vendor/gekko/{metal,paths,text,window}/*`
- **Scope hygiene:** Verified via `git status --short -- odin/chart_view` that only the allowed root painter files, `example/`, `tests/render_consumer/render_test.odin`, and `metal_notes/` were touched. `interaction/`, `replay/`, `proofs/`, `chart.qnt`, `tests/consumer/`, `metal_notes/review.md`, `metal_notes/review-r2.md`, and root docs are untouched by this workflow.
- **Verdict:** **REJECT (CHANGES REQUESTED)**
  - **What is verified green in Round 3:** Unlike the Round 3 test step (which lacked shell execution), every non-GUI verification check was compiled and executed sequentially in the foreground with `MTL_DEBUG_LAYER=1` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (all 26 checks green, logs under `/Users/taco/gits/tacogips/emaki/.raven/chart-metal-review-r3.U4cIF2Pv`):
    - **All Round 2 compile, painter, smoke, and runtime-test blockers (R2-H1, R2-H2, R2-H3, R2-H4) are fixed and verified:**
      - `odin/chart_view` root tests: **12/12 passed** in both `-o:none` and `-o:speed`, 0 memory issues (including the expanded `painter_prepare_allocation_sweep` with donut + quota and the new `path_pool_exhaustion_is_counted_or_fails`).
      - `odin/chart_view/example` tests: **17/17 passed** in both `-o:none` and `-o:speed`, 0 memory issues (`test_click_jitter_is_a_click` fixed).
      - `odin/chart_view/tests/render_consumer` offscreen Metal pixel tests: **15/15 passed** in both `-o:none` and `-o:speed`, 0 memory issues — including `test_donut_gauge_pixels` at 1× and 2× with the new filled annulus / annular-sector outlines, `test_quota_nonfinite_and_narrow` at 1× and 2×, `test_hover_wash_tooltip_and_transfer` at 1× and 2×, and `test_work_is_bounded_by_the_visible_range` (`1,000` vs `100,000` rows with identical `rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, sprite_high=7, cold_calls=151`).
      - `example` `-vet -o:speed` build + `otool -L` (standard macOS system frameworks only) clean.
      - `example/smoke.odin:201` double-count bug fixed (`require` instead of `expect`; 10/10 checks).
      - Package import boundaries (`deps.py` on headless, painter, host), `metal_notes/Lifetime.lean` prove + audit (`147` declarations, `82` theorems, standard axioms only), `metal_notes/lifetime.qnt` check + `7/7` named runs + `1,000 × 60` invariant samples, and `metal_notes/replay` across all `7` named ITF traces + `100 × 60` random traces (`leaks=0 bad_frees=0`) + verbatim `design.md` tamper rejection (exit `1`, `STATE_MISMATCH`, `field st.phase: expected 5 actual 1`) all pass.
  - **Why REJECT:**
    1. **R3-H1 (R2-H5 remainder — High):** Required acceptance-matrix pixel probes remain unimplemented (explicitly listed as "Still not covered" in `metal_notes/tests.md:32-39`). In particular, `draw_tooltip`'s `RowsOnly` and `WholePanel` scroll clipping/offset paths and stacked-total wrapping (`draw_chart.odin:243-298`), stack edge cases (fractional end clipping, off-screen peak, hidden first series, ragged extras, all-hidden vs empty, separate Y/X/legend clip sentinels), long Japanese units / `1500 → 1.5K` / scale-and-theme sprite cache probes, and partial clamped donut arcs at 2× have **zero** offscreen render tests.
    2. **R3-M1 (R2-M1 regression/bug — Medium):** `example/adapter.odin:295-311` drops `o.failed` in `adapter_pointer`'s `.Enter`/`.Move` and `.Leave` branches, silently swallowing `chart_dispatch` failures (such as tooltip allocation failure on `.Move`) instead of propagating `Outcome.failed` to `app_after`.
    3. **R3-M2 (R2-M2 docs — Medium):** `metal_notes/implementation.md:3-6`, `metal_notes/tests.md:3-8`, and `metal_notes/design.md:259-261` still claim Round 3 was not compiled or run and retain the stale tamper-snippet caveat.

---

## Independent verification results

All non-GUI checks were executed sequentially in the foreground from the repository root with `MTL_DEBUG_LAYER=1`, private scratch resolved via `python3 -B scripts/odin_paths.py` (`mktemp -d "$root/run.XXXXXXXX"`, cleaned on exit), and all verification binaries and complete logs archived under `/Users/taco/gits/tacogips/emaki/.raven/chart-metal-review-r3.U4cIF2Pv` (`status.tsv` and `formal-status.tsv`). No code, tests, proofs, `mise.toml`, or git state were modified, and no GUI (`--smoke`) or full `mise run test` was launched (coordinator-owned).

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Headless deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/interaction --forbid vendor/gekko` | `0` | Clean (`.raven/chart-metal-review-r3.U4cIF2Pv/deps-headless.log`) |
| Painter deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view --require odin/chart_view/interaction --require odin/charts --require vendor/gekko/metal --require vendor/gekko/paths --require vendor/gekko/text --forbid vendor/gekko/window` | `0` | Clean (`.raven/chart-metal-review-r3.U4cIF2Pv/deps-painter.log`) |
| Host deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/example --require vendor/gekko/window` | `0` | Clean (`.raven/chart-metal-review-r3.U4cIF2Pv/deps-host.log`) |
| Root tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/root-test-none` | `0` | **12/12 passed** in `8.05s`, 0 memory issues (`.raven/chart-metal-review-r3.U4cIF2Pv/root-test-none.log`) |
| Root tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/root-test-speed` | `0` | **12/12 passed** in `3.73s`, 0 memory issues (`.raven/chart-metal-review-r3.U4cIF2Pv/root-test-speed.log`) |
| Example tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/example -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/example-test-none` | `0` | **17/17 passed** in `1.02ms`, 0 memory issues (`.raven/chart-metal-review-r3.U4cIF2Pv/example-test-none.log`) |
| Example tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/example -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/example-test-speed` | `0` | **17/17 passed** in `10.43ms`, 0 memory issues (`.raven/chart-metal-review-r3.U4cIF2Pv/example-test-speed.log`) |
| Render tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/render-test-none` | `0` | **15/15 passed** in `3.73s`, 0 memory issues (`.raven/chart-metal-review-r3.U4cIF2Pv/render-test-none.log`) |
| Render tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/render-test-speed` | `0` | **15/15 passed** in `293.32ms`, 0 memory issues (`.raven/chart-metal-review-r3.U4cIF2Pv/render-test-speed.log`) |
| Example build | `mise exec -- odin build odin/chart_view/example -vet -o:speed -out:$out/chart` | `0` | Clean (`.raven/chart-metal-review-r3.U4cIF2Pv/example-build.log`) |
| Linked libs | `otool -L $out/chart` | `0` | Standard macOS system frameworks only (`CoreFoundation`, `CoreGraphics`, `CoreText`, `Foundation`, `AppKit`, `Metal`, `MetalKit`, `QuartzCore`, `libobjc`, `libSystem`) (`.raven/chart-metal-review-r3.U4cIF2Pv/example-links.log`) |
| Lean prove | `mise exec -- .raven/raven lean prove odin/chart_view/metal_notes/Lifetime.lean` | `0` | Clean (`.raven/chart-metal-review-r3.U4cIF2Pv/lean-prove.log`) |
| Lean audit | `mise exec -- .raven/raven lean audit odin/chart_view/metal_notes/Lifetime.lean` | `0` | `147 declarations, 82 theorems, only propext/Classical.choice/Quot.sound` (`.raven/chart-metal-review-r3.U4cIF2Pv/lean-audit.log`) |
| Quint check | `mise exec -- .raven/raven quint check odin/chart_view/metal_notes/lifetime.qnt` | `0` | Clean (`.raven/chart-metal-review-r3.U4cIF2Pv/quint-check.log`) |
| Quint named | `mise exec -- quint test odin/chart_view/metal_notes/lifetime.qnt --main lifetime --match '_run$' --backend typescript --seed=12345 --out-itf $out/{test}.itf.json` | `0` | **7/7 passed** (`94ms`) (`.raven/chart-metal-review-r3.U4cIF2Pv/quint-named.log`) |
| Quint sampled | `mise exec -- quint run odin/chart_view/metal_notes/lifetime.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | No violation across `1,000 × 60` steps (`.raven/chart-metal-review-r3.U4cIF2Pv/quint-sampled.log`) |
| Replay build | `mise exec -- odin build odin/chart_view/metal_notes/replay -vet -vet-packages:main -out:$out/lifetime-replay` | `0` | Clean (`.raven/chart-metal-review-r3.U4cIF2Pv/replay-build.log`) |
| Replay named (×7) | `$out/lifetime-replay $out/<name>_run.itf.json` | `0` | All 7 named traces matched (`.raven/chart-metal-review-r3.U4cIF2Pv/replay-*_run.log`) |
| Replay random | `mise exec -- env RAVEN_RUNNER=odin/chart_view/metal_notes/replay .raven/raven quint test odin/chart_view/metal_notes/lifetime.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (lifetime) leaks=0 bad_frees=0` (`.raven/chart-metal-review-r3.U4cIF2Pv/replay-random.log`) |
| Replay tamper (`design.md` snippet) | Verbatim `design.md:262-270` Python tamper (`states[-1]["st"]["phase"] = 5`) + `$out/lifetime-replay $out/tampered.itf.json` | `1` (pass) | Rejected with `STATE_MISMATCH`, `field st.phase: expected 5 actual 1` (`.raven/chart-metal-review-r3.U4cIF2Pv/replay-tamper.log`) |
| `--smoke` & `mise run test` | Coordinator-only live GUI & suite checks | **Not run** | Deferred to coordinator per workflow boundary (`smoke.odin:201` bug is fixed; ready for coordinator GUI run) |

### Observed work-bound output (`test_work_is_bounded_by_the_visible_range`)
- `-o:none` (`.raven/chart-metal-review-r3.U4cIF2Pv/render-test-none.log`):
  - `1000 rows:   rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=696167, sprite_high=7, cold_calls=151`
  - `100000 rows: rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=539916, sprite_high=7, cold_calls=151`
- `-o:speed` (`.raven/chart-metal-review-r3.U4cIF2Pv/render-test-speed.log`):
  - `1000 rows:   rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=107583, sprite_high=7, cold_calls=151`
  - `100000 rows: rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=1655375, sprite_high=7, cold_calls=151`

---

## Round 2 findings disposition

| R2 ID | Status | Verified details |
| --- | --- | --- |
| **R2-H1** | **Fixed & verified** | `render_test.odin:1209-1210` uses `fmt.printfln`. Compiles cleanly with `-vet` in both `-o:none` and `-o:speed`. |
| **R2-H2** | **Fixed & verified (partial-clamped test note)** | `draw_gauge.odin:137-244` (`arc_commands_rev`, `ring_point`, `cap_commands`, `ring_commands`) emits donut tracks and arcs as `.Nonzero`-filled outlines (outer clockwise `donut_arc_cubics` + caps + reversed inner counterclockwise `donut_arc_cubics`), eliminating the stroker band overflow at 2×. Winding, cap vectors (`.Butt`, `.Square`, `.Round`), and overlapping near-full-circle caps under `.Nonzero` are mathematically sound (`radius - sw/2 >= 0.02 * side > 0` for all valid `compute_donut_ring_geometry` outputs). `test_donut_gauge_pixels` passes at 1× and 2×. *Note:* `test_donut_gauge_pixels:596` still tests `stroke = 1000` only at `fraction = 0`, not a partial clamped sweep (folded into **R3-H1**). |
| **R2-H3** | **Fixed & verified (audit)** | `smoke.odin:201` now calls `require(a, len(sc.legend) > 0, "no legend items")`, so all 10 scripted steps call `expect(...)` once (`SMOKE_CHECKS :: 10`). Coordinator GUI run still required to confirm live execution. |
| **R2-H4** | **Fixed & verified** | `test_click_jitter_is_a_click` (`adapter_test.odin:211-244`), `test_hover_wash_tooltip_and_transfer` (`render_test.odin:299-322, 417-481`), and `test_work_is_bounded_by_the_visible_range` (`render_test.odin:1140-1222`) all pass in both `-o:none` and `-o:speed`. See **R3-L1** on `diff_outside` padding (`2.0 / scale` vs `1.0 / scale`). |
| **R2-H5** | **Partly fixed — STILL OPEN** | `path_pool_exhaustion_is_counted_or_fails` (`painter_test.odin:749-790`) and `test_quota_nonfinite_and_narrow` (`render_test.odin:607-643`) were added and verified green in both modes. All remaining panel, stack, and measurement/cache pixel probes remain missing (**R3-H1**). |
| **R2-M1** | **Mostly fixed (new error-drop bug)** | `chart_event` (`adapter.odin:178-187`) and `adapter_pointer` (`adapter.odin:263-275`) now preflight `ci.chart_scene` and `adapter_check_measure` before dispatching and return early without mutating chart state. However, `adapter_pointer:295-311` drops `o.failed` on `.Enter`/`.Move`/`.Leave` (**R3-M1**). |
| **R2-M2** | **Code fixed, docs stale** | `prepare.odin:132` gates reuse on `!p.measure.failed`; `painter_prepare_allocation_sweep` (`painter_test.odin:670-683`) includes donut + quota and passes with 0 leaks; `build.odin:389-395` pushes sprite pins via `b_push` and unpins on OOM. Docs still need refresh (**R3-M2**). |

---

## Actionable findings

### High (acceptance-matrix test gaps)

1. **R3-H1 — Remaining required acceptance-matrix pixel probes unimplemented (`odin/chart_view/tests/render_consumer/render_test.odin`, `metal_notes/design.md:199-203`, `odin/chart_view/design.md:324`)**
   - **Why this still blocks:** `draw_chart.odin:243-298` (`RowsOnly` and `WholePanel` tooltip scrolling, pinned header/footer vs scrolled clip rects, stacked-total wrapping) and several required stack/gauge/cache edge cases remain completely unexecuted by any test, and are explicitly flagged under `metal_notes/tests.md:32-39` ("Still not covered"):
     - **Tooltip / panel probes (`metal_notes/design.md:203`, `odin/chart_view/design.md:324`):**
       - `RowsOnly` scroll at `travel = 0` and `max_travel`: verify header and footer pixels remain identical (pinned) while scrolled row pixels move and remain clipped to `scroll_avail` (zero ink bleeding over header/footer).
       - `WholePanel` scroll at `travel = 0` and `max_travel`: verify header, rows, and footer move together inside `scroll_avail` while the outer rounded panel background and border stay fixed.
       - Panel wheel priority (vertical wheel scrolls overflowing tooltip without changing chart horizontal scroll offset), bridge/dismissal (moving across bridge keeps tooltip; moving outside dismisses it), tooltip crossing plot/axes (visible outside `sc.plot` inside host clip), and narrow stacked total (wrapping inside panel bounds with zero bleed outside `tt.bounds`).
     - **Stack edge probes (`metal_notes/design.md:202`, `odin/chart_view/design.md:324`):**
       - Fractional end clipping on both left and right plot edges (bars clipped cleanly at `sc.plot.x` and `sc.plot.x + sc.plot.width` with zero spillover into the Y-axis gutter or right margin).
       - Off-screen peak preserving Y scale (panning away from the peak keeps bar heights and Y ticks unchanged).
       - Hidden first series (second series renders cleanly at the base with square bottom corners and rounded top).
       - Ragged extra values (bucket with more values than `len(series)` renders the extra segment in `theme.value_text`).
       - All-hidden vs empty (when buckets exist and every series is hidden, plot shows no bars AND does **not** draw `empty_label`, unlike `0` buckets).
       - Separate clip sentinels beyond Y-axis, X-axis, and legend strips.
     - **Measurement & cache probes (`metal_notes/design.md:199`):**
       - Rendered output with long Japanese units (`万` via custom formatter) and default compact `1500 → 1.5K`.
       - Sprite cache key separation on scale (`1×` vs `2×`) and theme (`dark` vs `light`) changes in rendered output (verifying both pixel color/scale change and `sprite_misses` increment rather than stale cache reuse).
     - **Donut partial clamped stroke (`review-r2.md` R2-H2):**
       - In `test_donut_gauge_pixels` (`render_test.odin:595-600`), add a clamped partial arc check (e.g. `donut_with(0.25, 100, 1000, cap)` for `.Butt`/`.Square`/`.Round` at `2×`) alongside the existing `fraction = 0` check so the partial annular-sector outline path is also verified under clamped stroke width at `2×`.

---

### Medium (adapter error propagation and documentation accuracy)

2. **R3-M1 — `adapter_pointer` silently drops `o.failed` on `.Enter`/`.Move`/`.Leave` (`odin/chart_view/example/adapter.odin:295-311`)**
   - **Detail:** In `adapter_pointer`, `.Enter`/`.Move` and `.Leave` call `o := chart_event(...)` and copy `o.consumed` and `o.redraw` into `out`, but omit `out.failed = out.failed || o.failed`. When `ci.chart_dispatch` fails during `.Move` (e.g., `Allocation_Failed` while building a newly hovered tooltip, after the preflight `ci.chart_scene` succeeded because no tooltip was active yet), `chart_event` sets `a.errors += 1`, `a.last_status = res.status`, and returns `o.failed = true`, but `adapter_pointer` returns `out.failed == false` so `app_after` misses the error.
   - **Secondary details:**
     - On `adapter_pointer:273-275`, if `e.kind == .Leave` and `adapter_check_measure(a)` returns `true`, `a.hot` and `a.press` are not cleared (unlike the `st != .Ok` branch directly above on lines `267-270`).
     - `example/adapter_test.odin` has no test covering the new `chart_event` / `adapter_pointer` preflight failure or `painter_measure_failed` early-return paths.
   - **Action:** Propagate `out.failed = out.failed || o.failed` in lines `295-311`, clear `a.hot`/`a.press` on `.Leave` before returning in the `adapter_check_measure` early exit, and add a focused unit test in `example/adapter_test.odin` exercising `adapter_pointer` / `chart_event` failure propagation and early return.

3. **R3-M2 — Stale verification status in `metal_notes/{implementation,tests,design}.md`**
   - **Detail:**
     - `metal_notes/implementation.md:3-6` and `metal_notes/tests.md:3-8` still state Round 3 edits are "not compiled or run".
     - `metal_notes/design.md:259-261` still carries the stale comment "adjust it if `quint test --out-itf` names the state variables differently" even though the verbatim snippet has been verified in both Round 2 and Round 3 to exit `1` with `field st.phase: expected 5 actual 1`.
   - **Action:** Refresh `implementation.md`, `tests.md`, and `design.md` once the remaining probes in **R3-H1** and the fix in **R3-M1** are added and verified.

---

### Low (hygiene and precision)

4. **R3-L1 — Tightening `diff_outside` padding and smoke `.Click` point**
   - `tests/render_consumer/render_test.odin:300`: `diff_outside` pads excluded boxes by `2.0 / scale` (two device pixels) rather than `1.0 / scale` (one device pixel per `metal_notes/design.md:200` and `odin/chart_view/design.md:324`). Verify whether `1.0 / scale` passes at both `1×` and `2×` and tighten if so.
   - `example/smoke.odin:217-227`: `.Click` uses fixed `(0.15, 0.90)` instead of checking that the tooltip does not cover `(x, y)` (or reusing `free_point` + `chart_hit_test`). Safe at the default `760 × 560` window, but guarding against tooltip overlap makes `.Click` resilient to smaller initial geometry as well.
