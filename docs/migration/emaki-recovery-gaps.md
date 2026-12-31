# Recovery: cases where work is still lost or not given back

Slice `emaki-recovery-gaps`, base `aa424c00`, designed 2027-01-01. It continues [emaki-recovery.md](emaki-recovery.md). Terms, invariants (K1 to M1) and package rules of that document stay valid. Line numbers are those of the base.

## 1. Evidence and causes

Source of the reports: `hand3.md` in the notes of this slice. The causes below were found by reading the code. No failing test was run for this design; section 9 names the test that must fail first for each cause. Only the Quint model was run (section 7).

| # | Report | Cause | Place |
|---|---|---|---|
| 1 | Restore in Rich answers "will be offered the next time" | `workspace_generation` takes `b.panel.generation` for Rich. That is a paint counter. `configure` raises it for every change of viewport or focus (`bump`, then `visual_damage`), so a visible Rich pane always looks edited. After the user pressed Restore, `recovery_offer_untitled` compares it with `p.opened`, sets `DEFERRED` and drops the choice | `odin/workspace_host/recovery.odin:55`, `:199`; `odin/rich_editor/layout.odin:77`; `panel.odin:446` |
| 1a | Same counter, movie in Rich | A playing movie calls `visual_damage` for its frames (`service_media`). The keeper then copies the whole document every 750 ms | `odin/rich_editor/panel.odin:285` |
| 1b | Movie in Rich, spurious copy | `rich_configure` inserts the element of `--video` after the stored body was bound. The untouched pane therefore counts as unsaved work | `odin/workspace_host/rich.odin`, "One insertion for the pane lifetime" |
| 1c | Code and Stream | Their counters change with text and marks only, so there is no false delay. Both still throw the choice away if the user typed before the question. A Code pane with a file is then not asked at all | `recovery.odin:199`, `:222`; `odin/recovery_host/host_darwin.odin:197` |
| 2 | Diagram and Draw lose changes | `workspace_recovery_bind` skips every kind except Code, Rich and Stream; `panes` has three slots | `recovery.odin:34`, `:142` |
| 2a | A label being typed | It lives in `Controller.draft` and enters the document with Return. The standalone diagram window loses it too | `odin/diagram_input/types.odin:254`; `odin/diagram_window/recovery.odin:22` |
| 3 | No recovery folder in an empty home | `user_config` makes `$HOME/Library/Application Support` the base. `directory` requires the base to exist and answers `.Root` | `odin/recovery_host/host_darwin.odin:42`; `odin/recovery/files_darwin.odin`, `directory` |
| 4 | HandEditor loses text | `examples/rich_editor` has no recovery and its README says so, near the end | `examples/rich_editor/README.md` |
| 5 | Command-S leaves the file unchanged | The workspace has no save. `Config.code_path` only names the recovery record. `map_keystroke` knows no Command-S, so the key is unhandled and nothing is said | `odin/code_input/keymap.odin:69`; `odin/workspace_host/events.odin`, `code_key` |
| 5a | `:w` in the Code pane | Same silence. `code_modal` acts on `.Format` and drops `.Save`, `.Read_Only` and `.Unsupported` | `odin/workspace_host/events.odin:252` |

## 2. User journey

1. Restore works from every pane. The user is asked once and the copy appears at once.
2. If the program already holds newer work in that pane, that work is first put into its own copy. Then the chosen copy appears. The replaced work is offered at the next start. In Code, Stream and Diagram, Undo also leads back to it.
3. If the user is composing text, dragging, or typing a diagram label, Restore waits for the end of that input. The title says "The recovery copy opens as soon as the current input is finished." Nothing is asked again.
4. If the disk refuses the copy of the newer work, the title says so, as today. The chosen Restore stays waiting and runs when the disk accepts writes again.
5. A new stroke, a changed label and a label that is still being typed come back after a forced end, also in the workspace.
6. A new home folder needs no preparation.
7. Command-S or `:w` in the workspace shows in the header of the focused pane: "Not saved: this window does not write files". The next key removes it.

