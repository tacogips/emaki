# Repair of the hand-run defects of 2026-12-31

Slice `emaki-hand-run`, base `fec51d8b`, designed 2026-12-31. Line numbers are those of the base.

Evidence is in the notes directory of this slice: `report.md` (the hand run), `repro_test.odin.txt` (the reproduction) and `design-sweep-*.log`. It comes from a scratch copy. Nothing in the checkout was changed except this file.

## 1. Findings

| # | Report | Verdict | Work in this slice |
|---|---|---|---|
| 1 | The workspace quits when leaving Rich | Confirmed, exact cause found, reproduced offscreen | Repair the cause and contain refused frames |
| 2 | `file_window` gives Latin letters with a Kana source | No defect found in the code. The cause stays unknown | None. Second hand run, section 9 |
| 3 | A program started from a shell is not active | Our call is earlier and weaker than the one of the Rust program | One activation from the running loop. The effect needs a hand run |
| 4 | `Movie` is not a pane name | Mistake of the test plan | None |

### 1.1 Why the workspace quits

A pane with a movie shows its content 2 points inside its border. While Rich slides out of the window, one displayed frame can show less than 2 points of it. The pane is then visible, but the inset area is empty, and the editor refuses to lay out an empty area.

1. `video_clip` insets the clip by `VIDEO_BORDER` = 2 when `b.video != nil` (`odin/workspace_host/video_pane.odin:254`).
2. `rich_draw` returns early only for an empty `b.body_clip`, which has no inset (`draw.odin`, `rich_draw`).
3. `rich_configure` passes the inset clip to the editor (`rich.odin:98`). `configure` sets `vp_valid = false` (`odin/rich_editor/layout.odin:65`), `layout` then refuses (`:86`) with `.Invalid`, and `rich_configure` returns false without recording a reason.
4. `rich_prepare_proc` refuses. `host_compose` returns `.Child`, and `host_begin_attempt` calls `host_fail` (`odin/strip_window/compose.odin:69`).
5. `workspace_strip_frame` calls `fail(ws,.Render)` and returns false (`native.odin:174`). Gekko ends the run with `Draw_Rejected` (`vendor/gekko/window/session.odin:680`).

The measured frame: turn 27 of the slide at 8 ms steps, 1200 x 760 points at 2x. Rich bounds x = -599.3009, width 600. Visible width 0.6991. Inset width 0. Layout error `Invalid`.

| Content of Rich | Leaving Rich on the base |
|---|---|
| one movie, never played | refused |
| one inserted movie | refused |
| movie and drawing | refused |
| everything of the report | refused |
| drawing only, picture only, nothing | survives |

So picture, drawing, playback, texture count and memory play no part. That the tester's simpler movie case survived fits the cause: a displayed frame must land in the 2 point window. This last step is an inference.

With the early return of section 4.1 in the scratch copy, four sweeps over 15 focus changes passed: 1x and 2x, 8 ms and 3 ms steps, 7 to 21 frames below 2 points each. The same test without it fails.

### 1.2 The general rule is missing

Every refusal ends the program, whatever its cause:

| Place | Refusal that ends the program today |
|---|---|
| `compose.odin:69`, `host_begin_attempt` | a pane's draw, the controller frame, metrics, chrome, a text budget with nothing in flight |
| `compose.odin:169`, `host_encode_failed` | encoding of any pane |
| `odin/strip_window/native.odin:560` | completion block, encoding, registration |
| `odin/workspace_host/pane.odin:620`, `pin_for_draw` | a missing ticket sets `ws.failed` directly |
| `workspace.odin:707`, `frame_end` | a refused Code layout after the frame |
| `rich.odin`, `rich_settle_result` from `rich_configure` | allocation, native or overflow error of a viewport change |

### 1.3 Window hosts with a draw hook

| Host | Shares the defect | In this slice |
|---|---|---|
| `odin/workspace_host/native.odin:121` | yes | repaired |
| `odin/strip_window/native.odin:520` | yes | repaired |
| `odin/rich_editor/window.odin:771`, plain and with controls (`run_chrome_window`): `examples/rich_editor`, `odin/source_editor` | yes: a layout or encoding error calls `fail`. An empty clip is already deferred | repaired |
| The same host with a layer (`odin/pdf_bridge`), a reading run or a finite session | yes | open, still ends (section 9) |
| `odin/file_window` | no: AppKit draws, there is no draw hook | none |
| `odin/diagram_window/draw.odin:497` | yes: preparation and encoding | open |
| `odin/drawing_window/draw.odin:433` | yes: preparation and encoding | open |
| `odin/mac/frames.odin:234` | yes: preparation, status and encoding | open |
| `odin/document_host/native/viewer.odin:250` | yes, and without any reason | open |
| `odin/composer/native/render.odin`, `draw_frame` | yes | open |
| `odin/terminal/view/paint.odin`, `view_draw` | yes, counted but not named | open |
| `odin/chart_view/example/app.odin`, `odin/bento_view/example/app.odin` | yes. Unexpected preparation or encoding errors reject the draw. Repeated CoreText measurement errors fail after three retries. | open |

The open hosts need the same rule from Gekko (section 10).

### 1.4 Kana in `file_window`

The view is a stock `NSTextView` from `scrollableTextView` (`odin/file_window/host_darwin.odin`, `build_native`).

| Question | `file_window` | Workspace |
|---|---|---|
| Who receives keys | AppKit's own `keyDown:`. No subclass, no override of `inputContext` or `acceptsFirstResponder` | Gekko's view, `interpretKeyEvents:` (`vendor/gekko/ime/appkit.odin:303`) |
| Input client | AppKit's | Gekko's `NSTextInputClient` |
| First responder | set at open, before activation | set in `ak_front`, before activation |
| Events | own loop: `nextEventMatchingMask:` and `sendEvent:` for every event (`drive_darwin.odin:23`) | `[NSApp run]` |
| Key equivalents | menu items only, with Command | `workspace_key`, Command keys only |
| During composition | `sync_text` leaves marked text alone (`host_darwin.odin:634`) | same rule |

