# Rich toolbar, media blocks and Reader quotes

Design for slice `emaki-rich-blocks`. It rests on source inspection of commit 617aecd0 and of the Rust reference 6937479. No build, test, proof or type check was run while writing it. It was corrected after the design review, see section 16. Line numbers refer to 617aecd0 and Rust paths are below `crates/emaki-gpui/src`.

The slice delivers:

1. A toolbar in the workspace Rich pane and in `examples/rich_editor` that styles, aligns and inserts images, videos and drawings.
2. Editable media blocks in both programs, with images decoded beside the main loop.
3. A Reader selection inserted into Rich as a quote, after which Rich has the focus.

## 1. Verified gap

| Fact | Evidence |
| --- | --- |
| Rust draws ten buttons: B, I, U, S, Left, Center, Right, + Image, + Video, + Drawing Canvas. None shows a selected state | `kit/rich_editor/view.rs` 485–519 |
| Rust opens a file dialog without a type filter and inserts at the selection that is current when the answer arrives | same file, `pick_media` 241 |
| Odin has the commands but no caller: `.Toggle_Style`, `.Align`, `.Insert_Element` | `odin/rich_editor/dispatch.odin:147` |
| These three need `p.focused`, while text input uses `input_open` (focus or scoped grant) | `dispatch.odin:47`, `:147` |
| `attach_blocks` is called by tests only | `odin/rich_editor/blocks.odin`, no caller in `odin/workspace_host` or `examples` |
| An image is resolved and decoded synchronously on the main thread | `blocks.odin`, `sync_images`; `odin/rich_images/images.odin`, `add` |
| An image that cannot be shown gives no reason | `blocks.odin`, `blocks_draw` |
| A canvas that is neither in the pool nor changed is not exported, so an inserted empty drawing is lost on save | `blocks.odin`, `blocks_to_json` |
| The workspace paints Rich through `prepare` and `encode_panel`. That path never enters `ordered_media`, so attached blocks would not appear | `odin/workspace_host/draw.odin:143`, `odin/rich_editor/draw.odin:22` |
| The workspace never calls `retire_block_frame`, so a drawing would stay pinned | `draw.odin:206`, `odin/workspace_host/video/mount.odin`, `poll_capture` |
| With no registry, blocks claim every custom element and paint "Unsupported". That would hide the PDF pages the bridge draws | `blocks.odin`, `draw_custom` |
| The movie mount exists only with `Config.video` | `odin/workspace_host/video_pane.odin`, `video_attach` |
| A failed movie shows a red mark without text | `odin/editor_video/paint.odin`, `controls` |
| A Reader selection is highlighted and can be copied, nothing more | `odin/workspace_host/book_tools.odin:49` |
| Rust inserts `> {expanded_text}\n` and then focuses Rich | `app.rs` 433–446 |
| The example saves and loads documents but attaches no blocks and has no toolbar | `examples/rich_editor/main.odin` |
| A tested toolbar package exists without a product caller | `odin/widgets`, `odin/widgets/paint` |

### One audit statement is out of date

The audit says Rich shows no PDF page elements. The interactive consumer already seeds Rich with `![[demo.pdf#page=1]]` and `#page=99` (`consumer/main.odin:71`, `demo.RICH`). `rich_init` parses them with `init_markdown`, and `embed_media` offers them to the PDF bridge. What is missing is a text for the unavailable page, which is a plain coloured quad (`embeds.odin`, `embed_missing`), and a test of the visible result. This slice adds both.

## 2. User journey

1. Start the interactive workspace. The Rich pane has a toolbar below its title. A narrow pane wraps it onto more rows.
2. Click **Center**. The line of the caret is centred. Command-Z restores it.
3. Click **+ Image**. A sheet opens and the window stays responsive. Choose a photo. The block says "Loading image…" and then shows the photo.
4. Choose a text file instead. The block says "Image unavailable: notes.txt" and, below, "not a supported image". Command-Z removes it.
5. Click **+ Video** and choose a movie. It appears with its controls and plays. A missing movie says "Video unavailable: clip.mov".
6. Click **+ Drawing Canvas** and draw in the block. One Command-Z in the text removes the block, and redo brings back the same drawing.
7. Press Command-Option-T. The first button gets a visible focus mark. Arrows and Tab move it, Space or Return presses it, and Escape returns to the text. VoiceOver reads names such as "Insert image".
8. While Japanese text is being composed, the buttons are dimmed and a click does nothing. The mark survives.
9. In the Reader, lasso a sentence. Rich receives `> sentence` as a new line and has the focus. One Command-Z removes the quote.
10. In `examples/rich_editor`, do the same with the toolbar, save with Command-Return and reopen the file. Text, alignment, images and drawings are back.

## 3. Invariants

**T1 One action.** A press activates only when it is released on the same enabled button. `widgets.State` decides this. Nobody writes a second hit test.

**T2 One step.** Each toolbar edit, inserted medium and quote is exactly one rich history entry. Strokes inside a drawing stay in that drawing's own history, as in Rust.

**T3 Composition.** While a mark is active no toolbar action starts and no arrived file or quote is applied. The mark and its text are unchanged. A waiting file or quote is applied once, after the composition ended.

**T4 One choice.** At most one file request exists per panel. Its answer is consumed once. Close and document replacement cancel it. Cancel in the sheet changes nothing.

**M1 Main thread.** The main thread never opens, reads or decodes a picture. It only takes finished bitmaps.

**M2 Bounds.** At most 64 requests, one file being read, 16 MiB of encoded bytes and four finished bitmaps of at most 800 × 800 pixels wait in the loader. The displayed set keeps its limits of 64 pictures and 64 MiB.

**M3 Truthful picture.** Every image element shows its picture, "Loading image…" or "Image unavailable: {alt}" with a reason. A late result is used only for its own source, and never after the request was dropped.

**M4 Progress.** A finished bitmap that no element wants any more is freed, so it cannot stop later work.

**F1 Pins.** Every painter frame that recorded a drawing is followed by exactly one `rp.complete` or `rp.abort` and then `retire_block_frame`. Blocks close only when nothing is pinned.

**F2 Saved form.** Element order, ids, unknown customs, spans, alignment and referenced canvases of a Rust file survive load and save. Inserting writes the same JSON form as Rust: full path as `src`, file name as `alt`, no poster, duration 0.

**F3 Drawing ids.** A new drawing takes an id above every pool id and every anchor id. Rust looks at the pool only, so an anchor without a pool row could be aliased. This is a deliberate difference.

