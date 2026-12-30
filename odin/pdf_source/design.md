# Native PDF source

Shared by the Emaki workspace and Bukko. Moved from tacogips/bukko
`2192f6ef592d61d94edf6b9cafd6e5c2ece5b7a4` with its tests and proofs.
The PDF document owner uses `vendor/odin-pdf`. This adapter implements
Emaki page geometry, rasterization, text and image leases. The Swift
comparison remains in Bukko under `tests/pdf_oracle`.

Design contract for Odin dev-2026-12 on macOS. This review compares
`de61b845157554df4256c8b072f969d11df87072:src/ingest/{cg_pdf.rs,pdfkit_text.rs,cg_pdf_text_tests.rs}`
with `odin/page/{model,coords,search,selection}.odin`.
The invariants below are implementation and review criteria. No native,
model or proof results are claimed at design time.

## Frozen public surface

These are signatures, with bodies omitted. Import this directory as
`pdf` and the same Emaki directory as `page` from the coordinator oracle.
All helpers, injection points, native bindings and table storage are private.

```odin
package pdf_source

import "base:runtime"
import page "../page"

Source :: struct {
    state: rawptr,
}

Open_Error :: enum u8 {
    None,
    Invalid_Document,
    Locked,
    Invalid_Page_Count,
    Missing_Page,
    Backend,
}

MAX_RASTER_SIDE :: u32(32_768)
MAX_RASTER_PIXELS :: u64(67_108_864)

open_bytes :: proc(bytes: []u8, allocator := context.allocator) -> (source: Source, err: Open_Error, res: page.Resource_Error)
close :: proc(source: ^Source)
page_source :: proc(source: Source) -> page.Page_Source

extract_page_text :: proc(source: Source, index: u32, allocator := context.allocator) -> (text: string, present: bool, res: page.Resource_Error)
extract_region_text :: proc(source: Source, index: u32, rect: page.Norm_Rect, allocator := context.allocator) -> (text: string, present: bool, res: page.Resource_Error)
locate_text :: proc(source: Source, index: u32, query: string, allocator := context.allocator) -> (rects: []page.Norm_Rect, res: page.Resource_Error)
```

Every inferred allocator parameter has type `runtime.Allocator`. Keep that
allocator alive through disposal. Delete nonempty returned strings and
exact-length rectangle slices with `delete(value, allocator)`. Empty values
have no allocation. A lookup borrows the query only for the call. A Source
is one owning handle, passed by value as a borrow. Never close a copy.
`close(&s)` clears s and tolerates nil or zero. A zero handle yields a zero
view, absent text and empty locations. Never dispatch through a zero view.

For example, the oracle can call `s, err, res := pdf.open_bytes(data, a)`,
require both statuses to be .None, defer `pdf.close(&s)`, overwrite data,
then use `v := pdf.page_source(s)`, `page.page_source_page_meta(v, 0)`
and `boxes, status := pdf.locate_text(s, 0, "自然数", a)`. No registration,
path, global initializer or application event loop is required.

The borrowed view uses Emaki's seven-slot `page.Page_Source_Table`.
The last slot is optional. [Text range outlines](../../docs/migration/emaki-pdf-outline.md)
describes how to map the caller's copy of page or block text to display boxes.

```odin
source_id:     proc(state: rawptr) -> u64
page_count:    proc(state: rawptr) -> u32
page_meta:     proc(state: rawptr, index: u32) -> (page.Page_Meta, bool)
text_layer:    proc(state: rawptr, index: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error)
image_regions: proc(state: rawptr, index: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error)
render:        proc(state: rawptr, index, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error)
text_boxes:    proc(state: rawptr, index: u32, place: page.Text_Place, out: []page.Norm_Rect, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (int, page.Boxes_Status, page.Resource_Error)
```

## PDF text range outlines and caller-copy validation

Native outlines use PDFKit line selections in display space. Page ranges
refer to the extracted text, and block ranges follow the layer's paragraph
runs back to the page. A supplied layer uses the shared word-box helper.
Both paths compare the entire copy after ignoring Unicode whitespace, so
callers can reject a stale or different copy before drawing.

## Reviewed invariants

### Publication, concurrency and release

