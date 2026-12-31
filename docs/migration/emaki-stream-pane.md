# Stream pane and Document Lasso

Design for slice `emaki-stream-pane`. It rests on source inspection of commit 301bd5cf and of the Rust reference 6937479. Only the dependency commands of section 10 were run while writing it. The two composer commands pass on the current tree. The workspace command passes without its two composer requirements, which this slice adds. No proof, build or test was run. Line numbers refer to 301bd5cf.

The slice closes two gaps in `odin/workspace_host`:

1. The ported composer becomes a **Stream pane** in the workspace and in its shipped consumer.
2. The read-only **Document pane** gets the Lasso button that Code and Rich already have.

## 1. Verified gap

### Stream

| Fact | Evidence |
| --- | --- |
| Rust mounts `StreamComposer` with `ComposerKind::Code`, title `Stream`, `PaneKind::Custom`, half width, as the last pane | `git show 6937479:crates/emaki-gpui/src/app.rs` 303–305, 498–520 |
| Rust starts a stream on submit, waits 300 ms, appends `Echo: {text}` and finishes | same file 499–510 |
| The workspace has no Stream kind. `Kind` ends at `Scans` and `init` rejects anything after it | `odin/workspace_host/workspace.odin:50`, `:273` |
| There is no room for a ninth pane. `MAX_PANES` is 8 and the duplicate check uses `bit_set[Kind; u8]`, which eight kinds already fill | `workspace.odin:25`, `:268` |
| The composer adapter only works as the owner of a whole window. `attach` takes the responder, `install_text_client` replaces the selectors that the workspace also replaces, and `draw_frame` opens its own clearing pass | `odin/composer/native/adapter.odin:47`, `:91`, `render.odin:544` |

Update: text selectors are no longer replaced. Gekko implements them and each pane sets a route. See [emaki-adopt-text-input](emaki-adopt-text-input.md).
| Panes start at window origin 0,0 | `render.odin:161`, `layout.odin` `equal_panes` |
| Selectors, text ownership and retirement know Code and Rich only | `odin/workspace_host/text_client.odin:35`, `:64`, `:69`, `text_selectors.odin:127`, `pane.odin:472`, `workspace.odin:348` |
| No timed work exists for an interactive consumer. `schedule.consumer` is set only for a driver tick | `native.odin:401`, `schedule.odin:106`, `:188` |
| The design already lists Stream as open | `odin/workspace_host/design.md:17`, `ODIN-PARITY.md:95`, `:179` |

Three smaller facts matter once the composer is embedded:

- **Row heights disagree.** `paint_code_text` (`render.odin:354`) steps by the engine row height, 20 points by default. `draft_caret_rect` and `draft_hit_test` (`draft_geometry.odin:15`, `:46`) step by the shaped line height of the font. The two agree only if the 14 point font happens to be 20 points tall. I did not measure the difference. Embedded geometry must use one height.
- **The input does not follow its caret.** `editor_scroll_y` changes only on a wheel event or a clamp.
- **History does not follow new text.** `history_scroll` and `history_refresh` keep an anchor (`history_layout.odin:121`), so a reply that lands below the fold stays hidden.

### Document Lasso

| Fact | Evidence |
| --- | --- |
| Rust puts the toggle on Document and Rich | `app.rs` 53–89, 271–272 |
| The Odin button is offered for Code and Rich only | `lasso_control.odin:42` |
| `document_host` already has stroke, retry, overlay and publication calls | `odin/document_host/lasso.odin`, `host.odin:1244`, `publication.odin:468` |
| The native surface already retains a pick and copies it on Command-C | `odin/document_host/native/surface.odin:25`, `:474` |
| The workspace bypasses that. `document_key` calls `doc_host.dispatch`, and `document_config` has no copy sink, so Command-C in the Document pane always ends in `Copy_Failed` | `odin/workspace_host/document.odin:68`, `:201` |

The brief is correct on both gaps. The missing Document copy sink and the row height mismatch are additional findings.

## 2. User journey

1. Start the interactive workspace. **Stream** is the last pane. Command-8 focuses it when Reader and Catalog are open, and Command-9 when Scans is open too.
2. The body is split in half: history above, input below.
3. Type text. Compose Japanese. The mark is underlined and the candidate window sits at the caret. Return during composition belongs to the input method. Return otherwise adds a line.
4. Press Command-Return. The input empties and the text appears in the history.
5. After about 300 ms the reply appears and finishes. The history shows it without a manual scroll if it was at the bottom.
6. Scroll up to read. New text no longer moves the view. Scrolling back to the bottom resumes following.
7. Type a new draft while a reply streams. Move to another pane and back. The draft, its selection and its undo history are unchanged.
8. Close the pane or the window during the delay. Nothing leaks and no callback arrives later.
9. In Document, press **Lasso** and draw around text. The hit text is shaded during the stroke. On release the pane shows `Lasso: …` and keeps the hit text marked. Command-C copies it. Escape drops it. Pressing Lasso again restores ordinary selection.

