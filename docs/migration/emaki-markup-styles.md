# Djot styles, tables and footnotes in the document view

Design for slice `emaki-markup-styles`, base commit `56306a37`. The Rust
reference is `6937479572a8e8fa83aecd514469fa73a44d409d`, read with `git show`.

The parser in `odin/markup` already recognizes superscript, subscript, insert,
highlight, table alignment and footnote blocks
([design](emaki-djot-constructs.md)). This slice shows them in the document
view. It does not change `odin/markup`, `odin/composer` or the Stream pane.

A working prototype of everything below exists as two patches in the run notes,
`production.patch` and `tests.patch`. This document is the contract. The
patches are one implementation of it.

## 1. Verified gap

### Current Odin code

| Fact | Where |
| --- | --- |
| No layout reads parsed Djot. `odin/markup` is imported only by `odin/markup_cache`, `odin/typeset` and tests | imports; also stated at `docs/migration/emaki-djot-constructs.md:439` |
| The Document pane always binds Markdown text, so Djot syntax appears as typed | `odin/workspace_host/document.odin:45` |
| The viewer accepts plain text, a rich store or a Stream, never Djot | `odin/document_host/native/viewer_refresh.odin:15` |
| The four flags exist and carry a fallback contract | `odin/markup/markup.odin:43` |
| `rich.Rich_Span` has a font size but no baseline position | `odin/rich/rich.odin:87` |
| Row glyphs share one baseline, computed from the largest shaped font | `odin/rich_layout/build.odin:1029` |
| A strike is placed from the row baseline only | `odin/rich_paint/plan.odin:385` |
| The published path shapes every logical line alone and forwards only `font_size` from spans. Color, weight, underline, strike and highlight arrive as decor marks | `odin/document_host/native/published.odin:744`, `rich_marks` in `odin/document_view/styles.odin` |

**The brief is outdated on one point.** The parser does not emit column
alignment. `odin/markup/emit.odin:528` says "Alignment is not stored: a row is
one paragraph without columns". The parser must not change, so the new package
recovers columns from `markup.source_text` and the block anchors. The wording
"parsed but not displayed" in `ODIN-PARITY.md:196` means only that delimiter
rows are accepted.

### Rust reference

`crates/emaki-markup/src/djot.rs` at the pinned commit:

* Superscript, subscript, insert and mark fall into the final `_ => {}`. Their
  text is kept without a style.
* A table row is one paragraph, cells joined by `"  |  "`, head cells bold.
  Alignment is discarded.
* `FootnoteReference(label)` becomes the text `[label]`. There is no footnote
  definition display and no jump.
* `emaki-markup` is a member of the root `Cargo.toml` and no Rust GUI crate
  depends on it.

So the visual styles are new behavior requested by the user, not parity. The
jump was requested only "if the Rust reference has it". It does not, so the jump
is left out and listed in section 11.

## 2. User journey

1. A host opens a Document pane with `Pane_Spec.doc_format = .Djot`, or starts
   the viewer with `Djot_Source{text = ...}`.
2. `H~2~O x^2^` shows a small lowered 2 and a small raised 2. The line keeps
   the height and baseline of an ordinary line. `{+ins+}` is underlined and
   `{=mark=}` has a yellow background.
3. Table columns line up and follow `:--`, `--:` and `:-:`. When the aligned
   table does not fit the pane, all its rows show as wrapped `a  |  b` text,
   which is what Rust shows.
4. `x[^n]` shows `x[n]`. The definition shows `[n] note` at its place in the
   document.
5. Dragging, Command-C, search and lasso act on the displayed text in source
   order. Column spacing is never copied: a row copies as `222  |  a`.
6. A reload keeps the pane format. A refused reload keeps the previous document.

Existing panes default to `.Markdown` and do not change.

## 3. Invariants

* **I1 Text.** The document text is a deterministic projection of the blocks in
  source order. Shifts and pads never change text, byte offsets or UTF-16
  offsets.
* **I2 Identity.** With empty `shifts` and `pads` and `lead == 0`, every
  `rich_layout` plan equals the plan built before this slice.
