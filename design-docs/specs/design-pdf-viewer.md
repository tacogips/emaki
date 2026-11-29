# Design Specification: Emaki GPUI PDF & Page-Image Viewer (`emaki-pdf` / `emaki-page-images`)

## 1. Goals & Core Requirements

Build a Pure-Rust, GPUI-optimized **PDF & Scanned-Page-Image Viewer Kit** using **Hayro (`hayro 0.9`)** (zero C++/PDFium native dependencies) with three first-class capabilities beyond standard PDF viewing:

1. **Photo-Catalog Card Grid & Scale-Invariant Saved-Note Highlights**:
   - Display document pages as a virtualized grid of small cards (like Apple Photos / contact sheet) with adjustable card size (`120px..360px`), in addition to continuous/single-page reading mode.
   - **External Highlight Overlays**: The viewer library does **NOT** implement note persistence/saving. Instead, host apps pass saved highlight ranges (`&[PageHighlight]`) into the viewer, and the viewer paints colored highlight bands on **both** small catalog cards and zoomed full pages so users immediately see which parts of which pages were saved.
   - **Arbitrary-Scale Selection & Extraction**: Text selection, highlight coloring, and text/coordinate extraction work at **any** page scale (small card or zoomed reader). Selection emits a structured `SelectionExtracted` payload (page index, normalized rects, raw & expanded text, cropped image regions) to the host.
2. **Freehand Lasso Selection with Automatic Sentence Expansion**:
   - Users can draw a freehand lasso polygon over any page with mouse/trackpad/pen.
   - Hit-tests both **text runs/words** AND **embedded images/figures** (or arbitrary image crop region) inside the lasso polygon.
   - **Sentence Expansion**: When a freehand lasso (or drag) intersects even a partial fragment of a sentence, the viewer expands the text selection backward to the sentence start and forward to the sentence end (handling both Latin `. ! ? \n` and Japanese `。！？\n`), returning both the raw hit and the full-sentence text + normalized highlight rects ready for the host to save to a note.
3. **Scanned Page Images & Companion OCR Sidecar (`emaki-page-images`)**:
   - Display folders/lists of scanned page images (PNG/JPEG/WebP) inside the exact same GPUI card-catalog and reader UI (via a shared `PageSource` trait).
   - Without OCR: renders images cleanly with freehand region/image crop selection (no text layer required).
   - **Companion OCR Sidecar**: Dedicated `emaki-page-images` crate defines a host-managed companion OCR schema (`OcrPageLayer` with normalized word/line bounding boxes, reading order, language, confidence; e.g., `<page>.ocr.json` or manifest). When attached to a scanned page image, the viewer seamlessly enables text search, saved-note highlight overlays on cards, and freehand lasso + sentence selection over the scanned page.

## 2. Crate Architecture & Separation of Concerns

```
crates/
├── emaki-page-core/        # ZERO external deps (depends only on emaki-core), wasm32-ready, Lean-verified (Emaki/PageView.lean)
│   ├── coords.rs           # NormPt / NormRect ([0.0, 1.0] page-normalized), scale-invariant projection (paint rounding separated from hit-test)
│   ├── model.rs            # PageSource trait, PageMeta, TextLayer (block-ordered), WordBox, ImageRegion, PageHighlight
│   └── selection.rs        # SelectionExtracted payload (reuses emaki-core::lasso & sentence — single implementation!)
├── emaki-pdf-hayro/        # Pure Rust PDF backend (hayro 0.9 + hayro-interpret + hayro-syntax)
│   ├── document.rs         # HayroPdfSource implementing PageSource
│   ├── raster.rs           # 2-tier LOD background rasterizer (card thumbnails vs HiDPI page tiles)
│   └── extract.rs          # Text glyph/word bbox extraction + embedded image XObject bbox extraction
├── emaki-page-images/      # Scanned page image deck + Companion OCR sidecar model
│   ├── deck.rs             # ImagePageSource implementing PageSource (PNG/JPEG/WebP)
│   └── ocr.rs              # OcrPageLayer companion schema (load/serialize JSON sidecar, word/line boxes)
└── emaki-pdf-gpui/         # GPUI-optimized reusable viewer kit (depends on emaki-page-core + gpui)
    ├── cache.rs            # Bounded LRU RenderImage cache + explicit GPU atlas eviction (window.drop_image)
    ├── overlay.rs          # Scale-invariant highlight quad & freehand lasso PathBuilder painter
    ├── catalog_view.rs     # PageCatalogView: virtualized photo-catalog card grid with live highlights
    └── reader_view.rs      # PageReaderView: virtualized continuous/single reader with progressive LOD
```

### Why Separate `emaki-page-core`, `emaki-pdf-hayro`, and `emaki-page-images`?
- **No persistence in the viewer**: `emaki-pdf-gpui` never writes to disk or a database; hosts own note storage and pass `PageHighlight` slices in / receive `SelectionExtracted` callbacks out.
- **Zero-dependency core**: All geometry, lasso hit-testing, sentence expansion, and highlight projection live in `emaki-page-core` (sub-second unit tests, Lean-verified via `proofs/Emaki/PageView.lean`, reusable on `wasm32`).
- **Modular backends**: Apps that only need scanned notebook images + companion OCR don't even need to compile `hayro`; apps that need PDFs use `emaki-pdf-hayro` (Pure Rust, no PDFium binary distribution headaches).

## 3. GPUI Optimization Architecture

1. **Scale-Invariant Normalized Coordinates (`Emaki/PageView.lean`)**:
   - Every highlight (`PageHighlight`), OCR/PDF word box (`WordBox`), and image region (`ImageRegion`) is stored in page-normalized `[0.0, 1.0] × [0.0, 1.0]` coordinates relative to the oriented PDF CropBox / scanned image bounds.
   - Painting a highlight on a 120×160px catalog card or a 2400×3300px zoomed page floors `(x0, y0)` and **ceils** `(x1, y1)` (`NormRect.toPx_in_bounds`) so thin highlights never collapse to `0×0` on miniature cards.
