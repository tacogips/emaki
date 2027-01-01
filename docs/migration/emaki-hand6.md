# Typing after a question, and Hop labels in a long file

Base: `670af305ce795fc06771306b6642d4d81e4977da`. This is the design for slice `emaki-hand6`.
Its input is the sixth check by hand in shown windows (notes: `hand6.md`, `shots/`).

Everything under "measured" was run offscreen for this design, on a scratch copy of the
sources. The prototype, its logs and its probes are in the notes folder under `prototype/`.
The production edits below follow `prototype/production.patch`. No production file or test in
the checkout was changed by the design.

## 1. Verified current gap

### Point 1: HandFile loses typing after a question

- All questions of the window are application-modal: `run_panel`
  (`odin/file_window/dialogs_darwin.odin:27`) and `native_confirm` (`:92`) call `runModal`.
- Nothing runs afterwards that returns the keyboard. The only `makeFirstResponder:` is at
  launch (`odin/file_window/host_darwin.odin:198`), and the only `makeKeyAndOrderFront:` is
  the line before it.
- Gekko's `dialogs.choose` does return it: `focus_leave` (`vendor/gekko/dialogs/native.odin`)
  makes the former key window key again when AppKit left none. HandFile may not import Gekko
  (`tests/file_window/check.py:225`) and has no equivalent.

Measured on a hidden window:

| Case | First responder afterwards | Next typed key |
|---|---|---|
| Quit, Close, New, Open, Save with a mark, question answered without a dialog | text view | arrives |
| The same Quit, but the question takes the first responder away | the window | lost, no text and no caret |
| Then `makeFirstResponder:` on the view | text view | arrives |

So the commands, the committed mark and `setEditable:` keep the focus. Row 2 shows the same
symptom as the hand check, and row 3 the same cure as its click.

**What is inferred:** whether the real alert costs the first responder, the key window or the
input context was not observed, because that needs a shown window. The repair restores all
three, so it does not depend on the answer.

### Every path, and which were right

| Window | Question | State before this slice |
|---|---|---|
| HandFile | discard (Quit, Close, New, Open), open panel, save panel, confirm open, confirm save, overwrite | **broken**, raw `runModal` |
| HandFile | save failure, load failure | right: only the status label changes, no dialog |
| HandFile | reload | does not exist in this window |
| HandFile | recovery offer and "not kept" question | key window right (Gekko), responder not ensured |
| HandCode (`odin/mac`) | recovery only (`recovery.odin:110`, `:125`) | right by code: Gekko `choose`, and the responder is never changed |
| Rich window and workspace Rich pane | image and video sheet (`odin/rich_tools/sheet`) | right: a window sheet. Three cancellations kept typing in an earlier hand run |
| Workspace, terminal, Composer | recovery only, or none | right by code, as HandCode |
| Diagram window | "Run JSON" (`odin/diagram_window/consumer.odin:565`) | **same defect**, raw `runModal` with a text field |
| Diagram window | recovery | right by code |
| Drawing window | unsaved drawing (`odin/drawing_window/close.odin:79`) | **same defect**, raw `runModal` |

"Right by code" means read, not checked in a shown window.

### Point 2: the Code pane is replaced by "Code badges rejected Busy"

The limit is the number of entries in the strip's text cache:
`TEXT_CACHE_MAX_ENTRIES :: 256` (`odin/strip_window/textcache.odin:18`).

1. Each label is one sprite, keyed by its whole text. All labels of a session differ.
2. Every sprite drawn in a frame is pinned by that frame's slot, so nothing can be evicted
   while the frame is composed.
3. At entry 257 `sprite_cache.plan` finds no victim and returns `.Busy`. The frame itself
   holds the cache, so waiting cannot help. No other frame is in flight.
4. `code_draw` sets `c.failed` (`odin/workspace_host/code.odin:255`), and the strip replaces
   the pane by the error (`odin/strip_window/compose.odin:421`).

It is not the badge atlas, a program slot, the byte budget or a buffer in flight.

Measured with the real drawing code (200 lines with 11 word starts each, same counts at
scale 1 and 2):

| Window, pane body | Rows | Entries without Hop | With Hop, base | With Hop, prototype |
|---|---|---|---|---|
| 400x300, 320x252 | 13 | 24 | 142, drawn | 55, drawn |
| 980x640, 490x592 | 30 | 41 | **256, Busy** | 79, drawn |
| 1600x1300, 800x1252 | 63 | 74 | **refused, status Ok** | 116, drawn |

