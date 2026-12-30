# Darwin chart painter and window acceptance design

Odin dev-2026-12 on macOS Metal. [The reviewed parent contract](../design.md)
governs behavior. The rules below specialize its presentation, ownership and
native checks for the current checkout. The one-slot policy, buffer binding
and test fixtures are design decisions for review. This step delivers only
this document. No implementation, independent approval or passing gate is claimed.

## Scope and source decisions

The reference is `.raven/chart-reference/crates/emaki-gpui/src/kit/charts`
at the revision recorded in the parent. Follow `stacked_bar.rs` for layering,
`stacked_bar_tooltip.rs` for content and `stacked_bar_pan.rs` for gestures.
Use the parent’s primary-button, click and visible-range rules where they
specialize GPUI. Follow `donut_gauge.rs` and `quota_bar.rs` for composition.
The existing interaction and charts APIs own the equivalents of `mod.rs`,
`palette.rs` and `math.rs`. Never fork their styles, thresholds, formatting,
scale, hit testing or viewport arithmetic.

| Future location under odin/chart_view | Contract |
| --- | --- |
| Root Darwin .odin files, package chart_view | Import interaction (package chart_interaction), ../charts, Gekko metal, paths and text, and required Odin/Darwin libraries. Expose painter initialization, measurer, prepare, encode, discard, retire, stats and destruction. Keep caches, FFI ownership and batching helpers private. No window dependency. |
| example | Main owns window.run, chart, painter, controls, adapter, timer and smoke checks. Import the public packages. No application imports from diagram_window or strip_window. |
| tests/render_consumer | External importing package. Own a real offscreen renderer and verify public calls without a window. |
| metal_notes | All workflow reports and any required new lifetime Lean and Quint artifacts. Generated traces, logs and binaries belong under the repository .raven directory. |

Leave existing files, interaction, tests/consumer, replay, proofs, chart.qnt,
vendor, dependencies and tasks untouched. Route headless gaps to the interaction
owner through reports. The coordinator owns GUI execution and the full suite.

## One measured scene per revision

1. A single host thread owns stable, noncopyable Chart and Painter addresses.
   Initialize zero owners with an explicit grow/free allocator. Borrow the
   ready renderer until painter destruction. Install the painter's Measurer
   with chart_set_measurer before layout or input. Keep its context live until
   detached or chart destruction. Set chart_set_bounds with the chart origin
   and full logical window viewport. Reflow after changes before hit testing.
2. Acquire chart_scene and check status and validity. Resolve chart_text spans,
   bucket and series labels, colors, chart_hover, config and theme synchronously.
   Borrow scene, gauge strings and other input only during preparation. Copy
   retained bytes and lower geometry into owned records. No chart pointer,
   temporary string or borrowed slice survives into encoding. Stamp the prepared
   frame with scene revision, host content revision and target metrics. Discard
   stale unsubmitted work on resize or replacement. A submitted frame remains
   immutable even when the chart changes.
3. Use exactly Scene.columns for [first_bucket,last_bucket), including partial
   slots. Use global bucket indices for hover and labels. Interaction already
   rebases positions and removes its private peak row. Add plot origin once to
   local grid, ticks and segments. Legend rects, anchor and tooltip bounds are
   already window coordinates. Never subtract scroll again. Use logical points,
   top left origin, Y down. Derive both scale components from actual texture
   pixels and logical extents. Never scale event positions.
4. Use Gekko text.line_init, line_metrics and line_stops with CoreText fallback.
   Width is typographic advance. Fit returns the longest fitting UTF-8 prefix
   at a composed stop, zero if none. Verify prefix advances when shaping changes
   at a break. Use interaction.text_break at final width and require agreement
   with scene line counts. Use scene label_len and truncation flags, reserving
   the ellipsis. Position baselines from metrics. Rasterize and upload the same
   face, weight, size and scale used for each measured run. Use one 12 pt style
   for all interaction measurements and matching sprites because Measurer has
   no role parameter. Gauge value and caption styles can be measured separately.
