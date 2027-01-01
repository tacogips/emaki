# Djot native preview and asset discovery

Design for review, before implementation. All paths below are relative to
`odin/markup` unless explicitly rooted at the checkout. This revision addresses
the four findings in design-review.md. No .raven/markup-djot-check.log
was present on retry. This document records acceptance criteria. No build, proof, replay or test result is claimed.

## Boundary and consumers

At 6937479572a8e8fa83aecd514469fa73a44d409d, inspected separately with
`git show <revision>:crates/emaki-markup/src/<file>`, lib.rs dispatches
formats, djot.rs converts jotdown events and walks events separately for
assets, tests.rs exercises both entry points, and typeset.rs translates,
gates, compiles and rasterizes. The preview reader needs ordered content,
selection anchors and fallback text. A sidecar importer needs only the same
visible image occurrences, in order, with no renderer. No current Odin Djot
caller was found. The first concrete clients will be an importing consumer
exercising both uses and the replay executable.

Follow ODIN-PACKAGES.md. Like odin/rich/rich.odin, keep a stored allocator
and borrowed views. The document buffer can change under an editor, so
retain an independent copy. odin/rich_layout/runs.odin consumes rich spans
with scalar boundaries and resolves overlapping styles for layout. Here
produce disjoint UTF-8 intervals without that package, rich's editable
placeholder store or document history. One headless `emaki:markup` package
owns recognition, projection and request contracts. Allow base runtime and
pure core memory, Unicode and slice utilities only. No foreign imports, OS,
IO, regex engine, network, package lookup, subprocess, Rust, Raven, font,
layout or GUI dependencies in production. Never interpret paths, normalize
URLs, evaluate source or call a provider during parse or discovery. Hosts
own access policy, provider selection, composition and drawing. Gekko gets
no Djot policy. Do not change hosts, build tasks, pins or workflows.

## Public surface and lifetimes

Proposed Odin signatures (declarations sketched without bodies).

```odin
Format :: enum {Djot, Typst, Latex}
Error :: enum {None, Invalid_Limits, Source_Limit, Invalid_UTF8,
               Depth_Limit, Output_Limit, Out_Of_Memory, Bad_Index}
Span :: struct {lo, hi: int}
Anchor :: struct {bytes: Span, line: int}
Kind :: enum {Heading, Paragraph, Quote, List_Item, Code, Rule, Image, Typeset}
Style_Flag :: enum u8 {Bold, Italic, Strike, Code,
                       Superscript, Subscript, Insert, Highlight}
Style :: bit_set[Style_Flag]
Syntax :: enum {Typst, Typst_Fragment, Typst_Math, Latex, Latex_Math}
Placement :: enum {Inline, Display, Block, Standalone}
Request :: struct {syntax: Syntax, placement: Placement, at: Anchor, body: Span}
Run :: struct {at: Anchor, text: Span, style: Style, linked: bool,
               href: string, request: int}
Block :: struct {kind: Kind, at: Anchor, text: string, runs: []Run,
                 level, depth, quote_depth: int, marker, target: string,
                 request: int, footnote: string}
Numbering :: enum u8 {Decimal, Alpha_Lower, Alpha_Upper, Roman_Lower, Roman_Upper}
Enclosure :: enum u8 {Period, Paren, Parens}
Ordinal :: struct {numbering: Numbering, enclosure: Enclosure, value: u64}
roman_value :: proc(s: string) -> u64
list_continues :: proc(prev, next: Ordinal) -> (a, b: Ordinal, ok: bool)
Limits :: struct {source_bytes, depth, blocks, runs, requests, cooked_bytes: int}
DEFAULT_LIMITS :: Limits{
    source_bytes = 8 * 1024 * 1024, depth = 64, blocks = 131072,
    runs = 524288, requests = 65536, cooked_bytes = 32 * 1024 * 1024,
}
Document :: struct {storage: ^Document_Storage}
Result :: struct {storage: ^Result_Storage}
MAX_RENDER_REQUESTS :: 64
MAX_RENDER_BODY_BYTES :: 65536
MAX_RENDER_TEXT_BYTES :: 65536
MAX_RENDER_PAGES :: 32
MAX_RENDER_PAGE_DIM :: 8192
MAX_RENDER_PIXELS :: 16_000_000
MAX_RENDER_PNG_BYTES :: 64 * 1024 * 1024
parse :: proc(source: string, allocator: runtime.Allocator,
              format := Format.Djot, limits := DEFAULT_LIMITS) -> (Document, Error)
source_text :: proc(d: ^Document) -> string
blocks :: proc(d: ^Document) -> []Block
requests :: proc(d: ^Document) -> []Request
image_targets :: proc(d: ^Document) -> []string
destroy :: proc(d: ^Document)
```

Document_Storage and Result_Storage are private records containing the
allocator and owned buffers. Treat storage pointers as opaque. For nil
pointers and zero owners, source_text returns "", blocks, requests and
image_targets return nil slices, view returns Reply{}, and destroy and
result_destroy do nothing. This zero reply has no successful payload.
render on a nil or zero document returns (Result{}, .Bad_Index) without
allocation or callback. An empty successful parse still preserves source_text.

