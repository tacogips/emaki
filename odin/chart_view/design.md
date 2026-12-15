# Chart view design and acceptance contract

Design only for Odin dev-2026-12 on macOS Metal. The review covers all eight
files under `.raven/chart-reference/crates/emaki-gpui/src/kit/charts` from
`6937479572a8e8fa83aecd514469fa73a44d409d`. The target is observable behavior.
GPUI types, builder signatures, entities and callback registration are outside
the port. The package was absent at review time. No implementation, compiler
dependency report, proof, model run, pixel result or live smoke is claimed here.

## Consumers and ownership

Following AGENTS.md and ODIN-PACKAGES.md, keep these boundaries inside
`odin/chart_view`. Names below describe proposed interfaces.

| Entry | Responsibility and allowed project imports |
| --- | --- |
| `interaction/` | Headless consumers own a Chart. Expose init/destroy, set_data, configuration, theme and palette, visibility, resize, dispatch, start/latest, read-only snapshots and measured layout. Import only `../../charts` plus Odin standard libraries. No Gekko, window, Raven, OS event loop or GPU setup. |
| `.` (chart_view) | Reusable Darwin painter imports interaction, `../charts`, Gekko text, paths and metal. Measure, prepare, encode and retire. Accept a borrowed render target. No window or application singleton. |
| `example/` | A main package owns the chart, painters and Gekko window hooks. Its injectable adapter translates real window events and consumes chart effects. Keep app-specific controls and smoke state here. |
| `replay/` | Separate main imports interaction and `vendor/raven/quint-odin`. Decode ITF without loading Gekko. |
| `tests/consumer/`, `tests/render_consumer/` | Separate importing packages exercise public headless and drawing APIs respectively. No access to private helpers. |

Keep implementation helpers `@(private)`. Use relative imports and avoid a
shared forwarding package. The painter supplies measured text extents to the
headless layout. Hit testing consumes that same layout. There is no reverse
import. This follows the split between pure charts and measured clients in
`odin/charts/design.md`. The window and offscreen call sites in
`odin/diagram_window/run.odin` and `gpu_test.odin` illustrate the two distinct
submission owners. Do not import those applications.

* Single writer on the host thread. Initialize zero owners with an explicit
  allocator supporting growth and free. Keep live owners at stable addresses,
  never copy them, and destroy acquired resources in reverse order including
  partial initialization. Destruction zeros the owner.
* Borrow series, bucket rows and UTF-8 strings only during set_data. Validate
  and stage owned label bytes, series colors, flat f64 values with row offsets,
  visibility and scale summary. Use offsets until storage is stable. Apply the
  same copy rule to retained configuration strings. A formatter proc and
  context are borrowed until replaced or destroyed. Invoke synchronously,
  without reentry, writing into caller storage with a required-length retry.
  Preserve formatted bytes through measurement and paint. Never retain
  temporary strings or an ITF row.
* Check element sums, products, byte counts and narrowing before reserve or
  conversion. Reject invalid UTF-8, unrepresentable extents and nonfinite
  aggregate sums with explicit errors. Propagate charts.Overflow and
  Allocation_Failed. Commit a replacement only after all required work
  succeeds. Failure preserves the previous data, revision, visibility, scroll
  and effects. A failed prepare publishes no partial scene or hit regions.
  Retry from valid state. Invalidate old hit geometry on a layout change and
  recompute before the next geometry-dependent input.
* Views expire on the next mutation or destruction. Keep a charts.Storage
  per simultaneous layout. Layout and nice_y_ticks invalidate each other's
  views. Label placements expire on the next label computation. Never free
  a column slice. Keep input geometry independent of in-flight GPU storage.
  Reuse contiguous arrays for slots, segments, measured labels, hit regions,
  quads and ordered draw spans. Reserve in bulk, with no widget, allocation
  or callback per bar segment.

## Reviewed presentation invariants

### Shared style and palette