**Q1 Quote.** Only the PDF Reader quotes, and only for an extracted selection. The inserted text is exactly `> ` + text + LF at the current Rich selection. Without a live Rich pane the Reader behaves as today.

## 4. Decisions

**One opt-in for the workspace.** `Config.rich_editing` switches on toolbar, blocks, quotes and lazy movies. The interactive consumer sets it. Existing offscreen drivers compare exact pixels, click fixed places and expect the Reader to keep the focus after a selection, so they keep it off. New stage tests use the same helper as the interactive program.

**Reuse `odin/widgets`.** Its `State` does layout, hit testing, arming and activation. The workspace paints its boxes on the strip canvas. The example uses `widgets/paint.View`. Wrapping means several `Row`s, which the package supports.

**Buttons show no selected state.** Rust shows none. This also avoids a second definition of "style at the caret".

**Copy and paste stay as in Rust.** Copy writes the selected plain text including U+FFFC. Paste inserts text and creates no block. A test records this.

**The example shows no moving video.** Decoded movie frames reach the screen only through the region pass of `editor_video` (`encode_region`), and the editor window has none. Attaching playback there would give sound without a picture. The block shows "Video: clip.mov" and "Playback is available in the workspace". Inserting, aligning, deleting, saving and reopening work. This stays open in section 13.

**Command-Option-T is new.** Rust has no key for its toolbar. The workspace leaves Option chords to the pane, as `code_switch_key` shows (`events.odin`).

**No Lean proof.** The arithmetic is a row sum, a maximum plus one and byte sums below 2^32. Boundary tests cover them. The loader is concurrent and gets a Quint model.

## 5. Package boundaries

```
rich_images      + Picture, Picture_Source, adopt
rich_media       new: loader with one worker. Imports page, page_images, rich_images.
rich_editor      + editing.odin, embedded.odin, window_chrome.odin. No thread, no file.
rich_tools       new: toolbar and file choice. Imports widgets, rich, rich_commands, rich_editor.
rich_tools/sheet new: the only package here that imports gekko dialogs/file_sheet.
workspace_host   + rich_tools.odin
workspace_host/consumer  sets rich_editing
examples/rich_editor     + tools.odin
```

- `rich_editor` imports neither `rich_media` nor `rich_tools`. It sees a `Picture_Source` of procedures.
- `rich_tools` knows no strip, window or painter.
- No new package binds Metal, AppKit or CoreText.

## 6. Public API

### `odin/rich_images/pictures.odin`

```odin
Reason :: enum u8 {None, Not_Found, Not_A_File, Too_Large, Unreadable, Not_An_Image, Limit}
Picture_State :: enum u8 {Loading, Ready, Failed}

// Ready transfers the bitmap to the caller, exactly once.
Picture :: struct {state: Picture_State, reason: Reason, bitmap: page.Rgba_Bitmap}

// Main thread only. poll starts an unknown source. drop forgets one that nobody wants.
Picture_Source :: struct {
	user: rawptr,
	poll: proc(user: rawptr, src: string) -> Picture,
	drop: proc(user: rawptr, src: string),
}

reason_text :: proc(r: Reason) -> string // static

// Takes the bitmap only when ok. Refuses key 0, a full set and bytes beyond the budget.
adopt :: proc(s: ^Set, bitmap: ^page.Rgba_Bitmap, key: u64) -> (id: u64, ok: bool)
```

| Reason | Text |
| --- | --- |
| Not_Found | file not found |
| Not_A_File | not a regular file |
| Too_Large | larger than 16 MiB |
| Unreadable | cannot be read |
| Not_An_Image | not a supported image |
| Limit | too many pictures in this document |

### `odin/rich_media/loader.odin`

```odin
MAX_REQUESTS :: 64
MAX_ENCODED  :: 16 << 20 // equals page_images.MAX_INLINE_ENCODED
EDGE         :: 800
MAX_PICTURE  :: EDGE * EDGE * 4
MAX_READY    :: 4 * MAX_PICTURE
CHUNK        :: 1 << 20

// Zero initialize. Stable address from open to close. The allocator must be thread safe.
Loader :: struct {/* private fields */}

open    :: proc(l: ^Loader, allocator: runtime.Allocator) -> bool // false leaves l zero
source  :: proc(l: ^Loader) -> ri.Picture_Source
pending :: proc(l: ^Loader) -> bool
close   :: proc(l: ^Loader) // stop, join the worker, free. Repeatable, accepts a zero Loader

// Worker steps, in steps.odin. The worker thread runs exactly these procedures. They are
// public because odin/rich_media/replay is another package. Hosts never call them.
Step   :: enum u8 {Idle, Job, Stopped}
Job    :: struct {id: u64, src: string} // src is borrowed from the entry until work_finish
Counts :: struct {queued, loading, ready: int, created, taken, freed: u64}

open_manual :: proc(l: ^Loader, allocator: runtime.Allocator, max_ready: int) -> bool // open without a thread
work_begin  :: proc(l: ^Loader) -> (Job, Step) // never waits. Idle: no job, or no room for a result
work_finish :: proc(l: ^Loader, job: Job, reason: ri.Reason, bitmap: ^page.Rgba_Bitmap) // always takes the bitmap
stop        :: proc(l: ^Loader) // no job starts after it, a late result is freed
counts      :: proc(l: ^Loader) -> Counts
```

These declarations are always compiled. There is no `RICH_MEDIA_REPLAY` or other build switch. `open` passes `MAX_READY` as `max_ready`. A driver that used `open_manual` finishes its job before `close`, as the thread does before it is joined.

### `odin/rich_editor`