No line takes a plain letter away from the input context. The own loop is the only structural difference, and it passes all events on unchanged. The code gives no reason for Latin letters, but reading cannot prove that Kana works.

### 1.5 Activation

| | Rust program | Workspace now |
|---|---|---|
| Call | `cx.activate(true)` (`git show 6937479:crates/emaki-gpui/src/main.rs`), which is `activateIgnoringOtherApps:YES` (`gpui-pre-macos-0.3.14/src/platform.rs:652`) | `activate` (`vendor/gekko/window/backend.odin:704`) |
| Moment | in `applicationDidFinishLaunching:`, after the policy was set to Regular | before `[NSApp run]`, so before launching has finished |
| Policy | Regular | Regular (`backend.odin:199`) |

`NSApplication.h` says that `activate` works "if possible" and expects the other application to yield. A shell does not yield. For `activateIgnoringOtherApps:YES` the same header says "the app activates regardless", and marks it as to be deprecated.

macOS makes the final decision. No check here can show the effect, because an activation would steal the focus.

## 2. What the user gets

1. Insert a movie in Rich, press Command-5. Diagram opens and the workspace stays.
2. If a pane cannot be drawn, its area shows "Rich cannot be drawn: layout Invalid". The other panes work. Rich is tried again and returns by itself.
3. If a whole frame cannot be drawn, the last good picture stays and the next try follows after 100 ms, later after at most 3.2 s. Any edit or resize tries at once.
4. Saving and closing work the whole time.
5. `emaki` started from a shell asks to come to the front once.

## 3. Invariants

- **I1** A refused pane or frame never sets `Workspace.failed` or `Host.failed` and never requests a close.
- **I2** These still end the program: a GPU completion that failed, a different or missing renderer, a refused deferral, exhausted counters, an encoded slot that the lifecycle rejects, and broken ownership of tickets or leases.
- **I3** After a refusal the slot is free. Its text pins and custom operations are retired exactly once, and `created == released` plus what is in flight.
- **I4** With no other demand (an edit, a resize; a redraw alone is none in the rich editor window), a permanent refusal causes at most one attempt per deadline. An encoding refusal causes one more, which shows the reason.
- **I5** A refused frame or pane always has a next try, until the window closes.
- **I6** A refused pane does not change what other panes draw in that frame.
- **I7** Every refusal names pane, stage and error. The last one is in the final report line.
- **I8** A scripted run with a refusal fails, so that no test can hide one.

## 4. Design

### 4.1 The cause

New in `odin/workspace_host/rich.odin`:

```odin
// The part of the body that the editor lays out. Empty while less than the movie border shows.
rich_clip :: proc(b: ^Pane_Box, pl: sw.Placement) -> dec.Rect
```

It holds the two lines that compute `clip_r` in `rich_configure` today. Three callers use it:

- `rich_configure`, instead of its own lines.
- `rich_draw`: `if dec.rect_empty(rich_clip(b, pl)) {return .Ok}` replaces the test of `b.body_clip`. It stays after background and toolbar and before `pin_for_draw`. No ticket is taken.
- `frame_end`: the Rich branch at `workspace.odin:710` also needs a nonempty `rich_clip`. Otherwise a sliver after a resize leaves the frame unpublished.

### 4.2 The retry gate: new package `odin/draw_gate`

Pure, no imports beyond `base` and `core`, no allocation. The strip host and the rich editor window share it.

```odin
package emaki_draw_gate

FIRST_MS :: 100
LIMIT_MS :: 3200
STRIKES_MAX :: 5

Gate :: struct {
	refused: bool,
	asked:   bool, // the retry of this deadline was already requested
	strikes: u8,
	at:      u64,  // ms
}

delay  :: proc(strikes: u8) -> u64              // FIRST_MS << min(strikes, STRIKES_MAX)
refuse :: proc(g: ^Gate, now: u64)              // see below
ready  :: proc(g: Gate, now: u64) -> bool       // !refused || now >= at
due    :: proc(g: ^Gate, now: u64) -> bool      // refused && !asked && now >= at; sets asked
pending :: proc(g: Gate) -> bool                // refused && !asked
postpone :: proc(g: ^Gate, now: u64)            // the attempt had to wait and gave no verdict, see below
clear  :: proc(g: ^Gate)                        // g^ = {}

TEXT_MAX :: 160
Text :: struct {buf: [TEXT_MAX]u8, n: int}
text_set :: proc(t: ^Text, s: string) -> bool   // true when it changed; cuts at a UTF-8 boundary
text_of  :: proc(t: ^Text) -> string            // borrowed from t
```

`refuse`: when already refused and `now < at`, change nothing, because extra demand must not lengthen the wait. Otherwise set `at = now + delay(strikes)`, saturating at `max(u64)`, raise `strikes` up to `STRIKES_MAX`, set `refused` and clear `asked`.

`postpone`: when `refused && asked`, set `at = now + FIRST_MS` (saturating) and clear `asked`. `strikes` stays, because nothing was refused. In every other state it changes nothing. Without it, a requested retry that only waits for a free slot would leave `asked` set, and nobody would ask again. Only the rich editor window calls it: the strip host's own lifecycle keeps the wake of a waiting frame.

### 4.3 The strip host (`odin/strip_window`)

