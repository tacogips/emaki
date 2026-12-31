# Stream history: wrapping, selection, copy, lasso and hop

Design for slice `emaki-stream-history` (row 179 of ODIN-PARITY.md, slice 7 of the parity audit). Line numbers refer to 2077cb88. The Rust reference is `git show e5101573^:crates/emaki-gpui/src/kit/…`. I read the code and ran two measurement programs (section 2). I ran no repository test, proof or gate. The implementer replaces every "to measure" below with a recorded number.

The history of the composer becomes a wrapped, selectable, read-only text in both hosts:

- the embedded **Stream pane** of the workspace, reached by pointer, keyboard, chrome button and Command chords;
- the **windowed adapter** (`attach`, Code and Rich drafts), through the same procedures.

## 1. Verified gap

| Claim | Evidence |
| --- | --- |
| Long history lines are clipped, never wrapped. The audit is right. | One `History_Row` per hard line, `odin/composer/native/history_layout.odin:219`; painted once from `embedded.odin:223`; at most 4096 bytes are shaped, `embedded.odin:28`, `:163` |
| There is no selection, copy, lasso or hop | A press on the history is swallowed, `odin/workspace_host/stream_pane.odin:159`, and `native/routing.odin:73`; `lasso_offered` omits Stream, `lasso_control.odin:47`; Command-J is refused, `stream_pane.odin:216` |
| Rust used a document view for the history | `stream_composer.rs`, field `history: Entity<DocumentViewPart>`; press, drag, Shift, copy and Command-J in `document_view/interaction.rs` |
| Rust joins entries with one LF | `document_view/model.rs`, `BlockTable::from_stream`. The copied text here does the same |
| Rust follows the end only if it was there | `model.rs`, `capture_anchor` and `restore_anchor` |

Findings the audit does not have:

1. **One U+2028 makes the pane fail.** `history_layout_shape_row` passes raw text to Gekko, which refuses VT, FF, NEL, U+2028 and U+2029 (`vendor/gekko/text/index.odin:84`). `embedded_prepare` then returns false on every frame and `stream_draw` returns `.Failed`. I ran this and got `false`.
2. **Tabs are not expanded** in the history.
3. **A submission forces follow** (`native/adapter.odin`, `submit`), although the view was scrolled up. Rust does not, and the requirement forbids it.
4. **The windowed adapter never follows.** Only `embedded_open` sets `follow`.
5. **The reason for `LINE_BYTE_LIMIT` is out of date.** The comment says 200,000 bytes take minutes. Shaping is now close to linear (section 2). The input keeps its limit; this slice does not touch it.
6. **The strip takes Command-J before a Stream pane sees it.** `Kind.Stream` registers as `.Custom` (`workspace.odin:67`). `host_key` gives the chord to the focused pane only for `.Code_Editor` (`strip_window/routing.odin:402`); otherwise `ctl.key` runs `Focus_Pane_Down`. Hop needs the opt-in of section 6.6. The other keys of this design are not strip chords (`strip_controller/types.odin:219`).

## 2. Measurements before the change

Machine of this run, `-o:none`, 14 point system font, pane 400 by 400, one entry of 78-byte lines. "Tracked" is Odin memory only; Core Text memory comes on top.

| Lines | Bytes | First prepare | Prepare after a 1-byte append | Clean layout and prepare | Tracked |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 78,000 | 426 ms | 0.28 ms | 0.07 ms | 4.7 MB |
| 10,000 | 780,000 | 6,074 ms | 0.87 ms | 0.70 ms | 47 MB |
| 50,000 | 3,900,000 | 19,460 ms | 10.5 ms | 24.1 ms | 235 MB |

`text.line_init_font` for one line, mean of five:

| Bytes | English | Japanese | one letter repeated |
| ---: | ---: | ---: | ---: |
| 2,048 | 2.6 ms | 1.5 ms | 2.4 ms |
| 4,096 | 7.8 ms | 6.9 ms | 13.0 ms |
| 32,768 | 51 ms | 93 ms | 55 ms |

These are single runs on a busy machine: read them as orders of magnitude. All three texts have the same line height (16.488 points).

### After the change

`tests/stream_history/measure/main.odin`, 2026-12-28, `-o:none`, history pane 400 by 400, load average about 40. "Scan" is `index_sync` alone on an index of its own; the first prepare includes a scan. The append time is the mean of 20 prepares, the clean time the mean of 20 layout-and-prepare rounds. "Tracked" is Odin memory of the adapter without the source.

| Lines | Scan | First prepare | Prepare after a 1-byte append | Clean layout and prepare | Tracked |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 1,000 | 1.02 ms | 23.4 ms | 1.46 ms | 0.004 ms | 0.06 MB |
| 10,000 | 13.5 ms | 15.6 ms | 3.67 ms | 0.004 ms | 0.05 MB |
| 50,000 | 88 ms | 112 ms | 5.32 ms | 0.002 ms | 0.11 MB |

| `Work` at 50,000 lines | scanned | measured | visited |
| --- | ---: | ---: | ---: |
| First prepare | 3,900,000 | 1,248 | 1,563 |
| 1-byte append | 1,268 | 1,268 | 1 |
| Clean | 0 | 0 | 1 |

The three targets of section 11 are met: a clean frame does not depend on the length, the first prepare at 50,000 lines is about 24 ms apart from the scan, and tracked memory is below 4 MB. One number got worse: a 1-byte append at 1,000 and 10,000 lines takes longer than before (0.28 to 1.46 ms and 0.87 to 3.67 ms), because it now measures the wrapped open chunk again. The single runs are noisy.

## 3. User journey

1. A reply longer than the pane is wide wraps at words. Japanese wraps between characters. Tabs stop at every fourth column.
2. Drag over the history. The text is shaded. Shift-press extends. Dragging past the edge scrolls. Command-C copies it. Entries are joined by one line break.
3. While the button is held, a streaming reply does not move the view. The selected text stays the same text for as long as it is selected.
4. After a press in the history, arrows, Home and End move there, Shift extends and Command-A selects the whole history. Typing goes to the input, and the selection stays shaded in grey.
5. Command-J puts labels on the visible words of the history. A label moves the history caret to its word. Shift-arrows and Command-C continue from there, so no pointer is needed. Escape drops the labels. In a stacked column Command-J therefore no longer moves the focus down from a Stream pane, as in a Code pane; in the overview it still does.
6. Press **Lasso** in the pane title and draw around text. The chrome shows `Lasso: …`, the text stays marked and Command-C copies it. Escape or the button drops it.
7. A half-composed Japanese word in the input survives all pointer work in the history. Command-J and Lasso wait until the composition ends.
8. Scrolled up, nothing moves on new output or on a submission. Back at the end, the view follows again.

