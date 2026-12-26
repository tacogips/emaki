# diagram_window implementation

Run `mise run test:diagram-window` for the native tests, Raven Lean audit,
Quint scenarios and 100 ITF replays against the real headless host. The
separate native smoke test draws the initial document and checks the
result of dragging, undo and redo under Metal validation.

## Layout

| File | Role |
|---|---|
| `lifecycle.odin` | Pure state machine: phase, authority, damage serials, prepared stamp, two completion slots with incarnations, release obligations, close/drain/timeout/teardown, save grant. No AppKit, Metal or allocation. Shared by the host, the tests and the replay. |
| `translate.odin` | Native key and scroll translation to semantic plans, CLI-independent predicates (`finite64`, `metrics_ok`, `canvas_contains`). |
| `host.odin` | `Host`: one `edit.Session`, `input.Controller`/`Binding`, `presenter.Source`/`Presenter`, builtin catalog, epochs, hooks (`resize`, `pointer`, `scroll`, `key`, `focus`), change observation (`host_after`), save. |
| `draw.odin` | Compose/encode through `diagram_view`, completion slots (block created before encode, atomic state written last), reconcile against `gpu_snapshot.submitted`, bounded close drain, service timer, `host_init/close/draw`. |
| `file.odin` | This host's file rules over `odin/document_file` (retained dirfd, `O_NOFOLLOW`, double identity guard, exclusive temp sibling, verify, dir sync, post-rename uncertainty). |
| `smoke.odin` | In-memory `--smoke` fixture and verdict machine (x = 40, 160, 40, 160 with history flags; 32 draws; 10 s watchdog; no IO). |
| `run.odin`, `app/main.odin` | `parse_cli`, `run_app` (exit 0, 1 or 2) and the executable. |
| `headless.odin` | Checked headless host construction and release for the command driver, replays and tests. |
| `testsupport.odin` | Fixture opener shared by tests and replays. |
| `*_test.odin` | `lifecycle_test`, `translate_test`, `host_test` (headless callbacks), `file_test`, `gpu_test` (offscreen Metal readback at 1× and 2×), `fake_test` (Gekko fake backend, including close while busy). |
| `Window.lean` | Proofs of the lifecycle and publication contract. |
| `window.qnt` | Quint model, `safe` invariant and nine `_run` witnesses. |
| `replay/` | Replay driver and adapter tests. |

## Design decisions that matter

- One stable `edit.Session` serves input, presenter and save. `diagram_command.Session.ed` is never used or
  written. `host_single_authority` checks session, catalog and both epochs agree after open.
- Every hook compares the generation, controller revision and camera before and after (`host_after`), also on
  rejected events, and routes the result through `lc_changed`. A generation change without authority sets
  `violation`, which `lc_invariants` forbids.
