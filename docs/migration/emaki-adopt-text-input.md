# Use Gekko's text client in every Emaki pane

Design for slice `emaki-adopt-text-input`, base commit `cfef559d`, Gekko `20a58d6`. Line numbers refer to that base. Paths without a prefix are below `odin/`.

Emaki's five editable views and one read-only view each bring their own `NSTextInputClient` code, or replace methods on Gekko's. This slice moves them to `ime.install_routed` and an `ime.Route`, and deletes the private code. Editing engines, undo, Vim, Hop, the terminal session and the pane focus rules stay in Emaki.

Nothing here has been implemented. Section 9 says what was run while designing. **A real input method and visible windows were not exercised, and this slice does not plan to exercise them.**

## 1. Verified gap

The nine main files hold 5094 lines: `composer/native/adapter.odin` 467, `mac/native.odin` 414, `mac/commands.odin` 451, `terminal/app/native.odin` 359, `rich_editor/window.odin` 1531, `rich_editor/native.odin` 718, `workspace_host/text_selectors.odin` 406, `workspace_host/text_client.odin` 170 and `document_host/native/client.odin` 578.

| Private code | Where |
| --- | --- |
| Method replacement | `composer/native/adapter.odin:56,79,87`, `mac/native.odin:353`, `terminal/app/native.odin:318`, `rich_editor/window.odin:1474`, `workspace_host/text_selectors.odin:47` |
| A second complete text client | `document_host/native/client.odin:20,132` with its own ivar, protocol registration and method table |
| View to screen | `composer/native/adapter.odin:380`, `mac/geometry.odin:120`, `terminal/app/hooks.odin:282`, `rich_editor/window.odin:1077`, `document_host/native/client.odin:382` |
| Screen to view | `composer/native/adapter.odin:391`, `mac/geometry.odin:195`, `terminal/app/hooks.odin:293`, `rich_editor/window.odin:1094`, `document_host/native/client.odin:392` |
| Calls on the input context | `mac/host.odin:355-361`, `mac/vim_native.odin:116-120`, `rich_editor/window.odin:241-249`, `workspace_host/text_client.odin:167-169` |
| Selector tables | `mac/commands.odin`, `rich_editor/native.odin`, `terminal/app/native.odin`, `document_host/native/client.odin` |
| Deferred command queue | `mac/native.odin` (`pending`, `has_pending`, `flush_pending`) |

Two facts differ from the brief:

- **The rich editor's queue is not input plumbing.** `Bridge.queue` is part of the Bridge transaction. `ime_test` (`selector_edits_are_queued_until_delivery_ends`, `command_queue_allocation_failure_is_reported`) and the replay program prove its order. It stays.
- **The workspace fits only in part.** It needs `keyDown:`, `performKeyEquivalent:` and `acceptsFirstResponder` while no text session is bound, and Gekko's hooks need a bound session. Eleven text method replacements go; three responder hooks and eleven pointer hooks stay as named exceptions (section 8).

There is also a real defect. Only `mac` with Vim on tells the input method to drop its composition when a pane loses focus. Everywhere else a late `insertText:` can still arrive after a blur. Gekko's session does not stop it from reaching the *next* field: the design probe saw exactly that after a swap.

## 2. User journey

A person types Japanese in any pane, sees the marked text and candidate window, converts, commits or presses Escape, clicks another pane and carries on. Dead keys, key repeat, Command shortcuts and Edit menu actions work as before.

Deliberate changes:

1. **Leaving a pane during a composition also ends it in the input method.** Late text no longer reaches the old or the new field.
2. **The candidate window has a position for the whole marked range in the composer and Stream pane.** These answered a nonempty request with an empty actual range; Gekko treats that as missing. They now report the first character.
3. **Escape sent as `doCommandBySelector:cancelOperation:` cancels in the composer.** It was ignored.
4. **Shift with an arrow extends the selection in the read-only document view** when AppKit sends the `…AndModifySelection:` command.
5. **A few more standard AppKit commands work:** in `mac`, extended paragraph selection, `insertTabIgnoringFieldEditor:` and `deleteBackwardByDecomposingPreviousCharacter:`; in the rich editor, `insertLineBreak:` and `insertTabIgnoringFieldEditor:`.
6. **The read-only document view returns no substring for a range that splits a character or passes the end.** It used to clamp.
7. **`mac` with Vim off refuses typed and marked text while its window is inactive.** Vim on already did. Without this, text that arrives after a blur still changes the document. A click in the gutter does not deactivate the window, so typing after one works as before.

### Blur and paste, per pane

| Pane | Composition on blur | Other rules kept |
| --- | --- | --- |
| Composer, Stream | cancelled | Return inserts a newline, Command+Return submits |
| `mac` editor | kept as typed | Paste keeps the mark, then pastes |
| Terminal | cancelled | Return follows the prompt rules |
| Code and Rich in the workspace | cancelled | |
| Rich in its own window | kept as typed (`rich_editor/layout.odin:96-103` calls `accept_composition`) | Gekko's guarantees table says "not checked" |
| Read-only document | never composes | |

None of these changes in this slice.

## 3. Invariants

1. One delivery changes one field at most once. A refused delivery changes nothing.
2. A pane that loses focus or its session ends its own composition first, then calls `ime.discard_marked_text`. Text the input method sends during that call reaches no field.
3. A new session is attached only after step 2 is finished.
4. A session is never detached or destroyed while Gekko pins it or runs a query hook. A request made inside a message, key, equivalent or action is remembered and completed in `settled`. A request made inside a query cannot be, because queries never settle: the view refuses all input and queries at once, and the owner's next attach or detach call completes it (section 5).
5. Every bracket opened in `key` or `permit` closes in the matching `settled`, including when conversion fails.
6. `settled` is the last use of the host in a callback. It may free the session.
7. Each `Route` hook sets `context` from its host before any other call.
8. `.Command` admission is decided in `deliver`. `copy:` and the other actions use the same kind in `permit`, so refusing it there would disable Edit menu items.
9. Every byte range given to Gekko is on character boundaries, with `lo <= hi <= len(text)`.
10. No production file replaces a text client method, registers a text client, or converts between view and screen itself, except the entries in section 7.
11. The slice removes more production lines than it adds.

No Lean or Quint work. The existing models (`mac/input.qnt`, `rich_editor/editor.qnt`, `workspace_host/code_ime.qnt`, `terminal/native_notes/native.qnt`) describe the transactions above the native layer, and their transitions do not change. They must still replay. If an implementation step needs a changed transition, stop and record it instead of editing a model.

## 4. Package boundaries and API

No new package. `ime` is already a dependency of every package except `document_host/native`, which gains it.

### Gekko API used

`install_routed`, `session_init`, `session_set_route`, `session_destroy`, `attach`, `detach`, `bound_session`, `Route`, `Message`, `Key_State`, `Hooks`, `View`, `edit_command`, `edit_shortcut`, `range_to_bytes`, `bytes_to_range`, `view_to_screen`, `screen_to_view`, `invalidate_coordinates`, `discard_marked_text`, `selector_name`.

