# Workspace Code pane: start options, tabs, soft wrap, marks and Document Vim

Design for slice `emaki-code-pane`. Base `5c88a7e7`, Rust reference `6937479572a8e8fa83aecd514469fa73a44d409d`.
Line numbers are those of the base. `host` is `odin/workspace_host`, `consumer` is `odin/workspace_host/consumer`.

## 1. Verified gap

Facts marked "run" were observed with a scratch program that drew the real pane offscreen. The rest was read in the code.

| Rust behaviour | Now in Odin |
| --- | --- |
| Vim is off by default and `--vim` turns it on (`main.rs`, `CodeEditorConfig.vim = false`) | `consumer/options/options.odin:24` sets `opts.vim = true`, so `--vim` changes nothing |
| `set_vim_enabled` works while the program runs | The engine has it, but the host fixes the state at start: `pane.odin:550` and `code.odin:378` test `ws.specs[..].vim`, so a later switch shows no status band |
| `--focus` uses `eq_ignore_ascii_case` and falls back to the first column with a message | `options.odin` renames only the exact `Canvas`. `main.odin` compares titles exactly. `config.odin:24` tests exact `Reader` and `Catalog`. `focus_title` (`workspace.odin:620`) uses the exact `dec.choose` |
| `--video` takes any path | `movie_path` (`options.odin:16`) goes through `video.supported_key`, which refuses relative names |
| Vim motions work in the Document viewer | `document.odin:80` sets `vim_disabled = true`. `document_key` returns `{}` for printables and Control keys. The `Text_Event` branch in `events.odin` has no Document case. `document_host` already has the read-only Vim |
| Tab stops at four columns | `code_draw` passes raw source text to `canvas_text` (`code.odin:421`), so a tab is a glyph and not a stop. The lasso plan does expand tabs, so lasso and paint disagree |
| CRLF files | **Run: a pane with `ab\r\ncd\r\n` cannot draw a frame at all.** `canvas_text` refuses the hard break and the whole frame fails. A lone CR inside a line does the same. This is worse than the brief states |
| Soft wrap | `code_editor/editor.odin` `Config` has no `wrap`. Every row, hit and rectangle assumes one visual row per line |
| Marks and line styles from the decor store | The engine stores and maps them (`engine_set_marks` :1188, `engine_set_line_formats` :1198). `code_draw` never reads them |
| Positions come from one shaped line | `code_draw` adds the advances of separately shaped tokens (`x += code_run(..)`). The caret, the selection, the hit test and the IME box shape the row again, each on its own. They can drift apart by the kerning lost at token edges |
| Long lines | One token becomes one sprite. A sprite may not exceed 16384 px (`gekko/text/index.odin:15`) |

Commit 6bf25ccd ("one row reshaped instead of 60") changed `odin/metalview`, the standalone view.
The workspace pane still shapes for geometry on every frame.

### Baseline, measured before any change

`-o:speed`, 980 x 640 pt at 2x, Rust source with about 55 bytes per line, 60 samples, median / p95 in ms.
"Draw" is a whole offscreen frame with GPU wait and readback.

| Case | insert one character | draw after the key | draw again, unchanged |
| --- | --- | --- | --- |
| 100 lines | 0.027 / 0.035 | 5.5 / 11.6 | 5.2 / 11.0 |
| 100,000 lines | 18.3 / 38.9 | 6.7 / 13.0 | 5.5 / 19.7 |
| one line of 20,000 bytes | 0.07 / 0.08 | 8.1 / 23.2 | 7.2 / 18.0 |

For one line of about 57 bytes, `line_init` costs 0.12 to 0.13 ms, `line_init_font` with a retained font 0.08 to 0.09 ms and `font_measure` 0.03 to 0.05 ms.
One line of 200,000 bytes costs 24 ms with `line_init_font`.
The insert time at 100,000 lines is the document copy in the engine. This slice does not change it.

## 2. User journey

1. `workspace notes.rs` opens with ordinary editing, a bar caret and no status band. `workspace --vim notes.rs` starts in Vim Normal mode.
2. Command-Option-V switches Vim in the focused Code pane. The band appears or disappears in the next frame. Text, selection, undo history and scroll stay.
3. `--wrap` starts with soft wrap and Command-Option-L switches it. The line at the top of the pane stays at the top.
4. Tabs, Japanese, combining marks, CRLF files and very long lines draw correctly with wrap on and off. A click, a drag, the caret, the IME window, Hop labels, underlines and the lasso all use the drawn positions.
5. A consumer can put marks and line styles on the Code pane and they are painted.
6. `--focus reader`, `--focus CANVAS` and `--video clips/a.mov` work.
7. In the Document pane `j`, `w`, `G`, `3j`, `v` and the rest move and select. Editing keys are refused and nothing is changed.

Rust has no key for the two switches. The chords are an Odin addition, so that "switchable while the program runs" is reachable without code.
`chord_action` refuses Option, so the strip never takes them (`strip_controller/types.odin:219`).

## 3. Invariants

