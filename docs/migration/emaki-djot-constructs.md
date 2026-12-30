# Djot constructs in odin/markup

Design for slice `emaki-djot-constructs`, base `9578fdd4`. No production code or test
was changed by this step. The shared notes directory is
`/Volumes/Samsung SSD/builds/odin/emaki-93dde711cb38/opus.KmMAFyIX/notes/emaki-djot-constructs`,
called NOTES below. It holds files to copy:

| File | Use |
|---|---|
| `cases-additions.py` | differential cases, checked against the pinned Rust binary |
| `check.py` | gate script for `tests/djot_constructs/check.py` |
| `marks.lean` | proofs, accepted by the pinned Lean 4.36.0 |
| `reference-probes.txt` | Rust (`R`) and base Odin (`O`) output for about 250 inputs |
| `probe.py`, `rust-reference` | `python3 -B probe.py DUMP INPUTS` compares new inputs with the built pinned reference |

## 1. Evidence

* Rust reference: `git show 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-markup/src/djot.rs`
  over `jotdown =0.10.0`, archive SHA-256 `206bf477...b594`. Both are pinned in
  `tests/markup_djot`. The cached crate builds offline here.
* Baseline `mise run --jobs 1 verify:markup` exits 0 with 52 strict cases, 14
  divergences and 80 controls per mode. Log: NOTES`/design-baseline-verify-markup.log`.
* With the additions the manifest has 198 strict and 20 divergence cases. All 20
  declared Rust records equal the pinned binary. On base Odin 118 cases fail, which is
  the red state to start from.

### Gap in the current code

| Construct | Current Odin | Rust |
|---|---|---|
| Roman, `(x)` markers | `parse_marker` ([scan.odin:546](../../odin/markup/scan.odin)) reads decimals and one letter. `admits_marker` (:635) refuses i v x l c d m. | `ii.`, `IV)`, `(a)`, `(1)`, `(iv)` open lists, displayed as decimals |
| Ambiguous letters | none | `i.` then `j.` renumbers the whole list to 9, 10. `c.` then `d.` is 100, 101 |
| Alignment colons | `delimiter_follows` ([emit.odin:463](../../odin/markup/emit.odin)) accepts dashes only | `:?-+:?` cells mark the header |
| References | defined, collapsed and image forms stay literal ([inline.odin:277](../../odin/markup/inline.odin)) | resolved, undefined ones use the label as href or image target |
| Autolinks, `^ ~ {+ {=` | no token (`Tok_Kind`, inline.odin:11) | delimiters removed, text kept without style |
| Footnote definition | `[^a]: x` is a paragraph `[a]: x` | marker removed, content kept in place |
| Heading | flushed after one line (scan.odin:372) | continues over prose and hash runs of the same length |

The probes also found defects next to these constructs. They are in scope because the
new rules depend on them.

* `a\n[r]: u` deletes the second line (scan.odin:406). Rust keeps it as text.
* `- x\nb. y` joins `b. y` into the bullet. Rust starts a list.
* `b. x\nd. y` counts 2, 3. Rust gives 2, 500.
* `| *a | b* |` styles across a cell border. Rust does not.
* `> # a\n>\n> b` shows a stray `>`.

**Consumers.** `odin/markup_cache` and `odin/typeset` import markup and use only requests,
fallback text and results. They never read `Style`, `runs` or `marker`. `odin/rich_layout`
does not import markup, so the brief's rich layout consumer does not exist today. Section 4
defines the fallback that any later layout must follow.

## 2. User journey

A reader opens a Djot note containing `# Title` wrapped over two lines, `(a)` and `iv.` lists, an
aligned table, `H~2~O`, `[paper][p]` with `[p]: url` at the end, `<https://x.y>`,
`![plot][fig]` and `[^1]: note`. The preview shows formatted content instead of raw
syntax, links carry the resolved address, and the host finds the image through
`image_targets`. Anything still unsupported appears exactly as typed.

## 3. Invariants

1. **Visible source.** Each non-blank source byte is in cooked text, a marker, a destination,
   a footnote label, or is syntax of a recognized construct. An unmatched delimiter, an
   unclosed autolink and an unsupported form remain in the text.
