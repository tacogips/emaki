# Bento view design and acceptance contract

Design only, for Odin dev-2026-12 on macOS Metal. The review basis is
`.raven/bento-reference/{bento.rs,bento_icons.rs,icon_button.rs}` at
`6937479`, plus the presentation helpers in the adjacent `bento_grid.rs`.
The public contract is observable composition, appearance and behavior.
Replace GPUI elements and callbacks with data, measured layout, routed
events and typed effects. No Rust runtime, new dependency, changes to
`odin/bento_grid`, shared tasks or vendor sources. All proposed packages
live under `odin/bento_view`. All acceptance evidence is pending.

## Consumers and ownership

| Proposed entry | Contract and dependencies |
| --- | --- |
| `interaction` | Headless view owner and reducer. Uses the standard library, `odin/bento_grid` and the headless Gekko packages `color`, `popup` and `ui`. Export value types for themes, content, controls, stable keys, metrics, measured extents, events, effects and read-only snapshots. Expose init, replace, resize, layout, route, inspect and destroy. Also keep pure frame retirement transitions here so replay exercises production decisions without a GPU. |
| `.` | Reusable painter imports interaction and directly uses `vendor/gekko/gpu`, `vendor/gekko/shapes` and `vendor/gekko/text`. Expose measurement, prepare, encode into a borrowed pass or encoder, discard, observe submission, complete, stats and drained destruction. Support standalone primitives in arbitrary bounds as well as grid scenes. No application singleton or window requirement. |
| `example` | Real main-thread Gekko window. Own content, view, painter, timer, input translation and effect handling. Use `vendor/gekko/window` hooks for init, resize, pointer, scroll, key, focus, draw and close. Keep demo actions and smoke scheduling here. |
| `replay` | Import interaction and `vendor/raven/quint-odin` only beyond standard libraries. No window, font service or Metal. |
| `tests/consumer`, `tests/render_consumer` | External users of the headless and painter APIs. Test through public calls. Keep storage and encoding helpers private. |

Follow `ODIN-PACKAGES.md`. Use `odin/chart_view/prepare.odin`, `encode.odin`,
`lifetime.odin`, `example/{app,adapter,smoke}.odin` and
`tests/render_consumer/render_test.odin` as patterns. No chart import.

Single writer, stable addresses, no copies of live owners. Initialize from
zero with an explicit allocator. View owns its Grid, copied UTF-8 bytes,
panel and child records, layout banks and bounded effect storage. Key
references by value, string storage by offsets. Borrow inputs for the call,
snapshots through the next successful mutation or destruction, effects
through the next dispatch. Consume effects synchronously without reentry.
Copy anything retained from ITF, native events or grid slices. A painter
owns its caches, native resources and frame storage, borrows a live renderer
until destruction and takes no dependency on mutable view memory after
prepare. Destroy in reverse acquisition order with the original allocator,
including partial init, zero released owners and destroy the grid exactly once.

## Reference coverage

Dimensions below are logical points. Preserve mutable theme tokens, custom
colors, arbitrary labels and descriptions, optional content, independent IDs
and explicit selected, checked, compact, collapsed and enabled inputs.
Expose each row outside the example.

