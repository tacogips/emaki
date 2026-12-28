# Read-only viewer: colours, selection action, reading place, side pane and strip

Slice `port-emaki-viewer`, base `fd5ab4d7`. Section 1 describes the base checkout. The joined run passed native offscreen and unattended tests, 1,000 focus model samples and four mutation controls. Paths without a directory are in `odin/document_host/native/`.

## 1. Verified gap
| Need | Today |
| --- | --- |
| Colours (K8) | Clear colour is a literal (`viewer.odin:242`); text is black (`djot.odin:69` `line_options`), selection is `rl.DEFAULT_SELECTION` (`published.odin:451`), the caret on every line is black (`paint.odin` `encode_document_panels`), overlay labels are black (`overlay.odin` `overlay_sprite`). |
| Selection action | Only `Copy_Sink`: text without a range, after Command-C. |
| Place | `Viewer_Result` has no position. A resize keeps a line and points below it (`viewer_source` `Anchor`), so a place inside a long wrapped paragraph drifts when the width changes. |
| Pane, strip | The surface always gets the whole window (`viewer_metrics`). All pointer, key and scroll events go to the document. |
| Overlay position | `surface_encode_published` takes an origin, but `surface_overlay_prepare` ignores it: lasso and hop labels are drawn at the window corner. `client_caret` and `client_hit` ignore it too. |
| Broken consumer | `tests/viewer_source/consumer` pins the signatures of `run_viewer` and `run_viewer_refreshable`. Commit `0f6c6968` appended `blocks` to both, so the consumer no longer type checks. No caller passes `blocks` to `run_viewer`; only `document_blocks/blocks.odin:360` passes it to the other. |

Bukko calls `native.run_viewer(source, config, sink, retain_lasso=, previews=, provider=)` (`odin/library_app/cmd/text.odin:211`) and keeps its own `odin/formatted_window` for colours, place and find bar. Its right pane is a separate child window because of the missing primitive.

## 2. User journey
1. A reader opens a text in a dark theme at the place left last time. The theme changes while the window is open: colours follow, the text does not move.
2. The reader selects a sentence. A button with the application's label appears below its end. A press, or the application's own shortcut, hands over text and range.
3. A shortcut opens the pane. The text gets narrower and the same row stays on top. The divider drags; double click restores the first width. Closing the pane brings back exactly the earlier place.
4. A press in the pane or strip moves the keyboard there, including Japanese input in a Gekko text field. Escape, unless used there, or a press in the text returns it.

## 3. Rules
- **R1 Unchanged.** Old entries fill only their own arguments into `Viewer_Options` and mark the run as plain: same geometry, colours, events, work and result. All new behaviour, including the wrapped place, exists only through `run_viewer_with`.
- **R2 One geometry.** `chrome_layout` is the only source of rectangles. Drawing, hit tests, IME rectangles and surface size use the *applied* layout.
- **R3 Setters wait.** Every setter only stores a wish and asks for a frame. `viewer_draw` applies wishes before it measures. Setters are therefore safe in any callback.
- **R4 Place is original.** `place` is taken after a frame whose scroll top the user changed. A width change re-applies it and never takes it again, so narrow and wide again is exact.
- **R5 One keyboard owner.** The native view is bound to the document client, or lent to one area, or being handed over. It is never lent after quiesce.
- **R6 One capture.** Down chooses the owner (action, divider, area, document); Drag and Up go there. Losing window focus, a window size change or quiesce ends a divider drag, restores the old width and reports nothing.
- **R7 No frame in flight while an area draws** or while `released` runs: the viewer already defers a draw until the last sequence settled.