```odin
Refusal_Stage :: enum u8 {None, Draw, Encode, Layout, Frame, Metrics, Chrome, Text_Budget, Block, Register}

Refusal :: struct {
	stage: Refusal_Stage,
	pane:  Pane_Id, // 0: the whole frame
	seq:   u32,
	count: u64,     // refusals since init
	text:  gate.Text,
}

// A child names why its draw, prepare or encode refuses. The first note of a pane in an attempt
// wins. The bytes are copied. Without a note the stage alone is reported.
host_note :: proc(h: ^Host, id: Pane_Id, why: string)

// A child found after the frame that it cannot be laid out. It is tried again at its deadline.
host_refuse_pane :: proc(h: ^Host, id: Pane_Id, now: u64)

host_last_refusal :: proc(h: ^Host) -> Refusal
```

Changed signatures: `host_tick(h, now)`, `host_encode_failed(h, idx, now)`. There is no default for `now`: a default would hide a caller that ignores the deadline. The compiler finds every caller. Those outside the package are in `odin/workspace_host`, its `consumer` and `canvas_replay`, `odin/strip_window/{consumer,example,replay}`, `tests/editable_lasso/workspace`, `tests/code_pane/bench`.

New fields:

- `Env.refused: proc(user: rawptr, r: ^Refusal)`, optional. Called when a new episode starts or the text changes, never for each retry. `r` is borrowed for the call.
- `Host`: `gate`, `refusal`, `culprit: Pane_Id`, `stopped_short: bool`.
- `Pane_Rec`: `gate`, `hold: bool`, `drawn: bool`, `note: gate.Text`.
- `Counters.refusals`.

**A pane refuses while composing** (step 4 of `host_compose`):

1. Before the draw callback, remember the lengths of `quads`, `draws`, `pins`, `customs` and `items`. Every append adds a new item, so lengths are enough.
2. After the callback, add the new customs to `rec.refs` as today.
3. On refusal: if `h.failed`, return `.Child` as today. If the text cache is `.Busy` and another slot is occupied, return `.Busy` as today.
4. Otherwise roll back: retire each custom after the mark in list order and lower `rec.refs`, with `slot.retiring = .Discard` during the calls. Release each pin after the mark. Shrink the five lists with `resize`. Extract the loop from `slot_retire`, so one procedure serves both.
5. Look the pane up again: `ri = find_rec(h, row.id)`. If `ri < 0`, `continue` with the next pane: no gate, no reason, no border. Otherwise set `rec = &h.recs[ri]`. The rollback runs code that can remove a record (`rec_destroy_at`), and a removal shifts `h.recs`, so the old pointer must not be used after it.
6. Refuse `rec.gate`, record the refusal, and paint the reason with a fresh `Canvas`: a filled rectangle over the pane, then one line of text at the visible left edge. If the text fails, roll back to the marks and paint the rectangle alone. If that fails, the whole frame is refused.
7. Continue with border and next pane.

Today no pane can be removed during its own draw: `host_compose` runs with `h.busy` set, `host_close_pane` and `host_add_pane` then return `.Busy`, and a close waits for `host_leave`. So `rec` stays valid through the callback in step 2, and the lookup in step 5 is a guard that costs one search. An earlier version of this design said that a pane can die there. That was wrong, but the guard stays, because step 5 must not depend on a rule of another file.

The text cache can refuse without damage to the list, so step 6 also covers a cache that is too small for any text.

**A pane refuses while encoding.** `host_encode_list` gets a last parameter `culprit: ^Pane_Id = nil`, set to the owner of the custom operation that refused. A failed text run has no single owner and reports 0. `host_encode_failed` then:

1. cancels the slot with `lc_cancel_draw(.., retry = true)` and retires it,
2. with a culprit: looks it up with `find_rec` after the retirement, never before, then refuses that pane's gate and sets `hold`. If the pane is gone, it goes on as in 3,
3. without one: refuses `h.gate`,
4. sets `stopped_short`, so that `host_end_attempt` does not request the next animation frame.

The caller defers the frame. The next service tick requests a new attempt. That attempt finds `hold` and an early gate, skips the pane's draw callback and paints the reason. At the deadline the pane is drawn again.

**The whole frame refuses** (`.Frame`, `.Metrics`, chrome, block, registration): cancel with retry, retire, refuse `h.gate`, return `.Defer`. Gekko keeps the last presented frame. `hits_ok` stays false as for any failed attempt, so clicks wait for the next good frame. Keys, menus and close work.

**Success.** `host_encoded` clears `h.gate`, and clears `gate` and `hold` of each pane with `drawn`. Clearing after composing would be too early, because encoding can still refuse. `host_metrics_apply` clears all gates when size or scale changes.

**The tick.** `host_tick(h, now)`:

1. For each live pane, `gate.due(&rec.gate, now)` requests one `host_damage`.
2. `gate.due(&h.gate, now)` is evaluated. While `!gate.ready(h.gate, now)`, return before `lc_tick`.
3. `lc_tick` as today.

`host_needs_service` is also true while any gate is `pending`. The service timer then compares numbers every 20 ms, as it does for any deferred frame, and starts no drawing.

**What stays fatal.** `lc_begin_draw` returning `.Fail`, `h.failed`, `host_complete(.., ok = false)`, `!host_encoded` after a registered completion, and all checks at the start of `native_draw`. In `native_encode_attempt` split the last condition: `on_frame_completion` refused is a refusal, `host_encoded` refused is `host_fail`.

`native_encode_attempt` returns `Encode_Result {Encoded, Refused, Failed}`. `native_draw` defers on `.Refused` and returns false on `.Failed`.

### 4.4 The workspace