1. Publish only complete state at a stable address. Borrow immutable input
   during open, copy with CFDataCreate, retain the snapshot for lazy
   PDFDocument initialization via NSData and create a CGDataProvider and
   CGPDFDocument from it. No pointer into caller storage escapes. Compute
   source_id over every original byte in order starting at
   `0xcbf29ce484222325`, replacing h by
   `(h xor byte) * 0x100000001b3 mod 2^64` each time. Never hash a decoded
   stream or treat this cache key as collision proof.
2. Empty input or rejected CG document gives Invalid_Document, failed
   provider setup Backend, encrypted and still locked Locked, count outside
   1..max(u32) Invalid_Page_Count and any unavailable page Missing_Page.
   Validate sizes before allocating metadata. Check zero-based index before
   widening and adding one for CG. PDFKit stays zero-based and checks its
   own count too. Cache immutable .Pdf metadata for every page. Out of range
   means absent metadata, layer or text, empty images or locations, or
   Page_Out_Of_Range on render.
3. Permit concurrent live calls. Read immutable metadata without locking.
   Serialize CG document access including scanning and drawing per source.
   Separately serialize lazy PDFKit creation, page access and selection per
   source. Cache native PDFKit rejection as unavailable. Cache the display
   transform at open so neither lock needs the other. No native page,
   selection or scanner reference escapes its guard. Never invoke callbacks
   that reenter the source. Shared allocators must support concurrent use,
   including disposal on worker threads. The owner stops new calls and
   joins all users before close. All views expire at close.
4. Use Odin Objective-C bindings and public framework selectors with exact
   Darwin ABI types (64-bit NSUInteger, two-field NSRange, CGFloat f64,
   CGRect by value). Drain a scoped autorelease pool on each calling thread
   including failed initialization and close, with inner pools for long
   selection loops. Copy borrowed results before pool drain. Balance each
   create/copy/retain exactly once in reverse dependency order on all exits.
   Release PDFDocument and CG document before dropping their backing data.
   Get-rule objects are borrowed. Keep scanner callback context live
   throughout synchronous scanning and restore Odin context at foreign entry.
5. Transfer independent immutable snapshots, including every nested string
   and word array. Each lease owns its storage and allocator independently
   of the source and sibling leases. Release present text and all successful
   image leases once, even empty, via Emaki's lease release helpers.
   Use page.bitmap_destroy and page.render_error_destroy for owned outputs.
   No returned buffer aliases scratch or framework storage.
6. Check counts, sums, narrowing and products before use. Size failure gives
   .Overflow and allocator refusal .Out_Of_Memory. Resource failure clears
   all other results including domain errors and releases partial owners.
   Native rejection without a resource diagnostic follows the domain or
   absence rules. Never infer OOM from arbitrary nil. No lossy UTF conversion.

### Geometry and raster

Validate finite origins, positive finite widths and heights and finite,
strictly ordered endpoints before min/max. Choose CropBox only when its
intersection with MediaBox has positive area on both axes. Intersect by
max of lows and min of highs. Otherwise use MediaBox. Missing usable media
or dimensions that cannot remain finite and positive in f32 yield present
zero-size metadata, no geometry and invalid raster dimensions. Normalize
rotation modulo 360 including negative angles. Swap dimensions for 90/270.
Treat a non-quarter-turn reported by CG as unusable geometry.

For displayed point size W,H promoted from metadata, T is
`CGPDFPageGetDrawingTransform(page, selectedBox, (0,0,W,H), 0, true)`.
The page rotation is already included. Require finite invertible T and
finite results. For crop-local bottom-left coordinates x,y in a w by h box,
the ideal **top-left** display maps at 0,90,180,270 degrees respectively are
`(x,h-y)`, `(y,x)`, `(w-x,y)`, `(h-y,w-x)`. These supply an independent
oracle. In production apply T, take the bounds of transformed corners,
flip y once using H, clip to the display and reject empty intersections.
Divide by W,H, multiply by page.NORM_SCALE (10000), clamp, floor lows and
ceil highs before u16 conversion. Require page.norm_rect_has_area. Use the
same map for word, match and image boxes. Normalized space excludes margins.