## 4. Public API (package `document_host_native`)
```odin
// ink.odin. Straight RGBA, each part 0..1. DEFAULT_INK repeats today's literals.
Ink :: struct {text, background, selection, caret, divider, action_fill, action_text: rl.Color} // caret alpha 0: none
DEFAULT_INK :: Ink{...}
surface_set_ink :: proc(s: ^Surface, ink: Ink) -> Error // .Bad_Input for a bad colour
// place.odin. byte: first byte of the top visible row in the shown text. offset: points of that row above the edge.
Place :: struct {byte: uint, offset: f32}
surface_place :: proc(s: ^Surface) -> (Place, bool)          // needs a prepared surface
surface_go :: proc(s: ^Surface, p: Place) -> bool            // clamps; prepares again
// chrome.odin, pure
Chrome_Input :: struct {width, height, strip: f64, pane_shown: bool, pane, pane_min, pane_max, content_min: f64}
Chrome :: struct {strip, content, divider, pane: gpu.Rect, drawer: bool} // absent: zero size
chrome_layout :: proc(i: Chrome_Input) -> Chrome
Chrome_Part :: enum u8 {Document, Strip, Divider, Pane}
chrome_at :: proc(c: Chrome, x, y: f64) -> Chrome_Part        // Pane before Divider before Strip
drag_width :: proc(i: Chrome_Input, x, grab: f64) -> f64
// viewer_options.odin
Area_Frame :: struct {using target: Target, encoder: ^gpu.Encoder, painter: ^text.Painter,
	rect: gpu.Rect /* window points */, scale: f64, focused, active: bool, ink: Ink}
Area_Key :: struct {code: u16, rune: rune, modifiers: win.Modifiers, is_repeat: bool}
Area :: struct {
	user:       rawptr,
	draw:       proc(user: rawptr, f: ^Area_Frame) -> bool,
	pointer:    proc(user: rawptr, e: win.Pointer), scroll: proc(user: rawptr, e: win.Scroll), // x, y inside the area
	key:        proc(user: rawptr, k: Area_Key) -> bool,      // true: used. Not called while the view is lent
	edit:       proc(user: rawptr, op: ime.Edit_Op) -> bool,  // menu Copy, Paste, ...
	takes_view: bool,                                         // lend the native view, e.g. to a text_field.Slot
	focus:      proc(user: rawptr, active: bool, view: rawptr) -> bool, released: proc(user: rawptr),
}
Strip :: struct {using area: Area, height: f64}               // 0: hidden
Side_Pane :: struct {using area: Area, shown: bool, width, min, max, content_min: f64, // zeros: 300, 220, 520, 240
	resized: proc(user: rawptr, width: f64)}              // once, at the end of a drag or a double click
Selected :: struct {text: string, ranges: []document.Range, picked, in_source: bool}
Selection_Action :: struct {label: string, user: rawptr, receive: proc(user: rawptr, s: Selected)}
Shortcut :: struct {user: rawptr, key: proc(user: rawptr, k: Area_Key) -> bool}
Viewer_Options :: struct {sink: dh.Copy_Sink, strokes: Lasso_Sink, retain_lasso: bool, driver: Unattended_Driver,
	map_allocator: runtime.Allocator, blocks: Block_Hooks, ink: Maybe(Ink), place: Maybe(Place),
	action: Selection_Action, shortcut: Shortcut, strip: Strip, pane: Side_Pane}
// control may be nil: then nothing can change while the viewer is open.
run_viewer_with :: proc(control: ^Viewer_Source, initial: Viewer_Update, config: win.Config, o: Viewer_Options) -> Viewer_Result
// false: the control is not bound to a live run, or the value is refused.
viewer_set_ink   :: proc(c: ^Viewer_Source, ink: Ink) -> bool
viewer_set_strip :: proc(c: ^Viewer_Source, height: f64) -> bool
viewer_set_pane  :: proc(c: ^Viewer_Source, shown: bool, width: f64 = 0) -> bool // 0 keeps the width
viewer_pane      :: proc(c: ^Viewer_Source) -> (shown, drawer: bool, width: f64, ok: bool)
viewer_focus_to  :: proc(c: ^Viewer_Source, to: Viewer_Focus) -> bool // enum {Document, Strip, Pane}
viewer_focused   :: proc(c: ^Viewer_Source) -> (Viewer_Focus, bool)
viewer_go        :: proc(c: ^Viewer_Source, p: Place) -> bool
viewer_place     :: proc(c: ^Viewer_Source) -> (Place, bool)  // a waiting viewer_go counts
viewer_act       :: proc(c: ^Viewer_Source) -> bool           // the action without its button; false: nothing selected
viewer_redraw    :: proc(c: ^Viewer_Source) -> bool
viewer_window    :: proc(c: ^Viewer_Source) -> ^win.Window    // borrowed until close; for request_close and the waker
```

