# Drawings and the Stream as in Rust (`emaki-rest-panes`)
Rust is the reference (`main:crates/emaki-gpui/src/kit`).
## 1. Verified gap

| Behaviour | Rust | Odin today |
|---|---|---|
| Middle button, workspace Diagram and Draw | `diagram_canvas/mod.rs:276,315,332`, `draw_canvas.rs:238,248`: pans | `workspace_host/pointer_native.odin` decodes button 2, `events.odin:83` refuses every Down that is not Left. **Missing** |
| Middle button, embedded drawing | same part as `draw_canvas.rs` | `rich_editor/canvas.odin:288` pans only through the Pan cell and the left button; `Event` (`panel.odin:83`) has no button. **Missing** |
| Middle button, read-only document drawing | `document_view/blocks.rs:99` embeds the same part | `document_blocks/view.odin` `hook_press` knows only − and +; `document_host/native/viewer.odin` sets no `button` or `pinch` hook. **Missing** |
| Pinch over a diagram | `mod.rs:353`: zooms about the pointer, the strip does not see it | `pointer_native.odin:39` gives every pinch to `sw.host_pinch`. **Missing** |
| Pinch over a drawing | none in Rust | none. The brief asks for it: **stated addition** |
| Own shape files | `mod.rs:47,58,132`, 250 ms poll | `diagram_pane/pane.odin:61` loads the builtin catalog only. `diagram_window` has the feature. **Missing in the pane** |
| Mark on a growing reply | `document_view.rs`: `●` 4 px from the right, on the last line of each streaming entry | `stream.stream_entry_at` returns `streaming`; nothing paints it. **Missing** |
| Search and Vim in the history | read-only `EditorEngine` with Vim; `search(query)` marks all hits and has no UI caller | `stream_history.odin:58`: every key except movement leaves the history and types in the draft. **Missing** |

