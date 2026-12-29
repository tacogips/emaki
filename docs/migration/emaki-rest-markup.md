# Djot line forms and rare LaTeX commands as Rust accepted them

Slice `emaki-rest-markup`, base `c32585cd`. The implementation is written, checked by the compiler, not run. The corpus regeneration and joined gate are pending. "Rust" is `git show main:crates/emaki-markup/src/{djot,typeset}.rs` over jotdown 0.10.0 and MiTeX 0.2.4, read in source. `NOTES/latex-commands.tsv` (the notes directory of this slice) is the exact command list.

## 1. What Rust did

**`**bold**` is bold.** jotdown's lexer (`lex.rs`, `b'*' => maybe_eat_close_brace(Sym(Asterisk), …)`) makes one token per star. In `parse_container` the second star finds only an empty container, so it opens another one. The third star closes the inner pair and the fourth the outer pair: `Strong(Strong("bold"))`. `djot.rs` sets `bold` twice, and no star is shown. No record exists for this exact input. The same rule gave the recorded `~~a~~` = `a` and `{**a**}` = bold `a` (`tests/markup_djot/reference.txt`, cases `d9_double_tilde`, `d9_braced_runs`).
**Wrong documents:** `odin/markup/design.md:332` ("only runs of length one can pair"), D9 in `djot-differential.md`, `emaki-djot-constructs.md` ("matching the rule for `*`") and the pinned row `markup_test.odin:548`. `ODIN-PARITY.md`, which calls it a gap, is right.