2. **Strict parity.** Every strict case equals the frozen Rust record under the existing
   projection. The new style flags and the footnote label are outside that projection and
   are tested separately.
3. **Text open.** A letter, roman or parenthesized marker, a link definition and a footnote
   definition are recognized only when no paragraph text is open (section 5.1). Bullets and
   plain decimals keep their existing D7 rule.
4. **Numbering.** The shown ordinal is `start + n`, saturating at `max(u64)`, with n the
   zero-based item index. `start` changes only through `list_continues`.
5. **Definitions.** The last definition of a label in source order wins, and references may
   precede it. Labels match by exact bytes. Definitions in opaque regions do not count.
6. **Bounds.** Work is linear in source bytes plus `(d + r) log d` label comparisons for d
   definitions and r references. Resolved addresses are shared, never copied per reference.
   Every copy is charged to `cooked_bytes` before allocation. Pending delimiters count
   toward `limits.depth`. Limit failures return `Output_Limit` or `Depth_Limit` and no document.

## 4. Package boundary and public API

Everything stays in `emaki:markup`, which keeps importing only `base:` and `core:`. No
other production package changes. Do not edit `odin/composer` or `odin/workspace_host`.

```odin
// Appended, so the existing ordinals stay.
Style_Flag :: enum u8 {Bold, Italic, Strike, Code, Superscript, Subscript, Insert, Highlight}

Block :: struct {
	// existing fields unchanged, then:
	footnote: string, // label of the footnote definition this block opens, else ""
}

Numbering :: enum u8 {Decimal, Alpha_Lower, Alpha_Upper, Roman_Lower, Roman_Upper}
Enclosure :: enum u8 {Period, Paren, Parens} // `1.` `1)` `(1)`
Ordinal :: struct {
	numbering: Numbering,
	enclosure: Enclosure,
	value:     u64,
}

// Value of 1..13 roman digits of one case, 0 for anything else.
roman_value :: proc "contextless" (s: string) -> u64
// Whether `next` continues a list whose last item was `prev`, with both readings resolved.
list_continues :: proc "contextless" (prev, next: Ordinal) -> (a, b: Ordinal, ok: bool)
```

`parse`, `Limits`, `Error`, `Run`, `Kind` and all accessors are unchanged.

**Fallback contract** (write it above `Style_Flag`): a consumer that does not draw one of
the four new flags draws the run as ordinary text. This is what Rust displays. A consumer
that ignores `footnote` shows the definition as an ordinary paragraph at its place.
No consumer may treat an unknown flag as an error.

**Ownership.** `Block.footnote` and single-line definition addresses are slices of the
retained source. Joined addresses, labels and markers are chunks of the document. All
expire at `destroy`. New parser arrays belong to `Parser` and are freed in
`parser_destroy`. Every append goes through `push`, so an allocation failure gives
`Out_Of_Memory`, no document and no leak.

## 5. Behavior

### 5.1 Open text

```odin
@(private)
text_open :: proc(p: ^Parser, ind: int) -> bool {
	if !p.g.active || p.g.row || p.g.kind == .Heading {
		return false
	}
	if p.g.foot && ind <= p.g.ind {
		return false
	}
	return !(len(p.frames) > 0 && ind <= p.frames[len(p.frames) - 1].marker_col)
}
```

A line at or left of its item's marker column ends that item, so its text is not open.

### 5.2 List markers

`parse_marker` accepts an optional `(`, then one of: decimal digits (existing u64 overflow
rule), 1 to 13 roman digits of one case, or one other ASCII letter. A first letter among
`ivxlcdm` or `IVXLCDM` always selects roman. `(` requires `)`. Without it the delimiter
is `.` or `)`. Space, tab or end of line must follow. Bullets and tasks are unchanged.
`Marker` gets `ord: Ordinal` and `soft: bool` (true unless a bullet or an unparenthesized
decimal) and loses `alpha` and `roman`. A marker is admitted if `!m.soft || !text_open(p, ind)`.
Delete `admits_marker`. An isolated empty marker stays literal, as today.

