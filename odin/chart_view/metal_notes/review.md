# Review: `odin/chart_view` Metal Painter, Example, and Lifetime Verification

- **Targets reviewed:** `odin/chart_view/{lifetime,painter,measure,sprites,build,draw_chart,draw_gauge,prepare,encode,painter_test,lifetime_boundary_test}.odin`, `odin/chart_view/example/{main,app,adapter,data,smoke,adapter_test}.odin`, `odin/chart_view/tests/render_consumer/render_test.odin`, `odin/chart_view/metal_notes/{design,implementation,tests}.md`, `odin/chart_view/metal_notes/{Lifetime.lean,lifetime.qnt,replay/main.odin}`
- **Contracts & reference:** `odin/chart_view/design.md`, `odin/chart_view/metal_notes/design.md`, `.raven/chart-reference/crates/emaki-gpui/src/kit/charts/{donut_gauge,quota_bar,stacked_bar,stacked_bar_tooltip}.rs`, `odin/chart_view/interaction/*`, `vendor/gekko/{metal,paths,text,window}/*`
- **Verdict:** **REJECT (CHANGES REQUESTED)**
  - **What is verified green today:** Unlike the prior test-stage session whose shell blocked execution, all non-GUI verification checks were run sequentially in the foreground (logs under `.raven/chart-metal-review.UibYBoTe`). Package import boundaries (`deps.py`), `metal_notes/Lifetime.lean` prove + axiom audit (`147` declarations, `82` theorems, standard axioms only), `metal_notes/lifetime.qnt` check + `7/7` named runs + `1,000 × 60` invariant samples, `metal_notes/replay` over all `7` named ITF traces + `100 × 60` random traces (`leaks=0 bad_frees=0`) + deliberate tamper rejection, all existing Odin tests (`root`: `7/7`, `example`: `4/4`, `render_consumer`: `4/4` debug and `-o:speed`, zero memory errors), and the `-vet -o:speed` `example` binary build + `otool -L` all pass.
  - **Why REJECT:** Independent audit found concrete functional, ownership, and host-integration bugs (`draw_gauge.odin` flat vertical quota fill cut instead of rounded fill intersected with the pill; silent loss of donut arcs and tooltip borders on `MAX_PATHS` pool exhaustion; unchecked CoreText measurement failures in `draw_quota`/`draw_chart` and `adapter.odin`; missing prefix-advance recheck in `measure_fit_proc`; `--smoke` omitting `g.completed == g.submitted`, per-step effect assertions, and pre-close `settled` wait; stale frame reuse when click-feedback flash expires; unchecked instance limit/overflow math; public export of internal helpers; process-global gauge storage in `example/app.odin`) **and** major acceptance-test gaps across gauges, tooltips, stack details, Japanese ink controls, `emit_quads` 127/128 parity, `painter_prepare` OOM sweep, held-command lifetime across chart replacement, adapter input vectors, and 1,000-vs-100,000 work bounds (with `test_warm_frames_do_not_allocate` only hitting the `f.key == key` no-op reuse shortcut).

---

## Independent verification results