At the failure the cache held 0.7 MB (scale 1) or 2.5 MB (scale 2) of its 32 MB.

**Why HandCode works:** it draws labels with the overlay of `odin/hop`, which has its own
sprites and allows `MAX_GLYPHS :: 8192` (`odin/hop/overlay.odin:29`).

Two more limits appeared:

- **Label length.** The Rust label policy makes rank `r` a run of `r / 25` letters `j` and
  one more letter. From about 400 visible targets a label exceeds
  `HOP_LABEL_BYTES :: 16` (`odin/code_editor/hop.odin:21`), and `hop_place_badges` returns
  false. That is row 3 of the table. The Stream has the same rule at 64 bytes.
- **Code without Hop.** A Rust file with many different tokens reaches 256 entries by
  itself: "Code rows rejected Busy" in a 1200x760 window, at both scales. With a larger
  limit it needs 271 entries there and 584 in a 1600x1300 window.

### Other places where one refused overlay replaces a pane

| Place | On refusal today | Decision |
|---|---|---|
| Code Hop labels, `workspace_host/code.odin:255` | pane error | repair |
| Document Hop labels, `workspace_host/document.odin:150` | pane error | repair |
| Stream Hop labels, `composer/native/history_overlay.odin:474` through `stream_pane.odin:139` | pane error | repair |
| Page bars of embedded PDFs, `workspace_host/document.odin:149` | pane error | repair |
| Vim status band, `workspace_host/code.odin:463` | pane error, through `c.failed` | repair |
| Column title, `strip_window/compose.odin:474` | **the whole window gets no frame** | repair |
| Lasso stroke and hits, `workspace_host/lasso.odin:544` | rectangles only, they never use the cache | leave |
| Pane toolbar, hint and Rich toolbar, `draw.odin:34`, `:106` | pane error | leave: at most about a dozen texts, drawn before the content, which could not be drawn either |

The column title was found with a squeezed cache: the title "Document" was refused with
"text cache Busy with no in-flight frame", and no pane appeared.

## 2. Rules

**After a question.** When a command of the window ends and the window stays open, the text
view is first responder, the window is key if the application is active and no other visible
window is, and the input context belongs to the view.

- The program never activates itself and never takes the keyboard from another window.
- If the application is inactive at that moment, the key window is restored on the first
  turn of the event loop in which it is active again.

**Labels.** The sprites needed for labels do not depend on how many labels are shown. A label
is drawn as runs of equal letters: `jjja` is `jjj` and `a`. At most 16 different runs of `j`
and 26 letters exist, so 42 sprites serve every frame. A label of more than 16 bytes shows
its first letters and `…`. Those are the next keys to press, and the label shrinks with each.

**A refused overlay.**

1. If earlier frames in flight hold part of the cache, the frame is deferred as today. The
   last frame stays on screen and the overlay is tried again when a slot completes.
2. Otherwise the overlay is taken back completely and the document stays. A Hop session ends
   and the pane's bar says "Hop labels could not be drawn". A page bar, status band or title
   is left out of that frame.

**Cache limit.** 4096 entries, with the 32 MB limit unchanged. The largest measured need is
584 per frame. The table of entries grows by an estimated 1 to 2 MB per window.

## 3. User journey

1. HandFile: type `のち` (marked), Command-Q, Cancel, type `のち` again. It appears after the
   first pair, without a click. The same holds after Escape, and after cancelling Open, Save
   As, the two path questions and the overwrite question.
2. HandEmaki, Code, `long.txt`: Escape, Command-J. Labels appear on all visible rows. A label
   letter jumps. The same in a narrow pane and in a pane of full screen height.
3. If labels cannot be drawn, the text stays, Hop ends and the bar says so. The next key
   removes the message.

## 4. Invariants

1. `restore` leaves the view as first responder in every case except `.Failed`.
2. `makeKeyWindow` is sent only if the application is active, the window is visible and no
   visible window is key.
3. `restore` runs only in phase Live, outside `busy`, and never while text is marked.
4. After `canvas_rollback` the list, the pins and the clip equal the mark, the canvas is
   usable, and every pin taken since the mark was released exactly once.
5. `canvas_rollback` refuses, unchanged, when a custom operation was added since the mark.
6. An overlay refusal never sets the pane's note and never counts as a refusal of the pane.
7. The distinct label sprites of a frame are at most 42 with the default keys.