```odin
// blocks.odin, additive fields. The zero values keep today's behaviour.
Block_Config :: struct {
	// existing fields
	pictures:       ri.Picture_Source, // replaces images.resolve when poll is set
	caller_customs: bool, // customs go to the caller's media provider
	label_videos:   bool, // without a media observer, label videos here
	video_failed:   proc(user: rawptr, id: u64) -> bool, // asked after the observer painted
	video_user:     rawptr,
}

// editing.odin
// A host-owned edit without focus: Insert, Toggle_Style, Align, Insert_Element.
// Busy while composing or busy, Invalid for another kind. Focus is unchanged.
edit :: proc(p: ^Panel, event: Event) -> Result
// Adds an empty drawing to the pool and its anchor to the text, as one history entry.
insert_drawing :: proc(p: ^Panel, title: string) -> Result
composing :: proc(p: ^Panel) -> bool
// Takes finished pictures and drops unwanted requests. True when the picture changed.
service_blocks :: proc(p: ^Panel) -> bool
blocks_pending :: proc(p: ^Panel) -> bool
// Paints a placeholder inside a media callback. False without attached blocks.
label_media :: proc(p: ^Panel, label: string, enc: ^gm.Encoder, req: ^rp.Media_Draw) -> bool

// embedded.odin
// Prepares and encodes into the caller's open frame and encoder, with blocks and observer.
// On every result the caller completes or aborts the frame, then calls retire_block_frame.
encode_embedded :: proc(p: ^Panel, painter: ^rp.Painter, frame: rp.Frame_Handle,
                        enc: ^gm.Encoder, media: rp.Media_Provider) -> (gen: u64, err: Error)

// window_chrome.odin
// Fixed controls above the panel in the editor window. Main thread only.
Window_Chrome :: struct {
	user:    rawptr,
	open:    proc(user: rawptr, p: ^Panel, w: ^window.Window, r: ^gm.Renderer) -> bool,
	encode:  proc(user: rawptr, cmd: ^gm.Command, pass: ^gm.Pass, pixels: [2]int, logical: [2]f64) -> bool,
	retired: proc(user: rawptr), // once per successful encode, after completion or abandonment
	pointer: proc(user: rawptr, event: Event) -> (owned: bool, result: Result),
	key:     proc(user: rawptr, key: string, mods: window.Modifiers, repeat: bool) -> (owned: bool, result: Result),
	service: proc(user: rawptr) -> Result,
	pending: proc(user: rawptr) -> bool,
	close:   proc(user: rawptr), // before the renderer and the view go away
}
run_chrome_window :: proc(p: ^Panel, config: window.Config, client: Client, chrome: Window_Chrome) -> (window.Result, Error)
```

### `odin/rich_tools`

```odin
Action :: enum u8 {Bold, Italic, Underline, Strike, Left, Center, Right, Image, Video, Drawing}
Media  :: enum u8 {Image, Video}
Choice :: enum u8 {Pending, Chosen, Cancelled, Failed}

Chooser :: struct {
	user:   rawptr,
	begin:  proc(user: rawptr, media: Media) -> (request: u64, ok: bool), // nonzero when ok
	poll:   proc(user: rawptr, request: u64, out: []u8) -> (Choice, int),
	cancel: proc(user: rawptr, request: u64),
}

Measure :: proc(user: rawptr, label: string) -> widgets.Metric

// Zero initialize. Stable address from open to close.
Tools :: struct {/* private fields */}

open    :: proc(t: ^Tools, p: ^re.Panel, chooser: Chooser, measure: Measure, user: rawptr, allocator: runtime.Allocator) -> bool
close   :: proc(t: ^Tools) // cancels the request, repeatable
height  :: proc(t: ^Tools, width: f64) -> f64
layout  :: proc(t: ^Tools, viewport: [2]f64, scale: int, area, clip: widgets.Rect) -> bool
rows    :: proc(t: ^Tools) -> []widgets.Row // borrowed until the next layout
state   :: proc(t: ^Tools) -> ^widgets.State
pointer :: proc(t: ^Tools, e: widgets.Event) -> (owned: bool, r: re.Result)
key     :: proc(t: ^Tools, name: string, mods: window.Modifiers, repeat: bool) -> (owned: bool, r: re.Result)
blur    :: proc(t: ^Tools) // leaves keyboard mode and disarms
focused :: proc(t: ^Tools) -> (Action, bool)
service :: proc(t: ^Tools) -> re.Result // applies one waiting choice
pending :: proc(t: ^Tools) -> bool
press   :: proc(t: ^Tools, a: Action) -> re.Result // the one path of mouse, key and accessibility
label   :: proc(a: Action) -> string // visible text, as in Rust
name    :: proc(a: Action) -> string // accessible name
```

| Action | Label | Accessible name |
| --- | --- | --- |
| Bold, Italic, Underline, Strike | B, I, U, S | Bold, Italic, Underline, Strikethrough |
| Left, Center, Right | Left, Center, Right | Align left, Align center, Align right |
| Image | + Image | Insert image |
| Video | + Video | Insert video |
| Drawing | + Drawing Canvas | Insert drawing |

`odin/rich_tools/sheet` has `chooser(s: ^Sheet) -> rt.Chooser`. `Sheet` holds a procedure that returns the window number, sampled just before each `file_sheet.begin`.

### `odin/workspace_host`

```odin
// Config additions
rich_editing: bool,
// Zero selects the native sheet, except in a silent run, where choosing is unavailable.
rich_chooser: rt.Chooser,
```

## 7. Behaviour

### Toolbar

- Rows start 4 points inside the area, are 4 points apart and break before a button that would cross the right edge. A button wider than the area stands alone and is clipped.
- The workspace takes the toolbar band from the top of the Rich body, at most half of it. Rows beyond that are clipped.
- Command-Option-T enters keyboard mode at the last used button. Left, Right, Tab and Shift-Tab move and wrap. Space and Return press once. Escape leaves. A letter, a press in the text or losing the pane leaves the mode, and the letter is then typed.
- `repeat` has no default, so no caller can forget it. A repeated Space, Return, Escape or Command-Option-T is owned and does nothing. Repeated arrows and Tab still move.
- `Tools` remembers the last key it owned. A repeat of that key stays owned after keyboard mode ended, until any key arrives that is not a repeat. Otherwise a held Return on **Center** would type new lines into the text, because the first press gives the keyboard back.
- After an insertion or an alignment the text has the keyboard again. After a style button keyboard mode stays.
- While composing, all buttons are disabled. The host lays the toolbar out again when `composing` changes.

### File choice

`press(.Image)` starts a request. While one is live, both media buttons are disabled. `service` polls it. A chosen path that is not valid UTF-8 or contains NUL is refused as Failed. The path is kept in `Tools` until `edit` accepts it, so Busy only delays it. The insertion uses the selection of that moment, as in Rust. A failed choice changes nothing and the button works again.

### Pictures

`sync_images` asks `pictures.poll` for each uncached source that has not failed:

- Loading marks the entry as pending.
- Ready goes to `adopt`. A refusal destroys the bitmap and records Limit.
- Failed records the reason.

`service_blocks` first calls `drop` for every pending source that no element references, then polls the rest. It runs `sync_images` again and calls `visual_damage` only when an entry left Loading. A document load or `close_blocks` drops every pending source. A failed entry is retried after the next successful load, which is today's rule.