- **I1 One geometry.** For a drawn line there is one `Code_Layout`: one display map, one shaped `gtext.Line`, one list of row breaks. Paint, caret, hit, selection, IME, marks, Hop and wrapped lasso read it. No other code in the pane shapes row text for a position.
- **I2 Offsets.** Outside the layout every offset is a source byte of the document. Display bytes never leave it. No display feature writes to the document, so saved bytes are equal to loaded bytes.
- **I3 Rows.** The breaks of a line start at cluster 0, end at the last cluster, increase strictly and never fall inside a cluster. Every position belongs to one row. A position on an inner break belongs to the later row.
- **I4 Width.** In every row each non-space cluster after the first fits the width. Spaces at the end of a row may hang past it. Their caret is clamped to the right edge.
- **I5 Row index.** For every line that is not pending, the stored row count is the count its layout has at the current width and font. An edit keeps the counts of all lines outside the changed line interval, shifted by the change of the line count. When nothing is pending the heightmap is exact.
- **I6 Anchor.** Settling, a width change or a wrap switch keeps the top source position at the same place, except where the end of the document limits the scroll.
- **I7 Work per key.** See section 4.
- **I8 Wrap off costs nothing new.** With wrap off there is no row index, no copy of the text and no change to the heightmap.
- **I9 Failure.** A line that cannot be laid out fails the canvas or refuses the input. It never answers column zero.

## 4. Named limits

These go into `host/design.md` and into the tests.

- A key that keeps the number of lines shapes **at most one** line, the edited one, and it shapes that line whole. Work is linear in that line's length: about 24 ms for 200,000 bytes.
- A key that adds or removes a line break shapes **at most two** lines, plus lines that scroll into view.
- A frame without a change shapes no row text. Gutter numbers and chrome use the sprite cache as now.
- With wrap on, lines outside the view are measured in the background: at most `CODE_SETTLE_LINES :: 128` lines or `CODE_SETTLE_BYTES :: 64 * 1024` source bytes per drawn frame, whichever comes first, and always at least one line. For 100,000 short lines that is 782 frames, about 13 s at 60 frames per second. Until a line is measured it counts as one row. The scroll bar range changes during that time. The visible rows do not move (I6).
- With wrap on, one edit compares and copies the text once, linear in the document, like the engine's own edit.
- A bidirectional line is placed as Rust does it: whole line positions minus the start of the row. A selection that is visually split is painted as one rectangle, as now.
- The text sprite cache holds 256 entries (`strip_window/textcache.odin`). This slice does not raise it. It lowers the demand by not making sprites for white space.

## 5. Decisions

**Not built on `rich_layout.build`.** It lays out the whole document on every change, uses other break rules for plain and sized text, and has another painter.

**Display map.** `metalview.Display_Map` (`odin/metalview/display.odin`) already has the needed policy: tab stops at four, the CR of CRLF with zero width, any other hard break as U+FFFD. `host` imports `odin/metalview` for these three procedures and `TAB_WIDTH`. One policy for both code views is better than a third copy. `rich_layout.expand_tabs` does not cover CR.

**Break rule.** Let a cluster be the text between two neighbouring stops of the shaped line. It is a space when all its display bytes are spaces.
The rule is greedy. Walk the clusters from the row start. A non-space cluster after a space is a candidate, once the row has had a non-space cluster. When a non-space cluster that is not the first of the row does not fit, break at the last candidate, else at this cluster. Spaces never overflow.
So an indented first word is not left behind its indentation, and Japanese without spaces breaks at any cluster.
Two parts were not checked against GPUI source, because it is not in the repository: the exact candidate rule and hanging spaces. Record this as a possible difference, not as parity.

**One row fast rule.** If the advance of the whole display text is at most the width, the line has one row. The layout applies this rule first and so does the background measurement. Both therefore agree by definition, and the background can use the cheaper `font_measure`.

**Row index.** Byte comparison, not engine transitions. `Engine.transition` holds only the latest edit, while several edits, an undo or a switch to the IME preview can happen between two draws. The index keeps a copy of the text it describes. On a change it finds the common prefix and suffix, turns them into a line interval and replaces only that interval. This is right for every history, and it needs no change in `odin/editor`.
Heights are published through the existing `heightmap.set_text_heights`. `odin/heightmap` does not change.

**Bold and italic.** Gekko's `rasterize_emphasized` keeps the advances, so marks never move text and never invalidate a layout. Rust uses the real bold face. Record this as a native difference.

**Gutter width.** It stays 34 (`CODE_GUTTER`), Rust has 40. Existing tests and the lasso contract use the constant.

## 6. Packages and API

### 6.1 New package `odin/code_rows` (portable)

Imports only `base:runtime` and `../document`. No Gekko, no Darwin.

```odin
package emaki_code_rows

Error :: enum u8 {None, Invalid, Out_Of_Memory}

// One shaped cluster in logical order. left <= right, in points.
Cell :: struct {left, right: f64, space: bool}

// Replaces out with 0, every inner break and len(cells). An empty input gives {0, 0}.
// On error out is empty.
breaks :: proc(cells: []Cell, width: f64, out: ^[dynamic]int) -> Error

// The row that owns a cluster position: the later row at an inner break.
row_of :: proc(breaks: []int, at: int) -> int

// The local row of a y inside a line, clamped to [0, rows).
row_at :: proc(y, row_height: f32, rows: int) -> int

// Row counts of one text at one width and font.
// lifetime: the owner calls destroy. allocator must outlive the index.
Index :: struct {
	allocator: runtime.Allocator,
	text:      []u8,           // the text that rows describes
	rows:      [dynamic]u32,   // one per line, 0 while pending
	pending:   int,
	cursor:    int,            // where next_pending resumes
	ready:     bool,
}

Change :: struct {changed: bool, first, old_end, new_end: int}

init         :: proc(ix: ^Index, doc: ^document.Document, allocator: runtime.Allocator) -> Error
destroy      :: proc(ix: ^Index)
sync         :: proc(ix: ^Index, doc: ^document.Document) -> (Change, Error)
reset        :: proc(ix: ^Index)                        // width or font changed: all pending
set          :: proc(ix: ^Index, line: int, rows: u32)  // rows >= 1
count        :: proc(ix: ^Index, line: int) -> u32      // at least 1, pending counts as 1
next_pending :: proc(ix: ^Index) -> (line: int, ok: bool)
map_line     :: proc(c: Change, line: int) -> int       // old line to new line
```