`list_continues`: different enclosures give no. The same numbering gives yes, unchanged.
Otherwise, if `prev` is a one-letter roman value, read it as its letter and accept only if
the case matches and `letter + 1 == next.value`. If `prev` has no letter reading, try the
same for `next` with `prev.value + 1 == letter`. Letter readings are 1→9, 5→22, 10→24,
50→12, 100→3, 500→4, 1000→13.

`Frame` becomes `{marker_col, content_col: int, bullet: u8, first, prev: Ordinal, list: int}`
with `bullet` 0 for ordered lists. `Parser` gets `lists: [dynamic]List` with
`List :: struct {start, count: u64}` and `items: [dynamic]Item` with
`Item :: struct {block, list: int, nth: u64}`. In `start_item`, for a sibling:

```odin
a, b, same := list_continues(top.prev, m.ord)
if same {
	if top.first == top.prev {
		top.first = a
		p.lists[top.list].start = top.first.value
	}
	top.prev = b
}
```

If not `same`, or the bullet differs, replace the frame and add a list. Each ordered item
takes `nth = count` and then increments `count`, even if it emits no block. `Group` and
`Cur` carry `list` (-1 if none) and `nth`. `end_block` appends an `Item` when it commits a
block with `list >= 0`. Blocks resumed after media have `list = -1`. `freeze` formats
each marker once, calling `charge` before `aux_copy`. Bullet and task markers are
unchanged. Renumbering therefore never revisits items.

### 5.3 Table delimiter

`delimiter_cell :: proc "contextless" (s: string) -> bool` accepts `:?-+:?` for a trimmed
cell. `delimiter_follows` uses it. The equal cell count rule stays. Alignment is not
stored because a row is one paragraph without columns, and Rust discards it too.

In a row, a `|` met with no open bracket truncates the delimiter stack, so no style
crosses a cell border.

### 5.4 Definitions and references

Put this in a new file `odin/markup/links.odin`.

* **Definition line**: `[label]:` with a nonempty label ending at the first `]` and no leading `^`, when `!text_open`. The address is the rest of the line, trimmed, and may be empty.
  No space is needed after the colon. The address is raw bytes, with no escape removal
  (Rust parity).
* **Continuation**: consume following lines while they have the same quote depth, are not
  blank, and are indented: the first byte after the quote prefix is a space if there is no
  list frame, or `ind >= content_col` of the top frame. Join trimmed parts without a separator.
  Move forward with `skip_to`, `skip_no` and `skip_set`.
* **In an item**: when an item's content is a definition line, record it, advance the count
  and start no group.
* **Storage**: `Def :: struct {label, url: string, order: int}`, sorted once in `freeze` by
  label, then `order`. `find_def` returns the last equal entry by an upper-bound search.
* **References** at a `]` that closes a bracket: `[text][label]`, `[text][]`,
  `![alt][label]`, `![alt][]`. An explicit label may contain spaces and one or more line
  breaks. The later migration allows raw escapes and closed code spans in explicit
  labels. Brackets still delimit the label. References may have empty text. A following
  `{...}` is consumed by the direct link code path.
* **Label text**: for an explicit label, its bytes with each line break as one space. For a
  collapsed one, walk the tokens between opener and closer. Copy source bytes, skip matched
  delimiters, brackets and destinations, take only the content of code, math and autolinks,
  drop the backslash of an escape, and write one space for a soft or hard break. Smart
  punctuation keeps its source spelling.
* **Resolution**: emit with the label as href or target and record
  `Ref :: struct {label: string, link, rlo, rhi, block: int}`. Links set `rlo` in `start_link`
  and `rhi` in `end_link`. Images set `block` when the image block commits, and use -1 otherwise.
  `freeze` resolves each reference. If defined, it patches runs in `[rlo, rhi)` whose
  `run_link` equals `link`, or the image target. Do this before targets are collected.
  Undefined references keep the label.

Delete `label_defined`, `defs_ok` and the string `defs`.

### 5.5 Autolinks