5. Cache owned UTF-8 keys by content, face, size, weight and scale, including
   color for baked sprites. Check equality on hash collisions. Keep separate
   bounds on entries and bytes. Pin live references, evict only unpinned entries
   and reject capacity exhaustion explicitly. Keep CPU measurement scratch
   independent of submitted GPU storage so input can continue. Destroy temporary
   bitmaps after upload and each owned line, sprite and prepared path exactly once.

### Coordination gaps

Measurer callbacks have no error result and chart_dispatch returns an empty
result on failed preparation. Preflight chart_prepare before dispatch, latch
native measurement errors in the context and reject affected scenes before
dispatch or encode. Reinstall the measurer to invalidate cached bad metrics
before retry. Report failures and any need for transactional dispatch upstream.
The no-fit fallback in interaction/text.odin advances by rune plus selected
zero-width marks. Check it against CoreText stops for narrow joined sequences.
Report any split and reject the affected layout instead of drawing a different
wrap from hit geometry. Custom formatter output beyond FORMAT_STACK currently
allocates during reflow. Measure that separately and report it to interaction.
Do not patch these files here.

## Ordered rendering

Prepare all draw spans, instance storage, paths and sprites before opening
the pass. Validate device, BGRA8Unorm, single sample, nonzero pixel dimensions,
finite logical size and matching prepared target. The host clears once, stores,
sets a full viewport, lends an active encoder and attachment, and ends encoding
on every path. The painter never commits, presents or releases borrowed objects.
Follow strip_window/encode.odin for rebinding and diagram_window/gpu_test.odin
for readback. Restore full viewport and scissor between emitters and on return.
Intersect clips with target and host clip before converting to half-open device
boxes. Skip empty intersections. Preserve original shapes at clip edges.

| Order | Required coverage |
| --- | --- |
| Host background, controls and gauges | Apply current dark/light tokens and overrides through color.hsla_to_rgba once, preserving straight alpha. Clip each gauge to its assigned box. |
| Plot | Clip to plot. Draw enabled 1 pt gridlines, full hovered slot wash including gaps, then positive segments in source order. Use value_text for unnamed series. Round only the upper corners of is_topmost with radius min(configured radius, width/2, height) when positive. Center localized empty text only for zero buckets. |
| Axes and legend | Clip to respective strips. Right align formatted Y ticks at the supplied clamped tops, respecting grid values even with grid disabled. Use X_Label.left_x, max_width, alignment and global bucket. Draw wrapped legend in actual click rects with round 8 pt swatches and 5 pt gap. Hidden swatch and muted label use .42 opacity. |
| Tooltip last | Escape plot clip, retain host viewport clip. Paint active bounds with rounded 8 pt panel and border, then clipped header, named rows, swatches, divider and total. Use the current hovered bucket on the first frame. Never reconstruct panel placement. |

Use TT constants, 16 pt lines and the scene's stacked flags and line counts.
Start inside 10/8 pt padding. Header consumes its lines plus 4 pt gap. Rows
consume their lines plus 4 pt between rows. Footer consumes 1 pt divider and
total lines. Right align values and wrap stacked values below labels. For
RowsOnly subtract travel only from rows inside scroll_avail, pinning header
and footer. For WholePanel subtract travel once from all inner content and
clip it together. None uses zero travel. Panel background and border stay fixed.

For the donut use interaction.Donut and its color and text helpers. Use charts
compute_donut_ring_geometry, progress_to_sweep_rad, donut_arc_cubics and
is_full_circle. Stroke the closed track from noon clockwise, then progress
with round joins. Omit zero fill, close full sweeps with butt caps and honor
partial round, square or butt caps. Center value above optional label. For
quota use quota_fill_fraction, quota_fill_color and quota_text. Used mode
inverts health only. Reserve max(32 pt, measured readout) on the right plus
6 pt gap. Clamp remaining width at zero. Intersect the proportional rounded
fill with the pill silhouette even for tiny fractions. Truncate label and
muted reset subtitle with 4 pt vertical gaps.

### Instance and work bounds