`sync` in detail, with `N` and `M` the old and new line counts:

1. `p` is the length of the common prefix. `s` is the length of the common suffix, at most `min(old, new) - p`. When both texts are equal, return `changed = false`.
2. `first = document_line_at_offset(doc, p)`.
3. `tail = M - 1 - document_line_at_offset(doc, new_len - s)`. These lines lie wholly in the common suffix, so `old_end = N - tail` and `new_end = M - tail`.
4. Allocate the new text copy and the new rows array first. Fill it with `rows[:first]`, zeros for `[first, new_end)` and `rows[old_end:]`. Then swap and free the old ones. A failed allocation leaves the index as it was.
5. Recount `pending`. Set `cursor` to `min(cursor, first)`.

`map_line`: below `first` unchanged, from `old_end` on plus `new_end - old_end`, inside the interval `min(line, max(new_end - 1, first))`.

### 6.2 `host/code_layout.odin` (new)

```odin
Code_Font :: struct {font: gtext.Font, size: f64, ready: bool}

// lifetime: owned by Code_Lines of one Pane_Box, freed by code_lines_destroy.
Code_Layout :: struct {
	source: string,              // owned key bytes
	has_lf: bool,
	size:   f64,
	m:      metalview.Display_Map,
	line:   gtext.Line,          // zero for an empty display text
	cells:  []code_rows.Cell,    // len(stops) - 1
	breaks: [dynamic]int,        // cluster indices
	width:  f64,                 // width of breaks, 0 for no wrap
	stamp:  u64,
}

Code_Lines :: struct {
	font:  Code_Font,
	items: [dynamic]^Code_Layout,
	stamp: u64,                  // advanced by each draw
}

code_layout       :: proc(b: ^Pane_Box, text: string, has_lf: bool, hint: int = -1) -> (^Code_Layout, bool)
code_layout_rows  :: proc(l: ^Code_Layout) -> int
// The caret of a source offset: x from the row origin, clamped to a wrap width.
code_layout_caret :: proc(l: ^Code_Layout, at: int) -> (row: int, x: f64)
code_layout_hit   :: proc(l: ^Code_Layout, row: int, x: f64) -> (at: int, ok: bool)
// The part of a source range on one row, from the row origin.
code_layout_span  :: proc(l: ^Code_Layout, row, from, to: int) -> (left, width: f64, ok: bool)
code_layout_block :: proc(l: ^Code_Layout, at: int) -> (row: int, left, width: f64, ok: bool)
code_lines_begin  :: proc(b: ^Pane_Box)   // new stamp
code_lines_sweep  :: proc(b: ^Pane_Box)   // frees items not used by this or the previous draw
code_lines_destroy :: proc(b: ^Pane_Box)
code_wrap_width   :: proc(b: ^Pane_Box) -> f64   // 0 when wrap is off
```

`code_layout` compares `items[hint]` first, then scans `items` for equal source, `has_lf` and size. There are at most two screens of items. A hit with another width only recomputes the breaks and shapes nothing. On a miss it shapes with `gtext.line_init_font` and counts in `code_shapes` and `code_shaped_bytes`, which move here from `code_text.odin`. All memory comes from `b.allocator`. A failure frees everything it made and adds no item.

Returned pointers stay valid until `code_lines_sweep`, `code_lines_destroy` or the next draw. `items` holds pointers, so growing it does not move a layout.

### 6.3 `host/code_wrap.odin` (new)

```odin
Code_Wrap :: struct {
	on:        bool,
	index:     code_rows.Index,
	width, size: f64,
	projection, revision: u64,          // what the displayed heightmap last received
	published: bool,
	anchor_line: int, anchor_y: f32,    // top line and the offset inside it
	head: uint, scroll: f32,
}

// Brings the displayed engine's heights up to date with its text. No-op with wrap off.
code_wrap_sync   :: proc(b: ^Pane_Box) -> bool
// Measures pending lines within the frame budget. more asks for another frame.
code_wrap_settle :: proc(b: ^Pane_Box) -> (more: bool, ok: bool)

set_code_wrap :: proc(ws: ^Workspace, key: u64, on: bool) -> Error
set_code_vim  :: proc(ws: ^Workspace, key: u64, on: bool) -> Error
set_code_marks          :: proc(ws: ^Workspace, key: u64, owner: string, marks: []decor.Mark) -> Error
clear_code_marks        :: proc(ws: ^Workspace, key: u64, owner: string) -> Error
set_code_line_formats   :: proc(ws: ^Workspace, key: u64, owner: string, formats: []decor.Line_Format) -> Error
clear_code_line_formats :: proc(ws: ^Workspace, key: u64, owner: string) -> Error
```

Errors of the six public procedures: `.No_Pane` for an unknown key, `.Invalid` for a pane that is not Code, `.Busy` while the pane retires, while `ws.st` holds a pointer capture of this pane or while a text delivery owns the session, and the engine error through `code_error`. A refused call changes nothing.

### 6.4 Changes to existing API, all additive