`mod.rs` defines dark by default, light and application-derived tokens. Preserve
the archived HSLA constants including alpha. Accept plain theme inputs for
Bento-style mapping. Map subtle border to grid, muted text to axes and muted
tooltip, elevated surface to panel, border to panel outline and track, primary
to tooltip and value, secondary to legend and label, muted to hidden legend,
muted accent to hover and accent to donut. Critical, warning and healthy use
critical, warning and positive. Caution uses (.24,.72,mean of warning and
positive lightness,1). Support live replacement and individual overrides.
Convert normalized HSLA to Gekko straight RGBA once at the drawing boundary.

`palette.rs` defines the following deterministic operations. Preserve original
UTF-8 bytes for hashing, independent of locale, appearance order and process.

* Trim whitespace and leading hashes for hex parsing. Require six ASCII hex
  digits, reject malformed input, convert RGB to opaque HSL with zero hue
  and saturation for gray. Hash with wrapping u64 FNV-1a (offset
  0xcbf29ce484222325, prime 0x100000001b3), then xor-shift 30, multiply by
  0xbf58476d1ce4e5b9, xor-shift 27, multiply by 0x94d049bb133111eb and
  xor-shift 31, all shifts right.
* For inference only, trim and ASCII-lowercase. Prefer a nonempty trimmed
  prefix before the first slash. Otherwise apply this table in order.
  A substring match is additional to the listed prefixes. Fall back to
  the first field split on dash, underscore or colon, using other if empty.

| Family | Prefixes | Substring | Hue |
| --- | --- | --- | --- |
| anthropic | claude | anthropic | .055 |
| openai | gpt, codex, o1, o3, o4 | openai | .430 |
| google | gemini, gemma | google | .595 |
| meta | muse, llama | meta | .765 |
| amazon | kiro, nova, titan | amazon | .135 |
| deepseek | deepseek | — | .515 |
| alibaba | qwen | — | .895 |
| mistral | mistral, codestral | — | .975 |
| xai | grok | — | .675 |

For hash fields a = low 16 bits, b = next byte / 255, c = following byte /
255, unknown vendor hue uses its own a/65536. Family color uses the key's
fields, hue wrapped modulo one after adding (a/65535 − .5) × .076 to base,
saturation .58 + .26b, lightness clamp((dark ? .50 : .34) + .18c + shift,
.28,.74). Vendor/model uses inferred base and the original model key.
Arbitrary key uses a/65536, .60 + .22b and clamp((dark ? .54 : .38) + .12c,
.30,.74). Use f32 and opaque alpha. Expose each operation independently.

### Gauges and formatting

`math.rs` re-exports core math. Compose the public Odin charts functions.
Sanitize before display, geometry and classification. Fraction and percent
clamp to [0,1] and [0,100], nonfinite to zero. Remaining is default. Used
inverts only health via effective_health_percent. Use classify_threshold
with configurable stops (inclusive 15, 35, 65 defaults) and four colors.
Explicit fill wins. Default text is nearest integer percent, ties to even.
Preserve custom value strings, labels, track and text colors.

* `donut_gauge.rs` accepts fraction or percent. Default diameter 88 and
  stroke 8, minimum 1 each, nonfinite restores default. Use
  compute_donut_ring_geometry, donut_arc_cubics, progress_to_sweep_rad and
  is_full_circle. Stroke closed track clockwise from noon, omit zero fill,
  close full sweep with butt caps, support selectable partial caps (round
  default) and round joins. Thresholds opt in, otherwise use accent
  (.58,.78,.60,1) or theme accent. Center value above optional label.
* `quota_bar.rs` always uses thresholds absent override. Clip proportional
  rounded fill to pill track, height 8 by default, minimum 2. Reserve at
  least 32 points for right-aligned readout and 6 for gap. Truncate optional
  top label and muted reset subtitle with 4-point vertical spacing.
* Share one f64 formatter across Y ticks, tooltip values and total.
  Default to charts.format_compact_value with 320 bytes. Custom output
  supports Japanese units. Use Gekko text line metrics, fallback glyphs and
  line stops for wrapping and truncation at composed character boundaries.
  Measure and draw with identical font, weight and size. Allow localized
  empty, total and navigation text.

### Stacks, axes and viewport

