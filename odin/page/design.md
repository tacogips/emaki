# Page core for Bukko

Design for review before implementation, targeting Odin dev-2026-12. The reference is
`../emaki-legacy` at `6937479572a8e8fa83aecd514469fa73a44d409d`.
Read `crates/emaki-page-core/src/{lib,coords,embed_spec,model,search,selection}.rs`,
their inline tests and `tests/lean_oracle.rs` together with the same revision's
`crates/emaki-core/src/{lasso,palette}.rs` and `proofs/Emaki/PageView.lean`.
Keep the five modules in one public `page` package. Implement the needed shared
predicates locally. Bukko supplies PDF, image and OCR backends. The package needs
only Odin core, with no renderer, IO, window, vendor changes or runtime Lean dependency.

## Decisions to review

* A positive normalized rectangle projects to at least one pixel on each positive
  axis, even at size one. Degenerate inputs have only the weaker bounds guarantee.
* Page numbers in embeds are one-based inclusive. Source and result pages are
  zero-based. Text positions are half-open UTF-8 **byte** offsets within a block.
* Every successful allocating call transfers one complete owner. Absence, empty
  success, domain errors and resource failures remain distinguishable. A search
  or selection result survives release of every source snapshot.
* Lasso hits preserve input order. Only expanded intervals within one block are
  sorted and merged. A valid lasso can return a result without hitting anything.

## Coordinates

Use `NORM_SCALE: u32 = 10_000`, `NormPt{x,y}` and `NormRect{x0,y0,x1,y1}` with
u16 fields, and u32 fields for `PxRect`. Widen to i32 for surface points and hit
boxes. Well-formed means ordered endpoints with both highs at most 10000.
Positive area also requires both comparisons strict. Bounding box returns absent
only for empty input, otherwise componentwise extrema without clamping.

For each pixel extent d use `floor(a*d/10000)` and
`min(d, (b*d + 9999) div 10000)`. Widen both operands to u64 first.
Even `65535*(2^32-1)+9999 < 2^48`. A zero extent maps to zero. The Rust low
cast retains the low 32 bits for malformed raw inputs. Keep this behavior
explicit and clamp only the high edge. Validate separately when bounds matter.

* Local points use f32 division followed by f32 multiplication by 10000, floor,
  clamp to [0,10000], then convert. Per axis return zero for nonfinite position,
  nonfinite size or size ≤ 0. Finite division can overflow to infinity, so clamp
  before integer conversion. Preserve operation order and avoid fast math.
* Unit rectangles reject nonfinite, out-of-unit or reversed f64 endpoints with
  `CoordError`. Equality is legal. Multiply by 10000, snap to nearest integer
  if distance **in scaled units** is ≤ 1e-6, else floor lows and ceil highs.
  Equal fractional edges can widen. Format any u16 by quotient, dot and four
  zero-padded remainder digits into a caller buffer of six bytes.

## Embed grammar and resolution

Use tagged `PdfEmbedSpec` variants Page(src, page, optional crop) and
Book(src, PageSel, EmbedView, optional crop). Preserve case-sensitive strings exactly.
Split once at the first `#`. Require nonempty src, with no trimming, URL
decoding, suffix check or path rewriting. A present fragment must be nonempty.
Scan all `&` parts including empty ones, splitting each at its first `=`.
Require a known key, nonempty value and a separate seen bit per key. Reject
duplicates, malformed tails and extraneous fields in any order.

| Kind | Required | Optional | Defaults |
| --- | --- | --- | --- |
| `pdf-page` | `page=N` | `crop=x0,y0,x1,y1` | absent crop |
| `pdf-book` | `pages=all` or `pages=A-B` if fragment present | `view=reader` or `view=catalog`, optional `crop=x0,y0,x1,y1` | All and Reader without fragment, Reader without view |