The worker opens the file with `CLOEXEC` and `NONBLOCK`, requires a regular file with `fstat`, refuses more than 16 MiB and reads chunks of 1 MiB. It checks stop and cancel between chunks and before decoding. A file that grows during the read is refused after 16 MiB + 1 byte. `ENOENT` and `ENOTDIR` mean Not_Found, a successful open of anything but a regular file means Not_A_File, and every other failure of open, `fstat` or read means Unreadable. Before it takes a job it waits until the ready bytes plus one maximal picture fit `MAX_READY`.

A path is used as stored. A relative path resolves against the working directory, as in Rust. Nothing is downloaded.

### Movies in the workspace

`video_attach` is split: `video_mount(b)` creates the mount and `video_attach` keeps its `Config.video` condition. With `rich_editing`, `rich_tools_service` mounts once a Video element exists. The mount then stays until the pane ends, so undo and redo do not tear it down. A failed mount is not tried again for this pane.

`rich_configure` inserts the movie of `Config.video` on the first layout after a mount exists (`rich.odin:118`). A lazy mount must not trigger that, or it would add an empty second movie. The condition becomes `b.video != nil && !b.video_inserted && len(b.ws.cfg.video) > 0`. With `Config.video` set nothing changes.

`video_element` returns the first movie that is visible in the current layout, otherwise the first one. Other movies show matte, poster and controls. `Block_Config.video_failed` reports a resident whose binding is not current, and `ordered_media` then paints "Video unavailable: {file name}" over the matte. A failed mount leaves the block with the label "Video: {file name}".

### Quote

`book_pointer` calls `quote_take` after `book_select` succeeded, if `rich_editing` is set, `b.kind` is `.Reader` and `p.selection.kind` is `.Selection_Extracted`. `book_select` also succeeds when it clears a selection, and it moves the event out, so `out.event.kind` is no use after the call. `quote_take` stores the finished text, `> ` + selection + LF, in `Workspace.quote`. It is never empty, so its length says whether a quote waits. A failed allocation fails the workspace, as other allocations there do. A newer selection replaces a waiting one. `rich_tools_service` applies it outside every callback:

1. No live Rich pane: free it.
2. `re.edit` with Insert. Busy: keep it for the next turn.
3. Applied: settle the result, free the text and call `focus(ws, rich key)`.

Rust sends OpenAdjacent. For a pane that is already open this focuses it, which `focus` does. An empty text still inserts `> ` and LF, because Rust does.

## 8. Ownership and failure paths

| Object | Owner | Ends |
| --- | --- | --- |
| Source string in the loader | loader entry | taken, failed, dropped or closed |
| Encoded bytes | worker, local | before the result is published |
| Bitmap | worker, then entry under the mutex, then `rich_images.Set` | set discard |
| Request | `Tools` | polled terminal, or cancelled by `close` |
| Chosen path | `Tools`, fixed buffer | after the edit |
| Quote, with prefix and LF | `Workspace` | applied, replaced or destroyed |
| Blocks, Tools, Loader of the workspace | `^Rich_Kit` on the heap, `Pane_Box.kit` | `kit_close` |

**Close order in the workspace.** Movie mount, `Tools`, `close_blocks`, `Loader`, panel, painters. `close_blocks` returns Busy while a ticket is pinned, and the existing retirement then tries again. Because `Rich_Kit` is a heap object, the Loader and Blocks never move.

**Loader entries.** They are heap objects in a fixed array of pointers. All fields are guarded by one mutex. The worker keeps the pointer of the entry it is loading. `drop` on that entry marks it cancelled and the worker frees it. `close` sets stop, wakes the worker, joins with `thread.destroy`, then frees the entries.

**Thread creation fails.** `open` returns false. The host attaches blocks with a source that always reports Unreadable, so text editing keeps working.

**Allocation fails.** In the worker the entry becomes Failed with Unreadable. In an edit the command returns `.Allocation` and the document is unchanged. `insert_drawing` appends to the pool first. If the anchor fails, the pool keeps an unreferenced drawing, which the save filters out.

**Encode fails.** `encode_embedded` pins what it recorded even on an error. The caller aborts the frame and calls `retire_block_frame`.

**Slow volumes.** One `read` or `open` on a dead network volume cannot be interrupted, so closing can wait for that single call. This is stated, not solved.

**Sheet still open at close.** `Tools.close` cancels it while the window is alive.

## 9. Files

| File | Change |
| --- | --- |
| `odin/rich_images/pictures.odin`, `pictures_test.odin` | new |
| `odin/rich_media/loader.odin`, `steps.odin`, `loader_test.odin`, `loader.qnt`, `replay/main.odin` | new |
| `odin/rich_editor/editing.odin`, `embedded.odin`, `window_chrome.odin`, `editing_test.odin` | new |
| `odin/rich_editor/blocks.odin` | config fields, `sync_images`, labels |
| `odin/rich_editor/dispatch.odin` | three conditions |
| `odin/rich_editor/draw.odin` | label after a failed video |
| `odin/rich_editor/window.odin` | chrome and block service hooks |
| `odin/rich_tools/tools.odin`, `tools_test.odin`, `sheet/sheet.odin` | new |
| `odin/workspace_host/rich_tools.odin` | new: kit, band, paint, keys, quote, accessibility |
| `odin/workspace_host/draw.odin`, `rich.odin`, `pane.odin`, `embeds.odin` | encode, retire, close, bands, label, condition of the movie insertion |
| `odin/workspace_host/video_pane.odin`, `video/mount.odin` | lazy mount, element choice, retire |
| `odin/workspace_host/workspace.odin`, `native.odin`, `schedule.odin`, `book.odin` | config, close, service, quote |
| `odin/workspace_host/events.odin` | wiring only |
| `odin/workspace_host/consumer/config.odin`, `main.odin`, `rich_tools_test.odin` | opt-in and stage tests |
| `examples/rich_editor/main.odin`, `tools.odin`, `tools_test.odin`, `README.md` | toolbar and blocks |
| `tests/rich_blocks/` | Rust fixture, native fixture, mutation controls |
| `mise.toml`, `ODIN-PARITY.md`, `odin/rich_editor/block-design.md` | task, status, contract |

Diagram and Draw panes are not touched.

## 10. Quint model