* **I3 Row.** A shift changes neither the row height nor the row baseline. A row
  made only of shifted text has the height and baseline of its strut size.
* **I4 One geometry.** Paint, hit test, caret, selection boxes and search boxes
  read the same stops. A pad moves the stops after its space, not the glyphs
  alone.
* **I5 Columns.** In an aligned table every cell of a column has the same column
  start and width. `before + width + after = column`.
* **I6 All or nothing.** A table is aligned in all rows or in none. If a row
  wraps, contains right-to-left text or the total width exceeds the pane, every
  row keeps its natural layout. Rows that I7 leaves unsplit are not part of the
  columns.
* **I7 No guess.** A row whose separators in the text do not match its source
  pipes keeps its text and is not split.
* **I8 Loan.** The Surface uses shifts and cells only while the Host still shows
  the source epoch they were made for.
* **I9 Warm path.** Selection and scrolling do not reshape any line.

## 4. Text projection

Constants: script size 0.65, raise 0.35, lower 0.15, all relative to the text
size. Default highlight `{1, 0.90, 0.45, 1}`.

| Input | Text and style |
| --- | --- |
| Between blocks | `"\n\n"`. One `"\n"` between list items and between rows of one table |
| Quote | `"> "` per depth on every line |
| List item | two spaces per depth, marker, space, text |
| Heading | bold, theme heading color, size unchanged, no `#` |
| Code | text without its final line feed |
| Rule | `────────` |
| Image | alt text, else target |
| Definition | `"[label] "` then the text |
| Table row | parser text, cells separated by `"  \|  "` |
| Superscript and subscript | size × 0.65, rise +0.35 or −0.15 of the size. Both together scale once and add the rises |
| Insert, highlight, strike, bold, italic | rich span fields |
| Inline code, links | no new styling |

Column recovery:

* A block is a row when it is a Paragraph or Quote without a footnote, its
  source (after quote markers) starts and ends with `|`, and its first run
  starts after that pipe. Literal prose fails the last test.
* Source cells end at a `|` outside a backslash escape and outside a code span.
* The parser emits no separator for leading blank cells. Count them as
  `skipped`. They shift the row to its first used column.
* Separators inside a code run do not split a cell.
* The next source line is the delimiter if each cell matches `:?-+:?` and the
  cell count equals the row's. Alignments apply to the rows that follow it and
  to the head row. A row joins the table when it is on the expected next source
  line with the same quote depth. A delimiter at another depth is not one. The pane
width available to columns excludes the text before the first cell.

## 5. Packages and public API

Dependency direction: `document_host/native → markup_view → {markup, rich,
document_view}`. `markup`, `document_view`, `document_host` and `rich_layout`
must not import `markup_view`. `markup_view` must not import `rich_layout`,
`document_host` or Gekko.

### `odin/markup_view` (new, headless)

```odin
SCRIPT_SCALE :: f32(0.65); RAISE :: f32(0.35); LOWER :: f32(0.15)
HIGHLIGHT :: rich.Rgba{1, 0.90, 0.45, 1}
SEPARATOR :: "  |  "; RULE :: "────────"; MAX_TEXT :: 64 * 1024 * 1024; UNIT :: 64

Error :: enum u8 {None, Invalid, In_Use, Limit, Out_Of_Memory}
Style :: struct {size: f32 /* 0 is 16 */, text, heading, highlight: Maybe(rich.Rgba)}
Shift :: struct {from, to: uint, strut, rise: f32}
Align :: enum u8 {Left, Center, Right}
Cell  :: struct {from, to: uint}
Row   :: struct {line, from: uint, table: int, cells, aligns: [2]int, skipped: int}
Table :: struct {rows: [2]int, columns: int}
View  :: struct {buf, store, shifts, rows, cells, aligns, tables, style, allocator, ready}
Pad   :: struct {at: uint, width: f32}
Row_Fit :: struct {lead: f32, pads: [2]int}

init        :: proc(out: ^View, source: string, style: Style, allocator: runtime.Allocator) -> Error
destroy     :: proc(v: ^View)                      // safe on zero and twice
text        :: proc(v: ^View) -> string
source      :: proc(v: ^View) -> dv.Source         // nil when not ready
rich_source :: proc(v: ^View) -> dv.Rich_Source    // v must be ready
shifts_in   :: proc(v: ^View, from, to: uint) -> []Shift
units       :: proc(points: f32) -> i64            // rounds up to 1/64 pt
cell_pads   :: proc(align: Align, column, width: i64) -> (before, after: i64)
fit_table   :: proc(v: ^View, table: int, widths: []f32, gap, pane: f32,
                    columns: []i64, fits: []Row_Fit, pads: ^[dynamic]Pad) -> (ok: bool)
```