N, A and B are positive decimal u32. Allow leading zeros and one leading
`+` on each integer. Check before multiply-add, require ASCII digits and
A ≤ B. Reject whitespace, prefixes, separators and trailing junk. Split the
range on the first hyphen. A view or crop alone is invalid. A book crop applies to each selected page independently. Parse exactly four crop
components into fixed storage. Match Rust f64 decimal syntax including signs,
`.5`, `1.`, and signed exponents, requiring full consumption. Reject hex,
underscores, whitespace, nonfinite values and overflow to infinity. Test
underflow to signed zero and rounding near snap thresholds against Rust.
Require strictly increasing edges both before and after unit quantization.

All grammar failures including integer overflow give `SpecError.Invalid`.
Resolve All to [0,count) even at zero. Treat Page as [N,N] and recheck
1 ≤ A ≤ B ≤ count for both explicit variants, including manually built
values. Failure gives `OutOfRange`, otherwise return [A−1,B) without B+1.

## Model and source interface

Keep source kind Pdf or ScannedImage(has_ocr). Only Pdf and images with OCR
support text selection. PageMeta carries f32 width and height plus kind.
TextLayer holds ordered TextBlocks with u32 id, UTF-8 string and WordBox
sequence. Each box has a byte range and NormRect. Use uint for Rust usize,
checking bounds against string length before narrowing to int. ImageRegion
has u32 id and NormRect. PageHighlight has u64 id, u32 page, ordered rects
and RGBA in r,g,b,a order as four f32 channels in [0,1]. Preserve optional
values explicitly, including present id zero. Rust assigns no serialized
numeric discriminants here.

Require valid UTF-8 at string boundaries as Rust does. Reject invalid bytes
at ingestion, never replace them silently. Validate words by stable in-place
compaction on exclusively mutable storage before sharing. Reset last to zero
per block. Keep iff start < end ≤ byte length, both are scalar boundaries
and start ≥ last. Update last to the **start** of the retained word only.
Equal starts and overlaps survive. Leave rectangles and text untouched.
Keep original backing lengths for deallocation when shortening views.
Search and selection never implicitly compact a supplied layer.

Expose PageSource as a non-owning raw state pointer plus a typed procedure
table and public forwarding procedures. Each callback takes state first.
The proposed signatures below use result notation. A denotes a caller allocator.

| Callback | Result |
| --- | --- |
| source_id() | u64 |
| page_count() | u32 |
| page_meta(page u32) | optional PageMeta by value |
| text_layer(page u32, A) | optional immutable layer lease or resource error |
| image_regions(page u32, A) | immutable region slice lease, possibly empty, or resource error |
| render(page, width_px, height_px all u32, cancel pointer, A) | owned RgbaBitmap or RenderError or resource error |
| text_boxes(page u32, Text_Place, []Norm_Rect, cancel pointer, A) | box count, status and resource error. A nil slot returns `Unsupported`. |

Bukko keeps state and table alive for all calls and permits concurrent calls
as required by Send + Sync. A lease contains the view, opaque owner and release
callback. Acquisition retains an independent snapshot valid across subsequent
calls and source closure. Release exactly once, including empty acquired views.
Static data may use a no-op release. Acquire again or explicitly retain before
sharing ownership. Backends synchronize their caches and any shared allocator.
Forward indices unchanged. Missing metadata/layer and an empty region list are
normal outcomes. Preserve backend decisions on render error precedence.

CancelToken is a handle to shared, initially false atomic storage. Copies used
by workers must refer to the same cell. Use explicit retain/release for owned
clones and borrow through render. Keep lifetime synchronization separate from
relaxed atomic store-true and load for cancellation. No reset. The backend
polls cooperatively. RenderError preserves Cancelled, PageOutOfRange and
Backend(owned UTF-8 message). Bitmap owns u8 RGBA pixels and its returned
u32 width and height. For packed allocation compute u64 width × height and
check against max(int)/4 before multiplying by four. Do not assume requested
dimensions imply a safe buffer size or introduce a new wire error.