## 3. Invariants

**S1 One owner.** The host owns the window, view, selectors, renderer, glyph cache and frame. The embedded adapter never calls the window, takes the responder or opens an encoder.

**S2 Geometry.** For body (x, y, w, h) with positive finite size, history is (x, y, w, h/2) and input is (x, y + h/2, w, h/2). Text insets are 6 points. Paint, caret, hit test and scroll limit use the same row height. All paint is clipped to the body and the strip clip.

**S3 Submission.** A nonempty, unmarked, focused draft produces exactly one user entry, then an empty draft, then exactly one `stream_submitted` call. An empty or marked draft produces neither.

**S4 Reentry.** `stream_submitted` runs after the adapter has left its busy section, so it may call `stream_start`, `stream_append` and `stream_finish`. It may call nothing else on the host.

**S5 Late work.** After pane removal, close, failure or destroy, no stream callback runs and every stream call returns an error without mutation. An append or finish for an unknown or finished id returns `applied = false`.

**S6 Draft.** Streaming and scrolling leave the draft alone. Key-window loss holds a live mark. A pane transfer or detachment commits the composition as one undo step.

**S7 Follow.** While `follow` is set, the history offset equals its limit after every layout or refresh. `follow` starts true, a submission sets it, and a wheel sets it exactly when the new offset is at the limit. Otherwise the existing anchor rule applies.

**S8 Demand.** The service timer runs for a Stream pane only while its `servicing` flag is set.

**D1 One route.** The Document button drives `document_host`. `attach_lasso` keeps refusing Document with `.Invalid`, because `tests/editable_lasso/workspace/workspace_test.odin:351` requires it.

**D2 One end.** A stroke ends in exactly one of emitted, cancelled or timed out. Only a prepared frame spends a tick, and at most two are spent (`odin/lasso/controller.odin:46`).

**D3 One pick.** The pick lives in `Surface.picked`. A new stroke, Escape, Select All, an ordinary selection, toggle off, reload and teardown release it. Blur keeps it.

**D4 Clipboard.** Only Command-C writes. The board is always `workspace_clipboard(b)`, resolved at copy time, so silent runs never touch the shared board.

## 4. Package boundaries

```
composer (portable)          + controller_code_engine
composer/native              + embedded.odin: geometry, paint through a sink, edits. No window calls.
workspace_host               + stream_pane.odin, lasso_document.odin
workspace_host/consumer      + stream.odin: the Echo reply
```

- `workspace_host` imports `composer` and `composer/native`. Neither imports `workspace_host`.
- `composer/native` does not import `strip_window`. The host passes a small paint sink.
- The windowed adapter, its hooks and the composer journey keep their behaviour. New branches depend on `Adapter.embedded`, which defaults to false.

**Drawing uses the strip canvas and has no custom GPU operation.** `canvas_text` copies the bytes into the glyph cache and pins the sprite for the frame slot. `canvas_fill` records a quad. The pane therefore owns no sprite, takes no ticket and owes no lease. Closing with a frame in flight needs no new rule. `code_draw` works the same way.

## 5. Public API

### `odin/composer/controller.odin`

```odin
// The live Code draft engine, or nil when the controller is not ready, is Rich,
// is unfocused or has a mark. The pointer expires at the next submit.
controller_code_engine :: proc(c: ^Controller) -> ^editor.Engine
```

### `odin/composer/native/embedded.odin`

New `Adapter` fields: `embedded: bool`, `origin_x, origin_y: f64`, `follow: bool`.

```odin
// Coordinates are window points with y down. Bytes are borrowed for the call.
Paint_Sink :: struct {
 user: rawptr,
 scale: f64, // pixels per point, positive
 fill: proc(user: rawptr, rect, clip: gm.Rect, rgba: [4]f32) -> bool,
 text: proc(user: rawptr, value: string, x, top, height, size: f64, clip: gm.Rect, rgba: [4]f32) -> bool,
}

Edit_Outcome :: enum u8 {Refused, Applied, Failed} // Failed is allocation or overflow

embedded_open      :: proc(a: ^Adapter, c: ^composer.Controller, on_submitted: proc(user: rawptr, event: composer.Submitted), user: rawptr, allocator := context.allocator) -> bool
embedded_close     :: proc(a: ^Adapter) -> bool // false while busy, pinned or bound to a view
embedded_layout    :: proc(a: ^Adapter, x, y, w, h: f64) -> bool // false for an empty body
embedded_set_focus :: proc(a: ^Adapter, focused: bool) -> bool // loss commits the mark
embedded_prepare   :: proc(a: ^Adapter) -> bool // refresh rows, apply S7
embedded_paint     :: proc(a: ^Adapter, sink: Paint_Sink) -> bool
embedded_scroll    :: proc(a: ^Adapter, x, y, dy: f64) -> (changed, hit: bool)
embedded_input_hit :: proc(a: ^Adapter, x, y: f64) -> bool
embedded_place     :: proc(a: ^Adapter, x, y: f64, extend: bool) -> bool // caret or selection head
embedded_reveal    :: proc(a: ^Adapter) // scroll the input to the caret
embedded_insert    :: proc(a: ^Adapter, value: string, r: ime.Range) -> Edit_Outcome
embedded_mark      :: proc(a: ^Adapter, value: string, selected, r: ime.Range) -> Edit_Outcome
embedded_unmark    :: proc(a: ^Adapter) -> Edit_Outcome
embedded_cancel    :: proc(a: ^Adapter) -> bool
embedded_selected  :: proc(a: ^Adapter) -> ime.Range
embedded_marked    :: proc(a: ^Adapter) -> ime.Range // ime.MISSING without a mark
embedded_substring :: proc(a: ^Adapter, r: ime.Range) -> (string, bool) // borrowed
```