| Source surface | Required rendering and behavior |
| --- | --- |
| BentoTheme, dark, light, default, from_window_appearance | Copy both HSLA tables exactly, including tint, three surfaces, two borders, three text levels, accent and muted accent, positive, warning and critical. Default dark. Dark and vibrant dark map to dark, light and vibrant light to light. Preserve translucency over caller content. Card radius 12, tile radius 8, padding 14. |
| opaque_hsla, bento_icon_theme, IconTheme, button_colors | Opaque copy changes alpha alone. Preserve independent ten-token IconTheme default. Derived idle triple is subtle surface, secondary text, subtle border. Active uses muted accent, primary text, accent. Hover uses elevated surface only when inactive. Tooltip uses opaque elevated surface, border and primary text. |
| bento_card, bento_section_header, bento_stat_tile | Column with surface, unit border, token padding and gap 10. Centered header row with gap 8, small semibold secondary title and optional right-aligned muted subtitle. Inset tile uses subtle fill and border, padding 12 horizontal and 10 vertical, gap 2, small muted label, large semibold primary value and optional small secondary detail. Truncate each independently. |
| bento_toggle_switch, bento_pill_button | Track 40×22 with 18 knob or 30×17 with 13 knob, inset 2. Off left on border color, on right on positive. White knob alpha .96 with unit black border alpha .12. Pill padding 9×4, radius 6, unit border, small normal idle or semibold active using the derived triples. |
| bento_header_icon_btn, bento_disabled_header_icon_btn, bento_sidebar_toggle_button | Center text or glyph in 26 square, radius 6, unit subtle border, subtle surface and secondary text. Hover elevates surface and strengthens border. Disabled keeps size, muted text, group opacity .42. Sidebar glyph 16×12, radius 2.5, outlined and divided at 5, left fill at .45 only when expanded. |
| tooltip_view, render_icon, icon_button, icon_label_button | Standalone bordered small tooltip with padding 8×4 and radius 5, also shown for hovered descriptions including selected buttons. Keep inside viewport and dismiss on leave, press or invalidation. Unit-bordered icon shell 28 square, radius 6, icon 15. Single-line labeled variant height 26, horizontal padding 8, radius 5, gap 5, icon 14. Preserve active foreground on both children. Enabled buttons indicate pointer cursor. |
| bento_drag_grip, bento_loading_spinner | Two columns by three rows of 2.5 dots, gaps 2.5, trailing padding 2, supplied color at .65 opacity. Center spinner and muted small label with gap 10 and supplied minimum height. Ring 22 square, radius 9, 28 segments, subtle border stroke 2.2. Accent arc from supplied radians through .66 turn, 20 segments, stroke 2.4. Host animates visible spinners and can hold a deterministic phase. |

Port the 16 IconKind paths from `icon_button.rs` individually. The inventory
is OpenPdf, OpenImages, Back, Forward, PdfView, CanvasView, RunOcr, Menu,
Settings, Toc, Search, Chat, History, Pin, Close and Library. Preserve all
source vertices, closures, filled dots, 18-segment circles and stroke widths.
Center the shorter side in the bounds, scale from 16 and clamp stroke to at
least one logical point. Empty bounds emit nothing. Support caller size and
color. Separately expose the five `bento_icons.rs` vectors including inline
badge use. Settings gear is 16 with radii 2.4/5/6.8, 16-segment rings and
eight teeth. Close X is 15 with inset 3.5. Refresh is 16 with a 24-segment
arc from −π/4 through 1.55π and a two-line head. Sliders are 15 with knobs
at .30/.72/.42. Warning triangle is 15 with separate stem and dot. Preserve
their own strokes and geometry even where generic icons have similar names.

The archived grid adds a floating drag chip (12×7 padding, radius 8,
elevated surface, accent border, semibold primary label) and placeholder
(card radius, padding 14, gap 10, minimum design height 124, muted accent
at .32, two-point accent border at .75, label at .85 and “Drop here”).
Use three rounded 10-high bars at .72/.52/.85 of inner width, gap 8,
top inset 4 and accent at .18. Clip to the supplied cell even if shorter.

**View extensions.** Provide inline semantic badges with optional vector and
text, plus stable, individually removable chips and an add action. Support
host-owned chip lists through keyed effects. In the example, use panel
visibility chips in all-items order. Remove hides a panel, add restores a
chosen hidden panel, including from all-hidden. Keep restoration reachable
without any visible cards. These controls are distinct from the drag chip.
Provide selected, disabled, hover, press and visible keyboard focus feedback
across controls. Disabled dominates interaction and preserves layout.

## Reviewed invariants and event policy

1. **One layout authority.** Use `grid_init`, `grid_load` with Item heights
   and saved Raw_Rows, `grid_set_metrics`, `grid_all_items`, `grid_visibility`
   and `grid_set_visible`. Read persistence via `grid_rows` and visibility.
   Use `grid_committed` for routing and scroll extent and `grid_view` for
   paint. Never inspect storage, normalize, repack rows, infer drop zones
   or implement projection locally. Accept the grid's narrow flag, cell
   sizes, row breaks, hidden partner fallback and rejection semantics.
   Refresh borrowed slices after every successful mutation. Preserve status,
   changed flag and revision separately from view dirtiness.