- `pane_note(b, stage: string, err: any)` formats into a stack buffer with `fmt.bprintf` and calls `sw.host_note`. Every `return false` or `.Failed` on the draw path names its condition: `rich_configure`, `rich_prepare_proc`, `rich_encode_proc`, `document_prepare`, `document_encode`, `draw_*`, `diagram_*`, `book_prepare`, `book_encode`, `code_draw`, `stream_draw`, attach failures and toolbars. Example: `layout Invalid`, `begin_frame Busy`.
- `rich_configure` is used while drawing and by input. A `configure` error is noted and returns false. It no longer reaches `rich_settle_result`, which keeps its failure for `dispatch`, where an edit can be lost. A refused `video_insert` is noted too; the seed is tried only once, as today.
- `pin_for_draw` keeps `render_fault`, notes `no ticket`, and no longer sets `failed`. When `ticket_pin` found broken accounting it has already called `fail`, so I2 holds.
- `frame_end`: a refused Code layout calls `host_refuse_pane` in place of `fail(.Component)`. The frame stays unpublished. This needs the time, so `frame_end` takes `now` from `sw.now_ms(ws.app)`.
- `workspace_strip_frame`: `.Refused` defers like `.Defer`. `.Failed` ends as today.
- `run_window` sets `env.refused` to a procedure that prints one line: `workspace: Rich cannot be drawn: layout Invalid (next try in 100 ms)`.
- The final line gets ` refused <count>: <pane>: <stage>: <text>` appended only when the count is not zero. `Report` keeps its fields, because `tests/workspace_input.py:37` compares the line of a run without refusals exactly.
- With `opts.smoke`, `ok` also requires a refusal count of zero (I8).

### 4.5 The rich editor window

**Which windows.** One predicate, used everywhere below:

```odin
// A refused frame is tried again instead of ending the window.
contained :: proc(h: ^Host) -> bool {
	return h.session == nil && h.reading == nil && h.layer.open == nil && !h.unattended
}
```

- Windows with controls are included. `h.frames.single` must not be part of the test: it is also true for every chrome window (`window.odin:171`), so for `examples/rich_editor` and `odin/source_editor`, the two that hold unsaved text.
- `!h.offscreen` is not enough to keep layers out: `host_init` clears `offscreen` when a layer window has a native view (`window.odin:409`). `h.layer.open` is stable for the whole run.
- Finite sessions, reading runs, layers and unattended runs keep failing closed. Each branch below is taken only when `contained(h)`. Otherwise the code of today runs unchanged.

New fields of `Host`: `gate: gate.Gate` and `refused_text: gate.Text`. The name `refusal` is taken (`ime.Error`).

**Two procedures.**

- `refuse_note(h, stage, err)`: refuses `h.gate` with the current time and prints one line when the text changed. Allowed at any time.
- `refuse_frame(h, w, stage, err) -> bool`: `refuse_note`, then `return window.defer_frame(w)`. Only inside `host_draw`, because Gekko refuses a deferral outside a draw (`vendor/gekko/window/session.odin:448`). Calling both for one error is harmless: a refusal before the deadline changes nothing.

Neither sets `h.frames.deferred`. The gate alone owns the retry, because `display_wake` drops `deferred` when the viewport is empty.

**Viewport errors.** `resample` has callers inside and outside a draw, so it never defers.

1. It stores `h.configure_err` as today.
2. For `.Native` and `.Allocation` it calls `refuse_note`, then `settle` with a new last parameter `fatal = false`, which skips only `fail_on`. The client is still notified, and a failed `bridge_sync` still ends the window. `refuse_note` comes first, so that the `timer_ensure` in `settle` sees the waiting gate.
3. `.Overflow` stays fatal: the generation counter is exhausted (I2). `.Invalid` and the others are not fatal today and stay as they are: the old viewport remains and is drawn.
4. `host_draw`, after its `resample` and the test of `h.failed`, and before the test of `vp_valid`: if `h.configure_err` is `.Native` or `.Allocation`, `return refuse_frame(h, w, .Viewport, h.configure_err)`.

**Other refusals in `host_draw`.**

- A `layout` error and a missing completion block: `refuse_frame`. For the block, cancel the slot first, as today.
- An error of `host_encode`, after `blk->release()` and `frames_cancel`: this test comes before the Stale and Busy cases.
  - `h.failed`, `h.leaked`, `encoded.debt` or `.GPU`: fatal, as today.
  - `.Busy` while another slot is occupied: defer without a verdict, see below.
  - everything else, also `.Stale` and a `.Busy` with nothing in flight: `refuse_frame`.
- `frames_retry_stale` must not run in a contained window. Its second call sets `Frames.failed`, and after that no slot can be reserved and `display_wake` never wakes.
- An empty viewport defers as today and clears the gate. There is nothing to paint until a resize.
- `frames_reserve` with nothing in flight (exhausted counter), `frames_encoded`, `gm.on_complete` and pin accounting stay fatal.
- The end of a successful `host_draw`, after `gm.on_complete`, clears the gate.
- **Deferrals without a verdict.** A nested draw (`h.busy`), `movies_defer`, a full `frames_reserve`, a parked frame, `.Busy` with another slot occupied and `movies_abandon` defer as today. When `contained(h)`, each first calls `gate.postpone(&h.gate, now)`. Put this in one helper, `defer_wait(h, w) -> bool`, which then returns `window.defer_frame(w)`. With a clear gate it changes nothing, and `display_wake` wakes the window as today.

**The wake.** `display_wake` has five callers in `window.odin`. All go through one procedure:

```odin
// demand: the user changed something, so the deadline does not apply.
display_due :: proc(h: ^Host, fresh, demand: bool) -> bool
```

While `contained(h) && !demand && h.gate.refused` it returns false and leaves `deferred` alone. Otherwise it returns `display_wake(...)` as today.

The test is `refused`, not `!gate.ready(h.gate, now)`. After the deadline `ready` is true until the retry is drawn, `dirty` is still set and no slot is occupied. The `else` branch of `service_body` has no `queued` test, so it would then request a display on every tick (I4).

