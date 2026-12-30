# Raw inline, braced emphasis, D10 and D13 in odin/markup

Design for slice `emaki-djot-rest` (audit slice 12, `ODIN-PARITY.md` row 196), base `2077cb88`.
This step changed no production code and no test. The shared notes directory is
the private notes of this slice,
called NOTES below:

| File | Use |
|---|---|
| `slice.patch` | working prototype of the whole slice except documents: code, tests, model, proofs, task. `git apply --check` accepts it on the base |
| `rest_cases.py`, `blocks.qnt`, `rest.lean` | the main new test files on their own, for reading |
| `rust-reference` | built pinned Rust parser |
| `probe.py` | `TMPDIR=<private dir> python3 -B probe.py DUMP INPUTS` shows Rust (`R`) beside an Odin dump (`O`) |
| `regress.py`, `fuzz.py` | `TMPDIR=<private dir> python3 -B regress.py BASE_DUMP NEW_DUMP blocks\|inline\|headings COUNT SEED` |
| `p1.py` to `p4.py` | about 300 probe inputs |

`DUMP` is a build of `tests/markup_djot/dump` with `-collection:emaki=<tree>/odin`.

## 1. Evidence

* Rust reference: `git show 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-markup/src/djot.rs`
  over `jotdown =0.10.0`, both pinned in `tests/markup_djot`. `rust-reference` reproduces the
  tracked `reference.txt` byte for byte.
* The base passes its own corpus: 198 strict cases, 20 divergences, no leak.
* 161 new strict cases were chosen from the probes. The base fails 139 of them. That is the
  red state to start from. The other 22 guard near misses.

### Gap in the current code

| Construct | Current Odin | Rust |
|---|---|---|
| Raw inline `` `x`{=html} `` | code span and visible `{=html}` ([inline.odin:521](../../odin/markup/inline.odin)) | `x` as plain text |
| `{*a*}`, `{_b_}` | literal: `case '*', '_'` (inline.odin:454) has no braced form | bold, italic |
| Attributes `{.a #b k=v %c%}` | visible, read only after a link or image (`scan_attr`, inline.odin:215 and :435) | hidden after any inline and on a line of their own |
| `[][r]`, `![][r]` | literal: inline.odin:386 requires text | nothing, or an image with an empty alt text |
| Delimiter row with another cell count | ordinary row (`delimiter_follows`, [emit.odin:549](../../odin/markup/emit.odin)) | marks the row above as header and is hidden |
| `\| [a\|b](u) \|`, `\| a \|\| b \|` | the pipe is hidden in the label, `\|\|` makes the row literal (`row_check`, emit.odin:494) | cells split first, an empty cell is a cell |
| `:::` without a class | visible text (`opaque_opener`, [opaque.odin:31](../../odin/markup/opaque.odin)) | transparent container |
| `[A b][]` with `# A b` | address `A b` (`resolve_refs`, [links.odin:202](../../odin/markup/links.odin)) | address `#A-b` |

Consumers: `odin/markup_view` reads tables from the source again, so its delimiter rule must
follow (section 5.6). `odin/markup_cache` and `odin/typeset` use requests, fallback text and
results only and need no change.

## 2. User journey

A reader opens a Djot note made with other tools. It has `{.lead}` above a paragraph,
`{*im*}portant` inside a word, `` `<br>`{=html} ``, a `:::` box, a table whose delimiter row
is one cell short, and `[Setup][]` that points to `# Setup`. The preview shows formatted
content without the syntax. The HTML fragment is plain text and is never interpreted. The
link carries `#Setup`. Anything that is not valid syntax stays exactly as typed.

## 3. Invariants

1. **Strict parity.** Every strict case equals the frozen Rust record. All 218 old Rust records
   stay byte identical. Of the old Odin records only `d10_attribute`, `d10_unequal_delimiter`,
   `d10_empty_reference` and `d13_heading_reference` change, to the Rust value.
