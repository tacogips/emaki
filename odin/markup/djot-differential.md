# Djot differential contract

Proposed for independent Neon review. Approval precedes implementation and tests.
The [reviewed contract](design.md) and [prior verdict](review.md) stand.
This is a source comparison and acceptance plan. No differential results exist yet.

## Invariant

For each admitted corpus input, feed identical UTF-8 bytes to both parsers.
Compare ordered preview blocks and independently discovered image occurrences
under the projection below. Each case is either strict parity or reviewed
divergence, as defined in Case classes. Every case must be accounted for. One
missing value, unexpected parse error or difference outside a declared
divergence fails the comparison.

Historical baseline at `6937479572a8e8fa83aecd514469fa73a44d409d`,
`crates/emaki-markup/src/djot.rs`, compared with production entry points used
by [the importing consumer](consumer/main.odin).

| Rust observation | Odin boundary and checks |
| --- | --- |
| `parse` counts LF bytes strictly before the opening event offset. `begin` flushes and sets the line. A flush resets kind on emission but retains line. Empty images survive. | Call [parse and blocks](markup.odin) in Djot mode. Compare each block's zero-based anchor line directly, including fragments after images and display math. Never recalculate expected lines from Odin spans. |
| Paragraph, caption and description term consume a pending item before quote fallback. Ordered counters belong to each list. Table cells restore style and insert two spaces on each side of a pipe only after existing runs. | Check [grouping and rows](scan.odin) and [emission](emit.odin) for exact kind, heading level capped at six, item marker and zero-based depth, rule, code, image source and full cooked text. |
| `push` copies current style. Nested ends restore the saved style. Definitions are consumed. | Check [tokenization](inline.odin) through emitted runs. Compare UTF-8 byte intervals with bold, italic, strike, code and optional href, distinguishing absent from empty. Join only adjacent identical attributes within a block for comparison. Check Odin run coverage, separate link occurrences and request boundaries before joining. |
| `image_targets` walks a fresh offset iterator and consumes recognized language divs by depth. | Compare that vector directly with [image_targets](markup.odin), including duplicates and order. [freeze](scan.odin) derives targets from image blocks, so neither side's expected vector may be inferred from preview output. |

## Independent reference

After approval, place a small test-only generator, unmodified pinned module,
source digest, ordered input manifest and frozen output under `tests/markup_djot`.
Supply only the required parent data types, constructors and callback signature.
Execute both historical functions. Keep language selection, event consumption,
offset slicing and builder logic intact. Stub only the external compiler at
`typeset::render` with a recording fallback. No provider, renderer or host IO.

Use cached `jotdown = "=0.10.0"` with archive SHA-256
`206bf4773a58f2a051a24fb77cb6c5eeaa84403c0dc5d072ec460ed1648db594`.
Verify the pin and source digest before offline regeneration. Isolate reference
cache, build and candidate output from Odin artifacts under separate run
directories in `.raven`. Record tool versions and hashes. Regenerate twice and
byte-compare with each other and the reviewed snapshot. Changes require explicit
review. Never update expectations from Odin or during a gate. The normal gate
reads the frozen output after verifying its recorded digest and does not run
Rust.

Use versioned records keyed by unique case ID with hex-encoded source and
string bytes, explicit counts, option tags and ordered fields. Commit the
inputs and Rust observations together. A shallow checkout runs the frozen
comparison without Rust, caches, history, temporary references or downloads.

## Math and code

* Run Rust with an inline callback recording the raw body and returning a
  unique nonempty token absent from the input. Match each token to an
  [emit_math](emit.odin) inline request at the same text position. Compare
  body, placement and inherited attributes. Independently check trimmed
  fallback or original delimited spelling for blank input against authored
  bytes. Odin's added Code flag and request are divergence D5. Display math
  bypasses the callback.
* Record compiler calls as syntax, exact body and line with a tagged fallback
  block at the emission position. Compare [opaque regions](opaque.odin) and
  Typeset requests in order by syntax, raw body and line. The compiler is
  stubbed, so fallback block content is projected out of this comparison. Check
  the trimmed fallback or whole blank construct and Code styling against
  authored bytes on every such case. Quoted provider text is divergence D3.
  Closed ordinary code compares literally. An empty end range for a recognized fence
  or div yields opener-inclusive Code without a compiler call.
* Also run without the callback to expose Rust's inline block split and the
  64-call cutoff with plain Code thereafter. Calls 64 and 65 are divergence D4
  against Odin's retained requests and [render budget](render.odin). Host inline
  composition, deferred compilation and raster output are outside parser
  equality. No simulated compilation result establishes renderer parity.

## Required paired probes

Author new minimal inputs and fixed combinations. Assert the indicated
distinctions independently of snapshot generation.

