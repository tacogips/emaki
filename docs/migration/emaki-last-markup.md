# Emaki: the last Djot and LaTeX forms

Slice `emaki-last-markup`, base `2d27e03e`. It closes the open points of the parity rows
`djot.rs` and `typeset.rs`: section 12 of [the rest design](emaki-djot-rest.md), section 9 of
[the rest markup design](emaki-rest-markup.md), and figures with a caption in the middle or
with two captions. The Rust record is the reference. Where Odin keeps a difference, section 5
names it and says why.

## 1. Verified gap

Measured with the frozen Rust parser (jotdown 0.10.0) and a debug build of the base. Of the initial 91
cases, 60 fail on the base.

| Form | Rust | Odin at the base | Place |
|---|---|---|---|
| `{- x -}` | struck ` x ` | literal | [inline.odin:614](../../odin/markup/inline.odin), `:631` |
| `{-x---}` | struck `x–` | the last dash is not left for `-}` | `inline.odin:627` |
| `'{}'`, `''` | two closing quotes | one pair | `inline.odin:663` |
| `{'a'}`, `{"b"}` | `‘a’`, `“b”` | braces stay visible | `inline.odin:663` |
| `[x][a[b]c]`, `[x][[a]]` | link, label `a[b]c` or `[a]` | literal | `inline.odin:413` |
| `^ c` that follows no table | text `^ c` | caption `c` | [scan.odin:558](../../odin/markup/scan.odin) |
| caption or term in a quote | Quote | Paragraph | `scan.odin:563` |
| second delimiter line | one table, the last line sets the columns | a second table | [table.odin:124](../../odin/markup_view/table.odin) |
| id with a line break, `{#a⏎.b}` | text | text, no case | strict cases added |
| long dash and dot runs | grouped into en dashes, em dashes and ellipses | literal | `inline.odin` |
| empty fence | nothing | empty Code block | kept, D2 |
| `\caption` in the middle | the caption moves below all content | refused | [latex_float.odin:106](../../odin/typeset/latex_float.odin) |
| two `\caption` | only the last is drawn, the first is lost | refused | `latex_float.odin:71` |

An id with a line break needs no parser change: Rust shows such a set as text too. Only the
form directly before a heading differs (D7).

## 2. User journey

A reader opens a Djot note with `{- old text -}`, a table with a caption and a reference to a
heading that has brackets in its name. The text is struck, the caption stands below its table
and the reference jumps to its heading. A line that starts with `^` elsewhere keeps its sign. In
a LaTeX page a figure with two captions shows both, numbered in order, and `\ref` gives the
number of the caption that its `\label` follows.

## 3. Invariants

1. Every existing Rust record and every existing divergence record stays byte for byte.
2. Run texts cover their block in order. Run bytes stay inside the source, in source order.
3. Scanning costs at most 8 counted steps for each byte, also for labels that never close.
4. Brackets inside a label use no depth. The parser has no recursion and no new limit.
5. Unfinished text ends each scanner, with and without a final newline.
6. Each `\caption` of a float outside braces and environments is drawn once, in source order, and
   takes one number. No content of the float is lost. Content after the last caption takes none.
7. A float with no caption or with one caption at its top or bottom gives the same Typst as before.

## 4. Packages, API, ownership and failures

No exported name changes. `odin/markup` stays free of Gekko, `odin/markup_view` imports only
`markup`, `rich` and `document_view`, and `odin/typeset` keeps its imports.

| Private name | File | Contract |
|---|---|---|
| `label_end(p, from) -> (end, ok)` | `odin/markup/labels.odin`, new | the `]` that closes the label at `from`, or false |
| `bracket_partner`, `pair_brackets`, `skip_opaque`, `Bracket` | same | brackets of one span, paired once |
| `quote_sign(p, i) -> int` | `odin/markup/quotes.odin`, new | reads one quote sign, returns its width, or 0 after a failure |
| `open_quote`, `quote_index` | same | pushes an opening quote token |
| `after_empty_set(p, from) -> int` | `inline.odin` | end of an empty attribute set at `from`, else `from` |
| `Table_End`, `takes_caption(p, table, qd, ind) -> bool` | `rows.odin` | whether `^ text` belongs to the last table |
| `read_delimiter(...) -> int` | `markup_view/table.odin` | end of the delimiter line, or -1 |
| `find_caption(e, s, from) -> int` | `typeset/latex_float.odin` | next `\caption`, or -1 |
| `caption_text`, `open_figure`, `close_figure` | same | argument of a caption, both ends of a figure |

