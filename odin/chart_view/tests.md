# Chart interaction checks

Run `mise run test:chart-interaction` for the arithmetic and consumer suites.
The coordinator checked 8 internal and 28 external tests under -vet in both
checked and optimized builds with memory tracking. Allocation sweeps fail
all growth starting at the selected request until explicitly reset because
scene access, input and hit testing each retry preparation. The windowed
layout test checks the one-point repin threshold independently.

`mise run verify:chart-interaction` checks seven named Quint scenarios and
1,000 seeded samples of up to 60 steps. `mise run parity:chart-palette`
compares the Rust and Odin palettes in both themes.

## Added

`odin/chart_view/tests/consumer/consumer_test.odin` (package `chart_view_consumer_test`,
imports only `odin/charts` and `interaction` through their public names).

| Scope | Tests |
| --- | --- |
| Independent traces (hand-authored, 20 slots x 40, W=300) | pin/wheel/append/Latest/Start 500 -> 440 -> 440 -> 540 -> 0 (plus pinned growth to 580); Start unpins with M=0; wheel no-op not consumed; wheel variants (vertical ignored, Shift fallback, lines x40, clamps, repin, nonfinite, outside plot); left-edge drag 100 -> 140 -> 180 emits -1 only on the second move and resets; right-edge drag continuing outside the plot; reversal and interior landing contribute nothing; invalid threshold disables emission; click, jitter under 3 points, exactly 3 points, return after drag; release outside, lost button, Cancel |
| Hover and tooltip | deduplicated hover, effects reset every step, same-frame A->B, Leave; Down clears hover and capture suppresses wheel; wheel motion clears hover; resize while hovered and data replacement drop out-of-range hover; panel press pans but never clicks through; hidden tooltip leaves no bounds; default compact `1500 -> 1.5K`; custom Japanese (万) formatter on ticks and total; nil formatter restores default |
| Legend and visibility | wrapped legend rows with per-entry click regions; press/release on the same entry toggles once, different entries do not; invalid and unchanged setters ignored; visibility kept only for identical ordered labels (colors changed), reset on reorder and on count change |
| Import | invalid UTF-8 in series and bucket labels and non-finite aggregate rejected with state, revision and peak unchanged; caller buffers (labels, values, config strings, Japanese text) mutated after import do not change the chart; two independent owners; idempotent destroy and zero owner reuse |
| Differential | windowed scene vs full `charts.compute_stacked_bar_layout` over 30 buckets: scale max, gridlines, column totals, slot/bar x translated by the offset, stack tops, segment y/height/topmost; offscreen peak, hidden first series, toggled peak series, offsets 0, 1, 39.5, 40, 40.25, 100, 898.5, 899, 899.5; all-hidden and empty; ragged/extra values count |
| Work bounds | 1,000 vs 100,000 buckets: equal rows visited, measurements and columns per pan step after warmup, zero scratch growth, at most 9 visible buckets |
| Allocation failure | a real fail-nth allocator over a tracking allocator. Sweep 1: every growth request in init, config, bounds, data load, prepare, hover tooltip, toggle, replacement and Latest starts a persistent failure; asserts `Allocation_Failed`, that the failure was reached, and zero leaks / bad frees after destroy. Sweep 2: every request of `chart_set_data` (5 -> 30 buckets) starts a persistent failure; asserts count, revision, peak, offset, visibility and labels unchanged, then a clean retry. Sweep 3: every request of `chart_prepare` starts a persistent failure; asserts an invalid scene, no columns, no hit regions, inert input, then a clean retry |

## Not covered (and why)

- **Replay and tamper tests**: there is no `replay/` package yet (needs a
  `chart_legend_press` getter on `Chart`). The Quint model still needs comparison with Odin.
- **Metal pixel tests at 1x and 2x, painter, example host, `--smoke`**: the painter,
  `example/` and `tests/render_consumer/` do not exist. Hit identity at 1x/2x is trivially true
  for the headless package (pointer coordinates are never scaled) but is not exercised through
  a window adapter.
- **Tooltip overflow scrolling in both modes, wrapped legend with Japanese text measured by
  Gekko**: needs the painter's measurer; the tooltip scroll path is only covered through
  the model, and no test asserts `max_travel > 0` because the headless fixture cannot be
  confirmed to overflow without running it. Add one after a first run shows real extents.
- Overflow of sums/products and `Too_Large` extents are not provoked (would need multi-GiB
  inputs or an unrepresentable plot).