At `<`, scan to the first `>`. Stop without a match at `<`, ASCII whitespace, end of
text, or `|` in a table row. Require `:` or `@` before `>`. Text and href are the exact
bytes between, with no `mailto:` added. Backslash is ordinary inside. The token hides any
delimiter in it. Emission saves the current link, starts a new link id, appends one piece
and restores. Inside a link or alt label the inner href applies to its own run, as in Rust.
`autolink_end(p, i, row) -> (end: int, ok: bool)` takes the index `i` of `<`
and ends with `return j, is_url`, where `j` is the index of the closing `>`.

### 5.6 Superscript, subscript, insert, highlight

| Form | Rule |
|---|---|
| `^x^`, `~x~` | runs of exactly one, no space just inside either end, not empty |
| `{^x^}`, `{~x~}`, `{+x+}`, `{=x=}` | not empty, inner spaces allowed |

`^}`, `~}`, `+}`, `=}` are always closing tokens, never an unbraced closer. Pairing uses
`opener_of`, so the first closer wins and unmatched openers inside stay literal. The
braced and plain forms are separate `Open_Kind`s. On emission, a counter for each flag adds it
to `cur_style`.

*Unneeded openers.* On the first such opener in a group, compute the last possible closer
of each of the six kinds in one forward pass, counted in `scan_steps`. Push an opener only
if a later closer exists. This prevents prose such as many `~5` values from reaching
`Depth_Limit`. The [later migration](emaki-rest-markup.md) pairs signs in longer
runs individually, including bold `**bold**`. Excess unpaired signs stay visible.

`{=` directly after a code or math token is literal through `}` when it has the raw format
shape `{=name}`. Raw inline stays open.

### 5.7 Footnote definitions

`[^label]:` when `!text_open`, with a nonempty label free of brackets and line breaks, and nonempty content.
The later migration allows backslashes and backticks in the label. Flush, pop frames, then start a group whose text is
the trimmed rest of the line. Its kind is Quote in a quote and Paragraph otherwise. Set
`footnote = label`, `foot = true`, `ind = ind`. The anchor starts at `[`. As the content
of a list item, strip the prefix and keep the item. Only the first block gets the label.
Later indented blocks need no frame. Block starters on the marker line stay
literal, as in list items. An empty definition stays visible.
Allow spaces and tabs in `[^label]` references too (inline.odin:221).

### 5.8 Headings

Keep the heading group active, with `hashes` as the uncapped run length. While active:

* a hash line with `cnt == p.g.hashes` adds its trimmed text, or is consumed if empty;
* another hash count, a list marker, rule, fence, div, quote change, table row, definition,
  `: term` or blank line ends it;
* `^ text` is prose, not a caption;
* a line `{...}` ends it unless its second byte is one of `= + - ^ ~ * _ ' "`;
* any other prose line is joined by a soft break.

`# ` with no text stays literal and does not open a heading. Add `.Heading` to the
kinds accepted by `bare_quote`.

## 6. Lean and Quint

Append the body of NOTES`/marks.lean` to the namespace in `proofs/Verified.lean`. It proves
that roman subtraction never underflows and stays at most 1000 per digit
(`roman_step_safe`, `roman_step_bound`, `roman_fold_safe`), that a letter reading is in
1..26 (`alt_range`), that a continued list has one numbering and enclosure
(`continues_agree`), and that decimals are never reinterpreted (`continues_decimal`).

Add two oracle families computed from those definitions:

* `roman HEX VALUE`: bytes in reading order, all strings of up to 3 lower-case roman digits
  plus 13 `i`, 13 `m` and `mcmxciv`.
* `cont AN AE AV BN BE BV OK XN XV YN YV`: all numberings and both equal and unequal
  enclosures, values 1 to 26 and 50, 100, 500, 1000 for `a`, with `b` in
  {1, 5, 10, `av + 1`, 100}. Remove duplicates. Write zeros after `OK` = 0.

Quint does not change. The parser gains no asynchronous or resumable state, and the model
alphabet has no line whose meaning changes. The existing model, replay and controls must
still pass, which guards order, anchors and opaque regions. The proofs do not cover token
recognition. The differential does.

## 7. Files

