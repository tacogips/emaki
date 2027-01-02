# Pipe tables, wrapping table cells and smaller editor repairs

Slice `emaki-pipe-tables`, base `f3e186bd`. This is the design. The implementer adds a section
"Results" at the end with the measured numbers and the checks that ran.

`N` is the notes folder `.../opus.KmMAFyIX/notes/emaki-pipe-tables`. It holds `handover.md` (the request
from Bukko) and `lean/` (the proofs of this design).

State of this design: read from the code, not run. The Lean text in `N/lean` was compiled
with warnings as errors inside copies of the two real proof files and uses only the allowed axioms. No
Odin code was compiled and no timing was measured here.

## 1. What is missing now

| # | Gap | Where |
| - | --- | ----- |
| 1 | Only Djot tables can be read. `Format` is Djot, Typst or LaTeX, and the Djot rows are read inside the parser with Djot's rules (pipes in code spans do not split, outer pipes are required). | `odin/markup/markup.odin:16`, `odin/markup/rows.odin` `cell_end`, `delimiter_line` |
| 1 | A `markup_view.View` can only be made from Djot source. A caller with its own text cannot use the column layout, because `surface_set_markup` requires the host text to equal the view text. | `odin/markup_view/markup_view.odin` `init`, `odin/document_host/native/djot.odin` `surface_set_markup` |
| 2 | A table wider than the pane is not aligned at all. `fit_table` returns false and every row keeps its natural wrapped paragraph. The test `djot_narrow_table_keeps_natural_rows` asserts this. | `odin/markup_view/table.odin` `fit_table` (`total > pane`), `odin/document_host/native/djot_test.odin:187` |
| 3 | Every panel gets a shape cache of 2 MiB, whatever the size of its text. | `odin/rich_editor/panel.odin:224`, `odin/rich_layout/plan_types.odin:571`, `odin/text_cache/cache.odin:26` |
| 3 | A change of width builds the whole plan again even without wrapping: the retained viewport must be equal, and the refresh also refuses another viewport. | `odin/rich_editor/layout.odin` `build_locked` (`snapshot_equal(p.retained_vp, vp)`), `odin/rich_layout/refresh.odin:154` |
| 4 | There is no `rl.row_extent`. `source_editor` takes the width of a line from its last position, which is wrong for right-to-left text. A test helper of that name exists in `odin/rich_paint/round5_test.odin:70`. | `odin/rich_layout/frame_access.odin`, `odin/source_editor/source.odin` `measure` |
| 5a | The line of a diagram edge runs through its label. The route is stroked whole, then the label is drawn on it without a gap. Present since `835db62e`. | `odin/diagram_view/frame.odin` `build_connector` |
| 5b | The caret bar covers `x .. x+2`, so at the start of a line it covers the first letter. | `odin/rich_layout/build.odin:1292` `caret_local_rect`, `odin/rich_paint/plan.odin:597` |
| 5c | **Already repaired on the base.** The gutter is an option of the host: `source_editor.Config.line_numbers`, and `Style.gutter.enabled` for a bare panel. No test covers `line_numbers = false`, so this slice adds that proof and changes no code for it. | `odin/source_editor/source.odin:12`, `:95`, `:169`, `odin/rich_editor/layout.odin:62` |

## 2. User journey

1. A reader opens a Markdown note with a pipe table. The preview shows aligned columns with a bold header.
   It shows no pipe and no row of dashes.
2. The reader makes the pane narrow. The columns stay aligned and long cells wrap inside their column,
   also in Japanese. A Djot table does the same.
3. The reader clicks on the second line of a wrapped cell, selects across cells, moves up and down inside a
   column, copies and searches. Every byte is the byte of the text; wrapping adds and removes nothing.
4. The writer resizes a source editor with 5,000 lines. Without wrapping, no line is shaped or laid out again.
5. The writer puts the caret before the first letter of a line and can still read that letter.
6. The label of a diagram edge is readable, with the line interrupted around it.

## 3. Invariants

Reader
- R1. Every byte of a row is a splitting pipe or belongs to exactly one raw piece (proved).
- R2. A pipe splits if and only if an even number of backslashes stands directly before it (proved). Code spans do
  not protect a pipe. This is the rule of GitHub's tables and of the handover.
- R3. Pieces are ordered, disjoint and inside the row (proved). Trimming and removing the outer pieces keeps this.
- R4. Every row of the result has exactly `columns` cells. Missing cells are empty, surplus cells are dropped.
- R5. `runs` of a cell cover its text once and in order. Source and text bytes of a run are equal.
- R6. Work is linear in the bytes read plus the cells returned. Refusing a block reads only its first two lines.

Columns
- C1. When the natural widths fit, the present pad path runs and its result is unchanged bit for bit.
- C2. Otherwise the column widths add up to exactly the available units, no column is wider than its content, and a
  common cap preserves the measured word minimums when they fit (proved). When
  they exceed the budget, it caps the minimums themselves. See
  [Whole words in narrow tables](emaki-table-words.md).
- C3. Column positions are the same in every row of a table.
- C4. A table whose narrowed columns would get less than `MIN_COLUMN` keeps its natural rows, as today.

Layout and navigation
- L1. Column boxes of a line partition its bytes. Text, copy, search and byte positions do not change.
- L2. One logical line with cells is **one** host `Row`, as high as its highest cell, with cells inside. So the host
  rules about ordered, disjoint bands, contiguous bytes, windowing, media, publication and Hop stay as they are.