| Family | Positive and negative controls |
| --- | --- |
| Opacity | Place the same image inside and after nested recognized divs, quoted fences and ordinary code. Vary closure, quote drop and unknown class. Check all six language aliases and near misses. |
| Nesting | Close nested strong, emphasis, deletion and linked verbatim in order, then cross or omit delimiters. Check trailing plain text and style restoration. |
| Unicode and lines | Put Japanese, combining marks and emoji before a split image and math. Pair LF with CRLF, blank lines, soft and hard breaks and missing final newline. Check exact bytes and lines. |
| Lists | Start above one, nest bullets and checked tasks inside quotes, resume numbering, then dedent to prose. Contrast malformed task markers and alphabetic starts. |
| Tables | Pair header and body rows with malformed separators, empty cells, escaped and verbatim pipes. Check separator style and following paragraph. |
| Links | Pair empty and repeated destinations with absent links, balanced and broken parentheses, defined and unresolved references. Check definition suppression. |
| Images | Pair empty and styled alt, repeated sources, linked images and balanced quoted attributes with broken suffixes and escaped openers. Assert target bytes, multiplicity and surrounding blocks. |
| Escapes and code | Vary odd and even backslashes before punctuation, nonbreaking space, smart punctuation and literal spans. Contrast inline and display math, blank bodies, raw blocks and unclosed fences. |

## Case classes

The input manifest names one class per case. Changing a class or a declared
value requires independent review. Neither parser writes these fields.

### Strict parity

This is the default. Odin must match the frozen Rust record byte for byte under
the projection. Any discrepancy is a defect to fix in Odin. A case leaves this
class only when a clause of [design.md](design.md) or [review.md](review.md), or
a retained test or model transition implementing it, requires the Odin output.
Retained means tracked in the repository before this differential work. Probes
and regressions written for the differential are evidence of current behavior
and never authority for a divergence. Implementation difficulty or a missing
feature without such authority is not a reason.

### Reviewed divergence

Each case carries a divergence ID, its governing clause, a complete hand
authored Odin contract record and a list of differing field paths with the exact
Rust and Odin bytes, including absent values. The comparator requires all of the
following.

* Odin actual equals the contract record in every field.
* The differences between the frozen Rust record and the contract record equal
  the declared list exactly. No extra or missing difference is accepted and the
  list cannot be empty.
* The frozen Rust record matches its reviewed digest.

Both sides are therefore pinned. These cases are neither skipped nor expected
failures, and they are never reported as parity.

The entries below came from source inspection. The paired run checks
each difference. An entry that shows no difference fails and needs review.

| ID | Required Odin behavior and Rust contrast | Authority |
| --- | --- | --- |
| D1 | A closed unknown-class div is opaque Code and hides inner image targets. Rust leaves it transparent. | design.md lines 239 to 243, existing tests and `untyped_close` in [markup.qnt](markup.qnt) |
| D2 | An unclosed ordinary or raw fence, or unclosed unknown div, is opener-inclusive Code. Rust emits its event content. A closed fence without content is an empty Code block, and Rust draws nothing. | design.md lines 245 to 247 |
| D3 | A quoted opaque region strips quote prefixes from `Request.text` and block text while raw `Request.body` spans stay. Rust passes the raw slice. | review.md lines 15 to 19 |
| D4 | All requests are retained and the 64 limit applies at render time to the request ordinal, which counts inline math. Rust emits Code at parse time after 64 compiler calls. | design.md lines 164 to 167 and 217 to 219 |
| D5 | Inline math is a Code run owning a request. Rust composes the callback text with inherited style only. | design.md lines 115 to 126 |
| D6 | A fragment resumed after display math takes its continuation line. If display math comes first, the text is an unmarked Paragraph. Rust can retain the earlier line or kind. | design.md lines 103 to 104 and 272 to 280 |
| D7 | Odin treats `- a` followed directly by ` - b` as sibling items. Empty outer markers and block starters in footnote definitions stay visible. A set over several lines that touches a heading keeps the heading, which Rust shows as text. | design.md lines 249 to 270 and 404 to 407 |
| D8 | Math and media inside labels or alt text stay literal, apart from the linked image form. Unbalanced media attributes and unmatched code openers stay visible. | design.md lines 285 to 309 |
| D9 | A bracket is a style-pairing barrier. Intraword apostrophes and unmatched quotes stay literal, also in a heading. An unmatched `{'` opens. A quote does not pair with one inside a label. The delimiter depth limit leaves outer signs visible in the 70-star case. | [Markup design](design.md), [rest markup migration](../../docs/migration/emaki-rest-markup.md) |
| D11 | CRLF line endings lose their CR before recognition. A soft break is one space and a backslash before the line ending is one LF. Rust keeps the CR before the space and emits no hard break in the backslash case. | design.md lines 221 to 227 and 396 to 403, `lines_crlf_soft_breaks_and_anchors` in [markup_test.odin](markup_test.odin) |
| D12 | A direct link destination keeps balanced nested parentheses. Rust ends it at the first `)` and leaves the rest as text. | design.md lines 288 to 289 and 411, `assets_follow_the_inline_grammar` in [markup_test.odin](markup_test.odin), the depth bounds in [review_test.odin](review_test.odin) |
| D14 | A caption follows its table and keeps its own line. Rust puts it before the rows with the line of the table. | source order, [last markup design](../../docs/migration/emaki-last-markup.md) |
| D15 | Blanks at the end of a line are dropped before a soft break. Rust shows them, and `[a b][]` then misses its heading. | the same design |
| D17 | `[x][^a]` keeps its footnote reference. Rust links to `^a`, and the note is lost. | the same design |