Document and Result each have one owner. Return by value once, pass by pointer thereafter,
never shallow-copy live owners. Use private storage and read-only by contract
views. Inputs need only survive the synchronous call. Retain source, cooked
text, arrays and generated markers with the supplied allocator, which must
support free and outlive the owner. Use indices while growing pools and fix
views after freezing. A source slice for a link or body is safe only against
the retained copy. No aliases into temporaries or caller input. Destruction
frees each allocation once and zeros the owner, safe again on zero. No global
state, hidden scratch allocator or retained callback context. Consumers can
keep multiple documents alive. Earlier views survive rendering and errors,
expire on destruction. No asynchronous work or cancellation token.

All spans are half-open byte intervals on scalar boundaries. Source offsets
refer to the original bytes, including CR in CRLF. A line is the number of
LF bytes strictly before lo, starting at zero. Block anchors start at their
first contributing syntax (including heading, list, quote or fence opener)
and end after the final contributing byte, excluding the final line ending
except for an opaque tail consumed to EOF or a standalone document. Inline media start at their own
opener. A resumed paragraph starts on its actual continuation, never the last
media line by default. Run anchors enclose their contributing source, including
escape prefixes and joined line breaks. Container decoration may lie outside
the first/last run. Source envelopes can contain skipped markup. A run's
`text` indexes **its block's cooked text**, never source. Joining slices in
order must reproduce the whole block byte for byte without gaps, overlap,
empty runs or split scalars. All nonempty blocks have runs. Only rules,
empty-alt images and deliberately empty literal code may have empty text.
Suppress empty prose. Retain empty structural markers visibly as literal
text if they have no payload.

Use -1 for absent request indices. Each closed recognized embed has exactly
one owner in reading order, an inline run or a Typeset block. The request
anchor covers the complete syntax, body excludes delimiters, keeps original
newlines and interior whitespace (fence body starts after opener EOL and
ends at closing line start). Display math uses a block. Default text for
closed requests is the exact body trimmed of outer ASCII whitespace, or the
whole original construct if that would be empty. Inline fallback is a code
run preserving outer style and link. Only inline math sets
run.request >= 0, with block.request = -1. A Kind.Typeset block owns
block.request and its sole fallback run has request = -1 and style
`{.Code}`. Nonempty Kind.Code has one plain run with style `{}` as in
Rust Block::plain. Neither block style inherits a surrounding link.
Unknown explicit language blocks and unclosed constructs have no request.
Keep original source accessible even when projection drops decorations.

`image_targets` is the frozen projection of Image.target, one entry per
committed Image in block order, including duplicates and empty alt. No second
scanner or provider call. For an assets-only read, parse, borrow the projection,
copy if needed, then destroy. Non-Djot formats give zero targets and a single
opaque standalone request for nonblank valid input. Empty and whitespace-only
documents succeed with no blocks or requests in all formats.

Use exactly space, HT, CR and LF for ASCII whitespace in blank checks,
outer trimming, style edges, request rejection and provider Text validation.
Horizontal syntax uses only space and HT. U+3000 and NBSP are content.
For nonblank Format.Typst and Format.Latex emit one Kind.Typeset with
matching syntax and Standalone placement. Both block and request have
at.bytes = [0,len(source)), line = 0 and request.body spans the same
bytes. Only block.text is outer-trimmed, with the run anchored to those
retained bytes.

### Explicit rendering boundary

```odin
Page :: struct {png: []u8, width, height: u32}
Status :: enum {Text, Pages, Unsupported, Rejected, Invalid_Result, Limited}
Reply :: struct {status: Status, text: string, pages: []Page}
Provider :: struct {
    data: rawptr,
    inline_math: proc(rawptr, Request, string) -> Reply,
    typeset: proc(rawptr, Request, string) -> Reply,
}
render :: proc(d: ^Document, index: int, provider: Provider,
               allocator: runtime.Allocator) -> (Result, Error)
view :: proc(result: ^Result) -> Reply
result_destroy :: proc(result: ^Result)
```

One call handles one indexed request. Reject out-of-range indices first with
Bad_Index and zero result. Skip callbacks for blank bodies, request ordinal
above 64 (one-based) or raw body over 65536 bytes, returning Rejected for
blank, Limited for either cap (caps first). Expose caps as constants. For
inline LaTeX math prefer inline_math if set, otherwise use typeset. Only the
former accepts Text, only the latter Pages. Missing procedure gives Unsupported.
Call at most once with borrowed request and raw body. A rejection never
triggers a second provider. No provider is included. This is a trusted
synchronous adapter contract, with no assumption that untrusted source has
passed an engine's syntax gate. A future provider must independently enforce
resource and language safety.

Provider owns returned buffers, valid until the next call on that context
or its release by the host. No stack temporaries, concurrent reuse, reentry
or mutation of document. Validate success before copying. Require exactly
one matching payload, nonblank UTF-8 text up to 65536 bytes or 1..32 ordered
pages with positive dimensions each at most 8192, total at most 16 million
pixels and 64 MiB encoded, each carrying the eight-byte PNG signature and
payload. Count with checked remaining budgets before scanning or copying.
No claim of PNG decoding or intrinsic size validation. Wrong variants, mixed,
empty, malformed or over-budget success give Invalid_Result for the whole
request. Honor explicit Unsupported or Rejected and discard any payload.
Other provider statuses are invalid. Copy every successful payload deeply
into an independent Result. For every semantic failure return the status
and an owned copy of the nonempty fallback in view.text, zero pages. If any
allocation fails, release partial result and report Out_Of_Memory with zero
result. The document still contains the fallback. result_destroy has the
same zeroing semantics as destroy. Provider may be released immediately
after return. Result survives document destruction.