* `Parser.brackets` is the only new allocation. `parse_djot` makes it with `p.a` and
  `parser_destroy` deletes it on every path. `push` reports a failed allocation as
  `Out_Of_Memory`. A failed parse leaves nothing allocated.
* `Parser.table` holds no pointer. It says that the last block of a container is a table.
* The emitter owns its buffer as before. A malformed argument refuses the document with the place
  that the base reports for one caption. `MAX_EMIT`, `MAX_NEST` and the work count still hold.
* No thread, foreign call, lock or `defer` with a result is added.

## 5. Differences that stay

| ID | Input | Odin | Rust | Reason |
|---|---|---|---|---|
| D2 | empty fence | empty Code block | nothing | `design.md` allows an empty literal block, and the reader sees that a fence is there |
| D7 | `{#i⏎.b}` directly before a heading | set as text, then the heading | the heading becomes text | the heading and its address would be lost |
| D9 | an unmatched quote, `{'a`, a quote that ends inside a label | literal, `‘a`, literal | `“`, `’a`, pairs into the label | existing rule for unmatched quotes; an opening sign opens |
| D14 | a caption | after its table, with its own line | before the rows, with the line of the table | source order, and a click finds the right line |
| D15 | `a␠␠⏎b` | one blank | the trailing blanks too, and `[a b][]` misses its heading | Rust is plainly wrong |
| D17 | `[x][^a]` | the note reference stays | link to `^a` | the note would be lost |

LaTeX: Rust moved a middle caption below the text that follows it, and lost the first of two
captions. LaTeX draws both where they stand. The Odin pages are compared with hand-written Typst,
as `fig_top` already is.

## 6. Exact behaviour

### 6.1 Deletions

`{-` and `-}` become the seventh braced sign, with the same rules as `{+` and `+}`: blanks inside
are allowed, an empty pair does not close, and an opener needs a later closer.

* Remove `Tok_Kind.Del_Open` and `.Del_Close`, `Parser.del` and their cases in `emit.odin`,
  `headings.odin` and `links.odin`. `Open_Kind.Del` stays.
* `braced_kind('-')` is `.Del`, `sign_flag(.Del)` is 6, `signs` is `[7]int`, and `SIGN_FLAGS` ends
  in `.Strike`.
* In the `'-'` case the run is `plain_run_width(js, i, m, '-')`. A run of one before `}` calls
  `close_braced(p, .Del, i)` and has width 2.
* `word_text` in `headings.odin` copies `{-` as two bytes and measures dashes with
  `plain_run_width`, so `# a--}` keeps its identifier.

Measure each dash or dot run once. Emit an ellipsis for every three dots, with any remainder
left literal. For a dash run of at least two, reserve the closing dash of `-}` first, then apply
the punctuation rule to the remaining run. Prefer all em dashes if its length is divisible by
three, then all en dashes if it is even. For other lengths, emit em dashes followed by one en
dash for a remainder of two or two en dashes for a remainder of one. Each token covers exactly
the bytes it consumes. A single dash stays literal outside the deletion signs. The source editor
stores the original text. The preview uses the parser’s rendered runs and source spans.

### 6.2 Quotes

`quotes.odin` replaces the quote case of `tokenize_span`:

```odin
if w = quote_sign(p, i); w == 0 {
	return false
}
```

In the `{` case, before `braced_kind`, `{'` and `{"` call `open_quote(p, i, i + 2, 1)` and have
width 2. The body of `quote_sign`, after the apostrophe rule, which returns 1:

```odin
k := quote_index(jb[i])
can_open := next != 0 && !is_ws(next) && !braced
width := 2 if braced else 1
from := p.quotes[k]
if from >= 0 && prev != 0 && !is_ws(prev) {
	// Single quotes around nothing are two closing signs, as in jotdown.
	hollow := k == 0 && !can_open && after_empty_set(p, p.toks[from].hi) == i
	if !push(p, &p.toks, Tok{kind = .Quote, lo = i, hi = i + width, partner = from, aux = 2}) {
		return 0
	}
	p.toks[from].aux = 2 if hollow else 1
	p.toks[from].partner = len(p.toks) - 1
	p.quotes[k] = -1
} else if braced {
	if !push(p, &p.toks, Tok{kind = .Quote, lo = i, hi = i + 2, partner = -1, aux = 2}) {
		return 0
	}
} else if can_open && !open_quote(p, i, i + 1, 0) {
	return 0
}
return width
```

`braced` is true if `}` follows. In `emit.odin` a sign is double if its first byte is `"`, or if it
is `{` followed by `"`.

`opener_of` takes the shared step from `after_empty_set`. Keep these three lines as written: the
last is a mutation anchor of `tests/djot_rest/check.py`, and with it changed the copy must still
compile under `-vet`.

```odin
from := p.toks[e.tok].hi
from = after_empty_set(p, from)
return i if at > from else -1
```

### 6.3 Labels

A label ends at the bracket that balances it. Escapes and closed code spans hide brackets. A
definition label still ends at its first `]`.

`label_end` first scans forward. A `]` before any `[` is the end. At an inner `[` it asks
`bracket_partner(p, from - 1)`. That pairs all brackets of the span once, in a list of
`{lo, hi, up}` where `up` is the enclosing open bracket, and moves the cursor `p.bracket_at`
forward only. So `[a][[a][[a][[…` costs one more pass, not one for each label. `tokenize_span`
starts with `clear(&p.brackets); p.bracket_at = 0`. A false result with `p.err` set ends the span.

### 6.4 Captions and terms

`process_content` starts with `table := p.table; p.table = {}`. A row and a delimiter line end with
`p.table = {true, qd, len(p.frames)}`. A blank line at a different quote depth clears the
table state. That test stands after `settle_divs` to preserve the preceding mutation anchor.
A bare quote emitted as a literal paragraph also clears the table state.

```odin
takes_caption :: proc(p: ^Parser, table: Table_End, qd, ind: int) -> bool {
	if !table.on || table.qd != qd || table.frames != len(p.frames) {
		return false
	}
	return table.frames == 0 || ind > p.frames[table.frames - 1].marker_col
}
```

`^` needs exactly a blank after it, `:` a blank or tab. Both make a `.Quote` group if `qd > 0`. A
`^` line that is no caption goes on to the prose branch, so it also continues open text, and
`lazy_line` no longer refuses it. `bare_quote` treats a table of the same quote depth as an open
group, so `> ` between table and caption is a separator.

### 6.5 Several delimiter lines

The parser already hides them. `begin_row` in `markup_view/table.odin` reads delimiter lines until
`read_delimiter` returns -1. Each call replaces the alignments of the row, so the last one wins, and
`b.next` is the line after it. A blank line between them still ends the table.

### 6.6 Floats

`emit_float` reads the captions twice: once to find the first and last, once to draw.

* `trailing`: content follows the last caption. `top`: `trailing`, and none stands before the first.
* For each caption: open a figure, draw what stands between the previous caption and this one, step
  the counter, and close the figure with the caption. If `top`, the figure holds what follows its
  caption instead, and the caption has `position: top`.
* Without any caption, or if `trailing` and not `top`, one more figure holds the rest, with
  `numbering: none`.
* `\label` after a caption names that caption's number, because the parts are parsed in order.

| Body | Figures |
|---|---|
| `a \caption{c} b` | `a` with c below, then `b` without a number |
| `a \caption{c} \caption{d}` | `a` with c, then an empty figure with d |
| `\caption{c} a \caption{d} b` | c above `a`, d above `b` |
| `a \caption{c} b \caption{d} e` | `a` with c, `b` with d, `e` without a number |

Keep the text `position: top` exactly once: it is an anchor of `latex_check.py`.

## 7. Files

New: `odin/markup/labels.odin`, `odin/markup/quotes.odin`, `tests/last_markup/last_test.odin`,
`tests/last_markup/check.py`, `tests/markup_djot/last_cases.py`; in `tests/typeset_full`:
`corpus/{fig_tops,fig_mix,table_caps,fig_brace,table_brace}.tex` and
`authored/{fig_middle,fig_twocap,fig_tops,fig_mix,table_caps}.tex.typ`.