| Form | Odin now | Rust |
|---|---|---|
| runs of `* _ ^ ~` | `inline.odin`, `case '*', '_'`: `L != 1` is literal; the same for `^ ~` | every sign pairs alone |
| quote without `>` | `scan.odin` `process_line`: a lower `qd` ends the quote | a line that starts no block goes on in the quote, also after a bare `>` |
| `- a` then `b` | **present** (lazy continuation in `process_line`), not built again | same |
| ` b` or ` - b` after a blank line, right of the marker but left of the content | the item ends; ` - b` is a sibling | inside the item; ` - b` is a child |
| `:::name` | text (`opaque.odin`, `!is_hws(src[rest])`) | a div. `::: a b` is text there, a div in Odin |
| `- # h`, `- - x`, `- > q`, `- \| a \|`, `- :::` | the starter is visible text (`start_item`) | the block starts there. The marker belongs to the item's next paragraph and is lost if there is none |
| line break in a code span | a space (`piece_jb_range`) | LF |
| label with `\` or a backtick | literal (`inline.odin`, reference scan) | the raw bytes are the label; the first `]` ends a definition's label, so it may hold `[` |

**LaTeX.** The previous slice had Rust draw `$x \NAME y$` for all 968 commands of MiTeX and recorded it (`notes/emaki-typeset-full/evidence/spec.tsv`). 329 of them have no entry in Odin:

| Rust, in a formula | Count | Here |
|---|---|---|
| refused by its own compiler (`\overbrace`, `\cap`, `\oplus`, `\hbar`, `\bigl` …) | 208 | refused by name, as now |
| drew something | 59 | 54 added, 5 refused: `\+ \^ \section \subsection \subsubsection` |
| drew nothing for the command | 62 | 21 added, 41 refused: they load files or packages, define things, test conditions, or lose a line (`\hline`, `\vline`) |

So "about 110" is 121, of which 75 are added. The inventory tests bare formula samples. A valid `\operatorname*{name}` and a tabular `\hline` already have dedicated paths. Rust ignored only the name of `\mkern 5mu` and printed `5 m u`, which was wrong.

## 2. Journey and invariants

A reader opens a note written in Markdown habit, with `**bold**` and a quote whose second line has no `>`, and a LaTeX page with `{\large Title}`. Both show as formatted text. A refused command is named with its place, and the source stays visible.

- **I1** Runs and blocks equal Rust for the forms of section 1, except the differences of section 5. Text without these forms keeps its result.
- **I2** `Run.at.bytes` covers the content only and `Block.at.bytes` also its signs: `**bold**` gives run `[2,6)` and block `[0,8)`.
- **I3** A run of signs never causes `Depth_Limit` by itself. Unpaired signs stay visible.
- **I4** Work stays at most 8 steps per byte. No new recursion on input.
- **I5** LaTeX stays closed: every accepted name has a fixed output. Source reaches the compiler only as literals and as checked digits. Nothing reads a file, loads a package or runs a program.

No proof is needed. `blocks.qnt` models the quote depth of a line, so its rule changes (step 6).

## 3. Djot (`odin/markup`)

Public API, ownership and errors do not change. New state is held by value in `Parser`. Every append keeps its check.

**3.1 Runs** (`runs.odin`, new). At a maximal run `[i,e)` of one sign, take off the last sign if `}` follows; the existing brace path handles that one. A single sign left keeps today's path. For two or more, `style_run(p, kind, tok, i, e)`:
1. *Close:* while `j < e`, the byte before `j` is not blank and `opener_of(p, kind, j) >= 0`, pair as today and advance `j`.
2. *Open:* the signs `[j,e)` can only open. The last one cannot if a blank or the end follows. Push the innermost `n = min(openable, left, room)`, in source order. The outer ones stay literal.
   `left` counts possible closers in `[e, scan_hi)`: same sign, no blank before it, no `}` after it. Count all four signs in one pass at the first run of a span, then only subtract what the cursor passed: two steps per byte in total. `room = max(0, limits.depth/2 - cdepth - len(stk))`. The limit is ours, Rust has none; nested pairs of one kind look the same.

`*` and `_` push `.Star`/`.Under`, `^` and `~` push `.Sign`. `last_closers` drops its two tests for neighbours of the same sign, or `a^b^^` stays open.

**3.2 Quotes.** `Parser.lazy_qd` is the quote depth of the previous line. An unmarked blank line sets it to 0, any other line to its own depth, an opaque region to its depth if a fence closed it, else to 0.
In `process_line`, if `qd < lazy_qd` and `lazy_line(p, cp, hi)`, then `qd = lazy_qd`. `lazy_line` is true when the rest is not blank and none of these recognizers accepts it: bare colons, `opaque_opener`, `attr_line`, a heading, `is_rule`, `parse_marker`, `^` or `:` with a blank, `[…]:`, a `|…|` line.
`bare_quote` also treats a following lazy line as quoted, so that `>` is not shown.

**3.3 Items.** Split `process_line` after the depth check into `process_content(p, ln, rl, ind, qd, open_lo, inner)`. `start_item` no longer makes a group. It settles the frames, pushes its frame, stores `Parser.item = {on, marker, list, nth, qd, frames}` and returns the content position and column. `process_line` then calls `process_content` again, in a loop, with `inner = true`. Each round uses a marker or a `>` and the frames are bounded by `limits.depth`.
- Prose, a caption, a term or a footnote definition becomes the `List_Item` if `item.on`, `item.frames == len(p.frames)` and `item.qd == qd`, and clears `item.on`. Headings, rules, rows, code and divs leave it set.
- `open_lo` is the line's syntax start for the block that takes the marker, else the first byte of the block.
- With `inner`: an empty heading and a marker without content are prose (`- #` shows `#`), and `^ x` is prose. An outer marker without content stays the literal line it is today.
- With `inner`, quote prefixes are taken off and counted in `Parser.item_quotes`. While the group is open, a later line with exactly `frame_qd + item_quotes` prefixes, right of the marker, continues it at `frame_qd`. Any other line resets the count. The count adds to the depth check.
- `pop_frames` ends an item when `ind <= marker_col`. `start_item` makes a child when `ind >= content_col`, or when `ind > marker_col` and no group was open. Directly under open text today's sibling rule stays (D7).

**3.4 Small rules.** `opaque_opener`: after the colons exactly one word of `[A-Za-z0-9:_-]`, blanks before it optional. `.Code` tokens keep their LF; `.Code_Rest` does not change.
Explicit reference labels skip `\x` and closed code spans and still stop at an inner `[`; footnote labels allow `\` and backticks; `link_def` stops only at `]`.

`scan.odin` has 994 lines: first move `Marker`, `parse_marker` and `format_ordinal` to `markers.odin`. Keep every mutation anchor of `tests/djot_rest/check.py` and `tests/djot_constructs/check.py` unique in its file.

## 4. LaTeX (`odin/typeset`)

`latex_rare.odin` (new) holds pure tables and `#+private` procedures: `rare_sign(name) -> (typst: string, ok: bool)`, `rare_nothing(name) -> bool`, `text_sign(name) -> (text: string, ok: bool)`, `text_size(name) -> (points: string, ok: bool)`, `space_length(s: string, i: int, mu: bool) -> (l: Length, next: int, ok: bool)`. The first is asked in `emit_name`, the others in `command` and `latex_command`.

