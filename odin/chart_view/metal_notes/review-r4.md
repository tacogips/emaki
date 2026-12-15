# Review (Round 4): `odin/chart_view` Metal Painter, Example, and Acceptance Matrix

- **Targets reviewed:** `odin/chart_view/example/{adapter,adapter_test,adapter_failure_test}.odin`, `odin/chart_view/tests/render_consumer/acceptance_test.odin`, `odin/chart_view/metal_notes/{design,implementation,tests}.md`, plus unchanged root painter files (`draw_chart.odin`, `draw_gauge.odin`, etc.) and `render_consumer/render_test.odin`
- **Contracts & reference:** `odin/chart_view/design.md`, `odin/chart_view/metal_notes/design.md`, `odin/chart_view/metal_notes/{review,review-r2,review-r3}.md` (all three preserved unchanged), `odin/chart_view/interaction/{layout,theme,tooltip}.odin`
- **Scope hygiene:** Verified via `git status --short -- odin/chart_view` that Round 4 touched only `example/{adapter,adapter_test,adapter_failure_test}.odin`, `tests/render_consumer/acceptance_test.odin`, and `metal_notes/{design,implementation,tests,review-r4}.md`. No root painter code, `interaction/`, `replay/`, `proofs/`, `chart.qnt`, `tests/consumer/`, `mise.toml`, or earlier review files (`review.md`, `review-r2.md`, `review-r3.md`) were modified.
- **Verdict:** **REJECT (CHANGES REQUESTED)**
  - **What is verified green in Round 4:** Unlike the Round 4 implement/test steps (which could not invoke `odin`/`mise`), every non-GUI verification check was compiled and executed sequentially in the foreground with `MTL_DEBUG_LAYER=1` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (logs and binaries archived under `.raven/chart-metal-review-r4.Yp2mCDEs`):
    - Package import boundaries (`deps.py` on headless, painter, host): **3/3 passed**.
    - `odin/chart_view` root tests: **12/12 passed** in both `-o:none` and `-o:speed`, 0 memory issues.
    - `odin/chart_view/tests/render_consumer`: **22/27 passed** in both `-o:none` and `-o:speed`, 0 memory issues — all 15 Round 3 tests plus 7 of the 12 new acceptance-matrix tests (`test_panel_wheel_priority_bridge_and_dismissal`, `test_stack_fractional_ends`, `test_stack_offscreen_peak_keeps_scale`, `test_stack_hidden_ragged_and_all_hidden`, `test_axis_clip_long_units_and_compact_default`, `test_axis_and_legend_own_clips`, `test_sprite_cache_separates_scale_and_theme`) pass cleanly at 1× and 2×.
    - **Optimization check (`test_work_is_bounded_by_the_visible_range`):** Zero regression vs Round 3 — identical `rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, sprite_high=7, cold_calls=151` for both `1,000` and `100,000` rows in `-o:none` and `-o:speed`.
    - **Production code audit:** The R3-M1 fix in `example/adapter.odin:274-277,303,308,317` is sound, and none of the 5 failing render tests indicate a painter regression — all 5 are test-probe bugs verified directly against `interaction/theme.odin`, `interaction/layout.odin`, `draw_chart.odin`, and `draw_gauge.odin`.
    - `metal_notes/{Lifetime.lean,lifetime.qnt,replay/}` and all root painter `.odin` files are unchanged since Round 3's green formal/replay verification.
  - **Why REJECT:**
    1. **R4-H1 (High — Compile blocker):** `odin/chart_view/example/adapter_test.odin:10` adds an unused `import "base:runtime"`, which fails `-vet` compilation for `example` tests (both `-o:none` and `-o:speed`), `odin build odin/chart_view/example`, and `mise run test:chart-painter`. Consequently `example/adapter_failure_test.odin` has never been compiled or executed.
    2. **R4-H2 (High — 5 failing acceptance-matrix tests):** `tests/render_consumer/acceptance_test.odin` fails 5/12 new tests identically in both `-o:none` and `-o:speed`:
       - `test_tooltip_rows_only_scroll`, `test_tooltip_whole_panel_scroll`, and `test_narrow_stacked_total_wraps_inside_panel` compare translucent tooltip padding pixels (`th.tooltip_bg.a = 0.92` dark / `0.94` light) against a single sampled `bgp` instead of `blend8(base_pixel, th.tooltip_bg)`.
       - `test_tooltip_crosses_plot_and_axes` builds `panel` below `fixture_init`'s `leg_bottom = 264 > H (260)`, failing its own bounds precondition (`acceptance_test.odin:421`) and returning before running any pixel check.
       - `test_donut_partial_clamped_stroke` probes the 2 pt center hole `(70.2, 70.2)` directly under opaque `"25%"` center value text and probes `(52.3, 52.3)` / `(87.7, 87.7)` expecting track color inside `.Square`/`.Round` caps of a 48 pt clamped stroke.
    3. **R4-M1 (Medium — `adapter_failure_test.odin` warmup & missing R3-M1 branches):** `test_pointer_failure_propagates` pre-warms tooltip buffers via `ptr_at(&a, .Move, x0, y0)` on line 63 *before* arming `cd` on line 65, risking a vacuous sweep on `.Move`/`.Enter` and never triggering allocations on `.Leave`, while omitting the over-control `.Move`, preflight `st != .Ok`, and `adapter_check_measure` `.Leave` branches.
    4. **R4-M2 (Medium — Stale documentation):** `metal_notes/implementation.md` and `metal_notes/tests.md` must be updated after R4-H1/R4-H2/R4-M1 are fixed and verified (and `metal_notes/tests.md:76-80` still references `.raven/chart-metal-r2/`).