## 4. Invariants

**H1 Stable positions.** A position is (entry index, byte). Entries are never removed or reordered and content only grows at its end (`odin/stream/stream.odin`, `stream_append_by_id`). Every valid position stays valid and names the same byte. No append writes to the selection.

**H2 Stable copy.** For two valid positions the copied text is the same before and after any sequence of start, append, finish and submit. It is the exact source bytes: tabs, CR and U+2028 are copied as they are. A selected end of an entry does not grow with the entry.

**H3 Highlight.** Every cluster that holds a selected byte is shaded, whole. If a combining character arrives after the selected letter, the letter stays shaded and the copy stays the letter.

**H4 Follow.** With no hold, `follow` true means offset = limit after each prepare. Only two things set `follow`: a user scroll and the end of a hold. Both set it to "offset is at the limit". `history_follow_offset` alone decides whether a prepare moves to the limit. It starts true. A submission leaves it alone.

**H5 Hold.** While a drag, a lasso stroke or hop labels are live, the view does not follow. At most one hold is live. Its end re-evaluates H4, so output that arrived during a drag leaves the view where it is.

**H6 Anchor.** Without follow, the byte at the top edge and its inset in the row survive appends, resizes and re-measuring, unless the content below no longer fills the pane.

**H7 Chunks.** The history is cut into chunks of at most `CHUNK_BYTES` source bytes and `CHUNK_LINES` hard lines. The cut depends only on bytes before it, never on width or font. Every chunk but the last of an entry is closed and never changes. Incremental chunks equal chunks cut from nothing.

**H8 Bounded frame.** A prepare shapes only chunks that touch the pane, plus the one that grew. It scans each new byte once, plus at most the open chunk. A frame with no change scans and shapes nothing.

**H9 Bounded memory.** Shapes exist only for chunks used by the last two prepares. Everything else keeps one fixed record per chunk and no text.

**H10 One geometry.** Paint, hit test, shading, caret, badges and lasso boxes use the same shaped row, and that row is the exact string given to the sink.

**H11 Composition.** No history procedure reads or writes the controller's draft, mark or selection, or the `ime.Session`.

**H12 Failure.** A refused allocation or shape changes no selection, pick or offset. The dirty list stays and the next prepare retries.

### Very long lines

A hard line longer than 4096 bytes is cut into chunks, and each chunk starts a new visual row. The cut prefers the last space in the final 256 bytes, then a grapheme boundary, then a scalar boundary. The row before a cut can therefore end early, once per 4096 bytes of one unbroken line. Exact greedy wrapping would make every row depend on all rows before it, so a resize in the middle of a 1 MB line could not be bounded. This is a deliberate difference from Rust; record it in ODIN-PARITY.md.

## 5. Reuse decisions

| Part | Used | Reason |
| --- | --- | --- |
| `code_rows.breaks` | yes | The wrap rule and its proof (`proofs/CodeRows.lean`) are shared |
| `code_rows.Index` | no | `sync` compares and copies the **whole** text on each change (`index.odin:45`–`:82`) and needs one `document.Document`. A streamed 4 MB history would copy 8 MB per chunk of output. It also keeps a row count per line of the full text |
| `metalview.Display_Map` | yes | Tabs, U+FFFD for hard breaks, source to display offsets. It gains one trailing parameter |
| `rich_layout` | no | `build_commands` lays out a whole `Rich_Commands` body and clones it. Fitting it here would need one document per chunk |
| `hop/session`, `lasso` | yes | Portable sessions, unchanged |
| `code_editor/hop.odin` badges | no | `code_editor` reaches `workspace_host/code_ime`, which `verify:stream-pane` forbids for `composer/native` (`mise.toml:2708`; checked with `deps.py`). The history paints its labels through `Paint_Sink` with the same colors and 3 point padding |
| `workspace_host/code_layout.odin` | no | It is bound to `Pane_Box`, and `workspace_host` imports `composer/native`, so using it would be a cycle. Listed under duplicates |

## 6. Packages and API

```
odin/stream_history          new, portable. Chunks, offsets, selection state, copy
odin/composer/native         history_layout.odin rewritten; history_rows.odin, history_input.odin, history_overlay.odin new
odin/workspace_host          stream_history.odin new; wiring only in the other files
odin/strip_window            one opt-in flag for Command-J (section 6.6)
```

`odin/stream_history` imports `odin/stream` and core packages only. It must not import Gekko or anything native. `composer/native` must not reach `strip_window` or `workspace_host`, also not through `code_editor`. Its new imports are `stream_history`, `code_rows`, `metalview`, `hop/session` and `lasso`; none of them reaches a forbidden package (checked with `deps.py`).

### 6.1 `odin/stream_history/chunks.odin`

```odin
package emaki_stream_history

CHUNK_BYTES :: 4096
CHUNK_LINES :: 32
CUT_WINDOW  :: 256
TAB_COLUMNS :: 4

Pos :: struct {entry, byte: int} // entry is the index in the stream

// Source bytes [start, end) of one entry. The next chunk starts at next: past the
// closing break, or at end when the cut is inside a hard line.
Chunk :: struct {
	entry, start, end, next: int,
	lines:  int, // hard lines, at least 1
	column: u8,  // tab column of start, modulo TAB_COLUMNS
	open:   bool, // the last chunk of its entry; the only one that can change
	gen:    u32, // equals Index.gen when height is measured
	height: f64, // measured, or an estimate
}

break_len :: proc(content: string, i: int) -> int // 2 for CRLF, 1 for CR or LF, else 0
split     :: proc(content: string, start: int, column: u8) -> Chunk // entry, gen, height stay 0
next_line :: proc(content: string, c: Chunk, at: int) -> (end, next: int, last: bool)
pos_less  :: proc(a, b: Pos) -> bool
```

`split` walks hard lines from `start`:

1. If the line ends the content, the chunk is open and ends there. A lone CR that is the last byte of the content is **not** a closing break, because an LF may follow: the chunk stays open and holds the empty last line as well, even if that is line `CHUNK_LINES + 1`.
2. If including the line would exceed `CHUNK_BYTES` and it is not the first line, close before it: `end` is the end of the previous line, `next` the start of this one.
3. If it is the first line and longer than `CHUNK_BYTES`, cut inside it as described in section 4. `next = end`. The next `column` is computed over the cut bytes: a tab goes to the next multiple of 4, any other scalar adds 1.
4. After `CHUNK_LINES` lines close at the break.

The scan reads at most `CHUNK_BYTES + utf8.UTF_MAX` bytes past `start`.

### 6.2 `odin/stream_history/index.odin`

```odin
Error :: enum u8 {None, Invalid, Out_Of_Memory}

Anchor :: struct {valid: bool, pos: Pos, inset: f64}
Work   :: struct {scanned, measured, visited: u64} // source bytes, source bytes, chunks

// Answers for one chunk, in points from its top. Borrowed for one call.
Geometry :: struct {
	user:    rawptr,
	measure: proc(user: rawptr, chunk: int) -> (height: f64, ok: bool),
	row_at:  proc(user: rawptr, chunk: int, y: f64) -> (start: Pos, top, height: f64, ok: bool),
	row_of:  proc(user: rawptr, chunk: int, pos: Pos) -> (top, height: f64, ok: bool),
}

// lifetime: the owner calls index_destroy. allocator outlives the index. No text is kept.
Index :: struct {
	allocator:      runtime.Allocator,
	chunks:         [dynamic]Chunk, // ordered by (entry, start)
	entries:        int,
	gen:            u32,
	row:            f64, // height of one row, for estimates
	total:          f64, // sum of all heights
	view:           int, // the chunk that holds scroll_y
	view_top:       f64, // sum of the heights before view
	scroll_y:       f64,
	history_height: f64,
	anchor:         Anchor,
	work:           Work,
}

index_init    :: proc(ix: ^Index, allocator: runtime.Allocator)
index_destroy :: proc(ix: ^Index)
index_clear   :: proc(ix: ^Index)             // another controller
index_restyle :: proc(ix: ^Index, row: f64)   // width or font: gen += 1, old heights become estimates
index_sync    :: proc(ix: ^Index, s: ^stream.Stream, dirty: []u64, all: bool) -> Error
index_find    :: proc(ix: ^Index, pos: Pos) -> int // binary search; a shared edge belongs to the later chunk
index_top     :: proc(ix: ^Index, chunk: int) -> f64 // walks from view
index_limit   :: proc(ix: ^Index) -> f64      // max(0, total - history_height)
index_at_end  :: proc(ix: ^Index) -> bool     // scroll_y >= limit - 1e-6
index_measure_end :: proc(ix: ^Index, g: Geometry) -> (end: Anchor, ok: bool) // moves nothing
index_seek    :: proc(ix: ^Index, offset: f64) // clamps, moves view; measures nothing, cannot fail
index_settle  :: proc(ix: ^Index, g: Geometry) -> bool // not following: anchor, then measure what the pane shows
index_scroll  :: proc(ix: ^Index, g: Geometry, delta: f64) -> (changed, ok: bool)
index_reveal  :: proc(ix: ^Index, g: Geometry, pos: Pos) -> (changed, ok: bool)
```

Rules:

- `index_sync` visits new entries and the dirty ids, or every entry when `all`. For an entry it splits again from the start of its open chunk. New chunks go through a scratch array; `reserve` on the main array comes before the first change, so one entry is updated completely or not at all. A refusal returns `.Out_Of_Memory`; entries already done stay, and running the same call again is a no-op for them.
- An inserted or changed chunk before `view` shifts `view` and `view_top` in the same step. Every height change goes through one private `set_height`, which updates `total` and, if the chunk is before `view`, `view_top`.
- The estimate of a chunk is `lines * row`. It is exact for text that does not wrap.
- `index_measure_end` walks back from the end and measures until the pane is filled, so `index_limit` is exact for the tail. It returns the anchor that belongs to offset = limit (invalid for an empty history). It does not write `scroll_y` or `anchor`.
- `index_seek` sets `scroll_y` to the clamped offset and always walks `view` to the chunk that holds it, because a changed height can leave `view` in the wrong place. It drops the anchor only when `scroll_y` changes.
- `index_settle` is for a view that does not follow. It finds the anchor's chunk, measures it, sets `scroll_y` from `row_of`, then measures forward until the pane is filled. If the content ends early it walks back from the end. Each step moves `view` in one direction, so it terminates. Without a valid anchor it keeps `scroll_y`. It ends by taking the anchor again, but only if `scroll_y` or a height changed.
- `index_scroll` measures each chunk before it steps over it, so content does not jump. After `SCROLL_BYTES :: 16384` measured bytes it steps with estimates, then measures the chunk it lands in and scales the inset.

### 6.3 `odin/stream_history/selection.odin`

```odin
Hold :: enum u8 {None, Drag, Lasso, Hop}

State :: struct {
	anchor, head: Pos,
	active:       bool, // movement keys and Command-C belong to the history
	follow:       bool,
	held:         Hold,
}

selected   :: proc(s: State) -> (lo, hi: Pos, any: bool)
following  :: proc(s: State) -> bool // follow && held == .None
press      :: proc(s: ^State, at: Pos, extend: bool) // starts a Drag, activates
drag       :: proc(s: ^State, at: Pos)               // only while held == .Drag
hold_begin :: proc(s: ^State, kind: Hold)            // Lasso or Hop; replaces another hold
hold_end   :: proc(s: ^State, at_end: bool)          // no-op without a hold; follow = at_end
scrolled   :: proc(s: ^State, at_end: bool)          // sets follow only without a hold
place      :: proc(s: ^State, at: Pos, extend: bool) // key movement; activates
leave      :: proc(s: ^State)                        // the input owns the keys; selection stays
collapse   :: proc(s: ^State)                        // anchor = head

// Entries joined by one LF. The caller owns text. any is false for an empty range.
copy_range :: proc(h: ^stream.Stream, lo, hi: Pos, allocator: runtime.Allocator) -> (text: string, any: bool, err: Error)
```

`copy_range` sums the size first with overflow checks and allocates once. A position outside the stream is `.Invalid`.

### 6.4 `odin/composer/native`

`history_layout.odin` keeps its file and these names: `history_content_height`, `history_set_pane_metrics`, `history_break_len` (forwards to `break_len`), `history_refresh`, `history_layout_init`, `history_layout_destroy`. The journey reads `scroll_y` and `history_height`, which come from the embedded index:

```odin
// lifetime: owned by Adapter. source is borrowed and compared only.
History_Layout :: struct {
 using index: sh.Index,
 editor_height: f64,
 font: text.Font, font_size: f64, font_ready: bool,
 width: f64,                          // wrap width, 0 before the first layout
 cache: [dynamic]^Chunk_Layout,       // lifetime: freed by the sweep or by destroy
 stamp: u64,
 source: ^composer.Controller,
}
```

`history_refresh(a, size)` is the whole prepare, for both hosts: font, `index_restyle` when size or width changed, `index_clear` when the controller changed, `index_sync`, placement, sweep. It clears the dirty state only on success. Placement is:

```odin
if sh.following(a.history) {
 end, ok := sh.index_measure_end(&layout.index, g)
 if !ok {return .Allocation} // the offset has not moved
 apply_follow(a)
 if layout.scroll_y == sh.index_limit(&layout.index) {layout.anchor = end}
} else if !sh.index_settle(&layout.index, g) {return .Allocation}
```

The index never follows by itself: `index_measure_end` leaves the offset, and only `apply_follow` moves it, through `history_follow_offset`. This keeps the `follow` control of `verify:stream-pane` effective (section 6.5). The anchor of the end must be kept, because a hold that starts next stops following and settles by it.

`width` is `history.w - 2 * PANE_PAD`.

`history_set_pane_metrics` sets both heights and clamps `scroll_y` with `history_follow_offset(scroll_y, limit, false)`. It keeps the anchor. It is called several times per frame, so it does nothing when the values are unchanged.

`Adapter` changes: `follow: bool` becomes `using history: sh.State` (so `a.follow` still compiles), plus

```odin
 history_hop: History_Hop,
 history_lasso: History_Lasso,
 // Windowed panes only: the host's clipboard for Command-C. nil refuses the chord.
 clip_user: rawptr,
 clip_write: proc(user: rawptr, value: string) -> bool,
```

`history_rows.odin`:

```odin
// One visual row: its own shape of display[from:to], built when first needed.
History_Row  :: struct {from, to: int, line: text.Line, ready: bool}
History_Line :: struct {start, end: int, dmap: mv.Display_Map, rows: [dynamic]History_Row, height: f64}
// lifetime: heap items of History_Layout.cache; a text.Line is never copied.
Chunk_Layout :: struct {entry, start, end: int, column: u8, gen: u32, lines: [dynamic]History_Line, height: f64, stamp: u64}

// One visible row. Borrowed for the callback. y is relative to the pane top.
Row_View :: struct {entry: int, line: ^History_Line, row: ^History_Row, last: bool, y, height, clip_top, clip_bottom: f64}

history_visit  :: proc(a: ^Adapter, user: rawptr, visit: proc(user: rawptr, r: Row_View) -> bool) -> bool
history_hit    :: proc(a: ^Adapter, x, y: f64) -> (sh.Pos, bool)          // window points, clamped to the content
history_caret  :: proc(a: ^Adapter, pos: sh.Pos) -> (Draft_Rect, bool)    // window points, unclipped
history_boxes  :: proc(r: Row_View, lo, hi: sh.Pos, out: ^[dynamic][2]f64) -> bool // merged x spans of the row
```

Layout of a line:

1. `display_map_init(&m, source, false, allocator, start_column)`. The last parameter is new in `odin/metalview/display.odin` and defaults to 0.
2. `font_measure(display) <= width` gives one row. Otherwise shape the line, build `code_rows.Cell` from the stops as `code_layout.odin:133` does, call `code_rows.breaks`, keep the display offsets and destroy the line.
3. Row shapes are built on demand by paint, hit, caret, boxes and lasso. Row height is the measured line height, at least `index.row`.

An empty line has one row with an empty shape. `history_hit` in the right margin answers the end of the row; on a wrapped row that is also the start of the next one, so a drag can take the last character. Vertical movement uses an internal variant that answers the last position **owned** by the row, otherwise Up would not leave a row.

`history_boxes` floors `lo` and ceils `hi` to cluster stops (H3). When the selection continues past a hard line or an entry, the last row of the line gets a 6 point tail, so a selected empty line is visible.

`history_input.odin`:

```odin
History_Key :: enum u8 {Left, Right, Up, Down, Home, End, Select_All}

history_press     :: proc(a: ^Adapter, x, y: f64, extend: bool) -> bool // true starts a hold: capture the pointer
history_drag      :: proc(a: ^Adapter, x, y: f64) -> bool
history_release   :: proc(a: ^Adapter, x, y: f64) -> bool
history_cancel    :: proc(a: ^Adapter)                                  // ends any hold, keeps selection and pick
history_key       :: proc(a: ^Adapter, key: History_Key, extend: bool) -> bool
history_escape    :: proc(a: ^Adapter) -> bool // labels, stroke, pick, then selection; false if nothing was there
history_leave     :: proc(a: ^Adapter)
history_can_copy  :: proc(a: ^Adapter) -> bool // a pick, or an active nonempty selection
history_copy      :: proc(a: ^Adapter, user: rawptr, write: proc(user: rawptr, value: string) -> bool) -> (copied: bool, err: sh.Error)
```

- A drag outside the pane keeps the content position under the pointer and then calls `index_reveal`, so each move event scrolls. There is no timer.
- Left and Right step over cluster stops, then over the break or the chunk edge, then to the next entry. Without Shift and with a nonempty selection they go to its edge. Home and End use the hard line, as the code editor does. Up and Down use visual rows and keep the x of the first step until another action.
- Every entry point starts with `history_refresh`. If that fails they return false and change nothing.
- A copy prefers the lasso pick. A refused write keeps everything.

`history_overlay.odin`:

```odin
// lifetime: doc and spans are an owned snapshot of the visible rows; freed when the session ends.
History_Hop   :: struct {session: hp.Session, doc: document.Document, spans: [dynamic]Hop_Span, up: bool}
History_Lasso :: struct {on: bool, stroke: lasso.Controller, pick: lasso.Selection, done: bool}

history_hop_start    :: proc(a: ^Adapter) -> bool
history_hop_active   :: proc(a: ^Adapter) -> bool
history_hop_text     :: proc(a: ^Adapter, value: string) -> bool // first scalar is the label key
history_lasso_set    :: proc(a: ^Adapter, on: bool)
history_pick         :: proc(a: ^Adapter) -> (^lasso.Selection, bool)
history_paint_under  :: proc(a: ^Adapter, sink: Paint_Sink) -> bool // selection, pick, live hits, caret
history_paint_over   :: proc(a: ^Adapter, sink: Paint_Sink) -> bool // stroke, badges
history_overlay_free :: proc(a: ^Adapter)
```

