# Hidden native editor delivery (technical notes)

Downstream tests need deterministic events delivered through a real AppKit view
without showing a window. A nonactivating or `activate = false` window is still
visible. Gekko's `Config.unattended` already creates the window without ordering,
showing, keying or activating it and runs its own main-thread loop; this work adds
the small opt-in that lets a caller act on that already configured run.

The mode is never evidence of user focus or input. Delivery only drives an inert
window.

## Public surface

- `odin/document_host/native.run_viewer(..., driver: Unattended_Driver = {})`.
- `odin/rich_editor.Client.driver: Unattended_Driver` (zero by default). It is
  honoured by `run_window`, `run_layer_window` and, through the unchanged `Client`,
  `odin/pdf_bridge.run_window`.
- `Unattended_Driver{user: rawptr, deliver: proc(user: rawptr, w: ^window.Window)}`
  is declared in both packages with the same shape. A nil `deliver` disables
  delivery. The window and its native view are borrowed for the call only.

## One policy

`odin/silent_policy` is value-only: it imports no editor, AppKit or Gekko and owns
no storage. Adapters sample positive scalar facts and hold a `Life` value.

- `admit` classifies a run before any native setup. Unattended together with
  activation is rejected even without a driver. A driver additionally needs
  `unattended`, no activation, no Gekko exclusion
  (`unattended_config_failure`) and no reading handler or finite session. Rejection
  returns `Bad_Config` (viewer: unsuccessful and safe; editor: `Invalid`, no
  quarantine). Flags are never rewritten. Runs without a driver keep their behavior
  (including finite reading sessions and interactive timers).
- `decide`/`step` implement delivery: terminal states (stop, failure, quiescence)
  outrank everything; then driver, reentry, one delivery per turn, window identity,
  live view, active Gekko service, zero draw and dispatch depths, idle host, inert
  process, hidden window, no effective focus, no GPU error. An unknown observation
  is a false fact and never authorizes delivery.

## Service turn

Gekko calls the unattended service once per loop turn, on the main thread, at depth
zero. The adapter

1. refuses a wrong window or a nested entry before doing work;
2. runs the ordinary service first (slot drain, reconciliation, media, layer and
   display work for the editor; busy-retry observation for the viewer);
3. resamples facts and, if the decision allows, runs the callback once;
4. never calls back after stop, failure or quiescence, and clears its driver
   reference on quiesce (also inside quarantined storage).

The editor's own busy bracket is released before the callback, so the native
wrappers dispatch synchronously. During the callback `Panel.grant` is open: the
insertion, selection, composition and cancel guards (`input_open`) accept the
synthetic input, while the panel and host stay unfocused. The grant is cleared on
every exit and on quiesce.

## Busy viewer retries

In an unattended viewer a busy draw is deferred and records one pending retry in
`Life`. The Gekko service (also without a driver) observes the settled GPU snapshot
and requests one display. No timer, retry block or nested loop is created. GPU
errors fail the run; stop and quiesce clear the retry.

## Verification map

| Claim | Where |
| --- | --- |
| admission and delivery decisions, counts | `odin/silent_policy/policy_test.odin` |
| rejection before setup, grant scope, driver ownership | `odin/rich_editor/silent_test.odin` |
| Lean safety proofs | `Silent.lean` |
| Quint lifecycle, witnesses, named traces | `silent.qnt` |
| production replay and tampered trace rejection | `replay/`, `replay_controls.py` |
| hidden viewer: select, copy, strokes, Escape, cancel, close | `tests/document_viewer` |
| hidden ordinary editor: 東京です to 京都です, late delivery, failures | `native/` |

Not covered: a forwarded `Client` through a hidden PDF layer window. It runs the same
`run_window_impl` path, but no hidden PDF fixture is part of this gate.

Run everything with `mise run verify:silent-editor`.