Behaviour the implementer must know:

- `session_set_route` works only on an initialised, unbound, idle session. Order: `session_init`, `session_set_route`, `attach`.
- `permit` runs once per message and once per query, before conversion. After `false`, Gekko sets `last = .Rejected`, then runs `settled`.
- If conversion fails, `deliver` is not called. `settled` still runs and `session.last` holds the cause.
- After `.Handled` or `.Refused` the result is `session.last`. `.Refused` becomes `.Rejected` only if `last` is `.None`.
- `settled` runs once, after the outermost message, key, equivalent or action. Queries never cause it.
- `equivalent` runs only if the view is its window's first responder.
- A nested message while the session is `busy` or `delivering` gets `.Busy` without calling the route. One nested inside an *action* or *key* hook does call it.
- `session_insert`, `session_mark`, `session_unmark` and `session_cancel` may be called inside `deliver`. `session_destroy` and `detach` may not.

### Emaki API changes

| Package | Change |
| --- | --- |
| `composer/native` | `embedded_open(..., hooks: ime.Hooks = {})` as a new last parameter; new `embedded_snapshot(a: ^Adapter) -> (ime.View, bool)`; `projection_range` deleted; `embedded_selected`, `embedded_marked`, `embedded_substring` deleted if only tests use them, with the tests reading `embedded_snapshot` |
| `document_host/native` | `Client` struct below; `Client_Install_Error`, `client_install`, `client_slot`, `client_panel_rect_to_screen`, `client_screen_point_to_panel` and the `imp_client_*` procedures deleted |
| `mac`, `terminal/app`, `rich_editor`, `workspace_host` | exported names unchanged; private wrappers deleted |

```odin
// document_host/native. Address-stable from attach until detach completes.
Client :: struct {
	session: ime.Session,
	surface: ^Surface, // nil as soon as a detach is requested
	view:    rawptr,
	ctx:     runtime.Context,
	pending: bool, // detach requested inside a callback or query, not finished yet
}
client_installer :: proc(cls: NS.Class) -> bool
client_attach    :: proc(c: ^Client, view: rawptr, s: ^Surface, allocator := context.allocator) -> Client_Error
client_detach    :: proc(c: ^Client) -> bool // true: unbound, or was never bound
```

`client_detach` clears `surface` first, then calls `ime.detach`. On `.Busy` it sets `pending` and returns false. Otherwise it destroys the session, clears `Client` and returns true. Calling it again is the retry.

`client_attach` first finishes a pending detach of the same `Client` by calling `client_detach`; if that is still refused it returns `View_Bound`. Only then does it check for an existing binding.

The private helper `bound_surface(view)` stays, now reading `ime.bound_session(view)`: it returns nil when `Client.surface` is nil or not ready, so it is nil as soon as a detach is requested.

`Client_Error` keeps `None`, `Bad_View`, `Not_Installed`, `Surface_Bound` and `View_Bound`. Map `ime.Attach_Error` onto them; add `Session` for a failed `session_init`.

## 5. Ownership and failure

| Session | Owner | Destroyed |
| --- | --- | --- |
| `Adapter.session` | composer adapter, or the Stream pane that embeds it | `detach`, or `settled` when `detach_pending`; `embedded_close` for the Stream pane, after the workspace's `ime.detach` |
| `Host.sync` session | `mac` host | existing close path |
| `view_ime_session` | terminal view projection | `host_detach_text`, retried by `host_unwind` |
| `Bridge.session` | rich `Host`, or workspace pane | `bridge_destroy` after detach; for the rich `Host` also in `settled` when `detach_pending` |
| Code `Binding.session` | workspace pane | existing detach path |
| `Client.session` | `Viewer`, or the smoke app | `client_detach`, `settled` when pending, or the next `client_attach` |

**Close or detach inside a callback.** `ime.detach` returns `.Busy`. The host sets its pending flag, closes admission at once (`permit` is false, `snapshot` returns `false`), and finishes in `settled`. Gekko does not call `permit` before `key` or `equivalent`, so those hooks test the flag themselves: `.Consumed` and false.

| Host | Pending flag | Finished by |
| --- | --- | --- |
| Terminal | `detach_pending`, exists | `host_unwind` from `settled`; `host_teardown` retries |
| Workspace | `ime_pending_detach`, exists | `service_text_client` |
| Document | `Client.pending`, new | `settled`, `client_detach`, `client_attach` |
| Composer | `Adapter.detach_pending`, new | `settled`, or another `detach` |
| Rich window | `Host.detach_pending`, new | `settled` |
| `mac` | none | not needed: only `host_close` detaches |

In production the window's close hook never runs inside a text callback. `window_unwind_begin` refuses while the event loop or a window callback is active (`vendor/gekko/window/session.odin`). The rich, `mac` and document close hooks therefore normally detach at the first attempt. The flags protect direct calls of the public or package procedures, and the tests make such calls.

**Detach inside a query.** `firstRectForCharacterRange:` and `characterIndexForPoint:` raise `session.busy` around the `caret` and `hit` hooks. AppKit conversion can call back into the view there (`isFlipped`). `ime.detach` is `.Busy`, and no `settled` follows. So:

- `client_detach` leaves `pending` set and `surface` nil. The hook's geometry check then fails and the query returns the missing value. No later message or query reaches the surface.
- When the query has returned, the next `client_attach` or `client_detach` finds the session idle and finishes. A later edit or key message also finishes it, through `settled`.
- Never finish it from `permit(.Query)`. Gekko allows only `settled` to destroy the session.
- The `Client` must stay allocated until `client_detach` has returned true.

**`Viewer` teardown.** `viewer_close` calls `client_detach`, which also finishes a detach left over from a query. If it returns false, `viewer_close` sets `failed` and returns before it destroys the surface or the text painter, because a frame below it on the stack may still use them. `attached` then stays true, `out.safe` is false and the `Viewer` is not freed: this is the existing unsafe-teardown result. Add `a.client.view == nil` to the `out.safe` condition. Do not retry after `win.run` returns, since the view is gone by then. `h_close` in the smoke app follows the same rule.

**The workspace window scope.** `win.dispatch_end` may close the window. It must run after Gekko has unpinned the session, or `workspace_close` stops at "IME still attached" (`workspace_host/native.odin`). So the scope opened in `permit`, `key` or an equivalent ends in `settled`, never in `deliver`.

**Conversion failure.** The route is not told. Each host that reports it sets `awaiting_text = true` when it admits Insert or Mark and clears it in `deliver`. If `settled` finds it still set, conversion failed and `session.last` is the cause. When a text message is nested in a `keyDown:`, `settled` is delayed, so the next `permit` checks the flag first.

**Allocation failure.** Rich reports `.Allocation` once and fails its host. The workspace fails the component for `.Allocation` or `.Native`. `mac` fails the host when `sync` is dead. These are today's rules.