- L3. A host row without cells behaves exactly as before, including the constant time of a long vertical move.
- L4. A refreshed plan of another width equals a cold build of that width.
- L5. The cache budget of a live workspace only grows.
- L6. A larger budget never makes a resize slower than the 2 MiB cache did. So choosing a victim must not scan the
  whole cache. The order of victims stays exactly `(is_recent, is_shape, last_epoch, id)`.

## 4. Packages and exact public API

Dependencies do not change: `markup` has no Emaki import; `markup_view` imports `markup`, `rich`, `document_view`;
`document_host/native` imports `markup_view`, `rich_layout`, `document_host`; `rich_layout` and `document_host` never
import `markup_view` or each other.

### 4.1 `odin/markup/pipe_table.odin` (new)

```odin
// A table of the GitHub Markdown form. Not a Markdown reader: the caller finds blocks and removes
// quote and list prefixes.
Column_Align :: enum u8 {None, Left, Center, Right}

// Equal numbers of bytes of the source and of Pipe_Table.text.
Pipe_Run :: struct {source, text: Span}

Pipe_Cell :: struct {
	at:   Span,   // trimmed source bytes, escapes included; empty at the row end for a missing cell
	text: Span,   // in Pipe_Table.text, with \| read as |
	runs: [2]int, // range of Pipe_Table.runs
}

Pipe_Row :: struct {
	line:  int,    // index into the lines passed by the caller
	at:    Span,
	cells: [2]int, // range of Pipe_Table.cells, always `columns` long
}

Pipe_Table :: struct {
	rows:      []Pipe_Row, // rows[0] is the header; the delimiter row is not in the list
	cells:     []Pipe_Cell,
	runs:      []Pipe_Run,
	aligns:    []Column_Align,
	text:      string,
	columns:   int,
	lines:     int, // input lines used, delimiter included
	allocator: runtime.Allocator,
}

Pipe_Limits :: struct {source_bytes, columns, cells, runs: int}
DEFAULT_PIPE_LIMITS :: Pipe_Limits{8 * 1024 * 1024, 256, 524288, 524288}

// Number of columns when `header` and `delimiter` start a table, otherwise 0. Allocates nothing.
pipe_table_columns :: proc(header, delimiter: string) -> int

// lines are the contents of consecutive lines of one block in source bytes, without prefix; a trailing
// CR or LF is ignored. found = false with .None means "not a table"; the block is then a paragraph.
pipe_table_read :: proc(out: ^Pipe_Table, source: string, lines: []Span, limits := DEFAULT_PIPE_LIMITS,
	allocator := context.allocator) -> (found: bool, err: Error)
pipe_table_destroy :: proc(t: ^Pipe_Table)

// Source byte of a byte of the cell text, for highlights, Find and Split follow. `text` may equal the end.
pipe_source_at :: proc(t: ^Pipe_Table, cell: int, text: int) -> (source: int, ok: bool)
```

Rules:
1. Trim spaces, tabs, CR and LF at both ends of a line. One splitting pipe at the start and one at the end are outer
   pipes; their empty outer piece is dropped. A line that is only `|` has no cell.
2. `pipe_cut :: proc "contextless" (row: string, from: int) -> int` is private and the one splitting loop. `from` is 0 or the byte after a cut, where no backslash is pending.
   It returns the next splitting pipe or `len(row)` and allocates nothing. Everything uses it. An exported wrapper
   `pipe_cuts :: proc(row: string, out: []int) -> (count: int, ok: bool)` serves the oracle; `ok` is false when `out` is too short.
3. A delimiter cell is, after trimming, `:?-+:?`. The delimiter line must contain a pipe, otherwise `text` over
   `---` would stop being a heading. Header and delimiter need the same number of cells, at least 1.
4. Body rows follow until a blank line or a line that starts another block: after at most 3 spaces one of `>`, `#` 1 to 6 times
   then space or end, a fence of 3 or more `` ` `` or `~`, a bullet `-`, `+`, `*` or a number of 1 to 9 digits with `.` or `)` followed by space or end,
   a thematic break, or an indent of 4 or more columns. HTML blocks are the caller's: it passes fewer lines. A body line without a pipe is a row with one cell.
5. Cell text is the trimmed cell with the backslash of every `\|` removed. No other escape is changed; inline marks belong to the
   caller, whose inline reader runs over the cell text and maps back with `pipe_source_at`. So `` `a \| b` `` reaches that reader as `` `a | b` ``.
6. Checks before work: `out` zero, allocator present, limits positive and at most the default, spans ordered, disjoint, inside `source` and on
   scalar boundaries (`.Bad_Index`), valid UTF-8 in the lines used. Exceeded limits give `.Source_Limit` or `.Output_Limit`; the product
   `rows * columns` is checked with `admit` before cells are appended.

### 4.2 `odin/markup_view/pipe.odin` and `columns.odin` (new)

```odin
GAP :: "    "                     // between cells of a pipe table; no pipe in the text
MIN_COLUMN :: 24 * UNIT           // one 16 pt Japanese character and some room

// A table already written into the caller's text. Cells of a row are separated by exactly GAP, also
// empty ones, and the last cell ends at the end of the line.
Placed_Row   :: struct {line, from: uint, cells: []Cell}
Placed_Table :: struct {columns: int, aligns: []Align, rows: []Placed_Row}

// A View over the caller's own text. Copies everything. It has the tables, no shifts and no spans.
init_tables :: proc(out: ^View, text: string, tables: []Placed_Table, allocator: runtime.Allocator) -> Error

