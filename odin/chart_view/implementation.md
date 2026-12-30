# Chart view implementation

The interaction package passes the internal and external suites in both
build modes. The chart geometry Lean audit, named and sampled Quint runs,
and Rust palette comparisons passed independently. See tests.md for coverage.
The painter and example use the interaction package. See metal_notes/tests.md for Metal checks. The interaction replay found an inactive legend press exposing its previous index. chart_legend_press now returns zero when inactive.

## Delivered

`odin/chart_view/interaction/` (package `chart_interaction`, headless, imports Gekko color):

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
`click_run`, `edge_run`, `cancel_run`, `tooltip_run` plus (round 2) `whole_run`, `none_run`,
`resize_run`. Integer fixture geometry (see header comments in the file).

## Round 2 changes

`odin/chart_view/replay/` (`main.odin`, `replay_test.odin`, `package main`, imports
`interaction`, `odin/charts`, `vendor/raven/quint-odin`, Gekko color): builds a fresh production
`Chart` per trace with the model's fixture (bounds `{0,0,48+w,180}`, 10 points per rune
measurer, min slot 40, fixture tooltip regions for mode 0/1/2), maps each op to the public
procedures (`chart_set_data`, `chart_set_bounds`, `chart_toggle_series`, `chart_dispatch`
with `status == Ok` required), runs `chart_prepare` as the painter would, and compares
`st`, the witness `pre`, the ordered `effs`, `cons` and the op at init and every step with
`st.<field>` style diagnostics. Only operation inputs are decoded; on the init row only, the
model's random init choice (bucket count, width, label ids, mode) is read from `st` because it
cannot be derived otherwise (it configures the chart, it is not applied as state). Inputs are
range checked per op, unused inputs must be reset, labels are bounded, all rejected as
`Action_Rejected`; missing, extra or mistyped fields fail as `Decode`. Independent invariants
(offset within `[0, max_scroll]`, pinned implies max offset, no hover during capture) are checked
on top of the model. Non-whole observations (fractional offsets, travel) are reported as
diffs instead of rounded.

Interaction fixes (review.md H1-H5, M1, L1-L4):
- `Result.status` added; `chart_dispatch` handles `Leave/Cancel/Start/Latest` without preparing and
  on a failed prepare releases capture and legend press for `Move/Down/Up` before returning
  the status (H1). `chart_current_scene` gives a non-preparing scene view (H4).
- `chart_config` returns the real label strings (valid until the next `chart_set_config`) (H2).
- `layout_changed` stores the clamped offset immediately (H3).
- `round_half_even`, `donut_text`, `quota_text`, and Gekko’s `color.hsla_to_rgba` reject non-finite and
  out-of-range values (H5). `chart_legend_press` added (M1).
- `start_capture` keeps the raw `f64` x (L1); `Viewport` is private (L2), `Data` stays
  public on purpose because the concurrent painter and consumer tests read `Chart.data`
  fields through documented queries today; all setters guard `nil` / not ready and negative
  bounds height is rejected (L3); `grow`/`ensure_len` return `Status` so size overflow is
  `.Overflow`, and `chart_text` checks spans without signed overflow (L4).

Model and proof: `chart.qnt` gains `mode` (0 none, 1 RowsOnly travel 20, 2 WholePanel travel
35), `refreshVisOk`, `modeOk`, a resize to the same width as the identity (production ignores
unchanged placement), and named runs `whole_run`, `none_run`, `resize_run`. Coordinates stay whole
points: the half point edge/pin epsilons of production appear as 0/1 in the model; fractional
offsets are covered by consumer tests (39.5, 40.25, 898.5, 899.5) and by the odd doubled
witnesses `half_odd_witness`, `half_odd_range`, `half_repin_witness` in `proofs/Chart.lean`.

## Not delivered (outside the round 2 scope)

- Darwin painter package (`odin/chart_view/*.odin`), `example/` host with `--smoke` and
  `tests/render_consumer/` pixel tests belong to the concurrent chart-metal workflow.

## Intentional deviations from the GPUI source

Primary-button-only pan, a 3-point drag dead zone, no signature compatibility, no weights.