Present already, not built again: middle pan and pinch in `diagram_window/extra_input.odin`; `diagram_input` middle Pan and `Pinch`; `.Middle` in `drawing_input`; history selection, copy, lasso, Hop, arrows, Home/End, Cmd-A. The brief says `odin/document_view` has no user. It has one: `odin/document_host` imports it. Nothing is to be finished there. `odin/document_blocks` is the package without an Emaki program; Bukko or an example uses it through `run_viewer` or `attach`, and it gets the drawing input here.
## 2. User journey
1. Hold the middle button on a drawing (Draw pane, Rich pane, read-only document) or on the Diagram pane and move: the picture follows the pointer. The selected tool, selection, text and keyboard focus stay.
2. Pinch over one of them: it zooms about the pointer. Pinch elsewhere, or in the overview, still drives the strip.
3. Start the workspace with `--library shapes.jsonl` (repeatable): the Diagram toolbar shows the builtin shapes and the user's. Save the file: the toolbar follows. Break the file: the old shapes stay and the pane header says why.
4. While a reply arrives, `●` stands at the right of its last line and goes away when it ends.
5. Click in the history. `h j k l w b e 0 ^ $ gg G`, counts, `v V y` and `/ ? n N` work there; all hits are marked. `i`, or a click in the input, returns the keys to the draft, which has not changed.
## 3. Invariants
- **I1** A middle pan or a pinch changes a camera only: no document content, undo history, selection, text, tool or focus.
- **I2** The world point under the pointer at the press stays under it (pan); the world point under a pinch stays (zoom, also when clamped).
- **I3** One gesture at a time. A middle press starts only when no other button is down. A press of another button ends the pan, then acts as usual. Up, a lost button, blur, offscreen, resize, close and removal end it.
- **I4** The proved Left-only pointer protocol (`workspace_host/pointer.odin`, `decision/`) does not change: the middle pan never acquires a strip capture or a decision token.
- **I5** Exactly one of {canvas, strip} acts on a pinch.
- **I6** A library reload either commits entirely or leaves catalog, session, controller, presenter and toolbar as they were. Drawing, undo history and a label draft survive both.
- **I7** With the history active no key without Command or Control reaches the draft. Only Move effects of Vim are applied to the history.
- **I8** A mark is painted iff its entry is `streaming` and its last row is visible.
## 4. Packages and exact API
`odin/drawing/zoom_at.odin` (pure, new file):
```odin
// Multiplies the zoom by factor, clamped to 0.2..4, keeping the world point at `at` (canvas-local points). False, and no change, for a non-finite value, factor <= 0 or a result that is not finite.
zoom_at :: proc "contextless" (camera: ^Canvas_Camera, at: Pt, factor: f32) -> bool
```
`world = pan + at/zoom; zoom' = clamp(zoom*factor); pan' = world - at/zoom'`.
`odin/rich_editor`: `Kind` gains `Middle_Down, Middle_Drag, Middle_Up, Middle_Cancel, Pinch`; `Event` gains `change: f64` (pinch, `factor = 1+change`). `Canvas_Stamp` gains `free: bool`: the press came from the middle button and does not need focus. New file `middle.odin` holds the private `middle_event` and `pinch_event`.
`odin/document_host/native/block_hooks.odin`:
```odin
Block_Pan :: enum u8 {Begin, Move, End, Cancel} // new optional fields of Block_Hooks; nil means the surface ignores the input
pan:   proc(user: rawptr, s: ^Surface, phase: Block_Pan, x, y: f64) -> bool, // true: taken, redraw
pinch: proc(user: rawptr, s: ^Surface, x, y, change: f64) -> bool,
surface_pan   :: proc(s: ^Surface, phase: Block_Pan, x, y: f64) -> bool // for embedders, same points as surface_pointer
surface_pinch :: proc(s: ^Surface, x, y, change: f64) -> bool
```
`surface_set_blocks` keeps its nil checks for the four old hooks only. The package gains no import (`document_host/check.py` holds an exact list).
`odin/workspace_host`: `Pane_Spec.diagram_libraries: []string` (copied by `init`); `diagram_reload_libraries :: proc(ws: ^Workspace, key: u64) -> (outcome: graph.Library_Outcome, err: Error)`; `Canvas_Route` gains `Middle`; `Workspace.middle: Middle_Pan`.
`odin/workspace_host/diagram_pane/libraries.odin` (new):
```odin
Library_Outcome :: enum u8 {None, Skipped, Unchanged, Failed, Rejected, Committed}
libraries_poll    :: proc(p: ^Pane, now_ns: u64, force := false) -> Library_Outcome
libraries_warning :: proc(p: ^Pane) -> string // borrowed until the next poll; "" when healthy
active_catalog    :: proc(p: ^Pane) -> ^cat.Catalog
```
`init` gains `libraries: []string = nil, reader: watch.Reader = {}` after `allocator` (a zero reader means `watch.darwin_reader`). `Pane` gains `watcher: ^watch.Watcher`, `fs: watch.Fs_Counters`, `active: ^cat.Catalog`, `catalog_epoch: u64`, `idle_ns: u64`, the warning buffer, and `presenters: [2]present.Presenter, slot: int` in place of `presenter`.
`odin/stream_history/search.odin` (pure, new):
```odin
// Appends each non-overlapping, case-sensitive hit that meets [from, to), as entry-relative bytes, scanning from max(line_start, from-len(query)+1). An empty query or one with a line break has no hit.
hits_in    :: proc(content: string, line_start, from, to: int, query: string, out: ^[dynamic][2]int) -> bool
count_hits :: proc(h: ^stream.Stream, query: string) -> int
// odin/composer/native/history_vim.odin (new; imports ../../vim, ../../vim_policy, ../../document):
history_vim_live :: proc(a: ^Adapter) -> bool // active history, entries present, no composition, no labels
history_vim_key  :: proc(a: ^Adapter, code: u16, chars: string, shift, control, option: bool) -> bool // true: owned
history_search   :: proc(a: ^Adapter, query: string) -> int // Rust `search`: marks every hit, "" clears
```
## 5. Behaviour in detail
- **Workspace middle pan** (`middle.odin`). `Middle_Pan :: struct{key: u64, body: dec.Rect}`; key 0 is idle. `pointer_selector` calls `middle_route(ws, raw, phase, point, mask) -> bool` right after the finite check; true means the event is done.
  - Idle and `raw == 2`, Down: take it only if `mask == 4`, `ws.st.active`, not stopped, `!dec.blocked`, not `pointer.driving/draining`, `!host.busy`, `!host.child_cap.active`, and the controller snapshot is in Normal mode (as `strip_window/routing.odin:409` asks). The pane is the box for which `current_body(b, p)` holds and `p` is inside `b.body`, so tool band and chrome are excluded. Kinds: Draw, Diagram, Rich. Otherwise return false: the event takes today's path.
  - Active: an Up of button 2 ends it; button 2 dragged moves it; another button's Down, or any event with `mask & 4 == 0`, ends it and returns false so that event acts as usual. If `b.body` differs from the stored body, or the component no longer holds the pan, it ends.
  - Every change calls `sw.host_damage`; no focus command is sent. Draw sends `drawing_input` Down/Move/Up `.Middle`, after the bounds step that `sketch_pointer` does. Diagram sends `Pointer_Down/Move/Up{button=.Middle}` after `diagram_viewport`. During a live label draft, the pane keeps the gesture and uses the controller’s camera-only wheel operation, because a controller press replaces the draft. Both set `b.gesture = {route=.Middle, token=…}`, so `canvas_cancel`, `canvas_undo` and `canvas_settle` cover it. A press while `gesture.route != .None` is refused. `diagram_exit` gets a `button` parameter because `Pointer_Exit` ends only its own button. Rich sends the new kinds.
  - `middle_cancel(b)` clears `ws.middle` when it names `b`. It is called first in `pane_cancel_local`; for Rich it sends `Middle_Cancel`. The Rich `.Cancel` must not be used, as it ends a composition.