Use contiguous metal.Quad records and metal.quad_pixel_box coverage. Gekko's
emit_quads copies batches with setVertexBytes. For persistent instance storage
bind the Gekko renderer pipeline directly to a reusable shared MTL.Buffer at
vertex index 0. Match shaders.metal and metal.Quad_Constants with 32-byte
records of NDC edges and straight RGBA. Check offsets, stride, alignment,
capacity, byte products and native integer conversions before writing. Use
aligned run starts and four-vertex instanced triangle strips with base instance
zero per binding. Compare output against emit_quads including 127/128 boundaries.
Use paths.emit_paths and text.emit_draws in the same pass. Merge only adjacent
compatible spans. Batch disjoint rounded tops by style and clip when order is
preserved. Cache prepared geometry for repeat draws. Keep changing geometry
in reusable bulk storage and count any native path rebuilds separately.

For V visible buckets, work scales with V, their values, series, ticks and
visible text. No history walk, per-segment allocation, widget or callback.
Reserve arrays in bulk. Track warmed heap calls as well as capacity growth,
cache misses, uploads, native buffer creation and draw runs. Require zero
painter heap calls for warmed repeated frames within capacity. Exercise pans
and hover with warmed working sets. Report cold misses and any allocation
during changing geometry explicitly. A stable capacity alone proves nothing
about temporary allocations.

## Retirement invariant and failure paths

Use one outstanding frame per painter and Gekko's existing whole-window drain.
This trades overlap for simple ownership. No custom Metal completion block,
per-slot completion counter or FIFO assumption is needed. The example is the
sole submitting host for this window. A caller may mutate or free frame storage
only before encoding, after proven abandonment, or after terminal GPU use.
Record owner identity, checked monotone generation, sequence, revision, outcome
and retirement reason. Reject stale, duplicate, wrong-owner and wrapped tokens.

| Observation | Allowed action |
| --- | --- |
| Idle, valid target | Reserve one generation. Stage privately. On failure unwind acquisitions in reverse, publish no partial list, keep dirty and allow retry. |
| Prepared | Encode once or discard before use. A failed encode requires host abandonment of the entire command buffer. Never submit a partial pass. |
| Encoded window attempt with sequence s | Freeze immediately. Draw success alone cannot establish submission. Reconcile only after the hook unwinds, outside nested dispatch. Gekko session.odin assigns submitted + 1 before draw and increments only just before commit. |
| Next nonnested draw, timer or drained close | With no intervening submissions, submitted = s−1 proves abandonment. submitted = s requires gpu_snapshot.settled for successful retirement. Any other count is a protocol error. Never infer retirement from a delta in finished. |
| Busy or nested draw | Do no writes to the frame. Use window.defer_frame, retain dirty revision and arrange a main-loop timer to request_display once reusable. Do not spin or wait in draw. |
| GPU error, close or timeout | Stop admissions. A failed frame cannot settle successfully. Gekko window_cleanup invokes close after all committed handlers finish, before renderer release. Use that barrier for failed terminal cleanup. Timeout records failure and retains reachable storage until drain. |
| Offscreen | The caller owns the command buffer, texture, blit and wait. Discard only if irrevocably unsubmitted. Retire the matching generation after waitUntilCompleted and terminal status. Error fails the test even when safe to free. |

Destroy only after all work is accounted for. Stop timers, cancel input,
detach the measurer or destroy chart, release frame and cache resources,
destroy text and path painters, zero owners and finally let the host release
its renderer. Check partial initialization, double destruction and two owners.

Gekko owns the drain barrier. Its proofs do not automatically cover a new
generation or reconciliation protocol. Unless reusing a verified primitive
covering the complete transition, require `metal_notes/Lifetime.lean` and
`metal_notes/lifetime.qnt` before implementing new nontrivial lifetime logic.
Prove occupancy in {0,1}, immutable outstanding generation, no reuse before
abandonment or terminal evidence, and at most one retirement per acquisition.
Model init, reserve, failure, encode, abandon, commit, defer, completion,
stale token, timeout and close. Record op and inputs in post-states. Check
safe and named success, abandonment, delayed failure and stale-token runs.
Compare production observations from independent inputs in native tests.
Report theorem assumptions, sampled coverage and native races separately.
No claim about Metal execution follows from an arithmetic proof. Leave the
parent chart model and its replay entirely to the interaction workflow.