| File | Change |
|---|---|
| `odin/markup/markup.odin` | API of section 4, fallback contract |
| `odin/markup/marks.odin` (new) | `roman_value`, `list_continues` |
| `odin/markup/links.odin` (new) | definitions, labels, resolution |
| `odin/markup/scan.odin`, `inline.odin`, `emit.odin` | sections 5.1 to 5.8 |
| `odin/markup/proofs/{Verified,Oracle}.lean`, `oracle/main.odin`, `check.py` | two families, with vector filter, family set, count regex and tamper rows |
| `tests/markup_djot/{cases.py,reference.txt,pins.json,dump/main.odin}` | new cases and frozen output |
| `tests/djot_constructs/{check.py,constructs_test.odin}` (new) | new gate |
| `odin/markup/{parity,djot_probe,bounds}_test.odin` | section 8 |
| `mise.toml` | new task and its entry in `[tasks.test]` |
| `odin/markup/{design,djot-differential,tests}.md`, `ODIN-PARITY.md` | contract, D13, row |

## 8. Acceptance tests

**Differential.** Expectations come from the pinned Rust code. In `cases.py`, add the four
families, extend `DIVERGENCES` to D13, replace the old `d10_reference_link` divergence, and append
the snippet. New divergences:

| ID | Cases | Reason |
|---|---|---|
| D7 | `d7_empty_footnote`, `d7_footnote_list` | empty markers and nested starters stay visible |
| D9 | `d9_braced_over_bracket` | brackets bound style pairing. The longer-tilde case is strict after the later migration. |
| D10 | `d10_attribute`, `d10_unequal_delimiter`, `d10_empty_reference` | still outside the subset |
| D13 | `d13_heading_reference` | a reference to a heading text keeps the label, Rust links to `#A-b` |

In `dump/main.odin`, mask `piece.style` to `{.Bold, .Italic, .Strike, .Code}` before
merging, because Rust has no other flags.

**Consumer.** `tests/djot_constructs/constructs_test.odin` is a separate package importing
`emaki:markup`. Write expected values by hand from section 5:

1. `flags_mark_each_form`: `x^2^ H~2~O {+i+} {=m=}` has text `x2 H2O i m` and the exact flag
   on each run. `{=*a*=}` has Bold and Highlight.
2. `plain_text_fallback`: joining run slices gives the block text for one document using
   every construct.
3. `renumbering_reaches_every_item`: 1000 `i.` items followed by `j.` show 9 to 1009.
4. `footnote_label_and_anchor`: `x[^n]\n\n[^n]: note` has label `n`, line 2 and an anchor
   that covers `[^n]: note`. A second block has label "".
5. `resolved_addresses_are_shared_and_owned`: two references have the same `raw_data`
   pointer, and stay correct after the caller overwrites its source.
6. `image_references_reach_targets`: defined and undefined targets, in order.
7. `limits_refuse_exactly`: `cooked_bytes` exact and one less for `(iv) x`, `[a][r]` and a
   joined address. 64 nested `{+` with closers pass and 65 give `Depth_Limit`.
8. `stray_signs_do_not_exhaust_depth`: 500 copies of `~5 ^x {+y ` parse and all text remains.
9. `work_is_linear`: doubling from 2000 to 4000 units at most doubles `scan_steps + probes`
   (plus 64). Units: `<`, `[a][]`, `{=x`, `^a^ `, `[r]: u\n`, `i. x\n`, `# a\n`.
10. `allocation_failures_leave_nothing`: fail each allocation of a document using every
    construct. Expect `Out_Of_Memory` and a clean tracker.

**Existing assertions that change.** The Rust record contradicts the old values:

* `parity_undefined_references_link_to_the_label`: the defined references now give `a`.
  For `- [r]: u` there is no list block. `![a][m]` is an image with target `m`, and `[a][]` links to `a`.
* `parity_alphabetic_marker_near_misses_stay_text`: single roman letters open lists with
  values 1, 5, 10, 50, 100, 500, 1000. `(a) x` is a list. `- x\nb. y` is `L@0:x|L@1:y`.