2. **Custom `hayro_interpret::Device` Extraction (`emaki-pdf-hayro`)**:
   - `hayro 0.9.0` provides CPU RGBA rasterization; text glyph boxes and embedded image placement boxes are extracted by implementing a custom `hayro_interpret::Device` (`draw_glyph_run` for positioned glyphs + CTM transforms, `draw_image` for painted image placements + active clip paths).
   - Handles missing `ToUnicode` CJK mappings gracefully (image-only/unmapped pages degrade to region-crop selection).
3. **2-Tier LOD Progressive Rasterization & GPUI Memory Lifecycle**:
   - **Tier 1 (Catalog Thumbnail)** & **Tier 2 (HiDPI Viewport Page)**: Rasterized asynchronously in RGBA on background threads, swizzled to **BGRA** for `gpui::RenderImage`, with cancellation tokens on fast scroll/zoom.
   - **Explicit Per-Window Atlas Eviction**: `PageBitmapCache` tracks CPU `RenderImage` bytes, in-flight raster jobs, and per-window GPU atlas residency separately; on eviction (after last use in each displaying window) it drops the `Arc<RenderImage>` and calls `window.drop_image(...)`.
4. **Catalog Interaction UX (Browse vs Lasso/Select Mode)**:
   - Saved-note highlights remain visible at every card size.
   - **Browse Mode** (default): click/keyboard activates `PageActivated(page_idx)` to open in `PageReaderView`.
   - **Explicit Selection / Lasso Mode**: pointer drag captures to the starting card, suppresses `PageActivated`, and `Esc` cancels cleanly.

## 4. Freehand Lasso + Block-Scoped Sentence Expansion Flow (Shared with `emaki-core::lasso`)

1. User drags mouse/pen in Lasso mode on a page (at any scale).
2. GPUI `canvas` renders the live lasso stroke via `PathBuilder::stroke` in screen coordinates while recording normalized `NormPt` vertices (zero-filled-area / collinear polygons cancel cleanly).
3. On pointer-up (hit-testing runs in **normalized coordinates**, separate from floor/ceil paint rounding):
   - **Text hit-test (block-scoped)**: Each `WordBox` belongs to an ordered reading-order `block_id` (column/paragraph) with a non-empty in-bounds span. Hit-test using `emaki-core::lasso` (even-odd fill, vertex-in-box, edge-intersection).
   - **Per-hit sentence expansion & intra-block merge**: Keep raw hit ranges, expand each hit individually via `expand_to_sentence` (`Emaki/PageView.lean`), and merge overlapping expansions **within each `block_id`** (never taking a single page-wide `[min, max)` envelope across unrelated columns).
   - **Image hit-test**: Find any PDF `ImageRegion` intersecting the polygon; if no embedded PDF image object is hit (or on a scanned page image), include the positive-area lasso bounding box as `CropRegion(NormRect)`.
   - Emit `SelectionExtracted { source_rev, abs_page, embed_id, raw_ranges, expanded_text, sentence_rects, image_regions, crop_rect }` in **full-page normalized coordinates** (even for cropped embeds) to the host callback.

## 6. Embedding PDF Pages & PDF Books inside Text / Markdown Viewer & Rich Editor

Both `DocumentViewPart` (Markdown / text viewer) and `RichEditorPart` can embed single PDF pages or interactive PDF books directly inline/block via `Emaki/Rich.lean` (`MediaKind::pdfPage`, `MediaKind::pdfBook`, `PdfPageSpec`, `MediaKind.Wf`):

- **Single Page Embed (`MediaKind::pdfPage`)**: Renders a validated 1-based page (`page >= 1`, optional positive-area `NormRect` crop + saved-note highlights) inside a Markdown or rich document—e.g. `![[paper.pdf#page=12]]` or `![Fig 3](paper.pdf#page=12)`.
- **PDF Book Embed (`MediaKind::pdfBook`)**: Embeds an interactive `PageCatalogView` or `PageReaderView` inside a **bounded block viewport**, scoped to `all` or a validated 1-based inclusive page range (`pages=10-25`), resolving against the loaded page count with explicit fallback cards for missing PDFs or out-of-range selectors.
- **Single Gesture Owner**: When an outer document lasso starts outside the embed, the entire embed acts as an atomic `MediaElement`; when a gesture starts inside an active inner PDF embed, the inner viewer owns the lasso and emits full-page normalized rects tagged with `(source_rev, abs_page, embed_id)`.
- **Shared Cache & Selection**: Embedded PDF blocks share the window's `PageBitmapCache` and support multiple embeds of the same PDF, nested scrolling, and `U+FFFC` delete+undo restoration.

## 5. Companion OCR Sidecar Format (`emaki-page-images`)

```json
{
  "version": 1,
  "page_width": 1654,
  "page_height": 2339,
  "language": "ja+en",
  "blocks": [
    {
      "text": "全文または段落テキスト。",
      "words": [
        { "text": "全文", "rect": [0.12, 0.18, 0.19, 0.21], "confidence": 0.98 }
      ]
    }
  ]
}
```
- Coordinates are normalized `[x0, y0, x1, y1]` in `[0.0, 1.0]`, so OCR boxes remain valid even if the host generates downsampled thumbnail images.
- The library provides pure `parse_ocr_sidecar` / `serialize_ocr_sidecar` helpers and `OcrPageLayer -> TextLayer` conversion; actual OCR execution (Apple Vision, Tesseract, cloud OCR) and file storage remain host responsibilities.