2. **One coordinate system.** Use top-left logical points, y down. Window
   pointer coordinates already have these units. With grid origin zero,
   screen = viewport origin + content − (0,scroll). Invert once for input.
   Clamp scroll to [0,max(0,committed height − viewport height)] after
   every extent change. Subtract raw precise wheel dy or 16 points per
   nonprecise line over the viewport. Keep fixed controls outside this
   transform. Recompute hover after scroll. Never clamp a miss to a hit.
   Reject nonfinite or unrepresentable inputs before conversion. Suspend
   drawing and targeting for empty drawable or viewport.
3. **Paint and hit agreement.** Measure actual shaped text before publishing
   geometry. Intersect each child with its allocated slot, parent clips and
   viewport. Use half-open rectangles, reverse paint order for hits, inert
   decorations and no click-through under disabled controls. Reserve fixed
   action space before flexible text. Wrap chip rows, truncate at shaped
   cluster boundaries with ellipsis when it fits, suppress empty content.
   Preserve glyph bearings and baselines. Apply the same clip to paths,
   text, shadows if present and overlays. For device pixel centers use
   edges ceil(scale × edge − 0.5), clamped to actual attachment dimensions.
   Use checked wide intermediates and skip empty scissors. Scale only at
   rasterization. Stamp layout by content, metrics, scroll and grid revision.
   Invalidate stale targets before dispatch, including on scale-only changes.
4. **Identity.** Key by scope, optional panel ID, role and stable local ID.
   Zero and maximum u64 are valid. Reject duplicate child keys in a scope.
   Tab and Shift-Tab cycle enabled controls in committed reading order.
   Scroll keyboard destinations into view. Keep surviving focus through
   reorder, preview, redraw, theme and resize. If removed or disabled,
   prefer the same panel's restore action, then next surviving key in old
   order, then previous, then first enabled or none. Keep focus distinct
   from hover, press, selection and keyboard drop anchor.
5. **Exclusive capture.** Idle, armed control, pointer drag and keyboard
   drag are mutually exclusive. Primary down on an enabled control focuses
   and arms its key. Track drag and up outside the card and window through
   Gekko's primary stream. Leave clears hover only. Fire once on matching
   up inside the same live clipped key, then disarm. No action on down,
   mismatched release, duplicate up or disabled input. Ignore nested starts.
   Space/Return on an enabled focused control emits the same effect once,
   ignoring repeat. Propagate unhandled shortcuts. Consume each handled
   event once. Effects carry IDs and intended changes, never child indices.
6. **Pointer drag.** Only a visible grip starts `grid_begin_pointer`. Save
   revision, returned token and modality. Call `grid_move_pointer` against
   committed geometry. For a finite point outside the viewport force a
   guaranteed grid miss even when offscreen content exists, retaining the
   real pointer for the clipped chip. On up inside call `grid_commit_pointer`
   with the fresh release point even if no move arrived. Outside or on
   No_Target explicitly `grid_cancel` the matching session. A missed commit
   alone leaves the core busy. Never commit the last hover by default.
7. **Keyboard drag.** Space/Return on a grip calls `grid_begin_keyboard`.
   Start anchor navigation at the dragged ID. Up/Left step backward and
   Down/Right forward in committed visible order, skipping the dragged
   ID, wrapping when needed. Pass the chosen ID and actual direction to
   `grid_move_keyboard`. Reveal the destination and keep focus on the
   dragged key. Space/Return commits a valid target with
   `grid_commit_keyboard`. With no candidate stay cancellable. Escape
   cancels. Block ordinary activation and focus traversal during drag.
8. **Preview and interruption.** Skip dragged content, draw the marked
   placeholder only when targeted and position the pointer chip from the
   grid ghost and grab offset. Keyboard has no floating chip. No overlay
   participates in hits. Committed rows and hidden flags survive cancel.
   Escape, focus/capture loss, close, wheel before scrolling and changed
   viewport cancel capture. Changed grid edits can already retire the
   session, so reconcile through `grid_session` before cancelling. Preserve
   sessions on grid no-ops. Reject stale sequence, token, revision and
   wrong modality without releasing a newer owner. On a failed terminal
   event explicitly clean up only its still-current capture. Distinguish
   that cleanup from the rejected grid call. Never wrap counters.

## Failure and Metal lifetime

Preflight lengths, UTF-8, finite positive required dimensions, products,
offsets, device limits, narrowing, generations and effect capacity. Stage
replacement bytes, keys, extents and worst-case layout storage before a
fallible grid edit. After success publish by infallible swap. No sequence
of independent grid mutations may masquerade as one atomic edit. Failed
replacement leaves the previous owner, focus and output usable. A later
paint failure cannot undo a committed user edit. Mark it dirty, block stale
hits and retry. Check allocator errors and returned lengths, native nils,
font, texture, pipeline and upload failures. Never publish truncated content,
silently drop a control, issue partial effects or submit a partial pass.