**Discard.** `discard_marked_text` can call `unmarkText` or `insertText:` synchronously. Do it when the pane already refuses text: unfocused, `busy`, `servicing`, `in_native` or detached. A host that ends the composition before it can detach must record that there was one, because the later code can no longer see it.

## 6. Design per site

The common shape is a private `route` constant and one start helper that production and test fixtures share.

### 6.1 Read-only document (`document_host/native`)

| Hook | Behaviour |
| --- | --- |
| `permit` | `surface != nil && surface.ready && !pending`. It must stay true for `.Query`, so an unfocused view still answers. |
| `deliver` | Insert and Mark: `host.dispatch` with the existing `Insert` / `Mark` edit kinds, then `.Refused`. Unmark: `.Handled`, no effect. Cancel: the Escape path. Command: the table below. |
| `key` | `adapter_handle_key` true gives `.Consumed`; an event with Command or Control that was not handled gives `.Next_Responder`; otherwise `.Interpret` |
| `equivalent` | `adapter_handle_key` with `shortcuts_only` |
| `action` | Copy and Select_All as today; Cut, Paste, Undo, Redo go to `host.dispatch`, which refuses them; return true |
| `snapshot` | `host.text` and the selection from `host.snapshot`, as `min`/`max` byte offsets; `has_mark = false` |
| `caret`, `hit` hooks | `surface_bounds16` and `surface_character_index16`, converted with `ime.view_to_screen` / `screen_to_view`, only if `client_geometry_current` |
| `settled` | if `pending`: `client_detach` |

Commands: Left, Right, Up, Down, line start/end, document start/end, each with `extend`; Copy; Select_All. Deletions, cut, paste, undo and redo go to `host.dispatch` and are refused. Anything else is ignored.

`viewer_refresh.odin:313-333` switches documents with `slot^ = &cb.s`. It becomes `a.client.surface = &cb.s`. The check before it (`:312-314`) becomes `a.client.view == nil || a.client.pending || a.client.surface != &old.s` gives `.Failed`; without the `pending` test the switch would reopen a client that is being detached. The session holds no document text, so it is not reset. `tests/viewer_source/check.py:381` is anchored on the old line and must follow. `viewer_silent.odin:41` tests `a.client != nil`; it becomes `a.client.view != nil`.

`snapshot` makes Gekko count UTF-16 units from the start of the document for each query. That is linear in document size, as it already is for the other panes. The old client used a cached index. Record the cost; do not add a cache.

### 6.2 Terminal (`terminal/app`)

| Hook | Behaviour |
| --- | --- |
| `permit` | `detach_pending`: false for every kind. Query, Command: true. Cancel: `!closing && in_native == 0 && proj.composing`. Insert, Mark, Unmark: `text_gate`. |
| `deliver` | Command first checks `text_gate`, else `.Refused`. Then `in_native += 1`, the matching session procedure on `view_ime_session`, and `text_done(h)`. Return `.Handled`, leaving `session.last` as the session procedure set it. |
| `key` | `in_key`, `in_native > 0` or `closing`: `.Consumed`, opening nothing. Otherwise `in_key = true; key_open = true`, then `host_key_input(read_key(event))`: Forward gives `.Interpret`, else `.Consumed`. |
| `equivalent` | requires `!closing && !in_key && in_native == 0 && !in_command`; `ime.edit_shortcut` limited to copy, cut, paste, select all; a repeat is consumed without running |
| `action` | Copy, Cut, Paste, Select_All run `host_command` and return true; Undo, Redo return false |
| `settled` | if `key_open`: clear it and `in_key`, then `host_unwind`. Else if `detach_pending`: `host_unwind`. |

`text_done`, `host_unwind`, `in_key` and `in_native` stay; `host_r2_test` drives them. `hooks.odin:282,293` use Gekko's conversions. `view/ime_view.odin` (`proj_command`) keeps consuming newline and tab selectors.

Discard on blur: in `host_focus`, after `view_proj_cancel` for a lost composition.

Discard on close needs a new field, `discard_pending: bool` on `Host`. `host_close` calls `view_proj_cancel` before `host_detach_text` (`hooks.odin:233-236`), and that clears `proj.composing`. So:

1. `host_close` sets `discard_pending` from `proj.composing` just before `view_proj_cancel`.
2. `host_detach_text` also sets it, never clears it, if `proj.composing` is true on entry. This covers `host_teardown` without a close, and a close inside a session notification, where `view_proj_cancel` does nothing.
3. After `ime.detach` succeeds, and before the projection is destroyed, `host_detach_text` calls `ime.discard_marked_text(h.native.view)` if the flag is set, and clears it. A `.Busy` detach keeps the flag for `host_unwind`.

If nothing was attached, clear the flag without a discard. Keep the order of `host_close`; `host_r2_test` proves it.

### 6.3 Composer (`composer/native`)

| Hook | Behaviour |
| --- | --- |
| `permit` | `!detach_pending`. Then Insert, Mark, Unmark and Cancel add one to `input_events`; Command and Query do not. |
| `deliver` | `.Refused` if `a.busy` or not `native_focused`. Insert: `text_receipts += 1`, `embedded_insert`. Mark: `embedded_mark`. Unmark: as today. Cancel: `controller_cancel_preedit`, repaint. Command: `.Handled`, ignored. |
| `key` | `detach_pending` gives `.Consumed`. Otherwise `key_receipts += 1`, then in order: `native_shortcut` handled gives `.Consumed`; unfocused gives `.Consumed`; Escape with a preedit cancels it, `.Consumed`; Return or keypad Enter with no mark and no Command inserts `"\n"` and counts one `input_events` and one `text_receipts`, `.Consumed`; otherwise remember the event and the `input_events` value, `.Interpret` |
| `equivalent` | `!detach_pending`, then `native_shortcut` |
| `action` | nil, so AppKit forwards it as today |
| `snapshot` | `controller_preview`, `controller_preedit_selection`, `controller_mark_range`; valid whenever a controller is attached and no detach is pending, focused or not |
| `settled` | if an interpreted event is pending and `input_events` did not change, there is no mark and no Control or Command: commit the event's printable `characters` through the existing filter. Clear the pending event first. If `detach_pending`: skip that, drop the event and call `detach` last. |

`caret` hook: `draft_caret_rect` through `ime.view_to_screen`. For a nonempty request the actual range ends after the first character of the request. An empty request returns an empty range. Past `shaped_prefix`, `draft_caret_rect` reports the clipped offset; return that offset, and no rectangle if it lies before the request. `hit` hook: `screen_to_view`, then `draft_hit_test`.

`routing.odin:94` calls `native_key_down(view, nil, event)`. Send `keyDown:` to the view with `objc_send` instead.

Discard: `route_focus(false)`, `set_focus(false)` and `detach`. End the preedit; if there was one, hold `busy = true` around the discard. In `detach` the order is `ime.detach`, focus off, discard, `session_destroy`.