No Lean or Quint is needed. The focus decision is a pure function of five values, and its
test covers all 48 combinations. The label split and the rollback are checked directly. No
state machine changes: the lifecycle of `file_window`, the strip's slots and the cache keep
their transitions, models and proofs.

## 5. Packages and API

### New package `odin/modal_focus`

Three hosts need the same rule, and one of them may not import Gekko. So the package binds
Foundation and AppKit only and imports no other Emaki package.

```odin
Key_Window :: enum u8 {None, Ours, Other}
Facts :: struct {active, visible: bool, key: Key_Window, responder, input: bool}
Outcome :: enum u8 {Ready, Waiting, Elsewhere, Failed}
Plan :: struct {make_key, seat: bool, outcome: Outcome}
plan :: proc(f: Facts) -> Plan                      // focus.odin, pure
restore :: proc(window, view: rawptr) -> Outcome    // focus_darwin.odin, main thread
```

Take both files and the test from `prototype/focus*.odin.txt`. They compile and their two
tests pass. This is a direct AppKit binding outside Gekko. It is justified because
`file_window` is an AppKit host without Gekko, and Gekko exports no such call (section 10).

### `odin/strip_window/canvas.odin`

```odin
Canvas_Mark :: struct {list: List_Mark, clip: Rect}
canvas_mark :: proc(c: ^Canvas) -> Canvas_Mark
canvas_rollback :: proc(c: ^Canvas, mark: Canvas_Mark) -> bool
canvas_contended :: proc(c: ^Canvas) -> bool
```

`canvas_contended` is true when the last status is `.Busy` and the cache holds more pins than
this canvas's own list. Then another slot is occupied, which is exactly the condition under
which `host_compose` returns `.Busy` and `host_begin_attempt` defers the frame.

### `odin/hop/session/label_runs.odin` (new)

```odin
LABEL_MORE :: "\u2026"
label_run :: proc(label: string) -> int               // bytes of the leading run of one scalar
label_write :: proc(buf: []u8, suffix: []rune) -> int // cut with LABEL_MORE when it does not fit
label_copy :: proc(buf: []u8, label: string) -> int   // the same rule for an encoded label
```

### `odin/composer/native/embedded.odin`

`Paint_Sink` gets two optional members. Without them a refused label fails the paint, as today.

```odin
	mark: proc(user: rawptr),         // remember the place before the labels
	undo: proc(user: rawptr) -> bool, // take the labels back, false to refuse the frame
```

### Ownership and failure

- `modal_focus` keeps nothing. The caller owns window and view through the call.
- A `Canvas_Mark` is a value. It is valid only for its canvas, in the same draw callback.
- `canvas_rollback` shrinks dynamic arrays with `resize`, which needs no memory.
- A failed allocation in `hop_place_badges` is an overlay refusal like any other.

## 6. Files

| File | Change |
|---|---|
| `odin/modal_focus/focus.odin`, `focus_darwin.odin`, `focus_darwin_test.odin` | new |
| `odin/file_window/focus_darwin.odin` | new: `restore_typing`, `restore_typing_later` |
| `odin/file_window/host_darwin.odin`, `drive_darwin.odin`, `recovery_darwin.odin` | calls |
| `odin/file_window/native_darwin.odin` | receives `disable_argument_opening`, so that `host_darwin.odin` stays under 1000 lines |
| `odin/drawing_window/host.odin`, `odin/diagram_window/consumer.odin` | restore after the question |
| `odin/strip_window/canvas.odin`, `compose.odin`, `textcache.odin` | rollback, title, limit |
| `odin/hop/session/label_runs.odin` and its test | new |
| `odin/code_editor/hop.odin` | label runs, cut labels |
| `odin/composer/native/history_overlay.odin`, `embedded.odin` | label runs, `mark` and `undo` |
| `odin/workspace_host/code.odin`, `document.odin`, `document_hop.odin`, `stream_pane.odin`, `pane.odin`, `native.odin`, `workspace.odin` | overlays and the note |
| `odin/workspace_host/title_busy_test.odin` | the uncontended case follows the new title rule (section 7) |
| `tests/hand6/check.py`, `tests/check_modes/controls_rule.py`, `mise.toml` | the task |
| `ODIN-PACKAGES.md`, `ODIN-PARITY.md` | package line, hand6 result in the rows of `code_editor.rs`, `stream_composer.rs` and the Tauri `main.rs` |

## 7. Acceptance tests