A consumer substitutes Text at the run interval, preserving attributes and
both neighbors, or inserts each Page in order at the request anchor, with
fallback as alternative text on the first page. For failure display fallback
inline or as Code in place. Do not recompute offsets in the frozen document.
A caller testing multi-page transfer supplies tagged byte fixtures only.
Translation, macro rejection, caching, font selection, layout and PNG
generation in typeset.rs remain deferred.

## Recognition and bounds

Limits exposes source_bytes (8 MiB), depth (64), blocks (131072), runs
(524288), requests (65536), cooked_bytes (32 MiB), each default also a
hard maximum. Accept zero as a real budget. First reject negative or above
maximum settings, then source length, then validate all UTF-8 without
allocation (including opaque content, distinguishing encoded U+FFFD from
invalid bytes). Only then stage source and output. For each transition
check depth, then output counts and bytes before reserving storage. Report
the first failing operation in scan order, including allocation failure on
earlier staging. No speculative callback, partial document or truncated asset
list on error. Return a zero owner, defer cleanup on every unsuccessful path.
Use `amount <= cap - used` after validating used, including capacity growth
and multiplication by element size. Saturate ordered numbering at max u64,
preserve overlarge initial numerals as literal. Host int is 64 bits. Count
all generated display bytes including markers, cooked destinations and
separators. Requests above the render cap remain visible and discoverable
as requests up to the document limit. Hard parse errors differ from local
literal recovery and renderer failure.

1. Scan physical lines once, recording starts and payload ends. Split on LF,
   strip its paired CR only for recognition, preserve lone CR as content.
   No phantom block after trailing LF. Advance line and byte together. Resolve
   later anchors using carried line indices or a monotone merge with starts,
   never a prefix rescan per block. In prose use one space per soft break,
   LF for backslash-EOL, NBSP for backslash-space. Preserve Japanese bytes,
   combining sequences and emoji without normalization. Code preserves line
   breaks and spaces, including the newline before the closer.
2. A line of three or more colons alone opens a classless div, which is
   transparent: its fences show nothing and its content is parsed as blocks
   ([contract](../../docs/migration/emaki-djot-rest.md), awaiting independent
   review, as are the other changes that name it). Open lengths decrease
   inwards, a bare run closes the outermost div of its quote depth that is not
   longer, a div ends with its quote or item, and each counts toward depth.
   In opaque block mode only a matching closer matters. At block start after
   container prefixes recognize maximal backtick or tilde fences of at least
   three and colon divs of at least three with a single class of ASCII letters,
   digits, colons, underscores or hyphens. Space before the class is optional.
   Match the same character,
   at least opener length and only trailing horizontal whitespace. For nested
   colon divs track labeled opens and matching closes bounded by depth. A
   recognized language div instead closes at the first bare fence at least as
   long as its opener, and the then unmatched closers that directly follow are
   consumed. Keep literal fences inside a div inert with respect to div closers. Recognize
   exact case-sensitive first info word `typst` or `typ` as Typst_Fragment,
   `typst-math` as Typst_Math, `latex` or `tex` as Latex, `latex-math` as
   Latex_Math for either fence or div. A closed unknown div
   emits one Kind.Code from opener through closer excluding its final EOL,
   with no request or inner discovery. This deliberately differs from
   djot.rs, which leaves unknown divs transparent to jotdown events.
   Other code/raw fences show literal body. A closed raw (`=format`) fence
   drops the final line ending of that body.
   EOF while open shows Code from opener to EOF including the opener and
   suppresses all inner discovery. Never resume prose inside a rejected,
   over-budget or unclosed typesetting region.
3. Outside opaque mode flush on blank, structural change or media. Recognize
   repeated quote prefixes, ATX headings (hash run followed by whitespace,
   clamp to 6), thematic breaks (at least three identical dash or star
   markers with optional spaces, before list detection), then list markers
   and ordinary prose. Group same-context continuation lines. An unmarked line
   that starts no block inherits the previous line's quote depth, including
   after a bare quote prefix. An unmarked blank clears it.
   Changes from [the added constructs design](../../docs/migration/emaki-djot-constructs.md)
   await independent review. An ATX heading stays open: a hash line with the
   same run length, or prose, continues it (soft break). Other block starts,
   another run length, a line that is one attribute set, and a
   blank line end it. `^ text` is prose inside a heading. At each list level
   store marker column, content column, bullet or first and previous ordinal.
   Tabs advance to the next multiple of four. A marker at the parent content
   column opens a child, as does one to the right of the marker after a blank.
   A dedent to or before the marker ends an item. Process block starters on
   list marker lines, carrying the item marker to the next paragraph, term,
   caption or footnote definition at that item depth. An ordered marker is a decimal, one ASCII letter or 1 to
   13 roman digits of one case, followed by `.` or `)`, or enclosed `(x)`. A
   first letter among ivxlcdm or IVXLCDM selects roman. A sibling continues
   the list when `list_continues` accepts it, which may reread the first item
   (`i.` then `j.` is 9, 10; `c.` then `d.` is 100, 101). Numbers are formatted
   after all input, displayed in decimal and saturate at max u64. A decimal
   dot or parenthesis marker and a bullet interrupt open text; a letter, roman
   or enclosed marker does not. Text is open when a group is active that is
   not a row or heading and the line is right of the current item's marker
   column. Dash, plus and star bullets display •, task prefixes
   [x], [X], [ ] display [x] or [ ]. List depth starts at zero, quote_depth
   counts prefixes. List item wins over Quote. Indented prose continues the
   item. Blank-separated following prose gets no repeated marker. A bare quote
   prefix line between nonempty quoted lines of matching depth breaks the
   paragraph. `> a\n>\n> b` yields two Quote blocks "a" and "b" on lines
   0 and 2. Otherwise an isolated empty marker line such as `# `, `- `,
   `1. ` or `>` becomes a plain Paragraph of the original line excluding
   EOL, retaining spaces, with zero context and no list advancement.

   On Image or display math, flush the preceding nonempty fragment with
   its original kind and preserve spaces on both sides in their respective
   fragments. Resume as Paragraph even in Heading, Quote or List_Item,
   following the Rust flush behavior. Carry depth and quote_depth through
   the media and resumed prose, clear level and marker on both. No empty
   prefix or repeated marker if media comes first. Thus `> - a ![](x) b`
   gives List_Item "a " (•), Image "", Paragraph " b", all at quote_depth
   1 and depth 0. Continue active inline styles after the split.
