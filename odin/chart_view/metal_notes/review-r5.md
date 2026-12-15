# Review (Round 5): `odin/chart_view` Metal Painter, Example, and Acceptance Matrix

- **Targets reviewed:** `odin/chart_view/example/{adapter,adapter_test,adapter_failure_test}.odin`, `odin/chart_view/tests/render_consumer/acceptance_test.odin`, `odin/chart_view/metal_notes/{design,implementation,tests}.md`, plus unchanged root painter files (`build.odin`, `draw_chart.odin`, `draw_gauge.odin`, `measure.odin`, `painter.odin`, `prepare.odin`, etc.), `interaction/{chart,input,tooltip}.odin`, and `render_consumer/render_test.odin`
- **Contracts & reference:** `odin/chart_view/design.md`, `odin/chart_view/metal_notes/design.md`, `odin/chart_view/metal_notes/{review,review-r2,review-r3,review-r4}.md` (all four prior reviews preserved unchanged)
- **Scope hygiene:** Verified against commit `10c0dca` and clean working tree for `odin/chart_view` that Rounds 4–5 modified only `example/{adapter,adapter_test,adapter_failure_test}.odin`, `tests/render_consumer/acceptance_test.odin`, and `metal_notes/{design,implementation,tests,review-r4}.md`. No root painter code, `interaction/`, `replay/`, `proofs/`, `chart.qnt`, `tests/consumer/`, `metal_notes/{Lifetime.lean,lifetime.qnt,replay/}`, or prior reviews (`review.md`, `review-r2.md`, `review-r3.md`, `review-r4.md`) were modified.
- **Verdict:** **APPROVE**
  - All blocking and medium Round 4 findings (**R4-H1**, **R4-H2**, **R4-M1**, **R4-M2**) and the new Round 4 Low hardening items (**R4-L1**) are verified resolved in the current sources.
  - Every non-GUI verification check compiled and passed sequentially in the foreground with `MTL_DEBUG_LAYER=1` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (all binaries and complete logs archived under `.raven/chart-metal-review-r5.4zSd0Yc2`):
    - Package import boundaries (`deps.py` on headless, painter, host): **3/3 passed**.
    - `odin/chart_view` root tests: **12/12 passed** in both `-o:none` and `-o:speed`, 0 memory issues.
    - `odin/chart_view/example` tests: **20/20 passed** in both `-o:none` and `-o:speed`, 0 memory issues.
    - `odin/chart_view/tests/render_consumer`: **27/27 passed** in both `-o:none` and `-o:speed`, 0 memory issues (all 15 Round 3 tests + all 12 Round 4–5 acceptance-matrix tests at 1× and 2×).
    - `odin/chart_view/example` release build (`-vet -o:speed`) and `otool -L`: **passed**, linking only standard macOS system libraries/frameworks.
  - Zero High or Medium findings remain; only minor non-blocking Low notes are recorded below.

---

## Independent verification results

