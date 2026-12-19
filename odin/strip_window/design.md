# Carousel window for macOS Metal

This is a design review for Odin dev-2026-12. The implementation and checks below are pending. The only deliverable in this step is this document. Future sources, examples, tests, proofs and replay belong under `odin/strip_window`. The coordinator owns task integration, builds, native runs and the full suite. No vendor or sibling changes are required.

## Scope and source decisions

The reusable host embeds one live `strip_controller.Controller` per window. Applications register heterogeneous panes and observe ordered strip events. The example `app/main.odin` opens a real Gekko window, accepts `--smoke`, rejects unknown options and returns failure on initialization, rendering, smoke or shutdown errors. No file management, separate child windows or port of every example kind is required.

| Reviewed source | Decision |
| --- | --- |
| Archived GPUI kit under `.raven/strip-reference/crates/emaki-gpui/src/kit` | Preserve `carousel_strip.rs` entry capabilities, `input.rs` exact context bindings, `carousel_strip/view.rs` mounting, chrome and event order, and `view/pan.rs` capture before child dispatch and deferred replay. |
| `odin/strip_controller/design.md`, `types.odin`, `controller.odin`, `input.odin`, `frame.odin` | Use the public controller for every strip mutation, layout sample and interaction. Its actual results govern delivery. For example, deactivation clears up ownership in the implementation, so cancel host routes and never send an orphan up to a child. |
| `AGENTS.md`, `ODIN-PACKAGES.md`, `odin/drawing_window` and `odin/diagram_window` | Follow their stable host, callback guards, shared offscreen composition, submission reconciliation, completion drain and importing replay patterns. Keep document, drawing and controller dependencies headless. |
| Gekko `window/types.odin`, `input.odin`, `synthetic.odin`, `metal/geometry.odin`, `text/painter.odin` | Respect call-scoped native events and borrowed frame handles. Use logical input, actual attachment pixels, common edge rounding and clipped sprite placement. |

Keep host dispatch and slot transitions callable with an injected clock, wake sink and submission observations without opening AppKit or creating a device. Isolate native hooks and encoding in Darwin files. The importing `replay/` executable uses the same production transitions and fake endpoints. Only replay imports Raven. Keep the editor and drawing adapters in the example composition so another consumer can supply its own panes. Imports of strip value types, command constructors and containment helpers are permitted. Never call a second reducer, layout solver, gesture machine or animation integrator. Do not maintain parallel order, stack weights, tier policy, selected column, camera, wheel serial generator or pan state.

## Reviewed invariants

### 1. Identity and ownership

One serialized UI owner allocates the host at a fixed address using a persistent freeing allocator. Initialize the embedded controller in place with checked limits and `default_config()` unless explicitly configured. Allocate callback slots, copied hit rows and frame scratch to the configured capacities. Check sizes, finite conversions and counter increments before use. Exhaustion fails explicitly without wrap. Reject live reinitialization and copying. Unwind partial acquisitions in reverse order.

At each completed operation the live callback IDs equal `pane_ids` exactly. Zero is a valid ID. Use explicit presence and a fresh window lifetime for delayed work. Reserve the callback record and finish fallible child setup before `add_pane`. On success install the returned ID before notifying observers. On rejection ownership stays with the caller. `open_pane` activates an existing ID without replacing its adapter. Route removal through `close_pane` and detach on `Pane_Removed`. Reordering, stacking, hiding and reopening never recreate child state.

A registration contains kind, UTF-8 title, width, stable userdata and a typed procedure table. Every callback receives the controller ID and userdata. Registration transfers responsibility for calling the supplied destroy procedure exactly once. The adapter owns its concrete state and allocator. No switch on pane kind selects behavior in the host.

