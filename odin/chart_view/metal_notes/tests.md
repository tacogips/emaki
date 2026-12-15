# Tests and verification status

The coordinator reproduced all five failing probes from [round 4](review-r4.md).
After correction, the 27 Metal consumer tests and 20 example tests passed in
both unoptimized and speed builds. The native smoke passed ten checks and all
17 submitted frames completed. The clipping tests failed as intended in a separate
copy where both scrolling clips were replaced with the outer panel clip.

The background oracle composites the panel over each pixel of an unhovered
reference. It checks the otherwise empty padding and the gap above scrolling
rows at both ends of travel. The axis fixture leaves room below the legend.
For clamped strokes the central glyph is transparent during the hole check.
The cap samples distinguish the square and round extensions from butt ends.

Round 3 passed `mise run test:chart-painter` with Metal validation enabled.
Both optimization settings passed 12 painter, 15 consumer and 17 example tests.
The native smoke run passed all ten checks and retired all 15 submitted frames.
For a fixed eight-column viewport, the optimized warm path visited eight rows,
uploaded 416 bytes and allocated no heap memory for both 1,000 and 100,000 rows.
These measurements cover this fixture and viewport.

Round 3 additions: `painter_prepare_allocation_sweep` now includes a donut and a quota bar;
`path_pool_exhaustion_is_counted_or_fails` (300 rounded fills count 44 `fallback_fills` /
`pool_exhausted`; a donut after 256 fills fails with `Limit` and retires);
`test_quota_nonfinite_and_narrow` (NaN, ±Inf, widths 300/40/12 at 1x/2x, no ink outside the
item box); `test_click_jitter_is_a_click` picks a plot point the tooltip leaves free;
`measure_bound` fixes `min_slot_width = 40`; `diff_outside` pads boxes by two device pixels.

For history only: round 1's coordinator reported 7 painter, 4 renderer and 4 example tests
passing in both build modes, the lifetime proofs, 7 named and 100 random replays, a tamper
rejection and a 14-frame smoke. Round 2 changed the code those results covered.

## Written tests

| Where | Covers |
| --- | --- |
| `painter_test.odin` | Exhaustive depth-4 walk of the lifetime machine against a transcription of `Lifetime.lean`; named schedules; allocation-failure sweep of `painter_init`; **new:** allocation-failure sweep of `painter_prepare` (strided over every allocation of one prepare; failed stage retires, no pinned sprite, no leak, identical retry succeeds); fit property over ligature, kerning, combining and Japanese text; config bounds; instance limit including alignment padding; double init/destroy; measurement; sprite pin/evict. |
| `lifetime_boundary_test.odin` | `u64` generation and `u32` sequence boundaries. |
| `example/adapter_test.odin` | Control press and release, focus cancel, same hits at 1x and 2x, vertical wheel propagation; **new:** 500 → 440 → 440 → 540 → 0 pan vector (relative to the measured max scroll), Shift line wheel x40, 3 pt latch, click jitter, edge pan only on the second outward move, outside release, lost button and replaced press, blur, suspension cancel, non-finite metrics, panel drag without click, legend toggle once per click, formatter retry contract. |
| `tests/render_consumer/render_test.odin` | Real offscreen Metal render at 1x and 2x, dark and light, retired through `painter_complete`: background and clear color, four clip sentinels, series interior colors within 2 levels, rounded top versus square base, `draw_runs` accounting; hover wash and tooltip confined to their regions, A to B in one scene, panel corners, leave restores the exact image; hidden series at 0.42 legend opacity; donut hole, clockwise quarter sweep, all three caps, zero and full seam, stroke clamp; quota tiny, half, full and zero ends (rounded fill end versus the flat cut), threshold stops 15/16/35/36/65/66, Used mode, explicit override; 日 / 月 / blank / unassigned-code-point ink controls; unretired frame blocks reuse; held committed command across chart replacement (Busy, old pixels, new data); `painter_complete` error and stale, `painter_timeout`, two painters and foreign tokens; painter quads versus `gm.emit_quads` at 1, 127, 128, 129, 255, 256, 257 quads; warmed rebuilds (new revisions, alternating hover, pan) with no heap call, growth, sprite miss or measurement; identical input reused; 1,000 versus 100,000 rows (visited rows, columns, instances, spans, upload, measurements, heap calls, cache high water, timing logged). |
| `Lifetime.lean`, `lifetime.qnt`, `replay/` | Proofs, model, seven named runs, random traces and the tamper check (see the handoff in `design.md`). |
| `example --smoke` | Boot gated on a committed submission; hover, toggle, click, wheel, drag, Start, Latest, Append, Replace, Theme each assert their observable effect (10 checks); resize; finish only after the resized frame completed and the window reports settled GPU state; `main` requires `completed == submitted == finished`. Coordinator only. |