**Pending detach.** Add `detach_pending: bool` to `Adapter`. `detach` keeps its signature:

- No controller: false, as today.
- The session has `pins != 0`: set `detach_pending`, return false. `settled` will follow and finish it. This test comes before the `busy` test, because `on_submitted` runs with `busy` set.
- `busy`, or a query is running (`session.busy != 0`): false and nothing recorded, as today. No `settled` follows, so the caller tries again.
- Otherwise detach and return true.

After a deferred detach the adapter is zeroed, so its owner sees `controller == nil`. State this in the comment on `detach`. The embedded Stream pane does not use this: the workspace detaches it, and `embedded_close` keeps refusing while pinned.

No callback of the adapter's owner runs inside `deliver`: Insert, Mark, Unmark and Cancel only call the controller and `repaint`. The callback that can ask for a detach is `on_submitted`, reached from the `key` hook by Command+Return (`native_shortcut`, `submit`). The test uses that.

### 6.4 Rich editor (`rich_editor`)

`host_bind` sets the route between `bridge_init` and `ime.attach`. `install_class` becomes `ime.install_routed(cls) == .None`.

| Hook | Behaviour |
| --- | --- |
| `permit` | `detach_pending`: false for every kind, recording nothing. Query, Command: true. Others: let `e = delivery_gate(&h.bridge)`. `.None` admits, and sets `awaiting_text` for Insert and Mark. `.Busy` also returns true, without `awaiting_text`, so that `deliver` can report it. Anything else is stored in `h.refusal` and refused. |
| `deliver` | Clear `awaiting_text`. If the gate is not `.None`: `session.last = gate`, `.Refused`. Otherwise `bridge_insert`, `bridge_mark`, `bridge_unmark`, `bridge_cancel` or `bridge_do_command`; `session.last = err`; `after_native(h, result)`. Always return `.Handled`: an unhandled command is dropped, as today, and `.Session` would run it a second time. |
| `key` | `detach_pending` gives `.Consumed`; `readline_key` true gives `.Consumed`, else `.Interpret` |
| `equivalent` | `!detach_pending`, then the body of `key_equivalent` without the superclass call |
| `action` | `run_action` with the same keys as `act_*`; return true |
| `settled` | if `h.refusal != .None`: write it to `session.last` and clear it. If `awaiting_text`: clear it and call `conversion_failed(h, session.last)`. If `detach_pending`: clear both without reporting, because the client is closed, and call `host_unbind(h)` last. |

The two paths for refusals are needed. Permission refusal always ends as `.Rejected`, while `window_test.odin:273,276` expects `.Not_Ready` for a nil payload when blurred; `settled` runs after Gekko writes `.Rejected` and can restore it. `window_test.odin:553` reads `.Busy` *inside* a copy action, before any `settled`; only `deliver` can produce that.

An allocation failure in `begin_native` must reach the client exactly once (`window_test.odin:364-369`). The bridge procedures return it in `result.err` or `err`; pass one merged `Result` to `after_native`, never both.

`selector_event` becomes a switch over `ime.edit_command`. Keep unmapped: word moves, `deleteWordForward:`, document moves. `window_to_screen` and `screen_to_window` keep their metrics checks and signatures (the workspace calls them), with Gekko's conversion inside. `invalidate_input` becomes `ime.invalidate_coordinates`.

**Pending detach.** Add `detach_pending: bool` to `Host`, and move the two teardown blocks of `host_close` (`window.odin:868-877`) into one helper that `settled` also calls:

```odin
@(private)
host_unbind :: proc(h: ^Host) -> bool
```

It does nothing for an item that is not in `h.up`. For `.Session` it takes the view from `h.bridge.session.view`, because `host_close` clears `h.native`; samples whether the session is composing; and calls `ime.detach`. On `.Busy` it sets `detach_pending` and returns false, leaving `.Session` and `.Bridge` in `h.up`. Otherwise it removes `.Session`, discards if there was a composition, calls `bridge_destroy`, removes `.Bridge` and clears the flag.

`run_window_impl` keeps its rule: anything left in `h.up` after the window has closed quarantines the host, so a detach that never finished leaks instead of freeing memory that is in use. The rest of `host_close` does not touch the bridge and still runs at once.

`Client.notify` runs inside `deliver`, as the last step of `end_native`, when `in_delivery` is already false. The test closes the host from there.

Discard after `lose_focus` ended a composition and after a detach during one. `Host` must sample `panel.comp.active` before `configure`.

`tests/reading_session/check.py:337-353` edits `window.odin` at `if rp.painter_destroy(&h.painter) == .None {`. Leave that line unique.

### 6.5 `mac`

| Hook | Behaviour |
| --- | --- |
| `permit` | Query, Command: true. Others: `hop_text_gate`; Insert and Mark also need `text_permitted`, else `vim_blocked += 1`; then they need `h.active`. |
| `deliver` | Insert, Mark, Unmark, Cancel: `msync.native_insert`, `native_mark`, `native_unmark`, `native_cancel`. These are complete brackets: do not wrap them in `begin_native`. Then the dead check ("the text client session died"). Command: `hop_text_gate`, and `sync` not in a native call, a hook or dead, else `.Refused`; then `command_of_selector` and `run_command(h, request, true)` directly. Set `session.last` to the result; return `.Handled`. |
| `key` | `in_key` already set: `.Consumed`, opening nothing. Otherwise `in_key = true; key_open = true` and `hop_route_event`. On Pass, Vim on: `vim_key_down_inner`, whose `gekko` callback only records "interpret"; Vim off: `.Interpret`. |
| `equivalent` | `hop_route_event(equivalent = true)`, then `shortcut_request`, `key_equivalent_allowed`, `run_command` as now |
| `action` | the request the matching `act_*` made; return true |
| `settled` | if `key_open`: clear it, `in_key = false`, `vim_refresh_status` if flagged and the host is live, then `delivery_unwind` |

**Late text with Vim off.** `text_permitted` returns true for every host with Vim off, and `sync` knows nothing about focus, so today text is accepted after a blur. The `h.active` test closes that. Three details:

- Do not change `text_permitted`. `proofs/VimRoute.lean:101-112` mirrors it, including the theorem that it is always true with Vim off. The new test stands beside it in `permit`, so no proof moves.
- Test `h.active` only, not `h.view.adapter.focused`. A gutter click clears the second one, and so does the time before the first committed frame. With Vim off, typing works in both cases today and must go on working. `host_focus(false)` clears `h.active` before it ends the composition, which is all the blur case needs.
- With Vim on `text_permitted` already contains `h.active`, so `vim_blocked` counts the same refusals as before.

`host_init` and both test fixtures set `active = true`, and no Vim-off test sends text after `host_focus(false)`. `smoke:mac` does send text with Vim off, and would now fail if its window lost key status during the run. That task needs a visible window and is not in the gate.