## 3. Decisions

**Waiting instead of comparing with the start.** The workspace no longer asks "has this pane changed since it was opened". The rule is: a document may be replaced when the pane's own work is unchanged or in a record. This is what the keeper already knows. It also covers Rich and Draw, whose Undo starts empty after Restore.

**A label being typed is work.** Yes, in the workspace and in the standalone window. The user sees the characters on the canvas, may type a long label before Return, and K1 promises everything typed up to 2 seconds ago. The copy holds the document as if the label had been accepted, as marked text of the editors becomes ordinary text. Nothing in the live session changes, and Escape still discards the draft: the next copy then no longer contains it. A label that was opened but not changed is no work.

**A stroke whose button is still down** stays out of the copy, as in the drawing window and in Rich.

**The example rich editor keeps no copy.** It would need more than the guard. `run_chrome_window` owns the window hooks and exposes no start, close request or timer to the client. `load_document` refuses while `p.adapters != 0`, which holds for the whole window run. That is new public API in `odin/rich_editor` for an example whose purpose is to show the panel. Its README states the limit at the top.

**The workspace does not save.** Evidence: no write path exists in `odin/workspace_host`, `Config` has no save callback, `emaki-recovery.md` section 1.1 records "Has no save", and the FILE argument is read once into a buffer. A real save would need the guarded writer, its conflict questions and a dirty state. That is a feature of its own and not a repair. So the program says that it did not save.

**Untitled drawings are shared by kind.** The Draw pane uses the kind `drawing` without a file. The demo of the drawing window does too, so each may offer the other's copy. This already holds for text. The Draw pane refuses a body that it cannot show completely (section 5.4), and then the record stays.

## 4. Invariants

| Name | Statement |
|---|---|
| W1 | After the user chose Restore, only three things end the wait: the copy is shown, the copy cannot be read into the pane (said in the title), or the program ends. No second question |
| W2 | A Restore never replaces work that is neither stored nor in a record |
| W3 | A waiting Restore changes neither its record nor the pane. If the program ends, the record is offered again |
| W4 | Focus, viewport, scrolling, painting and movie frames never count as a change of a document |
| W5 | A waiting Restore ends no composition, no drag and no label draft in any pane |
| D1 | Draw and Diagram satisfy K1, K2, P1 to P3 and R1 |
| D2 | A typed label is in the copy exactly as Return would have stored it. Capturing it changes neither draft, session nor history |
| H1 | Folders are created only below the resolved home folder, each with mode 0700. The home folder itself is never created |
| H2 | No component below the home folder may be a link, belong to another user or be writable by others |
| N1 | A save request that writes nothing is answered in the focused pane. No text claims a save |

K1 must be stated for five owners: 750 + 5 x 200 = 1,750 ms in the worst case, which leaves 250 ms for encoding and writing. This needs five panes that change within one second and one slow copy per tick. Normally `tick` serves several owners in one turn.

## 5. Packages and API

```
odin/recovery          + may_replace, owner_settled
odin/recovery_host     user_config from the home folder, two texts
odin/rich_editor       + content_stamp
odin/drawing           + revision
odin/diagram_input     + work_doc, Draft.edits
odin/diagram_recovery  new: stamp, snapshot, restore for both diagram hosts
   ^ odin/diagram_window   ^ odin/workspace_host
```

`odin/diagram_recovery` imports `diagram_edit`, `diagram_input`, `diagram_io` and `recovery` only. No new AppKit, Metal or system binding is added.

### 5.1 `odin/recovery/keeper.odin`

```odin
// The document of an owner may be replaced: its present state is stored or in a record.
may_replace :: proc "contextless" (status: Status, captured, current: u64) -> bool {
	return captured == current && (status == .Clean || status == .Kept)
}
owner_settled :: proc(k: ^Keeper, id: Owner_Id) -> bool // state(k, i) and the owner's generation; false for an unknown id
```