| Caller | `demand` |
|---|---|
| `after_native`, `settle` | any of `r.changed`, `r.selection_changed`, `r.input_changed` |
| `host_resize` | true |
| `service_body`, branch for sessions and `h.frames.single` | `generation != before` |
| `service_body`, `else` branch | `generation != before` |

A redraw alone waits for the retry of the gate. Otherwise a playing movie, whose service asks for a redraw again and again through `settle`, would repeat a refused frame on every tick. Scrolling waits too, for at most 3.2 s.

`service_body` asks `gate.due(&h.gate, now)` before these two branches. If it is due, it calls `window.request_display` and skips both branches. So the retry does not depend on `single`, `vp_valid`, `dirty` or `queued`. `timer_needed` is also true while `contained(h) && gate.pending(h.gate)`.

**Why no retry is lost (I5).** While the gate is refused, one of two things holds. Either `asked` is false, then the timer runs and `gate.due` asks at the deadline. Or `asked` is true, then a display request is outstanding in Gekko. The draw that serves it ends in one of four ways: success or an empty viewport clears the gate, a refusal sets the next deadline, a deferral without a verdict calls `postpone`, and a fatal error ends the window. If Gekko skips the cycle before the draw hook, the window stays dirty and the request stays with Gekko. Chrome windows already rely on this today through `queued`.

The window has no text area of its own for a reason, so the last good frame stays and the reason goes to stderr.

### 4.6 Activation

New file `odin/workspace_host/activate.odin`:

```odin
// Decides the single activation of an interactive session.
activation_step :: proc(done, wanted, running, active: bool) -> (call, next_done: bool)
```

`call` is `!done && wanted && running && !active`. `next_done` is `done || !wanted || running`. `service_tick` evaluates it before the dispatch, with `wanted = !opts.smoke && !ws.unattended`, `running = NSApp.isRunning`, `active = NSApp.isActive`, and calls `activateIgnoringOtherApps(true)` from `vendor:darwin/AppKit`, which `inert.odin` already imports.

The first submitted frame always starts the service timer, and that timer runs only inside `[NSApp run]`. So the call comes within about 20 ms after the first frame, once per session. A user who switches away later is not disturbed.

This is a product fallback for a Gekko gap, not a second activation layer. Other windows keep Gekko's call.

## 5. Ownership and failure paths

| Data | Owner and lifetime |
|---|---|
| Notes and refusal text | fixed buffers in `Pane_Rec` and `Host`, copied on entry. No allocation, so a refusal for lack of memory can still be reported |
| `Refusal` in `Env.refused` | borrowed for the call |
| Custom operation of a refused pane | retired once by the rollback. `ticket_observation` accepts it as `.Discard`, because the reservation is still `.Reserved` and `retiring` is `.Discard` |
| Command buffer after an encoding refusal | uncommitted. Gekko abandons it. `rich_paint.abort` runs in the retire callback before the buffer could be used again |
| Completion block of a refused attempt | released by `native_encode_attempt`, never registered |

A pane must never be patched over inside a half-encoded frame that is then committed: its painter was aborted, and the GPU could read buffers that are already reused. That is why an encoding refusal abandons the frame.

| Failure | Result |
|---|---|
| The reason text does not fit or cannot be shaped | plain rectangle |
| The rectangle cannot be appended | whole frame refused, last good frame stays |
| `defer_frame` refused | fatal, as today |
| Window closes while a gate waits | `lc_close` stops admission. Gates own nothing |
| Pane removed while refused | its record goes with it |
| Pane gone after a rollback or a retirement | found by the second lookup: nothing is written through the old pointer |

## 6. Files

| File | Change |
|---|---|
| `odin/draw_gate/gate.odin`, `gate_test.odin`, `gate.qnt`, `replay/main.odin`, `replay/replay_test.odin` | new |
| `odin/strip_window/{types,host,compose,encode,native,canvas}.odin` | section 4.3 |
| `odin/strip_window/refusal_test.odin` | new |
| `odin/workspace_host/{rich,draw,pane,native,workspace,schedule,code,document,book,stream_pane}.odin` | sections 4.1 and 4.4 |
| `odin/workspace_host/activate.odin`, `activate_test.odin` | new |
| `odin/workspace_host/consumer/hand_run_test.odin` | new, from `repro_test.odin.txt` |
| `odin/rich_editor/window.odin`, `refused_frame_test.odin` (new) | section 4.5 |
| `tests/hand_run/check.py` | new, mutation controls |
| `raven.json`, `scripts/formal_parts.json`, `mise.toml` | registration |
| Tests of section 8.2 | new expectations |

Package rule: `odin/draw_gate` imports nothing of this repository. `strip_window` and `rich_editor` import it. The workspace reaches it only through `strip_window`.

## 7. Formal work

**Quint: `odin/draw_gate/gate.qnt`.** The gate is a small state machine over time, and the busy loop is the failure that tests find badly.

- State: `now`, `refused`, `asked`, `strikes`, `at`, `asks`, `refusals`, `postpones`, `lastAsk`.
- Actions: `advance(20 | 100)`, `tick`, `attemptRefused`, `attemptGood`, `attemptWaits` (calls `postpone`).
- `safe`: `asks <= refusals + postpones`; two asks of one episode are at least 100 ms apart; `strikes <= 5`; `refused implies at - now <= 3200`; `refused and not asked and now >= at implies` that `tick` asks.
- Runs: `backoffTest` (the times of 8.1), `extraDemandTest` (a refusal before the deadline moves nothing), `goodClearsTest`, `asksOnceTest`, `waitAsksAgainTest` (an asked retry that waits is asked again 100 ms later, with the same `strikes`).
- `odin/draw_gate/replay` replays the traces against the real procedures. Follow `odin/viewer_blocks/replay`. Register the replay in `raven.json` under `replays` and the model in `scripts/formal_parts.json` with `replay`, `runs` and `min_runs: 5`.