4. Tokenize each prose group in source order. Escaped ASCII punctuation is
   literal. Maximal backtick runs pair only with equal runs. One or two
   immediately preceding unescaped dollars introduce inline or display
   Latex_Math. Count a maximal unescaped dollar run once. Three or
   more dollars remain literal and following ticks open ordinary code.
   Bare dollar text remains text. Code and math interiors are
   opaque. Unmatched code/math openers preserve the original remainder of
   the group as code, with no inner targets. Do not reinterpret suffixes
   of a huge delimiter run. Recognize balanced direct `[label](href)` and
   `![alt](target)` with escaped delimiters, nested target parentheses and
   optional balanced trailing attributes such as `{width="80%"}`. Consume
   attributes without display or discovery. Store unresolved destinations
   with only punctuation escapes removed. Empty destination remains empty.
   Preserve styled label/alt and soft breaks, never discover nested media
   in alt, destinations or attributes. Inside committed labels and alts,
   both math forms remain exact literal syntax with inherited style plus
   Code and no request. Nested media stays literal without splitting,
   except for the complete linked-image form `[![alt](src)](href)` which
   emits one Image with the outer link on its alt runs. Decide from paired
   token indices before emission. Malformed explicit destinations stay
   literal through group end without committing their link or image.
   For an immediate trailing attribute, commit the closed destination.
   Scan braces once, ignoring escaped braces and braces inside matched
   double quotes (an unclosed quote consumes the tail). If EOF of the
   group arrives before balance, end the link or image at the closing
   parenthesis and emit the entire suffix starting at the brace as literal
   unlinked prose, with no inner recognition or retry. Thus repeated
   `![a](x){` discovers only the first x within the depth budget.
   Excessive brace nesting still fails with Depth_Limit. A balanced attribute extends
   the construct anchor. Unmatched ordinary brackets or styles stay visible.
5. Pair nonempty `*strong*`, `_emphasis_`, `{-delete-}` with a bounded
   stack, closing only the top compatible opener, no whitespace at inner
   edges. Each star, underscore, caret or tilde can pair individually.
   `**bold**` yields a bold run at bytes [2,6) and a block at [0,8).
   Unmatched signs remain visible, including excess signs in runs beyond the
   stack budget. Block rules take precedence on rule lines. Restore prior
   style/link on close. Closed code spans retain LF. Apply
   inherited attributes to literal code. Never allow style state to leak past the group. Flush
   surrounding prose before and after images and display requests. Merge
   consecutive ordinary fragments only in the same block with identical
   style and link identity, contiguous cooked offsets and ordered source
   ranges. Use stable link occurrence IDs for O(1) comparison. Keep
   separate request runs and distinct link occurrences even for equal URLs.
   Extend end offsets only, keep original start and line. No empty runs.
   Also pair `^x^` and `~x~` (no space just inside, not empty)
   and `{^x^}`, `{~x~}`, `{+x+}`, `{=x=}` (not empty, inner spaces allowed)
   as Superscript, Subscript, Insert and Highlight. `^}`, `~}`, `+}`, `=}`
   are always closing tokens. `{-x-}` follows the same rules, and the last dash
   before `}` belongs to `-}`. An opener with no possible later closer is not
   pending, so it cannot reach the depth limit. In a table row no style
   crosses a cell border. `<x>` with `:` or `@` and no whitespace or `<`
   inside is an autolink whose text and address are x.
   By the [rest contract](../../docs/migration/emaki-djot-rest.md): `{=name}`
   directly after closed code or math makes it raw inline, shown as plain text
   in the inherited style with no code style or request. `{*x*}` and `{_x_}`
   pair as Bold and Italic; `*}` and `_}` are always closing tokens. Valid
   attribute sets `{.class #id key=value %comment%}` are shown as nothing after
   inline content and on a line of their own, and an invalid set stays visible.
   Content made only of nothing, or of sets without an element, does not pair.