- `Pane_Spec.wrap: bool`. `Pane_Spec.vim` and `.wrap` are start values only. After start the engine and `Code_Wrap.on` are the authority.
- `code_editor.Config.wrap: bool`, default false, as in Rust. The standalone editor package stores it and exposes it to its host. It has no renderer.
- `code_editor.hop_place_badges` gets the last parameter `place: Place_Proc = nil`, `Place_Proc :: #type proc(user: rawptr, line: uint, at: int) -> (x, dy, h: f64, ok: bool)`. With nil it works as now, so its tests do not change.
- `editor_scene.Shaper` gets the last field `hit_row: proc(user: rawptr, row: uint, text: string, x, y: f32) -> (offset: uint, ok: bool)`. When set, `adapter_hit` calls it with `y - line_top` instead of `hit`. All present literals keep compiling.
  `odin/editor_scene/scene_test.odin:114` uses a positional literal: name its fields.
- `sprite_cache.Key.flags: gtext.Emphasis_Flags`, stored in `Entry`, compared in `key_equal`, and mixed into the hash only when it is not empty. `Backend.emphasize: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64, flags: gtext.Emphasis_Flags) -> (Made, bool)`. `make` keeps its signature, so the fakes keep compiling. A key with flags and a nil `emphasize` fails with `.Failed`.
- `strip_window.canvas_text` gets the last parameter `emphasis: gtext.Emphasis_Flags = {}`, and `tc_get` likewise.
- `options.Options.wrap: bool`.

### 6.5 Dependencies

`host` gains `odin/code_rows`, `odin/metalview` and `odin/decor`. `code_rows` must not reach `vendor/gekko`. No new Metal, AppKit or Core Text binding appears outside Gekko.

## 7. Drawing

`code_draw`, after the background and before the rows:

1. `code_lines_begin`. If wrap is on, `code_wrap_sync`.
2. `engine_visible_rows`. With wrap on, lay out each visible line and `code_rows.set` its count. If a count changed, publish, restore the anchor and collect the rows again. Repeat at most three times. A higher count can only push lines out of the view, and a lower one can only bring in new lines, so a fourth pass can only be needed after a font change of the same frame. Then ask for another frame.
3. Collect the marks that meet the visible byte range, in canonical order, once per frame. Resolve line formats only when the store has any.

For each visible line, with `row_h = heightmap.line_height`:

1. Line background from the line style over the full text width and all rows. Gutter number on the first row.
2. For each visual row that meets the clip: selection, then mark backgrounds, then text, then underlines and strikes, then the IME underline, then the caret.
3. **Text segments.** Cut the row's display text at token edges, mark edges, row breaks, stops with `has_secondary`, and every 256 display bytes. Move each cut up to the next stop. Skip a segment that is only spaces or lies outside the clip in x. Pen x is `content.x - row_origin + left`, where `left` is the smaller primary of its two end stops. In a line with a secondary stop use the smaller `code_cursor_span` left of its first and last cluster.
4. **Style.** `decor.resolve_plain_color` with token, line and mark colors, `resolve_plain_font_weight`, `combine_opacity` for marks in order and then the line opacity. Bold and italic become emphasis flags. Underline and strike are `canvas_fill` rules. A later mark wins, field by field. `min_width` is ignored: the Rust plain text element does not read it.
5. **Caret.** Position from `code_layout_caret`. The block caret keeps the cluster width that `code_cursor_test.odin` requires, and 0.6 em after the last cluster. The underline shape is 0.6 em wide and 2 pt high at the bottom of the row, as in Rust. Two present differences stay: the bar is 1.5 pt wide and the caret is also drawn when the selection is not empty.

After the rows: `code_lines_sweep`. If wrap is on, `code_wrap_settle`, and `sw.host_damage` when it asks for more.

The row origin is the smallest `left` of the row's cells. It is 0 with wrap off.

### Scroll with wrap on

`code_wrap_sync` runs at the start of `code_layout_adapter`, `code_draw`, `code_caret_rect`, `code_hit` and the wheel route.

- Text or projection changed: `index.sync`, publish heights to the displayed engine, map the anchor line through `Change`, set the scroll from the anchor, then reveal the caret row.
- Only the scroll changed: this is the user's scroll. Take the new anchor from it.
- Scroll and caret changed with the same text: the engine moved the view by a logical line. Restore the anchor, then reveal the caret row.
- Only the caret changed: do nothing. The engine leaves the scroll alone only when the whole line is visible.
- Width or font size changed: `index.reset`, publish, restore the anchor.

"Reveal" moves the scroll by the smallest amount that shows the caret's visual row. Up and down keep moving by logical line, as in Rust.

The committed engine and the IME preview each own a heightmap. `Code_Wrap` always publishes to `code_engine(b)`. The key `(projection, revision)` makes the first use after a switch publish again.

### Other readers

- **Hit.** `code_shape_hit_row` picks the row with `code_rows.row_at`, then `code_layout_hit`. On a row that is not the last of its line, the end of the row is no answer, so the caret stays on the clicked row. The test fault `shape_fault` is checked before the cache. An empty line answers 0 without it.
- **`code_shaper`** no longer sets `measure`. The scene decorations it feeds are never painted by the strip.
- **IME.** `code_caret_rect` and `code_hit` keep their contracts. The rectangle covers one visual row, and the returned end stops at the end of that row, so AppKit asks again for the rest.
- **Lasso, wrap off.** The path does not change. It must agree with the pane because both use tab stops at four.
- **Lasso, wrap on.** `code_plan` stays the publication stamp, so the stale checks stay as they are. Its targets are not used. The pane builds one `rl.Visual_Row` per visual row with `rl.split_runs`, converts them with `rl.snapshot_to_targets` and passes them on. `code_layout_inputs` and `lasso_inputs` include wrap and width.