// A complete View of one pipe table as plain text with a bold header.
init_pipe_table :: proc(out: ^View, table: ^markup.Pipe_Table, style: Style, allocator: runtime.Allocator) -> Error

to_align :: proc(a: markup.Column_Align) -> Align // None is Left

// Shares `available` units among columns. ok = false when a column would get less than
// min(natural, MIN_COLUMN). natural is not changed; out may not alias it.
share_columns :: proc(natural: []i64, available: i64, out: []i64) -> (ok: bool)

// The sharing alone, without the minimum. Needs equal lengths, naturals and available >= 0.
share_units :: proc(natural: []i64, available: i64, out: []i64) -> (ok: bool)
```

`fit_table` keeps its signature and result. The measuring half (the loop that fills `columns`, and the checks) moves into
`measure_columns :: proc(v, table, widths, gap, pane, columns) -> (total: i64, ok: bool)`, used by both paths. There the present rejection of
a single cell wider than the pane moves into `fit_table` only, because such a cell now wraps.

`init_tables` refuses with `.Invalid`: a line number or `from` that is not the start of that line, rows out of order, cells that are
not ordered, not separated by exactly `GAP`, outside their line or off scalar boundaries, a last cell that does not end
the line, more cells than columns, or a tab or line break inside a cell. Bytes between `from` and the first cell are a prefix such as `> `. `Row.skipped` is always 0.

`share_units`: naturals `n_i`. If the sum fits, copy. Otherwise find the largest `c` with `sum min(n_i, c) <= available` by binary search
on `0 .. available` (about 40 rounds, no allocation), then give one more unit to the first `available - sum` columns with `n_i > c`.

### 4.3 `rich_layout`

```odin
// types.odin: one segment of a line laid out in its own box. Used for table cells.
Column_Box :: struct {
	bytes:    R,
	x, width: f32,
	align:    r.Block_Align,
	wrap:     bool,
}
// Content gains:  columns: []Column_Box
// Row gains:      column: [2]f32   // x0, x1 of its box in view coordinates; zero for an ordinary row
// Row_Caret gains: bar: bool       // a text bar, which rich_paint puts before x

// frame_access.odin: ink-independent horizontal extent of a row from pens and advances, in view coordinates.
// A glyphless row reports the extent of its positions. False for a bad index or a row without either.
row_extent :: proc(view: View, row: int) -> (lo, hi: f32, ok: bool)