| Group | In a formula | In text |
|---|---|---|
| 34 relations and arrows, `\mathellipsis`, `\surd` | column `odin_typst` of the list, as `.Symbol` | refused |
| `\textbar \textdollarsign \textunderscore \textasciicircum \textbackslash \textellipsis` | as Rust | the character, by `inl_lit` |
| `\textemdash \textendash \textasciitilde \textbraceleft \textbraceright \aa \AA` | corrected, section 5 | the character |
| `\emph{x}` | `#emph[`, `put_text_run`, `]`; `x` as in `\text` | present |
| ten size commands | nothing, as TeX does in a formula | `#set text(size: Npt);` with 7, 9.8, 11.2, 12.6, 14, 16.8, 20.16, 24.19, 29.04, 34.83 |
| `\relax \nobreak \ignorespaces \ignorespacesafterend` (and `\mathstrut \* \-` in a formula) | nothing | nothing |
| `\kern \hskip` with `pt mm cm in em`; `\mkern \mskip` with `mu` | `#h(3pt)`; `#h(-6em / 18)` | `\kern \hskip` as well; `mu` refused |
| `\newline` | ` \` at the top level only, not with an open `\over`, style or raw opener | as `\\` |
| `\cr`; `\>`; `\` before a line end | as `\\`; `med`; `space` | refused; refused; a blank |

- A length is an optional sign, at most 3 digits, optionally `.` or `,` and at most 4 digits, and a unit. It is written anew digit by digit. A missing or other unit, or `plus`/`minus` after it, is refused at the command.
- In text, a command without an argument also takes the blanks after it.
- **Size scope.** `#set` lasts to the end of the enclosing Typst content, which is TeX's group. Only `{…}` and `\href` write no content brackets. For these keep `Para.bare` and `Para.sized`, saved around the group: the first size inside writes `#[` before `#set`, and the group's end writes `]`. Later sizes in the group write only `#set`.
- `detail_text :: proc(d: ^Detail, buf: []u8) -> string` (public, `diagnostic.odin`) writes into the caller's buffer, cut at a character: `Line 1, column 3: \mkern is not supported.` For names that load a file or package it says `… would load a file or package, which is not allowed.`, for definitions and conditions `… needs macros, which are not run.` Other reasons give the stored message. `Detail` itself does not change. No Emaki program shows a `Detail` yet; the host calls this procedure when it does.

`latex_math.odin` has 995 lines and `latex.odin` 989. First move `Delim` and `delimiter` (now `delimiter(s, k)`) to `latex_delims.odin`, and `url_group`, `emit_url`, `emit_texttt` to `latex_address.odin`.

## 5. Differences from Rust that stay

- A div with a class is one code block (D1). `- a` directly followed by ` - b` is two items; Rust joins the text (D7). Styles do not cross a bracket (D9).
- A fence on a marker line keeps the indentation of its body, as nested fences do today, and closes at its fence even at column 0. A block starter on a footnote line stays visible.
- `\aa` is å, dashes are dashes, `\textasciitilde` is visible and `\-` draws nothing. Rust drew Å, minus signs, a blank and a minus. Sizes in text apply; Rust dropped them. In text Rust printed Typst names as words for many commands; Odin refuses those.

## 6. Tests: write them, do not run them

- `tests/markup_rest/rest_test.odin`, public consumer, one test per group: runs, quotes, items, divs, labels and code, limits, work (units `"**a "`, `"**a**"`, `"_a__"`, `"^^a"`, `"- - a\n"`, `"> a\nb\n\n"`), and allocation failure at each position. Expectations come from section 1:

| Source | Result |
|---|---|
| `a **b**c` | `a `[0,2), bold `b`[4,5), `c`[7,8) |
| `*a **b** c*` | one bold run `a b c` [1,10) |
| `**a*`, `*a**`, `2**3` | `*` and bold `a`[2,3); bold `a`[1,2) and `*`; literal |
| `__i__`, `~~a~~`, `{**a**}` | italic [2,3); subscript [2,3); bold [3,4) |
| 70 stars, `a`, 70 stars | no error, bold `a`, 38 stars on each side |
| `> a⏎b`, `> > a⏎> b`, `> - a⏎b` | Quote `a b`; the same at depth 2; List_Item `a b` |
| `> a⏎>⏎b`, `> a⏎⏎b`, `> a⏎- b` | two Quotes; Quote and Paragraph; Quote and List_Item at quote depth 0 |
| `- # h⏎⏎  t` | Heading `h` on line 0, List_Item `•` `t` on line 2 |
| `1. - x⏎2. y`, `- > q⏎  > r`, `- a⏎⏎ - b` | `•` x depth 1 and `2.` y depth 0; List_Item `q r`; depths 0 and 1 |
| `:::typst⏎x⏎:::`, `::: a b⏎x` | a request with body `x⏎`; Paragraph `::: a b x` |
| `[x][a\*b]⏎⏎[a\*b]: u` | link to `u` |

- `tests/markup_djot/cases.py`: `d9_double_tilde`, `d9_braced_runs`, `d7_div_on_item_line` and `d7_row_on_item_line` become `strict`; their Rust records are frozen already. Counts are then 367 and 20.
  Put the sources of the table into the new `line_cases.py` as `PENDING`, not in `CASES`. The joined test step runs `regen.py`, reviews the candidate and moves them.
- Changed pins: `markup_test.odin:548` becomes `a b c`; `parity_test.odin:44` ends in a Code block (`:::x` is an unclosed div, D2). Any other changed pin must follow from section 1 and be named in the notes.
- `odin/typeset/latex_rare_test.odin`: every row of the list by name (added: exact Typst; refused: word, line, column), length bounds, size scope in groups, `detail_text` in short buffers. Add files and counts to `TESTS_PER_FILE` and `REQUIRED_FILES`.
- `tests/typeset_full`: `authored` pages `rare_signs`, `rare_space`, `rare_size` and `refused` rows for `\RequirePackage`, `\iffalse`, `\hline`, with their lines in `constructs.tsv`.

`tests/markup_rest/check.py OUT` takes modes from `check_modes`, runs the consumer and the new typeset unit tests, and builds these mutants on copies. Each must fail at the named test: `run_left` (`left` is 0: runs), `lazy_all` (`lazy_line` always true: quotes), `item_kept` (`item.on` never cleared: items), `mu_unit` (`/ 18` removed: lengths).

## 7. Task (write it into NOTES, not into `mise.toml`), and `"verify:emaki-rest-markup"` in `[tasks.test] depends`

```toml
[tasks."verify:emaki-rest-markup"]
description = "Verify sign runs, unmarked quote lines, blocks on item lines and rare LaTeX commands against hand-written results with mutation controls"
depends = ["builds:prepare", "build:port-raven"]
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
python3 -B tests/markup_rest/check.py "$RAVEN_RUN_DIR/markup-rest"
'''
```

## 8. Steps. Run `typecheck.py` after each one

1. Make the file moves of sections 3 and 4, without other changes.
2. Runs (3.1), then the small rules (3.4). 3. Quotes (3.2). 4. Items (3.3).
5. Correct the documents of section 1, D7 and D9 in `djot-differential.md`, rules 2 to 6 of `design.md`, and `tests.md`.
6. `blocks.qnt`: add `lz: int`. Blank sets 0. Tokens 1 and 7 use depth `max(0, lz)`, every other token its own, and that depth becomes `lz`. In `quoteScopeTest` the prose after the quote joins it: two divs, one block. Nothing in `blocks_replay` changes.
7. `latex_rare.odin` with its table from `latex-commands.tsv`, the hooks, sizes, `detail_text`.
8. Tests, corpus and `check.py`. 9. Run the safety check with `--base`. 10. Notes: what each test proves, "Shared lines", the task, the text for the Djot and typeset rows of `ODIN-PARITY.md`. Say "written, checked by the compiler, not run".

## 9. Left open, and Gekko gaps

Open: the 208 commands that Rust refused too; `\cap`, `\oplus`, `\otimes` and `\hbar` need only a table row each and are the best next step. Figures with a caption in the middle or two captions. Other gaps of `emaki-djot-rest.md` section 12. Gekko gaps: none, this is text to text. Bukko was not inspected for duplicates.