- **Hop.** The document holds the source of the visible rows; hard lines are joined with LF and a wrapped line stays one line. `Hop_Span` maps document bytes to `Pos`. The policy is `.Rust`, the kind `.Word`, the generation 0 because the snapshot never changes. The head is the history caret, or the nearer end of the snapshot if it is not visible. A jump calls `place(pos, false)`. A label is a filled box (`{0.98, 0.78, 0.16, 1}`) with its remaining suffix (`session_suffix`) in `{0.08, 0.09, 0.12, 1}` at `history_caret` of its target, clipped to the history, last rank first. A session with no target ends at once. A wheel, a press, a resize, blur or a composition ends it.
- **Lasso.** With `on`, `history_press` starts a stroke in points local to the pane (`lasso.local_point_from_window`). Targets are one box per visible visual row, rounded outward, with block id = entry id and entry-relative bytes, as Rust's `lasso_frame` has one per text run. Blocks are the complete entries that have a visible row. Frame and snapshot are built from the same refreshed state with revision 1, so a release is decided immediately. An error or a pending result is cancelled. `Emitted` moves into `pick`. A wheel or a resize during a stroke cancels it. A pick is owned text plus stable ranges, so new output cannot change it.

### 6.5 Edits to existing native code

- `embedded.odin`: `embedded_prepare` is `history_refresh`, which now includes `apply_follow`; the windowed draw (`render.odin:621`) gets the same. `embedded_layout` keeps its own call of `apply_follow`, which measures nothing. Keep `history_follow_offset` with its exact line `if follow {return max(0, limit)}`:

  ```odin
  apply_follow :: proc(a: ^Adapter) {
   ix := &a.history_layout.index
   sh.index_seek(ix, history_follow_offset(ix.scroll_y, sh.index_limit(ix), sh.following(a.history)))
  }
  ```

  `tests/stream_pane/check.py` replaces that line with `_ = follow` and stays unedited. The mutant then keeps the clamped old offset, and `embedded_follow_and_anchor` must report all three messages: offset 0 instead of the first limit; the scroll toward the start changes nothing; offset at the previous limit after the append at the end. Do not set the offset to the limit anywhere else in a prepare. `embedded_paint`: backgrounds, `history_paint_under`, rows, `history_paint_over`, then the input. A row is passed to `sink.text` directly when its width times `scale` is at most `LINE_PIXEL_LIMIT`, otherwise through `sink_line`. `embedded_scroll` uses `index_scroll`, then `sh.scrolled`.
- `render.odin`: `paint_history_row` rasterizes `Row_View.row.line`. A small `Paint_Sink` that appends to `quads` serves `history_paint_under`. `history_paint_over` goes after the text: fills into `decorations`, text into a separate draw list emitted after them. The `origin` mutation line in `sync_panes` stays as it is.
- `adapter.odin`: `attach` sets `follow = true`. `submit` no longer sets it. `submit` keeps `editor_scroll_y = 0` for embedded panes. `blur` calls `history_cancel`. `detach` and `embedded_close` call `history_overlay_free`.
- `routing.odin` and the key route: Down, Drag and Up over the history call the three pointer procedures; Option at Down draws a lasso for that stroke only. They never take focus. Command-C, Command-A, Command-J, arrows, Home, End and Escape go to the history only if the view is the first responder, no text is marked and `active` (or, for Command-J, always). Text while labels are live goes to `history_hop_text`. An adapter without a history returns before any work or repaint, as `native_pointer_routing_needs_the_native_responder` requires.
- `embedded_insert` and `embedded_mark` stay free of history state (H11). Their hosts call `history_leave` after an applied edit.

### 6.6 `odin/workspace_host`

New `stream_history.odin` with the routing. The others get only calls:

| File | Change |
| --- | --- |
| `stream_pane.odin` | `stream_pointer`: a Down outside the input calls `stream_history_pointer`, which answers `.Acquire` when a hold starts; Drag and Up go to the owner of the capture (`Stream_Box.history_drag`). A Down in the input calls `history_leave`. `stream_key`: ask `stream_history_key` first. `stream_text`: hop label first, then insert and `history_leave` |
| `lasso_control.odin` | `lasso_offered`, `lasso_toggle`, `lasso_feedback`, the button color and the enabled rule include Stream like Document: `b.lasso.on` only, `up` stays false, disabled while labels are live |
| `text_selectors.odin:177` | `chars` is also true for a Stream pane with live labels, so a label key does not enter the input method |
| `native.odin:22` | `attach` registers with `claims_cmd_j = box.kind == .Stream`. This is the only place where the workspace registers panes |
| `pane.odin` | `pane_cancel_local` and blur call `history_cancel`; the hint becomes `⌘↩ send · drag select · ⌘J jump` |

`events.odin` needs no edit: all Stream events already go to `stream_*`. If one becomes necessary, change only the call.

`odin/strip_window` needs one narrow edit, because the pane kind `.Custom` says nothing about Command-J:

- `Registration` (`types.odin`) and `Pane_Rec` (`host.odin`) gain `claims_cmd_j: bool`, false by default. `host_add_pane` copies it.
- `code_claims_cmd_j` tests `h.recs[i].kind != .Code_Editor && !h.recs[i].claims_cmd_j` where it tests only the kind today. All its other conditions stay: exact chord, active window, focused child, Normal mode, mounted, with an event procedure.
- Update the comments at `routing.odin:399` and `:421`, and rule I3 of `code_hop_cmdj_design.md`, which says that every `.Custom` pane leaves the chord to the strip.

`strip_controller.Pane_Kind`, the strip models and all other panes stay as they are. A claimed chord never moves the focus, also when the pane declines it, for example during a composition.

Key order in `stream_history_key`:

1. Labels live: Escape ends them. Any other key returns handled = false but owned, so the text event reaches the label. No key edits the draft.
2. Text marked: only Command-C with `history_can_copy` is taken. Everything else keeps today's rule.
3. Command-J starts labels. Command-C copies when `history_can_copy`; otherwise it is the input's.
4. Escape: `history_escape`, else today's rule.
5. If `active`: Command-A, arrows, Home and End with optional Shift. All other keys call `history_leave` and go to the input.