**The strip lifecycle needs no new model.** `window.qnt` has `cancelAct(i, false)`, the retrying cancel, and `Window.lean` proves `retry_preserves` and `busy_wake` for it. This design only uses that transition where the failing one was used. Its code must not change.

**Lean: none.** The arithmetic is one shift with six inputs and one saturating addition. The test covers all of them.

## 8. Acceptance tests

Write tests 1, 2, 5 and 7 first and run them on the base. Keep the failing logs in the notes directory. Tests that need new API cannot compile there: say so, and show them failing through the controls instead.

### 8.1 New tests

All are offscreen or hidden. None activates or orders a window.

| # | Test | Expectation and where it comes from |
|---|---|---|
| 1 | `main.leaving_rich_with_a_movie` (consumer, 2x) | One movie, focus Diagram, then Code, 8 ms steps. No turn is refused and the refusal count is 0. The test first requires that some frame had a visible Rich width between 0 and 2, otherwise it proves nothing. The base fails at a width of 0.6991 |
| 2 | `main.leaving_rich_with_everything` (consumer, 1x) | Same with two movies, picture and drawing, played and paused |
| 3 | `main.sliver_needs_no_ticket` (consumer) | Visible widths 0.5, 1.5 and 2 record no Rich operation, 3 records one: the inset is 2, so max(0, w - 2) is positive only for the last |
| 4 | `draw_gate.permanent_refusal_is_paced` | Refused at 0, ticks every 20 ms, each ask answered by a refusal. Attempts at 0, 100, 300, 700, 1500, 3100, 6300, 9500: partial sums of 100, 200, 400, 800, 1600, 3200, 3200. So 8 attempts in 10 s, not 500. Also `max(u64) - 1` saturates. `postpone` at 350 after the ask of 300: next ask at 450, `strikes` unchanged; without an ask it changes nothing |
| 5 | `emaki_strip_window.refused_pane_leaves_the_others` | The middle of three panes appends two rectangles, a text and a custom operation, then refuses. Result `.Go`, not failed, no close. The lists equal those of a run where the pane only paints the reason. The operation retired once, pins balanced. In its callback the pane also calls `host_close_pane` for itself: `.Busy`, and the pane is still there afterwards |
| 6 | `emaki_strip_window.encode_refusal_shows_the_reason` | A custom operation refuses in `encode`. First attempt: slot free, damage kept. Next attempt before the deadline: draw callback not called. At 100 ms: called again. After it succeeds the gate is clear |
| 7 | `emaki_strip_window.frame_refusal_keeps_running` | An allocation fails while the chrome is composed. `.Defer`, not failed. No display request before 100 ms, one after |
| 8 | `emaki_strip_window.gpu_error_still_ends` | `host_complete(.., false)` fails the host, also while a gate waits (I2) |
| 9 | `main.refused_pane_is_named` (consumer) | Force Rich to refuse. The last refusal holds the Rich pane, stage `Draw` and `layout Invalid`. Readback: Rich shows the reason colour in a free corner, and the other pane's pixels equal those of a frame before |
| 10 | `emaki_workspace_host.activation_once` | All 16 inputs. Expected by hand: `call` only for (done = false, wanted, running, not active) |
| 11 | `rich_editor.refused_frame_keeps_the_window` | A `Host` with chrome, `frames.single` true, a live `window.Window` with a recording backend, real offscreen pass and painter. The chrome's `encode` hook refuses. `host_draw` returns true, the deferral is requested, no close, not failed, slot and painter frame free, `Frames.failed` false. A service tick before the deadline: no display, also after a `settle` that only asks for a redraw. After the deadline: one display, a further tick before the draw none. Then the draw finds every slot occupied: deferred, not failed, no display on the next tick. The slots are freed: still none before the new deadline, one after it. The hook then succeeds: gate clear. All of this also with `frames.single` false. With `unattended`, with a layer or with a session the first refusal fails the host |
| 12 | `rich_editor.viewport_error_outside_draw_keeps_the_window` | Active composition, the allocator fails once, `host_focus(false)`. `configure` reports `.Allocation`. Not failed, no close, the deferral of the window untouched, gate refused, text as before the composition. The next draw succeeds and clears the gate |
| 13 | `emaki_strip_window.rollback_survives_a_removed_pane` | The first of three panes appends an operation, sets its own record to `dying` (the test is in the package, no public call can do it) and refuses. The record goes. The gates of the other two are clear, both are drawn, no reason and no border for the first |

Tests 11 and 12 call the hooks directly. A real run would need `unattended`, which is excluded from the containment, or a shown window. Follow `session_host_draw_busy_deferred` (an armed timer owner, so that no timer starts) and `Owed_Rig` in `completion_test.odin`. Move the deadline by writing `h.gate.at`, never by sleeping.

Test 9 must force the refusal through the public state, for example a metrics mismatch or a refusing `embeds.acquire`. Use no test switch in production code. If the chosen route gives another reason than `layout Invalid`, expect that exact text.

### 8.2 Tests that state the old rule

They change because the rule changes. Each keeps all its checks on slots, pins, tickets and retirement.

