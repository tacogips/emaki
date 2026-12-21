# PDF paragraph selection

This proposal changes the one-block-per-line rule in [design.md](design.md).
It keeps the reviewed geometry, searchable text without boxes, UTF boundary
map and lease lifetime. It covers Hayro `extract.rs`, `sample.rs`,
`backend.rs` and `spike.rs` at `6937479572a8e8fa83aecd514469fa73a44d409d`.
The acceptance cases below are implemented in [paragraph_test.odin](paragraph_test.odin).
They passed in the recorded run pdf-paragraphs at 184fe50, with 102 `pdf_source`, 79 `pdf_reader`
and 32 `pdf_viewport` tests in each of the checked and the speed configuration. The 68 `page`
tests ran once, in the default configuration. The Lean file `Pdf.lean` passed with 431 declarations and 209 theorems and
the axiom audit. The log is `.raven/riela-pdf-paragraphs/verification.log`. The pass covers only
the cases listed here. Edge contact at the crop boundary is checked only by the
cutoff unit tests, not by a native PDF.

## Mapping

* In [text.odin](text.odin) keep each occurrence's absolute UTF-16 span
  through trimming, tokenization and PDFKit selection. Intersect each real
  fragment range with its token separately. Never span a hole or look up
  the first matching string. Use decoded scalar boundaries and preserve
  composed sequences, punctuation and original intra-line spacing.
* Compare finite positive PDFKit bounds in unrotated page points before
  clipping or rounding. Use increasing x and downward line progression.
  Use the same vertical anchor on each line and the larger adjacent line
  height H. Record the native height estimate and any metric tolerance.
  The reference uses a baseline tolerance of 0.3 H and starts a new line
  on a backward jump exceeding one incoming em. A word gap above 0.3 em
  alone does not identify a column. A forward gap above H does. Preserve distinct native runs across
  a column gutter even if PDFKit reports one string line. Keep a pending
  left continuation separate from a right run encountered on the same row.
* Extend a paragraph only for a downward step in [0.5 H, 1.6 H] and
  horizontal overlap at least half the narrower of the incoming line and
  accumulated paragraph. Compare with the last line for the step and
  update the horizontal union after acceptance. Equal baselines, reverse
  steps and disjoint columns cannot qualify. Keep first occurrence order.
* Use [geometry.odin](geometry.odin) and `fragment_norm` for display boxes.
  Retain a partially visible fragment with its positive clipped box.
  A wholly omitted nonspace run, missing bounds or a skipped nonempty line
  breaks continuation on both sides, even within a line. Preserve decoded
  searchable text lacking geometry in a separate boxless block. Never
  invent text for unmapped glyphs. No decoded content means no layer.
* Join trimmed continuations with one ASCII space unless both adjoining
  scalars are in the reference CJK ranges U+3400–9FFF, F900–FAFF,
  3040–30FF, FF00–FFEF or 20000–3134F. Insert no byte in that case.
  Give blocks consecutive IDs from zero. For a copied run starting at
  source byte B and destination byte D after the separator, map [s,e)
  to [D + (s − B), D + (e − B)). Each word slices exactly its source
  bytes, in order, with no separator in the range. Validation drops zero
  words. Keep `page.select_lasso` unchanged. It expands within a sentence,
  reaching the entire paragraph when that paragraph is one sentence.

## Proof and failure boundaries

In [proofs/Pdf.lean](proofs/Pdf.lean) prove over naturals that for
B ≤ s < e ≤ E and D = prior length + separator length, the translated
interval starts at or after the prior end, is strictly positive, preserves
length and ends at most at D + (E − B). Instantiate with the existing
scalar prefixes. Native geometry, decoding and machine limits remain
Odin obligations. Check both separator sizes, first and last bytes,
supplementary scalars, empty and out-of-run intervals, exact capacity
and overflow by one without large allocations. Check equality and both
sides of each step and overlap cutoff, including a third line that
overlaps the union but misses the second line.

Check counts, products and additions before allocation or narrowing.
Keep PDFKit borrows under the mutex and autorelease pool. Publish only
exact byte, block and word arrays through the existing `Layer_Owner`.
Free scratch and partial owners on every exit. Sweep each allocation
ordinal through first success on a fresh source with splits and joins.
Require `.Out_Of_Memory` on refusal, `.Overflow` on size failure, zero
lease, no live caller allocations and successful retry on the same source.
Bad page and unavailable PDFKit remain absent without resource failure.
Check independent leases, selection after close and cross-thread release.

## Native acceptance

Generate compact bytes in [fixture/fixture.odin](fixture/fixture.odin).
Open with `open_bytes` and exercise the source and real lasso. Compute
expected polygons and box limits from fixture coordinates by independent
crop subtraction and quarter turns. Use the existing ten-point outer
margin and require coverage of the inner core. Retain the tighter Alpha
checks in [text_test.odin](text_test.odin). Never derive expected hits
from returned boxes.

1. At 0, 90, 180 and 270 degrees use 600 × 800 media, full page,
   [30 40 570 760] and [30 600 320 760]. Set Helvetica 16 at (60,700)
   and (60,676), with Separate column. at (330,700). Require precisely
   `Alpha beta gamma delta epsilon continues here.` in the left block.
   Hits on Alpha [0,5) and continues [31,40) each expand to [0,46)
   in that block alone. Check raw slices, all contributing rectangles
   and their union. The right column selects independently and disappears
   from whole-page selection under the narrow crop. Check LF joining.
2. Repeat with a sentence stop after gamma. A beta hit stops there.
   An epsilon hit reaches the second line. Retain the existing separated
   line assertions on a clearly spaced control beyond the join limit.
   Repeat the same word on both lines and verify distinct offsets and
   positions. Crop out a middle line between otherwise joinable visible
   lines on a real PDF. PDFKit removes text outside the CropBox from the
   page text, so no boxless run exists there and the visible lines stay one
   paragraph. Check that the cropped-out text is absent from search, layer
   and lasso, and that a partly clipped run keeps a positive box. Bridging
   of a boxless run and edge contact are checked only by the pure unit tests.
3. Wrap 日本 and 語 into `日本語` with the second line at bytes [6,9).
   Check a Latin boundary with a space. Pair mapped Identity-H CIDs
   1–3 with three FFFF codes in a separate font without ToUnicode.
   Require only 日本語 and positive mapped boxes. An unmapped-only page
   must yield no selectable text. Check native output for substitutions.
4. Open one five-page demo in order with plain English, cropped 90°
   English, mixed CID, repeated image and single image. Check page sizes,
   text and selections per page, absent image-page text and region IDs.
   Expect normalized x starts 1000, 4000, 7000 at y 1000 with 2000-square
   regions for one direct and two form draws. Expect [2000,2000,8000,8000]
   for the single draw. Retain clipping and graphics-state checks.

Keep the [review](review.md) snapshot and existing mutation checks.
The earlier fea363f two-column cases passed both 83/83 PDF source runs
under page-pdf-r2 and received independent Neon review. They establish
line selection only. Reconcile the four inventory rows after implementation
against actual test results. Preserve explicit evidence for opaque raster,
padding and caps, cancellation, range errors and shared-source concurrency.
Independent leases replace Arc identity. PDFKit word bounds replace Hayro
outline callbacks. Neither replacement establishes missing selection
behavior. Leave any unsupported outcome open.