| Proposed callback | Contract |
| --- | --- |
| `visibility(id, user, tier)` | Deliver each published tier change, including first Offscreen. A child can pause work or discard derived data while keeping edits. |
| `layout(id, user, placement)` | Supply full sampled bounds, effective clip, tier, focus, generation and logical-to-pixel target. Clipping never shifts the child origin. |
| `draw(id, user, placement, canvas)` | Emit through a typed, pane-clipped command sink into the reserved slot. Return success or a typed failure. No child can commit, clear the window, widen its clip or retain the sink. |
| `focus(id, user, active)` | Notify on effective focus edges. Blur the old child before focusing another. |
| `event(id, user, event) -> reply` | Tagged pointer, wheel, key, text, cancel and synthetic pointer values. Preserve local and window positions, modifiers and source. Reply carries handled, damage and child capture/release requests. |
| `destroy(id, user)` | After cancellation, blur and detachment, release child state once outstanding references have retired. No later dispatch to this registration. |

Controller titles and frame slices expire at the next mutation or release. Copy needed hit geometry and IDs into host storage, text bytes into cache-owned storage and draw payloads into slot storage. Borrow native events, child text, previews and scratch only inside the consuming call. An outstanding frame may retain explicitly pinned resources, never a pointer to removable registry storage.

### 2. One dispatch and one geometry sample

Guard every mutation, callback batch and draw against reentry. After each controller call consume `result_events` in order, capture instructions, replay request and scheduling fields once before the next mutation. Preserve committed prefix effects even when status reports a later failure. An observer may enqueue owned commands for the next turn. Reject nested ordinary input before changing routing, retain terminal release or cancel, coalesce latest resize and latch blur and close. Nested draw defers and retains damage. Process pending teardown before admitting fresh work.

Use top-left logical points throughout. On first valid metrics and placement changes call `measure` with origin, checked integer width at least one, finite height and optional window-space clip. Suspend drawing for empty targets, invalidate old hits and retain damage until valid metrics return. Recheck metrics at draw entry, including pixel-only revisions. Cancel child drags whose basis is lost. Pass strip resize effects through the ordinary result path.

Reserve a free slot before calling `frame(now_ms)` once per draw attempt. No speculative frames for queries, retries of an already prepared sample or hit tests. On frame failure publish no new rows or tiers. On success deliver `layout.changes` in ascending ID order exactly once, even if subsequent encoding is abandoned. Process only Active and Overscan rows for child layout. Draw only nonempty intersections. Offscreen rows receive no layout, draw or fresh hit. Keep the ordered `Frame.hits` and generation from the sample used for display. Disable new hits while geometry is stale or an attempt failed to publish. Continue routing captured terminal events.

Use sampled pane `display`, header and divider rectangles directly. Add origin once for window drawing. Hits already include origin. Intersect each logical rectangle with the strip viewport, host clip and drawable extent. Use half-open edges. For each axis with logical length L and actual pixel count N, Gekko maps edge e to `clamp(ceil((e/L)*N - 0.5), 0, N)`. Use that rule for quads, scissor and `plan_draw_with_clip`, skipping empty pixel boxes. Restore bindings and clip between children. Never apply camera or overview scaling again.

Paint a contrasting background, pane contents, focused active border and inactive borders, then stack dividers and headers above content. Use `column_title` of the first pane, distinct focused header and visible overview treatment. Preserve readable point-sized text in overview. Shape Japanese titles such as 「編集」 and 「描画」 with CoreText fallback and Gekko text, clip long strings and keep glyphs out of adjacent panes.

### 3. Input belongs to one recipient