| Test | New expectation |
|---|---|
| `host_test.odin:641`, `child_failure_fails_the_attempt_and_releases_the_slot`, renamed `child_failure_is_contained` | `.Go`, not failed, no close |
| `round2_test.odin`, `custom_op_is_retired_on_compose_failure_and_on_abandoned_encode` | `.Go`. The earlier pane's operation is not retired until the frame ends. Add a refusing chrome case for its old purpose |
| `round2_test.odin`, `frame_events_request_no_damage_and_failed_attempts_request_no_animation` | use a frame refusal: `.Defer`, no display request |
| `round2_test.odin`, `permanent_compose_failure_cancels_the_wheel_wake`, renamed `gpu_error_cancels_the_wheel_wake` | same checks, caused by a GPU error. A refusal must keep the wake |
| `title_busy_test.odin`, `strip_title_busy_rollback`, 64 byte case | not failed, no close, no pin left, a retry only after the deadline |
| `title_busy_test.odin`, `cold_composition_failure_sweep` | `.Go` or `.Defer` for every fault. Not failed. Without the fault, an attempt after the deadline is `.Go` |
| `consumer/pressure_test.odin:99-109` | not failed, not closed, `render_fault` unchanged, refusal `no ticket`. The other pane's ticket retires when its frame completes |

`gpu_error_completion_retires_and_fails_the_host` stays unchanged.

### 8.3 Mutation controls

`tests/hand_run/check.py RUN_DIR SUITE_DIR`, built like `tests/workspace_panes/check.py`: table, `fault_controls.wanted("test:rich-editor", ...)`, private copy, build must succeed, the named test must fail with its own message. An ordinary run only checks the anchors.

| Control | Change | Must fail |
|---|---|---|
| `sliver-reaches-the-editor` | `rich_draw` tests `b.body_clip` again | 1 |
| `refusal-ends-the-program` | a pane refusal calls `host_fail` | 5 |
| `rollback-keeps-the-operation` | customs after the mark are not retired | 5 |
| `retry-without-deadline` | `due` ignores `at` | 4 |
| `gpu-error-is-contained` | `host_complete` skips `host_fail` | 8 |
| `chrome-window-still-ends` | `contained` also requires `!h.frames.single` | 11 |
| `stale-record-after-rollback` | step 5 of 4.3 keeps the old pointer | 13 |
| `asked-retry-repeats` | `display_due` tests `!gate.ready` in place of `refused` | 11, with `frames.single` false |
| `waiting-retry-is-lost` | `defer_wait` does not call `postpone` | 11 |

`refusal-ends-the-program` and `gpu-error-is-contained` guard both directions: too strict and too tolerant.

### 8.4 The task `test:rich-editor`

The task exists (`mise.toml:1206`) and `[tasks.test]` already depends on it (`:406`). Its `depends`, `env`, `shell` and six `run` entries stay as they are. Append this seventh entry:

```toml
  '''
set -eu
d="$RAVEN_RUN_DIR"
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" odin/draw_gate --forbid vendor/gekko --forbid odin/strip_window --forbid odin/rich_editor --forbid-tests-under odin
python3 -B "$deps" odin/strip_window --require odin/draw_gate --forbid odin/workspace_host --forbid vendor/gekko/gputest --forbid-tests-under odin
python -B scripts/formal_part.py odin/draw_gate/gate.qnt
suite() {
  count=$1; name=$2; package=$3; tests=$4; mode=$5
  odin build "$package" -build-mode:test -collection:emaki=odin -vet -o:$mode -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/$name-$mode"
  "$d/$name-$mode" -tests:"$tests" >"$d/$name-$mode.log" 2>&1 || { cat "$d/$name-$mode.log"; exit 1; }
  cat "$d/$name-$mode.log"; grep -Eq "Finished $count tests? in" "$d/$name-$mode.log"
}
s=emaki_strip_window
strip=$s.rollback_survives_a_removed_pane,$s.refused_pane_leaves_the_others,$s.encode_refusal_shows_the_reason,$s.frame_refusal_keeps_running,$s.gpu_error_still_ends
stage=main.leaving_rich_with_a_movie,main.leaving_rich_with_everything,main.sliver_needs_no_ticket,main.refused_pane_is_named
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
  suite 1 gate odin/draw_gate emaki_draw_gate.permanent_refusal_is_paced $mode
  suite 5 strip odin/strip_window "$strip" $mode
  suite 1 activation odin/workspace_host emaki_workspace_host.activation_once $mode
  suite 4 hand-run odin/workspace_host/consumer "$stage" $mode
done
python3 -B tests/hand_run/check.py "$d/hand-run-check" "$d"
''',
```

Tests 11 and 12 run in the existing `odin test odin/rich_editor` line. Replays of `draw_gate` run in `verify:formal`. If `deps.py` reports an existing import that a `--forbid` above names, drop that flag and say so.

## 9. Left open

1. **The other hosts of 1.3.** They wait for the Gekko primitive. `odin/mac`, `diagram_window` and `drawing_window` come first, because they can hold unsaved work.
2. **Kana in `file_window`.** Second hand run: check first that the application is active, click into the text, select the Kana source, type K, A, Space on a **physical** keyboard. Then repeat with the test tool in `file_window` and in TextEdit. Latin letters in TextEdit too mean that the tool is the cause. Defect 3 may play a part, because an inactive application has no active input context. This is a guess.
3. **Activation.** Hand run: start `emaki` from a shell, once with the shell in front and once with another application in front. If macOS refuses, that is the limit, and `open -n` remains the way to start in front, as the hand run showed.
4. **Clicks during a refused frame** wait up to 3.2 s, unless an edit or resize comes first.
5. **Layer, reading and finite windows** of `odin/rich_editor` still end after a refused frame. Their single stale retry, parking and proofs of a finished session rest on failing closed. They need their own design. Whether a layer window (`odin/pdf_bridge`) can hold unsaved text was not checked.
6. **Checks E4 and E6 of the hand run** (panning, pinch, VoiceOver speech) are not part of this slice.

## 10. Gekko gaps

**1. A refused frame that does not end the window.**

```odin
// Inside the draw hook, also after encoding. Abandons the frame, keeps the damage and the last
// presented drawable, records the reason and requests a display after the delay.
refuse_frame :: proc(w: ^Window, reason: string, retry_after: f64) -> bool
```