6. At the start of a nonopaque line after container prefixes, `: term` with
   horizontal separation and nonempty content produces Paragraph text "term".
   `^ caption` with one blank does the same if the last block of its container is
   a table, also over blank lines. Elsewhere `^` stays text. In a quote both are
   Quote blocks. Where no text is open, `[label]:`
   (nonempty label ending at the first `]`, without a leading caret) is a link definition. Its
   address is the trimmed rest plus indented continuation lines, joined without
   separator. It shows nothing. `[^label]: content` is a footnote definition:
   the marker is removed, the first block records `footnote` and later blocks
   stay in place. An empty one stays visible. In prose render standalone `[^label]` as
   `[label]` and preserve `:symbol:`. In a dot run, turn each group of three
   into an ellipsis and keep the final one or two dots. For two or more
   hyphens, use em dashes if the run divides by three, otherwise use en
   dashes if it divides by two. For the remaining odd lengths, put em
   dashes first and end with one or two en dashes. Reserve the last dash
   of a run before a closing brace for `-}`. Pair straight single and double quotes of the same
   kind within a group to ‘…’ and “…” (ignore intraword apostrophes,
   leave unmatched quotes literal). `{'` and `{"` always open and `'}` and `"}`
   always close. Single quotes around nothing are two closing quotes. Skip escaped and opaque tokens.

   A simple row starts and ends with unescaped pipes and has cells of at least
   any length (an empty cell is a cell, no separator before the row's first
   text). Pipes outside code spans and escapes split the row before any other
   inline syntax. Emit a Paragraph with plain `  |  ` separators.
   Look ahead one physical line in the same context. If a row of any
   cell count consists solely of one or more dashes per trimmed cell
   (e.g. `|--|--|`), each optionally with a leading and trailing colon,
   suppress that line and add Bold to the preceding row's cells only. Such a
   line without a row above shows nothing. Several such lines in a row belong to
   one table, and the last one sets its columns.
   Alignment is not stored. Test before smart substitution. Never split a literal,
   attribute or destination on a pipe. `[text][label]`, `[text][]` and their
   image forms resolve to the last definition of the label, matched by exact
   bytes, wherever it stands, else to `#id` of the last heading with that text,
   else to the label itself. Heading identifiers are unique in source order.
   The text of a reference may be empty. A collapsed label is the plain text of
   the brackets. An explicit label retains raw escapes and code-span bytes, and
   square brackets inside it balance.
   Footnote labels also accept backslashes and backticks. Full jotdown grammar and block starters on a footnote marker
   line are outside this subset; the remaining gaps are listed in the rest
   contract.
   Leave unsupported text visible. Record these differences and any further
   gaps in tests.md before handoff.

### Work and progress invariant

Use iterative scans with monotonically increasing cursors. At byte position
i < n a recognized token consumes a positive width at most n-i. Otherwise
consume one validated scalar. At EOF perform a single flush. Empty lines
consume their terminator. Zero-width stack reductions must pop a frame.
Bound total active container, delimiter and destination nesting by depth,
including pending unmatched frames. Do not recurse on input. Scan a maximal
style run once and reserve stack space only up to the remaining candidate
closer count and the run budget. Collect matching bracket
and style indices in a forward stack pass and apply only matched styles on
emission. For opaque backticks consume candidate runs once until exact
width or group end. Skip escapes and opaque regions while pairing. Parse
destinations and attributes once on commitment to their opener. Never retry
an unterminated suffix from every bracket. Do not scan every possible
prefix for a rule or list marker. Keep line classification and lookahead
to a fixed number of passes. Charge pops to pushes, byte copies to disjoint
spans and geometric growth, and output to cooked budgets. No repeated
concatenation, per-scalar allocation or hashing of long links per run.
Use bulk spans and grow contiguous buffers geometrically with checked,
fallible reserve. Temporary token/line arrays bounded by source length plus
one, stack by depth, target count by blocks. Time and space O(n + output)
excluding provider work. Instrument production scan steps, delimiter probes
and growth in tests so doubling hostile input checks work counts as well
as termination. Include allocation counts for large plain text.

## Independent expected behavior

Use verbatim source fixtures from the nine tests in tests.rs. Hand-write
expected records, including text, flags, offsets, anchors, request bodies
and targets. Never derive expected records by parsing the fixture. Each row
below is a required named case. verify_rasters is a helper, its PNG and
positive size assertions belong to engine integration.

