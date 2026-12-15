# odin/strip_window implementation

The coordinator compiled and exercised the host on macOS. See [tests.md](tests.md)
for the verified scope and commands. The following notes describe the initial implementation pass.

Scope: only `odin/strip_window` was edited. No git writes, no network, no dependency or
`mise.toml` changes, no GUI launch.

## Layout

| File | Role |
| --- | --- |
| `lifecycle.odin` | Pure publication/lifecycle state machine (two completion slots, obligations, close/drain/teardown). Adapted from `diagram_window`, minus save/baseline. |
| `types.odin` | Pane callbacks (`Pane_Ops`), `Registration`, event and input types, `Custom_Op`. |
| `textcache.odin` | Text sprite cache keyed by bytes, size, color and per-axis scale; per-slot pins, LRU eviction of unpinned entries. |
| `canvas.odin` | Per-slot ordered draw list (quads, text, custom ops) and the `Canvas` painters hand to panes. |
| `host.odin` | `Host`: single-owner, busy-guarded; registration, resize, focus, timers, close, destroy. |
| `compose.odin` | Attempt protocol (`host_begin_attempt` … `host_complete`), composition of backgrounds, panes, dividers and headers. |
| `routing.odin` | Pointer/wheel/key/pinch/command routing, child capture, synthetic click replay. |
| `encode.odin` | Metal encoding of one slot's draw list in maximal runs on one encoder. |
| `native.odin` | Gekko window integration (`run`), CoreText text backend, service and wheel timers, completion blocks, extra input. |
| `example/` | Panes (`canvas_pane`, `editor_pane`), `app.odin` (CLI, setup, `run_app`), `smoke.odin`. |
| `app/main.odin` | `os.exit(example.run_app(os.args))`; accepts `--smoke`. |
| `*_test.odin` | Fake-clock host tests (`host_test.odin`, `accounting_test.odin`), shared fakes (`testsupport_test.odin`), offscreen Metal pixel checks (`gpu_test.odin`). |
| `proofs/Window.lean`, `window.qnt` | Lifecycle proof and Quint model. |
| `replay/` | Executable replay of Quint traces against the real `Host` and `Lifecycle`, plus adapter tests including mutation checks. |

All layout and interaction go through `odin/strip_controller` (`init`, `measure`, `frame`,
`pointer_*`, `wheel`, `timer`, `key`, `pinch`, `action`, `command`, `deactivate`, `snapshot`,
`pane_ids`, `column_title`). The host has no second layout or gesture model: it only consumes
`Result` (events, capture, replay request, deadline and token) in the order the controller
documents, once per call.

## Behavior summary

* Panes are registered with a stable ID, userdata and typed callbacks (visibility tier,
  layout, draw, focus, event, destroy). Only mounted tiers receive layout and draw; tier changes
  are delivered once per change; destroy runs exactly once, deferred until in-flight slots that
  reference a closed pane retire.
* Events reach the child that owns the sequence (button-bound capture). Resize, blur, close
  and removal cancel child capture exactly once. A right/pan-trigger press that stays below the
  pan threshold replays one synthetic Down/Up pair to the original target.
* Wheel: the controller's deadline is armed as a one-shot wake; a superseded or early wake only
  re-arms; settlement happens once; a timer alone never requests a display.
* Drawing is demand driven. A `lifecycle` request coalesces display requests; with both slots
  busy the damage is retained and one wake is issued when capacity returns. Idle hosts request
  nothing and keep no timer.
* Slots own their draw lists, text pins and custom operations until the Metal completion
  arrives; abandoned frames (never committed) are reconciled against `gpu_snapshot.submitted`.
* The first-class text cache is shared across slots and survives frames; entries pinned by a
  slot are never evicted.

## Deviations from design.md

1. **Extra mouse input via Gekko's class installer.** The design called for an AppKit local
   event monitor. The Foundation block helper in `core:sys/darwin/Foundation` returns `void`,
   but a monitor must return the event, so right/other mouse buttons and magnify are supplied
   by `install_extra_input`, passed as `window.Config.installer`. Gekko builds a dedicated
   cached subclass keyed by that installer, runs it before registration and rejects the class
   if any `class_addMethod` fails, so no other Gekko window is affected. A per-view `App`
   registry maps the receiving view to its window; a full registry fails `native_init`.
2. **No Cmd-H menu interception.** `Cmd-H` reaches the strip only when AppKit delivers it to
   the view; the system "Hide" menu item may take it first. Not worked around.
3. **Native focus is real, smoke included.** `native_focus` always forwards to `host_focus`; a
   genuine blur during `--smoke` deactivates the controller, cancels capture and blurs the
   child like any other. The smoke driver re-asserts focus through the same `host_focus` (and
   counts it in `Smoke.refocuses`) when it finds the window inactive. Only unscripted native
   pointer, scroll, key and magnify input is ignored in smoke (`native_unscripted`).