- **Pinch**. The Magnify branch keeps its gates, takes the point from `window.event_point` and calls `pinch_route(ws, point, began, change, now)`, which is then the only caller of `sw.host_pinch`; without a valid point the strip gets it. In Normal mode over a Diagram, Draw or drawing body the change is finite and > −1, and the pinch is consumed even when a held gesture or the zoom limit makes it a no-op. Diagram: `di.Pinch{pos, delta=ln(1+change)}`. Draw: `drawing.zoom_at` on the document camera. Rich: `.Pinch`; when the panel does not handle it the strip gets it. One gesture keeps one owner, also when it drifts: keep `pinch_owner: enum {None, Strip, Canvas}`, set at `input.began` and used until the next `began`.
- **Rich panel**. `Middle_Down`: refuse if `p.dragging`, a canvas gesture is active, or `!vp_valid`; `ensure_layout`; `canvas_hit`; body only, a cell is ignored; then the Down part of `blocks_press` with a forced `.Middle` and `free = true`. It never calls `resolve_composition` and never sets `request_focus`. `canvas_current` accepts an unfocused panel only for a `free` stamp. `.Drag` and `.Up` skip a `free` stamp; `Middle_*` act only on one. `same_stamp` compares `free`. Pinch is refused while a gesture is active. `Result.changed` stays false for both; only `redraw` is set. The camera is saved as for the Pan cell (`Canvas_Block.saved`).
- **Read-only drawings**. `Blocks` gets `pan: struct{active: bool, element, canvas: u64, x, y: f64, surface: ^native.Surface}`. Begin uses the hit walk of `hook_press`, moved to a shared private `canvas_at(b, s, x, y) -> (element, canvas_id, title, slot, clip, ok)`, body below the 24 pt bar. Move: `pan -= delta/zoom`. The record holds ids only and looks the copy up each time; it is cleared by End, Cancel, `detach`, and wherever the canvases are replaced. The viewer adds `button` and `pinch` to `win.Hooks`: middle only, no chrome capture, Begin only when `chrome_at` gives the document; it brackets with `viewer_work`, requests display when taken, and sends Cancel on focus loss and before a content replacement.
- **Shape files**. Start: `watcher_init`; `Bad_Count`, `Bad_Path`, `Duplicate_Path` fail `init` (caller error). Then `observe`, `verify`, `accept`, `retire` before anything borrows the catalog; `active` is the watcher's catalog. If any of these fails, `active` is the builtin catalog and the diagnostic is the warning; polling goes on. The seed batch runs against `active`, so a seed that needs a missing own shape fails as an invalid seed does today. Reload copies the order of `diagram_window/watch.odin:295`: `catalog_validate` → counters → `catalog_stage` → spare presenter (revision floor from the live one) and `presenter_assemble` → `watch.verify` → `controller_bind` with `catalog_epoch+1` → *no failure from here* → Select if the Insert shape is gone → `catalog_stage_commit` → swap slot and `active` → `watch.accept` → destroy the old presenter → `watch.retire`. Each failure destroys the spare, restores the stage and calls `watch.reject`. `shape_index` follows the shape id, else `tools.default_shape`. `libraries_poll` returns `.Skipped`, reading nothing, while a drag or a label draft is live or when it is not due; `force` skips only the due test. Unchanged polls back off from 250 ms to 1 s, as in the window. The workspace polls from the service dispatch next to `stream_service_panes`, only if `!ws.frame.valid` and `b.gesture.route == .None`. After `.Committed` it runs `canvas_tools_init`, sets `tools.laid = {}` and damages the host; a new warning also damages it. Toolbar: `band.MAX_TOOLS` becomes 64. `action_at` puts shapes before Undo and the rest, so plain truncation would lose the editing tools. New `canvas_diagram_action(b, i)`: with `fixed = action_count - shapes` and `shown = min(shapes, visible_count - fixed)`, index `i > shown` maps to `i + shapes - shown`. When the canvas would be too short, the band reduces its shape cells first. Label, state and activation all use it. Hidden shapes stay reachable with the shape-cycle key.
- **Mark**. In `history_paint_over`, before the early return for labels: `history_visit`; for a row with `r.last && r.line.end == len(content)` of a `streaming` entry, draw `●` in `HISTORY_FOREGROUND` at `x = pane.x + pane.w - 4 - advance`, clipped to the row.
- **Vim**. `Adapter.history_vim: struct{ctl: vim.Controller, doc: document.Document, starts: [dynamic]int, stale: bool, query: string, …}`. `doc` is all entries joined by one LF, as in Rust; `starts[i]` is the first byte of entry i. It is built on the first Vim key, and rebuilt when stale **only if the controller is Normal without prompt or pending keys**. Entries only grow, so an older snapshot stays valid for a Visual selection whose anchor is a raw byte. `mark_dirty` and `history_changed` set `stale`. Positions beyond the snapshot clamp to the end of their entry. Key path: `vim_policy.decode_modal` → `read_only_allows` → `vim.handle_key`. A denied key is owned and does nothing. Move: map both ends, `place` anchor then head, `history_commit`, `history_reveal`, drop goal and pick. Replace, Undo and Redo are ignored. `Ex_Command` shows `ex_message(classify_ex(name, args, true))`. A plain `i` in Normal mode without prompt or pending keys calls `history_leave`. A submitted Vim search reads from the controller’s owned search buffer. Programmatic search uses a separately owned copy. `:noh` clears the displayed query. Escape: labels, stroke and pick first (`history_escape`); then Vim if it has a prompt, message, pending keys or a Visual mode; then the present chain. A mouse press, `history_leave` and a composition call `vim.on_document_boundary`; losing focus calls `vim.blur`. Arrow, Home and End keep `history_key`; they are ignored while a prompt is open. Workspace: `stream_wants_chars` is also true when `history_vim_live`. In `stream_history_key`, after movement and Command chords: Return, Backspace and Escape go to `history_vim_key`; other keys without Command or Control are owned but unhandled, so their text arrives in `stream_text`, which offers it to `history_vim_key` after Hop. Ctrl-`[` is Escape. Other Command and Control chords leave the history as today. The windowed adapter does the same in `history_route_key` (named keys) and in `route_deliver .Insert` and `commit_dropped_key` (text). A status row, one history row high, is painted at the bottom of the history only while there is a prompt (`/text`), a message, pending keys or a Visual mode. Hits: `history_under_row` paints `hits_in` intersecting the row in `{1, 214/255, 64/255, 128/255}` (the Rust colour) under the selection, using `history_boxes`. Differences from Rust: the marks also follow a `/` search (Rust marked only through `search`); a query with a line break has no hit; self-overlapping hits may pair differently at a row or 4 KiB chunk edge; `i` leaves the history because one pane owns both halves; text comes from key characters, so a `/` prompt takes no input-method composition (`history_search` accepts any text).
## 6. Ownership, failure, callers
- `Pane` owns the watcher (heap, one address, `// lifetime:` comment). Destroy order: view, painter, presenters, controller, session, watcher, builtin catalog. `watcher_init` borrows the builtin catalog and `&p.fs`, so `Pane` keeps its address.
- `diagram_libraries` is copied string by string and freed in both `init_unwind` and `destroy`. A failed poll never fails the pane; `.Allocation` in `init` does.
- `history_vim` is freed in `history_overlay_free`, which every detach path and `history_forget` already call. If the snapshot cannot be allocated, the key is owned, nothing moves and the next key retries.
- No new thread or timer and no native binding. Existing callers need no change: all new fields are optional. A caller of `document_blocks` through `run_viewer` gets the input at once; one that uses `attach` calls `surface_pan` and `surface_pinch`. With `--library` set, `service_needed` stays true, so the 20 ms service timer runs as long as the window. Without it nothing changes.
## 7. Lean and Quint
None is added. The reload transaction is modelled in `odin/diagram_watch`, the pointer protocol does not change (I4), and I3 is one record with one owner whose transitions the tests list. `canvas.qnt` keeps its routes; `canvas_replay/main.odin route_name` needs a case for `Middle`, which no trace reaches.
## 8. Tests with expectations worked out by hand
- `odin/drawing/zoom_at_test.odin` `zoom_at_by_hand`: camera pan (10,20) zoom 2, at (30,40), so world is (25,40). Factor 1.5 → zoom 3, pan (15, 26.6667). Factor 10 → zoom 4, pan (17.5, 30). Factor 0, −1, NaN: false and unchanged.
- `odin/rich_editor/middle_test.odin` `middle_pans_embedded`: zoom 2, drag (+30,−10) moves pan by (−15,+5); text, selection, tool, undo depth and `changed` are untouched, also unfocused and during a composition. `left_and_middle_exclude`. `pinch_keeps_the_point`.
- `odin/document_blocks/pan_test.odin` `pan_moves_the_copy_only`: the same numbers; the caller's `Canvas_Doc` is byte-equal. `bar_does_not_pan`; `replace_drops_the_pan`.
- `odin/workspace_host/middle_test.odin`, calling `middle_route` and `pinch_route` with explicit masks (see the synthetic input gap in section 10): `middle_pans_draw_and_diagram` (I2 through the public camera), `middle_ends` (one row per ending of I3), `middle_keeps_focus` (Code focused, pan in Diagram, Code still focused), `pinch_has_one_owner` (over the Diagram change −0.5: zoom halves, no overview; over Code: overview; in the overview: strip only).
- `odin/workspace_host/diagram_pane/libraries_test.odin`, fake `Reader`: `own_shapes_appear` (builtin count + 1), `bad_file_keeps_the_old` (catalog pointer, epoch, document and undo depth equal; warning set), `changed_during_verify_is_rejected`, `draft_defers_the_poll` (zero reads), `removed_tool_selects`, `missing_file_starts_builtin`. In `workspace_host/middle_test.odin`, `crowded_toolbar_keeps_undo`: 80 shapes, 64 cells, the last cells are the fixed tools.
- `odin/stream_history/search_test.odin` `hits_by_hand`: "abab" and "xaba": "aba" → 2, "a" → 4, "b\nx" → 0, "" → 0, "A" → 0; a hit across a row edge is reported for both rows.
- `odin/composer/native/history_vim_test.odin`: `vim_walks` ("alpha beta", "gamma delta": entry 1 starts at 11; `w` → (0,6); `/delta` Return → byte 17 = (1,6); `gg` → (0,0)); `vim_never_edits` (x, dd, p, u, o, a and Return leave draft and history byte-equal); `reply_grows_under_visual`; `search_after_append` finds text that arrived after the first search; `i_returns_the_keys`; `mark_follows_streaming` (one glyph at the computed x, none after finish, none scrolled out).
- `odin/workspace_host/consumer/rest_panes_test.odin` `stream_vim_keeps_the_draft`: type "hi", click the history, `/` and a word through the character gate used by `client_key` and the real strip key dispatcher; the draft is still "hi"; click the input, type, the draft grows.
Mutation controls, `tests/emaki_rest_panes/check.py` (form of `tests/workspace_panes/check.py`), each must fail its named test: (1) pan without the division by zoom → `pan_moves_the_copy_only`; (2) `pinch_route` always gives the strip the pinch → `pinch_has_one_owner`; (3) mark without the `streaming` test → `mark_follows_streaming`; (4) `stale` never set → `search_after_append`; (5) reload without `watch.verify` → `changed_during_verify_is_rejected`; (6) `stream_wants_chars` without Vim → `stream_vim_keeps_the_draft`; (7) `Pointer_Exit` always `.Left` → `middle_ends`.
The private source tree of a control holds only `odin`, `tests` and `vendor`. It must not hold or link `mise.toml`: the linker's `clang` can be a mise shim, and mise refuses a configuration file at a path nobody has trusted, so no mutant builds there.