`odin/rich_media/loader.qnt` models two sources, three entries and one worker. The third entry is needed when a source is asked for again while its dropped request is still loading. An entry is Free, Queued, Loading, Ready or Failed and has a cancelled flag. The model counts ready bitmaps with a limit of one, so the wait is reachable. The actions are `ask`, `drop`, `take`, `beginWork`, `finishGood`, `finishBad`, `stop` and `join`.

Invariant `safe`:

- at most one entry is Loading
- ready bitmaps never exceed the limit
- created = taken + freed + ready
- no result is handed out for a dropped request
- after `join` no entry and no bitmap remains

Named runs: `lateResultAfterDropTest`, `askAgainAfterDropTest`, `readyLimitReleasesTest`, `closeWhileLoadingTest`, `failureKeepsReasonTest`.

The replay drives the real `Loader` through the public steps of section 6. It opens it with `open_manual` and `max_ready = MAX_PICTURE`. One ready bitmap of any size then leaves no room for a maximal one, which gives the limit of one. The actions map as follows:

| Model | Real call |
| --- | --- |
| `ask`, `take` | `poll` of the `Picture_Source` |
| `drop` | `drop` of the `Picture_Source` |
| `beginWork` | `work_begin` returns Job. Where the model has no such step, it returns Idle or Stopped |
| `finishGood`, `finishBad` | `work_finish` with a small bitmap, or with a reason |
| `stop`, `join` | `stop`, then `close` once no entry is Loading |

After each step the driver compares `counts` with the trace. The state, reason and bitmap that `poll` returns are compared for `ask` and `take` only, because `poll` itself queues and takes. Expected values never enter the loader. The driver runs under a tracking allocator, so a lost bitmap fails it. It uses relative imports only, because `raven quint` builds the runner without flags. Its real-thread counterpart in section 11 covers what this leaves out: the wait, the wake and the join.

## 11. Acceptance tests

Expected values come from Rust, from the format or from arithmetic, never from printed Odin output.

| Test | Independent expectation |
| --- | --- |
| `rich_tools.labels_follow_rust` | the ten labels in the order of `view.rs` 487–518 |
| `rich_tools.rows_wrap` | with every advance 40: button 56, step 60. An area of 188 has 180 usable, so rows hold 3, 3, 3, 1 |
| `rich_tools.release_elsewhere` | down on Left, up on Center: no edit |
| `rich_tools.keyboard` | from Bold, Shift-Tab reaches Drawing. A Return and three repeats on Image start one request. The same on Center gives one history entry and no new line. The same on Bold toggles once and keeps keyboard mode. A fresh Return after Center is not owned |
| `rich_tools.composition_is_kept` | mark `にほん`, press each action: text, mark and history length are unchanged. A path chosen before is inserted once after the commit |
| `rich_tools.choice_once` | an injected chooser returns Chosen twice: one element. Close cancels the live request |
| `rich_editor.edit_without_focus` | an unfocused Align is applied and `p.focused` stays false. `dispatch` of the same event stays without effect |
| `rich_editor.one_step_each` | align, image, video, drawing, quote: history grows by 1 each, and five undos give the first JSON byte for byte |
| `rich_editor.empty_drawing_saved` | the JSON has one canvas with the anchor's id |
| `rich_editor.drawing_id_skips_anchor` | pool id 3 and anchor id 9 give 10 |
| `rich_editor.copy_paste_is_text` | copying `a` U+FFFC `b` writes the bytes 61 EF BF BC 62. Paste adds no element |
| `rich_images.adopt_limits` | the 65th picture is refused and the caller still owns it. The same for a bitmap whose bytes are not width × height × 4 |
| `rich_media.reasons` | missing path: Not_Found. Directory and FIFO: Not_A_File, the FIFO without a writer. A sparse file of 16 MiB + 1 byte: Too_Large. A regular file with mode 0: Unreadable. Text bytes: Not_An_Image. The test fails with a clear text when it runs as root, because root can read the file |
| `rich_media.picture_is_bounded` | a generated 1600 × 400 PNG becomes 800 × 200 |
| `rich_media.unwanted_results_do_not_stall` | drop six requests, then a seventh becomes Ready |
| `rich_media.close_while_loading` | no leak under the tracking allocator |
| `main.rich_toolbar_at_1x`, `_at_2x` | clicks through the strip host align, insert and draw. A two-colour PNG gives both colours at positions computed from its slot |
| `main.rich_missing_image_label` | the `labeled` hook reports the exact two lines |
| `main.rich_drawing_in_flight_close` | close with both slots pinned, then destroy: no debt |
| `main.rich_pdf_pages` | the page 1 slot has page ink. Page 99 shows the label, not only the quad |
| `main.rich_movie_mounts_on_insert` | no mount before, one after, and one again after undo and redo. After three more layouts there is still one Video element, with the chosen path, and the history grew by 1. A missing file gives the failure label |
| `main.reader_quote_focuses_rich` | the text grows by `> ` + selection + LF, focus is Rich and one undo restores it. A click that only clears the selection adds nothing |
| `main.reader_quote_waits_for_composition` | nothing during the mark, one quote after it |
| `main.scans_do_not_quote` | Rich is unchanged |
| `main.saved_blocks_reopen` (example) | save and load through a fresh panel gives equal JSON |
| `main.rust_document_round_trip` (example) | see below |

**Rust file.** `tests/rich_blocks/rust-document.json` is written by the original codec. Use the harness of `tests/codec_oracle` (`reference.rs`, `reference.py`) and record the command and the commit in the test. The document has two alignments, an image, a video with a poster, an unknown custom, two canvases in non-ascending id order and an unreferenced block order that differs from the ids. If that harness cannot be run, report the test as not delivered. Do not write the file by hand and call it Rust output.

**Native fixture.** `tests/rich_blocks/main.odin` runs a never-shown, unattended window like `tests/stream_pane`. It checks:

- the installed text client still composes and commits Japanese after the accessibility bridge attached
- the bridge publishes ten buttons with the names of section 6
- a press through the bridge aligns the line
- Command-Option-T and Return reach the toolbar
- the bridge detaches and the pane session unbinds in both orders that occur, pane blur and window close

It uses an injected chooser. No test calls `file_sheet.begin`, because that would show a sheet.

### Mutation controls

`tests/rich_blocks/controls.py` changes a private copy and requires the named test to fail for the stated reason. A build failure is not a pass.

