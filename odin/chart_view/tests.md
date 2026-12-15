# Chart interaction checks

Run `mise run test:chart-interaction` for the arithmetic and consumer suites.
The coordinator checked 8 internal and 67 external tests under -vet in both
checked and optimized builds with memory tracking. Allocation sweeps fail
all growth starting at the selected request until explicitly reset because
scene access, input and hit testing each retry preparation. The windowed
layout test checks the one-point repin threshold independently.

`mise run verify:chart-interaction` checks 10 named Quint scenarios, 100 generated replays and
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

## Round 2 additions (not yet run: see review-r2.md)

| Package | Tests |
| --- | --- |
| `replay/replay_test.odin` | input validation (per-op ranges, unused inputs reset, label bounds); scripted flows re-derived by hand for refresh/pin/legend flags, hover dedup, click/pan/legend press, edge pan and cancel, tooltip modes 0/1/2, same-width resize, empty chart; hand-derived 4-row ITF trace replayed through `q.replay_trace`; 35 single-field tamper mutations (init row and later rows: `st`, `pre`, `effs`, `cons`) each failing at the exact step and field with expected and actual; init choice mismatch; malformed rows (missing, extra, mistyped, too many labels, unknown op, init mid trace, out-of-range inputs, unused input set); corrupted implementation state (pin, hover, capture, press, visibility, fixture mode, travel, width) detected; independent invariant catches a wrong model; 200-step leak and bad-free check |
| `tests/consumer/dispatch_failure_test.odin` | failed prepare reports a status and releases capture/press (Up, Move, Down), leaves Wheel/Drag state untouched, non-scene commands unaffected; **transient** single-failure allocation sweep over Up/Move/Down/Wheel dispatches (status and capture release checked at every failing request), persistent exhaustion coverage kept; config round trip with Japanese labels; invalid UTF-8 config; shrink-then-grow offsets without prepare; bounds validation; legend press getter; non-finite gauge and hsla |
| `tests/consumer/styles_test.odin` | themes, threshold palette, hex parsing, pinned Rust reference vectors (hash, family, f32 bit patterns incl. shift clamps), family inference, vendor hues, donut/quota precedence and thresholds, ties-to-even text |
| `tests/consumer/tooltip_test.odin` | RowsOnly and WholePanel real overflow (`max_travel > 0`, wheel scroll without moving the plot, clamp, reset on bucket change), fits case not consuming the wheel, bridge corridor without fixture, formatter above 320 bytes (heap retry, transient failure in the retry, over-long result rejected), `Too_Large` |
| `chart.qnt` | `whole_run`, `none_run`, `resize_run`; `modeOk`, `refreshVisOk` |
| `proofs/Chart.lean` | `half_odd_witness`, `half_odd_range`, `half_repin_witness` |

## Replay regressions

The coordinator ran all 21 replay tests in both modes with memory tracking.
The named and generated traces replayed with no leaks or bad frees.

| Change | Test |
| --- | --- |
| R2-H1 `labels_of(0,1,2,3,4)` panicked on a 4-slot array | the over-long label case builds `Labels{n = MAX_LABELS + 1}` directly |
| R2-H1 an undeclared top-level `extra` never reaches the adapter (`q.parse_trace` rejects it) | the malformed-row table now uses an extra nested field (`hov.extra`) for the `.Decode` case; `test_undeclared_top_level_field_is_rejected_by_the_parser` asserts the parser rejection separately |
| R2-M1 `compare` cleared faults recorded by `apply_step` | `replay_regress_test.odin`: fractional tooltip travel (`10.5` before `leave`, restored to zero before comparison) fails `compare`, survives a second `compare` with the identical diff count, and leaks nothing; effect overflow (`MAX_EFFS + 1`) fails `compare`; a following step drops the previous step's faults |
| R2-M1 `pre.mode` came from a cache | `snapshot` reads `observed_mode`; a fixture changed before the step shows up as a `pre.mode` diff |
| R2-L1 `-o:speed` stack-escape warning | series labels come from the static `SERIES_LABELS` table, so no label points into a stack local |

Run `mise run test:chart-interaction` for the replay unit tests and
`mise run verify:chart-interaction` for the model and trace checks.

## Not covered (and why)

- See metal_notes/tests.md for separate Metal coverage. The headless suite does not exercise the window adapter.
- Overflow of sums/products is not provoked beyond the `Too_Large` extent cases.