The clipboard is always `workspace_clipboard(b)`. An allocation error in a copy calls `fail(ws, .Allocation)`; a refused write does not.

Colors: active selection `LASSO_HIT`'s blue at alpha 0.30, inactive grey `{0.5, 0.5, 0.5, 0.25}`, pick `LASSO_HIT`. The history caret is 1 point wide, drawn only when `active`, focused and nothing is selected.

## 7. Ownership and failure

- `Chunk_Layout` is freed by the sweep after two prepares without use, by a restyle and by destroy. No `Row_View`, box or `Pos` caller keeps a pointer into it. A callback of `history_visit` must not refresh.
- `text.Line` lives in arrays that are reserved to their final size before the first line is shaped, because a line must not move.
- A copy is owned by `history_copy`, lent to `write` and freed on every path.
- Display text and rows of a chunk are built in a local item and appended to the cache as the last step. On failure the item is freed and the chunk keeps its estimate.
- No thread, no foreign callback and no named result assigned in a `defer` is added.

## 8. Proof and model

**`odin/stream_history/proofs/History.lean`**

1. `scan` models rules 1 to 4 of `split` as structural recursion over a list of symbols `{cr, lf, wide n, tab, space}` and returns `none` for an open chunk. The place of a cut inside a line is an arbitrary function of the bytes already read.
   `scan_append : scan xs = some r → scan (xs ++ ys) = some r`. The case `[cr]` returning `none` is what makes it true.
2. `resume_eq_cold`: cutting `xs ++ ys` from the start of the last chunk of `xs`, after its closed chunks, equals cutting `xs ++ ys` from nothing. Every closed chunk is nonempty, so it terminates.
3. `chunks_cover`: the chunks and their breaks concatenate to the content.
4. `copy_stable`: for entries `es`, a pointwise prefix extension `es'` with further entries, and valid `lo ≤ hi`, `copy es lo hi = copy es' lo hi`.
5. `height_set`: after `set_height` and insertion, `total` and `view_top` equal the sums over the list. State this over `Int`; it is not a claim about `f64`.

The wrap rule is already proved in `CodeRows.lean`.

**`odin/stream_history/history.qnt`** models the state of 6.3 with the offset. Two entries of up to 6 lines, one point per row, a pane of 3 rows. Actions: `append`, `start`, `submit`, `press`, `drag`, `release`, `wheel`, `move`, `selectAll`, `lassoBegin`, `hopBegin`, `holdEnd`, `leave`. Invariant `safe`:

- both endpoints are inside the content;
- `follow` without a hold implies offset = limit;
- an `append`, `start` or `submit` changes neither endpoints, copied lines, `active` nor `held`, and changes the offset only when following (use history variables for the previous state).

Directed runs: `selectWhileStreaming`, `dragHoldsView`, `releaseAfterOutputStopsFollow`, `submitScrolledUp`, `hopHoldsView`.

`odin/stream_history/replay` drives the **real** `stream.Stream`, `Index`, `State` and `copy_range` with a `Geometry` of one point per line and compares endpoints, `active`, `held`, `follow`, offset, limit and copied bytes. When following, a step runs `index_measure_end`, then `index_seek` to the limit; otherwise `index_settle`. The native decision in `history_follow_offset` is outside this replay; the native tests and the `follow` control check it. Follow the runner contract of `odin/composer/replay`. A changed trace (offset plus 1 after an append during a drag) must be rejected at that step.

## 9. Acceptance tests

Expected values are literals or widths that the test shapes itself.

`odin/stream_history` (7):

| Test | Expectation |
| --- | --- |
| `split_by_hand` | `"a\r\nb\n"` is one open chunk of 3 lines. 33 lines `"x\n"` close after 32 with `end = 63`, `next = 64`. 5000 letters cut at 4096. A space at byte 4000 cuts after it at 4001. A tab after a cut starts at the stored column |
| `split_keeps_an_open_cr` | 32 lines ending in `"\r"` stay open; appending `"\n"` gives the same chunks as a cold cut |
| `split_never_cuts_a_cluster` | `e` plus U+0301, a ZWJ family emoji and a flag placed across byte 4096 stay whole |
| `sync_matches_cold` | 2000 seeded steps over three interleaved entries with CR, LF, tabs, Japanese and long runs: chunks equal those of a new index; `total` and `view_top` equal the sums |
| `sync_refused` | Every allocation refused in turn: chunks, offset and selection unchanged or completely updated per entry; the retry equals cold |
| `copy_is_stable` | 500 seeded histories: the copy equals an oracle that joins all contents and slices by summed lengths, before and after appends |
| `clean_and_append_work` | 20,000 lines: a clean prepare (sync, then `index_settle`, or `index_measure_end` and `index_seek`) has `scanned = measured = 0`; a 1-byte append scans at most 4100 bytes; `visited` is at most the visible chunks plus 2 |

`odin/composer/native` (9, new `history_view_test.odin`):

| Test | Expectation |
| --- | --- |
| `history_wraps_by_hand` | Width set to the shaped width of `"alpha "` plus `"beta"`: rows `"alpha beta "`, `"gamma"`. No row wider than the pane except trailing spaces |
| `history_mixed_text` | Japanese wraps between characters; `"a\tb"` has b at the width of four columns; U+2028 paints U+FFFD, the prepare succeeds and the copy returns U+2028; a combining character shares its letter's box |
| `history_selection_survives_output` | Select, then append to the same line, to an earlier entry and start a new one: copy and endpoints equal the values before |
| `history_highlight_covers_clusters` | Select `e`, append U+0301: box at least as wide as `e`; copy still `"e"` |
| `history_drag_holds_the_view` | Down at the end, append 20 rows, Move at the same point: same position, same offset; Up leaves `follow` false; scroll to the end resumes it |
| `history_keys_walk` | Right from first to last position visits every cluster once and ends at the end; Left reverses it; Up and Down cross wrapped rows and entries |
| `history_resize_keeps_the_top` | Three widths while scrolled up: the anchored byte stays in the top row |
| `history_cache_is_bounded` | 50,000 lines: at most the visible chunks plus 2 are cached while scrolling through; bytes from a tracking allocator are below 4 MB with the source not counted; measured bytes per prepare at most the visible chunks |
| `history_refusals` | Every allocation refused in press, copy, hop, lasso and refresh: state unchanged, retry succeeds, nothing leaks |