### `odin/rich_layout`

```odin
Baseline_Shift :: struct {bytes: R, strut, rise: f32}
Row_Pad        :: struct {at: uint, width: f32}
// Content gains: shifts: []Baseline_Shift, pads: []Row_Pad, lead: f32
// Piece gains:   rise: f32
```

* Shifts ascend, are disjoint, nonempty and on scalar boundaries.
  `1 ≤ strut ≤ 400`, `abs(rise) ≤ strut`. A pad names an ASCII space, ascends
  and has a finite nonnegative width. Anything else is `.Invalid_Data`.
* Row height is at least `strut × line_height / font size`. When every glyph of
  a row is smaller than the strut, ascent and descent are scaled up to the strut
  before the baseline is computed.
* Pads and `lead` apply after shaping, only to a single visual row without
  right-to-left text and without justification. Otherwise they are ignored. The
  shape and wrap caches never see them.

### `odin/rich_paint`

The strike moves with `Piece.rise`, and pieces with different rises never join
into one strike. The underline stays at the row baseline.

### `odin/document_host/native`

```odin
Djot_Source :: struct {text: string, style: mv.Style}
bind_djot :: proc(h: ^host.Host, view: ^mv.View, src: Djot_Source, allocator: runtime.Allocator) -> host.Error
surface_set_markup :: proc(s: ^Surface, view: ^mv.View) -> Error   // nil ends the loan
// Typed_Source gains Djot_Source.
// stage_host gains a last parameter view: ^mv.View = nil. Djot needs it.
```

### `odin/workspace_host`

```odin
Doc_Format :: enum u8 {Markdown, Djot}
// Pane_Spec gains doc_format: Doc_Format
DOC_STYLE :: mv.Style{text = DOC_TEXT, heading = DOC_HEADING}
```

## 6. Ownership and failure

* `View` owns its text, store and tables. `init` copies its input, so the caller
  may free it at once. On any error `out` stays zero.
* The Host copies text and store when it binds. The Surface borrows the `View`.
  Release order is always Surface, Host, View. The View must keep its address.
* `surface_set_markup` refuses with `.Bad_Input` unless the Host text equals the
  View text. It retires cached plans and records the source epoch. A later bind
  changes the epoch, so an old loan is ignored without a callback.
* In `align_tables` the cache key is invalid from before a row is rebuilt until
  its pads or column boxes are stored. A failure never leaves a key that describes another plan.
* If memory runs out while pads are collected, `fit_table` returns false and the
  surface uses the measured widths to try wrapped columns before falling back to natural rows.
* A plan with pads is not reused once its loan has ended.
* Reload stages a complete new Host, Surface and View. Until commit the live
  ones are only read. Invalid UTF-8 returns `.Invalid_Source`, allocation
  failure `.Out_Of_Memory`, and the shown document stays.

| `mv.Error` | `host.Error` |
| --- | --- |
| `Invalid`, `In_Use` | `Invalid_Data` |
| `Limit` | `Overflow` |
| `Out_Of_Memory` | `Out_Of_Memory` |

## 7. Files

New: `odin/markup_view/{markup_view,table}.odin`,
`odin/markup_view/proofs/MarkupView.lean`, `odin/rich_layout/shift.odin`,
`odin/document_host/native/djot.odin`, and the tests in section 9.