4. **Model scope.** `window.qnt` has two parts. The lifecycle part (slots, obligations,
   demand/ack, deferral, suspension, close/drain/teardown) replays on the lifecycle host.
   The controller-facing part (`wheel`, `timer`, `stale`, `rdown`, `rup`, `sdraw`; fields `dl`,
   `arms`, `cancels`, `svc`, `cap`, `rep`, `rdrop`, `sl`, `act`, `tm`) replays on a **second,
   seeded production host** (four panes, one committed frame, active), so the lifecycle fields
   never have to predict controller damage. Named runs `wheelDeadlineTest`,
   `replayInvalidationTest`, `replayPanTest` and `replayCloseTest` are `Test$` runs and are
   not part of the random `step` relation (the random `safe` run is lifecycle only). The
   model's clock is a ghost `tm` the replay echoes from its own inputs.
5. **Quint run names.** `busyWake`, `staleCompletion`, `earlyCompletion`, `abandon`,
   `closePending`, `closeAfterEncode`, `closeTimeout`, `reopen`, `suspendResume`,
   `busyDrawWake`, `completionError`, plus `wheelDeadline`, `replayInvalidation`,
   `replayPan`, `replayClose`. Controller tokens are not normalized: a superseded token is
   the one the replay itself captured from the host before a wheel update replaced it.
6. The lifecycle's `prepare` and `encode` steps are replayed through the lifecycle procedures
   directly (no Metal in a headless host); `change`, `resize`, `busy`, `close` and `fail`
   go through the real host procedures. The scenario host's ops go entirely through
   `host_wheel`, `host_timer`, `host_pointer`, `host_focus`, `host_resize`, `host_close` and
   the begin/encode/end/reconcile/complete draw sequence.
7. **Animation pacing.** Frame results are consumed with `damage = false` while composing, and
   the next animation frame is requested in `host_end_attempt` only after a successful encode
   (`display` is deferred by Gekko until the draw hook returns, so frames follow the display
   cycle rather than looping inside the hook). Abandoned, failed and deferred attempts request
   nothing.

## Round 2: resolution of the nine findings (review.md round 1)

| # | Finding | Resolution | Where |
| --- | --- | --- | --- |
| 1 | `host_leave` ran replay and queued work before teardown and invalidation | Unwind order is now: latched close (discards every retained item, returns), blur then a gain that followed it, newest resize, retained terminal up, queued synthetic click, queued actions. A blur or resize therefore invalidates a replay before it runs. | `host.odin` `host_leave`, tests `latched_close_discards_*`, `blur_and_resize_invalidate_*`, `latched_resize_invalidates_hits_*` |
| 2 | `host_destroy` ignored `busy`, ignored refusals, never blurred | Refuses while busy (latching the close), while pinned or leaked, and unless `lc_drain` and `lc_teardown` succeed (an already `Destroyed` lifecycle counts as torn down). Teardown holds `busy`, retires slots, blurs focused children, then destroys each pane once. | `host.odin` `host_destroy`, tests `destroy_blurs_*`, `destroy_refuses_while_busy_*`, nested close test |
| 3 | Compose damage, failure handling and wake cancellation | Frame events no longer request damage mid-attempt; animation continues only from `host_end_attempt` after a successful encode. Background and border failures are checked. Every permanent failure goes through `host_fail`, which cancels the wake. | `compose.odin`, `host.odin` `host_apply(damage)`, tests `frame_events_request_no_damage_*`, `animation_requests_the_next_frame_only_after_encode`, `permanent_compose_failure_cancels_the_wheel_wake` |
| 4 | Focus and blur repaint, dedupe, mounted gating, smoke blur | Real focus changes call `host_damage`; a repeated loss is a no-op; a dropped replay is counted; effective child focus needs a mounted tier and is reconciled after tiers are delivered in compose; a nested blur (and a gain after it) is latched. `native_focus` is unchanged and real in smoke (see deviation 3). | `host.odin`, `compose.odin`, `example/smoke.odin`, tests `focus_changes_repaint_*`, `blur_drops_and_counts_*`, `nested_blur_then_gain_*`, `unmounted_focus_*` |
| 5 | Shared Gekko view class mutated | `install_extra_input` is passed as `Config.installer`; failures reject the class; registry exhaustion fails `native_init`. | `native.odin` |
| 6 | Pointer routing and replay parity | The replayed up uses the up's modifiers. `over_strip` no longer depends on host hit freshness, so the controller reports `.Stale`; child dispatch still needs a fresh hit. A different button never cancels or retargets a held child sequence; a strip capture acquired by the down cancels it. | `routing.odin`, tests `replay_up_carries_its_own_modifiers`, `other_button_down_*`, `stale_geometry_*` |
| 7 | Non-atomic counter overflow | `lc_changed`, `lc_resize`, `lc_encoded` and `lc_tick` validate every bound before moving any counter. | `lifecycle.odin`, test `exhausted_counters_fail_atomically_and_never_wrap` |
| 8 | Model, replay and proof gaps | Added the missing runs and model fields (deviation 4), ITF-level mutation tests (row and field exact, init and later rows, slot identity, `hasPrep`, counters, scenario fields, malformed rows), and `close_two_slot_progress`. | `window.qnt`, `replay/`, `proofs/Window.lean` |
| 9 | Test bugs and gaps | The nil `^testing.T` is gone (results recorded on the probe and asserted in the body); `cap` locals renamed; added in-flight custom op close, compose-failure and abandoned-encode retirement, early completion, GPU error, reentrant close and destroy, replay invalidation, overflow, wheel blur. Smoke uses a negative horizontal wheel. | `round2_test.odin`, `testsupport_test.odin`, `example/smoke.odin` |