`stacked_bar.rs` defaults to height 180, Y gutter 48, X strip 22, plot height
at least 40, target 4 ticks, gap .28, minimum bar 2, optional cap 44, no
minimum slot, top radius 3, label gap 6, tooltip margin 8, edge threshold
80, grid and legend on, empty text “No data”. Expose all as configuration.
Use logical points from top left, positive Y down. Derive projection from
actual attachment pixels and logical size. Never scale pointer coordinates.

1. Visibility starts all true. Ignore invalid toggles and unchanged setters.
   Preserve flags on replacement iff the ordered series labels including
   count match byte-for-byte, even when colors change. Otherwise reset all.
   Retain an in-range hover by index only while its slot remains visible.
   Rebuild its content and bounds, clear stale captures and out-of-range
   hover. Missing values count as zero. Extra values follow charts' missing
   flag rule (visible, fallback value color, included in total, no invented
   legend or tooltip row). Use sanitized positive values in source order.
2. Cache maximum visible-series bucket total across **all** buckets at
   replacement or visibility change. Hidden series affect neither stacks
   nor scale. A horizontal pan never changes Y ticks. For N buckets, valid
   plot width W and positive finite minimum slot m (else 0), content
   C = max(W,Nm), M = C − W. For N > 0 use S = C/N. Resolve offset x in
   [0,M]. Empty or collapsed plots have no hit or bar work.
3. Visit only slots intersecting [x,x+W), from floor(x/S) through
   ceil((x+W)/S) exclusive, clamped to [0,N]. Include partial slots, exclude
   touching ones. Compute in f64, verify boundary intersections and rebase
   near the viewport before f32 conversion. Keep global bucket indices.
   Fit mode may make every bucket visible.
4. charts.compute_stacked_bar_layout derives scale from its input. To keep
   the global scale without laying out history, append one private summary
   row to the V visible row views. Put the cached maximum in the first
   enabled series position (use the first missing flag if necessary), zeros
   elsewhere. Use an empty summary for zero maximum. Give the layout
   (V+1) × S width, then discard the summary column before any hit, label,
   instance or tooltip work. Translate real slots and segments to plot-local
   positions, set viewport plot bounds and restore global indices. Keep grid
   and scale. Test against full charts layout on small fixtures including
   hidden first series and offscreen peaks. Use empty core layout for N=0.
5. Clip grid, hover wash and then stacks to the plot. Round only upper
   corners of the top segment, radius bounded by half width and height.
   Skip degenerate rectangles. Show reversed formatted Y ticks aligned
   with grid and centered empty text for zero buckets. Measure only visible
   centers in [0,W], map compute_x_axis_labels results through their filtered
   index list and honor alignment, width and gap. Wrap legend swatches and
   labels, dim hidden entries to .42 opacity with muted text. Use actual
   wrapped bounds for clicks.
6. Steady pan cost depends on V, their values, series, ticks and measured
   visible text. No scan or scratch proportional to hidden history. Cache
   reusable shaped text by content, style and scale with bounded eviction.
   Use metal.Quad batches for flat spans and Gekko paths for curved geometry.
   Batch compatible rounded tops by style and clip. Preserve compositing
   order across quads, paths and text sprites. Draw tooltip last.

## Input and tooltip invariants

Dispatch returns consumed, redraw and ordered value effects. Expose offset,
pin, capture, visibility, hovered index, tooltip scroll and bounds for tests.
Emit HoverChanged only on transitions, LegendToggled(index,visible) once per
successful toggle, BucketClicked(index) once per qualifying release and
EdgePan(direction) on each threshold crossing. Reset transient effects every
step. Resolve targets against the current revision, with capture first,
then overlay, controls/legend and plot. Ignore nonfinite motion and deltas.
Always release capture on termination.

* `stacked_bar_tooltip.rs` uses charts.hit_test_bar_column over full slots,
  including gaps and empty stacks, with inclusive plot edges and the last
  visible slot at the right boundary. Anchor at the bar's stack top down to
  plot bottom (full plot height for no segments, minimum dimensions 1).
  Compute in window points before painting the first hovered frame and on
  every transition. Use resolve_tooltip_pointer with current plot, anchor
  and panel. Panel and bridge keep hover, plot tracks, elsewhere dismiss.
  Leave dismisses hover. Do not leave stale panel bounds when hidden.