`odin/workspace_host/consumer` (6, new `stream_history_test.odin`, real strip events on offscreen frames, private board):

`history_select_and_copy_at_1x`, `history_select_and_copy_at_2x` (a drag copies the literal text; shaded pixels change only inside the history half), `history_composition_survives` (mark `かな`, then wheel in the history: mark, draft and selection of the input are identical. The press of a drag commits the mark as one undo step, and Command-C copies the row), `history_hop_reaches_text` (Stream stacked above another pane; Command-J through the real `sw.host_key` starts labels and the Stream pane keeps the focus; label, Shift-Right, Command-C; the draft gains no character; in the overview Command-J still belongs to the strip), `history_lasso_copies` (button, stroke, feedback, copy, Escape), `history_submit_scrolled_up` (offset unchanged).

`odin/strip_window/host_test.odin`: extend `cmd_j_routes_to_code_editor_and_preserves_strip_elsewhere` with a `.Custom` probe that sets `claims_cmd_j`. It gets the chord and keeps the focus when it declines; in the overview and when off screen the strip takes it. `rig_stack` gets a last parameter `claims: [2]bool = {}`. The existing cases, with the flag false, stay unchanged. `test:workspace-host` runs them through `test:strip-window`.

### Existing tests that must change

The old tests check one permanent shape per hard line, which H9 forbids. Port the property, never drop it:

| Old check | New place |
| --- | --- |
| `history_rows_shape_and_anchor`, cold comparisons, replaced controller, refused dirty id | same names, comparing `chunks`, `scroll_y`, `anchor` and visible rows with a cold adapter |
| pointer identity of unchanged rows | closed chunks keep `gen` and height, `work.measured` counts only the open chunk |
| `history_clean_work_regression`, late failure, CRLF anchor | same scenarios on `Work` and the cache |
| `history_layout_shape_row` as a row maker in `pane_layout_test.odin` and `adapter_outcomes_test.odin` | fill through `start_stream`, `append_by_id` and `history_refresh`; assertions unchanged |

Helpers now called from `embedded_follow_and_anchor` move to a test of their own in `history_layout_test.odin`. The `follow` control of `verify:stream-pane` accepts only errors reported by `embedded_follow_and_anchor` itself.

The journeys start with a followed history. In `journey/main.odin` (`Scrolled`) and `journey/layout.odin` (`route_checks`) first require `scroll_y` = limit, then find the wheel sign by which direction leaves it, then keep the existing checks for both ends.

### Mutation controls

Each runs in a private copy, needs a clean baseline and must fail in the named test on its own assertion.

| Name | Change | Test |
| --- | --- | --- |
| `open-cr` | a CR at the end of the content closes a chunk | `split_keeps_an_open_cr` |
| `hold` | `following` returns `s.follow` | `history_drag_holds_the_view` |
| `cluster-ceil` | `hi` is floored to a stop | `history_highlight_covers_clusters` |
| `cache-sweep` | the sweep keeps every item | `history_cache_is_bounded` |
| `view-top` | `set_height` does not adjust `view_top` | `sync_matches_cold` |
| `cmd-j` | `attach` registers without `claims_cmd_j` | `history_hop_reaches_text` |
| `label-leak` | `stream_text` inserts before it asks the labels | `history_hop_reaches_text` |

## 10. Mise task

Add before `verify:viewer-blocks`, and add `"verify:stream-history"` to `[tasks.test] depends`.

```toml
[tasks."verify:stream-history"]
description = "Verify history wrapping, selection, copy, lasso and hop of the composer: proof, model replay, limits, pixels and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
d="$RAVEN_RUN_DIR"
h=odin/stream_history
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B .agents/skills/odin-package-design/scripts/darwin_imports.py odin --portable stream_history
python3 -B "$deps" "$h" --require odin/stream --forbid vendor/gekko --forbid odin/composer --forbid odin/workspace_host --forbid-tests-under odin
python3 -B "$deps" odin/composer/native --collection emaki=odin --require odin/stream_history --require odin/code_rows --forbid odin/strip_window --forbid odin/workspace_host --forbid vendor/gekko/gputest --forbid-tests-under odin
.raven/raven lean prove "$h/proofs/History.lean"
.raven/raven quint check "$h/history.qnt"
mkdir -p "$d/traces"
quint test "$h/history.qnt" --backend rust --seed=12345 --match 'Test$' --out-itf "$d/traces/{test}.itf.json"
for name in selectWhileStreaming dragHoldsView releaseAfterOutputStopsFollow submitScrolledUp hopHoldsView; do
  test -s "$d/traces/${name}Test.itf.json"
done
odin build "$h/replay" -vet -vet-packages:main -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay"
"$d/replay" "$d"/traces/*.itf.json
RAVEN_RUNNER="$h/replay" .raven/raven quint test "$h/history.qnt" safe 100 60 12345
suite() {
  count=$1; log=$2; binary=$3; package=$4; tests=$5; shift 5
  if ! odin build "$package" -build-mode:test "$@" -out:"$binary" >"$log" 2>&1; then cat "$log"; exit 1; fi
  if ! "$binary" -tests:"$tests" >>"$log" 2>&1; then cat "$log"; exit 1; fi
  cat "$log"
  grep -Eq "Finished $count tests? in" "$log"
}
q=emaki_stream_history
rows=$q.split_by_hand,$q.split_keeps_an_open_cr,$q.split_never_cuts_a_cluster,$q.sync_matches_cold,$q.sync_refused,$q.copy_is_stable,$q.clean_and_append_work
n=composer_native
view=$n.history_wraps_by_hand,$n.history_mixed_text,$n.history_selection_survives_output,$n.history_highlight_covers_clusters,$n.history_drag_holds_the_view,$n.history_keys_walk,$n.history_resize_keeps_the_top,$n.history_cache_is_bounded,$n.history_refusals
stage=main.history_select_and_copy_at_1x,main.history_select_and_copy_at_2x,main.history_composition_survives,main.history_hop_reaches_text,main.history_lasso_copies,main.history_submit_scrolled_up
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
  set -- -collection:emaki=odin -vet -o:$mode -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
  suite 7 "$d/rows-$mode.log" "$d/rows-$mode" "$h" "$rows" "$@"
  suite 9 "$d/view-$mode.log" "$d/view-$mode" odin/composer/native "$view" "$@"
  suite 6 "$d/stage-$mode.log" "$d/stage-$mode" odin/workspace_host/consumer "$stage" "$@"
done
python3 -B tests/stream_history/check.py "$d/check" "$d"
'''
```

