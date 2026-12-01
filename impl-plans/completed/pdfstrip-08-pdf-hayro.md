# pdfstrip-08-pdf-hayro (TASK-PDF-005)

- **planId**: `pdfstrip-08-pdf-hayro` · **planPath**: `impl-plans/active/pdfstrip-08-pdf-hayro.md` · **Wave** 3 · **dependsOn**: `pdfstrip-03-page-core`, `pdfstrip-05-hayro-spike`
- **Design**: design-pdf-viewer.md §9 (raster, cancellation, extraction, line-based segmentation), §13 (fixtures (a)–(c)). **Read the Spike Record in `impl-plans/progress/pdfstrip-05-hayro-spike.md` first.** When S1–S4 record a fallback, implement that fallback.

## Intent & Context
Implement the production `HayroPdfSource: PageSource`: synchronous rendering with per-job cancellation, and extraction of glyph and image boxes into `TextLayer` and `ImageRegion`.

## Non-goals
- No background executor (plan 09 schedules jobs).
- No GPUI.
- No new dependencies.
- Do not edit `sample.rs` or `tests/spike.rs`, which belong to plan 05. Read them only.

## File-level changes and contract
- `crates/emaki-pdf-hayro/src/lib.rs`: `pub mod document; pub mod extract; pub mod raster; pub mod sample;` and `pub use document::{HayroPdfSource, PdfError};`.
- `src/document.rs`:
  - `HayroPdfSource::open(bytes: Arc<[u8]>) -> Result<Self, PdfError>`, which precomputes the page count and the oriented sizes.
  - `source_id` = an FNV-1a hash of the bytes.
  - Per-page lazy caches use a `Mutex<Vec<Option<Arc<TextLayer>>>>` and the same for regions. Extraction runs at most once per page.
  - The source must be `Send + Sync` (the S2 choice: a shared `Pdf`, or a re-parse per call).
- `src/raster.rs`: `render_page(pdf_bytes or pdf, page, w, h, cancel) -> Result<RgbaBitmap, RenderError>`.
  - The scale comes from the oriented page size.
  - The background is opaque white.
  - Each side is capped at 8192.
  - Check `cancel` before parse, before render and after render.
  - Convert the premultiplied/straight pixmap to straight RGBA8, which is trivial here because alpha is 255.
- `src/extract.rs`: a custom `hayro_interpret::Device` driven by `interpret_page`.
  - Glyph boxes: advance × [descent, ascent], or the font bbox when available, mapped through the glyph transform × CTM × the page initial transform to oriented page space, then to `NormRect` (floor the low edges, ceil the high edges, clamped).
  - Images: the unit square under the CTM, intersected with the clip-stack bbox. A region is kept only when it has positive area.
  - Segmentation exactly as in design §9 steps 1–4:
    - words: whitespace, or a gap > 0.3 em
    - lines: baseline within 0.3 × line height, and no x-backtrack > 1 em
    - blocks: the line baseline step is 0.5–1.6 × line height **and** the x-overlap with the block's column extent is ≥ 50% of the shorter extent
    - joining: lines are joined with `' '`, or `""` between CJK characters; never `'\n'` inside a block
  - Glyphs without Unicode are skipped. A page with no mapped text gives `text_layer = None`.
- `tests/backend.rs`: the integration tests below, using `emaki_pdf_hayro::sample::*`.

## Pitfalls
- hayro has no cooperative cancellation. Do not spawn threads here.
- Word ranges are UTF-8 byte offsets into the **joined** block text.
- Comparing glyph-to-glyph x-jumps across a line reset is the bug this design fixes. Compare at the line level.
- Do not assert CJK raster pixels.
- Cap the requested size before computing the scale, so the result keeps the page aspect.

## Tests (`input → expected`)
- Raster:
  - `english_two_column(false)` page 0 at a thumbnail width of 120 → about 120×155 px (aspect kept), with non-white pixels present
  - at a HiDPI width of 2400 → 2400×~3105
  - a request of 20000 → capped at 8192 on the long side
  - a pre-cancelled token → `Err(Cancelled)`
- Extraction (English): the expected words are present; the column-1 and column-2 blocks are distinct; the rotated variant gives the same text and rotated-consistent rects.
- **Wrapped sentence**:
  - a lasso (`select_lasso`) on a line-2 word of the column-1 sentence → `expanded_text` contains both lines of the sentence;
  - a lasso on a line-1 word → the same sentence;
  - no `sentence_rects` or ranges come from column 2.
  - Run this on both the unrotated and the rotated fixtures.
- Japanese: run 1 → Japanese text with plausible boxes; run 2 (no ToUnicode) → contributes no text, and no panic.
- Images: `repeated_image` → 3 `ImageRegion`s, all clipped to the clip rect.
- Concurrency: render page 0 from 4 threads sharing one `Arc<HayroPdfSource>` → all succeed.

## Acceptance Criteria
1. `mise run check-pkg emaki-pdf-hayro` exits 0.
2. `mise x -- cargo nextest run -p emaki-pdf-hayro` passes. This includes plan 05's spike tests, which must still pass.
3. Every `.rs` file is under 1000 lines.

## Verification
These are the commands above. Record the exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-08-pdf-hayro.md`

**Implementation status:** Implemented and verified on the shared tree; independent review and serial integration remain pending. See progress log.