Also fixed from the low observations: `carousel.init` failures now map through `ctl_status`.
Not done: visibility hygiene (`@(private)`), a shared `paths.Painter` for the canvas panes,
the dead entries in `example/app.odin`, the GPU readback matrix gaps (asymmetric rounding,
Japanese reference masks, focus/overview/divider/pane pixels), an external-consumer test
package, tests for divider drag, overview reorder, pinch, extra pan triggers and
`host_enqueue_action`, and unit tests for the example panes and `parse_cli`.

## Unverified checks (all of them)

No Odin, Quint or Lean command ran in round 2 either: the sandbox refused every shell command
(`mise exec`, `odin check`, `python3`), so every edit was made by reading and writing source.
Unverified, and the first things to look at if a run fails:

* Compilation of every changed file, including `-vet` (unused variables, shadowing) and the new
  `round2_test.odin`, `replay/replay_test.odin` and `replay/main.odin` code. `odin/strip_controller`
  is under separate repair; nothing here depends on its internals beyond the public API already used.
* Whether `bool(ObjC.class_addMethod(...))` and the `Class_Installer` signature match Gekko
  (mirrored from `vendor/gekko/window/classes.odin`).
* Controller behavior the new tests assume (none of it changed here): a right press then an
  unmoved release yields one replay pair; a deactivated controller creates no pair for a later
  up; an unconsumed Middle press neither cancels nor reaches a held Left child; a pointer down
  with `over_strip` and a stale generation yields `.Stale`; the up's modifiers arrive in
  `Replay_Pair.up.mods`; the wheel settlement delay is 150 ms; `ctl.timer` with a superseded token
  returns `.Stale` without side effects.
* The scenario host replay (`wheel`, `timer`, `rdown`, `rup`, `sdraw`): that the real host yields
  exactly the counters the model predicts, in particular `arms + 1` for an early wake and
  `cancels + 1` for the due one.
* Quint syntax of the new defs and runs, and the Lean proof `close_two_slot_progress` (written to
  mirror `close_busy_progress`; no new automation).
* The GPU readback gaps and the other items listed as not done above; the pixel probes in
  `gpu_test.odin` (320-point columns, 8-point gap, 24-point header); the smoke run.

## Coordinator commands

Not executed here. Run from the repository root exactly as in the `design.md` "Coordinator
verification handoff" block (record exit status and the complete log path for each), with these
corrections for what was actually delivered:

* The design's loop names (`busyWake staleCompletion abandon earlyCompletion closePending closeTimeout reopen wheelDeadline replayInvalidation`) all exist now. Extra runs: `closeAfterEncode suspendResume busyDrawWake completionError replayPan replayClose`; replay every trace with `for f in "$d"/*Test.itf.json` (the `quint test --match 'Test$'` step emits `${name}Test.itf.json`). Use `MISE_JOBS=2` for targeted checks.
* Everything else is unchanged: package dependency checks, `odin test odin/strip_window -vet -o:none|speed`,
  `raven lean prove odin/strip_window/proofs/Window.lean`, `raven quint check`, `quint test`, `quint run --invariant=safe`,
  `odin test`/`odin build odin/strip_window/replay`, `RAVEN_RUNNER=odin/strip_window/replay raven quint test odin/strip_window/window.qnt safe 100 60 12345`,
  `odin build odin/strip_window/app`, `MTL_DEBUG_LAYER=1 <bin> --smoke`, and `mise run test`.

`mise.toml` was not edited; the coordinator adds the tasks (mirroring the `diagram_window`
entries) when integrating.

## Round 3 (review-r2.md findings 1 and 2)