There is no queue any more. A command used to wait because it arrived while Gekko was inside the session; `deliver` runs outside a session transition, so it can run at once. Delete `pending`, `has_pending` and `flush_pending`.

`save:` is a product action that Gekko does not route. Keep one `class_addMethod(cls, "save:", …)` after `install_routed`.

`command_of_selector`: test `save:` and `saveDocument:` first, then switch over `ime.edit_command`. Word moves, word deletions, delete-to-line-end commands and `insertBacktab:` stay unmapped, as `commands_test` asserts. `command_of_shortcut`: `ime.edit_shortcut`, plus S without Shift for save.

`vim_end_mark` discards with Vim off as well, except in smoke runs, through `ime.discard_marked_text(h.native.view)` under the existing `sync.in_native` guard. Blur (`host.odin:561`), press (`:616`) and `vim_blur` use it. The fixtures run in `.Smoke` mode, so `routed_discard_reentry` sets `h.mode = .Edit` for the blur and restores it, as `hop_native_test.odin:947-952` does.

### 6.6 Workspace (`workspace_host`)

Tests and `workspace_close` require `ime.bound_session(view) == nil` when no pane owns the text, so an idle session is not an option.

**Kept replacements, exactly:** `keyDown:`, `acceptsFirstResponder` and the 11 pointer selectors; `performKeyEquivalent:` stays added. **Removed:** `insertText:replacementRange:`, `setMarkedText:selectedRange:replacementRange:`, `unmarkText`, `cancelOperation:`, `doCommandBySelector:`, `selectedRange`, `markedRange`, `hasMarkedText`, `attributedSubstringForProposedRange:actualRange:`, `firstRectForCharacterRange:actualRange:`, `characterIndexForPoint:`.

The class keeps `ime.install`, not `install_routed`: Gekko's `performKeyEquivalent:` would clash with the one the workspace needs while unbound.

Each pane's session gets a route just before `ime.attach`. The session's `user` pointer differs by pane, so one polymorphic factory builds all three:

```odin
@(private)
pane_route :: proc($box: proc(user: rawptr) -> ^Pane_Box) -> ime.Route
// Rich:   user is ^re.Bridge, embedded in Pane_Box
// Code:   (^code_ime.Binding)(user).owner
// Stream: (^cn.Adapter)(user).user
```

| Hook | Behaviour |
| --- | --- |
| `permit(.Query)` | window bound and not stopped, and `client_owner(w, view) == b`. Opens no scope. |
| `permit`, other kinds | Open the window scope once per outermost delivery and record it in `Text_Client.scope`. Then the one-shot test token, `client_owner == b`, `!app.host.busy`, `!dec.blocked`. Apply `.imeBegin` if not pinned and record that this delivery opened it. For Code, take `code_ime.capture` here, before conversion. |
| `deliver` | Check again that `owner == b`, no detach is pending, `text_current` holds and the view is still bound to this session. Then the present Code, Stream and Rich edit bodies without their conversion. An unhandled command goes to the next responder's `doCommandBySelector:`. |
| `settled` | Close the `.imeEnd` pin opened here; for a conversion failure of `.Allocation` or `.Native`, `fail(ws, .Component)`; clear the scope record; `client_exit(w)` last |

`key`, `equivalent`, `action` are nil: the kept replacements own those paths. `interpret_key` still pins the pane around Gekko's `keyDown:`, so a nested `permit` finds it pinned and opens nothing.

The token was compared by selector and payload address. `Message` has no payload address, so compare the view and the message kind derived from `test_sel`. Clear it in all three places as now.

Stream adds `snapshot = cn.embedded_snapshot` and passes `caret` and `hit` hooks to `embedded_open`; the caret keeps the clipping of `stream_first_rect`. Code and Rich answer from their sessions.

`text_invalidate` becomes `ime.invalidate_coordinates`. Discard in `service_text_client`, right after a detach whose owner was composing, while `servicing` is true and before any attach.

`QUERY_FIXTURE.query_calls` counted inside the deleted query methods. It becomes `[3]int`: admitted queries, to screen, from screen. `consumer/ime_lifetime.odin` expects `{1,1,1,2,2,1,2,1}`; the first six are queries and add to 8, so it now expects `{8,2,1}`. The comparisons with zero do not change. This is a change of instrument, and the only expected literal this slice rewrites.

### 6.7 `mac/imageio`

`mac/imageio/keys.odin` holds only a comment. Nothing imports it; only `tests/gekko_image_codec/check.py` and documents name it. The brief asks to delete it, but the gate rejects every deleted tracked file.

So the worker leaves the file and makes the check independent of it: copy the directory only if it exists; keep the rule that nothing is declared there and nothing imports it; make the `returned-keys` control create the file in its private copy. Run the check once with the directory present and once in a private copy without it. **The operator removes the file with `git rm odin/mac/imageio/keys.odin` when landing.** The worker must report it as not deleted.

## 7. Tests and controls

### Existing tests

Expected values stay. These edits are allowed; any other needs a note in section 10.

| Test | Edit | Case still proven by |
| --- | --- | --- |
| `composer/native/rich_query_test.odin:267` | call `ime.range_to_bytes` instead of `projection_range`, same values | also `vendor/gekko/ime/route_test.odin` `test_range_conversion_matches_the_index_table` |
| `mac/hop_native_test.odin:202`, `mac/vim_native_test.odin:94` (`saved.ready`, `saved.key_down`) | remove | `vendor/gekko/ime/route_test.odin` `test_route_rules` |
| `mac/hop_native_test.odin:~798,~1713` (`act_*`) | send the selector to the view | same assertions |
| `mac/hop_native_test.odin:869-883` (`has_pending` as the refusal cause) | use `have_metrics = false`, restored afterwards | same assertions |
| `mac` fixtures (`fixture_make`, `vim_native_test:126`) | start through the shared route helper | – |
| `rich_editor/window_test.odin`, `run_win_install_and_close` | remove the `saved` table assertions; keep the nil class, registered class and colliding method cases | `test_route_rules` |
| `document_host/native/client_test.odin` | use `Client`; view in a never-ordered 100×20 window at (0, 0), so `y == 12` and the 5/5 round trip stand. `imp_unflipped_reentry` calls `client_detach` on the bound `Client` instead of clearing the slot. Inside `isFlipped` the session now stays bound with `pending` set. The assertions after the query keep their values: `bound_surface` is nil, the results are missing, and `client_attach` returns `.None` because it finishes the detach (`:219-230`). Add after each query: `ime.bound_session(view)` is still the session and `pending` is true. | also Gekko's route tests |
| `performKeyEquivalent:` cases in `mac` and `rich_editor` | make the view first responder of a never-ordered borderless window | same assertions |
| `workspace_host/consumer/ime_lifetime.odin` | three counters | section 6.6 |

AppKit windows need the main thread. `test:mac` and `test:rich-editor` already use `-define:ODIN_TEST_INLINE=true`. `test:terminal-native` and `verify:composer` do not, so tests there that create a window go inside `when #config(ODIN_TEST_INLINE, false) { … }`, and the new check runs them. This was checked with a small package: one test found without the define, two with it.

