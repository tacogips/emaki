# Whole words in narrow tables (`emaki-table-words`)

Base `8b1ff1a0`. `N` is the notes folder `notes/emaki-table-words`. Ready material there:
`N/lean/markupview_append.lean` (compiles without errors), `N/draft/sharing.odin` and `N/draft/line_break.odin`
(both checked with `-vet` and tried on the examples below in a private copy).

## 1. The gap

Seen in `N/shots/S6-tableZoom.png`: a preview pane about 289 pt wide shows `synchronou` / `s` and `Geostation` / `ary`,
while the two number columns have free room.

| Place | Today |
| ----- | ----- |
| `odin/markup_view/columns.odin:9` `share_units` | caps the widest columns. It knows natural widths only, so the three columns get 84.5 pt each although `Geostationary` needs 99.6 |
| `odin/markup_view/columns.odin:46` `share_columns` | the only minimum is `MIN_COLUMN` (24 pt) |
| `odin/document_host/native/djot.odin:96` `measure_cells` | records the cell width, not the longest word |
| `odin/document_host/native/grid.odin:13` `grid_columns` | the only production caller of `share_columns` |
| `odin/rich_layout/native.odin:1118` `native_suggest_breaks` | Core Text cuts a word that does not fit after the last character that fits. The rest can be one letter |
| `odin/rich_layout/rows.odin:19` `wrap_breaks` | text with mixed sizes (superscripts) breaks only after white space, otherwise inside the word |

Djot and Markdown tables both reach `align_tables` (`djot.odin:121`), so one repair serves both.
The two-pass layout, padding of tables that fit, and the fallback to natural rows stay.

## 2. User journey

1. Open a note with the orbit table in Split and make the window 652 pt wide. All words stay whole. `Low Earth orbit`,
   `Sun-synchronous` and the two headers wrap at their spaces or hyphen.
2. Make the pane narrower. Columns shrink, none grows. Below about 248 pt the longest word, and only that, is broken,
   with at least three characters on each line: `Geostation` / `ary`.
3. Much narrower (a column below 24 pt) the table becomes ordinary rows, at the same width as today.
4. Widen again: the same steps in reverse.

## 3. Rule and invariants

Units are 1/64 pt. For column `i`, `n_i` is the natural width and `w_i` the longest piece without a break.
`m_i = min(n_i, max(w_i, MIN_COLUMN))`. `A` is the pane without indent and gaps.

- If `sum m <= A`: width `max(m_i, min(n_i, c))` with the largest `c` for which the sum fits.
- Otherwise: width `min(m_i, c)`. The long words are capped first, a column with short words keeps them whole.
- Units left over go one each to the first columns that still grow at `c`.

| | Invariant | Evidence |
|-|-----------|----------|
| T1 | The sum never exceeds `A`. It equals `A` when the natural widths do not fit | Lean `give_fills`, `band_fits` |
| T2 | No column is below `m_i` when `sum m <= A`, and none above `n_i` | Lean `give_bounds` |
| T3 | The result does not depend on how the cap is searched, and the cap not on the column order | Lean `cap_unique`, `fill_perm`. Only the left-over units (1/64 pt) follow the column order |
| T4 | A wider pane makes no column narrower, also where the minimums start to fit | Lean `give_extra_mono`, `give_cap_mono`, `band_mono` |
| T5 | Without `w` the result is that of today. A table is refused at exactly the widths of today (`sum min(n_i, MIN_COLUMN) > A`) | Lean `give_without_least`. The refusal by exhaustive test |
| T6 | A break inside a word leaves three or more characters on each side when three fit in the line and the word is long enough for its number of lines | Lean `pull_tail`, `pull_back`, `pull_spaced`, and tests |
| T7 | A measured piece is never narrower than what Core Text keeps together | a comparison with Core Text in the tests |
| T8 | At most 63 rounds over the columns, no allocation. Measuring is one pass over the caret stops of a row. It is repeated when the content, the style or the view of the row changes, not when only the width changes | by construction for the rounds, test 14 for the measuring |

A "character" is a caret stop, so a letter with an accent counts once. The broken-word check recognizes combining accents after the base letter.

### Where a line may start

`typography.line_may_start` (draft): after a breaking space; after `-`, `/`, U+2010 or U+2013 that follows a letter or digit and
precedes a letter; between Japanese or Chinese characters, or between them and Latin letters or digits, except before
`、。，．」』）】〉》〕！？・ー々` and small kana and after `「『（【〈《〔`. Everything else holds together. This is deliberately a subset
of the Core Text rule: a missing place makes a minimum wider, an extra one would break a word. Compared with Core Text on this machine for
24,389 triples of 29 characters: no extra place. Places it leaves out include Hangul syllables, Thai, and `!`, `?` and `—`.