- Slots: `Reserved` (no obligation) → `Encoded` (obligation created by a nonnil submission) → `Submitted`
  (reconciled against Gekko's committed count) → released by the completion. An encoded attempt Gekko never
  committed is retired by `lc_reconcile` and the damage retained, so abandoned work never leaks an obligation.
- A close that waits past `CLOSE_WAIT_NS` records `pinned`, marks the host `leaked` and never frees memory a
  completion block can still reach. A late completion still retires its obligation.
- Counter exhaustion calls `lc_fail`, so a failed lifecycle is never Live.

## Reentrancy and retained damage (round 2)

`h.busy` marks a mutation, prepare, encode or save. Input and save sections use `host_enter`.
The draw callback enters directly after handling nested attempts. All leave through `host_leave`.

- **Nested draw** (`host_draw`, `host_draw_nested`). A draw callback that arrives while `busy` is held (for
  example AppKit drives a synchronous display from `setTitle:` inside `dispatch` or `host_save`) calls
  `lc_busy_draw`: the display request is consumed, the damage is retained (`deferred`) and the attempt is
  abandoned through `window.defer_frame`. Gekko then waits for a fresh `request_display`, so the wake is
  guaranteed twice: `host_leave` calls `lc_tick` as soon as the section unwinds (flag `redraw_pending`),
  and `timer_ensure` keeps the service timer running, whose tick wakes the damage once a slot is free.
  Nothing is reserved, encoded or acknowledged.
- **Nested input is refused before any host flag changes.** `host_pointer`, `host_key`, `host_run_plan`,
  `host_set_tool` and `host_cycle_shape` count `nested_dropped` and return without touching `capture`,
  `swallow`, `token`, `space`, the tool or the shape, so the flags stay in step with the controller.
- **Nested resize is coalesced**: the newest sample is kept in `pending_resize` and applied once by
  `host_leave`, so the viewport and the descriptor cannot change between prepare and encode.
- **Nested blur and Space release are remembered** (`focus_pending`, `space_up_pending`) and applied on
  unwind, so a gesture or pan mode is never left latched.
- **A draw that returns through `window.defer_frame`** (`draw_deferred`) is folded by Gekko into "waiting"
  only after the hook returns, so a request issued while `host_leave` unwinds inside it would be lost.
  `host_leave` therefore turns such a request into retained damage (`lc_busy_draw`) and leaves the wake to
  the service tick instead of requesting a display itself.
- **Title updates never run while busy** (`title_dirty`): `setTitle:` can drive AppKit synchronously.
- `host_draw` synchronizes the frame's metrics (through `host_resize_apply`) before it reserves a slot, which
  covers direct callers; Gekko already publishes them through the resize hook. `.Skip` (not live) defers
  quietly and never latches a second failure; a smoke failure noted at draw entry ends the draw.
- In `--smoke`, native (non-synthetic) pointer, scroll and key events are ignored.

The window exposes host operations to `odin/window_commands`, which imports both
this package and `odin/diagram_command`. The GUI host has no reverse dependency.

## Proof and model

`Window.lean` (namespace `Emaki.DiagramWindow`) defines a pure `Step` relation over `Nat` fields mirroring
`Lifecycle` with two explicit slots, and proves: `init_inv`, `inv_step`, `inv_reach` (including the coverage
invariant), `conserve`, `released_le_created`, `ack_le_demand`, `ack_mono`, `released_mono`, `created_mono`,
`encode_exact` (only the exact prepared stamp is encoded), `retry_preserves`, `busy_draw_retains`,
`busy_wake`, `gen_authorized`,
`read_only_baseline`, `baseline_verified_only`, `closed_admits_nothing`, `destroy_needs_quiet`,
`quiet_can_destroy`, `drain_then_destroy`, `complete_slot0/1` and `close_busy_progress`. No `sorry`, `admit` or
`axiom`. Not covered: AppKit scheduling, GPU pixels, filesystem atomicity, Odin memory safety, and the
correspondence between the relation and the Odin code. That correspondence is what the replay exercises.

`window.qnt` records `op`, its inputs and `ok` in every post-state and carries ghosts `pg`/`pa` for the
authority check. `safe` restates the lifecycle invariants independently of `lc_invariants` plus the content
rules (`clean == (w == bw)`, no generation movement without authority, read-only never moves content or
baseline). Witnesses: `busy_edit_wake_run`, `stale_completion_run`, `close_pending_deferred_run`,
`close_after_encode_run`, `close_timeout_run`, `read_only_run`, `save_undo_run`, `suspend_resume_run`,
`busy_draw_wake_run`, `completion_error_run`. A `step` in the Destroyed phase can only reopen, so 60-step
traces keep moving.

Round 2 model changes. The content `w` is now the two-bit flip state of the selected element (edits are keys
H and V), and every edit, undo and redo advances the generation and the descriptor (the controller's overlay
revision) in one demand step. A new `busy` action is `lc_busy_draw`; `Step.beginBusy` in `Window.lean`
mirrors it (`busy_draw_retains`, `busy_wake`, preservation by `inv_step`). The drained invariant is
tightened (Drained and Destroyed own no slot and a drained window is never pinned, in `lc_invariants`,
`Window.lean` and `safe`), `saveOff` implies `editable` replaces a tautology, and `step` weights productive
actions (a `Set` collapses repeated choices, so weights are repeated entries and separate actions) to keep
traces Live long enough for multi-frame publication, wakes and undo/redo cycles. `lc_cancel_draw` without
retry now fails the lifecycle in the same transition (the model's `cancelR`). `nextInc`, the
deprecation and the other Lean repairs from the coordinator are untouched.

`replay/main.odin` builds a fresh headless production Host per trace and applies each action through the real
procedures. Edits, undo, redo and overlay changes go through the production key hook (`host_key`: H, V,
Cmd+Z, Cmd+Shift+Z, Cmd+A), the real `input.Controller` and the real `edit.Session`; `prepare` runs
`compose_prepare` (`input.frame_build`, the key check, `presenter_assemble`; only Metal view preparation is
absent headless); `busy` runs `host_draw_nested`. The lifecycle procedures, `host_resize` and the save grant
are called as before. It compares all lifecycle fields, the flip state, the baseline flip state parsed from
the host's baseline text and the history depths after every step, and also runs `lc_invariants`. Expected
values never initialize or repair actual state. The one setup step outside the trace (selecting the element
and setting the viewport through the real controller, then starting the lifecycle again) is documented in
`apply_init`.

See [verification results](tests.md) for the native, Lean, Quint and Metal checks.

## Verification boundaries

Use `MTL_DEBUG_LAYER=1 mise run smoke:diagram-window` on a graphical Mac.
The Quint replay exercises scheduling at the lifecycle level. It compares
history depths and the current width. Native tests additionally cover file
replacement, fake-backend scheduling, allocation failures and GPU readback.
The differential walk treats a permanent cancellation and the immediate
host failure as a single action, matching the production draw callback.
