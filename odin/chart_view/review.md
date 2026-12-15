# Review: `odin/chart_view`

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` — all eight archived files under `.raven/chart-reference/crates/emaki-gpui/src/kit/charts/{mod,math,palette,donut_gauge,quota_bar,stacked_bar,stacked_bar_pan,stacked_bar_tooltip}.rs`
- **Targets reviewed:** `odin/chart_view/{design,implementation,tests}.md`, `odin/chart_view/interaction/{palette,theme,gauge,types,pan,chart,text,layout,tooltip,input,pan_test}.odin`, `odin/chart_view/proofs/Chart.lean`, `odin/chart_view/chart.qnt`, `odin/chart_view/tests/consumer/consumer_test.odin`
- **Verdict:** **REJECT (CHANGES REQUESTED)**
  - **Incomplete deliverables:** Four required subpackages do not exist yet — Darwin Metal painter (`odin/chart_view/*.odin`), Gekko macOS host with `--smoke` (`odin/chart_view/example/`), Quint ITF replay and tamper tests (`odin/chart_view/replay/`), and offscreen Metal 1×/2× pixel tests (`odin/chart_view/tests/render_consumer/`).
  - **Failing tests & real headless defects:** `odin/chart_view/tests/consumer` fails `4/28` tests in both debug and `-o:speed`. Triage separates real `interaction/` bugs (`chart_dispatch` swallowing `chart_prepare` failures and blocking capture termination on `Cancel`/`Up`; `chart_config()` wiping `empty_label`/`total_label` on read-modify-write; `chart_set_data`/`chart_set_bounds` deferring offset clamp and diverging from both Rust and `chart.qnt`; missing `chart_legend_press` and non-preparing scene accessors) from test defects (`consumer_test.odin` one-shot `Fail_Nth`, 3-byte truncation of 6-byte `"なし"`, and `899.5` repin expectation).
  - **Verified green today:** `interaction/` compiles cleanly under `-vet`, satisfies the headless dependency closure (`odin/charts` only), passes all `8/8` internal tests (`pan_test.odin`) and `24/28` consumer tests (including `chart_set_data` allocation rollback and 1,000-vs-100,000 work bounds), matches `palette.rs` bit-for-bit across an independent `339`-case Rust-vs-Odin differential oracle, passes `proofs/Chart.lean` Raven prove and axiom audit (`57` declarations, `47` theorems, clean axioms), and passes `chart.qnt` typecheck, `7/7` named runs (7 nonempty ITF traces), and `1,000×60` sampled invariant checks.

---

## Independent verification results

All commands were executed sequentially in the foreground from the repository root with complete logs saved under `/Users/taco/gits/tacogips/emaki/.raven/chart-view-review.WoXy9Jhm` (summary table: `status.tsv`). No production code, tests, proofs, `mise.toml`, vendors, siblings, or git state were modified.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Headless deps | `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/interaction --require odin/charts --forbid vendor/gekko --forbid vendor/raven` | `0` | Only `odin/chart_view/interaction` and `odin/charts` (`.raven/chart-view-review.WoXy9Jhm/headless-deps.log`) |
| `interaction` check | `mise exec -- odin check odin/chart_view/interaction -vet -no-entry-point` | `0` | Clean, 0 warnings/errors (`.raven/chart-view-review.WoXy9Jhm/interaction-check.log`) |
| `interaction` tests | `mise exec -- odin test odin/chart_view/interaction -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-view-review.WoXy9Jhm/interaction-test` | `0` | **8/8 passed**, 0 memory issues (`.raven/chart-view-review.WoXy9Jhm/interaction-test.log`) |
| `interaction` speed | `mise exec -- odin test odin/chart_view/interaction -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-view-review.WoXy9Jhm/interaction-speed` | `0` | **8/8 passed**, 0 memory issues (`.raven/chart-view-review.WoXy9Jhm/interaction-speed.log`) |
| `consumer` tests | `mise exec -- odin test odin/chart_view/tests/consumer -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-view-review.WoXy9Jhm/consumer-test` | `1` | **24/28 passed, 4 failed**, 0 memory leaks (`.raven/chart-view-review.WoXy9Jhm/consumer-test.log`) |
| `consumer` speed | `mise exec -- odin test odin/chart_view/tests/consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-view-review.WoXy9Jhm/consumer-speed` | `1` | **24/28 passed, 4 failed** (same 4) (`.raven/chart-view-review.WoXy9Jhm/consumer-speed.log`) |
| Lean prove | `mise exec -- .raven/raven lean prove odin/chart_view/proofs/Chart.lean` | `0` | `57 declarations, 47 theorems`, standard axioms only (`.raven/chart-view-review.WoXy9Jhm/lean-prove.log`) |
| Lean audit | `mise exec -- .raven/raven lean audit odin/chart_view/proofs/Chart.lean` | `0` | `only propext/Classical.choice/Quot.sound` (`.raven/chart-view-review.WoXy9Jhm/lean-audit.log`) |
| Quint check | `mise exec -- .raven/raven quint check odin/chart_view/chart.qnt` | `0` | Clean (`.raven/chart-view-review.WoXy9Jhm/quint-check.log`) |
| Quint named runs | `mise exec -- quint test odin/chart_view/chart.qnt --main chart --match '_run$' --backend typescript --seed=12345 --out-itf .raven/chart-view-review.WoXy9Jhm/{test}.itf.json` | `0` | **7/7 passed** (`refresh`, `pin`, `hover`, `click`, `edge`, `cancel`, `tooltip`); 7 nonempty `.itf.json` files (8.5–15.5 KiB) (`.raven/chart-view-review.WoXy9Jhm/quint-named.log`) |
| Quint sampled | `mise exec -- quint run odin/chart_view/chart.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | No violation across 1,000 traces × 60 steps (`.raven/chart-view-review.WoXy9Jhm/quint-sampled.log`) |
| Palette Rust-vs-Odin oracle | Standalone `rustc` (`palette.rs` functions) vs `odin` (`interaction/palette.odin`) diff | `0` | **339/339 exact bit-for-bit matches** (`u64` hashes, family strings, `u32` IEEE-754 HSLA bits) (`.raven/chart-view-review.WoXy9Jhm/palette-diff.log`) |
| Painter, replay, example, Metal 1×/2×, `--smoke` | `design.md` handoff checks | **N/A** | Not runnable — packages `odin/chart_view/*.odin`, `replay/`, `example/`, and `tests/render_consumer/` are absent |

---

## Independent audit summary

### 1. Functional parity against all 8 archived Rust files
- **`mod.rs` ↔ `interaction/theme.odin`:** All `ThresholdPalette`, `ChartTheme::dark`, `ChartTheme::light`, and `ChartTheme::from_bento` (`theme_from_plain`) HSLA tokens and caution lightness averaging match the baseline exactly.
- **`math.rs` ↔ `odin/charts`:** Composed cleanly via `import charts "../../charts"`.
- **`palette.rs` ↔ `interaction/palette.odin`:** Exact bit-for-bit parity verified by the 339-case differential oracle across empty strings, ASCII and U+3000 whitespace, Japanese slash/dash keys, all 9 vendor families and prefix/substring rules, mixed-case custom slash vendors, fallback splits on `-`/`_`/`:`, both polarities, hue wrap, extreme `lightness_shift`, and valid/invalid hex inputs.
- **`donut_gauge.rs` & `quota_bar.rs` ↔ `interaction/gauge.odin`:** Value models, defaults, threshold priority, mode inversion, and ties-to-even percent rounding match; direct-field unsanitized input safety has a small gap (Finding H5), and all Metal drawing/layout is unimplemented (Finding B1).
- **`stacked_bar.rs`, `stacked_bar_pan.rs`, `stacked_bar_tooltip.rs` ↔ `interaction/{chart,layout,tooltip,pan,input,text}.odin`:** Windowed summary-row scaling, visible-only X-label measurement, hover dedup, tooltip two-pass sizing/bridge/panel occlusion, wrapped legend layout, and primary-button 3-point click-slop / drag / edge-pan semantics match `design.md` except for the concrete defects in Findings H1–H4.

### 2. Proof and model correspondence
- **`proofs/Chart.lean`:** Cleanly proved and audited (`0` `sorry`/`admit`/axioms). `resolve`, `wheel`, `drag`, `repin`, `edgeLeft`/`edgeRight`, `range_iff`, `end_le_count`, `first_valid`, `rebase_bounds`, and `range_valid` correspond closely to `pan.odin`, `layout.odin`, and `input.odin`. Minor gaps: `half_witness` doubles an already-integral offset (`500`) rather than testing a true half-point (`39.5` → `79`), and `repin` is fixed at `≤ 1` rather than scaled when lengths double (Finding M5).
- **`chart.qnt`:** Typechecks, passes all 7 named runs and 1,000×60 invariant samples, and its fixture geometry (`YW=48`, `PH=158`, `MINSLOT=40`, legend `[45i, 45i+33]×[186, 202]`, anchor `[60,80]×[20,120]`, panel `[100,160]×[20,120]`, bridge `[80,100]×[20,120]`) reconciles cleanly with `layout.odin`, `tooltip.odin`, and `odin/charts` — **except** for two real divergences with `interaction/` that replay will immediately hit: `chart_set_data`/`chart_set_bounds` not resolving `c.offset` immediately (Finding H3) and missing `chart_legend_press` getter (Finding M1). Also `chart.qnt` uses whole-point integers instead of half-points, hardcodes a single tooltip scroll cap `TMAX=20` instead of exercising both scroll modes, and omits the refresh visibility-reset rule from `safe` (Finding M4).

### 3. Ownership, allocators, overflow and package boundaries
- `interaction/` has clean dependency closure (`deps.py` exit `0`), staged copy-and-swap rollback in `chart_set_data` (verified leak-free across every allocation failure point), reverse-order idempotent `chart_destroy`, and caller-buffer independence.
- Gaps: `chart_dispatch` swallows `chart_prepare` allocation failures and leaves capture stuck on `Cancel`/`Up` (Finding H1); `Data` and `Viewport` are unnecessarily exported without `@(private)` (Finding L2); several mutators lack `c == nil || !c.ready` guards (Finding L3); `ensure_len`/`grow` collapses `.Overflow` into `.Allocation_Failed` (Finding L4).

---

## Actionable findings

### Blocker (missing required deliverables)

1. **B1 — Missing Darwin Metal painter package (`odin/chart_view/*.odin`)**
   - **Contract:** `design.md:18, 257-264`, prompt requirements (Gekko text/paths/metal primitives, contiguous instances, visible buckets only, Japanese support).
   - **Action:** Implement `package chart_view` under `odin/chart_view/` importing `interaction`, `../charts`, `vendor/gekko/text`, `vendor/gekko/paths`, and `vendor/gekko/metal` (forbidding `vendor/gekko/window`). Include CoreText/Gekko measurer wired into `interaction.Measurer`, bounded text sprite cache, contiguous quad/path batching in compositing order (grid, hover wash, rounded-top bars clipped to plot, reversed Y ticks, X labels, wrapped legend with `0.42` hidden opacity, tooltip last with `RowsOnly`/`WholePanel` clip), `Donut` and `Quota` drawing, and per-submission prepare/encode/retire lifecycle. Verify with `deps.py`.

2. **B2 — Missing Gekko macOS host example with finite `--smoke` (`odin/chart_view/example/`)**
   - **Contract:** `design.md:19, 249-274`.
   - **Action:** Build `odin/chart_view/example/` owning the chart, painter, Gekko window hooks, and injectable event adapter (shared with windowless tests). Demonstrate donut + quota gauges, scrollable stacked bar with Japanese labels, legend, Start/Latest controls, data refresh, theme toggle, click feedback, and coordinator-only `--smoke` (20s deadline, suppresses activation, exercises hover/toggle/click/wheel/drag/navigation/refresh/resize, verifies changed rendered revision and nonzero `submitted == finished == completed`, exits `0`/`1`/`2`). Verify `deps.py` and `otool -L`.

3. **B3 — Missing Quint ITF replay runner and tamper tests (`odin/chart_view/replay/`)**
   - **Contract:** `design.md:20, 302-312`.
   - **Action:** Implement `odin/chart_view/replay/` importing `interaction` and `vendor/raven/quint-odin` (forbidding `vendor/gekko`), decode only operation inputs, run all 7 named traces (`refresh`, `pin`, `hover`, `click`, `edge`, `cancel`, `tooltip`) and `raven quint test` (`100×60` seed `12345`), assert every modeled field and effect at `init` and each step with trace/step/field diagnostics, and add tests verifying deliberate initial and later expected-field tampering fails.

4. **B4 — Missing offscreen Metal pixel tests at 1× and 2× (`odin/chart_view/tests/render_consumer/`)**
   - **Contract:** `design.md:21, 324`.
   - **Action:** Add offscreen Metal tests at 1× and 2× scales using production prepare/encode into a private texture, blit readback, and `Completed` wait. Probe donut hole/arc/cap/seam, quota ends, stack order, top rounding, grid, axes, plot clip, hidden legend, tooltip occlusion, scrolled tooltip rows, and Japanese glyphs vs blank/missing-glyph controls.

---

### High (implementation bugs & failing tests)

5. **H1 — `chart_dispatch` swallows `chart_prepare` failures and can leave pointer capture stuck active (`odin/chart_view/interaction/input.odin:13-46`, `types.odin:181-185`)**
   - **Detail:** `chart_dispatch` unconditionally calls `chart_prepare(c)` first and returns `Result{}` on failure with no `Status` field. This caused **failures 38–41** in `test_allocation_sweep_every_failure_point_rolls_back_without_leaks` (`consumer_test.odin:1037`): `chart_dispatch(&c, Latest{})` failed inside `chart_prepare`, dropped `Latest{}`, returned silently, and the following `chart_prepare` succeeded because `Fail_Nth` was one-shot. Worse, if `c.dirty` is true while `c.cap.active` is true and `chart_prepare` fails on `Cancel` or `Up`, capture is never released, violating `design.md:197` ("Always release capture on termination").
   - **Action:**
     1. Add `status: Status` to `Result` (default `.Ok`) so allocation/overflow/too-large failures propagate out of `chart_dispatch`.
     2. Handle non-geometry termination/command events (`Cancel`, `Leave`, `Start`, `Latest`) without failing on `chart_prepare` — and on `Up` / `Move` when `chart_prepare` fails, still call `end_capture(c)` and clear `c.press_has` before returning `Result{status = st}` so capture can never get stuck.

6. **H2 — `chart_config()` returns blank `empty_label`/`total_label`, corrupting them on read-modify-write (`odin/chart_view/interaction/chart.odin:529-546`)**
   - **Detail:** `chart_set_config` copies `empty_label` and `total_label` into `c.cfg_text` and clears `c.cfg.empty_label = ""` / `c.cfg.total_label = ""`. `chart_config()` returns `c.cfg` directly, so the standard pattern `cfg := chart_config(&c); cfg.edge_pan_threshold = 0; chart_set_config(&c, cfg)` (already used in `consumer_test.odin:295-297`) silently overwrites `"No data"` and `"Total"` with `""`.
   - **Action:** Populate `out := c.cfg; out.empty_label = chart_empty_label(c); out.total_label = chart_total_label(c); return out` in `chart_config` (documented as view valid until next mutation; `chart_set_config` already stages into a new `text` buffer before deleting `c.cfg_text`, so self-aliasing is safe). Add a round-trip test.

7. **H3 — `chart_set_data`, `chart_set_bounds`, and `chart_set_config` do not immediately clamp `c.offset`, diverging from Rust and `chart.qnt` (`odin/chart_view/interaction/chart.odin:390-396, 488-504, 584-602`)**
   - **Detail:** `layout_changed` calls `revalidate_hover` but does not store `c.offset = compute_viewport(c).offset`. If an unpinned chart at `offset = 440` shrinks to `M = 100` (`chart_set_data` or `chart_set_bounds`) and then grows back to `M = 500` before `chart_prepare` runs, `c.offset` stays `440` instead of remaining clamped at `100`. Both `stacked_bar.rs:265` and `chart.qnt:117, 122` normalize `offset` immediately on refresh/resize.
   - **Action:** Update `c.offset = compute_viewport(c).offset` inside `layout_changed` (before `revalidate_hover`), and add a shrink-then-grow consumer test without an intervening `chart_prepare`.

8. **H4 — Fix the 3 test bugs and 1 API gap behind the remaining `consumer_test.odin` failures (`odin/chart_view/tests/consumer/consumer_test.odin:707, 840-844, 954, 1120-1131`, `interaction/layout.odin:47-53`)**
   - **Detail:**
     - `consumer_test.odin:707` (`test_import_is_independent_of_caller_buffers`): `make([]u8, 3)` silently truncates 6-byte UTF-8 `"なし"` to `"な"` before `chart_set_config` is even called.
     - `consumer_test.odin:840-844` (`test_windowed_layout_matches_full_layout_with_offscreen_peak`): with `M = 900`, `off = 899.5` is within `PIN_EPSILON = 1.0`, so `Wheel` repins to `900`, contradicting `expect_value(..., 899.5)`.
     - `consumer_test.odin:954, 1120-1131` (`test_allocation_failure_in_prepare_publishes_no_scene_and_retries`): `Fail_Nth` fails only `f.count == f.fail_at` (one-shot), and `chart_scene` / `chart_hit_test` / `chart_dispatch` all re-run `chart_prepare`, which succeeds on retry. Additionally, `interaction/` provides no non-preparing scene getter to inspect the invalidated scene directly.
   - **Action:**
     1. Allocate `make([]u8, len("なし"))` at `consumer_test.odin:707`.
     2. Test `898.5` for an unpinned near-end fractional offset (and optionally assert `899.5` repins to `900` with `chart_pinned(&c) == true`).
     3. Expose a read-only `chart_current_scene(c: ^Chart) -> ^Scene` (does not call `chart_prepare`), and add a persistent-failure mode (`f.count >= f.fail_at`) in `Fail_Nth` when verifying that subsequent `chart_hit_test` / `chart_dispatch` calls stay inert while OOM persists, before clearing `fail_at = 0` and retrying.
     4. Update `full_script` (`consumer_test.odin:983-1014`) to check `Result.status` from every `chart_dispatch` once H1 is fixed.

9. **H5 — `donut_text` / `quota_text` / `hsla_to_rgba` do not guard non-finite or out-of-range struct fields (`odin/chart_view/interaction/gauge.odin:114-123, 154-159, 218-223`, `palette.odin:371-399`)**
   - **Detail:** `round_half_even` casts `int(math.floor(f64(v)))` without checking finiteness; if a caller mutates public `Donut.fraction` or `Quota.percent` to `NaN`/`+Inf`/negative, `int(fl)` is undefined behavior. Similarly, in `hsla_to_rgba`, `c.h = +Inf` passes `!(h >= 0)`, yields `math.mod(+Inf, 1.0) = NaN`, and reaches `int(NaN)`.
   - **Action:** Sanitize `charts.sanitize_fraction(d.fraction) * 100.0` in `donut_text`, `charts.sanitize_percent(q.percent)` in `quota_text`, and guard `!finite` (`h - h != 0`) before `math.mod` in `hsla_to_rgba`.

---

### Medium (API, model, and headless test coverage gaps)

10. **M1 — Missing public legend-press getter needed for Quint replay (`odin/chart_view/interaction/chart.odin:69-70, 707-734`)**
    - **Detail:** `chart.qnt` models `st.press` (`{ has, idx }`), but `interaction` exposes no getter for `c.press_has` / `c.press_index`.
    - **Action:** Export `chart_legend_press :: proc(c: ^Chart) -> (index: int, has: bool)`.

11. **M2 — Missing headless tests for `theme.odin`, `gauge.odin`, and `palette.odin` (`design.md:318`)**
    - **Detail:** Zero tests cover `theme_dark`, `theme_light`, `theme_from_plain`, `default_threshold_palette`, `threshold_color`, `Donut`, or `Quota`. Palette tests omit `infer_vendor_family`, `vendor_family_base_hue`, `deterministic_family_color`, `deterministic_vendor_model_color`, numeric `hex_to_hsla` checks, polarity, hue wrap, extreme shifts, and fixed Rust reference vectors.
    - **Action:** Port all archived assertions from `mod.rs`, `palette.rs`, `donut_gauge.rs`, and `quota_bar.rs` into `tests/consumer/` (or `interaction/`), including pinned Rust hash/HSLA reference vectors (e.g., from the baseline `palette.rs` logic verified above).

12. **M3 — Missing headless tests for tooltip overflow scrolling (`RowsOnly` & `WholePanel`), bridge corridor, formatter >320B retry, and `Too_Large` (`design.md:319-322`)**
    - **Detail:** No test asserts `sc.tooltip.max_travel > 0`, scrolls an overflowing tooltip in both `RowsOnly` and `WholePanel` modes, checks tooltip bridge keep-hover without fixture overrides, exercises the `> FORMAT_STACK` heap retry in `text.odin:153-166`, or exercises `.Too_Large` rejection.
    - **Action:** Add consumer tests covering small viewport heights that trigger real `RowsOnly` and `WholePanel` overflow (asserting `max_travel > 0`, vertical wheel scrolling without moving the plot, clamping, and reset on bucket transition), bridge hover retention, a >320-byte formatter (and OOM during its retry), and a `> MAX_EXTENT` `.Too_Large` case.

13. **M4 — Strengthen `chart.qnt` to match `design.md:292-300`**
    - **Detail:** `chart.qnt` uses whole-point integers instead of half-points (so `EDGE_EPSILON = 0.5` is collapsed to `0`), hardcodes a single tooltip scroll cap `TMAX = 20` rather than distinguishing non-overflow vs `RowsOnly`/`WholePanel`, and `safe` checks `length(st.vis) == length(st.labels)` but not the refresh visibility-preservation/reset rule against `pre` and `inp.labels`.
    - **Action:** Add a `refreshVisOk` conjunct to `safe`, and consider half-point coordinates plus both tooltip overflow modes (or document any intentional reduction in `design.md` if keeping whole-point integers).

14. **M5 — `Chart.lean` half-point witness should use an odd doubled length (`odin/chart_view/proofs/Chart.lean:227-230`)**
    - **Detail:** `half_witness` doubles `500` to `1000`, which is an even integer and does not exercise an actual `.5` offset.
    - **Action:** Add a theorem for a true half-point offset (e.g., `x = 39.5` doubled to `79` with `S = 80`, `W = 600`: `79 / 80 = 0` and `(79 + 600 + 80 - 1) / 80 = 9`).

---

### Low (hardening & hygiene)

15. **L1 — `on_down` rounds `raw.x` through `f32` before storing `f64` capture coordinates (`odin/chart_view/interaction/input.odin:119, 132`)**
    - **Action:** Pass `raw.x` (already validated finite by `to_point`) instead of `f64(pos.x)` to `start_capture` so `down_x`/`last_x` share full `f64` precision with `on_drag` and `on_up`.

16. **L2 — Internal structs `Data` and `Viewport` are publicly exported (`odin/chart_view/interaction/chart.odin:9, 431`)**
    - **Action:** Mark `Viewport` `@(private)` (no public proc uses it) and mark `Data` `@(private)` if external consumers should not inspect `Chart.data` internals directly.

17. **L3 — Missing `c == nil || !c.ready` guards and `bounds.height < 0` check (`odin/chart_view/interaction/chart.odin:548-653, 592`)**
    - **Action:** Add `if c == nil || !c.ready { return ... }` guards to `chart_set_theme`, `chart_set_formatter`, `chart_set_measurer`, `chart_set_series_visible`, `chart_toggle_series`, `chart_scroll_to_latest`, `chart_scroll_to_start`, and `chart_set_fixture`; validate `bounds.height < 0` in `chart_set_bounds` (and clarify/document that plot height is driven by `cfg.height` rather than `bounds.height`).

18. **L4 — Overflow reporting in `grow`/`ensure_len` and `chart_text` (`odin/chart_view/interaction/chart.odin:100-128, 753-758`)**
    - **Action:** Return `Status` from `grow`/`ensure_len` so size overflow reports `.Overflow` instead of `.Allocation_Failed`, and check `s.off > len(c.arena) || s.len > len(c.arena) - s.off` in `chart_text` to avoid `s.off + s.len` signed overflow on untrusted spans.