| # | Finding | Resolution | Where |
| --- | --- | --- | --- |
| 1 | Nested focus latch lost a trailing blur | `host_focus` while busy now clears `pend_gain` when a blur is latched, so the last requested state wins (`blur,gain,blur` from active and `gain,blur` from inactive end inactive; `gain,blur,gain` ends active). | `host.odin` `host_focus`; tests `nested_trailing_blur_wins_from_active`, `nested_trailing_blur_wins_from_inactive`, `nested_gain_blur_gain_ends_active` in `round2_test.odin` |
| 2 | GPU readback matrix and acceptance gaps | New offscreen Metal tests through the production compose/encode path: asymmetric rounded pixel dimensions (961.4 x 599.8 at 1.5x gives 1442 x 900), Japanese title ink per column against a shaped `gtext` reference mask (magnitude, box, nothing beyond it, distinct titles), focus-header movement on a focus change, stack divider pixels, overview header colors, and guard pixels around a fractional nonzero-origin host clip. Added the positive `host_enqueue_action` run on `host_leave`. | `gpu_matrix_test.odin`, `round2_test.odin` `enqueued_action_runs_on_leave` |

Model, Lean and replay are unchanged: they model lifecycle counters, not the focus latch.
Round 2 order of events in `host_leave` is unchanged and the coordinator fixes in 1e086a3 are untouched.

Still not done (no change to the claim in round 2): an external-consumer `_test` package, unit tests for
`example/editor_pane.odin`, `canvas_pane.odin` and `parse_cli`, headless tests for divider drag, overview
reorder, pinch, extra pan triggers and glide/wheel takeover, `.Busy` cache deferral through
`host_begin_attempt`, and `Editor_Pane`/`Canvas_Pane` content pixels. Dependent coordinator sign-off
is needed to waive them or they stay for a later round.

### Unverified in round 3

The sandbox refused every `mise exec`/`odin` command, so nothing compiled or ran. Check first:
`gpu_matrix_test.odin` compiles under `-vet` (imports `gest`, `strip`, `gm`, `gtext`); its pixel
assumptions are unproven: 24-point headers, `HEADER_*` colors in the first 48 device rows at 2x, that
a stacked column draws `DIVIDER_COLOR` pixels beyond the baseline, that overview colors appear within
60 renders without a clock advance (the test renders at a fixed host time), and that the focus header
count thresholds (500 px) hold. Run `MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet
-vet-packages:emaki_strip_window -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/tests-none"`
(and `-o:speed`), then the replay and Quint checks unchanged. Write the next review to `review-r3.md`.

## Round 4 (review-r3.md item 2 coverage gaps)

Scope: `odin/strip_window` only; production code, Lean, Quint and replay are unchanged (no production
decision changed, so there is nothing new to model). The coordinator fixes in 3ed4a1c are untouched.
The only edit to existing test support is an optional `edit` parameter on `rig_new`
(`testsupport_test.odin`) so a test can change the host config.

| review-r3 item 2 | Resolution | Where |
| --- | --- | --- |
| `Editor_Pane` / `Canvas_Pane` GPU pixels | Offscreen readback of both example panes through the production compose and encode path, including typing and a dragged rectangle | `example/gpu_test.odin` |
| Header comparison on references only | Rendered title boxes of two plain headers are compared by ink mask; focus bands use delivered placements | `gpu_matrix_test.odin` |
| Outside-clip colors | All pixels beyond a 2 px margin around the fractional clip must be the clear color | `gpu_matrix_test.odin` |
| Example and `parse_cli` unit tests | Added | `example/example_test.odin` |
| External consumer | New package `consumer/` using only exported names | `consumer/consumer_test.odin` |
| Divider drag, overview reorder + suppressed click, pinch, Option-Left, custom/disabled triggers, glide + wheel takeover, `.Busy` cache deferral | Added on the fake clock | `interaction_test.odin` |

Test-hygiene items from review-r3 (unused `x1`/`plain`, column-1 counting) were fixed in the same edit.

### Unverified in round 4

Every `mise exec`/`odin` command in this round needed an approval that was not granted, so
nothing was compiled or run. Check in this order and fix by the first failing diagnostic:

1. `MISE_JOBS=2 mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-window-tests/none` (and `-o:speed`)
2. `odin test odin/strip_window/example ...` and `odin test odin/strip_window/consumer ...` (commands in `tests.md`).
3. Assumptions most likely to need adjusting: the divider sits within 1 pixel below the top stacked pane;
   a press in the top band of an overview finds a header; a fast right-button drag released at
   speed starts a glide; Command-Z undo granularity in the editor; the `Capacity` status for a third pane
   with `limits.panes = 2`; the example canvas's default stroke makes more than 100 changed pixels;
   `mask_diff > 8` between the two titles; and the consumer's focus-gain counts.
4. The example and consumer packages are not part of the existing `mise run test` task.
Write the next review to `review-r4.md`.