Core Text still chooses the breaks of ordinary cells. So Japanese cells keep its rules for the start and end of a line.

## 4. Packages and API

Directions stay: `document_host/native` uses `markup_view`, `rich_layout` and `typography`; `rich_layout` uses `typography` and `text_cache`.
`markup_view` still receives numbers only. No new foreign binding.

```odin
// markup_view: the old calls compile unchanged and give the old results
share_units   :: proc(natural: []i64, available: i64, out: []i64, least: []i64 = nil) -> bool
share_columns :: proc(natural: []i64, available: i64, out: []i64, least: []i64 = nil) -> bool

// typography/line_break.odin (new)
line_may_start :: proc(text: string, at: uint) -> bool
inside_word    :: proc(text: string, at: uint) -> bool
breaking_space :: proc(r: rune) -> bool

// text_cache: Layout_Key gains a last field
cell: bool // broken by the rules of a table cell

// rich_layout/rows.odin: a non-empty text turns on the rules of a table cell
wrap_breaks :: proc(stops: []Stop, break_after: []uint, width: f32, a: A, text := "") -> ([]uint, Error)
```

`share_units` refuses a `least` of another length or with a negative entry. A `least` above the natural width counts as the natural width.
The private `native_suggest_breaks` gains `text: string, stops: []Stop`, with an empty text for ordinary paragraphs.
Only wrapping table cells use the new rules, so paragraphs, editors and recorded layouts do not change.

## 5. Ownership and failure

| Value | Owner | End | On failure |
| ----- | ----- | --- | ---------- |
| `Shape_Key.words: [dynamic]f32` | the line key, like `widths` | cleared in `shape_store` when the inputs of the line changed, and at the start of `measure_cells`; freed in `plans_clear` | `measure_cells` returns false, `measured` stays false, the publication fails as today |
| `least: []i64` | `context.temp_allocator`, like `shared` | the prepare call | `align_tables` returns false |
| `text`, `stops` of a break call | the caller | the call | borrowed only |
| `breaks` | `w.breaks`, or the local array of `wrap_breaks` | as today | moved in place, no allocation |

No threads, callbacks or foreign handles are added. No named result is assigned or freed in a `defer`.

## 6. Proof and model

Lean first. Put `N/lean/markupview_append.lean` before `end MarkupView` in `odin/markup_view/proofs/MarkupView.lean`, keep the old theorems, and run
`bin/raven lean prove odin/markup_view/proofs/MarkupView.lean`.

As with the existing part, the definitions are mirrored and tests bind them to Odin: `band` is `column_band`, `clamp` the width under a cap, `give` the last loop, `pull` is `pull_tail`.
Not proved: the 64-bit arithmetic (guarded in `capped_sum`), the binary search itself, measured widths and Core Text.

No Quint model. Nothing here keeps state between events.

## 7. Files

Change: `odin/markup_view/columns.odin`, `design.md`, `proofs/MarkupView.lean`; `odin/text_cache/keys.odin`, `cache_test.odin`;
`odin/rich_layout/rows.odin`, `native.odin`, `build.odin`; `odin/document_host/native/grid.odin`, `djot.odin`, `published.odin`, `layout.odin`, `surface.odin`;
`tests/pipe_tables/check.py` (one anchor); `tests/check_modes/controls_rule.py` (one entry); `mise.toml`; `ODIN-PACKAGES.md` (one sentence).

Add: `odin/typography/line_break.odin`, `odin/typography/line_break_test.odin`, `odin/markup_view/columns_test.odin`, `odin/rich_layout/cell_words_test.odin`,
`odin/document_host/native/table_words_test.odin`, `tests/table_words/check.py`, `N/handover-bukko.md`.

## 8. Instructions

Run the type check of the brief after every edit.

1. **Proof.** Section 6.
2. **Tests first.** Write the tests of section 9. Run `narrow_split_keeps_words` and `narrow_djot_table_keeps_words` on the base code and keep the log of their failure. The others need the new API.
3. **Sharing.** Replace `share_units`, `capped_sum` and `share_columns` in `columns.odin` by `N/draft/sharing.odin`. Keep `MIN_COLUMN` and `measure_columns`.
   In `tests/pipe_tables/check.py` change the control `columns-grow` to old `out[i] = max(from, min(to, lo))`, new `out[i] = max(from, min(to, lo + 1))`. Do not change `tests/pipe_tables/columns_test.odin`.