Changed: `odin/rich_layout/{build,plan_types,types}.odin`,
`odin/rich_paint/plan.odin`,
`odin/document_host/native/{layout,published,surface,viewer,viewer_refresh}.odin`,
`odin/workspace_host/{document,pane,reload,workspace}.odin`, `mise.toml`,
`ODIN-PARITY.md`, `ODIN-PACKAGES.md`.

## 8. Lean and Quint

Lean (`MarkupView.lean`) must establish:

* `pads_fill`, `left_starts_at_column`, `right_ends_at_column`,
  `center_is_even`: invariant I5 for `cell_pads`.
* `raised_fits`, `lowered_fits`, `shipped_faces_fit`: with line height 1.25,
  raised and lowered text stays inside the row for the metrics of Helvetica with
  and without the Hiragino fallback.

The proof covers those integer metrics only. The system font has a larger
descent and can exceed the box slightly when lowered. The document view uses
Helvetica. The Lean definitions mirror the Odin code by hand; the exhaustive
small-domain test connects the two.

No Quint model. The slice adds no asynchronous state. The epoch check is one
comparison and the reload states are unchanged.

## 9. Acceptance tests

Expectations come from the Djot source or from font metrics, not from output.
Helvetica at 16 pt has ascent .770 and descent .230 em. In a 20 pt row the
baseline is `(20 − 16)/2 + 12.32 = 14.32`. Advances: digit .556, H .722,
O .778, space .278, x .5 em. Digits are about .71 em tall.

**`tests/markup_styles/styles_test.odin`**, package `markup_styles_test`

| Test | Checks |
| --- | --- |
| `projection_keeps_source_order` | text of headings, lists, footnotes, Japanese; input freed after `init`; double destroy |
| `styles_have_exact_ranges` | `日^本^ a~b~ {+c+} {=d=}`: shifts at bytes 3–6 and 8–9, spans at 10–11 and 12–13 |
| `columns_come_from_the_source` | quote, leading and middle blank cells, separator in code, `\|`, ambiguous row not split |
| `pads_fill_every_small_column` | I5 for every width ≤ column ≤ 70 |
| `table_fit_is_exact_and_bounded` | 20 + 5 + 7 fits in 32, not in 31.9 |
| `every_failed_allocation_leaves_nothing` | fails each allocation in turn |
| `bad_input_is_refused` | invalid UTF-8, size, nil, reuse |

**`odin/rich_layout/shift_test.odin`**: `shift_moves_glyphs_and_keeps_the_row`
(5.6 pt up, same row, also after 日), `shift_only_row_keeps_its_strut` (20 and
14.32), `pad_moves_only_later_stops` (ignored for wrapped and Hebrew rows),
`shift_and_pad_input_is_validated`, `shift_splits_an_unstyled_piece`. Each successful build is compared with and
without the shape cache.

**`odin/document_host/native/djot_test.odin`**, offscreen Metal

| Test | Checks |
| --- | --- |
| `djot_scripts_and_marks_paint` | 1x and 2x. Subscript ink 9.3–16.7, superscript 1.3–8.7, each ±1 pt. Unbroken underline at y 15.8, unbroken strike through the raised 2 near y 5.9, highlight color ±1 step |
| `djot_columns_line_up` | 1x and 2x. The right-aligned column ends at the same x in all three rows, with 日本 in column one |
| `djot_queries_follow_glyphs` | hit test, bounds at 53.94, copy `222  \|  a`, search `[n]` twice, lasso text, no reshaping after selection |
| `djot_loan_ends_with_its_source` | the same text rebound as plain text has no pads; a foreign View is refused |
| `narrow_djot_table_wraps_in_columns` | columns wrap at width 130, full widths return at 300 |
| `djot_quoted_table_counts_its_marker` | a quoted table needs its marker width too |

**`tests/document_viewer/djot_test.odin`**: `djot_viewer_starts_and_replaces`
starts the hidden viewer with Djot, refuses invalid bytes, replaces with Djot,
then with plain text, and reads each through Select All and Copy.