Changed code: `odin/markup/{inline,scan,rows,emit,headings,links}.odin`,
`odin/markup_view/table.odin`, `odin/typeset/latex_float.odin`.

Changed tests and data: `odin/markup/{markup_test,parity_test}.odin`,
`odin/typeset/latex_test.odin`, `tests/markup_djot/{cases.py,reference.txt,pins.json}`,
`tests/typeset_full/{expected,constructs}.tsv`, `mise.toml`.

Changed text: `odin/markup/{design,djot-differential,tests}.md`,
`docs/migration/{emaki-djot-rest,emaki-rest-markup,emaki-typeset-latex}.md`.

`ODIN-PARITY.md` is not edited. Proposed lines are in the notes of the slice.

## 8. Lean and Quint

No new proof and no new model. The new state is one flag with two integers, cleared by every line
that is no blank. The bracket pairing is one forward pass whose index grows in each step. The
frozen Rust records, the counted work and the seeded inputs check both more directly than a model
would. `blocks.qnt` has no captions, and its replay on the changed parser must still pass
(`verify:djot-rest`). `Verified.lean`, `markup.qnt` and `MarkupView.lean` stay unchanged.

## 9. Acceptance tests

Expected values come from the Rust record, from LaTeX's own rule, or by hand from section 6. None is
copied from Odin output.

* **Rust differential.** `last_cases.py` adds 263 strict cases and 10 divergences (D2, D7, D9, D14, D15, D17).
  The 182 dash and dot probes vary run length from 1 to 14, position and escaping.
  The manifest has 656 strict and 31 divergent cases. `reference.txt` comes from
  `CARGO_HOME=DIR python3 -B tests/markup_djot/regen.py`, and the 414 old records are unchanged.
* **Consumer tests**, `last_test.odin`, 10 tests: exact runs with source bytes for deletions, quotes,
  dash and dot substitutions and labels; blocks for captions and terms; tables and alignments through `markup_view`; 1,000
  nested label brackets; 500 stray `{-`; at most 8 steps for each byte at 20,000 and 40,000 bytes,
  and at most twice the work for twice the text; 6,000 seeded texts with and without a final
  newline; every allocation failure.
* **LaTeX unit tests**, in the existing tables: three exact templates with several captions, two
  refusals, three hostile shapes of 16 to 64 KiB, and a table with two captions in the allocation
  test.
* **Pages.** `fig_middle`, `fig_twocap`, `fig_tops`, `fig_mix` and `table_caps` (Japanese) equal
  hand-written Typst by digest. `fig_brace` and `table_brace` are refused at their `\caption`, and
  replace the two documents that `constructs.tsv` used as wrong ones.

Two old pins change, because the Rust record contradicts them: `^ caption` without a table in
`markup_test.odin` keeps its sign, and `[a][[b]]` in `parity_test.odin` is a link. A new line there
pins `[a][[b]` as literal.

| Mutation control | Change | Must fail |
|---|---|---|
| `label_ends_at_first_bracket` | an inner `[` is skipped | `labels_balance_brackets` |
| `caption_anywhere` | the table test is dropped | `captions_belong_to_tables` |
| `dash_before_closer_taken` | `run_of` for `plain_run_width` | `deletions_have_positions` |
| `long_dashes_literal` | only runs of two or three are converted | `punctuation_runs_keep_positions` |
| `long_dots_literal` | only runs of exactly three are converted | `punctuation_runs_keep_positions` |
| `empty_quotes_open` | `''` opens and closes | `quotes_have_sides_and_positions` |
| `first_delimiter_only` | the loop ends after one line | `delimiter_lines_keep_one_table` |
| `text_after_caption_lost` | no figure for the rest | `fig_middle.tex` |
| `second_caption_lost` | the loop ends after one caption | `fig_twocap.tex` |

## 10. The mise task

Put this before `[tasks."verify:emaki-rest-media"]`, and add `"verify:last-markup"` after
`"verify:emaki-rest-markup"` in `depends` of `[tasks.test]`:

```toml
[tasks."verify:last-markup"]
description = "Verify the last Djot forms against Rust and floats with several captions by page, with position, work and failure tests and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
mise exec typst@0.15.1 -- python3 -B tests/last_markup/check.py "$RAVEN_RUN_DIR/last-markup"
'''
```

`check.py` takes its modes from `scripts/check_modes.py` and its worker limit of two from
`scripts/check_jobs.py`. In each mode it runs the consumer tests, the differential, five tests of
`latex_test.odin` and the 18 figure and table documents, through the helpers of
`tests/markup_djot/compare.py` and `tests/typeset_full/check.py`. The nine controls run on copies
after that. It never runs Rust, opens no window and uses no network.

## 11. Implementation steps

The notes of the slice hold `slice.patch`, the reviewed content of every file in section 7 except
this document. The steps below give the order and what to check.

1. Check `git apply --check slice.patch` and apply it. If it does not apply, make each edit from
   section 6 by hand; do not change the base to fit.
2. Read the diff of `inline.odin`, `scan.odin` and `latex_float.odin` against section 6.
3. Run the type check of the slice, then `odin check` with `-collection:emaki=odin` for
   `tests/last_markup`.
4. Run the tests of `odin/markup`: 72 pass. Run `mise run verify:last-markup`.
5. Run `verify:emaki-rest-markup`, `verify:djot-rest`, `verify:djot-constructs`, `verify:markup`,
   `verify:markup-styles`, `verify:packages` and `verify:safety`.
6. Run `verify:typeset-latex`, `verify:typeset-full` and `verify:typeset`.
7. Regenerate the Rust reference if the offline crates are present. It must equal the tracked files.
8. Report every check that did not run. Do not edit `ODIN-PARITY.md`.

### Checked on the patch before handoff

On a scratch copy in debug mode. The implementer must run them again in the checkout.

* Passed: the scripts of `verify:last-markup`, `verify:emaki-rest-markup`, `verify:djot-rest`,
  `verify:djot-constructs`, `verify:markup-styles`, `verify:typeset-latex`, `verify:typeset-full` and
  `verify:check-modes`, the commands of `verify:packages`, the type check, and the safety rules on
  the changed lines.
* `verify:markup`: a time limit cut it off in its last stage, the Rust comparison. All earlier stages
  passed, and that comparison passed with its 179 controls when run alone. It has not passed in one run.
* `verify:typeset`: **not complete**. Its structure, tests, consumer and both replay stages passed. Its
  Lean and oracle stages lacked a helper link of the scratch copy, and a time limit stopped its controls.
  All ten of their source anchors still occur once.
* Not run: `mise run test`, the full task `verify:safety`, and the optimized builds.

## 12. Left open

The `djot.rs` row can be ticked with the intentional differences below and in section 5.
Inline dash and dot runs now follow Rust. The `typeset.rs` row can be ticked for the reviewed
float scope. The 46 command refusals remain intentional.

These stay as they were, and the older designs name most of them:

* Block starters directly after open text (D7), so a row after a caption starts a new table, and a
  `>` after a rule or code in a quote stays visible.
* A style or quote does not cross a label (D9). `"'{}'"`, `x'{%c%}'` and `''x''` keep their old
  quotes.
* A caption after a row inside an item needs indentation to the right of the marker.
* Brackets inside an autolink or an attribute set count as brackets of a label.
* The view shows no alignment from a delimiter line above the first row.
* `` `a \nb` `` drops the blank before the line break.
* A `\caption` inside braces or another environment is refused with its place.
* A page may break between two figures of one float, where LaTeX keeps them together.

## 13. Gekko gaps

No missing primitive: the slice turns text into text and needs no Metal, window or font.

Bukko uses `odin/markup`, `odin/markup_view` and `odin/typeset` of Emaki as they are, so it gets these
forms with its next Emaki pin. Its notes then also show `^ text` without a table as text. One overlap was
seen: Bukko's `odin/latex_symbols` and `odin/latex_math` turn LaTeX commands into Unicode text for
Markdown and Djot, while Emaki's `latex_symbols.odin` and `latex_math.odin` turn them into Typst. The targets
differ, but the lists of command names overlap. A shared table is not part of this slice, and Gekko is not its place.