4. **Line starts.** Add `N/draft/line_break.odin` to `odin/typography`.
5. **Measuring** (`djot.odin`, `published.odin`, `layout.odin`, `surface.odin`).
   - Add `words: [dynamic]f32` after `widths` in `Shape_Key`; free it in `plans_clear`, clear it at the start of `measure_cells`.
   - Keep the measurement when only the width changes. Today a new width sets `valid = false` on every key (`published.odin:718`), each line is built again, and `shape_store` drops the measurement (`published.odin:377`), so every row is measured again at every step.
     - Move the five comparisons of `shape_matches` into a private `shape_inputs_equal` with the same parameters; `shape_matches` is then `k.valid && shape_inputs_equal(...)`.
     - `shape_store` computes `same := shape_inputs_equal(...)` before it clears anything. Put the reset under `if !same {`: `measured = false`, clear `widths` and `words`. The other lines stay. If `valid` comes out false, set `measured = false` too.
       `valid` may not take part in `same`: it is false after every change of width.
     - `surface_set_markup` sets `measured = false` beside `valid = false` for every key, because another view can have other cells in the same text.
     - `align_tables` measures when `!key.measured || len(key.blocks) > 0`. The x positions of a row with a paragraph block can depend on the width through its alignment. `markup_view` makes no blocks, so ordinary tables are not affected.
     The kept values do not depend on the width: a row that wraps is measured on an unwrapped plan, and without a block a left-to-right row starts at the left edge. A row with right-to-left runs is not `plain` at any width.
     The plan itself is still built again at a new width, as today.
   - Add `rows_measured: u64` after `lines_reused` in `Surface` and count it up where `align_tables` sets `key.measured = true`. It is a work counter for test 14 and stays out of the public `Surface_Stats`.
   - In `measure_cells` append one entry to `words` for each entry of `widths`. Compute it with a new private `longest_piece(positions: []rl.Position, text: string, from, to: uint, cursor: ^int)` in `grid.odin`. It returns both cell edges and the longest width from the same pass.
     It walks the non-secondary positions with an offset in `from ..= to`. A piece starts at the first position. `end` is the x of the last position whose preceding character is not a breaking space.
     At a position after `from` where `line_may_start(text, offset)` holds, take the maximum with `end - start` and start a new piece; do the same at `to`.
     `cursor` continues from cell to cell, so a row is walked once. Left-to-right rows are sorted by offset; other rows get `plain = false` and never use the value. An empty cell gives 0. `text` is `view.text`, and offsets are relative to the line.
   - `align_tables` collects `words` beside `widths` and allocates `least` beside `shared`, checking both errors. `grid_columns` gets `words: []f32` and `least: []i64`.
   - In `grid_columns`, after the natural widths: call `mv.measure_columns(m, table, words, gap, pane - indent, least)`, add 1 unit to every entry (it covers the difference between `f32` pens and Core Text), and call `mv.share_columns(natural, available, shared, least)`.
6. **Breaks in cells.**
   - `text_cache.Layout_Key` gets `cell: bool`. `layout_key_equal` compares it. `layout_digest` mixes one more value only when it is true, so present digests stay. Add a key with `cell = true` to the list at `cache_test.odin:288`.
   - In `layout_text` (`build.odin:660`): `cell := b.in_column && b.wrap`, set it in the key, and pass `expanded.text if cell else ""` to `wrap_breaks` and `native_suggest_breaks`, and `w.stops[:]` to the latter.
   - Add to `rows.odin` a private `pull_tail :: proc(text: string, stops: []Stop, breaks: []uint, width: f32) -> (settled: uint, moved: bool)`. The last entry of `breaks` lies inside a word.
     `settled` is the byte offset of the end of the word once its rest has been judged, and 0 as long as the rest is long enough.
     1. Count stops from that break to the end of the word, at most three. The word ends at the first stop where `line_may_start` holds or a breaking space follows, or at the last stop. Three or more: `if tail >= 3 {return 0, false}`. Nothing moves and the word is not settled, since a later break of the same word can still leave a short rest.
     2. Dry run, in stop indexes: `limit` = end of the word. From the last break `j` backwards: if `index(j) + 3 <= limit`, the run succeeds. Otherwise, if `j` is entry 0 or not inside a word, it fails.
        Otherwise `want = limit - 3`; it fails if `want < 0` or `stops[limit].x - stops[want].x > width`; else `limit = want` and go on with `j - 1`.
     3. On success write the new offsets of the same walk. On failure leave all breaks as they are. Return the end of the word in both cases.
   - `native_suggest_breaks`: with a text, after appending a break that is before the end of the segment, at or after `settled`, and inside a word, call `pull_tail`. Set `settled = max(settled, result)` and, if it moved, continue from `byte_to_unit` of the new last break.
     `settled` is a local, 0 at the start. The loop always ends: without a move the start advances by at least one stop, and a move settles its word, so each word is moved at most once.
     Example, 9 letters at a width of four and a half: the break at 4 leaves five letters, so nothing is settled. The break at 8 leaves one; the walk gives 6 and 3, and the lines are 3, 3, 3.
   - `wrap_breaks`: with a text, a stop after the line start where `line_may_start` holds is also a possible break (`last_break = index`, set before the width test of that index). When a line has no possible break and the cut is inside a word, apply `pull_tail` with the same `settled` rule and continue from the index of the new last break.
     With an empty text both procedures take exactly the present path.