`owner_adopt` needs no change. The worker then points at the restored record, and the record of the replaced work stays under this program's lease until the program ends.

### 5.2 `odin/recovery_host`

```odin
USER_BELOW :: "Library/Application Support/Emaki/recovery"
WAITING    :: "The recovery copy opens as soon as the current input is finished."
```

`user_config` reads HOME, refuses a value that does not start with `/`, resolves it with `posix.realpath` into the caller's buffer and returns `{base = home, below = USER_BELOW}`. The caller's buffers have 4,096 bytes; refuse one smaller than `posix.PATH_MAX`. If HOME is missing or cannot be resolved it returns `{below = USER_BELOW}, false`, which leaves `.Root` in the status as today.

`directory` in `files_darwin.odin` stays as it is. It already creates each component of `below` with 0700 and applies H2 to each. The absolute path of existing records does not change.

- HOME itself may be a link. It is the trusted base, and resolving it keeps such accounts working.
- `Library` and `Application Support` were trusted before and are now checked. An account whose `Library` is writable by others, or a link, now gets "Recovery copy not kept" with the reason. This is intended: whoever can write there can replace the recovery folder.

`odin/workspace_host/native.odin:51` compares with the literal `"Emaki/recovery"`. It must use `rh.USER_BELOW`.

### 5.3 `odin/rich_editor`, `odin/drawing`

```odin
// Equal stamps mean equal committed text, drawings and marked text since the last look.
Content_Stamp :: struct {revision, preview, serial, document, edits: u64, active: bool}
content_stamp :: proc(p: ^Panel) -> Content_Stamp
```

| Field | Source |
|---|---|
| `revision` | `rc.revision(&p.cmds)` |
| `preview`, `active`, `serial` | as in `observe`: `rc.revision(&p.preview)` while composing, `p.comp.active`, `p.serial` |
| `document` | `p.blocks.document`, 0 without blocks |
| `edits` | new `Blocks.edits: u64`, raised in `canvas_publish` for every change |

**Do not use `Blocks.changes`.** `canvas_publish` raises it only for the first change of each drawing (`canvas.odin`), so a second stroke would be missed.

`odin/drawing`: `Store.revision: u64`, raised by each successful `add_shape`, `delete_shape`, `clear`, `undo` and `redo`, and `revision :: proc "contextless" (c: ^Canvas_Doc) -> u64`. `history_depths` is not enough: undo followed by another shape gives the same depths with other content.

A restored document may start at revision 0 again. This is safe because `owner_adopt` asks for the generation directly after the replacement, and the host counts each difference between two looks.

### 5.4 The Draw pane, `odin/workspace_host/recovery_canvas.odin` (new)

- **Stamp**: `drawing.revision(&b.doc)` and `b.doc.camera`. The camera is part of the saved bytes, as in the drawing window.
- **Capture**, main thread: `drawing.canvas_restore` into an owned `Canvas_Doc` with the id, title, camera and `drawing.shapes` of `b.doc`. `.Later` unless `b.draw_ready`.
- **Encode**, worker: `rich_codec.encode` of a `Doc_View` with `doc_format = "rich"` and that one canvas. Release destroys the copy.
- **Restore** `draw_restore(b, body) -> bool`. All that can fail comes first:
  1. `rich_codec.decode`. Refuse unless there is exactly one canvas, `text` is empty and there are no spans, blocks or elements.
  2. `canvas_restore` into `next` with the pane's own key and title, and the camera and shapes of the body.
  3. Copy `tool`, `active_color` and `stroke_width` from `b.doc`.
  4. Check `next` with `drawing_input.init` on a temporary controller and destroy that controller. `init` allocates nothing and only checks values.
  5. Exchange: remember bounds and `counter` of `b.ctrl`, destroy it, move `next` into `b.doc`, destroy the old document, `init` the controller on `&b.doc`, set `counter` and dispatch `Set_Bounds`. Step 4 makes this `init` infallible, so a refusal here is an `assert`.

  Undo starts empty, as in the drawing window.