| Rust test | Native expectation and deferred assertion |
|---|---|
| djot_structure_anchors_and_styles | Exactly five blocks on lines 0,2,4,5,7. H1 日本語, paragraph `Strong emphasis label.` with bold [0,6), plain [6,7), italic [7,15), plain [15,16), linked [16,21) to https://example.org and plain [21,22). Two depth-zero • items item and another. Image photo, target photo.png once, no width attribute text. |
| standalone_typeset_pages | Typst Test drawing and LaTeX Orbit document each give one opaque standalone request, line 0, full source body, no targets. One actual raster each deferred. |
| rejected_inputs_remain_visible | Exercise all five Typst inputs (read, import, while, eval, broken rect) and recursive LaTeX newcommand verbatim as standalone fallback. Closed Djot typst div body `#rect(\n` on opener line 0 shows `#rect(` on rejection then paragraph After line 4. Verify missing and rejecting provider separately. Actual compiler rejection deferred. |
| djot_embeds_and_literal_code | Five requests in order on lines 0,2,4,8,13. Inline `a = v^2/r`, display `F = G\frac{m_1 m_2}{r^2}`, Typst_Math orbit equation, Typst_Fragment rect and circle, Latex kinetic energy. Check every byte including final LF in div bodies. Text substitution gives exactly `The acceleration is formula.` with four remaining page requests, otherwise five eligible for pages. Code line 17 contains exactly `::: typst\n#circle(radius: 100pt)\n:::\n`. Actual four/five rasters deferred. |
| fenced_math_has_compact_dimensions_and_unclosed_source_is_visible | Backtick Typst_Math line 0 body `x^2\n`, then Code line 4 exactly `::: latex\n\frac{1}{`, no second request. Width 1..300 deferred. |
| images_without_alt_remain_visible | One Image line 0, zero runs, empty text, photo.png once. |
| explicit_page_break_is_preserved | One standalone Typst body preserves First, #pagebreak() and Second. Transfer two distinct ordered page fixtures at line 0, actual two-page pagination deferred. |
| asset_discovery_skips_typeset_and_literal_content | Typst_Fragment line 0 keeps hidden.png as opaque body, text fence line 4 keeps sample.png literally, only real.png at line 8 is an Image and target. Same source in Typst gives none. |
| embedded_drawing_uses_intrinsic_size_for_absolute_shapes | Both divs produce one Typst_Fragment each at line 0 retaining the exact absolute rect/circle or relative 50% rect and LF. Widths 192 and 960 deferred. |

### Further named test groups

* **LinesAndMerges** checks empty, whitespace, LF, CRLF, lone CR, final
  unterminated line, U+FFFD, NUL, combining and astral scalars. For
  `日\r\n本\n\n> *語*` expect paragraph `日 本` one plain [0,7)
  covering source [0,8), quote line 3 starting byte 10 with bold [0,3).
  Independently enumerate LF positions and UTF-8 boundaries for every
  anchor. Verify hard, soft and escaped breaks inside styles and links,
  same-style merging, changed link, request and image barriers, trailing
  prose, nested strike and exact restored flags.
* **Containers** checks heading levels, rules vs bullets, quoted lists,
  `3. a\n   - b\n   - c\n9. d` → (3.,0),(•,1),(•,1),(4.,0),
  tasks, dedent, tabs, numeric overflow, tables and each additional event
  above. Assert exact nonempty texts and marker values.
* **OpaqueAndAssets** checks all aliases across fence and div, unknown and
  mismatched closers, nested divs, longer fences, escaped image opener,
  inline code, display and inline math, broken syntax, repeated targets,
  balanced parentheses, escaped punctuation, Japanese alt, attribute with
  image-shaped text, and images adjacent to prose. Compare exact ordered
  target slices to an independent list and to Image projection.
* **BoundsAndProgress** covers each zero, exact, one-over and invalid
  budget, combined errors, depth 63/64/65 and thousands of prefixes,
  truncated, overlong, surrogate, continuation and above-U+10FFFF bytes
  including in fences. Exercise million-byte runs of ticks, dollars,
  colons, digits, stars and escaped delimiters plus adversarial unmatched
  brackets and many short lines. Require exact success text or prescribed
  error, bounded work counts and no hang. Double repeated `![a](x){`
  and `[a](x){` tails up to 64 copies, asserting one committed construct, exact literal
  suffix and linear probe counts. Surround huge star runs with letters
  to distinguish inline behavior from thematic breaks.
* **ReviewEdges** checks each empty marker and quote separator above,
  both split forms in each heading, list and quote context, both math
  forms in links and alt, linked images, triple dollars plus ticks,
  unknown div containing a hidden image, and every item 6 trigger.
  Assert exact fields including plain Code vs Typeset flags and request
  sentinels. Check nil and zero entry points from the consumer and
  compare U+3000 with ASCII blank input in standalone, body and Text.
* **ProviderOwnership** exercises nil, rejected, unsupported, blank, invalid
  UTF-8, bad tags, malformed second page, dimensions at zero and u32 max,
  count/pixel/byte caps, ordinals 64/65, 65536/65537 bytes, both callback
  routes, multiple distinct pages, and Bad_Index. Record arguments and
  call counts. Mutate/free inputs and provider buffers, destroy owners in
  both orders, check surviving bytes and zero destruction.
* **FailEveryAllocation** counts successful alloc and resize attempts on
  rich mixed, growth-heavy, standalone, empty, text, multi-page and fallback
  paths. Repeat with failure at each ordinal over a tracking allocator,
  including resize preserving old storage. Require actual injection,
  Out_Of_Memory, zero result, unchanged surviving owners and zero leaks,
  invalid frees or hidden retries. Verify the next ordinal fully succeeds.
  Check zero-allocation paths separately.
* **ExternalPreview** imports only the public package and core/base from
  consumer/main.odin. Assert independently specified full blocks, ordered
  assets, run slices, callback substitutions, fallback and page ownership
  after freeing source. Build and run independently in both modes.

## Implementation and verification map

* markup.odin owns public records, default limits and lifetime helpers.
  scan.odin handles checked advances, line starts, fences and containers.
  inline.odin pairs tokens. emit.odin freezes output, merges runs and
  commits images and requests. render.odin validates and copies replies.
  Mark implementation helpers private. Put tests under `#+test` before
  package declarations in *_test.odin. Keep consumer, proofs and replay
  separate. No production proof runtime or bindings.
