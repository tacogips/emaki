# LaTeX structures: what Rust typeset, and what papers need

Slice `emaki-typeset-latex`, rows 198 and 202 of `ODIN-PARITY.md`, follow-up of [emaki-typeset-full](emaki-typeset-full.md) section 13, point 1.
Base `db2e7904`. Status: implemented, corrected after independent review, and verified by `verify:typeset-latex` (sections 13 and 14). The independent gate rerun is pending.
`EV` is `notes/emaki-typeset-latex/evidence` in the run directory. It holds the new corpus rows ready to copy (`rows/`), their generator (`corpus.py`)
and the probes. Rust results below were measured by building the frozen crate offline from the local cargo registry. Typst results come from the pinned
compiler under the package's own profile. No translator code exists yet: "same pixels" compares Rust with Typst text written by hand in the form this design emits.

## 1. Decisions

1. The closed translator stays. Every accepted construct has a fixed Typst template. Everything else is refused with `Unsupported`, its name, line and column.
2. The formula parser stays one forward pass with one stack of frames. Only `\over`, `\choose`, `\limits` and `\nolimits` look back. They insert text at a remembered offset.
3. Figure, table and section numbers of `\ref` are computed by the translator and written as text. No Typst label is emitted, so no document text becomes a label.
4. A link is visible text. The pages are PNG and carry no link, so no `link` element is emitted and nothing can make a request.
5. The unused Typst grammar is not deleted here: the gate refuses deleted files (section 9). The code that LaTeX shares with it is separated.

## 2. The gap in Odin now

| Place | Finding |
|---|---|
| `odin/typeset/math.odin:548` | a bare `{` in a formula is refused, so also `{a \over b}`, `1{,}000`, `{}^{14}C` |
| `math.odin:619` | `\left` and `\right` accept only round brackets |
| `math.odin:423` | 18 commands with one argument; `check breve acute grave dddot ddddot overrightarrow boldsymbol cancel not` and others are missing. An argument needs braces: `\hat x` and `\frac12` are refused, and Rust drew both |
| `math.odin:92` `OPS` | no `[`, `]`, `;`, `~` or `%` comment in a formula, and no `\{`. **`[0,1]` is refused; Rust drew it** |
| `math.odin:517` | **drawn wrongly now:** `(` is emitted as a Typst delimiter, which grows. `(\frac{a}{b})` has large brackets. TeX and Rust keep them small. A half-open interval `(a,b]` is refused as unbalanced |
| `math.odin`, `\|` | drawn with blanks around it, as in Rust. TeX sets none |
| `math.odin`, `\frac{}{b}` | reaches the compiler and fails there without a place |
| `latex.odin:224` | `{`, `\\`, `\label` and `\underline` in text are refused |
| `latex.odin:439` | environments: `itemize enumerate quote abstract`, plus `equation` |
| `latex.odin`, `\section*` | refused |

The missing signs, the growing brackets, the blanks around a bar and the empty argument were found while writing this design. They are part of the slice, because the brief asks for the documents that Rust drew and for nothing drawn wrongly.

### What Rust did with each construct

| Construct | MiTeX output | Verdict |
|---|---|---|
| `cases` | `cases(1 & a, 0 & b)`; a comma in a cell is `\,` | right; the template gives the same pixels in 7 documents |
| `figure`, `table` | `#figure(caption: [...])[...]`, `[h]` skipped, `\centering` dropped | right for a figure with its caption below. **Wrong:** `table` is called "Figure"; a figure without a caption takes a number; a caption above is drawn below |
| `\over`, `\choose` | `frac(a, b)`, `binom(a, b)` over the whole group | right. Two in one group are nested by Rust; TeX calls that an error, so it is refused |
| `\limits`, `\nolimits` | `limits(x)`, `scripts(x)` around the previous atom | right |
| `{...}` | braces dropped, `{}` is `zws` | right for `{b+c}`. **Wrong** for `a{+}b`, `1{,}000` (spaced) and for scripts on a tall group |
| accents | `caron breve acute grave dot.triple dot.quad arrow arrow.l` | right |
| `\\` in text | `\ ` | right |
| `\section*{A}`, `\underline{u}` | a heading `*`; the literal text `underline[u]` | wrong, both are authored here |

## 3. User journey

A reader opens a paper or a note with a system of equations, a matrix and a table with a Japanese caption. They see the page instead of its source. If one construct is
not supported, the host still shows the source, and `Detail` names it, for example `\multicolumn`, line 12, column 3.

## 4. Invariants