* Gekko supplies primary pointer, scroll, key, focus and resize hooks. Install a removable window-filtered AppKit local event monitor for right and other buttons, their drags and ups, and magnification missing from those hooks. Convert view points once, include physical button state and leave unrelated windows alone. Intercept menu-reserved strip chords such as Cmd-H only in active strip context if necessary, suppressing duplicate hook delivery. Remove monitor before freeing its context.
* Route menu actions through `action`, explicit commands through `command`, keyboard downs through `key` with exact modifiers and context. Test Cmd-H/Left, L/Right, K/J, Shift-H/L, R, F, comma, period and O. Forward unconsumed keys and permitted text once to the effective focused child. Copy UTF-8 during the native callback. A consumed shortcut produces no text. Derive focus from `snapshot` and native activation, reconcile after every result and when remounting. Retain logical focus while a child is unmounted, suppress its input and restore effective focus on return.
* Feed physical down, move and up first to `pointer_down/move/up` with monotonic u64 milliseconds, generation, position, button, modifiers, count, source, event token, occlusion and held-button facts. Respect consumed and stale results. Track window routing for Acquire/Release and keep delivering outside moves and ups for chrome even when no pan capture was requested. A chrome press owns its sequence even on an unconsumed move or outside up.
* For an eligible unconsumed down use the first clipped hit in controller order. Copy its placement before mutation. Activate a different child via `open_pane` for a primary content click, then dispatch to that live ID in local coordinates. Bind child capture to ID and button through matching up or cancel. Never retarget a held sequence to a neighbor. On removal, lost buttons or blur cancel child capture. No up without a delivered down.
* Queue only a returned `Replay_Pair` by value. After the physical dispatch unwinds, require the same live window, active valid placement, `replay_valid`, mounted target and both points still hitting that ID inside the clip. Pair generation is a placement epoch, distinct from frame generation. Deliver the original synthetic down then up directly to that child in one guarded batch. Skip physical bookkeeping, pan recognition and native redispatch. Defer any requested focus change until the pair finishes. Drop invalidated pairs without partial delivery.
* Pass raw scroll deltas, `lines = !precise`, Shift and terminal phase including momentum to `wheel`. Never rescale lines or invert twice. Pass unrelated unconsumed scroll to the hit child. Map magnification to `pinch` Started/Changed. On effective focus loss call `deactivate` once, consume its settlement and release effects, invalidate deferred clicks and blur children. Close instead cancels outstanding work without forcing a wheel commit.

### 4. Demand, submission and close

Use one monotonic clock for input, frames and `timer(token, now)`. Replace the scheduled wheel wake from each result's `has_deadline`, absolute `deadline_ms` and full instance/serial token. Keep it independent of `redraw_now`, `redraw_next_frame` and child damage. Service the earliest wake and preserve remaining work. Coalesce damage into one outstanding display request. Pace animation at display cadence. A timer alone never requests paint. Stop service when there is no deadline, completion, deferred wake, animation or smoke step. At idle there are no periodic draws.

Use two fixed slots with reusable quad and sprite arrays, per-pane drawing frames where needed and a shared persistent painter. Let the canvas sink accept a typed custom draw operation with prepare, encode and retire procedures so the example can use `drawing_view` without adding that import to the host. Prepare synchronously while document borrows are valid. Retain only slot-owned payloads and retirement tickets. Cache immutable text sprites by owned bytes, resolved font/style, color where baked, and actual raster scale per axis. Bound cache bytes and entries, pin every referenced generation per slot, evict only unpinned entries and retire obsolete scales after completion. Reuse unchanged text across slots. Backpressure from in-flight references defers work. A single frame exceeding hard limits fails explicitly.

1. Stamp each reservation with window lifetime, slot incarnation, demand revision and metrics revision. Encode only that prepared sample. If busy or full, call `window.defer_frame`, retain damage and arrange one wake after hook return when a slot is available. Avoid immediate retry inside a deferred hook. If a retryable text-cache refusal cancels a reservation, the other frame may still pin the budget. Record that retained submission's incarnation and suppress the service wake until it completes or is abandoned. A stale completion cannot release it. If the current frame alone exceeds the budget, fail without retry.
2. Clear the borrowed pass once, use one encoder with the actual viewport, emit ordered batches and end encoding on all paths. Gekko alone presents, commits and releases native frame handles. Install the completion block before returning success. Record the proposed `Frame.sequence`. Each encoded slot creates one retirement obligation covering every child submission and cache pin.
3. After hook unwind reconcile against `window.gpu_snapshot(...).submitted`. Only a confirmed commit acknowledges its stamped demand, never newer damage. A proven unsubmitted attempt releases its obligation once and retains damage. A completion arriving before reconciliation must be retained. The callback's last access publishes terminal status atomically with release ordering to stable incarnation storage. The owner reads with acquire ordering, validates identity, calls each required `frame_done`, unpins, releases the block and frees the slot once. Duplicate or stale notifications cannot release another frame. A GPU error retires resources and fails the run.
4. Close stops admission, invalidates timers and listeners and reconciles earlier attempts. Drain committed work before destroying children, cached sprites, slot buffers, painters, controller and host. On bounded timeout report failure and pin reachable storage until callbacks are safe. Never reuse or free a pending callback address. Repeated close is harmless.