## 8. Ownership and failure

| Resource | Owner | Released |
| --- | --- | --- |
| `Code_Lines` with font, layouts | `Pane_Box` | `box_destroy_local`, Code case, before `engine_destroy`; also when `code_init` fails |
| `Code_Wrap.index` | `Pane_Box`, only while wrap is on | `set_code_wrap(false)` and `box_destroy_local` |
| Marks and formats of a call | the caller, copied by the store | store |
| Emphasized sprites | sprite cache | as other sprites |

- `code_layout` refuses: in draw the canvas fails, as now. In a pointer event the selection stays. In an IME query the answer is "no geometry".
- `code_wrap_sync` runs out of memory: `fail(ws, .Allocation)`. The old index and the old heights stay consistent with each other.
- Settling meets a line that cannot be measured: the frame fails like a visible line. It must not be skipped silently and must not ask for frames forever.
- `set_code_wrap(true)` allocates the index before it changes `on`.
- `set_code_vim`: roll back a live composition, cancel Hop, call `engine_set_vim_enabled`. That call raises the revision, so the plan, the text client and the lasso follow by their normal checks. Then `compute_bands(b, b.placement)`, set the viewport height, `rl.invalidate(&b.code_plan)`, damage.
- No thread, timer or foreign callback is added.

## 9. Lean and Quint

New file `odin/code_rows/proofs/CodeRows.lean`, core Lean only, no `sorry` and no axiom. Write it before the Odin code.

Model the break walk with `n` clusters, `space : Nat -> Bool` and an abstract `fits : Nat -> Nat -> Bool` (`fits a e`: the clusters `[a, e)` fit).

1. `breaks_cover`: the result starts at 0, ends at `n` and increases strictly. For `n = 0` it is `[0, 0]`.
2. `breaks_fit`: for neighbours `a, b` and every non-space `i` with `a < i < b`, `fits a (i + 1)`.
3. `breaks_greedy`: for neighbours `a, b` with `b < n` there is a non-space `e` with `b <= e < n` and not `fits a (e + 1)`, and either `b = e` or `b` is a non-space after a space.
4. `row_owner_unique`: every position in `[0, n]` has exactly one row under the rule of I3.
5. `splice_exact`: for `old = P ++ X ++ S` and `new = P ++ Y ++ S`, where every count of `old` is 0 or right, the spliced list has the length of `new` and every entry is 0 or right for the line of `new` at that place.
6. `settle_terminates`: setting a pending line lowers `pending` by one, and with `pending = 0` every count is right.
7. `row_inverse`: with counts at least 1 and height `h > 0`, for `r < rows l` and `d < h`, the position `start l + r * h + d` maps to line `l` and local row `r`. Reuse the statement form of `Heightmap.lineAtHeight_lineTop`.

Not proved, and covered by tests: Core Text positions, f32 rounding, and that step 1 to 3 of `sync` yield the split `P, X, S`.

**No new Quint model.** The index is a function of the text, the width and the set of measured lines. It has no protocol between parties. The Vim switch uses the ownership steps that `code_ime.qnt` already models. The test `vim_switch_during_composition` covers their use.

## 10. Files

Add:

- `odin/code_rows/{rows.odin, index.odin, rows_test.odin, index_test.odin, proofs/CodeRows.lean}`
- `odin/workspace_host/{code_layout.odin, code_wrap.odin, code_style.odin}`, where `code_style.odin` holds segments and mark styles
- `odin/workspace_host/{code_layout_test.odin, code_wrap_test.odin}`
- `odin/workspace_host/consumer/code_pane_test.odin`
- `tests/code_pane/check.py`, `tests/code_pane/test_check.py`, `tests/code_pane/bench/main.odin`

Change:

- `host`: `code.odin`, `code_text.odin`, `code_input.odin`, `events.odin`, `pane.odin`, `workspace.odin`, `document.odin`, `lasso.odin`, `design.md`
- `consumer`: `options/options.odin`, `options/options_test.odin`, `main.odin`, `config.odin`, `inputs.odin`, `video.odin`, `regions.odin`
- `odin/editor_scene/scene.odin`, `scene_test.odin`; `odin/code_editor/{editor.odin, hop.odin}`
- `odin/sprite_cache/{types.odin, key.odin, cache.odin, native.odin, bench/main.odin}`; `odin/strip_window/{canvas.odin, textcache.odin}`
- `tests/workspace_host/video/check.py`, `mise.toml`, `ODIN-PARITY.md`

Tests that must change, with the reason to write beside each:

| Test | Reason |
| --- | --- |
| `options_test.odin` :11, :149, :151 | Vim is off by default |
| `options_test.odin` `video_option`, `unported_switches_are_usage_errors` | `a.mov` and `clip.mov` are now accepted. The other refusals stay |
| `options_test.odin` `mode_and_focus_choices` | `canvas` now becomes `Draw`. `diagram` still passes through |
| `tests/workspace_host/video/check.py:248` | `relative.mov` moves from exit 2 to exit 1 with "cannot open video". Add a relative path that plays |
| `code_caret_test.odin` `code_caret_reports_shaping_failure` | A cached line no longer shapes. Call `code_lines_destroy` first and refuse through `b.allocator` |

Any other existing test that turns red is a finding to repair, not a test to edit.

## 11. Acceptance tests

Expected values come from the test: hand-written numbers, or a `gtext.Line` that the test shapes from a string it expanded by hand. They never call the production layout for the expectation.

**`odin/code_rows` (8 tests)**