**`odin/workspace_host/consumer/djot_document_test.odin`**: `djot_pane_at_1x`
and `djot_pane_at_2x` check heading and highlight pixels in the pane, a reload
that stays Djot, and an unchanged frame after a refused reload.

Pixel notes:

* The viewer Surface paints a 2 pt caret bar at the left of every line today.
  Never measure ink in `x < 2` or in the first 2 pt of a row moved by `lead`.
* `surface_bounds16` truncates to whole points. Allow 1 pt when comparing.
* Workspace captures are BGRA. The native test images are RGBA.
* Native, viewer and pane tests need `-define:ODIN_TEST_INLINE=true`.

**Mutation controls** in `tests/markup_styles/check.py`. Each anchor must occur
exactly once, and the mutant must compile, run the named test and fail it.

| Name | Change | Test that must fail |
| --- | --- | --- |
| `raise-sign` | superscript lowered | `styles_have_exact_ranges` |
| `footnote-label` | label replaced | `projection_keeps_source_order` |
| `code-separator` | code runs may split cells | `columns_come_from_the_source` |
| `right-as-left` | right column not padded | `pads_fill_every_small_column` |
| `glyph-rise` | glyphs stay on the baseline | `djot_scripts_and_marks_paint` |
| `strike-rise` | strike ignores the rise | `djot_scripts_and_marks_paint` |
| `pad-stops` | pads do not move stops | `djot_columns_line_up` |
| `stale-loan` | epoch not compared | `djot_loan_ends_with_its_source` |
| `pane-format` | pane format not copied | `djot_pane_at_1x` |
| `reload-format` | reload binds Markdown | `djot_pane_at_1x` |

## 10. Mise task

Add this task after `verify:djot-constructs`, and append
`"verify:markup-styles"` to `depends` of `[tasks.test]` (`mise.toml:257`).

```toml
[tasks."verify:markup-styles"]
description = "Verify Djot styles, table columns and footnotes in the document view with a proof, pixels at 1x and 2x and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" odin/markup_view --collection emaki=odin --require odin/markup --require odin/document_view --forbid vendor/gekko --forbid odin/rich_layout --forbid odin/document_host --forbid-tests-under odin
for package in markup document_view document_host rich_layout; do
  python3 -B "$deps" "odin/$package" --collection emaki=odin --forbid odin/markup_view
done
.raven/raven lean prove odin/markup_view/proofs/MarkupView.lean
python3 -B tests/markup_styles/check.py "$RAVEN_RUN_DIR/markup-styles"
'''
```

`check.py` runs the 21 named tests in `-o:none` and `-o:speed` with bad-memory
failure and the ten mutation controls, at most four builds at a time. It took
145 seconds here, mostly for the speed builds.

## 11. Left open

* **Jump between footnote reference and definition.** Rust has none. It would
  need link targets in the parser output and a click route in the Host.
* Panes below the minimum usable column widths keep the natural paragraph layout. Wrapped column behavior is described in [Pipe tables](emaki-pipe-tables.md).
* Alignment of tables with right-to-left text, and of rows whose cell text
  contains an escaped separator such as `a  \|  b`.
* The underline of inserted subscript or superscript stays at the row baseline.
* Images, typeset blocks and PDF embeds are shown as text in Djot panes.
* Styling of links and inline code, larger headings, hanging indents.
* A `.dj` file is not detected by name. The host selects the format.
* Existing: the caret bar on every line of the viewer Surface, and a cold
  prepare that scans all spans for each line.

## 12. Implementation instructions

`git apply --check` accepts both prototype patches on `56306a37`. Apply them or
write the same behavior by hand, in this order.

1. Create `odin/markup_view` with the API in section 5 and the projection in
   section 4. Parse with `markup.parse`, build the text and spans, call
   `rich.store_restore`, and publish `out^` only as the last step. Free
   everything on every error.