At every boundary `acknowledged ≤ demanded` and `created = retired + encoded_unconfirmed + submitted_unretired`. Reserved slots have no GPU obligation. An unsatisfied live demand has a queued draw, a current attempt or a retained wake reason. Destroyed implies no callback can reach host memory.

## Example and acceptance matrix

Seed enough alternating columns to force Offscreen and Overscan, with an initially visible editor and canvas. Use `odin/editor.Engine` for insertion, deletion, selection, undo, caret movement and scrolling. Draw visible text and caret from engine state. Use `drawing.Canvas_Doc`, `drawing_input.dispatch` and `drawing_view` preparation and encoding for a draggable shape or stroke, preview, commit and undo. Pass full pane viewport and effective clip separately. Preserve both documents across stacking and virtualization. Include a custom test adapter unrelated to either example.

| Check | Required evidence |
| --- | --- |
| Boundary and ownership | External consumer registers ID zero and custom callbacks. Exercise rejected add, allocator failure at each acquisition, removal during in-flight draw, reuse, close twice and reopen. Check exact destruction, no dangling callback, no Gekko dependency in controller. |
| Independent fake clock | Use literal expected event logs, geometry fixtures and counters independent of production helpers. At 10 and 40 ms wheel updates give deadlines 160 and 190. Old token at 160, early wake at 189, due and duplicate at 190 yield exactly one settlement. Test terminal zero, overview, supersession, blur, stale instance and concurrent animation. |
| Commands and routing | All 13 chords and extra modifiers, unmatched text, editor revision and undo, canvas preview and shape count, focus transfer, divider drag, overview reorder and suppressed click, pinch exit, removal and resize during capture. Check no double delivery. |
| Pan and replay | Bare right and Option-left, custom middle, disabled triggers, occlusion, wrong up, outside release, no-button recovery, threshold crossing, glide and wheel takeover. Verify exact synthetic payload and order, no recursion, no replay after motion, blur, clip change or target removal. |
| Virtualization and pixels | Count initial Offscreen and subsequent edge notifications, unchanged frame silence and bounded mounted draws. Use the production encoder on a real offscreen Metal target at 1×, 2× and asymmetric rounded dimensions. Read back after completion. Check Japanese glyph ink against shaped reference masks, distinct titles, focus changes, overview, divider, editable content, changed shape pixels and untouched guard pixels across fractional clips and nonzero origin. |
| Scheduling and failure | Hold both slots, defer, complete out of order, retry once, inject nested draw, resize, blur, uncommitted encode, early completion, stale completion, GPU error and close timeout. Assert demand conservation, pin counts, cache hits after warmup, no premature destruction and zero idle display requests over many fake ticks. |
| Native smoke | Run a bounded foreground script on a graphical Mac with Metal validation. Use Gekko synthetic mouse, scroll and resize helpers through native hooks plus deterministic key and pan injection through the same dispatch path. Exercise both documents, replay, overview, stack, wheel deadline and blur. Wait for each required committed state and completion before advancing. Require a real idle interval, request close and verify drain. |
| Smoke result | Print deterministic final ID order, focus, mode, text and shape results plus measured input, tier, draw, commit, completion, cache, replay, abandoned and live-slot counts. Assert nonzero real work, matching retirement totals and zero live slots. Compare semantic outcomes across runs, allowing display timing to vary. Bound steps and wall time, fail on timeout, skipped draw, mismatch or unsafe close. |