### Allocation and failure

Borrow all input slices for the call. Clone src after successful parsing.
Return allocator-bearing owners with matching destroy procedures for specs,
tokens, bitmaps, backend messages, search results and selections. Highlight
and layer views borrow nested buffers from their producer. Keep result arrays,
nested match rectangles and joined text independent of caller scratch.
Move owners, never free a shallow copy. Destroy clears the handle. Keep the
allocator alive through destruction.

Check size sums, counts, capacity growth and count × element size before
allocation, including join separators. Use fallible allocation and verify
actual append counts and errors. Keep initialized prefixes under deferred
cleanup, including the pending inner array before insertion. Publish only
after success. Release leases on every exit, free temporary spans per block,
and unwind partial output on any failure. Return a separate resource status
for size overflow or allocator failure, never a truncated success or a fake
domain error. Empty queries and invalid polygons need no allocations.

## Text range and supplied-layer outline contract

The optional outline accepts half-open UTF-8 byte offsets in the caller's
whole copy of page text or of one block identified by ID. Compare all
non-whitespace scalars in order before emitting any geometry. Supplied word
boxes can outline the matching ink across visual lines without allocating.
See the [PDF text range design](../../docs/migration/emaki-pdf-outline.md) for
the status precedence, space mapping and buffer limits.

## Search

`find_text_in_layer(page, layer, query, A)` returns ordered TextMatch records
with u32 page and block_id, byte range and copied rectangles. Match literally,
case-sensitively, left to right within each block. Advance by the full matched
byte length. No overlap between occurrences, normalization or folding. For
each [s,e) collect every word satisfying `word.start < e && s < word.end`
in input order, retaining duplicates and matches with no rectangles.
`find_text(source, query, A)` reads count once and visits [0,count) in order,
skipping absent layers, releasing each before advancing. Never gate on kind
or metadata. An empty query returns empty before any source call.

## Lasso

`select_lasso(optional layer, regions, poly, ctx, A)` returns optional
SelectionExtracted plus resource status. Copy source_rev u64, abs_page u32
and optional embed_id u64 unchanged.

1. Close last to first. Reject fewer than three points or zero signed shoelace
   sum, including cancelling self-crossings. Accept either winding. Accumulate
   in i128 so even a machine-length slice of u16 points fits. This preserves
   the mathematical test beyond Rust's i64 overflow limit.
2. Match the shared inclusive overlap predicate. Test all box corners and
   integer midpoint inside the polygon, any polygon vertex inside the closed
   box, or any intersecting edge pair. Widen before midpoint sums and signed
   differences. Use exact i128 orientation signs, including collinear bounded
   contact. Inside returns true on a segment, otherwise toggles parity for
   edges straddling the point by strict y comparisons with positive cross on
   increasing y or negative cross on decreasing y. Keep degenerate boxes.
3. Append each hit's original (block id, byte range) to raw_ranges. For
   expansion map each offset to the greatest scalar boundary ≤ offset,
   including EOF. Call their scalar indices f and t, raising t to at least f.
   This also handles unvalidated ranges without slicing at unsafe offsets.
   Scan left from f while the preceding scalar is not a terminator. Scan right
   from t−1 if f < t, otherwise t, through the first terminator inclusive
   or EOF. End at least at t. Terminators are `.`, `!`, `?`, `。`, `！`, `？`
   and LF. Convert back to byte offsets and trim only leading Rust Unicode
   White_Space. Preserve trailing whitespace, LF and even empty spans.
4. Per block sort spans by start and merge when next.start ≤ current.end,
   taking maximum end. Emit expanded pairs in block then interval order.
   Never merge across blocks, even with equal ids. For each merged interval
   append all word rectangles passing the search predicate, including unhit
   words. Join exact expanded slices with one LF between entries.