---

## Independent verification results

All non-GUI checks were executed sequentially in the foreground from the repository root with `MTL_DEBUG_LAYER=1`, private scratch resolved via `python3 -B scripts/odin_paths.py` (`mktemp -d "$root/run.XXXXXXXX"`, cleaned on exit), and all verification binaries and complete logs archived under `.raven/chart-metal-review-r4.Yp2mCDEs` (`status.tsv`). No code, tests, proofs, `mise.toml`, or git state were modified, and no GUI (`--smoke`) or full `mise run test` was launched (coordinator-owned).

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Headless deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/interaction --forbid vendor/gekko` | `0` | Clean (`.raven/chart-metal-review-r4.Yp2mCDEs/deps-headless.log`) |
| Painter deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view --require odin/chart_view/interaction --require odin/charts --require vendor/gekko/metal --require vendor/gekko/paths --require vendor/gekko/text --forbid vendor/gekko/window` | `0` | Clean (`.raven/chart-metal-review-r4.Yp2mCDEs/deps-painter.log`) |
| Host deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/example --require vendor/gekko/window` | `0` | Clean (`.raven/chart-metal-review-r4.Yp2mCDEs/deps-host.log`) |
| Root tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/root-test-none` | `0` | **12/12 passed** in `3.26s`, 0 memory issues (`.raven/chart-metal-review-r4.Yp2mCDEs/root-test-none.log`) |
| Root tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/root-test-speed` | `0` | **12/12 passed** in `1.05s`, 0 memory issues (`.raven/chart-metal-review-r4.Yp2mCDEs/root-test-speed.log`) |
| Example tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/example -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/example-test-none` | `1` | **FAIL (compile):** `adapter_test.odin(10:8) Error: 'runtime' declared but not used` (`.raven/chart-metal-review-r4.Yp2mCDEs/example-test-none.log`) |
| Example tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/example -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/example-test-speed` | `1` | **FAIL (compile):** same unused `runtime` import (`.raven/chart-metal-review-r4.Yp2mCDEs/example-test-speed.log`) |
| Render tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/render-test-none` | `1` | **22/27 passed, 5 failed** in `4.16s`, 0 memory issues (`.raven/chart-metal-review-r4.Yp2mCDEs/render-test-none.log`) |
| Render tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/render-test-speed` | `1` | **22/27 passed, 5 failed** in `682.37ms`, 0 memory issues (`.raven/chart-metal-review-r4.Yp2mCDEs/render-test-speed.log`) |
| Example build | `mise exec -- odin build odin/chart_view/example -vet -o:speed -out:$out/chart` | `1` | **FAIL (compile):** `adapter_test.odin(10:8) Error: 'runtime' declared but not used` (`.raven/chart-metal-review-r4.Yp2mCDEs/example-build.log`) |
| `mise run test:chart-painter` | Runs the exact 6 `odin test` commands above | **Blocked (fails)** | Fails on both `render_consumer` (5 test failures) and `example` (compile error) |
| Formal & replay | `Lifetime.lean`, `lifetime.qnt`, `replay/` | **Unchanged** | Files untouched since Round 3 green verification (`review-r3.md`) |
| `--smoke` & `mise run test` | Coordinator-only live GUI & suite checks | **Not run** | Deferred to coordinator; `example` binary currently does not compile (`R4-H1`) |

### Observed work-bound output (`test_work_is_bounded_by_the_visible_range`)
Zero optimization regression relative to Round 3:
- `-o:none` (`.raven/chart-metal-review-r4.Yp2mCDEs/render-test-none.log`):
  - `1000 rows:   rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=755250, sprite_high=7, cold_calls=151`
  - `100000 rows: rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=679667, sprite_high=7, cold_calls=151`
- `-o:speed` (`.raven/chart-metal-review-r4.Yp2mCDEs/render-test-speed.log`):
  - `1000 rows:   rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=107917, sprite_high=7, cold_calls=151`
  - `100000 rows: rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=86625, sprite_high=7, cold_calls=151`

---

## Round 3 findings disposition

| R3 ID | Status | Verified details |
| --- | --- | --- |
| **R3-H1** | **Partly verified — 7/12 pass, 5/12 fail** | All 12 acceptance-matrix probes were implemented in `tests/render_consumer/acceptance_test.odin`. 7 pass cleanly at 1× and 2× in both `-o:none` and `-o:speed`; 5 fail due to test-probe errors (**R4-H2**). |
| **R3-M1** | **Code fixed, tests blocked from compiling** | `example/adapter.odin:274-277,303,308,317` properly propagates `out.failed` and clears `hot`/`press` on `.Leave` in `adapter_check_measure`. However, `adapter_test.odin:10` fails `-vet` compilation (**R4-H1**), so `adapter_failure_test.odin` has not run yet and also has test-design issues (**R4-M1**). |
| **R3-M2** | **Partly done — needs post-fix refresh** | `metal_notes/design.md:260-261` tamper comment is fixed. `implementation.md` and `tests.md` still record Round 4 as uncompiled/unrun and `tests.md:76-80` keeps stale `.raven/chart-metal-r2/` paths (**R4-M2**). |
| **R3-L1** | **Deferred (still open, Low)** | `diff_outside` in `render_test.odin:300` (2 px pad) and `smoke.odin:217-227` fixed `.Click` point were left unchanged; new probes use `diff_outside_px` (1 px pad in scroll tests, 2 px pad in lines 437 and 498). |

---

## Actionable findings

### High (compile blocker and failing acceptance tests)

1. **R4-H1 — Unused `import "base:runtime"` breaks `-vet` compilation of `odin/chart_view/example` (`odin/chart_view/example/adapter_test.odin:10`)**
   - **Observed error:** `adapter_test.odin(10:8) Error: 'runtime' declared but not used` on `odin test odin/chart_view/example -vet` (both `-o:none` and `-o:speed`) and `odin build odin/chart_view/example -vet -o:speed` (Odin compiles all `.odin` files in the package directory during `odin build`).
   - **Why:** `fixture` on line 17 infers `alloc`'s type from `alloc := context.allocator`, so `runtime` is never referenced in `adapter_test.odin`.
   - **Action:** Remove `import "base:runtime"` from `odin/chart_view/example/adapter_test.odin:10`, then compile and run both `odin test odin/chart_view/example -vet` (`-o:none` and `-o:speed`) and `odin build odin/chart_view/example -vet -o:speed` + `otool -L`.

2. **R4-H2 — 5 failing probes in `odin/chart_view/tests/render_consumer/acceptance_test.odin` (all test-probe bugs, zero painter regressions)**
   All 5 failures reproduce identically in `-o:none` and `-o:speed`:
   - **2a. Translucent `tooltip_bg` vs single-point `bgp` (`test_tooltip_rows_only_scroll:250-251`, `test_tooltip_whole_panel_scroll:291-294`, `test_narrow_stacked_total_wraps_inside_panel:491`):**
     - **Observed failures:**
       - `test_tooltip_rows_only_scroll`: header/window gap `ink(..., bgp)` got `193` (1×) and `1148` (2×) in dark theme (identical for `a` and `b`; all pinned/moved `diff_box` and `diff_outside_px` checks passed).
       - `test_tooltip_whole_panel_scroll`: all four padding/slack strips got `500/115/295/336` (1×) and `2010/484/1230/1568` (2×) in dark theme (identical for `a` and `b`; all move and `diff_outside_px` checks passed).
       - `test_narrow_stacked_total_wraps_inside_panel`: right padding strip got `450` (1×) and `1980` (2×) (left/top/bottom strips, wrapped total ink, and `diff_outside_px` all passed; zero `Wrap_Mismatch`).
     - **Root cause:** `th.tooltip_bg` is intentionally translucent (`Hsla{0.62, 0.12, 0.19, 0.92}` in dark, `Hsla{0, 0, 1, 0.94}` in light; `interaction/theme.odin:71,90`). In dark theme, a bright series bar behind the 92%-opaque panel shifts the composited background by `0.08 × ~213 ≈ 17` levels, exceeding `ink`'s tolerance of `12` relative to a single point `bgp := pixel(img, bx + 5, by + bh / 2, scale)`. (In light theme `0.06 × ~110 ≈ 7 <= 12`, which is why only dark failed.) Meanwhile `draw_chart.odin:226,248,253` strictly clips all inner tooltip draws to `[x0, x0 + iw]` and `scroll_avail`.
     - **Action:** Render an unhovered `base` image before hovering (as `test_tooltip_crosses_plot_and_axes` and `test_narrow_stacked_total_wraps_inside_panel` already do) and add a helper `panel_ink(img, base, bg_color, x0, y0, x1, y1, scale, tol)` that counts pixels where `color_differs(pixel(img, x, y), blend8(pixel(base, x, y), bg_color), tol)` (e.g. `tol = 6`). Use `panel_ink` for all panel padding/gap/slack zero-ink checks in `test_tooltip_rows_only_scroll`, `test_tooltip_whole_panel_scroll`, and `test_narrow_stacked_total_wraps_inside_panel`. Also add a footer-visibility check at `max_travel` in `test_tooltip_whole_panel_scroll` so header, rows, and footer movement are all verified.
   - **2b. Fixture chart taller than `H` (`test_tooltip_crosses_plot_and_axes:412-421`):**
     - **Observed failure:** `expected sc3.tooltip.active && f64(sc3.tooltip.bounds.y) + f64(sc3.tooltip.bounds.height) < H to be true` — returned early before verifying corners or `diff_outside_px`.
     - **Root cause:** `fixture_init` sets `bounds = {10, 40, W - 20, 200}` and `cfg.height = 200` on a `H = 260` target. `layout_compute` (`interaction/layout.odin:74,257,270`) yields `leg_bottom = 40 + 200 + 24 = 264 > H`, so `py + ph = leg_bottom + 6 = 270 >= H`.
     - **Action:** Shorten the chart inside `test_tooltip_crosses_plot_and_axes` (e.g., `cfg.height = 140` and `ci.chart_set_bounds(&f.chart, {10, 20, W - 20, 140}, {W, H})`) so `leg_bottom + 6 ≈ 190 < H (260)` and the corner compositing + `diff_outside_px` assertions actually execute.
   - **2c. Center text and cap geometry under clamped stroke (`test_donut_partial_clamped_stroke:913-936`):**
     - **Observed failures:**
       - `tiny hole` at `(70.2, 70.2)` returned `[137, 138, 140]` (1×) / `[127, 128, 131]` (2×) instead of `DARK_BG` `[25, 27, 31]` for all 3 caps.
       - `track top-left` at `(52.3, 52.3)` and `track bottom-right` at `(87.7, 87.7)` returned `DONUT_ARC` `[242, 150, 13]` instead of `GAUGE_TRACK` `[92, 100, 112]` for `.Square` and `.Round` caps at 1× and 2× (while `.Butt`, `(87.7, 52.3)`, `(52.3, 87.7)`, all 4 `.Butt` flat-cut probes, and all 4 outside-box zero-ink checks passed!).
     - **Root cause:**
       1. `donut_with(0.25, 100, 1000, line_cap)` renders `"25%"` centered directly over `(70, 70)`, completely covering the 2 pt center hole `[68, 72]`.
       2. With `size = 100`, clamped `stroke = 48` (`h = 24`), `radius = 26`, center `(70, 70)`: the noon centerline is `(70, 44)` and the 3 o'clock centerline is `(96, 70)`. Both `.Square` (extending `24 pt` to `x = 46` / `y = 94`) and `.Round` (radius `24`, distance `19.55 < 24` to `(52.3, 52.3)` and `(87.7, 87.7)`) *legitimately* cover `(52.3, 52.3)` and `(87.7, 87.7)`.
     - **Action:**
       1. For the 2 pt hole probe at `(70.2, 70.2)`, set `d.value_color.a = 0` (or test both with transparent text for the hole check and normal text for the full draw) so the annulus hole itself is probed rather than the `"25%"` glyph.
       2. For `.Butt`, keep `(52.3, 52.3)` and `(87.7, 87.7)` as track probes. For `.Square` and `.Round`, assert `(52.3, 52.3)` and `(87.7, 87.7)` are `arc` (proving the clamped caps extend past noon / 3 o'clock!) and probe track safely outside the caps — e.g. `(36, 65)` (left, `x < 46`, distance `39.9 > 24` from noon cap) and `(75, 104)` (bottom, `y > 94`, distance `39.9 > 24` from 3 o'clock cap) in addition to `(52.3, 87.7)`.

---

### Medium (test strength and documentation)

3. **R4-M1 — `example/adapter_failure_test.odin` pre-warms tooltip buffers before arming the countdown allocator and misses R3-M1 branches (`odin/chart_view/example/adapter_failure_test.odin:47-96`)**
   - **Detail:**
     - On line 63, `_ = ptr_at(&a, .Move, x0, y0)` performs a full hover *before* arming `cd` on line 65. That initial hover grows `c.tt_rows`, `c.tt_widths`, `c.tt_lines`, and `c.arena` (`interaction/tooltip.odin:36-42`), so the subsequent armed `ptr_at(&a, kind, x1, y1)` on line 66 may make **zero** allocations on `.Move`/`.Enter` (causing the sweep to fail its non-vacuous guard or miss the tooltip-allocation failure path), and `.Leave` on a valid scene never allocates at all.
     - Neither the over-control `.Move` (`adapter.odin:304-310`), nor `adapter_pointer` preflight failure (`st != .Ok`, `adapter.odin:264-271`), nor `.Leave` hitting `adapter_check_measure` (`adapter.odin:273-278`, where `test_leave_releases_controls` only tests a normal `.Leave` without a latched measurement failure) is tested.
   - **Action:**
     - For `.Move` and `.Enter` in `test_pointer_failure_propagates`, omit the pre-warming hover (line 63) so the armed call is the *first* hover after `sc, _ := ci.chart_scene(&c)` (preflight succeeds with 0 allocations; `ci.chart_dispatch` allocates `c.tt_rows`/`c.tt_widths`/`c.tt_lines` and hits `cd`), and assert `failed_seen > 0` for `.Move` and `.Enter` individually.
     - Add focused checks exercising: (a) `.Move` over a control and `.Leave` when `ci.chart_scene` fails in preflight (e.g., after invalidating the scene via `chart_set_bounds` / `chart_set_data` with a failing allocator, verifying `out.failed == true`, `a.errors` incremented, and `a.hot`/`a.press` cleared on `.Leave`), and (b) `.Leave` clearing `a.hot` and `a.press` when `adapter_check_measure` triggers (`cv.painter_measure_failed` latched, or an equivalent failing-measurer hook if `Painter` is attached).

4. **R4-M2 — Refresh `metal_notes/implementation.md` and `metal_notes/tests.md` after Round 5 verification**
   - **Detail:** `metal_notes/implementation.md:3-8` and `metal_notes/tests.md:3-4,35` state Round 4 is uncompiled/unrun, and `metal_notes/tests.md:76-80` still references `.raven/chart-metal-r2/`.
   - **Action:** Update both files with the actual verified test counts (`12` root, `19+` example, `27` render_consumer) and updated command paths once R4-H1, R4-H2, and R4-M1 pass cleanly in both `-o:none` and `-o:speed`.

---

### Low (optional polish)

5. **R4-L1 — Minor probe and smoke hardening**
   - `acceptance_test.odin:536-558` (`test_stack_fractional_ends`): track `left_straddle` and `right_straddle` separately so `at_latest == true` explicitly asserts `left_straddle >= 1` and `at_latest == false` asserts `right_straddle >= 1`.
   - `acceptance_test.odin:437,498`: tighten `diff_outside_px(..., 2)` pad from `2` to `1` if green at 1× and 2× (consistent with lines 254 and 298).
   - Unchanged from R3-L1: `render_test.odin:300` (`diff_outside` 2 px pad vs 1 px) and `example/smoke.odin:217-227` (guarding `.Click` against tooltip overlap).