// plan_types.odin
PAINT_CARET_BAR :: BAR_CARET_STROKE // 2 pt, exported for source_editor and rich_paint
SOURCE_CACHE_MIN :: 2 * 1024 * 1024
SOURCE_CACHE_MAX :: 64 * 1024 * 1024
SOURCE_CACHE_PER_BYTE :: 384
source_budget :: proc "contextless" (bytes: int) -> u64
// Raises the budget of a live workspace. Never lowers it and never enables a cache made with budget 0.
workspace_raise_budget :: proc(w: ^Workspace, budget: u64)
```

`text_cache` gains `raise_budget(c: ^Cache, budget: u64)`, which only assigns when the cache is initialized, `c.budget > 0` and `budget > c.budget`. `retained <= budget` stays true, so
its model needs no new transition.

Correction after gate run 9: the first version of this design kept the scan of all nodes for every victim. With 64 MiB
that made a wrapped resize of 5,000 lines about three times slower than on the base. Each kind now keeps its visible nodes in an
intrusive list in ascending `(last_epoch, id)` order. Publishing and touching link at the tail, `retire` unlinks, and
`pick_victim` takes the first eligible node of: old layouts, old shapes, recent layouts, recent shapes. The two links
add 16 bytes to a node and to its charge. No allocation is added, and the victim order does not change, so model and proofs stay.

Columns in the build (`odin/rich_layout/columns.odin`, new; `build.odin` only calls it):
- `columns_valid`: empty is valid. Otherwise `wrap = true`, text without a line break, no pads, lead, elements, previews or blocks, and boxes that
  partition the text in byte order on scalar boundaries, none empty, `x >= 0`, `width > 0`, finite, ascending and disjoint in x.
  Anything else is `.Invalid_Data`. `validate` calls it.
- In `layout_line`, with columns present, `layout_columns` runs instead of the segment loop. For each box it sets `b.width`, `b.wrap`, `b.align` and a new
  `b.column_x`, calls `layout_text(b, box.bytes, {})` from the **same** empty stack, records the greatest returned height, and restores the fields. The returned stack has that height.
- `layout_text` and `layout_row` add `b.column_x` to the alignment offset (at `build.odin:844` and `:1021`) and store `Row.column`. Inside a column the offset is taken per row
  (`if sized || b.in_column`), so each wrapped line of a right-aligned cell ends at the column edge.
- `edit_scope` returns false with columns. Columns never come from `content(commands)`.
- `hit_local`: when the plan has columns, take the row with the smallest `(distance to column x, distance to y, index)`. Otherwise the present binary search.
  `frame_publish` already handles rows that are not sorted by y by walking all rows of this one line.

Width change without wrapping (`refresh.odin`):
- `width_free(src, data, options)` is true when old and new inputs have `wrap = false`, the same viewport x and y, and there is no element, preview, block with an align other than
  Left, format with a background, or stored box. Then `viewport.w`, `viewport.h` and `wrap_width` may differ. All other comparisons stay.
- The box width of a text row is the only stored value that depends on the width. Add one accessor `text_row_box(row, inputs) -> Row_Box` that replaces `w` by `sat_i32(f32(max(inputs.viewport.w, 0)))` when `inputs.wrap` is false and the row is
  not a block. Use it in `publish_frame` (the intersection) and in `row_rect`. On a cold build it changes nothing. Do not write into the borrowed rows.

### 4.4 `document_host`

```odin
// One visual line of one cell, in the coordinates of its Row. Boxes of one column share x0 and x1.
Row_Cell :: struct {
	x0, x1:     f64,
	y, h:       f64,   // y from the top of the Row
	start, end: uint,
	stops:      [2]int, // range of Row.stops
	gap:        bool,   // separator or prefix, not content
}
// Row gains: cells: []Row_Cell  // nil for an ordinary row; borrowed during install
```

`Layout` and `Stored_Row` keep a copied `cells` slab and a range; `Layout.grid: bool` tells that any row has cells. Every place that frees or stages a layout frees the slab too (`layout_free`, `staged_layout_free`).

`odin/document_host/cells.odin` (new) holds validation and choice:
- Validation in `install_rows_locked`: cells cover `[start, end]` in order without a hole; finite boxes inside the row height; `x1 > x0`; stop ranges partition `stops`, each non-empty,
  each stop inside its cell; within one column y ascends without overlap. Otherwise `.Invalid_Data` and the installed layout stays.
- `cell_at(cells, x, y)`: smallest `(distance to [x0,x1), distance to [y,y+h), index)`. So a click below a short cell lands on its last line.
- `cell_of_byte(cells, b)`: the last cell with `start <= b <= end`, but at a border shared by content and a gap the content wins.
- `pick_in_row` gets y and picks among the stops of the chosen cell. `stop_x` looks only at the stops of the cell of the byte. `row_edge` uses the current cell line.
- `vertical`: with `!grid` the present code. With `grid`, repeat at most `min(count, number of visual lines)` times: go to the next or previous line of the same column
  in the row; if there is none, go to the neighbouring row, and there take the first line (down) or last line (up) of the content cell nearest to the preferred x. The preferred x is kept.

### 4.5 `document_host/native`

`grid.odin` (new; `published.odin` is long enough):
- `align_tables` first tries the present path. If the table does not fit, `grid_columns` computes `available = pane - indent - gap * (columns - 1)` in units, calls `share_columns`, and builds for each row the boxes: prefix, cells and separators.
  Prefix and separators do not wrap. Empty cells have no box. A cell wraps only if its column was narrowed. Column x is `indent + sum of earlier columns and gaps`, also for a Djot row with `skipped` columns.
- Tables with a right-to-left piece or without `Table.columns` cells keep the present behaviour. A row that was measured while wrapped cannot give natural widths: rows that are not one visual line are measured
  once with `wrap = false` into the existing width cache of their key, so a long cell no longer makes the table "not plain".
- `Shape_Key` gains `columns: [dynamic]rl.Column_Box`. The comparison `same` includes it; `shape_store` clears it; `layout.odin` frees it. The check `padded` in `surface_prepare_published` also counts columns, so the plan is rebuilt when the loan ends.
- `make_grid_row(view, base, y) -> host.Row` turns all rows of such a plan into one host row with cells. `total_rows` counts one for it.
- Publication, both in the full path and in `surface_prepare_warm`: one `dv.Layout_Row` with `wrap_index = 0`, the box of the whole line and the runs of all visible plan rows, clipped as today. The line height is `view.heights[0]`.
- `surface_set_markup` needs no change: a View of `init_tables` with the same text is accepted, and the Djot hosts take the same path.

### 4.6 Editors, paint and diagrams

- `rich_editor`: `build_locked` calls `rl.workspace_raise_budget(&p.work, rl.source_budget(len(text)))` when `source_mode` is set; this covers opening, loading and growing.
  `init_source` does the same once. Comparing `retained_vp` ignores the **size** of bounds and clip when `style.wrap` is false; then `stage_refreshed_commands` decides. When it answers `.Invalid_Data` for a size change, the
  panel takes the cold path in the same call instead of failing. An edit together with a new size stays a cold build.
- `workspace_host/lasso.odin:343`: raise the budget of `code_work` from the length of the code before its build.
- `source_editor`: `measure` uses `rl.row_extent(v, i)` and keeps its result key. `place` gets `CARET_ROOM :: rl.PAINT_CARET_BAR` (2 pt) between the left text edge and the text: `text` (the clip) stays, `bounds.x = text.x + CARET_ROOM - offset`,
  `bounds.width = text.width - CARET_ROOM + ceil(max_x / 256) * 256`, `max_x = max(0, content + MARGIN + CARET_ROOM - text.width)`.
- `rich_paint` `build_overlays`: if `Row_Caret.bar`, the rect moves left by its width, and its mask is the text mask widened to the left by the same amount but never past `params.clip` or the target. If less than the whole width fits, the
  bar stays at its old left edge and is 1 pt wide. Carets of blocks and the other shapes do not change. `caret_local_rect` and the IME rectangle do not change either, so recorded layouts stay equal.
  Correction after gate run 9: two older tests hold the old place of a bar at the clip edge and follow the rule above:
  `fallback_clusters_keep_their_exact_faces` (bar 1 pt wide at x 0) and the Rich probe of `workspace_host/consumer/regions.odin`.
- `workspace_host/rich.odin` `rich_configure`: the Rich pane clipped exactly at its text, so its caret still covered the first
  letter. The clip given to the editor starts up to 2 pt (`rl.PAINT_CARET_BAR`) further left, inside the pane's inset and the
  placement clip, and only when the left text edge is visible. Text, hits and media keep their bounds.
- `diagram_view`: new `odin/diagram_view/label_gap.odin` with `line_outside_box :: proc "contextless" (a, b: [2]f64, box: gpu.Rect) -> (parts: [2][2][2]f64, count: int)`.
  `draw_label` is split into `label_lines` (wrap, sizes) and the drawing, so `build_connector` knows the shaped box before it strokes. The gap is that box grown by 3 pt. Each route segment
  contributes its parts outside the box; a part that does not continue the last point starts a new subpath. The dash phase of a new subpath is the route length up to its start.
  If less than 6 pt of line would remain on either side of the gap, the line is drawn whole and the label moves beside it: up by half its height plus 3 pt when its segment is more horizontal than vertical, else right by half its width plus 3 pt.

## 5. Ownership and failure

| Value | Owner | End | On failure |
| ----- | ----- | --- | ---------- |
| `Pipe_Table` slices | the value, in `allocator` | `pipe_table_destroy`, which zeroes it | a local candidate is freed and `out` stays zero |
| input of `pipe_table_read`, `init_tables` | caller | end of the call | nothing is kept |
| `View` of `init_tables` | the `View` | `destroy`, after the Surface lets go | `out` stays zero |
| `Content.columns` | caller, temporary | end of `rl.build` | the old plan is invalid as with pads |
| `Shape_Key.columns` | Surface layout | `layout_destroy`, `shape_store` | `key.valid` is false before the build and set only after the copy |
| host cells | `State.layout` or the staged layout | `layout_free` | all copies are allocated before the old layout is freed |
| a refreshed plan | `Pending_Build` borrowing the retained document | commit or discard | cold build, or the error path of today |

Write the `// lifetime:` comments that name these owners. Never free or assign a named result inside a `defer`.
Every new allocating procedure has a test that fails each allocation in turn and finds no leak.