`tests/stream_history/check.py SCRATCH SUITE_DIR` rejects the changed trace and runs the seven controls. Clean baselines reuse the suite binaries, as `tests/stream_pane/check.py` does. Mutants build with bounded workers from `scripts/check_jobs.py`. No visible window is opened.

## 11. Implementation order

After every edit run the `prebuild` type check of the role rules. Build only to run something.

1. Read the safety skill and the sections on allocation, borrowing and returned values. Record the base run of `verify:composer` and `verify:stream-pane` in the notes directory.
2. Write `odin/stream_history/chunks.odin` and `chunks_test.odin` (the three `split_*` tests). Run them.
3. Write `proofs/History.lean`, items 1 to 4. If `scan_append` does not hold for a rule, fix the rule in `split`, not the theorem.
4. Write `index.odin`, `selection.odin`, `index_test.odin` and `selection_test.odin`. Route every height change through `set_height`. Add theorem 5.
5. Write `history.qnt` and `replay/`. Run the directed traces and the seeded replay.
6. Add the parameter `start_column := 0` at the end of `display_map_init` and use it for the initial `column` in both passes. No other caller changes.
7. Write `native/history_rows.odin` and rewrite `history_layout.odin`. Change `Adapter`, `embedded_prepare`, `apply_follow`, `embedded_paint`, `embedded_scroll`, `paint_history_row` and `route_scroll`. Port the existing tests by the table in section 9. All composer native tests must pass before you go on. Then apply the `follow` mutation of `tests/stream_pane/check.py` in a private copy and see its three messages, before the gate does.
8. Write `native/history_input.odin` with press, drag, release, keys and copy, then tests 1 to 9 except hop and lasso.
9. Set `follow` in `attach`, remove it from `submit`, update both journeys.
10. Write `native/history_overlay.odin` and complete `history_refusals`.
11. Wire the windowed route. In the journey, for both kinds: select a row by synthetic drag, copy to a private `clip_write` and compare the text; check that the press takes no focus.
12. Add `claims_cmd_j` to `strip_window`, extend its test and run `test:strip-window`. Set the flag in `workspace_host/native.odin`. Write `workspace_host/stream_history.odin`, then the edits of 6.6 and the consumer tests.
13. Add the mise task, the entry in `[tasks.test]` and `tests/stream_history/check.py`.
14. Measure again with the scenario of section 2 (`tests/stream_history/measure/main.odin`, run by hand, not a task). Add an "after" table here: time, tracked bytes and `Work`. Targets: clean frame independent of the history length, first prepare below 50 ms at 50,000 lines apart from the scan, tracked memory below 4 MB. Report a missed target as missed.
15. Update `odin/composer/parity-review.md` and row 179 of ODIN-PARITY.md: name the files, tests and task, and list what section 12 leaves open. Do not tick the box.
16. Run `python3 -B …/odin-safety/check.py --base 2077cb88`, then `verify:composer`, `verify:stream-pane`, `test:workspace-host`, `verify:packages`, `verify:stream-history`, `verify:strip-window`, `verify:suite-tasks`, `verify:check-modes`, `verify:code-pane` and `test:metalview`. Report every exit code.

If time runs short, stop after a complete step and say which steps are missing. Steps 1 to 9 are useful without the rest; a half-wired lasso or hop is not.

## 12. Left open

- The streaming marker `●`, search and Vim motions of Rust's document view in the history (rows 131 and 133).
- Scrolling by a timer while the pointer rests outside the pane.
- A rectangle per direction run for selections across right-to-left text. Boxes use the primary stops, as the Code pane does.
- Word selection by double press. Rust's document view has none.
- Command-J in the input. In the Stream pane it always serves the history.
- Wrapping of the Code input, and its 4096-byte limit.
- Rich drafts are not mounted in the workspace.
- A run in a visible window, and a pixel comparison with GPUI.
- The first scan of a large pasted entry is linear in its size and happens in one frame.

## 13. Gekko gaps and duplicates

Gaps, none of which blocks the slice:

- **Draw part of a shaped line.** Wanted: a sprite or draw of the stops `[i, j)` of a `text.Line` with its own origin. Without it a wrapped row is shaped twice, once in its line for the break and once alone for paint. This design accepts that cost for visible rows only.

Duplicates to merge later, not in this slice:

- `workspace_host/code_layout.odin` and `history_rows.odin` both turn a display map into cells and rows. A package `odin/text_rows` over `code_rows`, `metalview.Display_Map` and `gekko/text` could own that. The Code pane keeps one shape per line, the history one per row.
- Stroke and hit shading exist in `workspace_host/lasso.odin`, `lasso_document.odin` and now `history_overlay.odin`.
- The label painter of `history_overlay.odin` repeats about ten lines of `code_editor/hop.odin`. Moving `Badge` and `hop_paint_badges` to a package without `code_ime` would remove the copy.
- I did not inspect Bukko, so I list no code shared between Emaki and Bukko.

## 14. As built

Differences from the text above.

1. **A streaming entry inside a selection.** The copy rule of section 6.3 alone would let output that arrives later grow the copy when a streaming entry lies strictly inside the range. `State` now goes with a list of `Cut{entry, end}`: `freeze` records the length of each such entry when the endpoints change, `cut_end` reads it, and `copy_range` and the shading take the cuts. `copy_range(h, lo, hi, cuts, allocator)` replaces the signature of 6.3. `Adapter.history_cuts` owns the list.
2. **Lean.** `copy_stable` is proved with a cut function. `height_set` has the hypothesis `view < length or view = 0`, which `seek_view` keeps.
3. **Quint.** "Changes the offset only when following" is checked as "the byte at the top does not change when not following".
4. **Signatures.** `history_set_pane_metrics` takes an optional width. `history_boxes` takes the adapter and both endpoints.
5. **Composer window.** A press in the input and any key that the history does not take call `history_leave`.
6. **Journeys.** `route_checks` scrolls back to the end after its assertions, because the next phase starts from a followed history.
7. **Lasso text.** A pick is expanded by the shared lasso rule, so a whole first line keeps its line break.
8. **Mise task.** The replay is built without the test define. The controls run on at most the workers of `scripts/check_jobs.py`.