`Result` should carry the count and the last reason. `Draw_Rejected` should carry a reason too: today its text is always "draw hook rejected the frame". With this, `odin/draw_gate` can move to Gekko, and each open host needs one line per refusal.

**2. Deferral after encoding.** The comment of `defer_frame` (`vendor/gekko/window/appkit.odin:107`) forbids it. The code accepts it: `window_frame_cycle` abandons the uncommitted buffer exactly as for a rejected frame. `workspace_draw` (`native.odin:133`) and `rich_editor` (`movies_abandon`) already depend on that. This design does too. Gekko should state and test it.

**3. Activation after launch.** `ak_front` calls `activate` before `[NSApp run]`. Needed: with `Config.activate`, activate once after launching has finished, with the call that works for a program started from a shell. Then `odin/workspace_host/activate.odin` goes away.

**Duplicated between Emaki and Bukko.** Not checked: the Bukko sources are not in this checkout. Inside Emaki, the two-slot lifecycle exists in `strip_window`, `diagram_window`, `drawing_window` and `rich_editor`, and is a candidate for Gekko.

## 11. Implementation instructions

Run `odin check` on the changed package after each step, and the prebuild type check after each edit.

1. Copy `repro_test.odin.txt` to `odin/workspace_host/consumer/hand_run_test.odin`. Reduce it to tests 1 and 2: no environment variables, clips in the test's own temporary directory, no sleeps beyond what `video_turn` needs, and free the picture buffers. The original leaks two. Run both on the base and keep the failing log.
2. Add `rich_clip` and its three uses (4.1). Tests 1 and 2 pass. Add test 3.
3. Write `gate.qnt` with its runs. Simulate, then check it.
4. Write `odin/draw_gate`, test 4 and the replay. Register both files. Run `bin/raven verify odin/draw_gate`.
5. Write strip tests 5, 7 and 8 against the present API where they compile. Run them on the base code: 5 and 7 fail, 8 passes. Keep the log.
6. In `strip_window`: extract the retire loop of `slot_retire` into one procedure over a start index. Change nothing else and run the package tests.
7. Add `Refusal`, `host_note`, the fields and `Env.refused`. Then containment while composing (4.3) with the second lookup, and test 13.
8. Change `host_encode_list`, `host_encode_failed`, `native_encode_attempt`, `native_draw` and `host_end_attempt`. Look the culprit up only after the slot is retired. Add test 6.
9. Change `host_tick`, `host_needs_service`, `host_encoded` and `host_metrics_apply`. Fix all callers that the compiler names.
10. Adapt the strip tests of 8.2. Do not touch `lifecycle.odin`, `window.qnt` or `Window.lean`.
11. Workspace: notes on every refusing return of the draw path, `rich_configure`, `pin_for_draw`, `frame_end`, `workspace_strip_frame`, the printed lines and the smoke verdict (4.4). Add test 9 and adapt the workspace tests of 8.2.
12. Search `odin/workspace_host` for `fail(` reachable from `pane_draw`. Each one must be an ownership error of I2 or become a note. List them in the implementation report.
13. Add `activate.odin` and test 10. Call it only from `service_tick`.
14. Rich editor window (4.5): `contained`, the two refusal procedures, `resample` and `settle`, `host_draw` with `defer_wait`, then `display_due` with all five callers. Tests 11 and 12.
15. Add `tests/hand_run/check.py` and the `mise.toml` entry. Run the task once with `ODIN_CHECK_CONTROLS=1`: all nine controls must be caught.
16. Safety: every new borrow gets a `// lifetime:` comment. No allocation on the refusal path. Run the safety check against the base commit.
17. Run the gate's tasks: `test:workspace-host`, `verify:rich-blocks`, `verify:workspace-panes`, `verify:packages`, `verify:safety`, then `test:rich-editor`. Also `verify:strip-window` and the tests of the other changed callers: `tests/editable_lasso/workspace`, `tests/code_pane/bench`. For the other users of the rich editor window: `verify:source-editor`, `verify:reading-session`, `test:pdf-window`.
18. Report what did not run. The complete `mise run test` is left for the merge.

The containment of 4.3 to 4.5 and the activation of 4.6 were not prototyped. Only 4.1 was tried.

## 12. Review of 2026-12-31

| Finding | Verdict | Change |
|---|---|---|
| 1, P0: the predicate `!h.frames.single` excludes `examples/rich_editor`, one branch of `service_body` was missed, `resample` cannot defer | Correct in all three points | 4.5 rewritten. `h.layer.open == nil` in place of the proposed `!h.offscreen`, for the reason given there. Tests 11 and 12, one control |
| 2, P1: `rec` is used after a rollback that can remove records | Correct for the text of the design. Not reachable in the present code, see 4.3 | Second lookup in 4.3, also for the culprit of an encoding refusal. Test 13, one control |
| Round 2, P1: `display_due` tests `!gate.ready`, so the `else` branch of `service_body` asks on every tick after the deadline | Correct: that branch has no `queued` test, and `display_wake` returns true while `dirty` and nothing is occupied | `display_due` tests `h.gate.refused`. Test 11, one control |
| Round 2, the proposed correction alone | Not sufficient. A requested retry can defer without success or refusal, for example on a full `frames_reserve`. `asked` would stay set and every wake except an edit or resize would be suppressed, against I5 | `gate.postpone` and `defer_wait` (4.2, 4.5). Model run, tests 4 and 11, one control |

Found during the revision and corrected with it: a second `.Stale` latches `Frames.failed`; `.Busy` with nothing in flight had no next try; a redraw request went around the deadline; `odin/source_editor` uses the same host and was missing in 1.3.