2. **Raw content is inert.** Raw inline becomes ordinary text in the inherited style. It never
   creates a request, link, image target, code style or marker. A writer therefore cannot pass
   it on as active content, because nothing in the public result tells it apart from prose.
3. **Hidden bytes are syntax.** A set is hidden only if the whole recognizer accepts it. An
   invalid or unclosed set stays visible. The existing D8 rule after links is the exception.
4. **Positions.** A run covers the source bytes of its content, a raw run also its backticks and
   suffix. A paragraph, code, rule, typeset block or nested heading that directly follows
   attribute lines starts at the first of them, as in Rust. Other blocks keep their own line.
5. **Divs.** Open fence lengths strictly decrease inwards within one quote depth. A bare colon
   run closes the outermost open div that is not longer. A div ends with its quote or item.
6. **Identifiers.** Identifiers are unique in source order. A definition wins over a heading.
   The last heading with the label's text wins over earlier ones.
7. **Bounds.** Section 6. Limit failures return `Depth_Limit` or `Output_Limit` and no document.

## 4. Package boundary and public API

Everything stays in `emaki:markup`, which imports only `base:` and `core:`. The only addition
that other packages can see is the recognizer, for the proof oracle:

```odin
Attr_State :: enum u8 {Start, Space, Comment, Name_First, Name, Key, Value_First, Quoted, Escape, Rest, Done, Invalid}

// One step of the recognizer. Done and Invalid are final.
attr_step :: proc "contextless" (s: Attr_State, c: u8) -> Attr_State
```

`parse`, `Block`, `Run`, `Style_Flag`, `Limits`, `Error` and all accessors stay unchanged.
Braced forms use the existing `.Bold` and `.Italic`. There is no `Block.id`, because the Rust
crate exposes none. There is no raw flag, for invariant 2.

**Ownership.** `Parser` owns the new arrays (`divs`, `heads`, `words`, `slug`, `ids`) and
`parser_destroy` frees them. The keys of the identifier map are slices of `ids`, which is
reserved once at its final size and must not grow. `Heading.label` points into `words`, which
is final when `name_headings` runs. An address `#id` is built for the first reference to its
heading, charged to `cooked_bytes`, copied into a document chunk and shared by later
references. It lives until `destroy`.

**Failure.** Each append goes through `push` or a reserved buffer, and `reserve` and `make`
results are checked. An allocation failure gives `Out_Of_Memory`, no document and no leak.

## 5. Behavior

### 5.1 Attribute sets (`attributes.odin`)

`attr_step` mirrors the jotdown validator. A set starts with `{`. It holds `.name`, `#name`,
`key=name`, `key="text"`, `%comment%` and whitespace. Names use ASCII letters, digits, `:`,
`_` and `-`. After a class or id needs whitespace or `}`, so `{.b.c}` is invalid. A comment may end
at `}`. A quoted value may hold braces, line breaks and `\"`.

* `attr_sets(p, s, from) -> (end, empty)` takes all adjacent valid sets. `empty` means that no
  set holds an element.
* Inline: valid sets are hidden wherever a `{` token is read. `[text]{.a}` drops the brackets.
  `[text]{}` stays literal, `![a]{.b}` shows `!a`.
* After a link or image, valid sets are tried first, then the old `scan_attr` path (D8).
* A line that is exactly one set, where no paragraph text is open (`attributes_line`), ends the
  open block, closes items to its left and waits in `Parser.attrs` for the next block. In open
  text the line is a soft break and a hidden set.
* `attr_start(p, qd, lo, line)` gives the start of the next block. It applies while the quote
  depth is equal and only one line after the last set. A top-level heading keeps its own line.
* The last `#x` or `id=x` is kept for the next heading. It survives definitions, container
  entry and a directly following second heading. A blank line, an ended container or any other
  block drops it (`forget_id`).

### 5.2 Classless divs (`divs.odin`)

`Parser.divs` is a stack of `Div {cnt, qd, frames, marker, indent}`. In `process_line`, before the
opaque openers, a line of three or more colons and nothing else goes to `div_fence`:

1. `settle_divs` drops divs whose quote or item is over.
2. If `closing_div` finds one, the line closes it and everything inside it.
3. Otherwise, if paragraph text is open, the line is text.
4. Otherwise it opens a div. A new div counts toward `limits.depth`.

`container_depth(p, qd) = frames + qd + divs` replaces `len(p.frames) + qd` at every place
that computes a container depth. A definition's continuation lines stop at `div_indent` and at
a line that closes a div. The existing typed and unknown-class divs keep their opaque rule (D1).

### 5.3 Table rows (`rows.odin`)

`tokenize` splits a row at pipes outside code spans and escapes and then calls
`tokenize_span` for each cell, with `Parser.scan_hi` as the end that every helper respects.
Delimiter stacks are cleared per cell. Pending quotes are kept, because Rust pairs them across
cells. If a code span stays open the row keeps today's literal form (D8). An empty cell shows
nothing and keeps its separator. A line of delimiter cells marks the row above in the same quote
depth, whatever its count. Without a row above it is hidden.

### 5.4 Raw and braced forms (`raw.odin`, `inline.odin`)

* `raw_suffix(p, i)`: directly after a closed code or math token, `{=name}` with a nonempty name
  without whitespace or braces turns that token into `.Raw`. `emit_raw` adds its content in the
  current style and keeps line breaks. Dollar signs of math are dropped.
* `Open_Kind` gets `Braced_Star` and `Braced_Under`. `*}` and `_}` are always closing tokens and
  never plain closers. Inner spaces are allowed.
* `opener_of(p, kind, at)` returns -1 when nothing, or only sets without an element, lies between
  opener and closer. Every closer uses it, so `*{}*b*` gives `*` and bold `b`.
* An opener is pushed only if a closer of its kind exists at or after the next byte
  (`closers[kind] >= i + 2`).

### 5.5 Heading references (`headings.odin`)

`record_heading` runs after a heading group is tokenized and stores its plain words and its
identifier stem. Smart punctuation, quotes, `:symbol:`, footnote references, `\ ` and hard breaks
add nothing. Code, math, raw and autolink content count. A soft break is a space. The stem drops
ASCII punctuation except `-` and `_`, turns whitespace runs into `-` and loses trailing `-`.

`name_headings` runs in `freeze`, only if a reference has no definition. A free stem is the
identifier. A taken one gets the least free `-n` from a cursor kept per name. An empty one
becomes `s-1`, `s-2` and so on. A heading with an explicit id still takes its generated name.
`heading_url(p, label)` finds the last heading with equal text. Its address is `#` and the
explicit id, or the generated one. An explicit id loses the backslash of its escapes.

### 5.6 Table view

In `odin/markup_view/table.odin` remove the rule `len(aligns) - first == count` and the `count`
parameter of `read_delimiter`. The alignment loop already accepts a list that is shorter or longer than
the row. `raw_cell` already splits at every pipe outside code and escapes.

## 6. Work bound

`scan_steps + probes <= 8 * bytes` for every tested text, with the worst measured at 5.5
(`[a]{a="` and a line break). Doubling the text doubles the count. The parts:

* Attribute scans are the only new ones that can overlap. A rejected set is scanned again from
  its next brace. `live_scans_le_three` proves that at most three scans with different starts are
  alive at any byte. Each start is scanned at most twice, once from a bracket or an earlier set and once from
  the main loop, so these scans cost at most six steps per byte.
  The check whether a whole line is one set adds one.
* The raw suffix scan stops at a brace. Cell splitting, `last_closers` and heading words read
  each byte once.
* Numbering: `search_spec` proves that every skipped number is paid by a taken one. A taken
  identifier `x-n` belongs to one name, so there are at most two tries per heading.
* Not in the counters: `opener_of` walks at most `limits.depth` entries for each delimiter, as
  today. Divs per quote depth are bounded by the same limit. Sorting headings costs
  `h log h` comparisons and lookup `r log h`, each bounded by the shorter text.