`Viewer_Result` gains, at its end, `place: Maybe(Place)` and `pane_width: f64`; the close reason is already `window.reason`. `Panel_Frame` gains, at its end, `caret: Maybe(rp.Color)` (nil: black). `run_viewer` and `run_viewer_refreshable` lose `blocks` again and so return to their pinned signatures. `document_blocks` gains `run_viewer_with(control, b, initial, canvases, window, o: native.Viewer_Options)`; a set `o.blocks` is refused, because `Blocks` installs its own. Its old `run_viewer` calls it.

**Geometry.** W, H are floored. Strip height is `clamp(floor(strip), 0, H-1)`. Room = W - 5 - content_min. Pane shown and room >= min: docked, width `clamp(want, min, min(max, room))`, divider 5 points, content and strip left of it, pane full height. Room < min: drawer, width `min(clamp(want, min, max), W)` drawn over the content, no divider, content keeps W. The wish is kept when the window squeezes the pane. Without strip and pane the content is the untouched window size and `Panel_Frame{}` is used.  
**Place.** The top line is the last with `f32(top) <= scroll`, the top row the last of it with `f32(top + row.y) <= scroll`; `byte = line.from + row.visual.bytes.from`. Going back finds the row holding the byte, adds the offset, and stays 1 point before the next row or line top (space reserved for media belongs to the last row). The Host clamps to the end; the stored place stays as it was.  
**Selected.** A normal selection gives one range from `dh.selection_bytes`. A lasso pick has block-relative ranges: add the start of line `id` (text, rich) or of the first line of entry `id` (`dh.entry_extent`, stream); an unknown id refuses the action. `in_source` is false for `Djot_Source`: its shown text is a projection and `markup_view.View` keeps no source map. The button appears when text is selected, no drag or stroke runs and the document has the end of the selection on screen: 4 points below it, above it if there is no room below, clamped inside the content, 24 points high. It fires on Up inside it.