## 6. Proof and model

Lean first. The text is ready and was compiled:
- `N/lean/verified_append.lean` goes before `end Emaki.Markup` in `odin/markup/proofs/Verified.lean`. It proves `pipe_cuts_bounds`, `pipe_cuts_ascend`, `pipe_cut_is_pipe`, `pipe_cut_iff` (R2), `pipe_covered_once`,
  `pipe_spans_ordered` (R3) and `pipe_row_covered` (R1).
- `N/lean/markupview_append.lean` goes before `end MarkupView` in `odin/markup_view/proofs/MarkupView.lean`. It proves `share_sum`, `share_bounds`, `level_step` and `share_fills` (C2).

Binding to Odin, as the existing parts do it:
- `odin/markup/proofs/Oracle.lean` prints `pipe HEX CUTS`: every string up to length 6 over `| \ a` (3 + 9 + ... + 729 = 1,092 strings) and some longer ones, with `pipeCuts false 0`. `CUTS` is `-` or comma separated. `odin/markup/oracle/main.odin`
  compares `markup.pipe_cuts`. Add the family to `FAMILIES`, to both counts and to the regular expression in `odin/markup/check.py`.
- `share_units` follows `cell_pads`: the definition is mirrored and a test compares it, for all tables of up to 4 columns with naturals 0 to 6 and every available width, with a direct search for the cap.

Quint: no new model. The slice adds no state that lives across events and no concurrency. The budget only grows, and a refresh is the existing staged build.

## 7. Acceptance tests

Write each test first and see it fail on the base for the stated reason. Expectations come from the text or from arithmetic, not from a run.

`tests/pipe_tables/reader_test.odin` (headless)
1. `sample_is_a_table`: the five lines of the handover. 3 columns; Left (`None`), Right, Right; 4 rows, 5 lines used; row 3 is `Geostationary`, `35,786`, `1,436.1`; the source bytes of every cell equal its text. No text contains `|` or `---`.
2. `each_alignment`: `---`, `:--`, `--:`, `:-:` in one table.
3. `escaped_pipes`: `a\|b` is one cell with text `a|b`, two runs, and source bytes `a\|b`; `` `x \| y` `` is one cell; `` `x | y` `` is two; `a\\|b` is two cells (`a\\` and `b`). `pipe_source_at` of the `b` in `a|b` is 3 bytes after the cell start, not 2.
4. `uneven_rows`: with 3 columns, `| 1 |` gives `1`, empty, empty; `| 1 | 2 | 3 | 4 |` gives three cells. Without outer pipes the same.
5. `not_a_table`: no delimiter row; 2 cells over 3; `text` over `---`; `|--|x|`. `found` is false and nothing is allocated.
6. `ends_and_line_breaks`: CRLF; the table at the end of the file with and without a last line break; a blank line; each block start of rule 4.
7. `japanese_cells`: `| 軌道 | 高度 |`, ranges on scalar boundaries.
8. `limits_and_failures`: each limit at the value and one above it; a header of 256 columns with 3,000 one-cell rows is refused by `cells` before it is built; each allocation fails once; a bad span is `.Bad_Index`.

`tests/pipe_tables/columns_test.odin` (headless)
9. `columns_share_the_pane`: units `[100,400,400]`: 600 gives `[100,250,250]`, 601 gives `[100,251,250]`, 599 gives `[100,250,249]`, 900 copies. These use `share_units`. Below the minimum `share_columns` is false: two naturals of 6,400 and 3,071 available units; with 3,072 it gives `[1536,1536]`.
10. `caller_text_makes_a_view` and `bad_places_are_refused`: each refusal of 4.2.