| Name | Change | Must fail |
| --- | --- | --- |
| `composition-guard` | remove the composing check in `edit` | `rich_tools.composition_is_kept` |
| `drawing-pool` | insert the anchor without the pool row | `rich_editor.empty_drawing_saved` |
| `block-retire` | remove `retire_block_frame` in `rich_retire_proc` | `main.rich_drawing_in_flight_close` |
| `unwanted-ready` | do not free a dropped Ready entry | `rich_media.unwanted_results_do_not_stall` |
| `movie-seed` | remove the `Config.video` condition in `rich_configure` | `main.rich_movie_mounts_on_insert` |
| `key-repeat` | ignore `repeat` in `rich_tools.key` | `rich_tools.keyboard` |
| `quote-source` | quote from Scans as well | `main.scans_do_not_quote` |

## 12. Mise task

Add `"verify:rich-blocks"` to the end of `[tasks.test] depends`, directly before `"verify:safety"`. No task named `verify:suite-tasks` exists in `mise.toml` at this commit. If the integration branch has it by then, this entry satisfies it.

```toml
[tasks."verify:rich-blocks"]
description = "Verify the Rich toolbar, media blocks, picture loader and Reader quotes with mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
d="$RAVEN_RUN_DIR"
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" odin/rich_media --require odin/page_images --require odin/rich_images --forbid odin/rich_editor --forbid odin/workspace_host --forbid vendor/gekko/window --forbid vendor/gekko/gputest
python3 -B "$deps" odin/rich_tools --require odin/widgets --require odin/rich_editor --forbid odin/strip_window --forbid odin/workspace_host --forbid odin/rich_media --forbid vendor/gekko/dialogs --forbid vendor/gekko/gputest
python3 -B "$deps" odin/rich_tools/sheet --require odin/rich_tools --require vendor/gekko/dialogs/file_sheet --forbid odin/workspace_host --forbid vendor/gekko/gputest
python3 -B "$deps" odin/rich_editor --forbid odin/rich_media --forbid odin/rich_tools --forbid vendor/gekko/dialogs --forbid vendor/gekko/gputest
q=odin/rich_media/loader.qnt
.raven/raven quint check "$q"
mkdir -p "$d/traces"
quint test "$q" --match 'Test$' --backend rust --seed=12345 --out-itf "$d/traces/{test}.itf.json"
for name in lateResultAfterDrop askAgainAfterDrop readyLimitReleases closeWhileLoading failureKeepsReason; do
  test -s "$d/traces/${name}Test.itf.json"
done
RAVEN_RUNNER=odin/rich_media/replay .raven/raven quint replay "$d/traces"/*.itf.json
RAVEN_RUNNER=odin/rich_media/replay .raven/raven quint test "$q" safe 100 60 12345
suite() {
  count=$1; log=$2; binary=$3; package=$4; tests=$5; shift 5
  if ! odin build "$package" -build-mode:test "$@" -out:"$binary" >"$log" 2>&1; then cat "$log"; exit 1; fi
  if ! "$binary" -tests:"$tests" >>"$log" 2>&1; then cat "$log"; exit 1; fi
  cat "$log"
  grep -Eq "Finished $count tests? in" "$log"
}
media=rich_media.reasons,rich_media.picture_is_bounded,rich_media.unwanted_results_do_not_stall,rich_media.close_while_loading
images=rich_images.adopt_limits
tools=rich_tools.labels_follow_rust,rich_tools.rows_wrap,rich_tools.release_elsewhere,rich_tools.keyboard,rich_tools.composition_is_kept,rich_tools.choice_once
editing=rich_editor.edit_without_focus,rich_editor.one_step_each,rich_editor.empty_drawing_saved,rich_editor.drawing_id_skips_anchor,rich_editor.copy_paste_is_text
stage=main.rich_toolbar_at_1x,main.rich_toolbar_at_2x,main.rich_missing_image_label,main.rich_drawing_in_flight_close,main.rich_pdf_pages,main.rich_movie_mounts_on_insert,main.reader_quote_focuses_rich,main.reader_quote_waits_for_composition,main.scans_do_not_quote
example=main.saved_blocks_reopen,main.rust_document_round_trip
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
  set -- -collection:emaki=odin -vet -o:$mode -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
  suite 4 "$d/media-$mode.log" "$d/media-$mode" odin/rich_media "$media" "$@"
  suite 1 "$d/images-$mode.log" "$d/images-$mode" odin/rich_images "$images" "$@"
  suite 6 "$d/tools-$mode.log" "$d/tools-$mode" odin/rich_tools "$tools" "$@"
  suite 5 "$d/editing-$mode.log" "$d/editing-$mode" odin/rich_editor "$editing" "$@"
  suite 9 "$d/stage-$mode.log" "$d/stage-$mode" odin/workspace_host/consumer "$stage" "$@"
  suite 2 "$d/example-$mode.log" "$d/example-$mode" examples/rich_editor "$example" "$@"
done
odin test odin/rich_media -collection:emaki=odin -debug -o:none -sanitize:thread -define:ODIN_TEST_NAMES=rich_media.unwanted_results_do_not_stall,rich_media.close_while_loading -out:"$d/media-thread"
python3 -B tests/rich_blocks/check.py "$d/check" "$d"
'''
```

`tests/rich_blocks/check.py RUN_DIR SUITE_DIR` builds and runs the native fixture and then the mutation controls. It uses the clean suite binaries of `SUITE_DIR` as baselines, takes its modes from `scripts/check_modes.py` and follows `tests/stream_pane/check.py`.

## 13. Left open

- **Moving video in `examples/rich_editor`.** The editor window needs a region pass.
- **Posters.** Rust opens the poster path. Odin shows only preloaded posters. The toolbar inserts none.
- **Several movies at once.** One decoded picture is shown at a time.
- **Editing alt text, size or crop.** Rust has no such controls either.
- **Saving from the workspace.** Neither program saves Rich there.
- **More than 64 pictures or 64 MiB.** Later pictures show the Limit text.
- **VoiceOver by hand** and a visible window run.

Rows 163, 178, 95 and 156 of `ODIN-PARITY.md` therefore get updated text but **no tick**.

## 14. Gekko gaps