## 5. Ownership and failure
- `Viewer_Options` is copied. Everything its pointers and strings reach is the application's and lives until the run returns with `safe == true`. `Selected`, `Area_Frame` and events live for the call. The viewer allocates only `ranges` (temporary allocator).
- An area allocates its sprites with `f.painter` and frees them in a later `draw` or in `released`. `released` runs once if `draw` ever ran, before the text painter goes. An unsafe run does not call it: keep everything.
- `draw` runs in an open overlay encoder clipped to `rect`. It may upload. Pass `rect` to Gekko draw calls as their clip because those calls can set the scissor. The viewer ends the encoder. `false` closes the run as failed, so draw a plain background when only text is missing.
- `focus(true, view)`: with `takes_view` the document client is detached first and `view` is non-nil. `focus(false, view)` must leave the view unbound and return true. If it returns false or a session is still bound, the viewer keeps the owner and tries again at the next frame; at quiesce that is a failed, unsafe run. `focus(true)` returning false sends the focus to the document.
- Callbacks count as work: `replace_source` inside them returns `.Blocked`, as for sinks today. Do it later from the producer.
- Refused as `.Bad_Config` before any window: bad ink; label empty with `receive` set or the reverse, over 80 bytes or refused by `text.validate_line_text`; strip height or shown pane without `draw`; NaN, infinite or negative sizes; `min > max`; `takes_view` without `focus`; blocks together with a provider. A wrong or expired control changes nothing. A failed handover back to the client closes the run.
## 6. What callers must do
- Bukko: `run_viewer_with` with `ink`, `place`, `pane`, `shortcut`; poll its theme and call `viewer_set_ink`; save `result.place` and the `resized` width. Colours of explicit rich spans belong to the source: call `replace_source` with new styles. A lent field owns its key route. A caller can use its Gekko field key or command hook to consume Escape and call `viewer_focus_to` if it wants to return to the document. The application handles drawer dismissal. A width change lays the whole document out again, on every divider step (Bukko gap G5 stays).
## 7. Files
New: `ink.odin`, `place.odin`, `chrome.odin`, `viewer_options.odin`, `viewer_control.odin` (setters), `viewer_chrome.odin` (draw, routing, focus), `viewer_action.odin`, `viewer_focus.qnt`; tests `chrome_test.odin`, `place_test.odin`, `ink_test.odin`, `viewer_chrome_test.odin`; `tests/emaki_viewer/main_test.odin`, `tests/emaki_viewer/controls.py`.  
Changed: `viewer.odin`, `viewer_refresh.odin`, `viewer_silent.odin`, `surface.odin`, `published.odin`, `djot.odin`, `overlay.odin`, `paint.odin`, `providers.odin`, `client.odin`, `../check.py`, `odin/document_blocks/blocks.odin`. No new package and no new import directory, so the closure list in `check.py` holds.
## 8. Instructions
1. `ink.odin`: `Surface` gets `ink: Ink, has_ink: bool`; `surface_ink(s)` returns `DEFAULT_INK` without it. `surface_set_ink` also clears `warm_valid`, `has_stamp` and `prepared`, as `surface_set_markup` does. Use it for `foreground` in `line_options`, the background colour in `line_selection_backgrounds`, `Panel_Frame.caret` in `surface_encode_published` (only with `has_ink`), the outline in `providers.odin`, and the sprite colour. `Sprite_Entry` gets `color` as part of its key. `line_foreground` still wins over the ink. `DEFAULT_INK` must equal the literals of section 1.
2. In `../check.py` change the text of the `native_selection_bg` control to the new line in `published.odin`; it must match exactly once. Keep verbatim the lines pinned by `tests/viewer_source/check.py` (`\ta.client.surface = &cb.s\n`, `total, hok := ...`, the `.Staging_Failed` scroll line) and `tests/gekko_text_input/check.py`.
3. `overlay.odin`: store the frame origin in the Surface in `surface_encode_published`, then add it to every quad, baseline and `pane` clip. Zero origin gives the same numbers. This also moves the overlays of `document_pdf`, which passes an origin and does not correct for it, to their text: a repair, name it in the notes.
4. `client.odin`: `Client` gets `origin: [2]f64` (add in `client_caret`, subtract in `client_hit`) and `gate: Client_Gate {user, key, action}` answering `.Pass`, `.Consumed` or `.Blocked`; nil passes. Ask it first in `client_key` (`.Blocked`: `.Next_Responder`), `client_equivalent` (`.Blocked`: false) and `client_action`. The gate asks `shortcut` first, then the focused area; an unused Escape in an area focuses the document, any other unused key is `.Blocked`. A false `equivalent` is followed by `keyDown:`, so a callback can see an unused key twice: say so at `Shortcut`. `client_attach` zeroes nothing it is not given: set `origin` and `gate` again after each attach.
5. `chrome.odin`, `place.odin` as in section 4. `surface_go`: `dh.scroll_to`, then `surface_prepare_published`.
6. `viewer.odin`: `viewer_run` takes `Viewer_Options` instead of its loose arguments. `Viewer` gets the copied options, `chrome` (applied), wishes, `at`, `want`, `lent`, `capture`, `place`, `place_top`, `place_due`, `drew_areas`. `viewer_metrics` computes the chrome and sizes the Surface to `content` with `i32()` as now; a changed width sets `place_due` for `run_viewer_with` runs. `viewer_draw`: poll, apply ink, strip, pane and focus, metrics, source anchor, prepare, then place, stroke retry, encode with `Panel_Frame{origin, clip = content}` and the ink background, areas, take place.
7. Place in the draw: while `src.pending` skip it and drop the stored one, because its bytes belong to the old source. Otherwise a wished or due place goes through `surface_go` and `place_top` becomes the resulting top; without one, a top different from `place_top` takes a new place. `viewer_go` also steps `vsrc.Event.Scroll`. The first draw uses `o.place`. Quiesce copies the place for the result.
8. Areas: after a successful document encode open `gpu.overlay_pass` / `begin_overlay` on the same target; fill the divider; per visible area set the clip from `gpu.quad_pixel_box` and call `draw`; `defer gpu.end_overlay`. The document's draw sequence is already reserved then, so a `false` leaves through the existing abandon path. Drawer: pane last.
9. Pointer: translate by the content origin before `viewer_stroke` and `surface_pointer`. Scroll goes to the area under the pointer. Move reaches only an area, with one Leave when it is left. A press on an area with `key`, `edit` or `focus` focuses it; a press in the document focuses that. Every area event asks for a frame. After Up in the document ask for a frame when an action exists.
10. Focus: `apply_focus`, called by the pointer route and the draw, never inside a key callback. Order: leave (document: `dh.Focus(false)` through the path of `viewer_focus`; area: `focus(false)`), check `ime.bound_session(view) == nil` if it was lent, detach or attach the client, enter. `client_detach` returning false means try again next frame. Hiding the focused area wishes `.Document`. Window focus reaches the Host only while the document is focused. Quiesce takes the view back before `cancel_lasso`.
11. `viewer_silent.odin` `f.live`, the result's `safe`, and the client preflight of `replace_stage` must accept `client.view == nil` while `lent`; `safe` also needs `!lent`. The new Bundle gets ink, action label and size.
12. Action: the label is one `overlay_sprite` and one quad appended last; a sprite that does not fit skips the button and never refuses the frame. The hit rectangle is valid only for the current stamp.
13. `document_blocks/blocks.odin` as in section 4. Write tests, `viewer_focus.qnt` (owner, wish, refused leave, quiesce; invariant R5) and notes. No Lean: the arithmetic is small and covered by tables. Run `typecheck.py` after every edit and the safety check with `--base fd5ab4d702eed019d404df582250e41bdb30b490`. Put the `mise.toml` text (section 10), and the `ODIN-PARITY.md` and `ODIN-PACKAGES.md` lines, into the notes.
## 9. Acceptance tests
Expected numbers are worked out by hand from section 4, never read back from the code.
- `chrome_table` (min 220, max 520, content_min 240): 900x600, strip 40, pane 300: strip {0,0,595,40}, content {0,40,595,560}, divider {595,0,5,600}, pane {600,0,300,600}. Width 500: pane 255 at 245. 465: docked 220. 464: drawer 300 at 164, content 464. 200: drawer 200. Strip 700: strip 599, content height 1. Nothing shown: content {0,0,900,600}.
- `drag_table`: W 900, pane 300, Down at 597 (grab 2): x 500 gives 397, x 100 gives 520, x 890 gives 220.
- `place_round_trip`: 100 lines of `0000\n`; scrolled to top of line 16 plus 10 points gives byte 80, offset 10. One paragraph of 4000 letters: take the place in a middle row at width 600, go to 250: the top row contains the byte; back to 600: same byte, offset and scroll. End of document stays at the end.
- `ink_pixels`: white text on black offscreen: corner black, some near-white pixels, none darker than the ground; changing only `selection` shapes no line (`surface_stats`), changing `text` keeps the scroll top. Without ink the frame equals one from `DEFAULT_INK` byte for byte.
- `overlay_follows_origin`: a stroke at origin {20,10} is the origin-zero picture moved by {20,10}.
- `viewer_*` in `tests/emaki_viewer` (hidden, unattended, `viewer_test.odin` as pattern): legacy run unchanged with an action-free copy; press at strip-shifted coordinates selects the hand-computed bytes; action gives text and range, also for a two-line lasso pick; ink change while open; pane open, drag, double click, close returns the place; area keys do not reach the document and Escape returns; lent view with a Gekko text field takes `insertText:` and gives the view back at close; a refused `focus(false)` at quiesce gives `safe == false`; `replace_source` while lent commits; bad options are refused before a window.
- Mutation controls: (1) `place-retaken`: retake the place after a resize; the pane round-trip test fails. (2) `press-unshifted`: pass window coordinates to `surface_pointer`; the strip selection test fails. (3) `ink-unkeyed`: drop `color` from the sprite key; `ink_pixels` label case fails. (4) `view-kept`: skip the return of the view at quiesce; the text field test fails.
## 10. Task `verify:emaki-viewer` (also add it to `[tasks.test] depends`)
```toml
[tasks."verify:emaki-viewer"]
description = "Verify the read-only viewer: colours, selection action, reading place, side pane, strip and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { RAVEN_KEEP_TEST_SCRATCH = "1", MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = 'python -B tests/emaki_viewer/controls.py "$RAVEN_RUN_DIR/controls"'
```

## 11. Gekko gaps, duplicates and what stays open
- Gekko gaps: a docked side view (`window.dock(w, edge, width) -> view`), after which only `viewer_chrome.odin` changes; a resize cursor (`window.set_cursor(w, .Resize_Horizontal)`); one call that draws a line of text into an encoder; a window-level shortcut pre-route that remains available when a Gekko text session owns the view.
- Duplicated in Bukko: `formatted_window` (place, colours, caret hiding, window hooks), `find_bar` (view handover), the divider arithmetic of `right_pane`.
- Open: source ranges for Djot; a colour map for explicit rich colours; `Rich_Source.foreground` is still not painted; syntax colours; scrim; several panes; accessibility of pane and strip; laying out only visible lines.