### New tests

Each sends real selectors to a registered view. Expected values come from the inputs written here, not from the implementation.

| Name | Package | Case and expectation |
| --- | --- | --- |
| `routed_late_text_after_blur` | terminal, composer, rich, mac | Mark `かな`, blur, then `insertText:"遅"`. The document equals the blur table: base text where blur cancels, base plus `かな` where it keeps. `遅` appears nowhere. |
| `routed_discard_reentry` | same | Replace `inputContext` on the test view with an object whose `discardMarkedText` sends `insertText:"遅"`. Same expectations, and it was called once. |
| `routed_swap_does_not_leak` | workspace consumer (`late_text_after_pane_change`) | Compose in Code, focus Rich, late insert during the discard. Both texts equal their values before the mark. |
| `routed_composition` | terminal, composer | Mark `´`, insert `é`: `é` once. Mark `に`, `日本`, insert `日本`: `日本` once and no mark. Mark, `cancelOperation:`: base text. |
| `routed_detach_in_callback` | document, terminal, composer, rich | A callback of the host asks for a detach. Inside: refused and still bound. After the message: `bound_session == nil`. A second message changes nothing. The callback is: document, the copy sink, through `doCommandBySelector:` with `copy:`; terminal, the clipboard's `write` during `copy:`, calling `host_close`; composer, `on_submitted`, through a Command+Return `keyDown:`; rich, `Client.notify` after `insertText:`, calling `host_close`, with `h.up == {}` afterwards. |
| `routed_discard_on_close` | terminal | Mark `かな`, then `host_close`, once directly and once with `in_native` raised by hand and then released through `text_done`. The input context's `discardMarkedText` runs exactly once each time, after the view is unbound, and `遅` sent from it appears nowhere. |
| `client_detach_after_query` | document | Ask for a detach inside `characterIndexForPoint:`, then call `client_detach` again: true, `bound_session == nil`, and the `Client` is zero. A further call returns true. |
| `routed_command_closes` | document, terminal | Copy sink closes the host during `copy:`. One write, no later callback, detached after the call, no bad-memory report. |
| `routed_equivalents` | terminal, composer | Command+C in a key window's first responder runs once; a repeat is consumed and does not run; an unknown shortcut returns false. |
| `routed_key_repeat` | terminal, composer | Three `keyDown:` events, two marked as repeats, for `x`: `xxx`. |
| `routed_actions` | terminal, document | `copy:` runs with text input refused; `undo:` in the terminal reaches the next responder. |
| `routed_candidate_rect` | composer | Mark `かな`; ask for UTF-16 range `{0,2}`. The actual range is `{0,1}` and the rectangle is not empty. With the window moved by (30, 40), the origin moves by (30, 40). |
| `routed_conversion_failure` | terminal, workspace consumer | Insert a lone surrogate `0xD800`. Text unchanged; the next valid insert works, so no bracket stayed open. |
| `client_source_switch` | document | Attach to a surface with `ab`, switch to `xyz`. `selectedRange` and a substring come from `xyz`. |

### Boundary check: `tests/gekko_text_input/check.py`

Rules for production `odin/**/*.odin`. Skip `_test.odin`; remove comments; do not follow `odin/gekko`.

| Rule | Pattern |
| --- | --- |
| `replace` | `method_setImplementation`, `class_replaceMethod`, `method_exchangeImplementations` |
| `client` | `"NSTextInputClient"`, or a text client selector passed to `class_addMethod`, `sel_registerName`, or an objc method attribute |
| `convert` | `convertRectToScreen:`, `convertRectFromScreen:`, `convertPointToScreen:`, `convertPointFromScreen:` |
| `context` | `discardMarkedText`, `invalidateCharacterCoordinates`, `currentInputContext` |
| `selectors` | a file with three or more distinct editing selector literals from a fixed list (`"moveLeft:"`, `"deleteBackward:"`, `"insertNewline:"`, …) |

`ALLOWED` is a dictionary from `(rule, file, token)` to a count and a reason. An unknown match, a wrong count and an unused entry all fail. Expected entries:

- `workspace_host/text_selectors.odin`: one `method_setImplementation` with exactly the 13 selector names of section 6.6, and one added `performKeyEquivalent:`. The check compares the names, not only the count.
- `strip_window/native.odin`: extra mouse input.
- `mac/native.odin`: one `class_addMethod` for `save:`.
- `terminal/view/ime_view.odin` and any other file that *compares* selectors for product policy, listed by its literals.
- `composer/journey/*`, `mac/smoke.odin`, `mac/vim_smoke.odin`, `document_host/native/smoke`, `file_window/drive_darwin.odin` and `workspace_host/consumer/*`: programs that *send* selectors or measure the result independently.
- `file_window/host_darwin.odin`, `diagram_window/journey.odin`, `diagram_window/consumer.odin`: other methods, listed by selector.

Planted controls, each in a private copy, each must be reported: a `method_setImplementation` in `mac/native.odin`; a `class_replaceMethod` in a new file; an `NSTextInputClient` registration in `document_host/native/client.odin`; a `convertRectToScreen:` in `terminal/app/hooks.odin`; a fourteenth name in the workspace list; a stale `ALLOWED` entry.

Source mutation controls. Each must compile and make the named test fail: the log needs `Finished 1 test in` and the listed text. A compile error or crash does not count.

| Label | Edit | Failing test |
| --- | --- | --- |
| `no-discard` | remove `discard_marked_text` from the terminal's blur | `routed_discard_reentry`, "called once" |
| `discard-before-cancel` | in the composer's blur, call the discard before the preedit ends and without `busy` | `routed_discard_reentry`, "遅" |
| `detach-forgotten` | `settled` in `document_host/native` ignores `pending` | `routed_detach_in_callback`, "still bound" |
| `query-detach-forgotten` | `client_attach` does not finish a pending detach | `document_client_adapter_rejects_edits_and_reads_host_state`, "View_Bound" |
| `close-discard-lost` | terminal `host_close` samples `composing` after `view_proj_cancel` | `routed_discard_on_close`, "called once" |
| `late-text-vim-off` | `mac` `permit` drops the `h.active` test | `routed_late_text_after_blur`, "遅" |
| `command-in-permit` | terminal `permit` applies `text_gate` to Command | `routed_actions`, "copy" |
| `open-bracket` | terminal `settled` leaves `in_key` set | `routed_key_repeat`, "xxx" |
| `empty-actual` | composer caret returns an empty range | `routed_candidate_rect`, "actual" |

At most four builds at a time, each in its own directory under `.raven`; no checkout file is edited. Print the counts of files, matches, exceptions and controls.

The check runs these tests at `-o:none` and `-o:speed` with `-vet`, `ODIN_TEST_INLINE=true`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `ODIN_TEST_RANDOM_SEED=12345`, and compares the exact test count with the number of names given.