`submit`, `start_stream`, `append_by_id`, `finish_by_id`, `draft_caret_rect` and `draft_hit_test` are reused.

### `odin/workspace_host`

`Kind` gains `Stream` after `Scans`. `MAX_PANES` becomes 9. A Stream pane reads no seed field.

```odin
// Observer additions
// One committed submission. text is borrowed until the callback returns. Only
// stream_start, stream_append and stream_finish may be called from here.
stream_submitted: proc(user: rawptr, index: int, key: u64, id: u64, text: string),
// Timed work after a submission or stream_start. Runs on the UI thread at the
// service cadence until it returns false. now is in milliseconds. The same three
// calls are allowed.
stream_service: proc(user: rawptr, key: u64, now: u64) -> bool,

// stream_pane.odin. Main thread only.
stream_start  :: proc(ws: ^Workspace, key: u64) -> (id: u64, err: Error)
stream_append :: proc(ws: ^Workspace, key, id: u64, chunk: string) -> (applied: bool, err: Error)
stream_finish :: proc(ws: ^Workspace, key, id: u64) -> (applied: bool, err: Error)
```

Admission, in this order:

| State | Error |
| --- | --- |
| nil or destroyed workspace | `.Invalid` |
| workspace closed or failed | `.Stale` |
| unknown key, or pane already destroyed | `.No_Pane` |
| not a Stream pane | `.Invalid` |
| pane dead, retiring or destroyed | `.Stale` |
| `ws.frame.valid`, or adapter busy | `.Busy` |
| chunk is not UTF-8 | `.Invalid` |
| out of memory | `.Allocation`, nothing changed, workspace not failed, caller may retry |

The calls work before `attach`. Damage is requested only when `ws.app` is set. `stream_start` sets `servicing` if a `stream_service` observer exists.

### Consumer

```odin
// inputs.odin. Appends the interactive panes after the base panes.
interactive_specs :: proc(storage: []host.Pane_Spec, count: int) -> []host.Pane_Spec

// stream.odin
ECHO_DELAY_MS :: u64(300)
Echo :: struct {ws: ^host.Workspace, jobs: [dynamic]Echo_Job, allocator: runtime.Allocator}
echo_init      :: proc(e: ^Echo, ws: ^host.Workspace, allocator := context.allocator)
echo_destroy   :: proc(e: ^Echo) // frees jobs that never ran
echo_submitted :: proc(user: rawptr, index: int, key, id: u64, text: string)
echo_service   :: proc(user: rawptr, key: u64, now: u64) -> bool
```

`echo_submitted` starts the stream and clones the text into a job. The first service call sets `due = now + 300`. When due, one service call appends `Echo: ` and the next appends the text, finishes the stream and frees the job. `echo_service` returns true while jobs remain. If cloning fails, finish the stream at once and drop the job.

## 6. Behaviour

### Embedded adapter