### 5.5 Diagram

`odin/diagram_input/work.odin` (new):

```odin
// An owned copy of the live document that contains the label being typed, as Return would
// store it. Neither the session, the draft nor the history changes. edit.doc_destroy.
work_doc :: proc(c: ^Controller, s: ^edit.Session, out: ^edit.Owned_Doc, allocator: mem.Allocator) -> Status
```

It clones with `edit.doc_clone`. With an active draft it finds the element or connector by `draft.id` in the clone and sets the label from `draft.text` with the clone's region allocator, using `with_label` for elements. It leaves the document alone if the target is missing or locked, or if the text equals the present label, where a missing label equals `""`. Without the last rule, merely opening an empty label would create a record.

`Draft` gets `edits: u64`, raised by `draft_text_input` when it appends and by `draft_backspace` when it removes.

`odin/diagram_recovery/diagram_recovery.odin` (new, `#+build darwin`):

```odin
Stamp :: struct {generation, draft, edits: u64} // draft: serial of the open label, 0 without one
stamp    :: proc(c: ^input.Controller, s: ^edit.Session) -> Stamp
snapshot :: proc(c: ^input.Controller, s: ^edit.Session, generation: u64, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture
restore  :: proc(s: ^edit.Session, body: string, allocator: runtime.Allocator) -> bool
```

- `snapshot` puts a heap `edit.Owned_Doc` from `work_doc` into `data`. The worker runs `codec.serialize_doc_jsonl`; release destroys the document. A failed `work_doc` gives `.Failed` and frees everything.
- `restore` is the present body of `diagram_restore` without the host: parse, `catalog_validate_doc`, `replace_document`. It is one undo step.

`odin/diagram_window/recovery.odin` uses all three. Remove `bytes`, `encoded` and `host_recovery_clean`; `host.odin:650` calls `canon_equal`. The host counts stamp differences like the workspace. `diagram_restore` keeps its name and its signature, because tests call it.