### The task

Add after `verify:gekko-geometry`:

```toml
[tasks."verify:gekko-text-input"]
description = "Keep text client plumbing in Gekko, with reentrancy tests and mutation controls"
depends = ["build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
for p in composer/native document_host/native mac rich_editor terminal/app; do
  python -B "$deps" "odin/$p" --collection emaki=odin --require vendor/gekko/ime --forbid vendor/gekko/gputest --forbid-tests-under odin
done
python -B "$deps" odin/workspace_host --collection emaki=odin --require vendor/gekko/ime --forbid vendor/gekko/gputest
python -B tests/gekko_text_input/check.py
'''
```

The workspace line has no `--forbid-tests-under` because `odin/format` and `odin/lasso/layout` keep tests in the package and already fail that rule at base. Append `"verify:gekko-text-input"` to the `depends` of `[tasks.test]`. Remove nothing.

## 8. Gekko gaps

Do not work around these with private code, and do not edit `vendor/`.

| Missing | API needed | Effect here |
| --- | --- | --- |
| `keyDown:`, `performKeyEquivalent:` and `acceptsFirstResponder` with no bound session | a class or view level fallback route | the workspace keeps three hooks |
| Pointer and magnify events | host hooks for the 11 selectors | the workspace and strip window keep them |
| `permit` cannot tell `copy:` from a command | a separate `Action` kind | Command gates sit in `deliver` |
| A failed conversion is not reported to the route | a `failed(user, kind, error)` hook | `awaiting_text` flags |
| `permit` cannot say why it refuses | return an `Error` | rich restores it in `settled` |
| No identity for a message's payload | an opaque address in `Message` | weaker test token in the workspace |
| `permit(.Query)` does not say which query | the query kind | one counter instead of six |
| A query never calls `settled`, although `detach` is refused inside its hooks | call `settled` after a query that ran a hook | the owner has to retry a detach asked for there |
| No `save:` action, no `validateUserInterfaceItem:` | additions to the action table | `mac` adds `save:` |
| `edit_shortcut` does not map letters on non-Latin layouts | what `strip_window.layout_shortcut` does | Command shortcuts in `strip_window` keep it |
| An empty actual range for a nonempty request is refused silently | document it | deliberate change 2 |

**Duplicated between Emaki and Bukko**, from Gekko's migration document: method replacement, selector tables, screen conversion, clipboard commands, session swap between fields, and wrapped small text painting. Bukko's sources were not read for this design.

`ime.text_field` is not used. No Emaki site is a plain field: each has its own engine, history or modal rules.

## 9. What ran while designing

- A scratch package using Gekko's route, with the view in a window that was never shown: one test, exit 0. It confirmed that `performKeyEquivalent:` needs a window; that `detach` in `deliver` is `.Busy`; that a malformed string never reaches `deliver` but does settle; that an empty actual range is refused; that `discard_marked_text` alone does not change the session; and that late text goes to the new session after a swap. Source and log: `probe_test.odin` and `probe.log` in the slice's notes directory.
- The polymorphic route factory of section 6.6 compiled with `-vet` and ran at `-o:none` and `-o:speed`.
- The `when #config(ODIN_TEST_INLINE, false)` test guard, in a two-test package.
- The dependency commands of the new task. At base they pass except for `document_host/native`, which does not import `ime` yet.

**After the design review** all four findings were checked against the code by reading it, and all four hold. Nothing was compiled or run for the revision. The corrections are in sections 5, 6.1 to 6.5 and 7. Two differ from what the review proposed:

- Finding 3 suggested `h.active && h.view.adapter.focused`. Only `h.active` is used, because the second term would also stop typing after a gutter click with Vim off (section 6.5).
- Finding 2 asked which callback drives the composer's detach test. None runs inside `deliver`; `on_submitted` runs inside `key`. The test is therefore named `routed_detach_in_callback`.

No repository task or existing test was run, so there is no baseline result. No production, test or vendor file was changed.

## 10. Implementation instructions

Do the packages in this order. After each, run the named checks and fix failures before the next. Write down line counts as you go.

1. **Baseline.** Run the gate tasks this slice affects, one at a time, in the foreground: `verify:composer`, `test:rich-editor`, `test:mac`, `test:terminal-native`, `verify:code-ime`, `verify:stream-pane`, `verify:viewer-source`, `verify:gekko-image-codec`. Record failures that exist before any edit.
2. **Read** `vendor/gekko/ime/route.odin` and `appkit.odin` in full, then section 4.
3. **`document_host/native`.** Replace `client.odin` as in 6.1. Change `viewer.odin:115,169-170,255` with the teardown rule of section 5, `viewer_refresh.odin:313-333`, `viewer_silent.odin:41` and `smoke/main.odin:142,177,427,549`. Rework `client_test.odin`; add the document tests. Update the anchor and replacement in `tests/viewer_source/check.py:381` so the mutant still compiles and leaves the client on the old surface. Run the package's client tests by name with the flags of section 7, `verify:document-view` and `verify:viewer-source`.
4. **`terminal/app`.** Replace the wrappers in `native.odin`, the conversions in `hooks.odin`, and set the route before `ime.attach`. Add the discards and `discard_pending`. Put new tests in `route_test.odin`. Run `test:terminal-native` and `verify:terminal-native`.
5. **`composer/native`.** Apply 6.3 to `adapter.odin`, `embedded.odin` and `routing.odin`. Add `detach_pending`. Keep `native_focused` and `native_shortcut`; tests use them. Add `hooks` to `embedded_open` and pass nothing from the workspace yet. Run `verify:composer` and `verify:stream-pane`.
6. **`rich_editor`.** Apply 6.4, with `host_unbind`. Do not change `Bridge` or its queue. Run `test:rich-editor`.
7. **`mac`.** Add the route and the shared start helper; use it in `host.odin:417-430` and both fixtures. Delete the saved table, wrappers, `act_*`, `swap_imp`, `host_command_hook`, `selector_text` and the queue. Replace the conversions in `geometry.odin`, `invalidate_input_context` and `vim_end_mark`. `vim_status/mutation_check.py` has an anchor in `vim_native.odin`; keep that text unique. Run `test:mac`.
8. **`workspace_host`.** Apply 6.6: first `pane_route` with Rich, then Code, then Stream. Run `verify:code-ime` after Rich and Code, `verify:stream-pane` after Stream, then `verify:code-editor` and `test:workspace-host`. Delete the unused conversions and stream query helpers.
9. **`tests/gekko_image_codec/check.py`.** Apply 6.7. Run `verify:gekko-image-codec`.
10. **Check and task.** Write `tests/gekko_text_input/check.py`, following `tests/gekko_geometry/check.py` for layout. Build `ALLOWED` from the real matches and read each one before listing it. Add the task and the dependency. Run it.
11. **Count.** `git diff --numstat cfef559d -- odin`, without `*_test.odin`, `consumer`, `journey` and `smoke`. Deletions must exceed additions. If not, look for wrappers that only rename a Gekko call.
12. **All gate tasks**, in the gate's order: `test:composer`, `verify:composer`, `test:rich-editor`, `test:mac`, `verify:code-ime`, `verify:code-editor`, `verify:terminal-native`, `verify:stream-pane`, `verify:document-view`, `verify:gekko-geometry`, `test:workspace-host`, `verify:packages`, `verify:gekko-text-input`. Also `test:terminal-native`, `verify:viewer-source` and `verify:gekko-image-codec`, which the gate does not run.
13. **Record** in a new last section of this file: what changed from the design, line counts, each command with its exit status and log path, and every check that did not run or did not pass. Say again that no real input method and no visible window was used.