- `embedded_open` requires Code mode. It sets the font size to 14, `follow = true` and `dirty_all = true`, initialises the ime session with `user = a`, the history layout, `render.scene_ui` and `render.code`. It creates no GPU object. Every failure undoes earlier steps and leaves `a^ = {}`.
- `native_focused` returns `controller_focused` when embedded. The host decides native focus.
- `repaint` already tolerates a nil window. The host requests damage from each result.
- `sync_panes` adds the origin to both panes. `route_pick` subtracts it from the point.
- **Row height.** When embedded, `draft_caret_rect` and `draft_hit_test` use `heightmap.text_height(…, 0)` for both the step and the caret height. Input content height is that height times the number of hard lines in the preview, counted with the same line breaks as `paint_code_text`.
- **Paint order.** Backgrounds, history rows, selection, input text, mark underline, caret. The shared edge is snapped to `floor((y + h/2) * scale) / scale` for backgrounds only.
- Selection comes from `build_code_decorations`, called with a quad list that is forwarded to `fill`. Its caret quad is included. For a marked preview, that procedure already returns the preedit caret.
- The mark underline is 1.5 points tall at the row bottom, from `caret_at` of both ends within each hard line.
- **Long lines.** The glyph cache rejects a bitmap wider than 16384 pixels, and a rejected text fails the whole canvas. If a shaped line is wider than 8192 pixels, cut it at a scalar boundary near `n * 8192 / width`, reshape and repeat until it fits. Each step must shorten the text. History rows and input rows use the same helper.
- **Edits.** Move the conversion-free parts of `native_insert` and `native_mark` into `embedded_insert` and `embedded_mark`, and make the native procedures call them. This keeps one implementation. Explicit marked replacements address the preview's UTF-16 ranges. They keep the rest of the preview until commit or cancel. Gekko reports the ends caused by the host. See [the Gekko input migration](emaki-gekko-input.md).
- `embedded_reveal` runs after each applied edit, mark or caret command. It clamps the input offset so that the caret row is inside the inset viewport.

### Host pane

`Pane_Box` gains a heap pointer, so other kinds do not grow and the controller address is stable:

```odin
Stream_Box :: struct {
	controller: composer.Controller,
	adapter:    cn.Adapter,
	event:      composer.Submitted,
	has_event, servicing, drag: bool,
	open:       bool, // adapter opened
}
stream: ^Stream_Box,
```

- **Init.** Allocate, `controller_init`, `embedded_open`. On error the ordinary `box_destroy_local` path releases exactly what was made.
- **Layout and draw.** `embedded_layout(body)`, `embedded_prepare`, then paint with `c.clip` intersected with `body_clip` and restored on return. An empty body or clip returns `.Ok`.
- **Pointer.** Down commits the mark before routing. Down in the input then places the caret, or extends with Shift, and acquires capture. Move extends. Up releases. Down in the history is handled without capture. `pane_cancel_local` clears `drag`.
- **Wheel.** `embedded_scroll` with the already scaled `dy`. The half under the pointer scrolls.
- **Keys**, in order:
  1. With a mark, Escape cancels and every other key is handled without effect. Native keys never get here, because `client_key` hands them to AppKit while composing.
  2. Command with key code 36 or 76 submits.
  3. Other Command chords use `code_input.map_keystroke` and `apply_command_with_clipboard` with `workspace_clipboard(b)`. Only Command and Command-Shift-Z are accepted. `.Format` is refused.
  4. Control without Option uses the readline map, as in `code_readline`.
  5. `code_named_key` covers arrows, Home, End, Backspace, Delete, Tab and Return.
  6. Anything else returns `{}` so that AppKit or the text event can insert it.
- **Text event.** `embedded_insert(value, ime.MISSING)`.
- **Submit.** The adapter callback stores the event. After `submit` returns, the host takes the event, sets `follow`, sets `servicing` when a service observer exists, requests damage, then calls `stream_submitted`. If the submission failed for memory the draft is intact and the host calls `fail(ws, .Allocation)`.
- **Focus.** `pane_focus` calls `embedded_set_focus`. On loss it also calls `request_text_detach`. So does the offscreen branch of `pane_visibility`.

### Text client

- `pane_composing`: `controller_marked`.
- `text_pinned`: adapter busy, or session `pins` or `busy` nonzero. Branch on kind before touching `b.bridge`.
- `text_current`: stream open, controller focused, nonempty `body_clip`.
- `service_text_client`: attach `&adapter.session` like Rich but without a bridge. Detach commits the mark first. Share the detach body of `rich_detach_session` by passing the session.
- `client_owner`: bound session is the adapter session, and it is neither busy nor pinned by a conversion.
- `client_edit`: a `.Stream` branch, `stream_client_edit`. Conversion raises `session.busy` and lowers it afterwards. Then recheck owner, `ime_pending_detach`, `text_current` and the bound session before applying, exactly as the Rich branch does. `Failed` calls `fail(ws, .Component)`.
- Command selectors: `cancelOperation:` cancels. Without a mark, `insertNewline:` and `insertTab:` insert. Everything else goes to the next responder.
- Queries: selected, marked, has-mark and substring come from the adapter. The first rectangle is `draft_caret_rect` intersected with the input pane and `body_clip`, then `re.window_to_screen`. An empty intersection returns a zero rectangle and `ime.MISSING`. Character index is `text_local`, `embedded_input_hit`, then `draft_hit_test`.
- `client_key`: add Stream to the rule that a stale binding never falls back to direct typing, when `session_attached` is set.

### Retirement