`odin/rich_layout/columns_test.odin`
11. `cells_wrap_inside_their_box`: boxes at x 0, 100, 120 with widths 100, 20, 80. Every position lies in its box, except the trailing space of a wrapped line. Cell tops are equal. Height is the maximum line count times the line height. Every byte is in exactly one row. The same with `日本語の長い文章です`.
12. `right_cells_end_at_the_edge`: every wrapped line of a right cell ends at `x + width`, within 1/64 pt.
13. `hit_uses_the_column`: a point below a one-line cell beside a three-line cell hits the short cell.
14. `row_extent_covers_the_row`: left to right, Hebrew, mixed, empty row, block row, index -1 and the length. For left to right, `hi` equals the last position.
15. `bad_columns_are_refused`.
16. `width_change_equals_a_cold_build`: 1 to 2,000 pt without wrapping, compared through `frame_dump`, `row_rect`, hits and visible rows; `audit_lines` does not grow. With wrapping, an aligned block, a line background, or an element, the refresh answers `.Invalid_Data`.
    The existing refusal test in `refresh_test.odin` keeps its cases for wrapped text; if its options do not wrap, set `wrap = true` there and move the two size cases to this test.

`odin/document_host/cells_test.odin`
17. `a_tall_row_takes_clicks_in_its_cells`, `up_and_down_stay_in_the_column` (also from and to ordinary rows, and with a count of 2^32-1), `home_and_end_use_the_cell_line`, `bad_cells_keep_the_old_layout`.

`odin/document_host/native/grid_test.odin` (offscreen)
18. `sample_keeps_columns_at_652`: a surface 652 pt wide and one 240 pt wide. In both, the left edge of column 1 and the right edges of columns 2 and 3 are equal in all rows within 1/64 pt, also with a Japanese row.
19. `narrow_djot_table_wraps_in_columns`: replaces `djot_narrow_table_keeps_natural_rows`. Each column has one x range in all rows; after widening to 300 pt the old 53.94 still holds.
    In `djot_quoted_table_counts_its_marker` the "2" is now at 31.6 at both widths: at 90 pt the column with `222` keeps its natural width, and only `aaaa` is narrowed, to
    `90 - 13.8 - 26.7 - gap`. With a gap of about 22 pt that is about 27.5 pt, above the minimum of 24. The gap is an estimate; measure it first, and if the column falls below the minimum use a pane of 100 pt for this case.
20. `too_narrow_keeps_natural_rows`: 40 pt wide, no crash, all bytes present.
21. `selection_copy_and_find_follow_cells`: select from a wrapped cell to the next, compare the copied bytes with the text, and check that the painted rectangles lie in the two columns. Cold and warm publication give equal targets. Scroll to the middle of a tall row.

`odin/rich_editor`, `source_editor`, `rich_paint`, `diagram_view`
22. `resize_without_wrap_lays_out_nothing`: 400 and 5,000 lines of `"%04d The quick brown fox jumps over the lazy dog. 日本語の行です。\n"`, 20 widths from 900. Extra `audit_lines`, shape and layout misses are all 0. With wrapping and 400 lines, extra shape misses are 0 (2 MiB gave misses).
23. `budget_follows_the_text`: lengths -1, 0 and 5,461 give 2 MiB (5,461 * 384 = 2,097,024 is below it); 5,462 gives 2,097,408; 174,762 gives 67,108,608; 174,763 and `max(int)` give 64 MiB. It grows after a large paste and never shrinks; a cache with budget 0 stays 0.
24. `caret_leaves_the_first_letter`: text `H` in a panel with room at its left, caret at 0. Pixels of the glyph column equal the picture without a caret, and the bar is at `x-2 .. x`. Without room the bar is 1 pt wide. At 1x and 2x.
25. `place_by_hand` with the new room: content 500, text width 260 gives `max_x = 266` and `bounds = {-48, 50, 770, 170}`; strip, gutter and text do not change. `caret_room_keeps_gutter_clean`: no caret pixel in the gutter.
26. `gutter_is_the_hosts_choice`: `line_numbers = false` gives a gutter of width 0, text from `area.x` and no number pixels; switching it on again works. This proves 5c and passes on the base.
26a. `victims_follow_the_scan_order` (`odin/text_cache`): a fixed random sequence of publish, acquire, release, frame, clear and invalidate. Before each step the
    victim equals the minimum of a full scan, written in the test, and both lists are ordered and hold exactly the visible nodes.
26b. `all_panes` (`odin/workspace_host/consumer`): the caret of the Rich pane stands before the text at 1x and 2x.
27. `edge_label_has_a_gap`: a horizontal edge, long enough, with a label. Inside the shaped label box no pixel has the line's colour (use a stroke colour that differs from the text), left and right of it the line is there. `short_edge_moves_its_label`. `line_outside_box` by hand: `(0,0)-(10,0)` and box `4..6` give `0..4` and `6..10`; outside, touching, fully inside, and diagonal.

### Fault controls

Run with `ODIN_CHECK_CONTROLS=1`. Each replaces exact text that occurs once, in a private copy, and the named test must run and fail.