7. **Runner and task.** `tests/table_words/check.py` follows `tests/hand6/check.py`: it loads the runner of `tests/hand4/check.py` and sets its own `SUITES` and `CONTROLS`. Register it in `CONTROL_FILES` of `tests/check_modes/controls_rule.py` as `verify:table-words`. Add the task of section 10.
8. **Picture.** Render `narrow_split_keeps_words` at 289 by 200 pt, scale 2, through `render_surface`, write the pixels to `$TMPDIR` with a temporary line, convert them to `N/shots/after-289.png`, look at the picture and remove the line. Compare it with `S6-tableZoom.png` and say in the report what it shows.
9. **Notes.** Update `odin/markup_view/design.md` and the "Pipe tables" section of `ODIN-PACKAGES.md`. Write `N/handover-bukko.md`: Bukko does nothing except take the new Emaki commit; tables in narrow panes get other column widths, so pictures of wrapped tables may differ.
10. **Checks.** `verify:table-words` once with `ODIN_CHECK_CONTROLS=1`, then `verify:pipe-tables`, `verify:markup-styles`, `verify:text-cache`, `verify:check-modes`, and `check.py --base 8b1ff1a0` of the safety skill. The gate runs the rest.

## 9. Acceptance tests

Widths come from Core Text typographic bounds of Helvetica 16 pt, measured by a separate Swift program, rounded up to units: `Orbit` column 7969 (`Sun-synchronous`), longest piece `Geostationary` 6375;
`Altitude (km)` 6258 and `Altitude` 3811; `Period (min)` 5974 and `1,436.1` 3417; four spaces 1138. With the extra unit the minimums are 6376, 3812, 3418, in sum 13606.

`odin/markup_view/columns_test.odin` (package `markup_view`)
1. `report_table_shares_by_need`, natural `{7969, 6258, 5974}`, least as above. 16220 (pane 289) gives `{6376, 4922, 4922}`: 6376 + 2c = 16220. 13660 (pane 249) gives `{6376, 3812, 3472}`. 13606 gives the minimums. 13605 gives `{6375, 3812, 3418}`. 13596 (pane 248) gives `{6366, 3812, 3418}`.
2. `one_long_word_breaks_alone`: natural and least `{40000, 3000, 3000}` at 10000 give `{4000, 3000, 3000}`.
3. `small_tables_follow_the_rule`: all tables of 1 to 3 columns with naturals 0 to 5, least 0 to 4 and every width up to the sum plus 1, through `share_units`. Compare with a direct fill written in the test (give every column its minimum, then raise the lowest column that may still grow by one unit, first column first; when the minimums do not fit, the same from zero up to the minimums).
   Also check T1, T2 and T4 from width to width, and T5 with an empty `least`.
4. `refused_at_the_same_width`: `share_columns` with naturals from `{0, 500, 1535, 1536, 1537, 4000}`, least from `{0, 800, 3000}`, up to 3 columns, at `sum min(n, 1536)` (accepted) and one unit less (refused).
5. `many_columns`: 256 columns, natural 6400 and least 2000. At 256 * 2000 all are 2000, at one unit more the first is 2001, at 256 * 1536 all are 1536, one less is refused. Bad lengths and negative values are refused.