- **L1** Accepted LaTeX has the pixels of its hand-written Typst equivalent; where Rust was right, the pixels of Rust.
- **L2** A construct outside section 6 is refused with its name and place. It is never dropped silently. The exceptions draw nothing in TeX either:
  `\centering` in a float, the position list `[h]`, `\label`, `\nonumber`, `\notag`. The target of `\href` is also not shown, as in a printed page.
- **L3** `Emitter.work` is at most `3120 * (n + 64)` for `n` source bytes. It is the sum of two parts:
  - *Look-ahead, `520 * n`:* at most 8 passes over the source at each of 65 levels (`MAX_NEST` and the outermost).
  - *Insertions, `2600 * n`:* a formula has at most 65 levels of segments. At one level the segments do not overlap and each takes one `\over` or `\choose`; the atoms do not overlap either, and each takes one
    `\limits` or `\nolimits`, because a wrapped atom cannot be wrapped again. So one level moves each output byte at most twice. The densest token is `|`, one byte that becomes 20 with its separator. `2 * 65 * 20 = 2600`.
    All insertions together also move at most `130 * MAX_EMIT` bytes, whatever `n` is.
  - The 64 covers the fixed text around a formula. `resolve_refs` copies the output once more, at most `MAX_EMIT` bytes, and is not part of `work`.
  Sorting labels adds `k log k` comparisons for `k` labels, each stopped by the 256-byte limit on a name.
- **L4** Nesting is at most `MAX_NEST` (64) formula frames, and separately 64 text spans, groups and environments; lists stay at 8. Level 65 is refused at its opener.
  Each formula template compiles at 64 levels. The compiler has its own limit on text: 20 nested `quote` environments already give `Compile_Error` without a place, today and after this slice.
- **L5** Source text reaches the compiler only through `put_literal`, single letters, digits and table entries, as now.
- **L6** Output stays within `MAX_EMIT` and `MAX_NODES`. Every insertion is charged before it happens.
- **L7** A number written for `\ref` is the number Typst draws at the target.
- The confinement, `render`, `render_cached`, `Detail` and the cache do not change. No corpus document outside the 18 of section 8 changes.

**Lean and Quint:** nothing new. No state machine, limit or shared arithmetic changes, so `typeset.qnt`, the Lean limits and their replays must pass unchanged.
The stack discipline is local to one call and is covered by boundary tests.

## 5. Package boundary and files

Only `odin/typeset` and `tests/typeset_full` change, plus `mise.toml`, `ODIN-PARITY.md` and this document. No import is added. **The public API does not change.**

| File in `odin/typeset` | Content |
|---|---|
| `inline.odin` new | `Span_Kind`, `Para`, `para_init`, `inl_lit`, `inl_open`, `inl_close`, `inl_math`, `inl_done`, `para_width`, `para_node`, moved from `typst.odin`; new span `.Underline`. `inl_toggle` stays |
| `latex_math.odin` new | everything LaTeX from `math.odin`: `LFrame`, tables, `latex_symbol`, `text_argument`, `latex_math`; then section 6.1 |
| `latex_float.odin` new | figure, table, tabular |
| `latex_refs.odin` new | labels and references |
| `latex.odin` | text commands, blocks, routing. Helpers used by the new files lose `(private = "file")` |
| `math.odin` | the sink; new token kinds and `math_insert` |
| `emit.odin` | `insert_at`, `work`, the label and reference lists |
| `latex_test.odin` new | unit tests of section 8 |
| `grammar_test.odin`, `check.py`, `design.md` | changed expectations, file and test counts, a pointer to this design |

Each file stays below 1,000 lines.

### Ownership and failure

- `Emitter` owns two more dynamic arrays, `labels` and `refs`, in its allocator. `emitter_destroy` frees them. Their `name` fields are slices of the request body, which outlives the emitter.
  Add `// lifetime:` to both.
- Every `append` and insertion checks its error and ends in `oom`, never in a partial page. The number of a label is stored by value (`[3]int` and a count).
- `resolve_refs` builds the new body in a fresh array, then swaps and frees the old one. On failure the old one stays owned by the emitter.
- No thread, process, callback or new resource.

## 6. Translation

### 6.1 Formulas

**Sink** (`math_tok`). New kinds: `Open_Text` (writes the given opener, pushes a `Call` frame), `Close_Text` (writes the given closer, pops it) and `Sep` (writes a separator, clears
`have_operand`; refused while a script is pending). The sink also keeps `open_at[depth]`, the output offset of each opener, and `atom`, the offset of the last complete operand. `atom` is -1
after a separator, an operator other than a prime or `!`, a script, an operand that completed a script, or a wrapped operand.