1. `breaks_by_hand`: cells of width 10, `ab cd ef` at 50 gives 0, 6, 8 and at 20 gives 0, 3, 6, 8. `    abc` at 60 gives 0, 6, 7. Six cells without a space at 25 give 0, 2, 4, 6. One cell wider than the row gives 0, 1. No cells give 0, 0.
2. `breaks_hang_spaces`: `ab` and five spaces and `c` at 20 gives 0, 7, 8.
3. `breaks_match_a_naive_oracle`: 10,000 random inputs with a fixed seed against a quadratic search written from the three Lean properties.
4. `row_owner_at_a_break`: positions 0, 5, 6 and 8 of the first case give rows 0, 0, 1, 1.
5. `index_splices_by_hand`: insert a character, insert and delete a line break, join CRLF, delete all, append at the end without a final LF, with the expected `Change` written out.
6. `index_matches_a_rebuild`: 10,000 random edits with a fixed seed, with LF, CRLF and Japanese. After each, every count is 0 or equals `1 + len(line) % 5`, and lines outside the change are not 0.
7. `index_settles`: `next_pending` visits each pending line once and then reports none.
8. `index_keeps_its_state_without_memory`: a refusing allocator in `sync` leaves every field as it was.

**`host` (12 tests)**

1. `tab_stops_agree`: `猫😀<TAB>犬<TAB>X`, whose hand expansion is `猫😀  犬   X`. Caret, hit, selection, IME rectangle, Hop badge and lasso box give the test's positions.
2. `one_key_shapes_one_line`: 100,000 lines. Typing gives `code_shapes <= 1` and `code_shaped_bytes <= len(line)`. Return gives at most 2. An unchanged draw gives 0.
3. `wrapped_rows_agree`: English, Japanese, `e` with a combining accent, an emoji family and a 20,000 byte line at three widths. For every source boundary: caret, hit at that caret, and IME rectangle name the same row and offset. No row splits a cluster.
4. `caret_at_a_break_is_on_the_next_row`, and a click at the far right stays on the clicked row.
5. `crlf_draws_and_keeps_bytes`: `ab\r\n\tcd\r\n` and a lone CR draw. After wrap on, wrap off, a mark, scrolling and a resize the text is byte for byte the input.
6. `wrap_keeps_the_top_line`: switch, resize and settling with 5,000 lines. The top source offset does not change.
7. `wrap_settles_to_exact_heights`: at the end every height equals rows times the line height from a fresh layout. The number of frames is `ceil(lines / 128)` for short lines, plus at most one.
8. `wrap_off_leaves_heights_alone`: heightmap revision and storage do not change, and no index exists.
9. `preview_and_commit_share_the_index`: a Japanese composition that adds a row, then cancel, then commit. The heights follow the shown text each time.
10. `vim_switch_changes_the_band`, both ways, without `Pane_Spec.vim`. Text, selection, undo depth and scroll stay.
11. `vim_switch_during_composition`: the composition is rolled back and the document is unchanged. During a pointer capture the call answers `.Busy`.
12. `document_vim_motions`: `j`, `w`, `G`, `$`, `3j` and `v` move or select through `sw.host_key` with event text. `x`, `i`, `d` and Control-R are consumed and change nothing. Hop labels still win.

**`consumer`, pixel readback at 1x and 2x (4 tests)**

`code_pane_pixels_at_1x`, `code_pane_pixels_at_2x`: ink of a tabbed line begins at the hand-computed stop. Text wrapped in a narrow pane leaves no ink right of the pane, and the second row has ink. A mark background covers its range and nothing else. Line style background, underline, strike, opacity and bold each change pixels only inside their row.
`wrapped_lasso_boxes_at_1x`, `wrapped_lasso_boxes_at_2x`: a stroke over the second visual row extracts the text of that row, and each box contains the ink of its run. On a line without a break the boxes equal those of the wrap-off plan.

**`consumer/options`**: `vim_is_off_by_default`, `wrap_switch`, `relative_video`, `focus_ignores_ascii_case` (`rEaDeR`, `CANVAS`, and `ＲＥＡＤＥＲ` in full-width letters, which must not match).

### Mutation controls in `tests/code_pane/check.py`

Follow `run_mutations` in `tests/code_ime/check.py`: copy the needed trees once, change one place, require exactly one match, and require the named test to fail. A change that survives or does not compile fails the check. First run the unchanged copy, which must pass.

| Name | Change | Must fail |
| --- | --- | --- |
| `break-at-overflow` | ignore the candidate in `breaks` | `breaks_by_hand` |
| `unshifted-suffix` | copy `rows[new_end:]` instead of `rows[old_end:]` | `index_matches_a_rebuild` |
| `break-owner` | the earlier row owns a break | `row_owner_at_a_break` |
| `stale-text` | keep the old text copy in `sync` | `index_matches_a_rebuild` |
| `raw-tabs` | pass the source instead of `m.display` to the shaper | `tab_stops_agree` |

The first four build only `odin/code_rows`. Run them at the same time through `check_jobs`. `raw-tabs` builds `host`.

## 12. The mise task

Add after `verify:code-editor`, and add `"verify:code-pane"` to the `depends` list of `[tasks.test]` after `"verify:code-editor"`.