* Measure bucket header, enabled positive named rows in order with swatches,
  divider and formatted total. Use 12-point type, 16 line height, padding
  10/8, row gap 4, swatch 8 plus gap 6, column gap 10, divider 1, anchor
  gap 8 and minimum row label 24. Call tooltip_target_width first. On
  constraint remeasure wrapped header and values at final inner width,
  truncate labels and apply row_needs_vertical_stack to rows and total.
  Pass resulting line counts to compute_tooltip_layout. Respect plot,
  viewport and constrained placement. Clip scrolling to rows with pinned
  header/footer for RowsOnly, or move all content for WholePanel. Clamp
  travel to content extent minus available extent, floored at zero. Reset
  on bucket change and clamp on reflow. Vertical wheel over overflow goes
  to the panel first, without moving the plot underneath.
* `stacked_bar_pan.rs` and the plot handlers bind **primary** down, drag and
  up despite right-click comments. Follow executable behavior and Gekko's
  primary pointer. Down in plot or panel captures window X and clears hover.
  Continue outside plot through Drag, including after Leave. Up, Move
  without button, blur, cancel and close end capture. Suppress hover and
  plot wheel during capture. A legend press/release on the same entry
  toggles once. A panel press can pan but never clicks through.
* Bucket click is an explicit extension. Save the initial plot hit and
  revision. Require release on the same bucket with maximum displacement
  under 3 logical points and no pan. At 3 points latch drag, applying the
  full horizontal displacement from down, then last X minus current X.
  Crossing and returning cannot click. Cancel pending clicks on data or
  geometry changes. This small dead zone is a deliberate change from
  immediate movement in GPUI.
* Plot wheel subtracts horizontal delta, falling back to vertical only with
  Shift and negligible horizontal input. Keep native signs, use precise
  deltas directly and multiply lines by 40. Ignore ordinary vertical input,
  zero travel and unchanged offsets. Consume and clear hover on movement.
  Drag adds its signed delta. Clamp both and repin within 1 point of M,
  resolving pinned positions to M on layout. Initially and on Latest pin
  to M. Start explicitly unpins at zero even if M=0. Resize and refresh
  follow M only when pinned, otherwise clamp without changing pin intent.
* Count outward drag only when the **previous** position was within .5
  point of that edge. Landing from the interior contributes nothing.
  Accumulate signed distance, clear on reversal, interior motion or end.
  At a finite positive threshold emit −1 left or +1 right once per move,
  reset to zero and discard excess. Disable emission for invalid thresholds.

## Native host and lifetime

Run Gekko window.run on the main thread. Display both gauges, a scrollable
stack, Japanese labels, legend and Start/Latest controls. Demonstrate data
append/replacement, theme change and visible click feedback. Route pointer,
scroll, focus, resize and key hooks through the same injectable adapter used
by windowless tests. Translate once, dispatch, apply effects and request
display on changes. Preserve dirty state on deferral. Cancel on focus loss
and close. Keep event objects call-scoped.

Prepare all resources before encoding. The window owns renderer, frame,
command buffer, pass, commit and presentation. The painter owns prepared
paths, text sprites and frame buffers until GPU retirement. Bound in-flight
slots, defer when busy, release unsubmitted work on failure. Use per-submission
completion or a fully settled window snapshot before reuse. A total completion
count cannot identify one slot. Drain before releasing painters. Never free
memory still reachable from a completion on timeout. Offscreen tests own
their queue submissions, textures, blit readback and waits.

For coordinator-only `--smoke`, suppress activation and arm a main-loop
deadline of 20 seconds. Observe initial successful submission, inject hover,
toggle, click, wheel, drag and navigation through the adapter, refresh data,
resize, then observe a changed rendered revision and settled GPU counters
before requesting close. Check each effect and close exactly once. Stop
timers on all exits. Exit 0 only for completed script, successful run and
nonzero submitted = finished = completed with no failures. Fail early close,
timeout or missing device with 1, invalid arguments with 2. An outer 25-second
foreground timeout covers startup and drain.

## Proof and replay obligations