## Additional acceptance tests

`tests/render_consumer/acceptance_test.odin` (all at 1x and 2x; tooltip scroll also dark and
light). Each probe asserts its precondition (overflow, straddling bar, stacked total, ...) so
it cannot pass vacuously:

| Test | Independent evidence |
| --- | --- |
| `test_tooltip_rows_only_scroll` | fixture panel with content > window; travel 0 versus max by wheel; header and footer boxes identical (diff 0), window differs and has ink, no ink in the header/window gap, whole image identical outside the window (1 device pixel pad) |
| `test_tooltip_whole_panel_scroll` | header, rows and footer all move; zero ink in slack and padding strips at both travels; chrome identical outside the window |
| `test_panel_wheel_priority_bridge_and_dismissal` | wheel over an overflowing panel leaves the chart offset unchanged and moves the panel; the same wheel over the plot pans; corridor center keeps the exact hovered image; far move restores the exact unhovered image |
| `test_tooltip_crosses_plot_and_axes` | fixture panel from above the plot bottom to below the legend; corners below the plot equal the panel color over the base; nothing else changed |
| `test_narrow_stacked_total_wraps_inside_panel` | narrow viewport + long Japanese unit formatter; asserts stacked total and rows; padding strips on all four sides have zero ink; second total line has ink; nothing outside the panel and slot |
| `test_stack_fractional_ends` | scroll to latest and to start; a bar straddles each plot edge and is flat color at the clip pixel; zero ink in the gutter and right margin |
| `test_stack_offscreen_peak_keeps_scale` | peak bucket off screen: same `scale_max`, same tick strings, bar height = 100/scale_max of the plot, pixel body/above probes |
| `test_stack_hidden_ragged_and_all_hidden` | hidden first series: base-aligned, square bottom (relative to the rounded top), no hidden color in the plot; ragged third value paints `value_text`; all hidden is not empty and changing `empty_label` leaves the image identical, while an empty chart does change |
| `test_axis_clip_long_units_and_compact_default` | default formatter gives `1.5K`; `K` ticks render; the long Japanese unit changes the sprites and stays inside the Y strip (zero ink left of it and in the 4 pt strip beside the plot) |
| `test_axis_and_legend_own_clips` | long bucket and series labels: ink in each strip, none beside or below it |
| `test_sprite_cache_separates_scale_and_theme` | identical frame: no new miss; 2x and light theme each add misses; dark text lighter and light text darker than their backgrounds; back to dark is pixel-identical to the first dark 2x frame |
| `test_donut_partial_clamped_stroke` | stroke 1000 clamped to 48 at fraction 0.25, all caps, 1x and 2x: 45 degree arc, cap extensions and track beyond each cap, tiny hole, zero ink outside the box, butt cuts at noon and 3 o'clock |

`example/adapter_failure_test.odin`: `test_pointer_failure_propagates`,
`test_leave_releases_controls` and `leave_during_measure_retry` (R3-M1).

An injected allocator failure follows the first hover and precedes the
next layout. The first move only records the hover. Each input kind must
surface at least one failure and a subsequent layout must recover. The
measurement retry test separately exercises the painter failure latch.

## Still not covered

- Injected resize and upload failures.

## Commands for the coordinator

`handoff` is the block in `design.md` ("Verification handoff"); it includes the replay
lines. The minimum for this round's code, from the repository root, in the foreground:

```sh
mise exec -- odin test odin/chart_view -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-metal-r2/root-test
mise exec -- odin test odin/chart_view/example -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-metal-r2/example-test
mise exec -- odin test odin/chart_view/tests/render_consumer -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-metal-r2/render-test
mise exec -- odin test odin/chart_view/tests/render_consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-metal-r2/render-speed
mise exec -- odin build odin/chart_view/example -vet -o:speed -out:.raven/chart-metal-r2/chart
```

then the dependency checks, the Lean and Quint lines and the replay lines of the handoff,
and last the coordinator-owned `--smoke` and `mise run test`.