1. **Region pass for an editor window.** Needed: a helper that lets a window host append decoded video regions to its own command, with receipt and retirement. Today the logic is in `odin/workspace_host/video`. Until then the example shows the placeholder.
2. **Interruptible file read.** Needed: `read_file(path, limit, cancel) -> (bytes, reason)` with a deadline for `open` and `read`. Emaki now has this pattern in `examples/rich_editor/main.odin` (`load`) and in the new loader. The loader uses plain POSIX calls and binds no framework.
3. **A sheet driver for tests.** `file_sheet` has a private presenter hook. A public recording presenter would let clients test `rich_tools/sheet` without showing a sheet.
4. **Duplication with Bukko was not examined.** That repository is outside this checkout. The toolbar band, the wrapping rows and the picture loader are candidates to compare.
5. **Accessibility elements and the text client on one view.** `accessibility.attach` gives the view a new runtime subclass. `ime` finds the session slot only when `class_conformsToProtocol(object_getClass(view), NSTextInputClient)` holds, and that call does not look at superclasses, so `ime.attach` then returns `Not_Installed`. Needed: `ime.slot_ptr` accepts a subclass of an installed class, or the bridge adds the protocol to its subclass. Seen on 2026-12-28: with the bridge attached the fixture stopped at `text_client.odin` with `Component` before its first frame. The bridge is left out of the workspace and the example, as step 17 provides.
6. **No wake for an accessibility press.** `next_press` must be polled. A client needs a wake callback before the bridge can be attached without a steady service timer.

Gap 5 means that the buttons have no native accessible names. Nothing else is blocked by these gaps.

## 15. Implementation instructions

Read `odin-safety/SKILL.md` and GUIDE sections 1, 3, 5, 7 and 8 first. Work in this order. After each step run the gate type check from the task prompt. In its `prebuild` mode it does not fail for a package that is absent from the base commit. It prints "left to its build". For the new packages `rich_media`, `rich_media/replay`, `rich_tools` and `rich_tools/sheet` treat that line as a failure and run `odin check PACKAGE -vet` (with `-no-entry-point` for a library) to see the error. These packages use relative imports and need no line in `needs-build.txt`. The fixture `tests/rich_blocks` imports through `emaki:` like `tests/stream_pane`, which a plain check refuses for that reason. Check it with `-collection:emaki=odin` and give it a line with this reason.

1. **`rich_images/pictures.odin`.** Add the types, `reason_text` and `adopt`. Reuse `reserve`, but compare the real bitmap size with `MAX_BYTES - s.bytes`. Copy the slot bookkeeping of `add`. Refuse a nil or empty bitmap and one whose length is not width × height × 4, because `discard` subtracts that product. On refusal leave the bitmap with the caller.
2. **`rich_media`.** Implement section 7 and the entry rules of section 8.
   - `poll` for an unknown source clones it and queues it. A full table returns Loading and stores nothing.
   - Ready and Failed free the entry when they are taken.
   - Start the worker with the `^Loader` and the comment `// lifetime: the owner joins in close before it frees the Loader`. Pass the allocator explicitly for results.
   - Put an autorelease pool around each decode, as `odin/page_images/threads_test.odin` or its callers do.
   - Split the worker into `work_begin`, the file and decode step without the lock, and `work_finish`, public as in section 6. The thread waits on the condition only when the step is Idle. It holds the mutex from that decision to the wait, so no wake is lost: put the body of `work_begin` in a private procedure that expects the lock.
   - `poll` and `drop` skip cancelled entries when they look for a source.
3. **Model and replay.** Write `loader.qnt` and `replay/main.odin` from section 10. Follow the layout of `odin/pdf_cache/replay`. Use no private name of `rich_media` and no `-define`.
4. **`rich_editor/dispatch.odin`.** Replace `p.focused` by `input_open(p)` in `.Toggle_Style`, `.Align` and `.Insert_Element`. Change nothing else there. Run the silent editor tests. If one of them requires these events to be refused under a grant, keep `p.focused` and add a private flag that only `edit` sets.
5. **`rich_editor/editing.odin`.**
   - `edit`: check panel, kind, `busy`, `comp.active` and an existing grant, then set `p.grant`, call `dispatch` and clear the grant on every exit.
   - `insert_drawing`: refuse while composing, compute the id with an overflow check at `max(u64)`, build the empty `Canvas_Doc` with `drawing.canvas_init`, call `rc.append_canvas`, destroy the local and insert `rich.Canvas` through `edit`.
   - `service_blocks` and `blocks_pending` as in section 7, under the busy guard.
6. **`blocks.odin`.** Add the config fields and give `Image_Entry` a `pending` flag and a `reason`.
   - `sync_images` runs when `resolve` or `pictures.poll` is set. The old path stays as it is.
   - `blocks_draw`: a pending image paints "Loading image…". A failed one paints the prefix and alt, then a line break and the reason if there is one. An empty alt stays empty, as in Rust (`blocks.rs` 43–52).
   - With `caller_customs` return unclaimed for customs. With `label_videos` and no observer paint the video label.
   - Drop pending sources in `destroy_images`.
7. **`draw.odin`.** In `ordered_media`, after a successful `draw_video`, ask `video_failed` and paint "Video unavailable: {file name}" through `draw_prefixed`.
8. **`embedded.odin`.** Hold `p.busy` for the whole call. Set `media_encode` exactly as `encode_frame` does, call `prepare_locked`, refresh the generation, call `rp.encode_panel`, call `blocks_pin` on success and on failure, and clear `media_encode`. Do not begin or abort the frame.
9. **`window_chrome.odin` and `window.odin`.** Pass the chrome through `run_window_impl` with a defaulted parameter, like `layer`.
   - Set `frames.single` when a chrome is present, because `widgets/paint.View` has one ticket.
   - `host_encode`: after a successful `encode_frame` call `chrome.encode`. On failure abort the frame with `abort_slot` and return `.Paint`.
   - Mark the slot, and call `retired` in `retire_slot` and on every early exit after a successful chrome encode.
   - `host_pointer`: offer the event to the chrome before `dispatch`. Settle its result.
   - `route_key` and `route_equivalent`: offer the key unless the panel composes or the session has marked text. Both already receive an `ime.Key_State`. Take `repeat` from its `is_repeat` and Space, arrows and Escape from its `key_code`. No new AppKit call is needed. In `route_key` an owned key returns `.Consumed`, so it is never interpreted as text.
   - `service_body`: before `h.busy = true` call `chrome.service` and settle it. After `service_media` call `service_blocks`.
   - `timer_needed`: add `blocks_pending` and `chrome.pending`.
   - Call `chrome.open` after `host_bind`. Call `chrome.close` before `host_unbind`, but release its GPU parts only after the frames drained. If one call cannot do both, split it into `detach` and `close` and record that here.