For region text reject malformed or zero-area rectangles. Undo normalization
and the y flip, apply inverse T to all corners and clip the resulting bounds
to the effective PDF box before selectionForRect:. This corrects the Rust
region helper's unrotated raw crop assumption.

Render checks in order are borrowed token cancellation (nil means false),
page bounds, positive target and usable geometry, checked row and total
sizes, then policy limits. Compute cells in u64 and compare to max(int)/4
before multiplying. Overflow is a resource error. A representable request
over either published cap or invalid dimensions gives .Backend with an owned
UTF-8 diagnostic via page.render_error_backend. The caps bound one output
to 256 MiB and are new policy. Allocate with page.bitmap_init. Recheck
cancellation after acquiring the CG lock and after drawing and releasing the
context. Discard pixels on cancellation. Native drawing is synchronous and
cannot be interrupted midway.

Use named sRGB, 8 bits per channel, premultiplied last and 32-bit big byte
order, packed RGBA with stride 4*width. Fill opaque white. Use high
interpolation, antialiasing, smoothing and subpixel positioning as in Rust.
Translate by half the unused width and height, scale uniformly by
`min(width/W,height/H)` including enlargement, clip to (0,0,W,H), concatenate
T and draw. Release the bitmap context before moving or freeing pixels.
Row zero must show the page top. Verify directly with asymmetric colored
patches. Missing sRGB or context gives Backend. The strict sRGB requirement
excludes the Rust device-RGB fallback. No Metal texture or UI is created.

### PDFKit text and native images

* PDFPage.string returns untrimmed page text including a present empty
  string. Nil or invalid encoding is absent. Read by explicit length,
  preserving embedded NUL. Region text uses the selection string trimmed
  of Unicode whitespace and is absent if empty. Keep source text intact.
* Build a checked boundary map for the original sequence of Unicode scalars
  including a final sentinel. Each entry gives the original UTF-8 byte and
  UTF-16 unit prefixes. A supplementary scalar consumes two units. Verify
  the final unit count against NSString.length. Reject isolated surrogates.
  Guard every NSRange by subtraction before dispatch. Empty or invalid UTF-8
  queries yield no boxes. Compare the first scalar of each scalar's default
  lowercase mapping, without normalization, locale rules or expansion.
  Advance by needle scalar count on success and one on failure. Convert
  both original endpoints to UTF-16. For each nonoverlapping match use
  selectionForRange:, selectionsByLine and boundsForPage: in occurrence
  then fragment order. Skip nil, invalid and invisible fragments.
* Form one block per paragraph in first occurrence order with consecutive
  zero-based IDs, as set out in [paragraphs.md](paragraphs.md). That
  proposal replaces the earlier one block per trimmed nonempty line. An
  empty layer is absent. Retain the original line base after trimming. Segment words using Foundation word boundaries with
  composed-character boundaries preserved. For uncovered nonspace clusters
  including Japanese symbols use whole composed sequences. Map each span
  to a PDFKit range and take real selection geometry. Split multiline spans
  by actual line ranges, intersect with the span and derive block-relative
  UTF-8 offsets from the original prefixes. Require ordered, nonempty
  half-open scalar-boundary intervals within the block. Missing visible
  geometry leaves text searchable without inventing a rectangle. Emaki
  validation must remove zero words. Its literal search remains independent
  of the case-insensitive locator.
* Scan page content through CGPDFScanner and CGPDFOperatorTable. Track
  q/Q and cm in PDF order. Resolve Do in the current resource dictionary.
  For each painted Image XObject transform all four unit-square corners
  by the current matrix then T. Emit positive clipped bounds with sequential
  zero-based IDs in paint order, including repeated uses. Recurse into
  Form XObjects with inherited resources, form matrix and BBox clipping,
  an active-path cycle guard and depth limit 32. Restore parent state.
  Reject malformed operands and nonfinite matrices. Propagate allocation
  failures through scanner state. Never treat unused resources, paths or
  text as images. Empty is normal when no supported image is found.

**Parity limits to track through implementation.** PDFKit replaces Hayro
and its CJK preference heuristic. Extraction, segmentation, ligatures and
missing font mappings can differ. No OCR, path loading or synthetic word
geometry. Image bounds describe placements. Inline images, patterns,
arbitrary clip paths, transparency masks, occlusion and malformed or
over-depth forms have no exact coverage guarantee. Report unsupported
cases and framework-specific failures explicitly. Only Odin and public
system frameworks ship. No C shim, Rust, Lean runtime or new dependency.