## Example and acceptance matrix

Run window.run on the main thread. Display Japanese data, both gauges,
scrollable stack, Start/Latest and visible click feedback. Use the same
injectable adapter for real hooks, windowless tests and smoke. Translate once,
consume ordered effects before the next chart operation, propagate unconsumed
events and request display on changes. Respect capture, panel, controls,
legend and plot priority. Keep native events call-scoped. Cancel on blur and
close. Coalesce reentrant resize, invalidate stale geometry and suspend zero
targets until valid metrics arrive.

| Gate | Independent evidence required |
| --- | --- |
| Imports and public API | Build external consumer and example. Verify root includes interaction, charts, metal, paths and text, excludes window. Verify headless excludes Gekko. Inspect linked application libraries. |
| Measurement | Japanese 日 and 月 produce distinct nonblank ink against blank and missing-glyph controls. Check combining kana, joined clusters, ellipsis, fitting boundaries, long Japanese units, 1500 → 1.5K, custom rows and total, cache invalidation on scale and theme. |
| Real pixels at both 1× and 2× | In both themes use production prepare and encode into private BGRA8Unorm, blit to shared storage with 256-byte aligned rows, commit, wait for Completed and decode BGRA to RGBA. Use hand-selected logical probes independent of painter output. Allow ±2 byte levels inside flat regions and one device pixel around antialiasing. Missing device, blank output or GPU error fails. |
| Gauge probes | Check clear hole away from text, quarter sweep top to right, all caps, zero and full seam, stroke clamp, quota tiny and full ends, threshold boundaries 15/35/65, Used, override, nonfinite and narrow readout. |
| Stack probes | Nonzero origin, fractional clipping on both ends, offscreen peak, hidden first series, ragged extras, all hidden vs empty, rounded top and square base, hover over grid under bars, labels and wrapped legend. Check sentinel pixels beyond each clip. |
| Panel probes | Same-frame A→B, bridge and dismissal, tooltip crossing plot and axes, narrow stacked total, both scroll modes at zero and maximum travel. Verify pinned and moving ink, clipping, panel wheel priority and reflow. |
| Input | Same hits at both scales. For 20 slots × 40 and width 300 expect 500 → 440 on +60 wheel, append → 440, Latest → 540, Start → 0. Verify Shift lines ×40, ordinary vertical propagation, 3 pt latch, outside release, lost button, blur, panel drag without click, wrapped toggle once and edge −1 only on second 40 pt outward drag from zero. |
| Lifetime | Inject allocation and resize failures at every successful-path site, failed uploads, abandoned attachment, nested draw, busy retry, delayed completion, error and timeout. Assert unchanged live bytes, no double release, no leaks after drain and successful retry. Hold a real command across chart replacement and verify old pixels before reusing storage. |
| Cost | Compare 1,000 and 100,000 rows at fixed viewport and slot width after warmup. Record visited rows, measurements, instances, allocations, buffer growth, cache high water and timings apart from ingestion. Compare repeated, panning and alternating hover frames. |
| Coordinator smoke | Suppress activation, arm 20 s main-loop deadline. Observe first successful submission, inject hover, toggle, click, wheel, drag, navigation, append/replacement and theme change. Call window.resize_content_by and require changed native metrics, revision and successful rendered submission. Assert effects and settled counters before requesting close once. Stop timers on every exit. |

Smoke exits 0 only for completed script, successful run, one close and nonzero
submitted = finished = completed with no failures. Early close, missing device,
timeout or mismatch exits 1. Invalid arguments exit 2. Use a 25 s outer timeout.

## Verification handoff

Round 2 changed the painter, example and tests without a runnable shell; see
`review-r2.md` for exactly which checks are unrun. The commands below are the
full gate (the replay lines and the root test, which includes
`lifetime_boundary_test.odin`, were added in round 2). Foreground commands from
repository root follow. Use an idle verification
slot. Preserve the printed absolute directory, complete logs and final status
per check. Interrupted, missing or truncated evidence cannot pass. Run the
formal lines when the new protocol is required. The coordinator alone runs
the last two checks, in the same initialized shell.