```toml
[tasks."verify:code-pane"]
description = "Verify Code pane tabs, soft wrap, marks, runtime Vim and Document Vim: proofs, limits, pixels and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
d="$RAVEN_RUN_DIR"
p=odin/workspace_host
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B .agents/skills/odin-package-design/scripts/darwin_imports.py odin --portable code_rows
python3 -B "$deps" odin/code_rows --require odin/document --forbid vendor/gekko --forbid-tests-under odin
python3 -B "$deps" "$p" --require odin/code_rows --require odin/metalview --forbid vendor/gekko/gputest
.raven/raven lean prove odin/code_rows/proofs/CodeRows.lean
suite() {
  count=$1; log=$2; binary=$3; package=$4; tests=$5; shift 5
  if ! odin build "$package" -build-mode:test "$@" -out:"$binary" >"$log" 2>&1; then cat "$log"; exit 1; fi
  if ! "$binary" -tests:"$tests" >>"$log" 2>&1; then cat "$log"; exit 1; fi
  cat "$log"
  grep -Eq "Finished $count tests? in" "$log"
}
rows=emaki_code_rows.breaks_by_hand,emaki_code_rows.breaks_hang_spaces,emaki_code_rows.breaks_match_a_naive_oracle,emaki_code_rows.row_owner_at_a_break,emaki_code_rows.index_splices_by_hand,emaki_code_rows.index_matches_a_rebuild,emaki_code_rows.index_settles,emaki_code_rows.index_keeps_its_state_without_memory
pane=emaki_workspace_host.tab_stops_agree,emaki_workspace_host.one_key_shapes_one_line,emaki_workspace_host.wrapped_rows_agree,emaki_workspace_host.caret_at_a_break_is_on_the_next_row,emaki_workspace_host.crlf_draws_and_keeps_bytes,emaki_workspace_host.wrap_keeps_the_top_line,emaki_workspace_host.wrap_settles_to_exact_heights,emaki_workspace_host.wrap_off_leaves_heights_alone,emaki_workspace_host.preview_and_commit_share_the_index,emaki_workspace_host.vim_switch_changes_the_band,emaki_workspace_host.vim_switch_during_composition,emaki_workspace_host.document_vim_motions
pixels=main.code_pane_pixels_at_1x,main.code_pane_pixels_at_2x,main.wrapped_lasso_boxes_at_1x,main.wrapped_lasso_boxes_at_2x
options=workspace_options.vim_is_off_by_default,workspace_options.wrap_switch,workspace_options.relative_video,workspace_options.focus_ignores_ascii_case
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
  set -- -collection:emaki=odin -vet -o:$mode -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_RANDOM_SEED=12345 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true
  suite 8 "$d/rows-$mode.log" "$d/rows-$mode" odin/code_rows "$rows" "$@"
  suite 12 "$d/pane-$mode.log" "$d/pane-$mode" "$p" "$pane" "$@"
  suite 4 "$d/pixels-$mode.log" "$d/pixels-$mode" "$p/consumer" "$pixels" "$@"
  suite 4 "$d/options-$mode.log" "$d/options-$mode" "$p/consumer/options" "$options" "$@"
done
python3 -B tests/code_pane/test_check.py
python3 -B tests/code_pane/check.py "$d/check"
'''
```

The bench is not part of the task, because times on a shared machine are not a stable check. The counters in `one_key_shapes_one_line` are the check.

## 13. Gekko gaps

None blocks the slice.

1. **Break search over a shaped line.** `gtext.fit` answers one prefix of an unshaped string and measures again for each probe. Useful API: `line_breaks(line: ^Line, width: f64, out: ^[dynamic]int) -> Error` over the stops of one shaped line. Until then `odin/code_rows` does the arithmetic on stops, which is portable code and no native binding.
2. **Drawing a byte range of a shaped line.** Segments are shaped again for their sprites, so kerning across a segment edge is lost, although positions do not drift. Needed: `rasterize_range(bm, line, from, to, rgba, runs, scale)`.
3. **Real bold and italic faces.** `Font` has a family and a size only. Needed: `font_init` with weight and italic, plus a promise about advances, or a relayout by the caller.
4. **Bitmap limit.** A line wider than 16384 px cannot be one sprite. The 256 byte segments avoid it. Gap 2 would solve it properly.

Duplicated code:

- Tab expansion exists in `odin/metalview/display.odin` and `odin/rich_layout/source.odin` in Emaki. A display map belongs beside `is_hard_break` in Gekko's `text`.
- Greedy wrapping exists in `odin/rich_layout/rows.odin` (`wrap_breaks`) and now, with another rule, in `odin/code_rows`.
- Bukko was not read: only the Emaki checkout may be used here. The comparison with Bukko is open and belongs to the cross review.

## 14. Implementation steps

After every edit run the type check given in the role prompt. Build only what you then run.

