# Decorations and palette

Design only for Odin dev-2026-12 on macOS Metal. Reviewed against
`.raven/emaki-baseline` at `6937479`, specifically emaki-core's `decor.rs`,
`palette.rs`, `doc.rs`, proofs `Emaki/{Decor,Doc}.lean` and the plain and rich
emaki-gpui text elements. Local contracts are `../document/document.odin`,
`../highlight/types.odin`, `../metalview/syntax.odin` and `../editor/design.md`.

The future package owns data and pure transformations. Import `../document`.
Keep editor transactions, history policy, tokenization, display mapping,
shaping and painting with their existing owners. No Metal dependency, GUI,
build changes or edits outside this package. The coordinator owns integration
and the full suite.

## Reviewed store invariants

- Use absolute zero-based UTF-8 byte offsets (`uint`). A mark is a half-open
  pair plus style. Preserve independent presence for color, background, weight
  (normal/bold), font style (normal/italic), underline (RGBA and u8 thickness),
  strike color, f32 opacity and f32 minimum width. Line formats carry a position,
  background, color, weight, font style, opacity, bar color and width, gutter
  marker (string and color) and gutter background. Resolved formats substitute
  a zero-based line for the position. Explicit normal, transparent, zero and
  empty string values differ from absence.
- A new store has two empty owner tables and revision zero. Each set replaces
  exactly one table entry. Stable-filter marks by `from <= to <= doc_len` and
  formats by `pos <= doc_len`. Keep empty owners, zero-length marks even without
  width, duplicates and numeric offsets inside scalars. Length alone cannot
  validate a scalar boundary. Never slice text using unchecked decoration offsets.
- Increment u64 revision once per successful set (even identical), once per
  clear of an existing entry in that table and once per mapped edit if either
  table has any key, including an empty list. Keep keys when mapping drops
  everything. Missing clears and mapping an ownerless store do nothing.
  Reject a required increment at maximum revision before mutation.
- Both all-marks iteration and full format resolution concatenate lists by
  ascending owner bytes (Rust BTreeMap string order), then original list index.
  Never sort the public result by position. Resolve each anchor through
  `document_line_at_offset`, retaining every match. LF belongs to the previous
  line and a trailing LF starts an empty line. The GPUI callers select the
  **first whole format** on a line. Later formats do not fill missing fields.
  For overlapping marks, visit every active mark in order. Later present fields
  override earlier ones. The plain caller applies color then alpha per mark,
  so collapsing all opacity factors before choosing a color can change the result.

### Mapping through one accepted edit

The caller supplies the edit in old coordinates and keeps its insertion alive
through mapping. Use `document.edit_map_pos` twice, **After for start and Before
for end**. The document range helper has the opposite biases. For edit [f,t)
and k inserted bytes, positions before f stay fixed and those after t shift by
k minus the removed length. For f < t the endpoints map to f and f+k under
both biases. Strict interior points and a pure insertion point map to f for
Before and f+k for After.

Given mapped endpoints a,b, drop iff a >= b and minimum width is absent.
Otherwise emit [a,max(a,b)) with unchanged style. Drop line anchors iff
f < pos < t, including on replacement. Map survivors with Before. Preserve
relative order. Separate dropped results from arithmetic errors. Preflight all
mappings before in-place compaction, then release discarded markers exactly once.
Read any aliased insertion length before freeing storage it might reference.

For valid input bounds and a well-formed edit, each endpoint lies within
N − (t − f) + k, hence so does their maximum. This guarantee is conditional.
A document reset or history restore may leave stale offsets. Preserve raw
entries, use the document's EOF clamp for full line resolution, and map stale
positions numerically with overflow checks. Never silently apply an inferred
edit on reset. Invalid or rejected document edits must not trigger mapping.

## Palette and precedence

Expose straight f32 RGBA construction without implicit clamping, u8 conversion
by division by 255, alpha replacement and scaled alpha (clamp the result).
Trim outer Unicode whitespace, require # and parse RGB shorthand (nibble × 17),
RRGGBB or RRGGBBAA, case insensitive, default alpha 255. Match Rust's two-byte
radix parsing including a leading plus followed by one hex digit in a pair.
Reject malformed and non-ASCII payloads safely even where Rust byte slicing
could panic. Return explicit absence on failure.

Use the baseline f32 operation order and coefficients. Clamp sRGB inputs,
use the inclusive linear branches at 0.04045 decode and 0.0031308 encode.
Luminance weights decoded RGB by (0.2126, 0.7152, 0.0722), ignoring alpha.
Contrast is (lighter + 0.05)/(darker + 0.05), dark ink wins ties. For OKLab
decode, transform to LMS, cube-root and transform again. Invert with the
baseline inverse matrices, cubes and clamped encode. Mix in Lab with clamped
t and interpolate alpha separately, clamping on reconstruction.

Default and fallback must agree on text, gutter, gutter_bg, cursor, composition,
label_fill, label_text, handle, selection, background, active_line, status_bg
and status_text. Supply all 23 standard and seven json-* colors, exact string
lookup returning a copied optional color and independently customizable token
tables including arbitrary keys. Use static defaults with owned overrides and
explicit removal, or an independent owned copy of the defaults. Lookup never
clones keys. Accept highlight's static tag strings and expose straight
`([4]f32, bool)` for syntax consumers. Unknown tags leave base ink unchanged.
Metalview's white-background colors differ (keyword #7131A1 versus fallback
#81A1C1). Keep its policy intact. A caller can supply those colors as overrides.
Line tokens are line-relative bytes and require a checked line-start addition.

Take the last present value in each chain, starting from a required default.

| Resolver | Increasing priority |
| --- | --- |
| Plain color | default, syntax, line, mark |
| Rich color | default, syntax, block text, inline, line, mark |
| Plain weight | default, line, mark |