In `proofs/Chart.lean`, define resolve(pin,x,M) on naturals as M if pinned,
otherwise min(x,M). Prove boundedness, idempotence, latest tracking under
growth, and unpinned preservation when x fits. Prove signed wheel and drag
clamps stay in range. For positive integral S,W and x+W ≤ N×S prove for
each i < N that floor(x/S) ≤ i < ceil((x+W)/S) iff
i×S < x+W and x < (i+1)×S. Derive bounds on the exclusive end and valid
global indices after rebasing. Map lemmas to the actual range and scroll
procedures with shared integer and half-point witnesses (double all lengths
for halves). Audit via Raven prove and audit, with no sorry, admits or new
axioms. This is a mathematical contract without a runtime Lean dependency.
Float rounding, conversion, allocation, event routing and pixels need native
checks.

In `chart.qnt` provide module chart, init with op="init", step and invariant
safe. Use finite fixtures with ordered label identities, lengths including
zero, small integer coordinates in half-points, viewport and slot sizes,
visibility, optional hover, press target, drag latch, last X, edge accumulator,
offset, pin, panel mode/travel and per-step effects. Generate refresh, resize,
toggle, move, leave, down, drag, release, cancel, wheel, start and latest.
Record op and all inputs in every post-state. Use deterministic fixture
rectangles for measured regions. Check bounds, flag count and reset rules,
pinned resolution, capture/hover exclusion, panel travel, no stale click,
deduplicated hover and edge direction/reset against prior state and input.

Require named runs `refresh_run`, `pin_run`, `hover_run`, `click_run`,
`edge_run`, `cancel_run` and `tooltip_run`. Each must assert intermediate
effects and produce a nonempty ITF trace. Replay each trace from fresh
production initialization. Decode only operation inputs for dispatch,
derive fixture geometry independently and compare every modeled observable
and effect at init and after each step. Reject missing, mistyped, out-of-range
or unknown inputs and mismatches with trace, step and field diagnostics.
Test tampered initial and later expected fields. Preserve seed and failing
ITF under .raven, shrink deterministic divergences and replay before and
after correction. A minimized regression fixture belongs under target tests
only in a later authorized implementation step.

## Acceptance matrix

| Scope | Required independent observations |
| --- | --- |
| Headless styles | Port archived assertions. Compare fixed external hash and HSLA vectors for empty, Japanese, slash, aliases, unknown, both polarities, hue wrap and extreme shifts. Test hex red, gray and invalid. Check every theme token, all four stop boundaries, inversion, nonfinite and override priority. |
| Geometry and formatting | Compare small full layouts with windowed results at fractional and exact boundaries, partial ends, empty/all hidden, ragged rows, peak outside viewport and toggled peak. Verify 1500 → 1.5K and custom Japanese output across ticks, rows and total. Test long values, narrow labels and series replacement with same, reordered and changed labels. |
| Independent traces | Hand-author inputs and expected effects without Quint or production helpers. For 20 slots × 40 and W=300 expect x=500, wheel +60 → 440, append one → 440, Latest → 540, Start → 0. From 0 drag X 100→140→180 emits −1 only on the second move. Check right edge, reversal, landing, lost button, outside release, click jitter, return after drag, Shift wheel and no-op propagation. |
| Tooltip and adapter | Inject window events without opening a window. Check same-frame A→B, bridge, dismissal, panel pan, wrapped legend clicks, overflow scrolling in both modes, resize while hovered, focus cancellation and identical hits at 1× and 2×. |
| Allocation and consumers | Use a tracking allocator that actually fails the nth allocation or resize. Sweep every successful-path allocation through init, data replacement, layout growth, formatting and renderer staging. Assert rollback, retry and zero leaks or double frees. Mutate caller buffers after import. Exercise two owners, stale views, checked overflow, external build and dependency closure. |
| Work bounds | At fixed slot and viewport compare 1,000 and 100,000 buckets after warmup. Count visited rows, measurements, instances, buffer growth and time separately from ingestion. Require only intersecting buckets plus constant summary work, zero warmed geometry growth and no per-segment allocation. |
| Metal pixels | At 1× and 2× use production prepare/encode into private texture, blit to aligned shared buffer, wait for Completed and decode actual pixel format. Probe independent logical regions for ring hole, clockwise partial arc, cap and seam, quota ends, stacked order, top rounding, grid, axes, clip outside plot, hidden legend, tooltip occlusion and scrolled rows. Check Japanese ink and differing glyphs against blank and missing-glyph controls. Compare flat interiors within 2 byte levels and allow one device pixel around antialiased edges. Missing device, blank output or command failure fails this gate. |
| Formal and integration | Report audited theorems, named traces, sampled model/replay counts and native checks separately. Require a deliberate replay mismatch to fail. Coordinator records finite live smoke separately from offscreen execution. |

