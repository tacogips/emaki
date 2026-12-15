# Review, round 3: disposition of `review-r2.md`

`review.md` and `review-r2.md` are preserved. Scope: root painter files, `example/`,
`tests/render_consumer/render_test.odin`, `metal_notes/`. No GUI, no git writes, no
`mise.toml`, interaction, replay, proofs or `chart.qnt` edits.

**Verification status: nothing from round 3 was compiled or run.** `odin`, `mise` and
`python3` execution was denied in this session, so every change below is checked by reading
only. Coordinator commands are in `tests.md` ("Commands for the coordinator").

| ID | Status | Change |
| --- | --- | --- |
| R2-H1 | Already fixed by the coordinator | `fmt.printfln` in `render_test.odin`. |
| R2-H2 | Fixed, unverified | `draw_gauge.odin`: `ring_commands` emits the donut track and arc as filled outlines (full ring: outer circle plus reversed inner circle under the nonzero rule; partial: annular sector with butt, square or round caps built from `donut_arc_cubics`). No stroker is used, so 2x clamped widths cannot exceed the band limits. |
| R2-H3 | Fixed | `smoke.odin`: `.Toggle` uses `require`; the step counts once (10 checks). |
| R2-H4 | Fixed, unverified | `adapter_test.odin`: jitter test picks a plot point the tooltip leaves free and asserts one exists. `render_test.odin`: `diff_outside` pads each excluded box by two device pixels (the antialiased tooltip edge); `measure_bound` sets `min_slot_width = 40` so 1,000 and 100,000 rows have the same viewport. |
| R2-H5 | Partly fixed | Added `test_quota_nonfinite_and_narrow` and `path_pool_exhaustion_is_counted_or_fails`. **Still open:** tooltip `RowsOnly`/`WholePanel` scroll probes, bridge and dismissal, stack edge probes (fractional ends, off-screen peak, hidden first series, ragged extras, all-hidden versus empty, axis and legend sentinels), long Japanese units and scale/theme cache probes. They need pixel expectations I could not calibrate without running the renderer; listed in `tests.md` "Still not covered". |
| R2-M1 | Fixed, unverified | `adapter.odin`: `chart_event` preflights `chart_scene` and `adapter_check_measure` before `chart_dispatch` (rejecting with `failed` or `redraw` and no mutation; `Cancel` always runs); `adapter_pointer` returns early on a failed scene (still clearing hot/press on `Leave`) or a measurement failure instead of discarding them. |
| R2-M2 | Fixed, unverified | `prepare.odin`: the reuse shortcut requires `!p.measure.failed`. `painter_test.odin`: allocation sweep includes a donut and a quota bar. `build.odin`: sprite pins grow through `b_push` (counted in `growth_events`). Docs refreshed; the `design.md` tamper snippet was verified by the round 2 review (exit 1, `field st.phase: expected 5 actual 1`), so its caveat is stale but left in place (see below). |

## Risks to check first

1. `draw_gauge.odin` ring geometry (compile and the donut pixel test at 1x and 2x, all caps,
   zero/full seam and the clamped stroke). Square and round caps now extend by half the
   stroke exactly as a stroker would; compare `test_donut_gauge_pixels` cap probes.
2. `adapter_pointer` now returns before `Leave` dispatch when the scene fails; confirm no
   adapter test relied on dispatching with a failed scene.
3. `design.md` still carries the "adjust it if the field path differs" comment above the
   tamper snippet; remove it once the coordinator re-runs the handoff.