`insert_at(e, at, s)` checks `fits`, inserts, and adds the moved bytes, `len(e.buf) - at` before the insertion, to `e.work`. Only offsets at or after `at` in the top frame are affected, and the caller resets them.
Label and reference offsets lie before the current formula, so they stay valid.

**Frames.** One `LFrame` per sink frame:

```odin
LKind  :: enum u8 {Num, Den, Sqrt, Group, Arg, Bare, Left, Env}
LFrame :: struct {
	kind:   LKind,
	env:    Math_Env, // of an Env frame
	one:    bool, // the argument is one token without braces
	infix:  bool, // \over or \choose was used in this segment
	styled: bool, // \displaystyle or \textstyle is open in this segment
	amps:   int, // `&` in this row
	row:    bool, // a `\\` was read and its separator is not written yet
	at:     int, // source offset of the opener, for a refusal
	seg:    int, // output offset where the segment starts
	tokens: int, // m.tokens at that point
}
```

The formula itself is a segment too, held in a value beside the stack. A **segment** is the content of a brace group, a `\left` pair, one cell or the whole formula. Closing it writes `)` if `styled`, then `)` if `infix`.
An empty segment writes `zws` where Typst needs an argument: a group, an argument, a cell of a matrix or of `cases`, an empty `aligned` row.
The denominator after `\over` must not be empty.

| LaTeX | Typst |
|---|---|
| `( ) [ ] ; ,` | `\( \) \[ \] \; \,` as `.Symbol`. They need no partner |
| `~`, `\{ \} \$ \% \# \& \_` | `space.nobreak`, `\{ \} \$ % \# \& \_` |
| `\|`, `\lvert \rvert \vert` | `class("normal", \|)` for the single bar. Write it in one helper, `latex_sign`, which also serves the generated table |
| `\\|`, `\lVert \rVert \Vert` | `class("normal", \|\|)` |
| `% ...` to the line end | skipped |
| `{x}` / `{}` | `class("normal", x)` / `zws` |
| `a \over b`, `a \choose b` | insert `frac(` or `binom(` before the first token of the segment, write `,`, set `infix`. The offset is `seg`, or `seg + 1` if a blank stands there: the sink writes the blank between two tokens only with the second one, and the call must stay behind it |
| `x\limits`, `x\nolimits` | insert `limits(` or `scripts(` at `atom`, write `)`. Refused if `atom` is -1 |
| `\displaystyle`, `\textstyle` | `display(`, `inline(` up to the end of the segment. A second one, or `\over` after it, is refused |
| `\frac \dfrac \tfrac \binom` | `frac(a, b)`, `display(frac(a, b))`, `inline(frac(a, b))`, `binom(a, b)`. The closer is a property of the frame |
| `\operatorname{w}`, with `*` | `op("w")`, with `, limits: #true`. The argument is ASCII letters, digits, `-` and `\,`; the last becomes ` thin ` between two strings. Else refused at the command |
| `\langle \rangle` | `chevron.l chevron.r` |
| `\label{x}`, `\nonumber`, `\notag` | nothing |

*New one-argument commands:* `check`, `v`, `widecheck`→`caron`; `breve`, `u`→`breve`; `acute`, `grave`; `dddot`→`dot.triple`; `ddddot`→`dot.quad`; `H`→`acute.double`; `r`→`circle`;
`overrightarrow`→`arrow`; `overleftarrow`→`arrow.l`; `boldsymbol bm bold pmb`→`bold`; `Bbb`→`bb`; `mathnormal`→`italic`; `cancel`, `not`→`cancel`.

*New names, all drawn by Rust:* `implies` and `Longrightarrow` `==>`, `impliedby` and `Longleftarrow` `<==`, `gets` and `leftarrow` `<-`, `leftrightarrow` `<->`, `Leftrightarrow` `<=>`,
`longrightarrow` `-->`, `longleftarrow` `<--`, `longleftrightarrow` `<-->`, `Longleftrightarrow` `<==>`, `mapsto` `|->`, `coloneqq` `:=`, `lbrace rbrace` `\{ \}`. Emit them as `.Symbol`.

*Arguments without braces.* For a one-argument command, `\frac` and its relatives, `\binom` and `\sqrt`, the argument may be one token: a letter, one digit, or a command that is a plain symbol or operator.
The frame has `one` set and closes after that token by the same procedure as `}`. Anything else, or the end, is refused **at the command**. `\sqrt[` stays refused at `\sqrt`.