All non-GUI checks were executed sequentially in the foreground from the repository root with `ODIN_BUILD_ROOT="$HOME/.builds/odin/emaki"` and full logs archived in `/Users/taco/gits/tacogips/emaki/.raven/chart-metal-review.UibYBoTe` (summary: `status.tsv`). No production code, tests, proofs, `mise.toml`, vendor files, or git state were modified, and no GUI (`--smoke`) or full `mise run test` was launched (coordinator-owned).

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Headless deps | `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/interaction --forbid vendor/gekko` | `0` | Clean (`.raven/chart-metal-review.UibYBoTe/headless.log`) |
| Painter deps | `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view --require odin/chart_view/interaction --require odin/charts --require vendor/gekko/metal --require vendor/gekko/paths --require vendor/gekko/text --forbid vendor/gekko/window` | `0` | Clean (`.raven/chart-metal-review.UibYBoTe/painter.log`) |
| Host deps | `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/example --require vendor/gekko/window` | `0` | Clean (`.raven/chart-metal-review.UibYBoTe/host.log`) |
| Lean prove | `mise exec -- .raven/raven lean prove odin/chart_view/metal_notes/Lifetime.lean` | `0` | Clean (`.raven/chart-metal-review.UibYBoTe/prove.log`) |
| Lean audit | `mise exec -- .raven/raven lean audit odin/chart_view/metal_notes/Lifetime.lean` | `0` | `147 declarations, 82 theorems, only propext/Classical.choice/Quot.sound` (`.raven/chart-metal-review.UibYBoTe/audit.log`) |
| Quint check | `mise exec -- .raven/raven quint check odin/chart_view/metal_notes/lifetime.qnt` | `0` | Clean (`.raven/chart-metal-review.UibYBoTe/model.log`) |
| Quint named | `mise exec -- quint test odin/chart_view/metal_notes/lifetime.qnt --main lifetime --match '_run$' --backend typescript --seed=12345 --out-itf $out/{test}.itf.json` | `0` | **7/7 passed** (`success`, `abandon`, `delayed_failure`, `stale`, `timeout`, `close`, `encode_abort`) (`.raven/chart-metal-review.UibYBoTe/named.log`) |
| Quint sampled | `mise exec -- quint run odin/chart_view/metal_notes/lifetime.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | No violation across `1,000 × 60` steps (`.raven/chart-metal-review.UibYBoTe/sampled.log`) |
| Replay build | `mise exec -- odin build odin/chart_view/metal_notes/replay -vet -vet-packages:main -out:$out/lifetime-replay` | `0` | Clean (`.raven/chart-metal-review.UibYBoTe/replay-build.log`) |
| Replay named (×7) | `$out/lifetime-replay $out/<name>_run.itf.json` | `0` | All 7 named traces matched (`.raven/chart-metal-review.UibYBoTe/replay-*_run.log`) |
| Replay random | `mise exec -- env RAVEN_RUNNER=odin/chart_view/metal_notes/replay .raven/raven quint test odin/chart_view/metal_notes/lifetime.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (lifetime) leaks=0 bad_frees=0` (`.raven/chart-metal-review.UibYBoTe/replay-random.log`) |
| Replay tamper | `$out/lifetime-replay $out/tampered_success.itf.json` (step 8 `st.phase` mutated `1 → 5`) | `1` | Rejected with `STATE_MISMATCH`, `field st.phase: expected 5 actual 1` (`.raven/chart-metal-review.UibYBoTe/replay-tamper.log`) |
| Root tests | `mise exec -- odin test odin/chart_view -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/root-test` | `0` | **7/7 passed**, 0 memory issues (`.raven/chart-metal-review.UibYBoTe/root-test.log`) |
| Example tests | `mise exec -- odin test odin/chart_view/example -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/example-test` | `0` | **4/4 passed**, 0 memory issues (`.raven/chart-metal-review.UibYBoTe/example-test.log`) |
| Render tests | `mise exec -- odin test odin/chart_view/tests/render_consumer -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/render-test` | `0` | **4/4 passed**, 0 memory issues (`.raven/chart-metal-review.UibYBoTe/render-test.log`) |
| Render speed | `mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$out/speed` | `0` | **4/4 passed**, 0 memory issues (`.raven/chart-metal-review.UibYBoTe/speed.log`) |
| Example build | `mise exec -- odin build odin/chart_view/example -vet -o:speed -out:$out/chart` | `0` | Clean (`.raven/chart-metal-review.UibYBoTe/app.log`) |
| Linked libs | `otool -L $out/chart` | `0` | Standard macOS system frameworks only (`AppKit`, `Metal`, `MetalKit`, `CoreText`, `CoreGraphics`, `CoreFoundation`, `Foundation`, `QuartzCore`, `libobjc`, `libSystem`) (`.raven/chart-metal-review.UibYBoTe/links.log`) |
| `--smoke` & `mise run test` | Coordinator-only live GUI & suite checks | **Not run** | Deferred to coordinator per workflow boundary |

---

## Independent audit summary

### 1. Functional parity against reference & parent contract
- **Stacked chart (`draw_chart.odin` ↔ `stacked_bar.rs`, `stacked_bar_tooltip.rs`):** Layering order (gridlines → hover wash → bars/rounded tops clipped to plot → empty text → Y ticks → X labels → wrapped legend with `0.42` hidden opacity → tooltip last in host clip) and tooltip `RowsOnly` / `WholePanel` scroll-offset/clip geometry match `interaction` and `stacked_bar_tooltip.rs`. Persistent 32-byte `Quad_Constants` shared buffer with 256-byte (`QUAD_ALIGN = 8`) aligned run starts and instanced triangle strips (`base instance = 0`) matches `vendor/gekko/metal/shaders.metal` and Metal's constant-buffer alignment rule.
- **Gauges (`draw_gauge.odin` ↔ `donut_gauge.rs`, `quota_bar.rs`):** Donut uses `charts.compute_donut_ring_geometry`, `donut_arc_cubics`, `progress_to_sweep_rad`, `is_full_circle`, and `interaction.donut_arc_color` / `donut_text` accurately (except silent drop on path-pool exhaustion, **H2**). **Quota bar breaks visual parity** (**H1**): `pill_commands` slices the pill vertically with a flat square right edge instead of intersecting a rounded fill bar with the pill silhouette.
- **Measurement & text (`measure.odin`, `sprites.odin`, `build.odin`):** Uses Gekko `text.line_init`, `line_metrics`, `line_stops`, `rasterize`, and `upload` with the same font/size/scale for measurement and sprites, and keys sprites by text, size, straight RGBA, and per-axis scale. Missing prefix-advance re-verification when shaping changes at a break (**H4**), and `p.measure.failed` is unchecked during `draw_quota`/`draw_chart` and `adapter.odin` (**H3**).

### 2. Formal & proof correspondence
- **`metal_notes/Lifetime.lean` ↔ `metal_notes/lifetime.qnt` ↔ `lifetime.odin`:** All 10 operations (`reserve`, `stage_fail`, `staged`, `discard`, `encode_abort`, `encode`, `reconcile`, `complete`, `timeout`, `close`), phase codes `0..5`, and invariants (`occupancy ∈ {0,1}`, `gen == acquired`, immutable generation while occupied, no reuse before retirement, at most one retirement per acquisition, stale token no-op, sticky fault until drained close) correspond 1-to-1 across Lean, Quint, and Odin. Confirmed by `7` named ITF replays, `100` random ITF replays, `>1,000,000` exhaustive depth-4 differential transitions in `painter_test.odin`, `u64`/`u32` boundary test in `lifetime_boundary_test.odin`, and deliberate tamper rejection.
- **Assumptions & minor gaps:** `Lifetime.lean` models counters on `Nat` (Odin's `max(u64)` overflow guard is checked by `lifetime_boundary_test.odin`). Neither Lean/Quint nor `life_reconcile` checks `submitted == l.seq` once already in `.Submitted` (**M6**). `metal_notes/replay` and `lifetime_boundary_test.odin` are missing from the verification handoff and docs (**M6**).

### 3. Ownership, allocator discipline, and host integration
- Reverse-order `painter_release` on partial `painter_init` failure is verified leak-free across the allocation-failure sweep in `painter_test.odin`.
- Gaps: `painter_prepare` has no OOM sweep and no held-command GPU lifetime test across chart replacement (**H6**); `example/app.odin` keeps process-global `quota_store`/`donut_store` (**M5**), drops `content_rev` bumps when the click flash expires (**M1**), and omits `g.completed == g.submitted` + pre-close `settled` checks in `--smoke` (**H5**); `adapter.odin` leaves `a.press` stuck on `.Move`/`.Down` and ignores `res.status` / `painter_measure_failed` (**H3**, **M2**); internal symbols in `odin/chart_view/*.odin` lack `@(private)` (**M5**).

---

## Actionable findings

### High (functional, lifetime, and acceptance-gate blockers)

1. **H1 — Quota fill renders a flat vertical cut instead of a rounded fill intersected with the pill silhouette (`odin/chart_view/draw_gauge.odin:173-219, 259`)**
   - **Contract:** `quota_bar.rs:190-196` (`.w(relative(fill_fraction)).rounded(radius)` inside `.rounded(radius).overflow_hidden()`), `odin/chart_view/design.md:124-125`, `metal_notes/design.md:118-119`.
   - **Detail:** `pill_commands(b, x, ty, track_w, bar_h, track_w * frac)` clips the stadium at `X <= x + fw`, producing square 90-degree right corners for any interior fraction (e.g. `50%` produces a vertical line from `(x+fw, cy-r)` to `(x+fw, cy+r)` instead of a rounded right end).
   - **Action:** Compute the intersection of the fill rounded-rect (stadium of width `fw`, height `h`, corner radius `min(r, fw * 0.5)`) with the outer pill silhouette of width `w`, height `h`, radius `r` (for `fw >= 2*r`, the fill is simply a pill of width `fw` inside the track; for `0 < fw < 2*r`, intersect the two rounded silhouettes analytically or per-x `min(y_outer(x), y_fill(x))`). Verify with 1×/2× pixel probes at tiny (`fw < r`), `50%`, and `100%` fractions.

2. **H2 — Path pool exhaustion (`MAX_PATHS = 256`) silently drops donut rings and tooltip borders (`odin/chart_view/build.odin:290-315`, `draw_gauge.odin:142, 152, 254, 261`, `draw_chart.odin:210`)**
   - **Contract:** `metal_notes/design.md:86-94, 111-120` (prepared failures must not silently publish partial/corrupted geometry).
   - **Detail:** When `f.n_prepared >= MAX_PATHS`, `b_prepare` returns `nil` without setting `b.err`. Call sites `draw_donut:142, 152` and `draw_tooltip:210` discard the boolean (`_ = b_stroke_path(...)`), so the donut track/progress arc and tooltip border silently disappear while `painter_prepare` returns `.Ok`. Meanwhile `draw_quota:254, 261` falls back to unclipped `b_fill` rectangles that escape the pill silhouette. Furthermore, every legend and tooltip swatch creates a separate `paths.Prepared` (3 Metal buffers each), quickly exhausting `256` on wide series counts.
   - **Action:** Either fail explicitly with `b_fail(b, .Limit)` when a required curved primitive (donut track/arc, quota pill, tooltip border) cannot allocate a path slot, or store `prepared` in a bounded dynamic array / share cached circle geometry for swatches so normal scenes never silently lose geometry. Reserve explicit fallback only where designed and documented.

3. **H3 — CoreText measurement failures during `draw_quota`/`draw_chart` and `adapter.odin` are silently ignored (`odin/chart_view/prepare.odin:96-111, 170-178`, `draw_chart.odin:174`, `example/adapter.odin:162-166, 214`)**
   - **Contract:** `metal_notes/design.md:72-76` (preflight `chart_prepare` before dispatch, latch native measurement errors, reject affected scenes before dispatch or encode, reinstall measurer before retry).
   - **Detail:**
     - `prepare.odin:99` checks `p.measure.failed` only after `ci.chart_scene`, never after `draw_quota` (`b_measure`, `b_shown`) or `draw_chart` (`b_shown` for X labels, `draw_wrapped` for tooltip). A measurement failure during those calls leaves `b.err == .Ok` and publishes a frame with zero-width/truncated text (or misreports `Wrap_Mismatch` in `draw_wrapped`).
     - `example/adapter.odin:162-166` ignores `res.status` from `ci.chart_dispatch`, `adapter.odin:214` ignores `st != .Ok` from `ci.chart_scene`, and `adapter.odin` never checks `painter_measure_failed` before dispatch.
   - **Action:** Check `p.measure.failed` after `draw_quota` and `draw_chart` in `stage_frame` (reinstalling the measurer if `in_.chart != nil` and returning `.Measure_Failed`). In `adapter.odin`, check `ci.chart_prepare` and `painter_measure_failed` (via a callback/pointer or status return) before dispatching, surface `res.status != .Ok`, and reinstall the measurer on failure.

4. **H4 — `measure_fit_proc` does not verify shaped prefix advance when shaping changes at a break (`odin/chart_view/measure.odin:195-213`)**
   - **Contract:** `metal_notes/design.md:55-57` ("Fit returns the longest fitting UTF-8 prefix at a composed stop, zero if none. Verify prefix advances when shaping changes at a break.")
   - **Detail:** `measure_fit_proc` selects the largest stop with `s.x <= max_width + FIT_TOLERANCE` from the full-line caret stops without checking that the independently shaped prefix `text[:s.off]` actually measures `<= max_width + FIT_TOLERANCE` (kerning, ligatures, trailing shaping, or non-monotonic bidi stops can make the truncated prefix wider than `s.x`).
   - **Action:** After selecting candidate stop `best` (and stepping backward through earlier stops if needed), verify `measure_width_proc(c, text[:best], size) <= max_width + FIT_TOLERANCE` when `best < len(text)` (or document and handle the exact condition under which shaping can differ at a break), and add a unit test exercising a ligature/kerning or narrow-prefix boundary.

5. **H5 — `--smoke` exits 0 without checking `g.completed == g.submitted`, per-step interaction effects, or pre-close `settled` GPU state (`odin/chart_view/example/main.odin:52`, `example/smoke.odin:79-178`)**
   - **Contract:** `odin/chart_view/design.md:266-274`, `metal_notes/design.md:207-211`.
   - **Detail:**
     - `main.odin:52` checks `g.submitted == g.finished && g.submitted > 0 && g.failed == 0`, omitting `g.completed == g.submitted` (or `g.settled`).
     - `smoke.odin:79` gates `.Boot` on `a.encoded > 0` (which increments before Gekko commits) rather than `window.gpu_snapshot(a.win).submitted > 0`.
     - `smoke.odin:128-153` never verifies the effects of `.Wheel` (offset changed), `.Drag` (offset changed), `.Start` (`offset == 0 && !pinned`), `.Latest` (`pinned && offset == max_scroll`), `.Append` (bucket count increased), `.Replace` (data changed), or `.Theme` (`dark` toggled).
     - `smoke.odin:170-178` calls `app_stop(a)` in `.Finish` without waiting for `window.gpu_snapshot(a.win).settled` after the resized frame renders.
   - **Action:** Add `g.completed == g.submitted` (and `g.settled`) to `main.odin:52`; assert initial submission (`submitted > 0`), each step's observable state/effect change, and a settled `gpu_snapshot` at the resized `rendered_rev` in `.Finish` before calling `app_stop(a)`.

6. **H6 — Missing required acceptance tests across gauges, tooltips, stack details, Japanese ink controls, `emit_quads` parity, `painter_prepare` OOM sweep, held-command GPU lifetime, adapter vectors, and 1,000-vs-100,000 work bounds (`odin/chart_view/tests/render_consumer/render_test.odin`, `painter_test.odin`, `example/adapter_test.odin`)**
   - **Contract:** `metal_notes/design.md:131, 141-143, 196-207`, `odin/chart_view/design.md:316-325`.
   - **Detail:**
     - **Warmed-frame test (`render_test.odin:261-276`) only exercises the `f.key == key` no-op reuse shortcut:** Passing identical `content_rev = 1` and unchanged `sc.revision` returns at `prepare.odin:130` without running `draw_chart`, `draw_gauge`, `b_quad`, `b_text`, or `upload_instances`. Warmed rebuilds during panning and alternating hover are untested.
     - **Work bounds:** No 1,000-vs-100,000 bucket comparison recording visited rows, measurements, instances, allocations, buffer growth, cache high water, and timings apart from ingestion.
     - **Gauge pixel probes (0 tests):** None for donut clear hole, clockwise quarter sweep, `Butt`/`Square`/`Round` caps, zero/full seam, stroke clamp, quota tiny/half/full ends, threshold stops `15/35/65`, `Used` mode, explicit override, nonfinite, or narrow readout.
     - **Tooltip pixel probes (0 tests):** None for same-frame A→B, bridge/dismissal, tooltip escaping plot clip, narrow stacked total, or `RowsOnly` & `WholePanel` scrolling at zero and max travel.
     - **Stack & Japanese pixel probes:** `render_test.odin` checks only corner clear (`tol 6`), coarse chart ink `> 500`, one clip strip, and caption diff; missing `±2` flat-interior RGB probes, distinct `日` vs `月` vs missing-glyph ink controls, fractional end clipping, offscreen peak, hidden first series, ragged extra `value_text` color, all-hidden vs empty, rounded-top vs square-base probes, hover wash over grid under bars, hidden `0.42` legend opacity, and clip sentinels around plot/Y/X/legend.
     - **Metal `emit_quads` parity:** Missing comparison of persistent-buffer quad output vs `gm.emit_quads` across `127/128+` quad boundaries.
     - **Lifetime tests:** Only `painter_init` has an OOM sweep; missing OOM sweep across `painter_prepare` / measurement / sprites / upload, missing held real Metal command buffer across chart replacement verifying old pixels before reuse, missing `painter_complete` / `painter_timeout` / two-painter tests.
     - **Adapter tests (`example/adapter_test.odin`):** Only 4 basic tests; missing the design's numeric wheel/pan (`20 × 40`, `W=300`: `500 → 440 → 440 → 540 → 0`), Shift wheel lines `×40`, 3-pt drag latch, outside release, lost button, panel drag without click, wrapped legend toggle, and edge-pan `-1` vectors.
   - **Action:** Implement the missing tests in `tests/render_consumer/render_test.odin`, `painter_test.odin`, and `example/adapter_test.odin`, and update `test_warm_frames_do_not_allocate` to test both repeated reuse and warmed pan/hover rebuilds.

---

### Medium (state/clip bugs, overflow hardening, API boundary, and documentation drift)

7. **M1 — Stale frame reuse when click-feedback flash expires, dead `n_cmd` check, and `has_background` ignoring host `clip` (`odin/chart_view/example/app.odin:173-179, 262-267`, `prepare.odin:158-160`)**
   - **Detail:**
     - When `a.ad.flash` decrements to `0` (`app.odin:262-267`), `app_tick` sets `a.need_display = true` without incrementing `a.content_rev`. `app_input` removes the flash fill rectangle, but `painter_prepare` sees identical `Frame_Key` (`content_rev` + `scene_rev`) and reuses the stale frame with the flash highlight stuck visible.
     - `app_after` (`app.odin:174-175`) calls `app_run_commands(a)` (which zeroes `a.ad.n_cmd`) before checking `a.ad.n_cmd > 0`.
     - `prepare.odin:158-160` draws `in_.background` with `full` instead of `clip`, ignoring a caller-provided sub-viewport `in_.clip`.
   - **Action:** Increment `a.content_rev += 1` when `a.ad.flash` reaches `0` in `app_tick`; check the return count of `app_run_commands` in `app_after`; clip `in_.background` to `clip` in `prepare.odin:159`.

8. **M2 — `adapter_pointer` leaks control press on `.Move`/`.Down` and `adapter_resize` does not cancel on suspension (`odin/chart_view/example/adapter.odin:108-120, 223-250`)**
   - **Detail:** If a control press (`a.press != .None`) is active and a `.Move` (lost button) or non-control `.Down` arrives, `a.press` is not cleared. When `adapter_resize` suspends on zero metrics (`a.suspended = true`), active capture/press/hover is not cancelled. Also `metrics_ok` (`app.odin:86-88`) and `adapter_resize` do not guard `+Inf` widths/heights (`v - v == 0`).
   - **Action:** Clear `a.press = .None` on `.Enter`/`.Move` and on `.Down` outside controls; call `adapter_cancel(a)` when entering `a.suspended = true`; check finiteness on `m.width`/`m.height`.

9. **M3 — `b_quad` alignment padding can exceed `cfg.max_instances`, and instance byte-size arithmetic lacks overflow/alignment checks (`odin/chart_view/build.odin:229-245`, `prepare.odin:205, 212`, `encode.odin:49`, `painter.odin:177`)**
   - **Detail:**
     - `b_quad` checks `len(f.inst) >= b.p.cfg.max_instances` before adding up to 7 `QUAD_ALIGN` padding records plus the quad itself, allowing up to `max_instances + 7` records.
     - `painter_init` allows `cfg.max_instances = max(int)` without checking `max_instances <= max(int) / size_of(gm.Quad_Constants)`, so `n * size_of(gm.Quad_Constants)` in `prepare.odin:205` and `(s.first + s.count) * size_of(gm.Quad_Constants)` in `encode.odin:49` can overflow. `f.buf_bytes * 2` (`prepare.odin:212`) can overflow for large buffers. `encode.odin:49` does not check `s.first < 0` or `s.first % QUAD_ALIGN != 0`.
   - **Action:** Bound `cfg.max_instances` in `painter_init`, check `pad + 1 > max_instances - len(f.inst)` in `b_quad`, guard `f.buf_bytes * 2` against overflow in `upload_instances`, and check `s.first >= 0 && s.first % QUAD_ALIGN == 0` in `emit_frame`.

10. **M4 — `Painter_Stats.draw_runs` is never updated, and offscreen consumers/tests never exercise `painter_complete` or `painter_timeout` (`odin/chart_view/painter.odin:73`, `encode.odin:46-76`, `tests/render_consumer/render_test.odin:100-127`)**
    - **Detail:** `p.stats.draw_runs` is declared and documented as `"quad draws, path draws and text draws issued by encodes"` but never incremented anywhere. In `render_test.odin:126`, the offscreen helper calls `painter_observe(&f.p, 1, true, !good)` (the window-reconciliation API) instead of `painter_complete(&f.p, tok, good)` (the offscreen API), and returns early on lines 100/110/115 without discarding or retiring the reserved/encoded frame.
    - **Action:** Increment `p.stats.draw_runs` alongside `quad_draws`, `path_draws`, and `text_draws` in `emit_frame`; use `painter_complete` (plus cleanup on error paths) in `render_test.odin` and add dedicated tests for `painter_complete` (ok/error/stale) and `painter_timeout`.

11. **M5 — Internal helpers/caches are publicly exported instead of `@(private)`, and `example/app.odin` keeps process-global gauge arrays (`odin/chart_view/{build,measure,sprites,draw_chart,draw_gauge,painter,prepare}.odin`, `example/app.odin:464-479`)**
    - **Contract:** `odin/chart_view/design.md:23`, `metal_notes/design.md:22`.
    - **Detail:** `build.odin` (`Frame`, `B`, `b_*`, `rrect_*`, `frame_*`, `rgba_of`, `clip_*`), `measure.odin` (`Measure_Cache`, `measure_*`), `sprites.odin` (`Sprite_Cache`, `sprite_*`), `draw_chart.odin` (`draw_chart`), `draw_gauge.odin` (`draw_*`), `painter.odin` (`rect_of`), and `prepare.odin` (`target_valid`) are all exported in `package chart_view` without `@(private)`. In `example/app.odin:464-479`, `quota_store` and `donut_store` are file-scope globals rather than fields on `App`.
    - **Action:** Mark internal types and procedures `@(private)` (still accessible to in-package `painter_test.odin` while hidden from external importers like `tests/render_consumer` and `example`), and move `quota_store`/`donut_store` into `App`.

12. **M6 — Report/handoff drift and `.Submitted` sequence check (`odin/chart_view/metal_notes/{design,implementation,tests}.md`, `lifetime.odin:208-218`)**
    - **Detail:**
      - `metal_notes/implementation.md:49` states `"all frame arrays, caches and the scratch arena are sized at init"`, which is inaccurate (`frame_init`, `measure_init`, and `sprites_init` initialize all dynamic arrays with capacity `0`).
      - `metal_notes/replay/main.odin` and `lifetime_boundary_test.odin` exist and pass, but are omitted from `metal_notes/implementation.md`, `metal_notes/tests.md`, and `metal_notes/design.md`'s Verification handoff block (and no automated tamper test is included in the handoff).
      - `metal_notes/tests.md` still reports that nothing was compiled or run.
      - In `lifetime.odin:208-218`, `life_reconcile` in `.Submitted` ignores `submitted` (if `submitted != l.seq`, an unexpected intervening commit would not trigger `.Protocol`; changing this requires keeping `Lifetime.lean`, `lifetime.qnt`, and `metal_notes/replay` in sync).
    - **Action:** Update `implementation.md`, `tests.md`, and `design.md` handoff to reflect actual preallocation behavior, include `metal_notes/replay` (named + random + tamper) and `lifetime_boundary_test.odin`, and consider checking `submitted == l.seq` in `.Submitted` across the code, Lean proof, and Quint model.

---

### Low (hardening & hygiene)

13. **L1 — Minor hardening items**
    - `odin/chart_view/sprites.odin:129-155`: `sprite_get` shapes, rasterizes, and uploads a GPU texture before checking `bytes > c.max_bytes` or whether cache eviction can free space (wasted GPU upload on `.Busy`/`.Limit`).
    - `odin/chart_view/measure.odin:129-136` & `painter.odin:177`: `painter_init` accepts `cfg.measure_bytes < size_of(Stop_Pair)`, causing `max_stops == 0` and latching `c.failed = true` on every measure call.
    - `odin/chart_view/draw_chart.odin:78`: Clamp `max(f64(sc.y_axis.width) - 6, 0)` so narrow Y gutters do not compute a negative box width.
    - `odin/chart_view/example/data.odin:63-71`: `format_value` uses `fmt.bprintf` (truncating to `len(dst)`) rather than computing required length on small `dst` per `interaction.Formatter`'s retry contract.
    - `odin/chart_view/metal_notes/lifetime.qnt:66-68`: `close` reports `applied = true` even when already closed and idle; harmless because `metal_notes/replay` matches it, though marking idempotent closed-idle `close` as `applied = false` is cleaner.