| Name | Change | Test |
| ---- | ------ | ---- |
| `escape-ignored` | `pipe_cut` splits at a pipe after a backslash | `escaped_pipes` |
| `uneven-header` | header and delimiter need not have equal counts | `not_a_table` |
| `columns-grow` | the cap of `share_units` is one unit too high | `columns_share_the_pane` |
| `cells-stack` | `layout_columns` passes on the stack instead of an empty one | `cells_wrap_inside_their_box` |
| `first-line-only` | `cell_at` ignores y | `a_tall_row_takes_clicks_in_its_cells` |
| `fixed-budget` | `source_budget` always returns the minimum | `budget_follows_the_text` |
| `stale-width` | `text_row_box` returns the stored width | `width_change_equals_a_cold_build` |
| `caret-on-letter` | the bar is not moved | `caret_leaves_the_first_letter` |
| `victim-order` | `pick_victim` offers recent nodes before old ones | `victims_follow_the_scan_order` |
| `label-on-line` | the gap box is empty | `edge_label_has_a_gap` |

Existing controls: search `tests/` for texts of lines you change (`fault_controls.anchors` reports them) and update the anchor, never delete the control. `tests/source_editor/check.py` has one on `bounds = {text.x - offset,` and a fixed `TEST_COUNT`; take that count from the source.

## 8. The mise task

Add `"verify:pipe-tables"` to `depends` of `[tasks.test]` after `"verify:last-markup"`, and add exactly:

```toml
[tasks."verify:pipe-tables"]
description = "Verify pipe tables, wrapping table cells, editor resize, caret and edge labels with proofs, pixels and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
python3 -B scripts/formal_part.py odin/markup/proofs/Verified.lean
python3 -B scripts/formal_part.py odin/markup_view/proofs/MarkupView.lean
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" odin/markup --collection emaki=odin --forbid odin/markup_view --forbid odin/rich_layout --forbid vendor/gekko --forbid-tests-under odin
python3 -B "$deps" odin/markup_view --collection emaki=odin --require odin/markup --forbid odin/rich_layout --forbid odin/document_host --forbid vendor/gekko --forbid-tests-under odin
python3 -B "$deps" odin/rich_layout --collection emaki=odin --forbid odin/markup_view --forbid odin/document_host
python3 -B "$deps" odin/document_host --collection emaki=odin --forbid odin/markup_view --forbid odin/rich_layout
python3 -B tests/pipe_tables/check.py "$RAVEN_RUN_DIR/pipe-tables"
'''
```

`tests/pipe_tables/check.py` follows `tests/markup_styles/check.py`: a list of packages with named tests, one build per package and mode from `check_modes.modes()`, `check_jobs` for the number of jobs, `fault_controls.wanted("verify:pipe-tables", ...)`, a proven baseline
before the mutations. Native packages use `-define:ODIN_TEST_INLINE=true -thread-count:1`. It reads the names of the tests from the files of this slice and fails when a listed file has none. It measures no time.

## 9. Instructions

After each edit run the typecheck command of the brief; run only the tests of the package you changed. Stop and report if a step contradicts the code.

1. Write `bench/source_resize/main.odin`: for 400 and 5,000 lines, with and without wrapping, 20 widths: ms per step, shape and layout misses, `workspace_cache_stats(...).retained` and the budget. Build it with `-o:speed` and run it three times **before any other change**. Keep the log in `N`. It is no mise task.
2. Append the two Lean texts. Add the oracle family, `pipe_cuts` and the row splitter in `pipe_table.odin`. Run `bin/raven lean prove` on both files and the oracle part of `odin/markup/check.py`.
3. Finish the reader and tests 1 to 8.
4. `markup_view`: split `measure_columns`, add `columns.odin` and `pipe.odin`, tests 9 and 10. The suites of `verify:markup-styles` must still pass without changed expectations here.
5. `rich_layout`: `row_extent` (test 14) first, then `Column_Box`, `columns.odin`, the offsets, `hit_local`, tests 11 to 13 and 15. Ordinary rows must stay bit for bit equal: the recorded comparisons of `test:rich-layout` show it.
6. `document_host`: cells in `Row`, storage, validation, choice, vertical moves; test 17. All old tests pass unchanged.
7. `document_host/native`: `grid.odin`, `Shape_Key.columns`, both publication paths, tests 18 to 21, and the two changed Djot expectations. Update the test name in `tests/markup_styles/check.py`.
8. Budget and width change: `text_cache.raise_budget`, `source_budget`, `workspace_raise_budget`, `width_free`, `text_row_box`, `build_locked`, `lasso.odin`; tests 16, 22, 23.
9. `source_editor.measure` with `row_extent`; the caret in `rich_layout`, `rich_paint` and `source_editor`; tests 24 to 26. Look at each changed recorded or pixel expectation and change it only when it holds the old place of a bar caret.
10. `diagram_view`: tests 27, then the repair.
11. Write `check.py`, the mise task and its entry in `depends`. Run `verify:pipe-tables` once without and once with `ODIN_CHECK_CONTROLS=1`.
12. Run the bench again and write both tables under "Results", with the memory cost: budget and retained bytes before and after. If the retained size at 5,000 lines reaches the 64 MiB limit, say so.
13. Renew the docs: `design.md`, `implementation.md` and `tests.md` where the package has them, for `markup`, `markup_view`, `rich_layout`, `rich_editor`, `source_editor`, `rich_paint`, `document_host`, `diagram_view`, `text_cache`; the fallback for wide tables in `docs/migration/emaki-markup-styles.md`; `ODIN-PACKAGES.md`; `ODIN-PARITY.md`.
14. Run the safety check of the brief with the base commit, `verify:packages`, `verify:check-modes` and `verify:suite-tasks`. Write what still needs a build to `N/needs-build.txt`.
15. Write `N/handover-bukko.md` with section 10, corrected to the final names.