## Verification handoff

**Status for this design turn** — source inspection only. All commands below
are prospective, unrun and have no exit status or log yet. No target sources
existed for a baseline compiler check. Run from the repository root after
implementation with the pinned tools and existing .raven/raven. Use an idle
verification slot since Raven can share runner paths. No concurrent GUI or
whole-repository run. No vendor, sibling, task, dependency or git changes.

Run this foreground shell block sequentially. Keep the printed absolute
directory and the exit status and full log path for every check. The wrapper
stops at the first failure. A missing exit record, interrupted output or
incomplete log never passes. Inspect the named trace list and linked libraries
as well as exit codes.

```sh
set -eu
root="$HOME/.builds/odin/emaki"
mkdir -p "$root/tmp" .raven
scratch=$(mktemp -d "$root/tmp/chart.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" TMP="$scratch" TEMP="$scratch" PYTHONDONTWRITEBYTECODE=1
out=$(mktemp -d "$PWD/.raven/chart-view.XXXXXXXX")
printf '%s\n' "$out"
p=odin/chart_view
deps=.agents/skills/odin-package-design/scripts/deps.py
chart_check() {
  name=$1
  shift
  log="$out/$name.log"
  rc=0
  mise exec -- "$@" >"$log" 2>&1 || rc=$?
  printf '%s\t%s\n' "$rc" "$log" >>"$out/status.tsv"
  return "$rc"
}
chart_check headless python -B "$deps" "$p/interaction" --require odin/charts --forbid vendor/gekko --forbid vendor/raven
chart_check painter python -B "$deps" "$p" --require "$p/interaction" --require vendor/gekko/text --require vendor/gekko/paths --require vendor/gekko/metal --forbid vendor/gekko/window
chart_check runner-deps python -B "$deps" "$p/replay" --require "$p/interaction" --forbid vendor/gekko
chart_check host-deps python -B "$deps" "$p/example" --require vendor/gekko/window --require vendor/gekko/metal
chart_check prove .raven/raven lean prove "$p/proofs/Chart.lean"
chart_check audit .raven/raven lean audit "$p/proofs/Chart.lean"
chart_check model .raven/raven quint check "$p/chart.qnt"
chart_check named quint test "$p/chart.qnt" --main chart --match '_run$' --backend typescript --seed=12345 --out-itf "$out/{test}.itf.json"
chart_check sampled quint run "$p/chart.qnt" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
chart_check runner odin build "$p/replay" -vet -vet-packages:main -out:"$out/replay"
chart_check links otool -L "$out/replay"
for case_name in refresh pin hover click edge cancel tooltip; do
  chart_check "$case_name-run" "$out/replay" "$out/${case_name}_run.itf.json"
done
chart_check random env RAVEN_RUNNER="$p/replay" .raven/raven quint test "$p/chart.qnt" safe 100 60 12345
for entry in interaction tests/consumer replay example tests/render_consumer .; do
  label=$(printf '%s' "$entry" | tr '/.' '__')
  chart_check "$label-test" odin test "$p/$entry" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/$label-test"
done
chart_check speed odin test "$p/interaction" -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/speed"
chart_check app odin build "$p/example" -vet -o:speed -out:"$out/chart"
chart_check app-links otool -L "$out/chart"
```

The coordinator alone may add the following line after app-links in the
same block during a dedicated live GUI slot. The coordinator owns task
integration and the separate full `mise run test` gate.

```sh
chart_check smoke python -B -c 'import subprocess,sys; subprocess.run([sys.argv[1],"--smoke"],timeout=25,check=True)' "$out/chart"
```