1. **Bench first.** Write `tests/code_pane/bench/main.odin` from the scene code in `tests/editable_lasso/workspace/workspace_test.odin`. Cases: 100 and 100,000 lines and one 20,000 byte line, each with 60 inserts and draws. Run it with `-o:speed` on the unchanged tree and keep the output in the notes directory.
2. **Proof.** Write `CodeRows.lean` with the seven theorems. Run `.raven/raven lean prove`.
3. **`odin/code_rows`.** Port `breaks`, `row_of`, `row_at` and the index from the model. Add its 8 tests and run them.
4. **Sprite emphasis.** Add `flags` and `emphasize` as in 6.4. In `native.odin` share the shaping and the upload with `native_make`, and call `rasterize_emphasized` with one run over the whole text. Name the fields in the three positional `sc.Key` literals of `sprite_cache/bench/main.odin`. Add the parameter to `tc_get` and `canvas_text`.
5. **`code_layout.odin`.** Add `lines: Code_Lines` to `Pane_Box`. Build: display map, shape, cells, breaks. Take cell edges from neighbouring primaries, smaller first. For an empty display text use no shape, no cells and `breaks = {0, 0}`. Apply the one row fast rule before `breaks`. Release it in `box_destroy_local` and in the failure paths of `code_init`.
6. **Move the readers, wrap still off.** In `code_text.odin` let `code_caret_rect` and `code_hit` use the layout, then remove `code_shape`, `code_prefix_width` and `code_fragment` if nothing uses them. In `code.odin` rewrite the row loop as in section 7, with segments in `code_style.odin`. Replace `code_shape_hit` by the row version, drop `code_shape_measure`, and keep `measure_text`, which the chrome uses. `code_cursor_span` stays the one rule for the block caret. `code_block_cursor` keeps its signature for `code_cursor_test.odin` only if production still calls it. Otherwise move those lines of the test to `code_layout_block`.
7. **Hop.** Add `place` to `hop_place_badges` and pass a procedure that uses the layout.
8. **Checkpoint.** Run all `host` tests and `composition_test.odin`. With wrap off everything must pass, apart from the one test named in section 10. Run test 1, 2 and 5 of `host`.
9. **Marks and line styles.** Add the store reading, the style resolution and the four public procedures. While a preview is shown, apply a call to the committed engine first. If that works, apply it to the preview. If the second fails, call `fail(ws, .Allocation)`, because the two would differ.
10. **Wrap.** Add `code_wrap.odin`, `Pane_Spec.wrap` with the copy at `workspace.odin:332`, and `ce.Config.wrap`. Add `hit_row` in `editor_scene`. Call `code_wrap_sync` at the places listed in section 7. The wheel route calls it before and after it scrolls.
11. **Lasso with wrap.** Change `code_layout_inputs`, `lasso_inputs` and the target source in `lasso_project_code`. Give `lasso_project_frame` the frame it converts, so that both sources share the clip and the text lookup.
12. **Vim switch.** Add `set_code_vim`. In `pane.odin:544` and `code.odin:378` test only the snapshot. In `consumer/regions.odin:82` test `engine_vim_enabled`.
13. **Chords.** In `code_key`, after `code_hop_key` and before `code_shortcut`: for `ev.mods == {.Command, .Option}` and not a repeat, `v` calls `set_code_vim` and `l` calls `set_code_wrap`. Take the letter from `ev.shortcut`, else from `rune_for_code`. Consume the chord also when the call answers `.Busy`.
14. **Document Vim.** Set `vim_disabled = false`. In `document_key` pass Control with a letter from `ev.shortcut`, else from `rune_for_code`. Leave printables unhandled there, so that `host_key` delivers the `Text_Event`. Add a Document branch to the `Text_Event` case that sends each rune through `native_doc.surface_key` with `rune` set, and settles a finished lasso as `document_key` does. Move that tail into a shared procedure. Do not translate key codes into runes for printables: `G` and `$` need the event text.
15. **Options.** `opts.vim = false`. Add `--wrap`, refused when repeated. Fold `Canvas` with `strings.equal_fold` only when the title is ASCII. `movie_path(path)` accepts an absolute path as now, and a relative one when it contains no `://` and `"/" + path` would be accepted, so `file:///a.mov` stays refused. In `main.odin`, before `movie_readable`: join a relative path to `os.get_working_directory` without cleaning it, so that symlinks keep their meaning, check `movie_path` again and use the owned result everywhere. Replace the typed title by the pane's own title when both are ASCII and equal without case, then pass that on. `book_requested` folds likewise. `host.focus_title` stays exact: it is an API for known titles, and Rust folds in `main.rs`. Update the usage text and `inputs.odin`.
16. **Scripts.** Check each script that runs the consumer. The smoke run at `mise.toml:2287` and `teardown` in `main.odin` relied on Vim being on. Where a script tests Vim keys, pass `--vim` or set `opts.vim`. Do not weaken an assertion.
17. **Tests and controls.** Add the remaining tests of section 11, `tests/code_pane/check.py` and its own `test_check.py`, and the mise task.
18. **Measure again** with the bench of step 1. Median draw times at 100,000 lines with wrap off must not be above the baseline by more than the spread between two baseline runs. Write both tables into `host/design.md` with the limits of section 4.
19. **Safety.** Run the safety check of the role prompt against the base. Add `// lifetime:` comments to `Code_Layout`, `Code_Lines` and `Index`.
20. **Gate tasks.** Run `verify:code-pane`, then `test:workspace-host`, `verify:code-editor`, `verify:code-ime`, `verify:editable-layout` and `verify:packages`. Also run `test:sprite-cache`, `test:strip-window`, `test:metalview`, `verify:composer`, `verify:workspace-video` and `verify:scan-reader`, because their code or their options changed.
21. **`ODIN-PARITY.md`.** Update lines 123, 133, 148, 181 and 186 with what now exists, the tests, and what stays open. Leave every box unticked whose Rust file still has a listed gap. By section 15 that is at least 181 and 186.

## 15. Left open on purpose

- `--video` for containers other than MOV and MP4, which another audit slice covers.
- Real bold and italic faces, and the GPUI break rule in its last details (sections 5 and 13).
- `min_width`, gutter markers and bar styles. The Rust plain text element does not paint them either.
- Rust's 40 pt gutter, 2 pt bar caret and hidden caret during a selection.
- Up and down by visual row. Rust moves by logical line.
- Edit time at 100,000 lines, which is the engine's document copy.
- With a lasso attached, `rl.build` still lays out the whole document after each change, with wrap on as well.
- A live window test of the chords and of pointer input. All checks here are offscreen.
- The comparison with Bukko.