Cull against the effective clip before generating instances, shaping new
offscreen text or uploading. Retain measured extents needed for navigation.
Use contiguous reusable instance arrays, ordered spans, persistent Metal
buffers, shared pipelines, cached vector geometry and bounded text sprites
or atlas pages keyed by actual text, face, weight, size, scale and relevant
style. Include color for baked pixels. Reuse spinner geometry with a phase
transform. Batch adjacent compatible draws while preserving translucent
source-over order. Convert HSLA consistently with the target and blend
convention, applying alpha once. Validate attachment format, device, sample
count and dimensions. Restore viewport and scissor for the caller. No
per-item heap allocation on warm paint or per-item native buffer creation.

For rounded fills, borders, dots and tracks, instance a unit quad with
rect, radii, stroke, color and clip data. Use shared immutable vector meshes
or cached coverage masks with per-instance transforms and tint. Group glyph
quads by atlas page within ordered spans. Check full keys on hash matches.
Pin entries at first reference during preparation, including references
from earlier spans of that same frame. Evict only unpinned entries. If the
visible working set cannot fit, return an explicit capacity error and unwind
the reservation. Grow buffers by checked bulk replacement while idle or
reserved. Skip uploads for unchanged ranges. Count actual draws and bytes.

Use one outstanding generation per painter, identified by owner and
nonrepeating generation. Acquired minus retired is zero or one.

| Phase | Permitted transition and evidence |
| --- | --- |
| Idle → reserved → prepared | Reserve before touching staging. Failure unwinds. Discard only unencoded work. Busy or nested draw defers without writing and schedules a retry. |
| Prepared → encoded | Freeze every referenced buffer, atlas region, sprite, path and native handle. The host owns submission. On encode error abandon the entire command buffer and require evidence of non-submission before reuse. |
| Encoded → submitted or abandoned | After the draw callback unwinds, reconcile the expected Frame.sequence against Gekko submission counts. A proven skipped commit retires dirty. A matching commit stays frozen. Ambiguous or contradictory evidence faults. |
| Submitted → idle | Require matching successful terminal evidence. Window uses gpu_snapshot with matching submitted sequence, settled, finished = completed = submitted and zero failed. Offscreen owner checks its exact command buffer completion and token. An old settled sample cannot release a new frame. |
| Faulted or closing | Timeout, GPU failure or protocol error stops reuse. Stop admissions and timer, cancel input, retain resources until the host drain barrier, then retire once and release before renderer teardown. Reject stale, foreign or duplicate completion. |

The window never lends ownership of its pass, command buffer or drawable.
Only Gekko presents and commits there. Use a service tick to reconcile
without another draw and request pending redraw. No wait in the draw hook.

## Verification obligations

In `view.qnt` model the new routing and retirement decisions with a bounded
catalog, explicit keys, visibility, clips, scroll, focus, hover, capture,
modality, revision/token, target, action counts, dirty state, phase, owner,
sequence, settlement and exhaustion. Use small explicit grid fixtures and
expected outcomes for the interface. Leave general projection proofs with
the grid. Define `safe` independently of updates using pre-state witnesses.
Check exclusive ownership, enabled-only effects, focus repair, clipping,
bounded scroll, no commit on miss/cancel, stale-event identity and no
premature retirement or write while frozen. Record op = "init" initially,
then operation and every input in the post-state, including invalid cases.

Replay each ITF from fresh owners using only decoded inputs to drive public
production transitions. Compare initialization and every step including
status, effects, row boundaries, hidden IDs, focus, overlay flags and lifetime
counters. Derive prior witnesses from actual state. Reject missing, extra,
mistyped, noncanonical or out-of-range fields and empty traces. Diagnose
file, step and field with nonzero exit. Preserve failing seeds and shrink
deterministic cases under `.raven` before proposing regression fixtures.
Random runs establish bounded coverage only.