`bridge_gone` starts false for Stream. `service_retirement` calls `stream_retire`: return false while pinned, clear `servicing`, commit the mark, detach, `embedded_close`, `controller_destroy`. `box_destroy_local` runs the same steps for an unregistered pane and frees `Stream_Box`. `session_clear` also requires that no Stream session is attached. An unfinished stream needs no special step because its entry belongs to the controller.

### Service

`service_needed` returns true when a live Stream pane is `servicing`. `schedule_dispatch` calls `stream_service_panes(ws, now)` after `service_text_client` and before the display retry. For each such pane it calls the observer once and stores the returned value, then stops if `schedule_live` is false.

### Document Lasso

`b.lasso.on` and `b.lasso.pressed` are reused with `b.lasso.up` always false, so the editable paths stay inert for Document. New `Pane_Box` field: `doc_lasso_done: bool`.

- **Offer.** `lasso_offered` includes `.Document` with `doc_ready`. `attach_lasso` tests the kind itself. The button colour uses `b.lasso.on` alone for Document.
- **Toggle.** Turning off cancels the stroke, destroys the pick and clears `doc_lasso_done`.
- **Down**, after page buttons have had their turn: cancel any pending stroke, run `document_prepare`, then `Focus(true)`, `set_selection16({}, false)`, destroy the pick, `lasso_start`. On success set `doc_drag` and acquire. Setting `doc_drag` also makes `reload_document` report busy.
- **Point.** `lasso.local_point_from_window(window.x, window.y, body.x + DOC_PAD, body.y)`. An invalid point cancels and releases.
- **Up.** `lasso_release`, clear `doc_drag`, release capture, take the event.
- **Event.** `Emitted` moves into `doc_surface.picked` with `selection_take` and sets `doc_lasso_done`. `Cancelled` changes nothing else. Always destroy what is left of the event.
- **Settle.** After `custom_submit` returns `.Ok` in `document_draw`, a pending stroke gets `lasso_retry` with tick false, then tick true, using the current lifetime and token. If it is still pending, request one more frame.
- **Cancel.** `document_lasso_cancel` sends Escape to the host only when the phase is not idle. Call it from `pane_cancel_local`, from `pane_focus` on loss, and from the toggle.
- **Paint.** After the content, clip to body ∩ content inset ∩ `body_clip`. With an open polygon shade targets with `overlay_hit`. Otherwise, shade targets with `selection_marks`. Use `LASSO_HIT`, `LASSO_STROKE` and the dot rules of `lasso_paint`. Extract the segment loop of `lasso_paint` into a shared helper.
- **Keys.** Escape first cancels a live stroke. All other key input goes through `native_doc.surface_key`. Clear `doc_lasso_done` when the pick was released.
- **Copy.** `document_config` sets `sink = {b, document_clip_write}`. A `document_surface_setup(b, surface)` helper sets fit, `line_foreground` and `lasso_copy` for both `document_init` and `document_replace`. The write returns false when the board has no write operation. A failed copy keeps the pick. Ordinary Command-C starts to work as a consequence.
- **Reload.** The replaced pair takes its pick with it. Clear `doc_lasso_done`. The toggle stays on.
- **Feedback.** Split `lasso_feedback` so that text and media count are arguments. Document passes the pick when `doc_lasso_done`.

## 7. Failure paths

| Failure | Result |
| --- | --- |
| Allocation in pane init | `init` returns an error and releases everything |
| Allocation in an edit or mark | Draft unchanged, workspace fails and closes in order, as Code does |
| Allocation in history refresh | Draw fails, dirty ids are kept |
| Allocation in `stream_append` | `.Allocation`, no failure, no partial text |
| Close during AppKit interpretation | Session is pinned, retirement retries after unwind |
| Close with a stream or frame in flight | Entry freed with the controller, sprites retired by the strip |
| Callback starts a stream and never finishes it | Entry stays live, no timer once the service returns false |
| Submission while `stream_submitted` is on the stack | Not allowed by contract. The strip is busy, so key input is refused |
| Lasso out of memory | Stroke cancelled, `fail(ws, .Allocation)` |
| Clipboard refuses | `Copy_Failed`, pick kept |

## 8. Proofs and models

- **Lean, `odin/composer/Composer.lean`.** Add the S7 function over integers and prove: the result lies between 0 and the limit, a following view equals the limit, and a view that does not follow and stays within the limit is unchanged by growth. Existing `paneAt` and `rows_partition` cover the split.
- **Quint: no new model.** Ids, late chunks and submit retry are covered by `odin/composer/composer.qnt`. Retirement with a text session is covered by `workspace.qnt` through `bridgeGone`, whose replay takes the initial value as input. The stroke lifetime is covered by `odin/lasso/session.qnt`. The only new state is one demand flag. Its few transitions are tested directly.

If implementation adds a second flag or a queue to the host, that decision must be revisited.

## 9. Acceptance tests

Expected values below are literals or are measured by the test with Gekko text, never read from the procedure under test. All tests use the tracking allocator.