## Proof and lifecycle obligations

In `proofs/Pdf.lean` prove over exact signed interval endpoints that the
validated intersection succeeds iff a positive common subinterval exists,
is contained in both inputs and contains every common subinterval. Lift to
both axes and prove the fallback choice. For all four maps above prove
bounds in the appropriate swapped extent, inverse round trip and positive
rectangle area preservation by ordered corner extrema. For valid scalar
width lists prove UTF-16 prefix differences equal consumed units, are
bounded by the total and strictly increase on each legal nonempty step.
Prove termination by decreasing remaining scalars and disjoint emitted
ranges for miss and whole-match steps. Include supplementary widths and
the empty-needle guard. No admits or new axioms. These are mathematical
claims. Native tests cover floating point, FFI, checked arithmetic and
agreement with Odin. No proof linkage into the package.

In `pdf.qnt` define init, step and invariant `safe`. Record op ("init"
initially), fixture, page, dimensions, cancel input, lease slot and failure
input in each post-state. Use bounded fixtures, a live source generation,
two independent lease slots, a retained token and last result. Specify
pre/post laws independently of implementation.

* Only successful open publishes a live generation. Close clears it.
  Dispatch requires a live view. Reopening cannot retarget old leases.
* Successful acquire fills a free slot with its origin and observable
  content. Only release clears that slot. Failure, cancellation and close
  preserve all held snapshots. Cancellation is monotone per token.
* Render success has exactly the requested dimensions and packed length.
  Cancellation precedes bad index, which precedes bad dimensions. Errors
  publish no bitmap. Resource errors publish no owned result.

Fix `lease_close_run`, `reopen_run`, `cancel_bounds_run` and
`failed_open_run` with explicit expected states, including out-of-order
release and a refused allocation. In `replay/main.odin` import
`q "../../../vendor/raven/quint-odin"` and pdf from `".."`. Use q.Model
with selector "op" and q.replay for each ITF path. Decode only operation
inputs, generate PDF bytes in memory, use real open, table, token, allocator,
close and release calls. Compare every observable after init and each
action, rereading held data after close. Compare content against known
fixture facts, including text, image bounds and pixel samples. Never seed
actual state from expected fields. Reject malformed rows and mismatches
with nonzero exit. Clean up even on divergence. Mutate one expected value
to demonstrate rejection. Retain seed and failing ITF under .raven and
shrink reproducible failures before accepting a regression.

## Acceptance matrix

Generate deterministic in-memory PDFs with byte-accurate stream lengths,
object offsets, xref and trailer. Use only constructed content, including
Type0/CID and ToUnicode mappings for Japanese and multi-scalar sequences.
No personal documents or external fixtures. The coordinator independently
exercises the frozen surface in `tests/pdf_oracle`.

| Case | Required observation |
|---|---|
| Open and identity | Independent FNV vectors, changed trailing byte, caller overwrite/free before first text and draw, multipage first/last and one past end |
| Invalid input | Empty, junk, locked, zero pages, missing page, excessive count via injection, invalid query, reversed and out-of-scale region, no partial owner |
| Box selection | Offset and negative origins, partial overlap, touching, disjoint, absent crop, NaN, infinity, endpoint overflow, tiny or invalid media, negative rotation |
| Ink and geometry | Render Lean on 300×200 media with full and [40,90,240,170] crop at each quarter turn. One lean hit covers ink within 150 normalized units per edge and its center lies inside ink bounds. Inverse region selects it and excludes a distant word |
| Raster | Red and blue corners, white background and padding, off-crop bleed, opacity, stride, downscale and enlargement, square and nonsquare targets, shapes-only page |
| Limits and failure | Zero, exact limits via preflight, one over, max u32 products, nil token, precancel with bad page, cancellation waiting and after draw via barriers, color/context and diagnostic allocation failure |
| Text | Repeated 自然数, 構造体, 練習問題, 𠮷野 Lean → lean units [4,8), aaaa → aa twice, mixed case, combining sequence, multiline and misses. Verify exact UTF-8 slices, real word boxes, Emaki search and selection, empty image-only region |
| Images | Known placement under cm, repeated Do, nested form, rotated crop, unused resource, cyclic form guard and vector-only negative control |
| Lifetime | Concurrent render, lazy extraction and scan, join before close, two leases retained across close and reopen, reverse release, repeated worker pools, tracked allocations balanced |
| Injection | Fail each reachable Odin allocation in turn, inject nil framework results and invalid bounds, check cleanup counters, resource precedence, no partial arrays and subsequent successful call |
| Formal and replay | Lean checks, fixed runs and seeded traces replay through actual callbacks, altered trace fails. Report sampled coverage separately from proofs |