In `proofs/View.lean` prove the new clipping contract over exact signed
fixed-point endpoints with positive denominator and scale 1 or 2. For each
in-bounds integer pixel i prove membership in the clamped half-open scissor
iff its center lies in every transformed ancestor interval. Derive emptiness,
intersection, monotonicity and disjoint adjacent clips, then lift to both
axes. Prove scroll clamp bounds, idempotence and inverse translation on
visible points. For frame accounting prove by induction on legal steps that
occupancy stays in {0,1} and a submitted generation cannot be reused before
completion or drained close. Audit axioms, no sorry or admits. No runtime
Lean linkage. Test float rounding, overflow, native equivalence, event
delivery and actual GPU completion separately.

## Acceptance matrix

| Area | Evidence required before acceptance |
| --- | --- |
| Public parity | External consumer constructs every row above independently and together. Port all six Bento tests, one Bento icon test and two icon-button tests. Compare all palette fields against literal archived fixtures, custom tokens, both optional branches, all four appearances, inactive hover versus selected hover, tooltip, disabled and both switch sizes. |
| Geometry | Exercise both scales and themes, nonzero origin, fractional scroll, narrow/wide at width 207/208 with minimum 100 and gap 8, forced single, empty/all hidden, partial cards, tiny width and changing DPI. Check exact edges and adjacent floats, gutter, long Unicode, combining and emoji labels, neighboring text/action strips and zero-area clips. Compare to independently calculated screen rectangles and pixel-center predicates. |
| Routed input | Inject real window event structs through the same adapter as hooks. Use hand-calculated points, keys and exact ordered effects. Verify toggle, pill, header, sidebar, icon, icon-label, chip remove/add, tooltip dismissal, disabled and selected, primary leave/reenter, up elsewhere, scroll sign and clamp, focus repair and keyboard reveal. Verify the example actually applies effects. |
| Grid integration | Check [A,B],[C] with B hidden, move C left of A, expect [C],[A,B], then restore B. Cover four directions, same-row change, unchanged commit, release without move, fresh different release, offscreen miss over real content, stationary pointer, resize, blur, Escape, wheel, wrong mode, stale up after restart and exhaustion. Compare public rows, session, chip and skeleton before, during and after. |
| Mutation sensitivity | Require failing negative controls for swapped IDs, dropped up, doubled scale, missing scroll offset, removed clip or disabled guard, stale target commit, duplicate action and early retirement. Perturb real adapter inputs or substitute a faulty mapping in tests and require the independent expected result to distinguish it. Mutate initial and late ITF fields individually and check the driver's exact diagnostic. |
| Native pixels | External consumer uses real painter on private BGRA8Unorm texture, blits to aligned shared rows, waits and checks status, decodes BGRA respecting stride. Fail on unavailable device or missing readback. At 1× and 2× in both themes compare independent source-over values over two known backdrops, flat interiors within two byte levels, untouched sentinel pixels exactly and bounded masks away from AA edges. No expectations derived from painter geometry, caches or draw counts. |
| Visual discrimination | Probe all 21 vectors against separately authored landmark and negative-space masks, including mirrored chevrons, both gears and both Xs. Check six dots, knob ends, sidebar fill, badge, selected border, disabled opacity, label ink versus icon-only, optional detail, tooltip opacity, two arc phases, chip, three skeleton bars, ghost layering and clipped glyphs. Require changed pixels in intended regions and none outside clips. Omit or swap a glyph to show oracle failure. |
| Allocation and lifetime | Fail each allocation ordinal through init, replacement, measurement, reserve, cache miss and growth. Inject native creation and encoding failures. Check old content, no partial publication, leak-free retry and teardown. Exercise delayed completion, busy redraw, abandonment, stale token, timeout, failure and close at each phase. Hold frame A outstanding while changing view B and verify A pixels and frozen handles before retiring. Run Metal validation. |
| Cost | Warm to capacity, then track at least 1,000 fixed-content paints including changing hover and phase. Compare identical visible sets with increasing offscreen counts. Record visible and emitted instances, batches, uploads/bytes, buffer creation, cache misses/evictions and growth. Track context, temporary and supplied allocators plus native creation separately. Require no per-item warm churn and no offscreen instance growth. Report actual hardware, mode, workload, samples and median/p95 CPU prepare and encode separately. Report GPU time only from valid GPU timestamps. |
| Boundaries and verification | Inspect compiler closures and linked libraries. Headless excludes Gekko, painter excludes window, production excludes Raven. Replay directed capture, keyboard, visibility, clipping, failure, stale and lifetime paths plus seeded simulation. Require Lean audit, debug and speed tests and unchanged grid suite. |