* `parity_short_table_separators`: `|:-:|` makes the header bold.
* `probe_lists_tables_and_links`: `[a][r]` gives `P@0:a`.

Add `^` to the units of `huge_delimiter_runs_are_linear`. Change no other expectation. If
another test fails, compare the input with the Rust binary through NOTES`/probe.py`
before editing, and record it in `tests.md`.

**Mutation controls.** `check.py` builds six mutated copies. Each must fail at one named field:
`renumber`, `last_definition`, `definition_interrupts`, `heading_level`, `right_colon`,
`autolink_scheme`. Each anchor must occur exactly once, so production must contain
these exact texts:

| File | Text |
|---|---|
| `scan.odin` | `p.lists[top.list].start = top.first.value` |
| `scan.odin` | `return !(len(p.frames) > 0 && ind <= p.frames[len(p.frames) - 1].marker_col)` |
| `scan.odin` | `cnt == p.g.hashes` |
| `links.odin` | `if p.defs[mid].label <= label {` |
| `emit.odin` | `if hi > lo && s[hi - 1] == ':' {` |
| `inline.odin` | `return j, is_url` |

The mutated code must still compile under `-vet`.

## 9. Task

Add before `[tasks."verify:packages"]`, and append `"verify:djot-constructs"` to the
`depends` list of `[tasks.test]`:

```toml
[tasks."verify:djot-constructs"]
description = "Verify the added Djot constructs against the frozen Rust reference with consumer tests and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
python3 -B tests/djot_constructs/check.py "$RAVEN_RUN_DIR/djot-constructs"
'''
```

The script runs its builds in up to four foreground child processes.

## 10. Implementation steps

1. Edit `cases.py` as in section 8 and mask the dumper styles.
2. Run `python3 -B tests/markup_djot/regen.py`. It stops with "candidate differs" because the
   case list grew. Check that every old case record except `d10_reference_link` is byte
   identical in the candidate. Copy its `reference.txt` and `pins.json` into `tests/markup_djot`.
   Never edit either by hand.
3. Add the API, `marks.odin`, the proofs, oracle families and their `check.py` rows.
4. Implement `text_open`, markers, frames and deferred ordinals. Reach green on `lists_*`.
5. Implement delimiter cells and the cell border rule. Reach green on `tables_*`.
6. Implement `links.odin`. Reach green on `links_*` and `images_*`.
7. Implement autolinks, then the six delimiter kinds. Reach green on both families.
8. Implement headings, then footnotes. Reach green on both families.
9. Update the assertions listed in section 8. Write the consumer tests, copy `check.py`
   to `tests/djot_constructs/` and add the task.
10. Update `design.md` rules 3 to 6, D10 and D13 in `djot-differential.md`, its case counts,
    and `tests.md`. State that these changes await independent review.
11. Replace the gap sentence of the parity row, keeping the box unchecked. New text: "Roman
    and parenthesized list markers, alignment colons, defined, collapsed and image references,
    autolinks, superscript, subscript, insert, highlight, footnote definitions and multi line
    headings follow the frozen Rust cases ([design](docs/migration/emaki-djot-constructs.md)).
    Open gaps are references to heading text, complex tables, raw inline, braced strong and
    emphasis, arbitrary attributes, block starters on a footnote marker line, and column
    alignment, which is parsed but not displayed."
12. Run `verify:markup`, `verify:markup-cache`, `verify:typeset`, `verify:packages` and
    `verify:djot-constructs` to completion. Record exit codes and log paths in NOTES.

## 11. Left open

Items in the parity text above, and these differences seen in the probes. None hides
source text beyond the base behavior:

* unequal delimiter cell counts, a delimiter row without a header, and pipes inside a link
  label in a row;
* style closers that cross a bracket or a smart quote, and the existing `{- x -}` rule;
* `^ text` outside a table, which still shows as a caption without its `^`;
* definitions inside an unknown div, which is opaque under D1;
* drawing of the new flags, since no layout consumes this package yet.

As in Rust, a paragraph starting with an initial or a word made of roman digits, such as
`D. Knuth` or `mix. foo`, becomes a list item.