5. Copy all overlapping image regions in order independently of text.
   Any image hit suppresses crop_rect. Otherwise use the polygon bounding
   box only if positive and well-formed, even with text hits or no layer.
   Return present for every accepted polygon.

## Proof obligations and test plan

In `odin/page/proofs/Verified.lean` define natural-number projection with
S = 10000, L = (a*d) div S and H = min d ((b*d+9999) div S).
Prove for a ≤ b ≤ S that L ≤ H ≤ d and L*S ≤ a*d ≤ b*d ≤ H*S.
For a < b and d > 0 the middle inequality is strict, so L < H.
Use quotient/remainder bounds and b*d ≤ d*S to justify the cap. Lift to
both axes for in-bounds and positive-area theorems. Prove the u16/u32
intermediate bound and valid result narrowing separately. These are universal
integer statements. Float parsing, snap behavior, Odin code generation,
allocation and polygon predicates need independent tests. No sorry, admits
or added axioms. No state machine is introduced.

Port every inline assertion, including these boundaries.

* Round-trip all 10001 formatted coordinates, quantize 0.00074 to [7,8],
  reject −0.0001, 1.00001, NaN and reversal. Exercise [1,2] on both axes
  at 120 through 4000 and full page at 120 × 160.
* Parse page 3 with crop 0.1,0.1,0.5,0.5, bare book defaults, catalog 2–3
  at count 5 and page 6 out of range. Reject zero, duplicates, negative,
  equal, excessive and NaN crops, empty fragment/value, reversed ranges and
  unknown keys. Add mixed kinds, repeated delimiters, view alone, plus signs,
  u32 max and successor, and a strictly positive crop collapsed by snapping.
* Validate `猫😀` retaining [0,3) and [3,7). Find `猫` in `猫 😀 猫` at
  [0,3) and [9,12). Cover empty query and missing layer. Add combining marks,
  equal starts, overlapping words, `aa` in `aaa`, and matches without boxes.
* Reproduce the Alpha/Beta/Gamma fixture including `Beta two.`, two expanded
  spans across blocks, image versus crop, collinearity and `犬です。`.
  Add edge-only crossings, point contact, reversed winding, bow tie, repeated
  vertices, adjacent sentences without spaces, Unicode whitespace and LF.
* Exercise every callback with fake PDF and scanned sources with and without
  OCR. Count releases, invalidate released buffers, share cancellation across
  clones, check backend message ownership and inject failure at every allocation
  site with a leak-tracking allocator. Check oversized dimensions before allocation.

Replay the Rust `pageview` oracle's 260 cases with u64 seed
`0x0123456789abcdef`, successive XOR shifts left 13, right 7, left 17
with truncation. Always draw a,b,c,d modulo 10001. First three are full,
next three degenerate at (a,b), each trio at square sizes 1,120,4000.
Thereafter order (a,c) and (b,d), draw width and height separately modulo
4000 plus one. Compare every coordinate against an independent u128
quotient/remainder oracle adding one only for a nonzero high remainder.
Add zero and max u32 extents, off-grid degenerate edges and raw u16 maxima.
For small valid UTF-8 strings compare search with scalar-boundary enumeration
and greedy skipping. For rectangular lassos exhaust a small grid against
closed interval intersection, independently of the polygon implementation.
Record seeds and minimize any failing regression under `odin/page/tests`.

After implementation run these foreground checks from the repository root.
The root suite currently omits page, so retain the dedicated checks.

```sh
mise exec -- odin check odin/page -no-entry-point -vet
mise exec -- odin test odin/page -vet -out:.raven/page-test
RAVEN_LEAN_SRC=odin/page/proofs .raven/raven lean prove odin/page/proofs/Verified.lean
mise run test
```

Keep binaries, generated cases and complete combined logs under `.raven`.
Record each command's terminal exit status and log path. Report theorem scope,
differential counts and suite outcomes separately. This document proposes
the checks and makes no implementation or proof claim.