Openers without a later closer never use depth. More than 64 openers that still have a closer
ahead fail with `Depth_Limit`, as `{+` does today. This now also holds for `{*` and `{_`,
which were literal before. `{*{}*}` repeated 65 times in one paragraph is such a text.

## 7. Lean and Quint

**Lean.** Append NOTES`/rest.lean` to the namespace of `proofs/Verified.lean`. Raven accepts the
result (axioms `propext`, `Classical.choice`, `Quot.sound` only). Main theorems:
`attrStep_apart`, `live_scans_le_three` and `search_spec`. The first attempt used only "two scans
are never in the same zone" and is false for an arbitrary pair of states: an escaped quote and the first
quote of a value would meet. The backslash has already ended every outside scan, and the invariant now says so.

The new oracle family `attr STATE BYTE NEXT` is the complete table of 12 states by 256 bytes. The
oracle requires all 3072 rows, so the proved definition equals `attr_step`. The numbering loop is
private. It is tied by `heading_numbers_are_the_least_free` and the `identifiers` cases, not by
the oracle.

**Quint.** The div stack, waiting attribute position and waiting id are state across lines, so they get
`odin/markup/blocks.qnt`: 11 line tokens, depth limit 3, seven directed tests, one invariant
`safe` and six witnesses. `odin/markup/blocks_replay` rebuilds the source from the actions only and
compares the error, each block's kind and line, and the address of an added `[h][]`. The design run
replayed 400 random traces (16,400 states) without a difference. `markup.qnt` does not change: its
only bare `:::` lines are orphaned closers, and its replay still passes.

## 8. Files

| File | Change |
|---|---|
| `odin/markup/{attributes,divs,rows,raw,headings}.odin` (new) | sections 5.1 to 5.5 |
| `odin/markup/{scan,inline,emit,links,opaque}.odin` | hooks into the new files. `scan.odin` ends at 994 lines, `emit.odin` at 946 |
| `odin/markup/blocks.qnt`, `blocks_replay/main.odin` (new) | section 7 |
| `odin/markup/proofs/{Verified,Oracle}.lean`, `oracle/main.odin`, `check.py` | theorems and the `attr` family |
| `odin/markup/{markup,parity,bounds}_test.odin` | ten assertions, section 9 |
| `odin/markup_view/table.odin`, `tests/markup_styles/styles_test.odin` | section 5.6 and four table rows |
| `tests/markup_djot/{cases.py,reference.txt,pins.json}`, `rest_cases.py` (new) | corpus |
| `tests/djot_rest/{check.py,rest_test.odin}` (new) | gate |
| `mise.toml` | section 10 |
| `odin/markup/{design,djot-differential,tests}.md`, `ODIN-PARITY.md` | contract and row |

`tests/djot_constructs` stays unchanged. Its mutation anchors must remain unique exact texts.

## 9. Acceptance tests

**Differential.** Expectations come from the frozen Rust parser. The manifest grows to 363 strict and
24 divergence cases with the families `raw`, `braced`, `attributes`, `divs` and `identifiers`.
D10 and D13 leave `DIVERGENCES`, because each listed ID needs a divergence. Their four cases become
strict. New divergences, with both records written by hand:

| ID | Cases | Reason |
|---|---|---|
| D1 | `d1_note_in_bare_div`, `d1_typst_in_bare_div` | a div with a class is opaque up to its own closer |
| D7 | `d7_div_on_item_line`, `d7_row_on_item_line` | nested starters on a marker line stay visible |
| D8 | `d8_invalid_link_attributes`, `d8_open_code_in_row` | existing link attribute rule, unmatched code opener stays visible |
| D9 | `d9_braced_runs`, `d9_braced_over_bracket` | runs of stars, closers across a bracket |

**Consumer** (`tests/djot_rest/rest_test.odin`, values written by hand from section 5):

