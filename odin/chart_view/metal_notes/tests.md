# Tests and verification status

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

## Still not covered

- Tooltip scroll modes (`RowsOnly`, `WholePanel`) at zero and maximum travel, the bridge and
  dismissal, narrow stacked total, and the tooltip crossing the axes by pixel probe.
- Fractional end clipping, off-screen peak, ragged extras and all-hidden versus empty by pixel
  probe; clip sentinels beyond each of the Y axis, X axis and legend strips separately.
- Long Japanese units and cache invalidation on scale and theme in the measurement gate
  (nonfinite and narrow quota pixels are now covered).
- Failing resize and upload injection (only allocation failures are injected).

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