`odin/typography/line_break_test.odin` (package `typography`)
6. `places_in_mixed_text`, `|` marks every place: `Sun-|synchronous`, `foo/|bar`, `35,786`, `1-2`, `-x`, `(km)`, `https://a.bc/|de`, `a |b`, `日|本。|語、|の|「長」|い`, `ラー|メ|ン`, `キャッ|チ`, `人々|の`, `日|本|abc|語|12|章`, `高|度|（km）`, `한국어`; a no-break space between `a` and `b` gives none.
   `inside_word` holds in `ab`, `3a` and `12`, and not in `a-b`, `日本`, `ไท`, or at either end.

`odin/rich_layout/cell_words_test.odin` (package `rich_layout`)
7. `core_text_agrees`: for all pairs of `a 5 - / . , 日 あ ッ ー 。 「 」 （ %` after the prefixes `a xa` and `a x日`, build the unwrapped line, then wrap it at the middle of the character after the pair. Where `line_may_start` holds, the first line ends exactly there.
   The space before `x` is an earlier place to break, so Core Text stops at the pair only if it allows a break there.
8. `a_broken_word_keeps_three`: one wrapping box with `Geostationary`, at a width between `Geostationar` and the whole word: lines `Geostation`, `ary`. Again with `Geostationary orbit`: no line is wider than the box. With 9 letters `m` at a width of four and a half: lines of 3, 3, 3; with 10: 4, 3, 3; with 13: 4, 3, 3, 3. In these the first break leaves a long rest and only the last one a short rest. The same three texts through `wrap_breaks` (a size span on the last character that keeps its size) give the same lines. With 5 letters `m` at the same width: 4 and 1, since no better division exists.
   The same text as an ordinary paragraph of that width keeps `Geostationar`, `y`, in the same workspace, before and after the cell.
9. `mixed_sizes_break_at_the_hyphen`: `Sun-synchronous2` with a size span on the last character, at the width of its longest piece: the second line starts with `s`. `日本語。日本` with a size span: no line starts with `。`.
10. `japanese_cell_keeps_line_rules`: `軌道は「楕円」です。周期はラーメンとFalcon9で、人々の` at every width from 48 to 200 pt (three characters): no line starts with a closer, a middle character or small kana, none ends with an opener, `Falcon` is whole where it fits, and every byte is in exactly one row.

`odin/document_host/native/table_words_test.odin` (package `document_host_native`)
11. `narrow_split_keeps_words`: the report table (header, `Low Earth orbit | 400 | 92.6`, `Sun-synchronous | 800 | 100.9`, `Geostationary | 35,786 | 1,436.1`) through `mk.pipe_table_read` and `mv.init_pipe_table`, 289 pt wide. First column lines: `Orbit`; `Low Earth `, `orbit`; `Sun-`, `synchronous`; `Geostationary`. Headers: `Altitude `, `(km)` and `Period `, `(min)`. The stored columns are 99.6, 76.9 and 76.9 pt within 0.1. The numbers end at the right edge of their column.
12. `narrow_djot_table_keeps_words`: the same table through `djot_open`, with the same lines and the same sharing rule as in 11. The run established that Djot's existing visible separators take 21.94 pt each, compared with Markdown's 17.78 pt. At 289 pt Djot's side columns are 72.75 pt each. Both formats keep the 99.6 pt Orbit column and align the numbers to their column edges.
13. `around_the_sum_of_minimums`: at 252 pt every word is whole. At 245 pt only `Geostationary` is broken, into `Geostation` and `ary`.
14. `resize_has_no_jump`: panes 350 down to 150 in steps of 1 and back. No stored column grows while the pane shrinks; the sequence up equals the sequence down; After the first prepare `rows_measured` is the number of table rows and it stays there for the whole sweep; `key.measured` stays true and `key.words` keeps its content.
    `lines_reused` is no evidence here: it counts kept plans, and a new width builds every plan again. Neither is the address of `key.words`, which a cleared and refilled array keeps.
    Afterwards lend the same view again with `surface_set_markup`: the next prepare measures every row once more.
15. `one_long_word_and_many_columns`: a cell of 60 letters beside `id` and `35,786` at 260 pt: the two short cells are whole, and every line of the long word has at least 3 letters. Twelve columns of `alpha` at 600 pt: whole if the measured minimums fit, and in any case no text lost and no failed prepare.
16. `mixed_japanese_table`: `| 軌道 | 説明 |` with `静止軌道（GEO）` and a long Japanese sentence containing `Geostationary`, 200 pt: `Geostationary` is whole.