**Delimiters.** `\left D ... \right D` is `lr(D ... D)`. `.` writes nothing. `\middle D` is `mid(D)` and only allowed directly in a `Left` frame. After `\right` the whole is one operand.

| D | Typst |
|---|---|
| `( ) [ ] \{ \} \lbrace \rbrace \lbrack \rbrack` | escaped character |
| `\|`, `\vert \lvert \rvert`; `\\|`, `\Vert \lVert \rVert` | `\|`; `\|\|` |
| `< > \langle \rangle` | `chevron.l`, `chevron.r` |
| `\lfloor \rfloor \lceil \rceil \lgroup \rgroup` | `\⌊ \⌋ \⌈ \⌉ \⟮ \⟯`. Escaped, because Typst pairs the raw signs itself and an opener without a closer swallows the `)` of `lr(` |
| `/`, `\backslash`, `\uparrow \downarrow \updownarrow` and the capital forms | `\/`, `backslash`, `arrow.t arrow.b arrow.t.b`, `arrow.t.double arrow.b.double arrow.t.b.double`; inside `class("opening", …)` after `\left` and `class("closing", …)` after `\right`, else they are set apart. After `\middle` they are refused |

**Raw openers.** Without `\left`, the names `lfloor lceil lgroup lBrace llcorner ulcorner` stay raw signs, as in Rust: escaping them changes pixels that Rust drew. Typst looks for a closer of any
kind and reads every comma, `&` and `)` on the way as content. So each segment counts its open raw signs; a closer (`rfloor rceil rgroup rBrace lrcorner urcorner rmoustache`) takes one away and is
harmless alone. An opener that is still open where its segment ends (`}`, `&`, `\\`, `\middle`, `\right`, `\end`) or at `\over` and `\choose` is refused at that opener; as an argument without braces, at the
command that takes it. Only the end of a formula closes it, when neither `\over` nor a style is open there. `\limits` after a raw sign is refused, as TeX does.

**Environments.**

