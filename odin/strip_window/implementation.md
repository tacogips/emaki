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

1. **Extra mouse input via `class_addMethod`.** The design called for an AppKit local event
   monitor. The Foundation block helper in `core:sys/darwin/Foundation` returns `void`, but a
   monitor must return the event, so right/other mouse buttons and magnify are added to the
   (shared) Gekko view class at runtime, with a per-view `App` registry so other windows and
   closed views resolve to nothing. Verify against Gekko at first native run.
2. **No Cmd-H menu interception.** `Cmd-H` reaches the strip only when AppKit delivers it to
   the view; the system "Hide" menu item may take it first. Not worked around.
3. **Smoke ignores native blur.** `native_focus(false)` is ignored when `--smoke` is set, so an
   unscripted deactivation cannot change a self-driving run. The smoke exercises deactivation
   through its own scripted step instead.
4. **Model scope.** `window.qnt` and `proofs/Window.lean` cover the *lifecycle* only (slots,
   obligations, demand/ack, deferral, suspension, close/drain/teardown). The design's
   additional named runs `wheelDeadline` and `replayInvalidation`, and model fields for
   deadline, capture and delivered replay, are **not** modeled: those behaviors belong to
   `odin/strip_controller` (own proofs/model) and are covered here only by the host tests in
   `host_test.odin` (`wheel_deadlines_on_the_fake_clock`, `pan_trigger_replays_one_exact_synthetic_click`,
   `lost_buttons_resize_and_removal_cancel_the_child`). Do not run those two names in the
   coordinator loop; they do not exist.
5. **Quint run names.** The model defines `busyWakeTest`, `staleCompletionTest`, `earlyCompletionTest`,
   `abandonTest`, `closePendingTest`, `closeAfterEncodeTest`, `closeTimeoutTest`, `reopenTest`,
   `suspendResumeTest`, `busyDrawWakeTest`, `completionErrorTest` (all match `Test$`). The
   replay does not normalize controller tokens or mutate individual ITF fields beyond
   `replay/replay_test.odin`'s corrupted-expectation and corrupted-implementation checks.
6. The lifecycle's `prepare` and `encode` steps are replayed through the lifecycle procedures
   directly (no Metal in a headless host); `change`, `resize`, `busy`, `close` and `fail`
   go through the real host procedures.

## Unverified checks (all of them)

Nothing was run. In particular unverified: compilation of every file (including `-vet` shadowing,
unused-import and trailing-comma rules), the host tests (several assert on `Host`/`Counters`
field names, e.g. `cnt.tier_events`, `cnt.replays`, `win_capture`, `replay_has`, `sched.*`,
`pend_*`, that were written from memory of `host.odin` and may need adjusting), the exact
pixel probes in `gpu_test.odin` (positions assume 320-point columns, an 8-point gap and a 24-point
header), `class_addMethod` registration, Quint/Lean syntax and the Lean `grind` automation
(adapted from `diagram_window/Window.lean`), the replay's use of the quint-odin API, and the smoke
run.

## Coordinator commands

Not executed here. Run from the repository root exactly as in the `design.md` "Coordinator
verification handoff" block (record exit status and the complete log path for each), with these
corrections for what was actually delivered:

* Replace the `for name in ...` loop with the run names that exist: `busyWake staleCompletion earlyCompletion abandon closePending closeAfterEncode closeTimeout reopen suspendResume busyDrawWake completionError` (the `quint test --match 'Test$'` step emits `${name}Test.itf.json`).
* Everything else is unchanged: package dependency checks, `odin test odin/strip_window -vet -o:none|speed`,
  `raven lean prove odin/strip_window/proofs/Window.lean`, `raven quint check`, `quint test`, `quint run --invariant=safe`,
  `odin test`/`odin build odin/strip_window/replay`, `RAVEN_RUNNER=odin/strip_window/replay raven quint test odin/strip_window/window.qnt safe 100 60 12345`,
  `odin build odin/strip_window/app`, `MTL_DEBUG_LAYER=1 <bin> --smoke`, and `mise run test`.

`mise.toml` was not edited; the coordinator adds the tasks (mirroring the `diagram_window`
entries) when integrating.