## Verification handoff

Implementation-stage commands from repository root, in foreground. Capture
each complete stdout and stderr stream in its own `.raven/pdf-<check>.log`
and record final exit status and full path. An incomplete log cannot pass.
Keep generated binaries and traces under .raven. The coordinator owns
suite integration and `mise run test`.

```sh
mise exec -- odin test odin/pdf_source -vet -out:.raven/pdf-test
mise exec -- odin test odin/pdf_source -vet -o:speed -out:.raven/pdf-speed
mise exec -- .raven/raven lean prove odin/pdf_source/proofs/Pdf.lean
mise exec -- .raven/raven quint check odin/pdf_source/pdf.qnt
mise exec -- quint test odin/pdf_source/pdf.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/pdf-{test}.itf.json'
mise exec -- odin build odin/pdf_source/replay -vet -vet-packages:main -out:.raven/pdf-replay
.raven/pdf-replay .raven/pdf-*_run.itf.json
RAVEN_RUNNER=odin/pdf_source/replay mise exec -- .raven/raven quint test odin/pdf_source/pdf.qnt safe 100 60 12345
```

## Read-only outlines

`outline(source, work_budget, allocator)` and `outline_bytes(bytes, work_budget, allocator)`
read a document outline through the public `outline` operation of the vendored odin-pdf
package. `Outline_Result`, `Outline_Item` and `release_outline` are aliases and a delegation,
so a caller that imports only this package owns, reads and releases the rows.

* Boundary. Row, title byte, depth and work bounds, destination resolution and UTF-8 titles are
  upstream policy and are neither repeated nor relaxed here. The caller decides whether a
  rejected file is an ordinary miss, the fallback, the heading mapping and the budget.
* Source path. A by-value document borrow (`State.outline_doc`) is taken at open, before
  publication, so the walk never copies the document field that lazy PDFKit creation writes.
  The walk holds `cg_mu` for its whole duration and unlocks on every exit; no other lock is
  taken. It never closes the borrow, touches PDFKit or retains a native reference. A zero or
  cleared Source is `Invalid_Document` at any budget.
* Bytes path. Direct `open_bytes` (unlocked encrypted admitted, text disabled), deferred close:
  no Source, page metadata scan or PDFKit. Open failures precede the budget.
* Budget. `OUTLINE_UNLIMITED` (maximum u64) is passed unchanged, the upstream clamp alone
  sets the default. Callers may lower the budget, to zero; each call starts fresh.
* Statuses. Load: Invalid to `Invalid_Document`, Encrypted to `Locked`, No_Memory to
  `Backend`. Walk: Ok, Invalid to `Invalid_Document`, No_Memory to `Out_Of_Memory`, and
  `Overflow`, `Entry_Limit`, `Byte_Limit`, `Work_Limit` each distinct. Every failure is a zero
  owner and no failure becomes an empty success.
* Ownership. Rows and scratch use the supplied allocator, independent of Source storage. The
  allocator must be thread safe when shared, must not re-enter the locked Source and must live
  until release. Results survive overwritten bytes, later calls and close.
* Verification. `outline_test.odin` (fixed rows, no outline, budgets, rejections, status
  tables, allocation sweep, concurrency), the `Pdf.lean` outline contract and the `outline_*`
  runs, `outlineCall` and `releaseOutline` in `pdf.qnt` replayed by `replay/main.odin`, whose
  `controls.py` corrupts outline expectations. Modelled fixtures cannot produce Overflow,
  Entry_Limit, Byte_Limit or Backend; those are covered by the mapping table test and Lean.