1. `raw_is_plain_text_with_positions`: no request, target, link or code style, exact byte spans.
2. `braced_forms_have_flags_and_positions`.
3. `sets_and_divs_keep_positions`.
4. `heading_addresses_are_shared_and_owned`: equal data pointers, valid after the source is overwritten.
5. `heading_numbers_are_the_least_free`: against a naive list of all names.
6. `limits_refuse_exactly`: 8 and 9 levels, and the `cooked_bytes` limit exact and one less.
7. `stray_openers_do_not_exhaust_depth`.
8. `work_is_linear`: 43 hostile units at 20,000 and 40,000 bytes, at most 8 steps per byte.
9. `allocation_failures_leave_nothing`: fails each allocation of a document using every construct.

**Existing assertions that change.** The Rust parser contradicts each old value:

| Test | Input | New value |
|---|---|---|
| `containers_tables` | `` \| `a\|b` \| [x\|y](u) \| c\\\|d \| `` | `P@0:a\|b  \|  [x  \|  y](u)  \|  c\|d` |
| `containers_tables` | `\|\|a\|` | `P@0:a` |
| `opaque_closers_nesting_and_hidden_images` | `:::` then `text` | `P@1:text` |
| `parity_typed_div_closes_at_its_own_fence_length` | orphan after a blank line | no second block |
| `parity_typed_div_orphans_are_bounded_and_adjacent` | two inputs with a spare `:::` | no second block |
| `parity_table_blank_cells` | `\| a \|\|` | `P@0:a  \|  ` |
| `parity_short_table_separators` | `\| a \| b \|` over `\|--\|` | `a:b\|  \|  :\|b:b` |
| `parity_short_table_separators` | `\| a \|` over `> \|-\|` | `a:` |
| `huge_delimiter_runs_are_linear` | a line of colons | no block |

Change no other expectation. If another test fails, compare its input with Rust through `probe.py` first.

**Mutation controls.** Each builds a changed copy that must compile and then fail at the named place:

| Control | File | Fails at |
|---|---|---|
| `raw_keeps_code` | `inline.odin` | `raw_html` style |
| `braced_plain_closer` | `inline.odin` | `braced_empty_set` text |
| `invalid_set_accepted` | `attributes.odin` | `attributes_two_classes` text |
| `first_heading_wins` | `headings.odin` | `identifiers_repeated` address |
| `number_reused` | `headings.odin` | `identifiers_taken_number` address |
| `delimiter_needs_dash` | `rows.odin` | `tables_wide_delimiter` block count |
| `closer_ignores_length` | `divs.odin` | model replay |
| `id_survives_blank` | `scan.odin` | model replay |

## 10. Task

Add before `[tasks."verify:packages"]`, and put `"verify:djot-rest"` after `"verify:djot-constructs"`
in the `depends` list of `[tasks.test]`:

```toml
[tasks."verify:djot-rest"]
description = "Verify raw inline, braced emphasis, attributes, divs and heading references against the frozen Rust reference with a model replay and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
python3 -B tests/djot_rest/check.py "$RAVEN_RUN_DIR/djot-rest"
'''
```

The script opens no window. It takes its modes from `scripts/check_modes.py`. The model searches
run first and then the builds, each in a pool of at most three workers, and it waits for all of them.

## 11. Implementation steps

1. Read sections 3 to 5 and then NOTES`/slice.patch`. The patch is the prototype behind every
   number in this document. Apply it with `git apply`. Review each hunk against section 5 and own the
   result. If the base moved and it does not apply, port the hunks by hand. Do not refactor around them.
2. Run the gate's type check
   (`mise exec -- python3 -B "<run>/typecheck.py" "$PWD" 2077cb88d0ed9005e8467cb235e0fc6be7998ddb prebuild`)
   after this and every later edit.
3. Confirm the frozen side yourself. Restore the base `reference.txt` and `pins.json`, run
   `python3 -B tests/markup_djot/regen.py` and expect "candidate differs", because the case list grew.
   Check that all 218 old records are identical in the candidate, then copy its two files. They must equal the
   patch. Never edit them by hand.
4. Confirm the red state: with only the test files of the patch, the base must fail
   `verify:djot-rest`.