`tests/pipe_tables/columns_test.odin` and the older grid and Djot tests stay unchanged and pass. In `djot_quoted_table_counts_its_marker` every cell is one word, so the minimums equal the natural widths and the sharing is that of today.

Allocation failures: there is no new allocating constructor. `words` and `least` use the error paths of `widths` and `shared`.

### Fault controls

| Name | File | Exact old text | New text | Must fail |
| ---- | ---- | -------------- | -------- | --------- |
| `words-ignored` | `odin/document_host/native/grid.odin` | `mv.share_columns(natural, available, shared, least)` | `mv.share_columns(natural, available, shared)` | `narrow_split_keeps_words` |
| `least-never-capped` | `odin/markup_view/columns.odin` | `if whole {return want, natural[i]}` | `if whole \|\| true {return want, natural[i]}` | `one_long_word_breaks_alone` |
| `short-tail` | `odin/rich_layout/rows.odin` | the count test `if tail >= 3` of `pull_tail` | `if tail >= 1` | `a_broken_word_keeps_three` |
| `long-rest-settles` | `odin/rich_layout/rows.odin` | `if tail >= 3 {return 0, false}` | `if tail >= 3 {return max(uint), false}` | `a_broken_word_keeps_three` |
| `resize-measures-again` | `odin/document_host/native/published.odin` | `if !same {` in `shape_store` | `if !same \|\| true {` | `resize_has_no_jump` |
| `cell-shares-cache` | `odin/rich_layout/build.odin` | `cell = cell}` in the layout key | `cell = false}` | `a_broken_word_keeps_three` |
| `small-kana-starts-line` | `odin/typography/line_break.odin` | `right := ideographic(after) && !cjk_small(after)` | `right := ideographic(after)` | `places_in_mixed_text` |

The backslashes in the table only escape the pipes. In `words-ignored` the mutant must still use `least`, which it does through the measuring call.

## 10. The mise task

Add `"verify:table-words"` to `depends` of `[tasks.test]` after `"verify:pipe-tables"`, and after the task `verify:pipe-tables`:

```toml
[tasks."verify:table-words"]
description = "Verify whole words in narrow table columns with the sharing proof, a comparison with Core Text, offscreen layout and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
env = { MTL_DEBUG_LAYER = "1" }
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
python -B scripts/formal_part.py odin/markup_view/proofs/MarkupView.lean
deps=.agents/skills/odin-package-design/scripts/deps.py
python -B "$deps" odin/typography --forbid vendor/gekko --forbid odin/rich_layout --forbid-tests-under odin
python -B "$deps" odin/markup_view --collection emaki=odin --require odin/markup --forbid odin/rich_layout --forbid odin/document_host --forbid vendor/gekko --forbid-tests-under odin
python -B tests/table_words/check.py "$RAVEN_RUN_DIR/table-words"
'''
```

`SUITES` maps `markup_view`, `typography`, `rich_layout` and `document_host/native` to the tests above, with the package names as prefixes.

## 11. Gekko gaps

- Gekko's `text` package has caret boundaries (`caret_boundaries`) but no line break places. Wanted:
  `line_break_units(text: string, allocator := context.allocator) -> (units: []int, err: Error)`, the places where Core Text may start a line, in UTF-16 units.
  With it, `line_may_start` could become a thin lookup. Until then the portable rule is a safe subset and needs no binding.
- `odin/rich_layout/native.odin` still has Emaki's own Core Text typesetter bindings. This slice adds none and moves none.
- Duplicates between Emaki and Bukko were not searched: the Bukko checkout is outside this slice.

## 12. Left open

- Thai, Lao, Khmer and Myanmar text counts as one long word. Such a column is capped first when the minimums do not fit, and Core Text still breaks it by its dictionary.
- Korean words are kept whole where there is room, while Core Text may break between syllables where there is not.
- Words in ordinary paragraphs still break as before.
- Tables with right-to-left text keep their present layout.
- The table does not scroll sideways.

## 13. Design review

Both findings were checked against the code and are right.

1. Settling a word at its first break gave 4, 4, 1 for nine letters. Now only a word whose rest was judged is settled (section 8 step 6, test 8, control `long-rest-settles`).
2. A new width dropped every measurement, so T8 and test 14 were wrong. The measurement now survives a change of width only (section 8 step 5, test 14, control `resize-measures-again`).
   One part differs from the proposal: the test counts measurements instead of comparing the address of `key.words`, because that address also survives a repeated measurement.