All run without a shown window, sound or clipboard. Those marked * must fail on the base.

| Package | Test | Expectation and where it comes from |
|---|---|---|
| `modal_focus` | `plan_table` | the rules of section 2 over all 48 facts |
| `modal_focus` | `restore_through_appkit` | real objects with replaced answers for `isActive`, `keyWindow`, `isVisible`: responder returned each time, `makeKeyWindow` sent once |
| `file_window` | `typing_after_question` * | for Quit, Close, New, Open (declined), Save As (cancelled panel, declined path, declined overwrite): mark `かな`, answer with a callback that first calls `makeFirstResponder:nil`, then send a real key event through `[window sendEvent:]`. The text grows by exactly that letter behind the word |
| `file_window` | `typing_waits_for_activation` * | with `isActive` false and no key window, a pump asks again until the application is active, then stops |
| `drawing_window` | `typing_after_unsaved_question` * | `h.ask` takes the responder and answers Cancel. The native view has it again |
| `diagram_window` | `typing_after_json_question` * | `c.ask` takes the responder. Checked for an answer and for Cancel |
| `hop/session` | `label_runs` | `jjja` is 3 and 1 bytes, a two-byte scalar stays whole, a cut label ends in `…`, never exceeds the buffer and is valid UTF-8 for every length from 0 to 200 |
| `workspace_host/consumer` | `hop_long_file_at_1x`, `_at_2x` * | see below |
| `workspace_host/consumer` | `dense_code_draws_at_1x`, `_at_2x` * | 200 Rust lines with different tokens, 1200x760 and 1600x1300: pane drawn, no refusal |
| `workspace_host/consumer` | `refused_labels_keep_the_document` * | see below, for Code, Document and Stream |
| `strip_window` | `overlay_rollback` | fill, text, mark, more of both, rollback: list lengths, pins per entry and clip equal the mark, drawing works again. A custom operation after the mark refuses |
| `workspace_host` | `title_alone_go` * | 64 byte cache, no other frame in flight: see "One existing test changes" |
| `workspace_host` | `title_alone_failed` | the title's sprite cannot be made (`.Failed`): the whole frame is still taken back |
| `strip_window` | `title_refusal_keeps_the_panes` * | a cache too small for one title still gives `.Go`, with the panes drawn |

**`hop_long_file`** uses windows of 400x300, 980x640 and 1600x1300 and the line
`0001 The quick brown fox jumps over the lazy dog. 日本語の行です。` 200 times. For every visible
row and every word start of the ASCII part whose label begins inside the body clip, the pixel
one point right of `shaped_x` and in the middle of the row is amber. Skip the word under the
caret. `shaped_x` measures the line with Gekko and does not use the label code. Also: no
refusal, the session is active, and Hop adds at most 42 cache entries.

**`refused_labels_keep_the_document`** takes a settled frame, then sets
`h.cache.limits.max_bytes` to the bytes in use, so that labels find no room. Do not change
`limits.capacity`: pointer checks use it. Expected: pane drawn, no pane refusal, no amber
pixel, body pixels equal to the settled frame, Hop ended, the note is the pane's, and after
completion no pin is left. Code and Stream end Hop in the refused frame. Document ends it at the
start of its next damaged draw (step 6.3), so there the test draws that frame before it checks
that Hop ended. A second part keeps one frame in flight and expects `.Defer`, a
live session, and labels after that frame completes.

**One existing test changes.** `strip_title_busy_rollback`
(`odin/workspace_host/title_busy_test.odin:64`, run by the gate task `test:workspace-host`) has two
cases. It fails with the prototype, because its second case requires the behaviour that section 2
removes:

- **`older == true`** has a frame in flight that holds the other half of a 128 byte cache. The
  refusal is contended, so the frame is deferred as before. Keep this case and every assertion in
  it. The loop over `older` and the `!older` branch go away.
- **`older == false`** has 64 bytes and no frame in flight. "Body" of the same frame fills the
  cache. Today "Title" discards the whole frame. Now only the title is left out. Replace this case
  by two tests:
  - `title_alone_go`: `.Go`, one draw, one pin and one custom operation in the list, the pane
    drawn, no discard. After encoding, `hits_ok` and `published` are true and nothing is deferred.
    After completion one ticket is completed, and no lease debt and no pin is left.
  - `title_alone_failed`: the text backend refuses "Title", which gives `.Failed`. It takes over the
    old assertions: `.Defer`, a valid discard, nothing encoded, and the retry only at the deadline.
    So the rollback of a whole frame without contention stays tested.