10. **`rich_tools`.** Build items with stable ids 1 to 10 and the action as `widgets.Action`. Measure once per open. `layout` stages and publishes only when size, area, clip, enabled state or scale changed. `key` follows the repeat rules of section 7. `blur` keeps the remembered key. `press` is the only procedure that edits.
11. **`rich_tools/sheet`.** Map `Status` as follows: Pending to Pending, Chosen to Chosen, Cancelled to Cancelled, the rest to Failed. Titles are "Choose image" and "Choose video". Pass no extensions.
12. **`workspace_host/rich_tools.odin`.** Create `Rich_Kit {loader, blocks, tools, sheet, chrome data}` in `rich_init` when `rich_editing` is set, after the panel is ready. Configure blocks with `caller_customs = true`.
    - Bands: in `compute_bands`, for a Rich box with a kit, cut the toolbar from the top of `b.body` before `body_clip` is computed.
    - Paint: `canvas_fill` and `canvas_text` for the boxes of `widgets.State`, with the constants `TOOL_*` and a 2 point frame for the keyboard focus. Call it from `rich_draw` after the custom operation. `rich_draw` returns early when `body_clip` is empty (`draw.odin:96`). Paint the band there too when its own clip is not empty. Fill the band with `RICH_BG`, since the body fill no longer covers it.
    - Pointer: a procedure shaped like `lasso_control_pointer`. Add the toolbar to `pointer_hit`.
    - Keys: call the toolbar first in the `.Rich` key case, with `ev.is_repeat`. `rich_key_name` has no name for Space (code 49) and `t`, so the toolbar procedure names them itself. Leave `rich_key_name` unchanged, and leave keyboard mode in the `.Rich` text case.
    - Blur: call `blur` in `pane_focus` and in `pane_cancel_local`.
    - Service: `rich_tools_service(ws)` in `schedule_dispatch` directly after `video_service`, and `rich_tools_demand(ws)` in `service_needed`. It settles results with `rich_settle_result`.
13. **Encode and retire.** In `rich_encode_proc` use `encode_embedded` when a kit exists and keep the present calls otherwise. Skip the `video_media` wrapper then, because `ordered_media` reaches the observer itself. After every `complete` and `abort` for a Rich box, including the early failures, call `retire_block_frame` with the frame. Do the same in `poll_capture` of `video/mount.odin`.
14. **Movies.** Add the `Config.video` condition in `rich_configure` first. Then split `video_attach`, change `video_element` and mount lazily as in section 7. Keep the `Config.video` path unchanged.
15. **`embed_missing`.** Keep the quad. When the box has a kit, then paint "PDF page unavailable" with `label_media`. This needs the panel, so pass the box as `user`. The Document pane and the movie capture keep the plain quad.
16. **Quote.** Add `Workspace.quote`, `quote_take` in `book_pointer`, the service part and the release in `destroy` and in `init_unwind`.
17. **Accessibility in the workspace.** Attach one `accessibility.Bridge` in `workspace_setup` after the native view exists, only for a window run with `rich_editing`. Publish after a toolbar layout with a rising generation, invalidate when Rich is not visible, and read `next_press` in the service. Detach in `workspace_close` before `sw.native_close`. The bridge changes the class of the view, so prove with the native fixture that the text client still works. If it does not, leave the bridge out, record the failing case under Gekko gaps and say so in the row.
18. **Consumer.** Add `interactive_config` beside `consumer_config`, which sets `rich_editing`. Use it for `.Interactive` in `main.odin` and in the new stage tests.
19. **Example.** Put toolbar, blocks, loader, sheet, `widgets/paint.View` and bridge in `tools.odin`. The panel viewport starts below the toolbar. Load the document before attaching blocks. Close in the order Tools, blocks, Loader, panel. Update the README: it says there is no media provider.
20. **Tests, fixture, controls and the task.** Write sections 11 and 12. If a test name or count changes, change the task with it.
21. **Existing checks.** Run `test:rich-editor`, `test:rich-paint`, `test:inline-video`, `test:workspace-host`, `verify:packages`, `verify:widgets`, `verify:silent-editor`, `verify:workspace-video`, `verify:stream-pane` and `verify:safety`, then `verify:rich-blocks`. Do not change an existing expectation to make it pass, except where this document names the change.
22. **Status.** Rewrite the open part of rows 95, 156, 163 and 178 with what was run. Correct the sentence about PDF pages. Remove "attach blocks" from the open list of `block-design.md` if it is there. Tick nothing.

## 16. Answers to the design review

Every finding was checked against the code. All four are right in substance and are corrected above.

1. **Second movie from a lazy mount.** Confirmed at `rich.odin:118`. Corrected with the `Config.video` condition, a wider test and the control `movie-seed`.
2. **Replay cannot reach the worker steps.** Confirmed. The steps are now public and there is no build switch. Two details of the finding differ:
   - Setting `RAVEN_ODIN_FLAGS` would not have helped. `build_and_consume` in `vendor/raven/cli/quint.odin` builds the runner without flags.
   - The `prebuild` type check would not have failed. `at_base` in `typecheck.py` excuses a package that is new, so the error would have been hidden until the replay was built. Section 15 therefore asks for a direct check.

   The review also exposed that a limit of one ready bitmap could not be reached in the real loader with two sources. `open_manual` takes the limit for that reason.
3. **No repeat in the key procedures.** Confirmed. Both signatures have it. `NSEvent.isARepeat` need not be read in `window.odin`, because Gekko's `ime.Key_State` already carries `is_repeat`. The rule for a key that is still held after keyboard mode ended is new.
4. **Five reasons from inputs that give four.** Confirmed with a small probe on this machine. Directory and FIFO both open and are not regular files, and mode 0 gives `EACCES`. The test now names the reason for each input.

The three notes that did not block are adopted: the toolbar band with an empty body clip, the size check in `adopt`, and the test for an extracted selection. The last one is made on `p.selection`, because `book_select` empties the event.

## 17. Deviations of the implementation

- **No accessibility bridge** (sections 6, 7 and step 17): see Gekko gap 5. The native fixture therefore checks composition, the toolbar keys, the injected chooser and both unbind orders, not the published buttons or a press through the bridge.
- **`Block_Config.video_hint`** was added: the second line of the video label, borrowed until `close_blocks`.
- **Composition checks in `rich_tools`** are only for Image and Video. Every edit is refused by `edit` itself, so the control `composition-guard` has one check to remove.
- **`tests/rich_blocks/rust_document.py`** writes `rust-document.json` with `tests/codec_oracle/reference.rs` at 6937479572a8e8fa83aecd514469fa73a44d409d.