* proofs/Verified.lean defines total Nat functions corresponding to actual
  production cursor, line and append decisions. For i < n, choose proposed
  width if 1..n-i, otherwise a validated scalar width in those bounds.
  Prove **advance_strict**, **advance_bounded**, **remaining_decreases**
  and EOF stability. Prove **budget_iff** for subtraction-first admission
  with used <= cap and **append_partition** for positive cooked fragments
  (merge extends the last interval, split appends at the old end, both
  preserve exact coverage). Prove **line_prefix** by induction over consumed
  byte chunks, starting at zero and adding the LF count of each disjoint
  chunk, yielding the LF count of the entire consumed prefix. Derive CRLF
  counts once and line <= offset. State scalar-width and machine bounds
  explicitly. No axioms, sorry, admits or replacement implementations.
  This proves the arithmetic and sequence model. UTF-8 validation, actual
  token recognition, allocator behavior and machine correspondence still
  need native tests.
* proofs/Oracle.lean imports the audited module and emits concrete keyed
  inputs and expected results from those definitions. Include EOF, invalid
  proposals, widths 1..4, zero, exact capacity, overrun, max signed int,
  merge and split, empty, Japanese, CRLF and multiple LF chunks. Compare
  every field to the actual helpers used in production via package tests
  and to public parse offsets on applicable documents. Check a fixed key
  manifest, counts, uniqueness, input identity and complete consumption.
  Never run an independent Odin reimplementation as the actual side.
* markup.qnt models a finite alphabet of physical line fragments. Include
  blank, prose, visible A/B images, escaped and code images, inline math,
  opening text fence, typed fence and div, matching and mismatched closes,
  nested div, and reset. Use short fixed literals with explicit LF and
  known byte lengths. State starts with op init and empty source. Each
  append records op and all inputs in the post-state. Track offsets, line,
  mode, opener, depth, committed block summaries, ordered targets, request
  syntax/body/line and pending literal tail. Define EOF projection after
  every prefix, replacing tentative unclosed Code only upon closure.
  For example append `::: typ\n`, `![](a)\n`, `:::\n`, `![](b)\n`.
  The first two prefixes each have a single Code containing the entire
  prefix, no request and no target. The third has one Typst_Fragment at
  line 0 with body [8,15) and no target. The fourth retains that request
  and adds Image b at byte 19 on line 3. Assert these intermediate states
  in typedCloseTest.

  In both directed and random step, derive ordinary from the current
  mode and token. It means an outside prose, image, escape, code-span
  or inline-math line. Guard append by `!failed && lines < 40 &&
  !(previousOrdinary && ordinary)`. After append set previousOrdinary
  to ordinary. Blank lines, structural opens, opaque body lines and
  closes clear it. Enable closer-only tokens only in opaque mode.
  An outside blank consumes one LF without output. Thus visibleOrderTest
  uses image A, blank, image B while typedCloseTest needs no extra LF.
  Test joined lines separately in LinesAndMerges, including
  `prose\n![](a)\n` → Paragraph "prose " and Image a.
  Set production depth to two for replay. The third nested opener
  yields Depth_Limit and zero output. Keep reset unconditionally enabled
  as a separate step alternative, including init, failure and 40 lines.
  It records op reset with empty input and restores empty source, zero
  counters, outside mode, false previousOrdinary and no error. Exercise
  both depth recovery and 40 blanks followed by reset (saturationTest).
  No TLC claim. Assert safe after init and every step,
  including monotone anchors within source, no image leakage and balanced
  close/resumption.
* replay/main.odin uses vendored quint-odin only here, with strict typed
  input decoding. Reconstruct source solely from operation inputs, parse
  each prefix through the public package and compare every observable
  including errors, exact visible text, anchors, requests, target order
  and counts. Derive internal control observations such as open mode by
  controlled suffix probes through production or keep them model-private
  derived expressions. Never feed expected output into actual state. Reject
  unknown, missing, duplicate, ill-typed, out-of-domain and empty traces.
  Expire borrowed rows after each callback. Directed tests
  visibleOrderTest, literalResumeTest, typedCloseTest, unclosedTest,
  inlineEscapeTest, nestedLimitResetTest and saturationTest must hit their named transitions
  and assert their end states. Require random coverage of both exposed and
  suppressed images, close and reset, and directed coverage of every mode,
  mismatch, depth rejection and recovery. Record per-case state counts
  and fail missing coverage.

### Reproducible gate for the later command node

From checkout root use the prerequisite `mise run build:port-raven`, then
`mise exec -- python -B odin/markup/check.py`. Use the prebuilt .raven/raven
as read-only input. Coordinator runs `mise run test` after review. No global
build, network installation or edits to repository tasks. On retries read
design-review.md and .raven/markup-djot-check.log if present.

1. Create a unique absolute .raven/markup-djot-<nonce> directory. Set
   ODIN_BUILD_ROOT beneath it before resolving
   `root=$(python3 -B scripts/odin_paths.py)` with original HOME. Use
   `mktemp -d "$root/run.XXXXXXXX"` for TMPDIR, TMP and TEMP. Clean only
   that private scratch on exit. Keep all logs, binaries, ITF, controls
   and modules in the unique run. Pin macOS, Odin dev-2026-12 and record
   actual tool paths/versions. Run foreground argument arrays with finite
   timeouts, reap children through terminal exit. Log complete combined
   streams to files, argv, cwd, durations, seed, hashes, expected and actual
   status, absolute log path and completion footer per command. Emit final
   manifest and gate exit status with complete log path. A missing tool,
   timeout, signal, partial log, unexpected status, skipped or empty set
   fails the gate. No ignored subprocess errors, pipelines or stale glob.