If time runs short, steps 1 to 9 and 11 are the slice; report step 10 as open rather than weaken a test. Do not reduce the grid to rows of spaces.

## 10. Content of `handover-bukko.md`

1. Take the new Emaki pin. Rebuild; no call has to change for Djot or for source panels.
2. Delete `odin/editor_cache` and its calls of `fit`: `ed.init_source` now uses the same rule (384 bytes for each byte of text, 2 to 64 MiB) and grows with the text. Keep `resize_shapes_nothing_again` as a test against Emaki.
3. In the Markdown path of `text_book`, where a paragraph starts, pass the contents of its lines (after quote and list prefixes) to `markup.pipe_table_read`. When `found` is false go on as today. When true, skip `table.lines` lines. Stop the line list before an HTML block.
4. For each cell run the inline reader over its text and map the result to the source with `pipe_source_at`. Write the cells of a row into the document text with `mv.GAP` between them, also around empty cells, make the header bold, and record each cell's range in a `mv.Placed_Row`.
5. After the document text is complete, call `mv.init_tables(&view, text, tables, allocator)` and give the view to `surface_set_markup`, as `formatted_window/view.odin` does for Djot. The text must be equal byte for byte. Release the Surface before the view.
6. Use the source ranges of the cells for selection, highlights, Find and Split follow.
7. Tests: the preview of `reading-notes.md` contains no pipe and no row of dashes; columns line up at 652 pt and in a narrow window, with Japanese; Find marks a word in a wrapped cell; a click in a cell selects the source cell in Split; a block without a delimiter row stays a paragraph.
8. The caret bar now stands before the letter. A host that puts text at the left edge of its clip gets a 1 pt bar there; give 2 pt of room for the whole bar.

## 11. Gekko gaps

No primitive is missing for this slice, and nothing in it adds low-level code: wrapping uses the text shaping that `rich_layout` already uses, and the gap in an edge is ordinary path geometry.
Useful later, not needed now: `paths.stroke` with a list of excluded rectangles, if other views need lines around labels.

Duplicated between Emaki and Bukko:
- the cache budget rule: `editor_cache.odin` in Bukko; ends with this slice;
- inline and quote parsing: Bukko's `text_book/markdown.odin` and Emaki's `markup/inline.odin`; stays;
- building a text and store for a Surface: Bukko's `formatted_text` and `markup_view`; `init_tables` shares only the tables.

## 12. Left open on purpose

- A complete Markdown format in Emaki. Cells give text and ranges; inline marks are the caller's.
- Rules, borders, backgrounds, column resizing and horizontal scrolling of tables.
- Aligning tables with right-to-left text. They keep natural rows.
- Panes so narrow that a column would get less than 24 pt. They keep natural rows.
- Copying a table as Markdown or as tab separated text. Copy gives the shown text.
- A label under another edge or shape that is painted later. Order between items is the document's z order.
- A 5,000-line text that wraps: the cache limit of 64 MiB may not hold it all. The bench reports it.
- Bukko's own changes, and the whole test of the repository, which belongs to the merge.

## Results

Three runs per version with `-o:none`. Each run averages 20 resize steps
from 880 to 500 points after a 900-point warm-up. The table shows the median
of the three run averages. Misses count all 20 steps. Retained bytes include
the payload and index.

| Lines | Wrap | Median ms/step before → after | Shape misses before → after | Layout misses before → after | Retained bytes before → after | Budget bytes before → after |
| ---: | :--- | ---: | ---: | ---: | ---: | ---: |
| 400 | Off | 139.726 → 0.238 | 8,020 → 0 | 8,020 → 0 | 2,092,718 → 4,402,737 | 2,097,152 → 11,520,000 |
| 400 | On | 156.132 → 49.981 | 8,020 → 0 | 8,020 → 8,020 | 2,092,718 → 10,043,377 | 2,097,152 → 11,520,000 |
| 5,000 | Off | 3,317.617 → 2.722 | 100,020 → 0 | 100,020 → 0 | 2,092,718 → 55,047,417 | 2,097,152 → 67,108,864 |
| 5,000 | On | 1,705.332 → 620.026 | 100,020 → 0 | 100,020 → 100,020 | 2,092,718 → 67,108,409 | 2,097,152 → 67,108,864 |

With wrapping off, the editor recorded zero extra line layouts. With wrapping
on, changed widths still require new layouts. The 5,000-line wrapped workload
retains within 455 bytes of the 64 MiB cap. The first slice used a full cache
scan for each eviction and reached 5,718.611 ms per step in the median run.
Ordered victim selection brought the median to 620.026 ms per step, compared
with 1,705.332 ms on the base.

The focused suite passed 68 tests across nine packages. All ten fault controls
compiled, and each failed its designated test. Both Lean proofs passed the
Raven audit, and the markup oracle matched 1,096 pipe-cut vectors. The rich
layout task passed 227 native tests and matched 1,024 stored rich layout rows
and 256 publication traces. The cache check passed 21 native cache tests and
replayed 15 directed and 50 random traces. The 95 workspace consumer tests and
165 workspace host tests passed, including the Rich caret check at 1x and 2x.
On the base, the connector gap and caret pixel tests failed, and the host
gutter-option test passed.