2. In `table.odin` add row detection, `raw_cell`, `delimiter_align`,
   `cell_pads` and `fit_table`. `fit_table` measures nothing: it takes widths in
   cell order. Convert to 1/64 pt units before any comparison. When a row's
   first cell starts the line, put its leading space in `lead`, because no
   space character precedes it.
3. Add `MarkupView.lean` and prove it with `.raven/raven lean prove`.
4. Add `tests/markup_styles/styles_test.odin`. Run it before going on.
5. In `rich_layout` add the types, `shift.odin` and the validation call. In
   `layout_text` raise the row height to the strut. In `layout_row` scale ascent
   and descent, add `lead` to `origin_x`, and add pad widths to
   `xmap.stops` after the map is built. In `emit_pieces` subtract the rise from
   glyph and piece y and store `Piece.rise`. Add `shift_test.odin`.
6. In `rich_paint/plan.odin` add `rise` to `Strip`, to its join condition and to
   the strike y.
7. Add `native/djot.odin`. Extend `Shape_Key` with `shifts`, `lead`, `pads`,
   `widths`, `gap` and `plain`, and free the arrays in `plans_clear`. Give
   `shape_matches` and `shape_store` a defaulted `shifts` parameter, since
   existing tests call them. `shape_store` clears `lead`, `pads` and `widths`.
8. In `surface_prepare_published` pass line-local shifts in `Content`, refuse
   reuse of a padded plan without a loan, and call `align_tables` right after
   the line loop, before anything reads row geometry. It measures only unpadded
   plans and rebuilds only rows whose pads changed.
9. In `viewer.odin` and `viewer_refresh.odin` add the View to `Bundle`, pass it
   to `bind_update` and `stage_host`, call `surface_set_markup` after each
   `surface_init`, and destroy it after the Host in `viewer_release`,
   `replace_discard` and the retired bundle.
10. In `workspace_host` add `Doc_Format` and `Pane_Spec.doc_format`. **Copy it in
    the field-by-field loop of `init` (`workspace.odin`, next to
    `dst.vim = src.vim`).** The first prototype missed this line, compiled, and
    showed raw Djot. Bind through `bind_djot` in `document_init`, convert plain
    updates to `Djot_Source` in `document_replace`, skip the Markdown embed
    conversion for Djot, and use a plain foreground callback so that visible
    `# ` text is not colored as a heading.
11. Add the native, viewer and pane tests and `tests/markup_styles/check.py`.
12. Add the mise task and the dependency in `[tasks.test]`. Remove no task.
13. Update `ODIN-PARITY.md:196`: Djot styles, aligned columns and definitions are
    shown by the document view through `odin/markup_view`, awaiting independent
    review. Keep the row unchecked. Add `markup_view` and its dependency
    direction to `ODIN-PACKAGES.md`.
14. Run `verify:markup`, `verify:document-view`, `test:document`,
    `test:rich-layout`, `verify:packages`, `verify:markup-styles`, then
    `mise run test`. Report every task that did not run or failed.

Do not edit `odin/markup`, `odin/composer`, the Stream pane or `vendor`.

## 13. Evidence and limits of this design

The prototype was built and run in a scratch copy, not in the checkout.

| Check on the prototype | Result |
| --- | --- |
| `odin/rich_layout`, all tests in four parts | 134 passed |
| `odin/rich_paint` | 101 passed |
| `odin/document_host/native`, `-o:none` and `-o:speed` | 31 passed in each |
| `odin/workspace_host` | 86 passed |
| `odin/workspace_host/consumer` | 55 passed |
| `tests/document_viewer` | 8 passed |
| `check.py`: 19 tests in two modes, ten mutation controls | all passed, all mutants rejected |
| Dependency rules in section 10 | passed |
| `MarkupView.lean` with the pinned Lean | accepted |

`odin/document_view` (76) and `tests/document_host_contracts` (8) passed on an
earlier prototype state. Their sources have not changed since.

Not run: any mise task, including the new one, because the checkout holds no
production change. The gate tasks and `mise run test` remain for the
implementation. No visible window was inspected. Pixel evidence is offscreen
and from this Mac only.