One trap: after a save with an open label the generation would equal the saved one, and the label would have no copy. `diagram_recovery_saved` therefore clears the remembered stamp after `owner_saved` when `h.ctrl.draft.active` (use the host's real controller field), so the next look counts a change.

### 5.6 The workspace, `odin/workspace_host/recovery.odin`

```odin
Pane_Stamp :: union {Text_Stamp, re.Content_Stamp, Draw_Stamp, dr.Stamp} // compared as a whole
Recovery_Pane :: struct {ws, index, key, id, generation, opened: u64, stamp: Pane_Stamp, pending: recovery.Record}
```

- `panes` and the local `sets` get length 5. `workspace_recovery_bind` adds `.Draw` (`KIND_DRAWING`) and `.Diagram` (`KIND_DIAGRAM`), both without a path. `workspace_capture` adds the two cases.
- `Text_Stamp :: struct {revision, projection: u64}` keeps today's sources of Code and Stream.
- **Offer.** `recovery_offer_untitled` stores the chosen record in `p.pending` without looking at `opened`. The call of `rh.pick` for Code passes `unchanged = true`. Neither sets `ime_pending_detach`.
- **Ready.**

  ```odin
  recovery_ready :: proc(ws: ^Workspace, p: ^Recovery_Pane) -> bool
  ```

  True if `recovery.owner_settled`, `!composing(ws)`, `ws.st.held == 0`, and for the pane `gesture.route == .None`, no `graph.drafting`, no `text_pinned` for the three text kinds.
- **Tick**, after the offer: for each pane with a pending record, if it is ready set `ws.ime_pending_detach`, else remember that something waits. Then as today `service_text_client` and `recovery.tick`. Set the message `WAITING` while something waits. Clear it only if the message is still `WAITING`.
- **Apply.** `recovery_apply` skips a pane that is not ready and does **not** set `ime_pending_detach` for it. Otherwise the text client would stay detached and swallow the user's typing while the disk is full. The existing busy paths keep their behaviour. Add the Draw and Diagram cases; both damage the host as the others do.
- The test must sit in both places. A detach can cancel a mark and thereby change the generation, so a pane that was ready in the tick may not be ready in the apply. The next tick then tries again.
- **Movie** (1b): in `rich_configure`, note before `video_insert` whether `workspace_generation(p) == p.opened`. After a successful insertion of an untouched pane, capture it, call `owner_saved` with the same key and set `p.opened`. A pane that was edited or restored before keeps its record and counts the insertion as a change. This is the only remaining use of `opened`.

### 5.7 Save requests

- `NOT_SAVED :: "Not saved: this window does not write files"` and `Workspace.save_note: u64`, the key of the pane that shows it, 0 for none.
- `save_refused(ws)` sets it for the pane with `dec.focus(&ws.st)` and damages the host. False without a focused pane.
- `workspace_key`: keep the result of `sw.host_key`. If the key was not handled and is a Down of `s` with Command, or Command and Shift, apart from Caps Lock, call `save_refused` and return its result. In the branch that returns early for a composition do the same before returning false; this touches no text. Read the letter as `code_shortcut` does (`ev.shortcut`, else `rune_for_code`). A pane that handles the key itself keeps it.
- `code_modal`: `.Save` calls `save_refused`. `.Read_Only` and `.Unsupported`, for example `:wq`, put `vr.dispatch_message` into `b.format_note` with `format_note_len` and `format_rev`, which `paint_chrome` already shows.
- Any other Down clears `save_note`, as does focus on another pane.
- `paint_chrome`: the note replaces the hint with the warning colour of the format note, and is drawn also below 200 points of width.
- Usage text of the workspace program: add the line `FILE is read once. The workspace never writes it.`

## 6. Ownership and failure

| Object | Owner |
|---|---|
| Snapshot data of Draw and Diagram | the snapshot; released once, by the worker or by whoever discards it. Holds no pointer into the pane |
| `p.pending` | the workspace, from the answer until apply, `workspace_recovery_destroy` or a dead pane |
| `next` in `draw_restore` | the procedure until the exchange, then the pane |

| Failure | Result |
|---|---|
| Copy of the newer work refused (disk, lock, limit) | Pane unchanged, Restore waits, reason in the title, tried again every 750 ms |
| Body cannot be shown | `RESTORE_FAILED`, pane and record unchanged, offered at the next start |
| Allocation fails in a capture | `.Failed`, partial copies freed, tried again |
| Another program replaced or removed the chosen record while it waited | The content was already read and is shown. The next change writes a new record (P2, `waitRaceTest`) |
| Program ends while Restore waits | Own work is in its record or its failure is shown (K2). The chosen record is untouched |
| Home folder missing, relative, or a component unsafe | No folder is created there, "not kept" with a reason, tried again with every job |

## 7. Model

**Lean: none.** The only arithmetic is the sum in section 4.

**Quint: `odin/recovery/recovery.qnt` is extended.** The checked text is `recovery.qnt` in the notes of this slice. Take it over unchanged. It adds to the present model:

| Addition | Meaning |
|---|---|
| `want`, `wantBody`, `wantStamp` in `Proc` | the chosen record, already read |
| `choose(p, name)` | Restore was pressed, also with own changes |
| `canApply(p)`, `apply(p)` | runs when the program is idle and `settled`: not failed, and unchanged or kept |
| `overwritten`, part of `safe` | a Restore replaced work that no record held (W2) |
| `WAITS` | the rule itself, as `LOCKED` for the lock |

Results of 2027-01-01:

| Run | Result |
|---|---|
| 13 scenarios, 8 old and 5 new | pass |
| `safe`, 10,000 random runs of up to 40 steps | no violation |
| Witness `noWait` | violated, so waiting states are reached |
| `WAITS = false` | `waitTest` and `waitFailedTest` fail, and the simulation violates `safe` |
| Exhaustive check | **open**, not tried. The smaller model had no verdict after 170 s |

New scenarios: `waitTest`, `waitFailedTest`, `waitKilledTest`, `waitEndedTest`, `waitRaceTest`. Set `min_runs` to 13 and add the names in `scripts/formal_parts.json`. `raven.json` needs no change.

The model leaves out compositions, drags, focus and the text client. W5 has ordinary tests.

**Replay, `odin/recovery/replay/main.odin`.** Add the three fields to `Proc` and `overwritten` to `State` and `Expected`, and decode and compare them.

- `choose`: `find` as in `restore`, but store the ref and the parsed body as wanted. The document, `p.ref` and the files stay as they are.
- `apply`: build the `recovery.Status` from the replay state in this order: compared gives Pending, failed gives Failed, `buf == stored` gives Clean, `done == buf` gives Kept, else Pending. Refuse the step unless `recovery.may_replace` accepts it, with `captured` 1 or 0 and `current` 1 for "the present body was the last one looked at". So the replay runs the production rule. Then take over ref, stamp and body, set `done` to 0, and set `overwritten` if the replaced changed body is in no file.

## 8. Files

New: `odin/diagram_recovery/diagram_recovery.odin` and its test, `odin/diagram_input/work.odin`, `odin/workspace_host/recovery_canvas.odin`, `odin/workspace_host/recovery_gaps_test.odin`, `tests/recovery_gaps/check.py`.

Changed: `odin/recovery/{keeper,keeper_test}.odin`, `odin/recovery/recovery.qnt`, `odin/recovery/replay/{main,replay_test}.odin`, `odin/recovery_host/{host_darwin,words,host_test}.odin`, `odin/rich_editor/{blocks,canvas}.odin` and one test, `odin/drawing/drawing.odin` and one test, `odin/diagram_input/{types,gesture}.odin`, `odin/diagram_window/{recovery,host}.odin` and its recovery test, `odin/workspace_host/{recovery,native,events,pane,rich,workspace}.odin`, `odin/workspace_host/draft_recovery_test.odin`, `odin/workspace_host/consumer/main.odin` (usage text), `examples/rich_editor/README.md`, `docs/migration/emaki-recovery.md`, `mise.toml`, `scripts/formal_parts.json`, `tests/check_modes/controls_rule.py`.

Not touched: `odin/composer`, the ends of compositions, `vendor/`.

## 9. Acceptance

All folders are private and temporary. No shown window, sound or clipboard. "First" marks a test that must be written and seen failing on the base before the repair; keep its log in the notes. Tests drive a workspace without a window by repeating `workspace_recovery_tick(&ws, now)` and `recovery_apply(&ws)` with a limit of 5 s.

| # | Test | Expected |
|---|---|---|
| G1, first | `restore_from_visible_rich`: an ended store holds a Rich record with the text `aé日`. Configure the panel with focus, as the window does, then call `recovery_offer_untitled` with an `ask` that answers Restore | Text `aé日`, asked once, message never `DEFERRED`, record file unchanged byte for byte |
| G2 | `restore_from_every_pane`: records for all five kinds, focus in turn on each pane | All five documents equal the written-out content, focus unchanged, asked once each time |
| G3 | `restore_keeps_newer_work`: type `eigenes` in Code, Stream and Rich before the question, then Restore | The copy is shown. Afterwards the folder holds the copy and a record with `eigenes` for each pane. Undo in Code and Stream shows `eigenes` |
| G4 | `restore_waits_for_the_disk`: as G3 with `keeper.fault = .No_Space` | Own text stays, title names the reason, typing still reaches the pane. After the fault ends the copy appears. Asked once |
| G5 | `restore_waits_for_input`: a mark in Stream while Rich waits; an active canvas gesture in Draw; an open label in Diagram | Mark, gesture and label unchanged while waiting. The copy appears after their end |
| G6 | `content_stamp_counts_content_only` in `rich_editor` | Unchanged by focus, resize, scroll and `Invalidate`. Changed by insert, undo, first mark, second mark of the same length, cancel, first **and second** stroke in one drawing |
| G7, first | `canvas_recovery_process` as a child, killed 2 s after `RECOVERY_READY`: a pen stroke from (10, 20) to (60, 80) in Draw; in Diagram, whose `diagram_ops` add a single element labelled `Start`, a double click on it and the text `abc123` without Return | `check.py` reads both records with its own JSON reader: four shapes in one canvas, the last one freehand with those end points; one element with the label `Startabc123` |
| G8 | `restore_canvas_panes` with the records of G7 | Shapes and label shown, tool, colour and width of Draw kept, a new stroke works and gets a new shape id. Diagram Undo shows `Start` |
| G9 | `draw_refuses_foreign_body`: two canvases; text beside the canvas; broken JSON; allocation failure at each step | Pane unchanged, no leak, record stays |
| G10 | `label_is_work` in `diagram_recovery`: open without typing; type; Backspace to the old text; Escape; element and connector | Equal to the plain document; contains the label; equal again; equal again. With a typed label the bytes equal the document after Return. Session generation, undo depth and draft are unchanged by each capture |
| G11, first | Standalone diagram window: type a label, flush; then save while the label is open | Record with the label; after the save again a record with the label |
| G12, first | `user_folder_process` as a child with umask 0 and a private HOME without `Library` | `check.py` finds `Library`, `Application Support`, `Emaki` and `recovery`, each 0700, and a record 0600 |
| G13 | The same with: `Library` a link to an outside folder; `Application Support` such a link; `Library` with mode 0777; HOME missing; HOME relative; HOME a link to a real home | Refused and the outside folder stays empty, for the first three; nothing created, for the next two; kept in the target, for the last |
| G14, first | `save_request_is_answered`: a Code pane with a temporary file, Command-S through `workspace_key`; `:w` and `:wq` in Vim mode; Command-S in Draw and during a mark | Handled. Note in the focused pane, gone after the next key. File bytes and modification time unchanged. The mark stays |
| G15 | `movie_insertion_is_no_work`: untouched Rich pane after the insertion; pane edited before it | No record; record kept |
| G16 | `keeper_continuous_typing` with 1, 3 and 5 owners | Never older than 2,000 ms on the fake clock |
| G17 | The existing suites of `verify:recovery` | Pass. `workspace_restore_without_taking_focus` first waits until its owners are settled |

Fault controls. Each must build and fail in the named test:

| Control | Change | Must fail |
|---|---|---|
| `paint-counter` | `content_stamp` takes `revision` from `p.generation` | G6 |
| `restore-over-own-work` | `may_replace` returns true for every status | G3 |
| `first-stroke-only` | `Blocks.edits` is raised only where `changes` is | G6 |
| `label-not-kept` | `work_doc` ignores the draft | G10 |
| `outside-home` | `user_config` uses `Library/Application Support` as its base again | G12 |
| `save-silent` | `workspace_key` returns the result of `host_key` directly | G14 |

## 10. The task `verify:recovery-gaps`

```toml
[tasks."verify:recovery-gaps"]
description = "Verify waiting Restore, the canvas panes, typed labels, the recovery folder of a new home and answered save requests"
depends = ["builds:prepare", "build:port-raven"]
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python -B "$deps" odin/diagram_recovery --require odin/recovery --require odin/diagram_input --forbid odin/recovery_host --forbid odin/diagram_window --forbid odin/workspace_host --forbid-tests-under odin
mise exec -- python -B tests/recovery_gaps/check.py "$RAVEN_RUN_DIR/recovery-gaps"
'''
```

Add `"verify:recovery-gaps"` to `depends` of `[tasks.test]` after `"verify:recovery"`, and `"tests/recovery_gaps/check.py": "verify:recovery-gaps"` to `CONTROL_FILES`.

`tests/recovery_gaps/check.py` loads `tests/recovery/check.py` with `importlib` and uses its `build`, `run`, `test`, `environment`, `read_records` and `controls` by replacing that module's `SUITES`. It takes its modes from `check_modes.modes()` and asks `fault_controls.wanted("verify:recovery-gaps", ...)`. Suites: `odin/recovery_host`, `odin/rich_editor`, `odin/diagram_recovery`, `odin/diagram_window`, `odin/workspace_host`. Each is built once and tests are selected at run time. G12 and G13 need their own runner, because `home_empty` forbids what they check. Independent suites run side by side through `check_jobs`.

The model and its replay are not run here. `verify:formal` runs them once, and `verify:recovery` checks that they are covered. G16 stays in `verify:recovery`. The two recovery tasks build three packages twice; measure this and report it if either exceeds 5 minutes.

## 11. Implementation instructions

Read the safety guide first. After every edit run the slice's type check. Build only what is then run.

1. **Model.** Copy `recovery.qnt` from the notes to `odin/recovery/`. Update `scripts/formal_parts.json`. Extend the replay as in section 7, with one test that a wrong `want` is reported. Add `may_replace` and `owner_settled`. Run `bin/raven verify odin/recovery` and keep its log.
2. **Failing tests.** Write G1, G7, G12, G14 and G11 against the base. G1, G7 and G12 compile there without new procedures. For G14 and G11 test the visible result. Run them, keep the failing logs, then repair.
3. **Home folder.** Section 5.2, and `USER_BELOW` in `native.odin:51`. G12, G13. Check by search that no other place holds the literal `Emaki/recovery` except `store_test.odin`, which names its own folder.
4. **Counters.** `Blocks.edits`, `content_stamp`, `drawing.revision`, `Draft.edits`. G6 and one test for `drawing.revision` with add, undo, another add.
5. **Diagram.** `work_doc`, `odin/diagram_recovery`, then move the standalone window to it. G10, G11, and `diagram_restore_undo_and_redo` unchanged.
6. **Workspace.** First stamps, `recovery_ready`, offer, tick and apply for the three present kinds: G1 to G5, G17. Then Draw and Diagram: G2 with five kinds, G7 to G9. Then the movie: G15.
7. **Save requests.** Section 5.7. G14.
8. **Documents.** `examples/rich_editor/README.md`: directly after the first paragraph, "**This example keeps no recovery copy.** Closing the window, a crash or a forced end loses everything since the last saved copy." and that the programs with recovery are the code editor, the file window, the drawing and diagram windows and the workspace. `emaki-recovery.md`: K1 for five owners in section 3, the panes in section 7, the runs in section 9, and remove the closed entries from section 12 with a link here.
9. **Task.** Section 10. Run it once with `ODIN_CHECK_CONTROLS=1`. The anchors of `tests/recovery/check.py` must still match; `fault_controls.wanted` reports a broken one at the start.
10. **Checks of this part**: `verify:recovery`, `verify:recovery-gaps`, `test:workspace-host`, `test:rich-editor`, `verify:packages`, `verify:safety`, `verify:check-modes`, `verify:suite-tasks`. Because shared code changed also `test:drawing`, `test:drawing-window`, `test:diagram-input`, `test:diagram-window`. `mise run test` is left for the merge.

If the work must be cut, finish 1 to 4 and 6. Report what is missing.

## 12. Gekko gaps

None. The slice needs no new primitive. The entries in `emaki-recovery.md` section 11 stay. No new duplication between Emaki and Bukko was found; Bukko's `odin/draft_recovery` still duplicates the store.

## 13. Left open

- Saving from the workspace.
- A recovery copy in the example rich editor, and `odin/source_editor`.
- The standalone windows of code, file, drawing and diagram keep `unchanged` in `pick`. Their counters follow content, so there is no false delay. If the user types in the first 200 ms, the copy is still offered only at the next opening. No choice of the user is dropped, because no question was asked.
- A stroke whose button is still down.
- A Restore that waits behind a disk that never accepts writes. The copy stays and is offered again.
- The exhaustive verdict of the model.
- A hand check in shown windows: Restore with the start in Rich, a stroke and a label after a forced end, the save note in a narrow pane.