## Interactive example and evidence

Normal launch stays interactive. Show a scrollable mixed-height dashboard
with paired and single rows, visible action results, theme switching,
controls, icon gallery, badges, loading state, visibility editing and
keyboard and pointer reorder. Opt-in `--smoke` alone runs a finite timer
script. Wait for a settled initial frame. Inject deterministic events through
the same hooks' adapter, check exact state and effect deltas for hover,
selection, disabled click, chip removal/restoration, scroll, pointer preview,
cancel and commit, keyboard reorder, theme, spinner phase and real resize.
After each step require a newly encoded, committed and settled frame tagged
with that input and metrics revision. Freeze animation time for these checks.
Require changed actual dimensions after resize. Fail on missing step,
timeout, early close, renderer error, stale frame or unsettled final counters.
Request close only after final success or explicit failure and check drained
window result. Synthetic input does not establish physical device delivery.

### Planned foreground commands

Run from the repository root after implementation. Names below define the
planned test entries. No checks have run for this design. Keep complete
combined logs and terminal status, including failures. Missing status or
truncated output is inconclusive. The coordinator owns GUI execution and
`mise run test`. Use a fresh directory per run and print its relative path.

```sh
set -eu
export MISE_OFFLINE=1 ODIN_BUILD_ROOT="$PWD/.raven/odin-build"
root=$(python3 -B scripts/odin_paths.py)
run=$(mktemp -d "$root/run.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
export TMPDIR="$run" TMP="$run" TEMP="$run"
d=$(mktemp -d .raven/bento-view.XXXXXXXX)
export d
echo "$d/verify.log"
rc=0
mise exec -- sh -eu >"$d/verify.log" 2>&1 <<'CHECK' || rc=$?
set -x
p=odin/bento_view
q=$p/view.qnt
deps=.agents/skills/odin-package-design/scripts/deps.py
odin version
odin build vendor/raven/cli -out:"$d/raven"
odin check "$p" -no-entry-point -vet
python "$deps" "$p/interaction" --require odin/bento_grid --require vendor/gekko/ui --require vendor/gekko/popup --require vendor/gekko/color --forbid vendor/gekko/gpu --forbid vendor/gekko/window --forbid vendor/raven
python "$deps" "$p/replay" --require "$p/interaction" --forbid vendor/gekko/gpu --forbid vendor/gekko/window
python "$deps" "$p" --require vendor/gekko/gpu --require vendor/gekko/shapes --forbid vendor/gekko/window --forbid vendor/raven
python "$deps" "$p/example" --require vendor/gekko/window --require "$p/interaction"
"$d/raven" lean prove "$p/proofs/View.lean"
"$d/raven" quint check "$q"
quint test "$q" --match 'Test$' --backend rust --seed=12345 --out-itf "$d/{test}.itf.json"
for name in capture keyboard visibility clipping failure stale lifetime; do
  test -s "$d/${name}Test.itf.json"
done
export MTL_DEBUG_LAYER=1
for mode in none speed; do
  for pkg in "$p" "$p/interaction" "$p/tests/consumer" "$p/tests/render_consumer" "$p/example" "$p/replay"; do
    odin test "$pkg" -vet -o:"$mode" -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/${pkg##*/}-$mode"
  done
done
odin build "$p/replay" -vet -vet-packages:main -out:"$d/runner"
otool -L "$d/runner"
"$d/runner" "$d"/*Test.itf.json
RAVEN_RUNNER="$p/replay" "$d/raven" quint test "$q" safe 100 60 12345
quint run "$q" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust --verbosity=1
odin build "$p/example" -vet -o:speed -out:"$d/bento"
otool -L "$d/bento"
CHECK
printf 'exit=%s\n' "$rc" >>"$d/verify.log"
exit "$rc"
```

Coordinator only, with `d` set to the successful build directory and the
same temporary-directory setup. Record the full suite separately.

```sh
rc=0
MTL_DEBUG_LAYER=1 mise exec -- python -c 'import subprocess,sys
sys.exit(subprocess.run([sys.argv[1], "--smoke"], timeout=60).returncode)' "$d/bento" >"$d/smoke.log" 2>&1 || rc=$?
printf 'exit=%s\n' "$rc" >>"$d/smoke.log"
exit "$rc"
```