### `odin/composer/native/embedded_test.odin` (5)

1. `embedded_panes_follow_body_origin`. Body (100, 50, 300, 201). History is (100, 50, 300, 100.5), input starts at y 150.5, the first caret is at (106, 156.5). Point (110, 150.4) scrolls history, (110, 150.6) scrolls input, (99, 60) hits nothing. At scale 1 the recorded background edge is 150, at scale 2 it is 150.5.
2. `embedded_rows_share_one_height`. Draft `a\nb`. The caret at UTF-16 offset 2 is at y 176.5 with height 20. A hit at y 175 is on the first line and at y 178 on the second. The recorded top of `b` is 176.5.
3. `embedded_follow_and_anchor`. Append 40 rows with a measured row height r. Offset is 40r − 100.5. Scroll up 50, append one row, offset unchanged. Scroll to the end, append, offset is at the new limit. Insert 30 input lines: input offset is 600 − 88.5 = 511.5.
4. `embedded_preedit_and_submit`. Insert `A😀`. Mark `かな` with its selection at the end. Marked range is (3, 2), draft is still 5 bytes. Submit gives `Deferred`. Insert `仮名`. Draft is 11 bytes. Submit gives id 0 and the exact text, draft is empty. Undo restores the 11 bytes. Pane blur commits a new mark. Key-window loss keeps it live.
5. `embedded_long_line_is_bounded`. A 200,000 byte ASCII line paints. Every recorded text shapes to at most 8192 pixels at scale 2, and is a prefix of the line.

### `odin/workspace_host/stream_pane_test.odin` (3, windowless)

1. `stream_api_admission`. One case per row of the admission table that can be reached without a window. Late append after finish and an unknown id give `applied = false` and unchanged text.
2. `stream_service_arming`. No demand initially. `stream_start` arms it. The observer returns true, true, false. It is called exactly three times and demand is gone. After `closed` is set it is not called.
3. `stream_init_failures_leave_nothing`. Fail each allocation of a one-pane `init` in turn. Every failure returns an error with no outstanding memory. Nine panes are accepted by the kind check, a duplicate Stream is refused.

### `odin/workspace_host/consumer/stream_test.odin` (6)

1. and 2. `stream_journey_at_1x`, `stream_journey_at_2x`. Real strip keys and offscreen frames. Type `hi`. The input area gains ink, the history has none. Command-Return gives entry 0, user, `hi`. The input is blank again and the first history row has ink. Entry 1 is empty at 299 ms after the first service call. It is `Echo: ` at 300 ms, then `Echo: hi` and finished. A draft typed during the delay is unchanged. Pixels outside the body do not change.
3. `stream_pane_close_in_flight`. Submit, then `sw.host_close_pane`. The service observer is not called again. Late `stream_append` gives `.No_Pane` or `.Stale`. Other panes still draw.
4. `stream_window_close_in_flight`. Submit, then `stage_close`. No later call. `echo_destroy` leaves no memory.
5. `stream_is_last_and_keeps_the_rest`. `interactive_specs` appends Stream last. `pane_inputs` still returns five panes. With nine specs, key code 28 focuses the eighth and 25 the ninth. The first seven codes are unchanged.
6. `stream_clipboard_and_undo`. A private board: Select All, Cut, Paste and Undo with exact bytes. Shift-arrow and pointer drag select the same range. Offscreen travel and return keep the draft.

### `odin/workspace_host/consumer/lasso_document_test.odin` (4)

1. and 2. `document_lasso_at_1x`, `document_lasso_at_2x`. Text `Alpha beta.\n\nSecond paragraph.` Press the button, then draw around the second paragraph. The first segment starts at `round(window − body − {10, 0})`, with 10 written as a literal. Stroke and hit pixels differ from idle. The pick is `Second paragraph.` and the feedback is `Lasso: Second paragraph.` Hit pixels remain after release.
3. `document_lasso_cancels`. Escape, blur, offscreen, toggle off, capture loss and release outside the window each leave phase idle and no new pick. A release outside the button does not toggle. A release straight after the press leaves the stroke pending or finished. After one prepared frame it is idle, and `ticks` never exceeds 2.
4. `document_lasso_copy_and_reload`. Command-C writes the exact text once to a private board. A refusing board keeps the pick. An ordinary drag selection copies too. Escape clears the pick. Reload is busy during a stroke. After a reload the pick is gone, the button is still on and a new stroke copies the new text.

### `tests/stream_pane` (native, never shown)

A fixture in the style of `tests/code_ime/main.odin`, with Draw, Stream and Code panes. It drives the installed selectors under `smoke = true` and requires inert observations in all four phases. Modes and scenarios:

- `full`: `utf16_boundaries`, `japanese_composition`, `cancel_routes`, `refusals`, `shortcuts_while_marked`, `return_and_submit`, `callback_starts_stream`, `queries_and_rectangle`, `stream_code_stream`, `blur_during_conversion`, `draft_kept`.
- `close`: starts a stream, leaves it open and closes during interpretation. Expected: zero service calls after close, `stream_append` gives `.Stale` before destroy and `.Invalid` after, `released == 3`, GPU submitted equals finished, and the workspace's tracking allocator is empty.

The caret rectangle is checked against a separately shaped prefix, the body origin, the literal insets 6 and 6, the half height and the row height 20.

### Mutation controls

`tests/stream_pane/check.py` copies `odin`, `vendor/gekko` and `vendor/raven/quint-odin` to the run directory. It first runs each named test on the unmodified copy and requires a pass. It then applies one edit, requires exactly one textual match, and requires that the named test **runs and fails**. A compile error does not count.

| Control | Edit | Must fail |
| --- | --- | --- |
| `origin` | drop `origin_y` in the embedded pane origin | `embedded_panes_follow_body_origin` |
| `follow` | never move a following view to the limit | `embedded_follow_and_anchor` |
| `late-append` | drop the closed check in stream admission | `stream_api_admission` |
| `service-demand` | ignore the value returned by the observer | `stream_service_arming` |
| `document-inset` | drop `DOC_PAD` from the stroke point | `document_lasso_at_1x` |
| `document-copy` | leave `lasso_copy` empty | `document_lasso_copy_and_reload` |

## 10. Mise task

Add `"verify:stream-pane"` to the end of `[tasks.test] depends` (`mise.toml:257`) and add this task after `verify:code-editor`:

```toml
[tasks."verify:stream-pane"]
description = "Verify the workspace Stream pane and the Document lasso toggle with mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
d="$RAVEN_RUN_DIR"
p=odin/workspace_host
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" odin/composer --collection emaki=odin --forbid vendor/gekko --forbid odin/composer/native --forbid odin/workspace_host --forbid-tests-under odin
python3 -B "$deps" odin/composer/native --collection emaki=odin --require odin/composer --forbid odin/strip_window --forbid odin/workspace_host --forbid vendor/gekko/gputest --forbid-tests-under odin
python3 -B "$deps" "$p" --require odin/composer --require odin/composer/native --require odin/document_host/native --forbid vendor/gekko/gputest
.raven/raven lean prove odin/composer/Composer.lean
suite() {
  count=$1; log=$2; shift 2
  if ! "$@" >"$log" 2>&1; then cat "$log"; exit 1; fi
  cat "$log"
  grep -Eq "Finished $count tests? in" "$log"
}
embedded=composer_native.embedded_panes_follow_body_origin,composer_native.embedded_rows_share_one_height,composer_native.embedded_follow_and_anchor,composer_native.embedded_preedit_and_submit,composer_native.embedded_long_line_is_bounded
windowless=emaki_workspace_host.stream_api_admission,emaki_workspace_host.stream_service_arming,emaki_workspace_host.stream_init_failures_leave_nothing
stage=main.stream_journey_at_1x,main.stream_journey_at_2x,main.stream_pane_close_in_flight,main.stream_window_close_in_flight,main.stream_is_last_and_keeps_the_rest,main.stream_clipboard_and_undo,main.document_lasso_at_1x,main.document_lasso_at_2x,main.document_lasso_cancels,main.document_lasso_copy_and_reload
for mode in none speed; do
  set -- -collection:emaki=odin -vet -o:$mode -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
  suite 5 "$d/embedded-$mode.log" odin test odin/composer/native "$@" -define:ODIN_TEST_NAMES=$embedded -out:"$d/embedded-$mode"
  suite 3 "$d/windowless-$mode.log" odin test "$p" "$@" -define:ODIN_TEST_NAMES=$windowless -out:"$d/windowless-$mode"
  suite 10 "$d/stage-$mode.log" odin test "$p/consumer" "$@" -define:ODIN_TEST_NAMES=$stage -out:"$d/stage-$mode"
done
python3 -B tests/stream_pane/check.py "$d/check"
'''
```

`check.py` builds the native fixture in `none` and `speed`, runs both modes through `workspace_silent.run_direct` and `require_inert`, compares the exact scenario lists and runs the six controls.

## 11. Files