`prototype/title_uncontended_test.odin.txt` holds both new tests. `p.encoded` stays 0 in either
case, because these tests never run the encoder, so it does not tell the two apart.

Measured with the prototype, offscreen and with `-o:none`: both new tests,
`cold_composition_failure_sweep` and the other 161 tests of `workspace_host` pass. Only
`strip_title_busy_rollback` fails (`prototype/title_busy.log`). All 84
tests of `workspace_host/consumer` pass too.

All other existing tests stay as they are. With the prototype, all 90 tests of `strip_window`, all
10 of `code_editor`, the three mark tests of `file_window` and `hop_code_badges` at both
scales pass.

### Mutation controls

| Control | Change | Detected by |
|---|---|---|
| `question-keeps-keyboard` | `restore_typing` does not call `restore` | `typing_after_question` |
| `keyboard-stolen` | `p.make_key = f.key == .None` becomes `p.make_key = true` | `plan_table` |
| `whole-labels` | `n := hp.label_run(label)` becomes `n := len(label)` | `hop_long_file_at_1x` |
| `old-limit` | `4096` becomes `256` | `dense_code_draws_at_1x` |
| `labels-fail-pane` | the rollback in `code_draw` is not tried | `refused_labels_keep_the_document` |
| `title-drops-frame` | the title rollback in `host_compose` is not tried | `title_alone_go` |
| `rollback-leaks-pins` | `canvas_rollback` does not release the pins | `overlay_rollback` |

## 8. Task `verify:hand6`

```toml
[tasks."verify:hand6"]
description = "Verify typing after questions and Hop labels in long files, with refused overlays kept apart from the document"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python -B "$deps" odin/modal_focus --forbid vendor/gekko --forbid odin/file_window --forbid-tests-under odin
mise exec -- python -B "$deps" odin/file_window --collection emaki=odin --require odin/modal_focus --forbid vendor/gekko --forbid odin/recovery_host --forbid-tests-under odin
mise exec -- python -B tests/hand6/check.py "$RAVEN_RUN_DIR/hand6"
'''
```

Add `"verify:hand6"` after `"verify:hand5"` in `depends` of `[tasks.test]` (`mise.toml:433`).
`tests/hand6/check.py` has the form of `tests/hand5/check.py`: its own `SUITES` and `CONTROLS`,
`fault_controls.wanted("verify:hand6", table)`, and the runner of `tests/hand4/check.py`, which
bounds the workers and keeps every log. Test prefixes are the package names
(`emaki_modal_focus`, `emaki_workspace_host`, `file_window`, `emaki_drawing_window`, `emaki_diagram_window`,
`emaki_hop_session`, `main` for the consumer, `emaki_strip_window`). Add the file to
`CONTROL_FILES` in `tests/check_modes/controls_rule.py`.

## 9. Implementation steps

Write each test first and keep its failing log in the notes folder. Run the type check after
every edit. `prototype/production.patch` contains steps 2, 4, 5 and the Code part of 6, but not the move in
step 2.1, `label_copy`, or the note.

1. Add `odin/modal_focus` from the prototype. Rename nothing. Keep the reference to
   `NSApplicationMain`, which links AppKit.
2. `file_window`:
   1. Move `disable_argument_opening` to `native_darwin.odin`.
   2. Add `focus_darwin.odin` and the field `refocus: bool`.
   3. Call `restore_typing(w)` at the end of `run_command` after `show_outcome`, in
      `should_close` after `show_outcome` and before the early return of `may_close`, and in
      `file_recovery_offer` after `hooks.pick`. `w.busy` must be false at each call.
   4. Call `restore_typing_later(w)` first in `window_pump`, inside its pool.
   5. In `window_open`, make the view first responder for hidden windows too, so that tests
      start like a shown window.
3. Drawing and diagram:
   1. In `host_run_decision`, after `h.in_decision = false`, call
      `modal_focus.restore(h.native.window, h.native.view)` when both handles exist. It also
      runs after a test's `h.ask`, so a headless host with a hidden window can test it.
   2. In `consumer_prompt_json`, evaluate liveness once after `c.ask`. If live, restore in the
      same way. Then keep the present order of results: a cancelled question still answers
      `.Done`, also when the host died meanwhile.
   3. If a responder hook of these windows needs the guard, restore after `host_unwind`
      instead. Say so in the report.