Combine opacity by multiplying individually unit-clamped inputs and clamping
the product. Keep this helper distinct from scaling an existing alpha.

## Ownership and viewport access

Use caller-provided allocators stored with each owning store, palette, result
and index. Treat owners as move-only with explicit independent deep clone.
Destroy recursively and zero, safe again on zero. Clear by owner releases only
that family's entry. Copy retained keys, lists, token names and nested marker
bytes. All-marks traversal borrows until successful mutation or destruction.
Full resolution returns caller-owned rows with independent marker strings.

Inputs may alias any current entry, including a substring of a replaced key or
marker. Validate sizes, conversions to int and capacity products, stage all
copies and replacement containers while old inputs remain live, then commit
without fallible work. Free only staged allocations on failure. Preserve old
contents, revision, borrows, cached queries and existing output on OOM or
overflow. Do not resize live borrowed storage before the last possible failure.
Serialize mutations and reads. Retain no document text or replay arena data.

Prepare a reusable index once per store identity and revision, document identity
and caller-supplied document generation. Document has no intrinsic revision.
Reject stale handles before dereferencing borrowed entries, even after a
same-length newline move. Discard handles at owner teardown. Stage rebuilds
separately. A failed rebuild cannot authorize reading the old index for a new key.

Assign each entry its canonical traversal ordinal. Index positive spans by
start with subtree maximum end, points separately by position, and resolved
formats by (line, ordinal). For a valid nonempty byte window [lo,hi), report
spans with start < hi and end > lo, including long spans starting above the
viewport. Intersect with current document bounds for coverage only. Query
width-bearing points separately, including an explicit EOF point query for
the last row. Exclude out-of-document points. Empty windows have no span hits.
Return original entries in ordinal order, including duplicates. Binary-search
line buckets and restore ordinal order for a multi-line full-order query.
Prune disjoint subtrees and sort only hits in reusable caller scratch.
Prepare boundaries and active marks per row or run. No whole-store scan per
row, allocation per glyph or token lookup, or text slicing at stale endpoints.

## Acceptance matrix

| Area | Required observations |
| --- | --- |
| Rust fixtures | Delete [1,6) over [2,5) and expect no mark. Exercise every presence mask for all three resolvers, explicit normal over bold, transparent over opaque, opacity (-1,2) → 0 and (2,0.5) → 0.5. |
| Mapping | In a猫🙂 followed by LF, [1,4) covers 猫. Insert 🙂 at byte 1 → [5,8), at byte 4 → [1,4). Replace [1,4) by é → [1,3). Check interior anchors, both endpoints, reversed mapped endpoints with present zero width, empty edits and rejected split-scalar edits. |
| Order and revision | Insert z then a with unsorted overlapping marks and repeated formats on one line. Check later mark fields, first format, duplicates, independent same-key clear, empty filtered set, absent clear, no-op map and overflow rollback. |
| Staleness and scale | Shrink without mapping, resolve past EOF, move LF at fixed length, test CRLF, empty last line and stale generations. Compare indexed results with a full ordered filter on random windows, ties, touching edges and nested spans. Count visited nodes on sparse large inputs and allocations during warm reads. |
| Ownership | Mutate and free source buffers, replace using own borrowed slices, clone then destroy original, retain resolved markers across clear. Fail each allocation in turn on insert, replace, clone, palette update, resolution and index rebuild. Compare state and old borrows, retry, double destroy and require zero leaks. |
| Colors | Check #aBc, #11223380, whitespace, invalid widths, digits and UTF-8, plus-pair behavior, alpha clamps, transfer thresholds, all fallback fields and 30 literal RGB triples against independent Rust fixtures. Check every highlight tag, unknown, override and removal. |
| Numerics | Black/white luminance within 1e-6 and contrast 21 within 1e-3. #FDE047 picks black, #1E1B4B white. Test ties, #2B8AEF round trip and white mix endpoints within 1e-3, midpoint against Rust, gamut clipping and alpha interpolation. |

### Verification obligations

In `proofs/Decor.lean` specialize the baseline length model to natural byte
counts. Prove mapping bounds, collapse and minimum-width retention, anchor
survival and bounds, and all precedence cases including fallback. Prove
fixed-point opacity bounds, commutativity and identity at 1000 as in Decor.lean.
Audit through Raven with no admissions or new axioms. These statements do
not establish native f32 behavior, UTF-8 validity, allocator safety or indexing.

In `decor.qnt` model bounded ordered lists per owner, explicit key presence,
document bytes, edits, resets, revision and queries. Record op (initially
"init") and all inputs. Check `safe` against independent mapping, filtering,
order, revision and resolution rules, conditioning bounds on freshness.
In `replay/main.odin` drive real document and decor operations solely from ITF
inputs. Compare initialization and every step including status, actual text,
revision, keys, ordered marks and styles, anchors, resolved rows and query
outputs. Include a negative control that detects a wrong bias or reversed owner
order. Retain failing seed and ITF under `.raven` and minimize before regression use.

Planned foreground checks from the repository root, **not run in this design
step**. The implementation, proof, model and runner are pending.

```sh
odin test odin/decor -vet -out:.raven/decor-unit > .raven/logs/decor-unit.log 2>&1
.raven/raven lean prove odin/decor/proofs/Decor.lean > .raven/logs/decor-lean.log 2>&1
RAVEN_RUNNER=odin/decor/replay .raven/raven quint test odin/decor/decor.qnt safe 100 60 12345 > .raven/logs/decor-quint.log 2>&1
```

Record each final exit status and complete log path. Require the axiom audit
and actual replay completion. An incomplete log is inconclusive. Keep generated
artifacts under `.raven`. The coordinator runs `mise run test`.
