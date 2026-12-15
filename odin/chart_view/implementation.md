# Chart view implementation

The interaction package passes the internal and external suites in both
build modes. The chart geometry Lean audit, named and sampled Quint runs,
and Rust palette comparisons passed independently. See tests.md for coverage.
The replay and Metal layers remain outstanding at this checkpoint.

## Delivered

`odin/chart_view/interaction/` (package `chart_interaction`, headless, no Gekko/Metal imports):

| File | Content |
| --- | --- |
| `palette.odin` | Deterministic family/vendor/model/key colors (FNV-1a + splitmix finalizer), hex parsing, HSLA to RGBA. |
| `theme.odin` | `Chart_Theme`, threshold palette, dark/light themes. |
| `gauge.odin` | Donut and quota models (percent text, arc/fill color, fill fraction). |
| `types.odin` | Status, config, measurer/formatter hooks, events, effects, scene types. |
| `pan.odin` | Pure viewport arithmetic (resolve, visible range, wheel, repin). |
| `chart.odin` | Chart owner: data staging with rollback, config, series toggles, queries. |
| `text.odin` | Fallback width estimate (CJK wide), wrapping, value formatting. |
| `layout.odin` | Windowed layout composing `odin/charts` (visible buckets only, all-or-nothing scene). |
| `tooltip.odin` | Tooltip model via `charts.compute_tooltip_layout` / `resolve_tooltip_pointer`. |
| `input.odin` | Event dispatch: move, press, drag pan (3-point latch, edge accumulator), release/click, legend toggle, wheel, cancel, Start/Latest. |
| `pan_test.odin` | Hand-computed tests for pan arithmetic, FNV vectors, palette determinism, hex parsing. |

`proofs/Chart.lean`: viewport arithmetic on naturals (resolve, wheel/drag clamps,
visible-slot range iff, rebasing bounds, edge reset) plus worked examples.

`chart.qnt`: `init`/`step`/`safe` and named runs `refresh_run`, `pin_run`, `hover_run`,
`click_run`, `edge_run`, `cancel_run`, `tooltip_run`. Integer fixture geometry (see header
comments in the file).

## Not delivered (needs a follow-up pass)

- Darwin painter package (`odin/chart_view/*.odin`): CoreText measurer, text sprite cache,
  ordered draw list, donut/quota/stacked drawing, frame prepare/encode/retire.
- `example/` Gekko host with injectable adapter and `--smoke`.
- `replay/` Odin ITF replay of `chart.qnt` and its tamper tests. This needs a
  `chart_legend_press` accessor on `Chart`, which does not exist yet.
- `tests/render_consumer/` offscreen Metal pixel tests at 1x and 2x.

## Intentional deviations from the GPUI source

Primary-button-only pan, a 3-point drag dead zone, no signature compatibility, no weights.