5. Run `python3 -B "<run>/shared/odin-safety/check.py" --base 2077cb88d0ed9005e8467cb235e0fc6be7998ddb`
   and `mise run verify:safety`. Repair findings on changed lines. The prototype had none in the new files.
6. Update `design.md`: rule 2 (classless divs), rule 4 (raw, braced, attributes), rule 5
   (empty content, `*}`), rule 6 (cells split first, delimiter count, references to headings) and
   the sentence that lists constructs outside the subset.
7. Update `djot-differential.md`: remove the D10 and D13 rows and say where they went, extend D1,
   D7, D8 and D9 as in section 9, and set the counts to 363 and 24.
8. Update `tests.md`: the new gate, model, oracle family, ten assertions and controls.
9. Update row 196 of `ODIN-PARITY.md` and keep its box unticked. In the first gap sentence and in the audit note,
   replace references to heading text, complex tables, raw inline, braced strong and
   emphasis and arbitrary attributes with: "Raw inline, braced strong and emphasis, attributes,
   classless divs, empty references, unequal delimiter rows and references to heading text follow
   the frozen Rust cases ([design](docs/migration/emaki-djot-rest.md)), awaiting independent
   review." Name the open gaps of section 12 instead.
10. Run to completion and record exit codes and log paths in NOTES: `verify:markup`,
    `verify:djot-constructs`, `verify:djot-rest`, `verify:packages`, `verify:markup-styles`,
    `verify:markup-cache`, `verify:typeset`, `verify:suite-tasks`, `verify:check-modes`.

### What the design run checked

On the prototype in a scratch tree: `tests/djot_rest/check.py` in the default and the release
modes, `tests/djot_constructs/check.py`, `tests/markup_styles/check.py` with its ten controls (offscreen), all
72 tests of `odin/markup`, the oracle with a tampered `attr` row, and `markup.qnt` with replay. All passed.
The markup view table rule was part of that tree.
`regress.py` compared 12,000 random and about 12,000 filtered inputs of each of its three kinds, and no input that
matched Rust on the base stopped matching.

**Not run:** the complete `verify:markup`, because Raven needs an output directory outside this job for a second
tree. Its shrink and tamper stages are therefore unchecked. Also not run: `verify:packages`, `verify:markup-cache`,
`verify:typeset`, `verify:suite-tasks`, `verify:check-modes` and anything on the real checkout with the patch applied.

## 12. Left open

[A later slice](emaki-last-markup.md) closes the points on deletions, empty quotes, captions, repeated
delimiter lines, ids with a line break and labels, and names what stays.

None of these is worse than on the base. The one new refusal is the depth limit of section 6.

* Runs of `*`, `_`, `^` or `~` longer than one, also in braces. Style closers that cross a bracket or smart
  quote. `'{}'` pairs its quotes, Rust does not. The `{- x -}` space rule.
* Invalid attributes directly after a link or image, such as `{width=80%}`, stay hidden (D8).
* `:::class` without a space and `::: a b` with two words. Known and unknown class divs stay
  opaque (D1), also inside a classless div.
* Block starters on an item or footnote marker line (D7), and starters after open text.
* Lazy continuation of quotes, item paragraphs indented less than the content column.
* A code span with a line break shows a space. Rust shows the line break.
* `^ caption` stays after its table and is still accepted elsewhere.
* A second delimiter line in a row starts a new table in `markup_view`.
* An id with a line break, and reference labels with an escape, backtick or bracket.
* A heading continued by a `#` line keeps a trailing space of the first line in Rust (`# a ` then
  `# b` is `a  b`), and an unmatched `"` in a heading is curly in Rust. Both predate this slice.
* Navigation to `#id`. The Rust crate only produces the address and has no jump.
* The parser still does not expose classes, keys or column alignment. Rust drops them too.

## 13. Gekko gaps

None. The slice is portable text parsing without Metal, windows or fonts. Bukko was not
inspected, so this says nothing about a duplicate parser there.