2. Default cwd is the checkout root. Run odin check and build/test with
   `-vet`, debug `-o:none -debug` and optimized `-o:speed`. Compile each
   odin test with `-define:ODIN_TEST_THREADS=1`,
   `-define:ODIN_TEST_TRACK_MEMORY=true` and
   `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. These are compiler
   settings. Verify exact named tests executed with no skips.
   In both consumer/main.odin and replay/main.odin initialize a
   mem.Tracking_Allocator over the original allocator, install
   mem.tracking_allocator(&track) as context.allocator and pass it
   to the package. Scope all runner work and deferred cleanup inside
   a returning procedure. Restore context, check len(track.allocation_map)
   and len(track.bad_free_array) are both zero on every path, log counts,
   destroy the tracker, then exit nonzero for either violation, including
   during expected mismatch runs. Require clean tracker reports.
   Use unique -out paths. Run the package-design deps.py from checkout
   root on odin/markup and its consumer with --collection emaki=odin,
   --forbid-tests-under odin, --forbid vendor/gekko and --forbid vendor/raven,
   requiring odin/markup from the consumer. Also audit odin/markup/replay
   with deps.py from root using `--collection emaki=odin --require
   odin/markup --require vendor/raven/quint-odin --forbid vendor/gekko
   --forbid-tests-under odin`. Check exact reported local directories
   including the library itself since --require matches descendants.
   Inspect direct imports and compiler closure. Exclude fixtures, replay,
   Rust and GUI from production. Run `otool -L` on both linked consumers
   from root. Require the complete dependency list after the header to
   contain only `/usr/lib/libSystem.B.dylib` and require its presence.
3. Set absolute RAVEN_TOOL_LEAN, RAVEN_LEAN_SRC, RAVEN_LEAN_OLEAN,
   RAVEN_LEAN_OUT and isolated LEAN_PATH per run. Use the absolute proofs
   directory for SRC and <unique_run>/olean for OLEAN and LEAN_PATH.
   Run from checkout root for Raven's relative audit script
   `.raven/raven lean prove odin/markup/proofs/Verified.lean` then
   `lean --root=odin/markup/proofs -DwarningAsError=true -o
   <unique_run>/olean/Verified.olean odin/markup/proofs/Verified.lean`. Require
   explicit #print axioms reports for every named theorem, only propext,
   Classical.choice and Quot.sound permitted. Run lean --run on Oracle
   against that module and the production vector comparisons in both modes.
4. Run `.raven/raven quint check odin/markup/markup.qnt`, directed
   `quint test` with Rust backend, Test$ filter, seed 194 and unique
   --out-itf paths per test and sequence. Use Raven quint simulate with
   arguments `<model> safe 100 40 194` (Rust), from the unique run with
   absolute binary and model paths and a fresh <unique_run>/.raven
   for traces.*. Validate the fresh printed trace
   directory, exactly 100 random traces of 41 states each and the directed name
   set. Replay all plus any tests/*.itf.json through both vetted binaries.
   Require per-file init and step totals to match decoded ITF. Preserve
   failing seed and path. From checkout root (relative shrink script)
   run `.raven/raven quint shrink INPUT NEW_FILE --runner BIN` with
   absolute paths for deterministic failures. Replay before and after
   correction and retain only minimized real regressions under tests.
5. Only after clean positive comparisons, tamper isolated copies. Change
   one oracle line count, one ITF target, one request line and one valid
   input token leaving its expected output untouched, separately. Demand
   exact nonzero mismatch status, vector or trace ID, step, field, expected
   and actual values in each mode. Check malformed traces fail decoding
   distinctly. Put all control sources, builds, traces and logs in fresh
   subdirectories of <unique_run>/controls. Never edit tracked files.
   * Copy Verified.lean to lean/Verified.lean, append a named false
     theorem asserting advance from zero by one in one byte stays zero
     with a failing proof by computation. Repeat Raven prove from root
     with separate SRC, OLEAN, OUT and LEAN_PATH for this copy. Require
     nonzero elaboration at the appended theorem's exact location.
   * Copy markup.qnt to quint/markup.qnt keeping module markup. Conjoin
     “targets is empty” to safe. Typecheck first, then run Rust Quint
     from the control directory with seed 194 and isolated ITF output.
     Require nonzero invariant failure and a witness whose first failing
     state has a visible target. Replay its inputs against the original
     production projection and verify the original safe conditions.
   * Create leak/leak_test.odin with `#+test` importing emaki:markup.
     First require a clean test parsing nonempty prose and destroying
     the owner. In a second isolated build omit destroy only. Require
     nonzero exit and a leak diagnostic naming that test with positive
     outstanding bytes in both modes. No control code enters the library.

   Crashes, unrelated build failures and unrelated diagnostics never
   count as controls. Rerun
   pristine comparisons. Summarize exercised cases, limits, proof scope,
   sampled coverage, remaining differences and final evidence in local
   implementation.md and tests.md during implementation.


## Pipe tables and editor geometry

`pipe_table_read` recognizes a header and delimiter in a caller-supplied Markdown block. The caller finds the block, strips prefixes, and reads inline syntax. Cells carry trimmed original byte spans and runs into the owned cooked text.