| File | Change |
| --- | --- |
| `odin/composer/controller.odin` | `controller_code_engine` |
| `odin/composer/Composer.lean` | follow theorems |
| `odin/composer/native/embedded.odin` | new |
| `odin/composer/native/{adapter,render,routing,draft_geometry}.odin` | fields, origin, embedded focus, row height, shared edit bodies |
| `odin/workspace_host/stream_pane.odin`, `lasso_document.odin` | new |
| `odin/workspace_host/{workspace,pane,draw,events,native,schedule,text_client,text_selectors,lasso_control,lasso,document,reload}.odin` | Stream arms and Document route |
| `odin/workspace_host/consumer/stream.odin` | new |
| `odin/workspace_host/consumer/{main,inputs}.odin` | interactive pane and Echo |
| `odin/workspace_host/consumer/{regions,interaction,offscreen,live_input}.odin` | `.Stream` joins the arm that returns false |
| tests of section 9, `tests/stream_pane/{main.odin,check.py}` | new |
| `odin/workspace_host/metrics_test.odin` | digits 8 and 9 |
| `odin/workspace_host/consumer/lasso_test.odin` | Document button is now present, `attach_lasso` still `.Invalid` |
| `mise.toml` | section 10 |
| `ODIN-PARITY.md`, `odin/workspace_host/{README,design}.md`, `odin/composer/parity-review.md` | record evidence |

## 12. Implementation steps

1. Read this file, `odin/workspace_host/code_text.odin`, `rich.odin` 312–356 and `tests/code_ime/main.odin`.
2. Add `controller_code_engine` and the Lean theorems. Run `.raven/raven lean prove odin/composer/Composer.lean`.
3. Add the `Adapter` fields. Change `native_focused`, `sync_panes`, `route_pick`, `draft_caret_rect` and `draft_hit_test` behind `a.embedded`.
4. Extract the shared insert and mark bodies. Run `mise run verify:composer` before continuing. The windowed journey must be unchanged.
5. Write `embedded.odin` and its five tests with a recording sink.
6. In `workspace.odin` add `Kind.Stream`, set `MAX_PANES` to 9, widen `seen` to `u16`, move the kind bound to `Kind.Stream`, extend `Pane_Kind`, both observer fields and the `bridge_gone` start value.
7. Write `stream_pane.odin`: box, init, layout, draw, pointer, wheel, keys, text, submit, public API, service, client edit, attach, detach, retire.
8. Add the `.Stream` arm to every switch in `pane.odin`, `draw.odin` and `events.odin`. Use the compiler to find them. Do not turn a complete switch into `#partial`. Hint text: `⌘↩ send · wheel scroll`.
9. Wire `text_client.odin` and `text_selectors.odin` as in section 6. Check that no Stream path reads `b.bridge` or `b.panel`.
10. Add demand and dispatch in `schedule.odin`, and the check in `session_clear`.
11. Extend `focus_digit` with 28 → 8 and 25 → 9, and `shortcut_label` with `"8 "` and `"9 "`. No strip chord uses either code.
12. Write the three windowless tests and run them.
13. Write `lasso_document.odin`. Change `lasso_offered`, `attach_lasso`, `lasso_toggle`, `paint_lasso_button`, `lasso_feedback`, `document_config`, `document_init`, `document_pointer`, `document_key`, `document_draw`, `document_replace`, `pane_cancel_local` and `pane_focus`.
14. Update the Document assertion in `lasso_test.odin` and its comment, and the header comments of `lasso.odin` and `lasso_control.odin`.
15. Add the consumer: `stream.odin`, `interactive_specs`, and `main.odin`. Append Stream only when `opts.mode == .Interactive`, after Scans. Set `cfg.observer` there. Call `echo_destroy` after `host.destroy`. Smoke, offscreen and teardown keep their pane counts.
16. Add `.Stream` to the four consumer switches.
17. Write the ten stage tests. Capture through the helpers in `stage_test.odin`. Drive time with `s.now` and call the service dispatch directly.
18. Write `tests/stream_pane`. If the mutation copy does not build unmodified, add the missing `vendor` directory to the copy. Do not weaken the control.
19. Add the mise task and the dependency entry.
20. Run, each to completion with its log path recorded: `mise run verify:composer`, `mise run test:workspace-host`, `mise run verify:editable-lasso`, `mise run verify:packages`, `mise run verify:stream-pane`. Then `mise run verify:code-ime`, because the selectors changed.
21. Update the parity rows for `app.rs`, `main.rs`, `stream_composer.rs`, `lasso_overlay.rs` and `lasso_surface.rs`. State only what ran. Keep a row open while its remaining gap is open.

Do not edit `vendor/`, submodule pins or existing task bodies. Do not delete tests.

## 13. Left open

- Rich mode in the embedded composer. Rust mounts Code here.
- Soft wrap and horizontal scrolling of history and input. Long lines are clipped. A line wider than 8192 pixels is cut in logical order, which shows the wrong end for right-to-left text.
- Selection, copy and Lasso inside the Stream history.
- The row height mismatch in the **windowed** composer. This slice fixes the embedded path only.
- Code Hop, Vim and Format in the Stream input.
- Stream in the offscreen, smoke and teardown modes of the consumer, and `--focus Stream` there.
- A live model provider, persistence of history, and a limit on history size.
- A visible window run and the placement of the real candidate window. The checks use installed selectors on a window that is never shown.
- Pixel comparison with GPUI.