| Name | Opener, row separator, closer | `&` |
|---|---|---|
| `cases` | `cases(` , `,` , `)` | `&`, at most one in a row |
| `matrix pmatrix bmatrix Bmatrix vmatrix Vmatrix` | `mat(delim: D, ` , `;` , `)` with `D` = `#none "(" "[" "{" "\|" "‖"` | `,`, at most 63 in a row |
| `aligned`, `split` | `mat(delim: #none, row-gap: #0.65em, display(` , `); display(` , `))` | odd ones `&`, even ones `& wide`, at most 63 |
| `align`, `align*`, **only as a block** | nothing, `\`, nothing | as above |

- A `\\` only sets `row`. The separator is written before the next token of that frame, so a last `\\` adds no row. A second `\\` writes the pending one and an empty row.
- `\\` directly followed by `[` or `*` is refused at `\\`. After a blank, `[` is content, as in amsmath.
- `&` or `\\` when the top frame is not `Env` is refused at that character. `\end{x}` must match the top frame, else it is refused with `\end{x}`.
- A frame left open at the end is refused at its opener. The word for `{` is `{`; for a command, the command.
- `cases` directly in text is accepted as a display formula, as in Rust. Matrices, `aligned` and `split` in text, and `align` inside a formula, are refused.

`\[`, `\(`, `$`, `$$` and `equation` find their end with one helper that skips escapes and comments, so `$\$5$` works.

### 6.2 Text

`latex_inline` takes a place instead of `heading: bool`: `Inline_Place :: enum u8 {Body, Heading, Caption, Cell, Note}`.

| LaTeX | Result |
|---|---|
| `{x}` | the content of `x`, charged with `enter` |
| `\\` | `#linebreak()`; trailing blanks before the next text are skipped. Only in `Body` and `Note`; refused before `[` or `*`, also after blanks |
| `\underline{x}` | `#underline[...]` |
| `\texttt{x}` | `#raw("x")`. `x` is plain text with `\_ \% \# \& \$ \{ \}`, `~`, and quotes turned as in text; blanks become one. Any other command, a brace, `$` or an unescaped special is refused at its place |
| `\url{u}` | `#raw("u")` with `u` as written; `\% \# \_ \&` lose their backslash. Braces balance. A blank, a control character or another backslash refuses at `\url` |
| `\href{u}{x}` | `u` is checked as for `\url`, then only `x` is drawn |
| `\footnote{x}` | `#footnote[...]` with place `Note`. Only in `Body`, also inside list items and quotes; elsewhere refused at `\footnote` |
| `\label{n}` | no output. The blanks after it are skipped if the last thing written to the paragraph is a blank, or if nothing is written yet, as after `\section{A}\label{s}` and a line end |
| `\ref{n}` | recorded, section 6.4. It adds 17 to `Para.chars`, the longest number (three of 5 digits and two dots) |
| `\section*{x}`, also for the two lower levels | `#heading(level: N, numbering: none)[...]` |

`Para` gets one field for the rule of `\label`, `blank: bool`: true at the start and after a literal that ends in a blank or a line end, false after any other output. Opening or closing a span does not change it.
Because `\ref` counts as characters, `\section{\ref{a}}` is not refused as an empty heading; `\section{\label{a}}` still is. The 17 changes no page, because `translate_latex` uses no length estimate.

`bare_math` returns false if the body contains `\url`, `\href`, `\texttt`, `\footnote`, `\ref`, `\label` or `\underline`: an underscore in a link is not a formula.

### 6.3 Figures and tables

`figure` and `table`, with an optional `[...]` of letters and `!`, give

```
#figure(kind: image, supplement: [Figure], caption: [C])[
BODY
]
```

`table` uses `kind: table, supplement: [Table]`. Without a caption, `numbering: none` replaces `caption`, so no number is used up (Rust's pixels, except for later numbers).
The captions use `figure.caption(position: top, [C])` if the float starts with a caption and content follows the last caption. Blanks, `\centering` and `\label` do not count as content. A float with several captions, or with content on both sides of its caption, becomes one figure for each caption in source order. With bottom captions, content after the last caption goes in a figure without a number. See [the later design](emaki-last-markup.md).
A scan finds each `\caption` of the body at brace and environment depth 0. The parts before and after it go through `parse_blocks`, where `\centering` is accepted at a block start inside a float only. A float inside a float is refused.

`\begin{tabular}{SPEC}` is a block, also inside a paragraph, where it starts on its own line:

```
#table(columns: N, align: (left, center,), stroke: none, table.vline(x: 0, stroke: 0.5pt), table.hline(stroke: 0.5pt), [a], [b], )
```

- `SPEC` is `l c r |` and blanks, 1 to 64 columns. `||` and any other character are refused at that character. A missing list is refused at `\begin{tabular}`.
- `\hline`, `\midrule` 0.5 pt, `\toprule`, `\bottomrule` 1 pt, only at the start of a row. Two in a row are refused at the second.
- A splitter over the body finds `&` and `\\` at depth 0. It skips escapes, comments, brace groups, formulas and `\begin`…`\end`, so a matrix in a cell works. Cells are trimmed and use place `Cell`.
- Short rows are filled with `[]`, else a later line would move. An extra `&` is refused at that `&`. A last `\\` adds no row. A table without a cell is refused.
- `\multicolumn`, `\cline`, `p{}`, `@{}` and a `tabular` in a cell are refused by name.

### 6.4 Labels and references

`Emitter.target` is what `\label` names now: a section with its counters, a float with its number, or nothing. A numbered heading sets it **before** its argument is read. A caption sets it for the rest of its float, and the float restores the outer value.
A formula, a list, and a float before its caption set it to nothing. `\section*` does not change it. The counters are those of `article`: 1, 1.1, 1.1.1, and one each for figures and tables, stepped by a caption.

`\ref{n}` appends `{name, output offset}`. After a complete translation, and before the page size is chosen, `resolve_refs`:

1. returns at once without references, so other documents keep their bytes;
2. sorts the labels by name and finds each reference by binary search;
3. refuses at `\ref` if the name is unknown, defined twice, names nothing countable, or names a section while some numbered heading stands before the first `\section` (Typst and TeX number that differently);
4. copies the body once with `#"1.1"` inserted at each offset. If a section is named, `#set heading(numbering: "1.1")` and a line end go first.

A name is 1 to 256 bytes without braces, backslash, `%`, `$`, `#`, `&`, `~` or a line end.
`\ref` in a formula or in `\text` is refused. References to equations are refused, because equations carry no number here or in Rust.

## 7. Task

```toml
[tasks."verify:typeset-latex"]
description = "Compare every LaTeX structure, alone, nested and wrong, with Rust or hand-written Typst pages, prove the work and nesting bounds, and run the mutation controls"
depends = ["builds:prepare", "build:port-raven"]
run = '''
set -eu
root=$(python3 -B scripts/odin_paths.py)
ODIN_BUILD_ROOT=$(dirname "$root")
export ODIN_BUILD_ROOT
mise exec typst@0.15.1 -- .raven/raven builds run -- python -B tests/typeset_full/latex_check.py
'''
```

Add `"verify:typeset-latex"` to `[tasks.test] depends`.

`latex_check.py` imports `check.py` for `Env`, `rows`, `judge`, `build_tests`, `control` and `run`. Give `control` the mutant list and `build_tests` its test names as they are now; do not copy code. It:

1. takes modes from `check_modes`, makes a private directory under the build root and removes it at the end;
2. reads `constructs.tsv`, one line per construct: name, a document alone, nested, wrong, and Japanese or `-`. It fails if a file is missing, if a "wrong" document is not `refused`, if another one is, or if a construct of section 6 has no line;
3. renders all `.tex` rows of `expected.tsv` and compares pages, reasons and places;
4. runs all tests of `latex_test.odin`;
5. runs the controls below, at most 3 at once.

It fails when fewer than 160 LaTeX documents ran or fewer than 110 gave pages. No window, no network.

## 8. Tests

### Corpus

`EV/rows` holds 100 new documents: 38 `rust` with digests from the frozen crate, 26 `authored` and 36 `refused`. 18 present rows change from `refused`: `cases figure limits newline over` to `rust`,
`align aligned binom displaystyle footnote href pmatrix ref section_star tabular texttt underline url` to `authored`. That makes 171 LaTeX documents, 119 with pages. The 16 others that are refused today stay refused at the same place.

The authored files are hand-written Typst, in its own notation where one exists (`a / b`, `mat(1, 2; 3, 4)`, `*b*`, `` `code` ``). For a nested `aligned` no other notation exists, so that file repeats the template;
its alignment was judged by eye and the same rows as `align` are compared with plain `$ a &= b \ c &= d $`.

If a `rust` row differs after the implementation, look at both pages. Repair the translator, or change the row to `authored` and write the cause here. Never copy the Odin output into an expectation.

### Unit tests, `latex_test.odin`

| Test | Checks |
|---|---|
| `templates_are_exact` | the emitted Typst for one input per row of the tables in section 6, written by hand; also `\section{A}\label{s}` before a line of text (no leading `#" "`), `x \label{a} \label{b} y` (one blank) and `\section{\ref{a}}\label{a}` (accepted) |
| `all_delimiters_are_accepted` | every delimiter as left, right and, where allowed, middle; a table entry missing here fails |
| `refusals_name_the_place` | body, line, column and word, with Japanese and line breaks before the fault |
| `nesting_is_bounded_at_64` | 64 accepted and 65 refused for each frame kind and mixed; the same for text groups |
| `columns_and_names_are_bounded` | 64 and 65 columns, 256 and 257 bytes |
| `work_is_linear_on_hostile_input` | `Emitter.work <= 3120 * (n + 64)` at 16, 32 and 64 KiB for: open braces, `{a\over b}` nested and repeated, `x\limits`, unclosed `\begin`, `\\` and `&` runs, items, `$` runs, comment lines, labels with equal prefixes, a 64-column table of empty rows, and the two dense shapes below. Each is accepted or refused, never both, and output stays below `MAX_EMIT` |
| `every_allocation_failure_is_clean` | a document with a float, a table and references, with the allocator failing at the first, second and every later request |
| `references_do_not_touch_other_documents` | without `\ref` the bytes are those before `resolve_refs` |

The dense shapes have 63 nested groups around a run of `|`: `{ … {||…||\over 1} … \over 1}`, and the same with `\limits` after every group. They are the worst case of L3 for insertions.

| Shape with 1,000 bars | `n` | Moved bytes, at least | `520 * (n + 64)` | `3120 * (n + 64)` |
|---|---|---|---|---|
| `\over` | 1,567 | 1,259,937 | 848,120 | 5,088,720 |
| `\over` and `\limits` | 2,008 | 2,519,874 | 1,077,440 | 6,464,640 |

Run both with 1,000 bars and at the three sizes. With 1,000 bars and at 16 and 32 KiB `parse_latex` must accept them (the test calls it directly, no compiler runs), `work` must be **more** than `520 * (n + 64)` (this shows that moves are counted), and the output of the formula at most `20 * n + 64` bytes.
At 64 KiB the output passes `MAX_EMIT` and they must be refused.

`e.work` counts bytes read by every look-ahead helper and bytes moved by insertions. It is a plain integer and is not enforced in production.

`grammar_test.odin`: `{x}`, `\begin{tabular}{c}x\end{tabular}` (LaTeX) and `\left[ x \right]`, `{x}`, `()(`, `\frac{1,2}{3}`, `\frac12` (formula) move from the refusals to exact expectations. All other refusals stay.

### Mutation controls

Each on a copy; each must break its row. The implementation must contain the old text exactly once.

| Name | Change | Detected by |
|---|---|---|
| `over` | in the infix table `{"over", "frac("}` → `{"over", "binom("}` | `over_plain.tex` |
| `seam` | the infix insertion stays before the first token's separator | `over_rows.tex` |
| `raw-opener` | a raw opening delimiter does not increase the segment's count | `floor_cell.tex` |
| `limits` | `{"limits", "limits("}` → `{"limits", "scripts("}` | `limits_all.tex` |
| `group` | `BARE_OPEN :: "class(\"normal\", "` → `"class(\"binary\", "` | `group_sign.tex` |
| `paren` | `{"(", "\\("}` → `{"(", "("}` | `paren_tall.tex` |
| `row` | `MATRIX_ROW :: ";"` → `","` | `pmatrix.tex` |
| `pairs` | `PAIR_GAP :: "& wide"` → `"&"` | `align_pairs.tex` |
| `padding` | the loop that fills short rows never runs | `tabular_ja.tex` |
| `columns` | the check of an extra `&` never refuses | `tabular_wide.tex` |
| `caption` | `position: top` → `position: bottom` | `fig_top.tex` |
| `table-kind` | the `table` float uses the values of `figure` | `table_cap.tex` |
| `numbering` | `HEADING_NUMBERS` becomes empty | `ref_numbers.tex` |
| `duplicate` | the check for a second definition never refuses | `ref_double.tex` |
| `footnote` | the place check of `\footnote` never refuses | `footnote_head.tex` |

`check.py` keeps its controls. `phi` and `slash-fraction` now name `latex_math.odin`.

## 9. The closed Typst grammar

Nothing in production uses it. `typst_input` serves the Typst syntaxes (`run.odin:367`). `parse_typst`, `typst_math`, `document.odin`, `plan_layout`, `translate` and the Typst cases of `parse_body` are reached only from
`grammar_test.odin`, `document_test.odin`, `tests/grammar` and the controls in `odin/typeset/check.py`. No other package of this repository names them.

The brief asks for deletion, but the gate rejects deleted tracked files unless the operator lists their exact paths, and this slice has no such list. Emptying files to get past that rule would be worse than keeping them.
So this slice only makes the later deletion mechanical, by moving shared code to `inline.odin` and `latex_math.odin`. To delete, the operator allows:
`odin/typeset/typst.odin`, `document.odin`, `document_test.odin`, `document-grammar.md`, `document-integration.md`, `grammar.qnt` and `tests/grammar/grammar_replay_test.odin`.
That change also removes the Typst parts of `math.odin`, `run.odin`, `layout.odin` and `grammar_test.odin`, and the grammar stages, files and counts of `check.py`.

## 10. Gekko gaps

None. The slice is text to text. Nothing new is duplicated between Emaki and Bukko.

## 11. Left open

1. `\sqrt[n]`, `\overbrace`, `\underbrace`, `\overset`, `\substack`, `\bigl` and relatives, `\mathring`, `\mbox`, `array`, `gather`, `smallmatrix`, `rcases`, `alignat`.
2. `\multicolumn`, `\cline`, `p{}`, `@{}`, `\\[2pt]`, `figure*`, `center`, `\includegraphics`, `\cite`, `\paragraph`, `verbatim`.
3. Equation numbers, `\eqref`, `\tag`, `\pageref`.
4. Small differences of spacing: a sign right after `&` is set as a prefix (`+c`); `\lfloor … \rfloor` without `\left` grows, as in Rust.
5. Deleting the closed grammar (section 9).
6. A reference in a printed page has no link, because the pages are pictures.

## 12. Implementation steps

1. Read `odin-coding`, the safety guide and sections 4 to 8. After every edit run the type check of the brief.
2. Copy `EV/rows/corpus` and `EV/rows/authored` into `tests/typeset_full`. Merge `EV/rows/expected.tsv` (new rows, and replace the 18 old ones) and `EV/rows/rust-digests.tsv` (the 18 have digests or `-` already). Keep both files sorted as they are.
3. Move code without changing it: `inline.odin`, `latex_math.odin`. Update the two mutant paths and `REQUIRED_FILES`. Run the tests of `grammar_test.odin` once: same results.
4. `insert_at`, `work`, the new sink kinds, `open_at`, `atom`. The Typst front end must emit the same text as before.
5. Replace the frame stack by `LFrame`. In this order, each with its tests and rows: literal signs and comments; `cases`; bare groups; `\over`, `\choose`; `\limits`; accents and one-token arguments; matrices; `aligned`, `split`, `align`; `\left`, `\right`, `\middle`; `\binom`, `\dfrac`, `\tfrac`, `\operatorname`, styles, `\langle`.
6. Text: `Inline_Place`, groups, `\\`, `\underline`, `\section*`, `\texttt`, `\url`, `\href`, `\footnote`, the change in `bare_math`.
7. `latex_float.odin`: floats, then `tabular`.
8. `latex_refs.odin`: labels, targets, `resolve_refs`, called at the end of `parse_latex`.
9. `latex_test.odin`, `constructs.tsv`, `latex_check.py`, the task and its dependency. Set `TESTS_PER_FILE`.
10. If a construct does not work cleanly, refuse it, move its rows to `refused`, and add it to section 11. Do not weaken a row.
11. Run `verify:typeset-latex`, `verify:typeset-full`, `verify:typeset`, `verify:packages`, `verify:suite-tasks`, `verify:check-modes`, `verify:safety`, and the safety check with `--base db2e7904`.
12. `ODIN-PARITY.md`, rows 198 and 202: the measured numbers of documents, those equal to Rust and those authored; that the Rust drawings named wrong in section 2 are corrected on purpose; the open list of section 11.
    Row 202 names `cases`, `figure`, `\over`, `\limits`, `\\`, `\section*` and `\underline` as done, and keeps `#`, `_` in text and an unclosed group as refused, because TeX refuses them too. Update section 13 of the earlier design with a pointer here.

## 13. Changes after the review

1. **L3 was false** (P1, confirmed). `520 * (n + 64)` counted insertions as if the output were as long as the source. The two shapes of section 8 are within every limit of the translator and move more. L3 is now derived from both parts, and the test holds the shapes.
   The review proposes `3200`; `3120` is the sum of the two parts without a margin. The algorithm does not change.
2. `\label` at the start of a paragraph would have left a blank before the text (note, confirmed: `latex_inline` writes `#" "` for a line end). Section 6.2 has the rule and its field.
3. `\section{\ref{a}}` would have been refused as empty (note, confirmed: `emit_heading` tests `chars` and `extra`). `\ref` now counts as characters.
4. **`\over` and `\choose` stuck to the token before them** (P1 of the final review, confirmed). Section 6.1 put the insertion at `seg`, which lies before the blank of the first token: `chevron.lfrac(`, `\frac(`, `& widefrac(`. The rule is corrected there.
5. **An unpaired raw delimiter broke the page or drew it wrongly** (found while checking point 4). `\left\lfloor x \right.` and `\middle\lfloor` ended in `Compile_Error`; `\begin{pmatrix}\lfloor a & b \rfloor\end{pmatrix}` drew one cell instead of two.
   The delimiter table is corrected and section 6.1 has the rule for raw openers.

## 14. Implementation

`mise run --jobs 2 verify:typeset-latex` passed for 204 LaTeX documents. It checked 136 with pages (74 equal to Rust by pixels and 62 equal to hand-written Typst), 68 refusals with their reason and location, eight unit tests, and 15 mutation controls.
The closed Typst grammar was not deleted (section 9).

Differences from the design:

1. `LFrame` has no `one` field: a one-token argument is read and its frame closed at once. It has fields for the places and marks of `\over`, the styles and `\left`.
2. A paragraph that writes nothing, as one of labels only, is no paragraph. Otherwise `\label` beside a display formula would change the page width.
3. A formula records its labels without a target, so `Emitter.target` does not change for it.
4. The search for the end of a formula inside a paragraph or a table cell is given up after it failed once, and the scan of an address stops at what no address holds.
   Without this, runs of `\(` or `\url{` took quadratic time. `work_is_linear_on_hostile_input` holds these shapes; before the change it measured up to 1.07e9 bytes at 64 KiB.
5. Spaces before the `[...]` of a float are skipped, so that `[h]` is not drawn.
6. Corpus: 25 documents beyond the 171 of section 8, for `constructs.tsv` and for control `padding`. `tabular_ja` has its short row last, where the missing cells cannot be seen; the control uses `tabular_short`.
7. Control `paren` unescapes both brackets. With `(` alone there is no pair, and the page does not change.
8. The review fixes add eight corpus documents. Five compare infix placement and explicit floor delimiter rendering by pixels. Three check the refusal location when a raw floor opener crosses a math boundary. The new unit rows failed before the fixes and passed afterward.