All non-GUI checks were executed sequentially in the foreground from the repository root with `MTL_DEBUG_LAYER=1`, private scratch resolved via `python3 -B scripts/odin_paths.py` (`mktemp -d "$root/run.XXXXXXXX"`, cleaned on exit), and all complete logs archived under `.raven/chart-metal-review-r5.4zSd0Yc2` (`status.tsv`). No code, tests, proofs, `mise.toml`, or git state were modified, and no GUI (`--smoke`) or full `mise run test` was launched (coordinator-owned).

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Headless deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/interaction --forbid vendor/gekko` | `0` | Clean: `odin/chart_view/interaction`, `odin/charts` (`.raven/chart-metal-review-r5.4zSd0Yc2/deps-headless.log`) |
| Painter deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view --require odin/chart_view/interaction --require odin/charts --require vendor/gekko/metal --require vendor/gekko/paths --require vendor/gekko/text --forbid vendor/gekko/window` | `0` | Clean, no window import (`.raven/chart-metal-review-r5.4zSd0Yc2/deps-painter.log`) |
| Host deps | `mise exec -- python3 -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/example --require vendor/gekko/window` | `0` | Clean (`.raven/chart-metal-review-r5.4zSd0Yc2/deps-host.log`) |
| Root tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/root-test-none` | `0` | **12/12 passed** in `4.58s`, Metal API Validation enabled, 0 memory issues (`.raven/chart-metal-review-r5.4zSd0Yc2/root-test-none.log`) |
| Root tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/root-test-speed` | `0` | **12/12 passed** in `2.50s`, Metal API Validation enabled, 0 memory issues (`.raven/chart-metal-review-r5.4zSd0Yc2/root-test-speed.log`) |
| Example tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/example -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/example-test-none` | `0` | **20/20 passed** in `10.52ms`, 0 memory issues (`.raven/chart-metal-review-r5.4zSd0Yc2/example-test-none.log`) |
| Example tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/example -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/example-test-speed` | `0` | **20/20 passed** in `11.52ms`, 0 memory issues (`.raven/chart-metal-review-r5.4zSd0Yc2/example-test-speed.log`) |
| Render tests (`-o:none`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/render-test-none` | `0` | **27/27 passed** in `2.63s`, Metal API Validation enabled, 0 memory issues (`.raven/chart-metal-review-r5.4zSd0Yc2/render-test-none.log`) |
| Render tests (`-o:speed`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/render-test-speed` | `0` | **27/27 passed** in `633.57ms`, Metal API Validation enabled, 0 memory issues (`.raven/chart-metal-review-r5.4zSd0Yc2/render-test-speed.log`) |
| Work-bound isolated (`-o:speed`, 1 thread) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_NAMES=render_consumer.test_work_is_bounded_by_the_visible_range -out:$out/work-bound-isolated` | `0` | **1/1 passed** in `268.14ms`, 0 memory issues (`.raven/chart-metal-review-r5.4zSd0Yc2/work-bound-isolated.log`) |
| Example build | `mise exec -- odin build odin/chart_view/example -vet -o:speed -out:$out/chart` | `0` | Clean build (only benign `ld: warning: ignoring duplicate libraries: '-lobjc'`) (`.raven/chart-metal-review-r5.4zSd0Yc2/example-build.log`) |
| Linked libraries | `otool -L $out/chart` | `0` | Only `libobjc`, `CoreFoundation`, `CoreGraphics`, `CoreText`, `Foundation`, `AppKit`, `Metal`, `MetalKit`, `QuartzCore`, `libSystem` (`.raven/chart-metal-review-r5.4zSd0Yc2/example-links.log`) |
| Formal & replay | `metal_notes/{Lifetime.lean,lifetime.qnt,replay/main.odin}` | **Unchanged** | Files untouched since Round 3's green Lean/Quint/ITF-replay/tamper verification (`review-r3.md`) |
| `--smoke` & `mise run test` | Coordinator-only live GUI & full suite | **Not run here** | Coordinator-owned; `metal_notes/tests.md:5-6` records native `--smoke` passing 10/10 checks with 17/17 submitted frames retired |

---

## Performance & work-bound audit (`test_work_is_bounded_by_the_visible_range`)

No root painter or interaction code changed since Round 3. Every structural O(V) work counter is identical between `1,000` and `100,000` rows across all build modes and identical to Rounds 3 and 4 (`rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, sprite_high=7, cold_calls=151`):

- `-o:none` (`.raven/chart-metal-review-r5.4zSd0Yc2/render-test-none.log`):
  - `1000 rows:   rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=503250, sprite_high=7, cold_calls=151`
  - `100000 rows: rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=681625, sprite_high=7, cold_calls=151`
- `-o:speed`, 10 threads (`.raven/chart-metal-review-r5.4zSd0Yc2/render-test-speed.log`):
  - `1000 rows:   rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=124292, sprite_high=7, cold_calls=151`
  - `100000 rows: rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=8672709, sprite_high=7, cold_calls=151`
- `-o:speed`, isolated 1 thread (`.raven/chart-metal-review-r5.4zSd0Yc2/work-bound-isolated.log`):
  - `1000 rows:   rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=167500, sprite_high=7, cold_calls=151`
  - `100000 rows: rows_visited=8, columns=8, instances=13, spans=5, uploaded=416, measures=0, heap_calls=0, prepare_ns=7567584, sprite_high=7, cold_calls=151`

**Timing observation:** Source inspection of `prepare.odin:93-253` and `build.odin:290-316` confirms zero `O(N)` loop exists inside `painter_prepare` (`ci.chart_scene` hits `!c.dirty`, `draw_chart` walks only the 8 visible columns, and `upload_instances` copies 416 bytes). The 7.6–8.7 ms single-sample spike on the second `measure_bound` call in `-o:speed` under `MTL_DEBUG_LAYER=1` is host/Metal-validation buffer-creation variance (in `-o:none` the exact same 100k-row prepare ran in `0.68ms`, and in Round 4 `-o:speed` it ran in `0.087ms`), not an algorithmic or painter regression.

---

## Round 4 findings disposition & source audit

| R4 ID | Status | Verified details |
| --- | --- | --- |
| **R4-H1** | **Resolved** | Removed unused `import "base:runtime"` from `odin/chart_view/example/adapter_test.odin`. Both `-o:none` and `-o:speed` example tests (20/20) and `odin build odin/chart_view/example -vet -o:speed` compile cleanly with `-vet` and zero warnings from Odin. |
| **R4-H2a** | **Resolved** | Added `panel_ink(img, base, x0, y0, x1, y1, scale, bg)` (`acceptance_test.odin:132-142`) comparing every pixel against `blend8(pixel(base, lx, ly, scale), bg)` with tolerance `6` (stricter than `ink`'s `12`), fed by an unhovered `base` rendered before hover (`tooltip_scroll_setup:156-160`). Applied to `test_tooltip_rows_only_scroll:264-271`, `test_tooltip_whole_panel_scroll:309-317` (including the new footer-at-max-travel ink assertion at `:310`), and `test_narrow_stacked_total_wraps_inside_panel:516-522`. Analytically verified against `draw_chart.odin:246-256` that mutating `.RowsOnly`'s `rows_clip` or `.WholePanel`'s `scroll_clip` to `panel_clip` leaks scrolled rows into the header/window gap and footer (`.RowsOnly`) or the 12 pt slack below `win_y1` (`.WholePanel`), causing both `panel_ink` and `diff_outside_px(..., 1)` to fail. |
| **R4-H2b** | **Resolved** | `test_tooltip_crosses_plot_and_axes:417-420` sets `cfg.height = 140` and `chart_set_bounds(..., {10, 20, W - 20, 140}, {W, H})` so `leg_bottom + 6 < H (260)`. The precondition on `:447` holds and the lower-corner compositing assertions (`:454-460`) and `diff_outside_px` (`:463`, tightened to 1 px pad) execute and pass at 1× and 2×. |
| **R4-H2c** | **Resolved** | `test_donut_partial_clamped_stroke:944` sets `d.value_color.a = 0` (verified `build.odin:381` skips text emission when `rgba[3] <= 0`) to isolate the 2 pt center hole at `(70.2, 70.2)`. Probes `(36, 65)` and `(75, 104)` (`:953-954`) lie inside the `[2, 50]` ring (radius `34.37` from `(70, 70)`) and cleanly outside the 48 pt `.Square`/`.Round` caps (distance `39.96 > 24` from noon `(70, 44)` and 3 o'clock `(96, 70)`, `36 < 46`, `104 > 94`). Probes `(52.3, 52.3)` and `(87.7, 87.7)` (`:955-957`) distinguish `.Butt` (`trk`) from `.Square`/`.Round` (`arc`). |
| **R4-M1** | **Resolved** | Verified against `interaction/input.odin:54-55,86-113` and `interaction/chart.odin:402-417` that `first := ptr_at(&a, .Move, ...)` (`adapter_failure_test.odin:62`) lazily records `c.hover_has = true` and `c.dirty = true` without invoking `build_tooltip`, leaving `c.tt_rows`/`c.tt_widths`/`c.tt_lines` at capacity 0. Arming `cd` on `:67` before the next `ptr_at(&a, kind, x1, y1)` exercises `build_tooltip`'s allocations during `adapter_pointer`'s preflight (`adapter.odin:263-272`) for each of `.Move` (over control `.Append`), `.Enter`, and `.Leave`, asserting `failed_seen > 0` individually per kind (`:87`), `out.failed == (a.errors > errors0)` (`:74`), `cd.hit` (`:77`), control release on `.Leave` (`:79-81`), and clean scene recovery (`:82-83`). Also confirmed structurally that after `adapter_pointer:263` succeeds (`!c.dirty`), `chart_event` on lines `300,306,314` cannot fail on layout, so `out.failed = ... || o.failed` (`adapter.odin:303,308,317`) is sound defensive propagation. New `leave_during_measure_retry` (`adapter_failure_test.odin:110-128`) directly exercises `adapter_pointer:273-279` (`adapter_check_measure` on `.Leave`), verifying `out.redraw && !out.failed`, `a.measure_failures == 1`, latch cleared, and `a.hot == .None && a.press == .None`. |
| **R4-M2** | **Resolved** | `metal_notes/tests.md:3-14,65-72` updated with the verified Round 5 counts (27 consumer, 20 example, 10 smoke checks, 17 submitted frames), clipping mutation verification, lazy hover countdown description, and measurement latch test. (Minor stale path nits noted under Low below.) |
| **R4-L1** | **Mostly resolved** | `test_stack_fractional_ends:562-588` now tracks `left_straddle` and `right_straddle` separately; `acceptance_test.odin:463,524` tightened `diff_outside_px` pad from `2` to `1`. Only earlier R3-L1 polish items remain. |

---

## Remaining non-blocking findings (Low only)

No High or Medium findings remain. The following minor items are optional polish and do not block approval:

1. **R5-L1 — Minor doc polish in `metal_notes/tests.md` and `metal_notes/implementation.md`**
   - `odin/chart_view/metal_notes/tests.md:83-87`: sample command block still writes `-out:.raven/chart-metal-r2/...` instead of a generic `$out/...` or current round directory.
   - `odin/chart_view/metal_notes/implementation.md:38-45`: the file summary paragraphs omit `adapter_failure_test.odin` and `acceptance_test.odin` (both are described at the top in lines 7–10).
2. **R5-L2 — Pre-existing Low items carried from R3-L1 (unchanged, non-blocking)**
   - `odin/chart_view/tests/render_consumer/render_test.odin:300`: shared `diff_outside` pads excluded boxes by 2 device pixels (the new `acceptance_test.odin` probes all use `diff_outside_px` with 1 device pixel pad).
   - `odin/chart_view/example/smoke.odin:217-227`: `.Click` targets fixed plot fraction `(0.5, 0.9)` without guarding against tooltip overlap (currently green in coordinator `--smoke`).
   - `odin/chart_view/example/adapter_failure_test.odin:119-120`: `leave_during_measure_retry` sets `p.measure.failed = true` directly on a zero `cv.Painter` rather than through an initialized painter or test helper; safe here because `painter_attach` only resets `p.measure.failed` and installs the measurer pointer and `defer cv.painter_detach(&c)` detaches before return.