**If a site does not fit:** keep that site's code, add it to `ALLOWED` with the reason, add the missing API to section 8, and finish the others. Never copy or edit Gekko.

**Do not** delete a tracked file, change a submodule pin, rename or remove a mise task, edit a model or proof, or change an expected value other than the counters in 6.6.

## 11. Left open

- A real input method (Japanese, dead keys on a physical layout, press and hold) and a visible window. Someone has to try each pane by hand before release: compose, click another pane, and check that nothing is typed twice.
- `mac`: a mark that a *command* finishes is not discarded in the input method. Only blur and press do that. This is today's behaviour.
- The workspace's three responder hooks and eleven pointer hooks, until Gekko has the API in section 8.
- `mac` with Vim off now refuses text while its window is inactive. Whether the system's emoji and character palette takes key status from the window before it inserts was not checked. Try it by hand in every pane.
- Shared mapping of Command letters on non-Latin layouts.
- Removing `odin/mac/imageio/keys.odin`, which is the operator's step.
- `verify:document-pdf` is known to stop on Gekko `-vet` warnings, so it is not a check for step 3.

## 12. Implementation record

Implemented on base `cfef559d` with Gekko `20a58d6`. No vendor file, submodule pin or gate file changed. Nothing was committed. **No real input method and no visible window was used by a person.** The routed tests send selectors to views in windows that are never shown; `verify:composer`'s journey uses its own non-activating windows with synthetic events.

### Result per site

All five sites are on Gekko's route: `document_host/native`, `terminal/app`, `composer/native`, `rich_editor`, `mac`, and the three workspace panes (`workspace_host/text_route.odin`). The workspace keeps its replacement of `keyDown:`, `acceptsFirstResponder` and eleven pointer selectors and adds `performKeyEquivalent:` (section 8).

### Differences from this design

- `composer/native`: the old blur did not cancel the controller's preedit. An explicit blur now cancels it, as the blur table says. A refused focus grant does not cancel.
- `composer/native`: a repeated key equivalent is not filtered. The old code did not filter it either.
- `document_host/native`: the key hook keeps Option in the mask of keys it passes to the next responder, as before. The old non-AppKit selector names such as `selectLeft:` were dropped.
- `mac`: a cancel goes through `msync.native_command`, which keeps the old behaviour with and without a mark. `route_settled` refreshes the Vim status after every key delivery, not only flagged ones. The unused `vim_key_down` wrapper is gone.
- `workspace_host`: a cancel uses the Rich or Code cancel when a mark exists and the command path, with forwarding, when none does. A test token for `doCommandBySelector:` also admits the Cancel kind. A conversion failure is read from `session.last` when the delivery settles; if a later message of the same key event succeeds, that earlier allocation failure no longer fails the workspace.
- The workspace swap and conversion tests are the scenarios `late_text_after_pane_change` and `conversion_failure` in `tests/code_ime`, which drives real selectors. The consumer's offscreen stage has no bound view.
- `odin/mac/imageio/keys.odin` is not deleted, because the gate rejects a deleted tracked file. `tests/gekko_image_codec/check.py` no longer needs the directory. The operator can run `git rm odin/mac/imageio/keys.odin`.

### Changes to existing tests

- `tests/viewer_source/check.py`: the mutant anchor follows the new field (`a.client.surface`).
- `tests/code_ime`: the query counter is `[3]int`; two scenarios were added. `consumer/ime_lifetime.odin` expects `{8,2,1}`.
- `mac` native tests: the saved-table assertions are gone (Gekko `test_route_rules`); `act_*` calls became selector sends; `has_pending`, which no longer exists, became `have_metrics` as the refusal cause; each fixture puts its view in a never-ordered window.
- `rich_editor/window_test.odin` and `composer/native` query tests follow the new API with the same expected values.

### Line counts

`git diff --numstat cfef559d -- odin`, without tests, consumers, journeys and smoke: 1091 added, 2027 removed. The new untracked `workspace_host/text_route.odin` adds 216. Net: 1307 added, 2027 removed, **720 fewer production lines**.

### Commands

All ran with `mise run` (`--jobs 2` where given) in the foreground; a run over ten minutes was moved to the harness's background and waited for. Logs are in the run's notes directory, `logs/impl/`, under the task name with `:` written as `-`.

| Task | Exit |
| --- | --- |
| `test:composer` | 0 |
| `verify:composer` | 0 |
| `test:rich-editor` | 0 |
| `test:mac` | 0 |
| `verify:code-ime` | 0 |
| `verify:code-editor` | 0 |
| `verify:terminal-native` | 0 |
| `verify:stream-pane` | 0 |
| `verify:document-view` | 0 |
| `verify:gekko-geometry` | 0 |
| `test:workspace-host` | 0 |
| `verify:packages` | 0 |
| `verify:gekko-text-input` | 0 |
| `test:terminal-native` | 0 |
| `verify:viewer-source` | 0 |
| `verify:gekko-image-codec` | 0 |

Earlier failures, fixed before these runs: `verify:composer` (unused imports, then the blur change above reached a refused focus grant), `verify:packages` (two route tests imported MetalKit), and `verify:gekko-text-input` (its private copy left out fixtures the `mac` tests load).

`test:rich-editor`, `test:mac`, `verify:code-ime`, `verify:stream-pane` and `test:workspace-host` ran after the last production change in the packages they cover, and before the two-line import cleanup in the composer and terminal route tests. `verify:gekko-text-input`, `verify:composer`, `test:composer` and `test:terminal-native` compiled those tests after the cleanup.

### Not run

- A real input method or a visible window (section 11 lists what to try by hand).
- The full `mise run test`, and `verify:document-pdf`.
- No Lean or Quint model changed.

## Candidate coordinates after presentation

The [candidate follow slice](emaki-candidates-follow.md) moves Emaki's coordinate
invalidations to committed frames and service turns. The workspace Code, Rich,
and Stream clients, the standalone mac and rich editors, the terminal, the
composer, and the viewer's lent field share the same coordinator. Composer and
viewer moves without a frame remain open pending Gekko's window-move hook.
Diagram and Draw labels still lack a marked-text client. Bukko hosts that own
their own windows need to wire the coordinator themselves.