4. `hop/session/label_runs.odin` with its test. In `hop_place_badges` replace the encoding
   loop by `label_write`. In `hop_paint_badges` draw run by run and advance `x` by the
   returned advance. The badge width stays the measured width of the whole label.
5. `strip_window`: the three canvas procedures, the limit, and the title. For the title, mark
   before `canvas_text`. If it fails with `.Busy` and is not contended, roll back and go on.
   Every other failure keeps its present path. In the same step change
   `strip_title_busy_rollback` and add the two tests of section 7. Show that `title_alone_go`
   fails before the change.
6. Workspace overlays. Use one private helper in `workspace_host`:

   ```odin
   // True when the overlay is gone and the document stands. False leaves the refusal to the host.
   overlay_withdrawn :: proc(c: ^sw.Canvas, mark: sw.Canvas_Mark) -> bool {
   	return !sw.canvas_contended(c) && sw.canvas_rollback(c, mark)
   }
   ```

   1. **Code.** Mark before `code_draw_badges`, only if the canvas is still usable. On
      refusal and withdrawal cancel `b.hop`, set the note, call `code_damage`. If not
      withdrawn, set `c.failed` and the pane note as today.
   2. **Vim status band.** Mark before `paint_vim_status`, and withdraw only if the canvas was still
      usable at the mark and failed in the band. `canvas_rollback` clears `c.failed`, so without
      this condition it would hide an earlier refusal of the rows.
   3. **Document.** Mark after `custom_submit`, before each of `draw_ranges` and
      `document_hop_paint`. Do not end the session inside the draw, because the pane's custom
      operation was already prepared. Set `b.doc_hop_refused`, set the note and ask for
      damage. At the start of the next `document_draw`, clear the flag and call
      `document_hop_end` before `custom_submit`.
   4. **Document labels.** Fill the badge with `label_copy` instead of `copy`, and measure
      `ce.badge_label(&badge)` instead of `label`, so that a cut label gets the width it is drawn in.
   5. **Stream.** `Stream_Paint` keeps a `Canvas_Mark`. `mark` stores it. `undo` uses
      `overlay_withdrawn`, sets the note and asks for damage.
7. `history_paint_over`: move the label loop to `history_paint_labels`. Use `label_write` with
   the present 64 bytes and draw runs, advancing by `text.font_measure` of each run. Around
   it: call `mark` if present. On failure return false unless `undo` exists and returns true.
   Then call `history_hop_end` and return true. Painting the stroke, replies and Vim parts
   keeps its failure path.
8. The note: `HOP_REFUSED :: "Hop labels could not be drawn"` and `ws.hop_note: u64`, a pane
   key like `save_note`. `clear_save_note` clears both and asks for damage if either was set.
   `paint_chrome` shows it with the same color and the same rule for narrow bars as the save
   note. The save note wins if both are set.
9. `tests/hand6/check.py`, the task, `CONTROL_FILES`, the two documents.
10. Run the changed packages' tests, `verify:hand6`, and `verify:hand6` once with
    `ODIN_CHECK_CONTROLS=1`, because its controls are new. Run the safety check against the
    base. Record commands, exit codes and logs in `implementation.md`.

## 10. Gekko gaps

1. **Restoring the keyboard.** `focus_enter` and `focus_leave` in `gekko/dialogs` are private.
   An exported `window.restore_keyboard(native) -> Outcome` with the rule of section 2 would
   replace the use in the drawing and diagram windows.
2. **A question with a text field**, and one whose first button is both default and Escape.
   With them the two raw `NSAlert` uses could move to `gekko/dialogs`.
3. Bukko was not read for this design. If its windows use raw alerts, they have the same
   defect, and `modal_focus` belongs in Gekko.

## 11. Left open

- **By hand, HandFile:** the journey of section 3 with real Kana Typing, by Cancel, Escape and
  click, after each panel, and after switching to another application during the question.
  Only this confirms the inferred part of point 1.
- **By hand, drawing and diagram windows:** typing and shortcuts after Cancel.
- **By hand, HandEmaki:** jump to a label in `long.txt`, which the sixth check could not do.
- **Content beyond the limit.** A frame that needs more than 4096 different texts or 32 MB
  still replaces that pane by an error, since its text cannot be drawn completely.
- **Speed of Hop in very tall panes.** One offscreen frame with up to 690 labels took 0.3 to
  0.4 s in an unoptimized build, including the readback. An optimized build was not measured.