D11 is paired with the strict `unicode_lf` and `unicode_hard_break` cases. D12
is paired with the strict `links_empty` case. The Rust side of both is the
frozen reference. An independent Neon review classified these three cases as
divergences and kept alphabetic lists and short table separators strict.

An ID permits only the listed values in its own cases. It never filters another
case, even one with similar input. Add a strict control beside each divergence
family, such as a recognized typed div beside D1 and a closed fence beside D2.

The added constructs extend D7 (an empty footnote definition and a block starter
on a footnote marker line stay visible).

[The rest contract](../../docs/migration/emaki-djot-rest.md) implemented the
former D10 (attributes, classless divs, empty references, unequal delimiter
rows) and D13 (heading references), so their cases are strict and the IDs are
retired. It extends D1 (a div with a class inside a classless div stays opaque),
D8 (the link attribute rule and an unmatched code opener in a row) and D9
(closers across a bracket in braces). See the [later migration](../../docs/migration/emaki-rest-markup.md)
for the div and table row on item lines, and the tilde and braced star runs
that moved to strict parity.

Unimplemented Djot constructs remain open gaps on the
Djot row of `ODIN-PARITY.md`. Implementing one requires a reviewed contract
change and moves its cases to strict parity.

## Failure policy and acceptance

A strict mismatch without governing authority is fixed in Odin. A mismatch with
authority moves to reviewed divergence with its full declaration and needs
independent review before the gate is accepted. Report hidden targets and
visible unsupported syntax. No case skips, pattern allowlists or automatic
acceptance.

1. Extend [check.py](check.py) under `mise run --jobs 1 verify:markup` with
   an importing Odin comparison in both optimization modes. Validate manifest
   IDs, hashes, required pairs and exact record consumption. Report every
   mismatch by case, block, run or target index, field and expected and actual
   bytes before nonzero exit. Mutate isolated copies per family, including
   dropped and duplicated records. Require failure at the intended field.
   For each divergence ID, separately tamper the frozen Rust value, contract
   value, declared difference and Odin actual. Each must fail at the named
   case and field. A Rust tamper must fail the digest check and, with the
   digest recomputed in the isolated copy, the declared difference check.
   Report strict and divergence case counts separately.
2. Minimize observed defects into permanent cases before changing the owning
   scanner or emitter. Preserve public APIs, pure Odin imports, bounded work,
   UTF-8 and allocation guards. Test exact limits and one beyond separately
   from Rust. Require explicit rejection without partial output or leaks.
   Check retained source after caller mutation and destroy each document once
   after all borrowed views expire from use.
3. Retain the Lean [comparator](oracle/main.odin) and [Quint model](markup.qnt).
   Extend Lean proofs and native vectors for changed scalar decisions or
   Quint transitions and production replay for changed state decisions.
   Compare initial and every post-state from inputs alone. Keep minimized
   failing traces under tests. Neither gate proves full grammar equivalence.
4. Coordinator verification retains existing checks, inventory audit and
   complete logs with final exits. Only the Djot inventory row is eligible
   for later evidence linking production, executable cases and independent
   review. Leave it open with concrete residual gaps wherever parity remains
   unverified. No changes to typeset, markup_cache or earlier verdicts.

## Implementation status

The harness is in [tests/markup_djot](../../tests/markup_djot/) with frozen Rust
observations. Paired probes are in [djot_probe_test.odin](djot_probe_test.odin)
and regressions in [parity_test.odin](parity_test.odin). Typed div closing,
blank table cells, raw block line endings and undefined references were changed
to match the observations. These design changes need independent review.

The manifest declares 656 strict and 31 divergence cases, including the families
`raw`, `braced`, `attributes`, `divs`, `identifiers`,
`delimiters`, `autolinks`, `headings` and `footnotes`. Roman and enclosed list
markers, ambiguous letters, alignment colons, defined, collapsed and image
references, autolinks, superscript, subscript, insert, highlight, footnote
definitions, multi line headings and inline dash and dot runs are strict. New style flags and
`Block.footnote` are outside this projection (the dumper masks the flags) and
are tested by [the consumer tests](../../tests/djot_constructs/constructs_test.odin).
The [constructs design](../../docs/migration/emaki-djot-constructs.md) lists
the remaining gaps. The proof round ran the expanded frozen comparison in
debug mode. See the [rest markup migration](../../docs/migration/emaki-rest-markup.md)
for the reviewed additions.

A closer matches the innermost pending opener of its own kind outside
brackets, so unmatched inner openers stay literal. Verbatim content drops
one space that separates it from a backtick.

The two differences that source inspection had left without a case are decided.
An empty fence stays an empty Code block (D2). A caption or term inside a quote is
a Quote, as in Rust, with strict cases. D6 names only
display math, so any difference after an image split also needs review.