## 9. Shared lines (go into the notes; these files are not edited)
`mise.toml`: add `"verify:emaki-rest-panes"` to `[tasks.test] depends`, and:
```toml
[tasks."verify:emaki-rest-panes"]
description = "Verify middle pan and pinch on drawings, own shape files, and the mark, search and Vim keys of the Stream history, with mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu; d="$RAVEN_RUN_DIR"
deps=.agents/skills/odin-package-design/scripts/deps.py
python -B "$deps" odin/stream_history --require odin/stream --forbid vendor/gekko --forbid odin/composer --forbid-tests-under odin
python -B "$deps" odin/composer/native --collection emaki=odin --require odin/vim --require odin/vim_policy --forbid odin/strip_window --forbid odin/workspace_host --forbid-tests-under odin
python -B "$deps" odin/workspace_host/diagram_pane --require odin/diagram_watch --forbid odin/diagram_window --forbid odin/strip_window --forbid-tests-under odin
modes=$(python -B scripts/check_modes.py)
suite() { count=$1; name=$2; package=$3; tests=$4; mode=$5
  odin build "$package" -build-mode:test -collection:emaki=odin -vet -o:$mode -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/$name-$mode"
  "$d/$name-$mode" -tests:"$tests" >"$d/$name-$mode.log" 2>&1 || { cat "$d/$name-$mode.log"; exit 1; }
  cat "$d/$name-$mode.log"; grep -Eq "Finished $count tests? in" "$d/$name-$mode.log"
}
w=emaki_workspace_host; g=workspace_diagram; n=composer_native; for mode in $modes; do
  suite 1 zoom odin/drawing drawing.zoom_at_by_hand $mode
  suite 3 rich odin/rich_editor rich_editor.middle_pans_embedded,rich_editor.left_and_middle_exclude,rich_editor.pinch_keeps_the_point $mode
  suite 3 blocks odin/document_blocks document_blocks.pan_moves_the_copy_only,document_blocks.bar_does_not_pan,document_blocks.replace_drops_the_pan $mode
  suite 5 pane odin/workspace_host $w.middle_pans_draw_and_diagram,$w.middle_ends,$w.middle_keeps_focus,$w.pinch_has_one_owner,$w.crowded_toolbar_keeps_undo $mode
  suite 6 libraries odin/workspace_host/diagram_pane $g.own_shapes_appear,$g.bad_file_keeps_the_old,$g.changed_during_verify_is_rejected,$g.draft_defers_the_poll,$g.removed_tool_selects,$g.missing_file_starts_builtin $mode
  suite 1 search odin/stream_history emaki_stream_history.hits_by_hand $mode
  suite 6 vim odin/composer/native $n.vim_walks,$n.vim_never_edits,$n.reply_grows_under_visual,$n.search_after_append,$n.i_returns_the_keys,$n.mark_follows_streaming $mode
  suite 1 stage odin/workspace_host/consumer main.stream_vim_keeps_the_draft $mode
  suite 1 options odin/workspace_host/consumer/options workspace_options.library_switch $mode
done
python -B tests/emaki_rest_panes/check.py "$d/check" "$d"
'''
```
`ODIN-PARITY.md`: link the rows `diagram_canvas/mod.rs`, `document_view.rs`, `document_view/blocks.rs`, `rich_editor/blocks.rs` and `stream_composer.rs` to this design and retain the open items below. `ODIN-PACKAGES.md`: `composer/native` uses `vim` and `vim_policy`. `workspace_host/diagram_pane` uses `diagram_watch`. `document_blocks` pans and zooms its own copies.
## 10. Gekko gaps
- `window.responder_input` returns no phase end and no point for Magnify, though `Hooks.pinch` has both. The host uses `event_point`, and `pinch_owner` lasts until the next `began`.
- `responder_input` ignores `synthetic_button`: for a synthetic middle event `pressed` is the state of the real mouse (`responder_input.odin:57`). So `send_synthetic_button` cannot drive a host with its own selectors, and the native decoding of the middle button here has no automatic test.
- Standalone Gekko button hooks give no live pressed mask and cannot forward an unhandled secondary event. Expose the live mask and a handled result to support lost-button detection and default delivery in those hosts.
- Duplicated code: the library reload transaction in `diagram_window/watch.odin` and now in the pane (an Emaki package `diagram_reload` could own it); the middle and pinch selectors in `diagram_window/extra_input.odin`, now covered by Gekko's own hooks; `band` arrays of a fixed size.
## 11. Implementation steps
1. `odin/drawing/zoom_at.odin` and its test.
2. `odin/rich_editor`: fields and kinds in `panel.odin`, `free` in `canvas.odin`, new `middle.odin`, cases in `dispatch.odin`. In `window.odin:183` add only `button = host_button, pinch = host_pinch`; the procs go into the new `window_extra.odin`, because `window.odin` is already over 1,000 lines. Mirror `host_pointer` without its chrome and focus parts.
3. `document_host/native`: hooks and `surface_*` in `block_hooks.odin`; viewer procs in the new `viewer_buttons.odin`. Then `document_blocks`: `canvas_at`, new `pan.odin`, hooks where the four old ones are set.
4. `workspace_host/middle.odin`, the two calls in `pointer_native.odin`, `Canvas_Route.Middle` in `canvas.odin`, the button of `diagram_exit`, `middle_cancel` in `pane_cancel_local`, `route_name` in the replay driver.
5. `diagram_pane`: replace each `p.catalog.catalog` after `init` by `active_catalog(p)` and `p.presenter` by the slot; `assemble` uses `catalog_epoch`; then `libraries.odin`. In the host replace `b.graph.catalog.catalog` (`canvas.odin:70,88,250`, `diagram_edit.odin:99`, `canvas_test.odin:124,135`, `canvas_replay/main.odin:76`) the same way.
6. `workspace.odin`: the spec field, copy, both frees, validation (only for Diagram). `schedule.odin`: demand and poll. `pane.odin`: the warning replaces the hint in the pane header, in the colour of the feedback note. New `libraries.odin` for the host part. `tool_band/band.odin`: 64.
7. `consumer/options`: repeatable `--library PATH`, at most `watch.MAX_PATHS`, empty and switch-like values refused as for `--images`; pass it in `consumer/inputs.odin`; usage text in `main.odin`; option tests.
8. `stream_history/search.odin`, then `composer/native/history_vim.odin`, the paint additions in `history_overlay.odin` (move them to a new `history_marks.odin` if the file would pass 700 lines), the flags in `adapter.odin`, the free in `history_overlay_free`.
9. `workspace_host/stream_history.odin` and `stream_text` routing. Do not change the lines named in `tests/stream_history/check.py`: `stream_text` keeps its label line, and the Vim keys get a line of their own after it. Check the tests that type after a click in the history (`consumer/stream_history_test.odin`, `composer/native/history_view_test.odin`, `route_test.odin`): one that expects typing to leave the history now expects I7; list each changed expectation in the notes.
10. Tests and `check.py`, then `odin check` for each changed package, its tests and every importer in `needs-build.txt`; `typecheck.py`; the odin-safety check with the base commit. Record each result in the notes, along with what every test would prove.
## 12. Left open
Wheel zoom and Fit of the sample flowchart stay as recorded before. The workspace Document pane shows no blocks. The register that Vim `y` fills is not the clipboard (as in Rust); Cmd-C copies. The 20 ms timer with `--library` could become a 250 ms one. A `/` prompt without an input method is a limit for Japanese search.

Visible windows, human interaction and a real input method remain outside the automated coverage.

## 13. Verification round

`verify:emaki-rest-panes` passed all 27 debug tests and rejected all seven faults in their named tests with the mise clang shim active. The full `verify:stream-history` run rejected its changed trace and all seven mutations, including `label-leak`. The full workspace pane, Stream pane, Rich block, composer and Diagram watch tasks also passed. The independent gate passed the Document block task.

The canvas and library watcher replays matched eight and twelve directed Quint traces and 100 and 50 sampled traces, respectively. The 2,000-sample canvas safety check and the library watcher proof audit passed.