```sh
set -eu
export ODIN_BUILD_ROOT="$PWD/.raven/odin-build"
mkdir -p "$ODIN_BUILD_ROOT/tmp"
scratch=$(mktemp -d "$ODIN_BUILD_ROOT/tmp/chart.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
export TMPDIR="$scratch" TMP="$scratch" TEMP="$scratch" PYTHONDONTWRITEBYTECODE=1
out=$(mktemp -d "$PWD/.raven/chart-metal.XXXXXXXX")
printf '%s\n' "$out"
p=odin/chart_view
notes=$p/metal_notes
deps=.agents/skills/odin-package-design/scripts/deps.py
chart_metal_check() {
  name=$1
  shift
  log="$out/$name.log"
  rc=0
  "$@" >"$log" 2>&1 || rc=$?
  printf '%s\t%s\n' "$rc" "$log" >>"$out/status.tsv"
  return "$rc"
}
chart_metal_check headless mise exec -- python -B "$deps" "$p/interaction" --require vendor/gekko/color --forbid vendor/gekko/gpu --forbid vendor/gekko/window
chart_metal_check painter mise exec -- python -B "$deps" "$p" --require "$p/interaction" --require odin/charts --require vendor/gekko/metal --require vendor/gekko/paths --require vendor/gekko/text --forbid vendor/gekko/window
chart_metal_check host mise exec -- python -B "$deps" "$p/example" --require vendor/gekko/window
chart_metal_check prove mise exec -- .raven/raven lean prove "$notes/Lifetime.lean"
chart_metal_check audit mise exec -- .raven/raven lean audit "$notes/Lifetime.lean"
chart_metal_check model mise exec -- .raven/raven quint check "$notes/lifetime.qnt"
chart_metal_check named mise exec -- quint test "$notes/lifetime.qnt" --main lifetime --match '_run$' --backend typescript --seed=12345 --out-itf "$out/{test}.itf.json"
chart_metal_check sampled mise exec -- quint run "$notes/lifetime.qnt" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
chart_metal_check replay-build mise exec -- odin build "$notes/replay" -vet -vet-packages:main -out:"$out/lifetime-replay"
for itf in "$out"/*_run.itf.json; do
  chart_metal_check "replay-$(basename "$itf" .itf.json)" "$out/lifetime-replay" "$itf"
done
chart_metal_check replay-random mise exec -- env RAVEN_RUNNER="$notes/replay" .raven/raven quint test "$notes/lifetime.qnt" safe 100 60 12345
# Deliberate tamper: a mutated trace must be rejected (exit 1 is the passing result). The
# snippet below was run verbatim in rounds 2 and 3 and is rejected with STATE_MISMATCH
# ("field st.phase: expected 5 actual 1").
python3 -I - "$out/success_run.itf.json" "$out/tampered.itf.json" <<'PY'
import json, sys
t = json.load(open(sys.argv[1]))
t["states"][-1]["st"]["phase"] = {"#bigint": "5"}
json.dump(t, open(sys.argv[2], "w"))
PY
rc=0
"$out/lifetime-replay" "$out/tampered.itf.json" >"$out/replay-tamper.log" 2>&1 || rc=$?
test "$rc" = 1
for entry in . example tests/render_consumer; do
  label=$(printf '%s' "$entry" | tr '/.' '__')
  chart_metal_check "$label-test" mise exec -- odin test "$p/$entry" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/$label-test"
done
chart_metal_check speed mise exec -- odin test "$p/tests/render_consumer" -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/speed"
chart_metal_check app mise exec -- odin build "$p/example" -vet -o:speed -out:"$out/chart"
chart_metal_check links otool -L "$out/chart"
```

```sh
chart_metal_check smoke mise exec -- python -B -c 'import subprocess,sys; sys.exit(subprocess.run([sys.argv[1],"--smoke"],timeout=25).returncode)' "$out/chart"
chart_metal_check suite mise run test
```