## Proof, model and replay

In `proofs/Window.lean` define a two-slot transition relation over natural counters and unique lifetimes. Prove initial safety and preservation by each step, obligation conservation, monotone bounded acknowledgment, invalid completion stuttering, no reuse before retirement, retained demand on deferral and destruction only after quiescence. Show that draining both slots permits destruction assuming matching completions arrive. Use no sorry, admits or added axioms. This covers abstract lifecycle arithmetic and ordering. Native delivery, floating point, GPU pixels, allocator safety and correspondence to Odin require separate tests.

In `window.qnt` define `init`, `step` and independent `safe`. Start with `op = "init"`. Record operation and all inputs in each post-state, including time, slot, incarnation, commit observation and success. Use two slots, bounded fresh identities, short demand sequences and explicit stale choices. Include previous-state witnesses for acknowledgment, wake coverage and retirement checks. Include named runs listed in the command block. Cover close with outstanding work, reopening, deadline replacement and replay invalidation. Report seed, bounds and reached runs separately from proofs.

Use `q.Driver` and `q.run_cli` in `replay/main.odin`. Initialize one actual host per trace. Execute public production operations from decoded inputs only, including actual controller wheel and click paths. Substitute clock, display and GPU observations only. Compare init and every row for acceptance, lifetime, phase, demand, acknowledgment, wake flags, slot states and stamps, created/retired counts, deadline, capture and delivered replay. Normalize opaque controller tokens by observed issuance order. Never derive actual state from expectations or take an extra frame to inspect it. Reject malformed tags, ranges, missing or extra fields and repeated init. Release on every exit. Mutate init and later expected fields individually, including slot identity, optional presence and counters. Require `State_Mismatch` at the intended row and field with expected and actual values. Retain seed and failing ITF under `.raven`. Promote only a minimized, reproduced regression under target tests.

## Coordinator verification handoff

Status is design only. None of these checks ran in this step. Run from the repository root after implementation. For each foreground command record its exact invocation, terminal exit status and absolute path to complete combined output under the fresh directory. Poll any yielded handle through exit. Missing traces, skipped GPU checks and incomplete logs cannot pass.

```sh
(
set -eu
p=odin/strip_window
d=$(mktemp -d "$PWD/.raven/strip-window.XXXXXXXX")
log="$d/verification.log"
printf 'Complete log %s\n' "$log"
exec >"$log" 2>&1
trap 'status=$?; printf "Terminal exit %s, log %s\n" "$status" "$log"' EXIT
set -x
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" "$p/app" --require odin/strip_controller --require vendor/gekko/metal
mise exec -- python "$deps" odin/strip_controller --forbid vendor/gekko
for mode in none speed; do
  mise exec -- odin test "$p" -vet -o:$mode -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-$mode"
done
mise exec -- .raven/raven lean prove "$p/proofs/Window.lean"
mise exec -- .raven/raven quint check "$p/window.qnt"
mise exec -- quint test "$p/window.qnt" --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
mise exec -- quint run "$p/window.qnt" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
mise exec -- odin test "$p/replay" -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
mise exec -- odin build "$p/replay" -vet -vet-packages:main -out:"$d/replay"
for name in busyWake cacheRetry staleCompletion abandon earlyCompletion closePending closeTimeout reopen wheelDeadline replayInvalidation; do
  test -s "$d/${name}Test.itf.json"
  "$d/replay" "$d/${name}Test.itf.json"
done
RAVEN_RUNNER="$p/replay" mise exec -- .raven/raven quint test "$p/window.qnt" safe 100 60 12345
mise exec -- odin build "$p/app" -vet -o:speed -out:"$d/strip-window"
MTL_DEBUG_LAYER=1 "$d/strip-window" --smoke
mise run test
)
```
