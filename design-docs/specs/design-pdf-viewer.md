# Design Specification: Emaki GPUI PDF & Page-Image Viewer (`emaki-pdf` / `emaki-page-images`)

> **Revision 2 (2026-11-30, implementation contract).** §1–§6 keep the Revision 1 intent; §0 lists the
> Revision 1 statements that Revision 2 corrects. §7–§16 are the binding contract for TASK-PDF-002..009
> (`impl-plans/active/pdf-viewer-00-overview.md`). Where §1–§6 and §7–§16 disagree, §7–§16 win.
> WASM (`emaki-wasm`) and any web frontend are deferred and out of scope.

## 0. Revision 2 Corrections to Revision 1

| Revision 1 statement | Revision 2 contract | Reason |
| --- | --- | --- |
| `emaki-page-core` reuses `emaki-core::{lasso, sentence}` | There is no `sentence` module. Sentence expansion is `emaki_core::lasso::expand_to_sentence` / `expand_block_hit`. Polygon hit-testing is `emaki_core::lasso::overlaps` / `filter_hits` | Matches the code at HEAD 7141e36 |
| `NormPt` / `NormRect` are `f32` in `[0.0, 1.0]` | Fixed-point integers in `0..=10000` (`10000 = 1.0`), as in `PageView.lean` (`normScale`). The JSON and crop boundary uses decimal-aware f64 quantization (§8.1), and f32 appears only in paint code | Lets the Rust projection match Lean exactly, so the oracle can compare it |
| `emaki-pdf-hayro` depends on `hayro-syntax` | Depends on `hayro =0.9.0` and `hayro-interpret =0.9.0` only. `hayro_interpret` re-exports `hayro_syntax` and `kurbo` | Fewer pins, one feature set |
| `emaki-pdf-gpui` "depends on emaki-page-core + gpui" (the embed lives there and hooks the kit) | `emaki-pdf-gpui` depends on `gpui`, `emaki-core` and `emaki-page-core`, and **not** on `emaki-gpui`. The `CustomElementRenderer` adapter lives in `emaki-gpui::kit::pdf_embed` (§12) | Avoids a crate cycle, because the `emaki-gpui` demo must host the PDF views |
| "wasm32-ready" core | `emaki-page-core` stays std-only with no third-party deps. wasm32 is not a gate | WASM deferred |
| Sections numbered 4 → 6 → 5 | Kept as written. §6 (embedding) is detailed in §12 | Kept so existing references still resolve |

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
├── emaki-page-core/        # ZERO third-party deps (depends only on emaki-core); PageView.lean
│   ├── coords.rs           # NormPt / NormRect (fixed-point 0..=10000), to_px floor/ceil projection
│   ├── model.rs            # PageSource trait, PageMeta, TextLayer, WordBox, ImageRegion, PageHighlight, CancelToken, RgbaBitmap
│   ├── selection.rs        # select_lasso -> SelectionExtracted (reuses emaki_core::lasso)
│   ├── search.rs           # find_text over PageSource text layers (§8.4)
│   └── embed_spec.rs       # PdfEmbedSpec parse/validate/resolve (§12.1)
├── emaki-pdf-hayro/        # hayro =0.9.0 + hayro-interpret =0.9.0
│   ├── document.rs         # HayroPdfSource implementing PageSource
│   ├── raster.rs           # synchronous, cancellable page raster at a requested pixel size
│   ├── extract.rs          # custom hayro_interpret::Device: glyph boxes -> TextLayer, image placements -> ImageRegion
│   └── sample.rs           # dependency-free minimal PDF writer for fixtures + demo (§13)
├── emaki-page-images/      # image =0.25.10 (png, jpeg, webp) + serde/serde_json for the sidecar
│   ├── deck.rs             # ImagePageSource implementing PageSource
│   └── ocr.rs              # OcrPageLayer v1: parse/serialize/to_text_layer
└── emaki-pdf-gpui/         # gpui + emaki-core + emaki-page-core (NOT emaki-gpui, NOT hayro)
    ├── cache.rs            # PageBitmapCache: bounded LRU, drop_image on eviction, raster job scheduling
    ├── overlay.rs          # highlight quads + live lasso stroke painter
    ├── catalog_view.rs     # PageCatalogView
    ├── reader_view.rs      # PageReaderView
    └── embed.rs            # PdfPageEmbed, PdfBookEmbed, PdfSourceResolver
crates/emaki-gpui/src/kit/pdf_embed.rs   # markdown_document adapter (§12.0) + PdfEmbedRenderer (§12.2)
```

### Why Separate `emaki-page-core`, `emaki-pdf-hayro`, and `emaki-page-images`?
- **No persistence in the viewer**: `emaki-pdf-gpui` never writes to disk or a database; hosts own note storage and pass `PageHighlight` slices in / receive `SelectionExtracted` callbacks out.
- **Zero-dependency core**: All geometry, lasso hit-testing, sentence expansion, and highlight projection live in `emaki-page-core` (sub-second unit tests, `NormRect` projection oracle-compared against `proofs/Emaki/PageView.lean`).
- **Modular backends**: Apps that only need scanned notebook images + companion OCR don't need to compile `hayro`; apps that need PDFs use `emaki-pdf-hayro` (Pure Rust, no PDFium binary distribution headaches). (The `emaki-gpui` demo itself links both, §7.)

## 3. GPUI Optimization Architecture

1. **Scale-Invariant Normalized Coordinates (`Emaki/PageView.lean`)**:
   - Every highlight (`PageHighlight`), OCR/PDF word box (`WordBox`), and image region (`ImageRegion`) is stored in page-normalized fixed-point `0..=10000` coordinates relative to the oriented PDF CropBox / scanned image bounds (origin top-left, y down, after `/Rotate`).
   - Painting a highlight on a 120×160px catalog card or a 2400×3300px zoomed page floors `(x0, y0)` and **ceils** `(x1, y1)` (`NormRect.toPx_in_bounds`, `NormRect.toPx_pos_area`) so thin highlights never collapse to `0×0` on miniature cards.
2. **Custom `hayro_interpret::Device` Extraction (`emaki-pdf-hayro`)**:
   - `hayro 0.9.0` provides CPU RGBA rasterization; text glyph boxes and embedded image placement boxes are extracted by implementing a custom `hayro_interpret::Device` (`draw_glyph_run` for positioned glyphs + CTM transforms, `draw_image` for painted image placements + active clip paths).
   - Handles missing `ToUnicode` CJK mappings gracefully (image-only/unmapped pages degrade to region-crop selection).
3. **2-Tier LOD Progressive Rasterization & GPUI Memory Lifecycle**: see §9–§10.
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
   - **Image hit-test**: Find any PDF `ImageRegion` intersecting the polygon; if no embedded PDF image object is hit (or on a scanned page image), include the positive-area lasso bounding box as `crop_rect`.
   - Emit `SelectionExtracted { source_rev, abs_page, embed_id, raw_ranges, expanded, expanded_text, sentence_rects, image_regions, crop_rect }` in **full-page normalized coordinates** (even for cropped embeds) to the host callback.

## 6. Embedding PDF Pages & PDF Books inside Text / Markdown Viewer & Rich Editor

Both `DocumentViewPart` (Markdown / text viewer) and `RichEditorPart` can embed single PDF pages or interactive PDF books. `Emaki/Rich.lean` models these as `MediaKind.pdfPage` / `MediaKind.pdfBook` with `PdfPageSpec` and `MediaKind.Wf`. The Rust kit carries them as `emaki_core::rich::MediaKind::Custom { kind: "pdf-page" | "pdf-book", payload }` (§12), so `emaki-core::rich` is not changed.

- **Single Page Embed (`pdf-page`)**: Renders a validated 1-based page (`page >= 1`, optional positive-area `NormRect` crop + saved-note highlights), e.g. payload `paper.pdf#page=12`.
- **PDF Book Embed (`pdf-book`)**: Embeds an interactive `PageCatalogView` or `PageReaderView` inside a **bounded block viewport**, scoped to `all` or a validated 1-based inclusive page range (`pages=10-25`), resolving against the loaded page count with explicit fallback cards for missing PDFs or out-of-range selectors.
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
- The library provides pure `parse_ocr_sidecar` / `serialize_ocr_sidecar` helpers and `OcrPageLayer -> TextLayer` conversion; actual OCR execution (Apple Vision, Tesseract, cloud OCR) and file storage remain host responsibilities. Validation and round-trip rules: §8.4.

---

## 7. Dependency Graph & Third-Party Pins (binding)

```
emaki-core (zero deps)
  └─ emaki-page-core (emaki-core only)
       ├─ emaki-page-images  (+ image, serde, serde_json)
       ├─ emaki-pdf-hayro    (+ hayro, hayro-interpret)
       └─ emaki-pdf-gpui     (+ gpui; emaki-core)
emaki-gpui (lib + demo bin) → emaki-pdf-gpui, emaki-page-core, emaki-pdf-hayro, emaki-page-images
```

- All four new crates join `[workspace] members` (not `default-members`, so `mise run check` stays core-only). Each sets `version/edition/rust-version/license/repository.workspace = true` and `[lints] workspace = true`, and lists `emaki-*` siblings as `{ path = ... }` entries in root `[workspace.dependencies]`.
- New root pins: `hayro = "=0.9.0"`, `hayro-interpret = "=0.9.0"` (both `Apache-2.0 OR MIT`, verified in the registry sources). `serde` and `serde_json` are pinned to the exact versions **already present in `Cargo.lock`** (which gpui-pre pulls in transitively, so no new download and no duplicate). `serde` gets `features = ["derive"]`. The workspace `image = "=0.25.10"` entry gains `features = ["png", "jpeg", "webp"]`. gpui-pre already enables a superset of these features, so the GPUI feature set and build do not change. All of these are recorded in `THIRD_PARTY_NOTICES.md`.
- `emaki-gpui` depends on `emaki-pdf-hayro` and `emaki-page-images` directly (no cargo features), because the demo binary in the same package needs them. That is the smallest option. A separate demo crate or optional features would add structure that no requirement asks for. The build-time cost is accepted and is tracked by `mise run timings` if it regresses.
- `emaki-core` changes for this feature: **none** (the strip module is owned by `design-carousel-strip.md`). `emaki-page-core` only calls existing public `emaki_core::lasso` functions.

## 8. Data Model Contracts (`emaki-page-core`)

### 8.1 Coordinates (`coords.rs`) — Lean `Emaki.PageView`
- `pub const NORM_SCALE: u32 = 10_000;` `NormPt { x: u16, y: u16 }`. `NormRect { x0, y0, x1, y1: u16 }` with `is_wf()` (`x0≤x1≤10000 ∧ y0≤y1≤10000`) and `is_pos_area()` (strict) mirroring `NormRect.Wf` / `PosArea`.
- `NormRect::to_px(self, page_w: u32, page_h: u32) -> PxRect` computes `x0 = x0*w/10000` (floor) and `x1 = min(w, ceil(x1*w/10000))`, all in `u64` so nothing overflows. It must be **bit-identical** to `NormRect.toPx` (oracle family `pageview`, §14).
- **Unit → fixed-point quantization (decimal-aware; used by the OCR sidecar and the embed `crop` parameter)**: `NormRect::from_unit([f64; 4]) -> Result<NormRect, CoordError>`.
  - Input validation happens **before** quantization. A rect is rejected (with no clamping and no rounding into validity) if any value is non-finite, `< 0` or `> 1`, or if `x0 > x1` or `y0 > y1`.
  - Each value `v` is quantized with `s = v * 10000.0` in f64. If `|s − s.round()| ≤ 1e-6`, the value is the exact integer `s.round()`. Otherwise low edges use `floor(s)` and high edges use `ceil(s)` (outward).
  - This makes every canonical 4-decimal value map exactly to its integer, so `0.0007` → 7 even though `0.0007 * 10000` is `6.999…` in binary. Values with more than 4 decimals are still quantized outward (`0.00074` → x0 = 7, `0.00074` as x1 → 8).
  - `NormRect::to_unit_string(n: u16) -> String` writes exact decimal text from integers (`format!("{}.{:04}", n / 10000, n % 10000)`), so no float formatting is involved.
  - f32 is used only in paint code. All of these helpers are tested-only.
- `NormPt::from_local(px, py, page_w, page_h)` maps pointer positions to normalized space (floor, clamped). Lasso polygons are converted to `emaki_core::lasso::SurfacePt { x: i64::from(pt.x), y: … }` and hit boxes to `HitBox` in the same fixed-point units. Hit-testing therefore never depends on the display scale.

### 8.2 Page model (`model.rs`)
- `PageSourceKind { Pdf, ScannedImage { has_ocr: bool } }` with `supports_text_selection()` = Lean `PageSourceKind.supportsTextSelection`.
- `PageMeta { width: f32, height: f32 /* oriented points or image px; aspect only */, kind: PageSourceKind }`.
- `TextLayer { blocks: Vec<TextBlock> }`. `TextBlock { id: u32, text: String, words: Vec<WordBox> }`. `WordBox { range: Range<usize> /* UTF-8 byte offsets into block.text, the unit emaki_core::lasso::expand_to_sentence uses */, rect: NormRect }`. Block order is reading order. Invariant (checked by `TextLayer::validate`): every word range is non-empty, in bounds, on a char boundary, and in non-decreasing order.
- `ImageRegion { id: u32, rect: NormRect }` (positive area only; clipped to the active clip path's bbox and the page).
- `PageHighlight { id: u64, page: u32 /* 0-based absolute */, rects: Vec<NormRect>, color: emaki_core::palette::Rgba }`.
- `CancelToken(Arc<AtomicBool>)` with `cancel()` / `is_cancelled()`. `RgbaBitmap { width: u32, height: u32, pixels: Vec<u8> /* straight RGBA8, row-major */ }`.
- `trait PageSource: Send + Sync { fn source_id(&self) -> u64; fn page_count(&self) -> u32; fn page_meta(&self, page: u32) -> Option<PageMeta>; fn text_layer(&self, page: u32) -> Option<Arc<TextLayer>>; fn image_regions(&self, page: u32) -> Arc<[ImageRegion]>; fn render(&self, page: u32, width_px: u32, height_px: u32, cancel: &CancelToken) -> Result<RgbaBitmap, RenderError>; }`. `RenderError { Cancelled, PageOutOfRange, Backend(String) }`. Sources cache extraction results internally (computed at most once per page).

### 8.3 Selection (`selection.rs`)
- `select_lasso(layer: Option<&TextLayer>, regions: &[ImageRegion], poly: &[NormPt], ctx: SelectionCtx { source_rev, abs_page, embed_id: Option<u64> }) -> Option<SelectionExtracted>`. It returns `None` for polygons with fewer than 3 vertices or zero filled area (the Lean `filterHits_degenerate_empty` guard plus the collinear rule). A drag rectangle (TextDrag tool) is passed in as a 4-vertex polygon, so it goes through the same path.
- Algorithm: (1) the word hits are the `WordBox`es that `emaki_core::lasso::overlaps` reports. (2) Each hit range is kept as raw and expanded on its own with `expand_block_hit(block.text, r.start, r.end)`. (3) Expansions are merged only within their `block_id` (overlapping or touching ranges). (4) `expanded_text` joins the merged spans in reading order with `"\n"` between spans. (5) `sentence_rects` are the rects of every word whose range intersects a merged span. (6) `image_regions` are the `ImageRegion`s the polygon overlaps. If there are none, `crop_rect = Some(lasso bbox)` when that bbox has positive area.
- `SelectionExtracted { source_rev: u64, abs_page: u32, embed_id: Option<u64>, raw_ranges: Vec<(u32, Range<usize>)>, expanded: Vec<(u32, Range<usize>)>, expanded_text: String, sentence_rects: Vec<NormRect>, image_regions: Vec<ImageRegion>, crop_rect: Option<NormRect> }`. All rects are full-page normalized, including inside cropped embeds.

### 8.4 OCR sidecar v1 (`emaki-page-images::ocr`)
- `parse_ocr_sidecar(&str) -> Result<OcrPageLayer, OcrError>` rejects: `version != 1`, a missing `blocks`, a `rect` that is not 4 finite numbers in `[0,1]` with `x0≤x1, y0≤y1`, and a `confidence` outside `[0,1]`. Unknown fields are ignored. `language` is optional.
- The model stores rects as `NormRect` (quantized with `NormRect::from_unit`, §8.1). `serialize_ocr_sidecar` writes each coordinate with `to_unit_string`. **Round-trip contract**: `parse(serialize(m)) == m` for every model `m` obtained from `parse`, compared exactly on the fixed-point model. Byte-identical JSON is not required.
- **Required regression tests**:
  - every integer `n` in `0..=10000` round-trips exactly as a low edge **and** as a high edge (exhaustive);
  - `0.00074` as x0 parses to 7, then serializes to `0.0007`, then reparses to 7, and the same value as x1 gives 8 → `0.0008` → 8;
  - the edges `0`, `1`, `0.0`, `1.0000` parse to 0 and 10000;
  - inputs with more than 4 decimals are quantized outward;
  - `-0.0001`, `1.00001`, `NaN` (as a string, which JSON rejects anyway) and inverted rects are rejected.
- **Text search (owner: `emaki-page-core::search`, pure, no UI obligation)**: `find_text(source: &dyn PageSource, query: &str) -> Vec<TextMatch>`, where `TextMatch { page: u32, block_id: u32, range: Range<usize> /* UTF-8 bytes in block.text */, rects: Vec<NormRect> }`.
  - Matching is a case-sensitive exact substring search over each block's `text`. Matches are non-overlapping and ordered by page, then block, then offset. Each match's `rects` are the rects of the words whose range intersects the match. An empty query returns no matches.
  - Pages whose `text_layer` is `None` (an image without OCR, or an unmapped PDF page) contribute no matches. This is how search becomes available just by attaching OCR.
  - Hosts own the search UI. They show results by calling `PageReaderView::go_to_page(m.page)` and passing `m.rects` as a `PageHighlight` through `set_highlights`.
  - **Required tests**: `repeated_words.ocr.json` attached to an image page returns exactly two matches for the repeated word, with distinct, increasing `range`s that point at the first and second occurrence. The same image without OCR returns `[]`.
- `OcrPageLayer::to_text_layer()` gives block `id` = array index. Each word's `range` is found by a **forward search from a cursor** in `block.text`, so a repeated word maps to its next occurrence. A word that is not found keeps its rect but gets an empty range at the cursor, and `validate` drops it from text hit-testing. The OCR-with-repeated-words fixture exists to test this rule.

## 9. Raster & Extraction Backend (`emaki-pdf-hayro`)

- `HayroPdfSource::open(bytes: Arc<[u8]>) -> Result<Self, PdfError>` reads the page count and the oriented page sizes up front. TASK-PDF-002 determines whether `hayro::Pdf` is `Send + Sync`. If it is, one parsed instance is shared. If not, `render`/extraction re-parses from the shared bytes per call. The result is recorded in the plan. `source_id` is a hash of the bytes.
- **Raster**: `render(page, w, h, cancel)` renders with `hayro::render` using `x_scale = w / page_w`, `y_scale = h / page_h`, an opaque white background (so alpha = 255 and the premultiplied/straight question cannot arise) and the default `RenderSettings`. Requested sizes are capped at 8192 px per side because hayro's `Pixmap` dimensions are `u16`. **Cancellation granularity is per job**: hayro/hayro-interpret 0.9.0 expose no cooperative cancellation API (verified in the registry sources). So `cancel` is checked before parsing, before rendering and after rendering, and if it is set the call returns `RenderError::Cancelled`. Mid-page interruption is explicitly not provided.
- **LOD tiers** are a cache/scheduling concept (§10), not separate backend APIs. **Thumbnail** = card box × device scale (long side ≤ 720 px). **Page** = displayed page size × device scale (long side ≤ 4096 px).
- **Extraction** (`extract.rs`): a custom `Device` driven by `hayro_interpret::interpret_page` collects:
  - glyphs from `draw_glyph_run`: Unicode comes from `Glyph::as_unicode()`, and the box is the glyph advance × [descent, ascent] (or the font bbox when available) under the glyph transform, mapped through the page's initial transform into oriented page space and then to `NormRect`. Glyphs without Unicode are skipped.
  - images from `draw_image`: the unit square under the CTM, intersected with the active clip stack's bbox, gives an `ImageRegion` (only when it has positive area). A repeated XObject yields one region per placement.
  - **Word / line / block segmentation (a tested-only heuristic that works on lines, not adjacent glyphs)**:
    1. **Words**: a word ends at whitespace or at a horizontal gap > 0.3 em.
    2. **Lines**: glyphs go into the same line while their baseline stays within 0.3 × line height of the line's baseline and x does not move backwards by more than 1 em. Otherwise a new line starts.
    3. **Blocks**: each line is compared with the current block, never glyph-to-glyph across a line reset. A line **continues** the block when both of these hold:
       - its baseline is below the previous line's baseline by between 0.5× and 1.6× the line height;
       - its x-extent overlaps the block's column extent (`[min x0, max x1]` of the block's lines) by at least 50% of the shorter extent.
       Otherwise it **starts a new block**. That covers a baseline moving up (the top of the next column), a paragraph gap larger than 1.6× the line height, and no horizontal overlap (a different column).
       A soft-wrapped line that ends at 65% of the page width and continues at 10% on the next line therefore stays in the same block.
    4. **Block text**: lines in a block are joined with a single space `' '`. When the characters on both sides of the join are CJK (Han, Hiragana, Katakana or full-width punctuation), they are joined with no separator. `'\n'` is never inserted inside a block, because `expand_to_sentence` treats it as a terminator. That lets sentence expansion cross a visual wrap. Word ranges index into the joined text.
    Unmapped pages produce `text_layer = None`, so selection falls back to region crop.
- **Spike (TASK-PDF-002) exit criteria**: every output below is recorded in the TASK-PDF-002 plan file's `Spike Record` section as **confirmed** (with evidence) or **unresolved** (with the observation and the chosen fallback). TASK-PDF-005/006/007 are not frozen until each output has one of those two statuses.
  - S1: Device-based extraction aligns with the page on the three overlay fixtures (§13: rotated and cropped; CJK with missing ToUnicode; repeated image in a transformed Form XObject).
  - S2: the `Pdf` thread-safety choice (shared instance or re-parse per call).
  - S3: the u16 pixmap cap and the opaque-white raster path.
  - S4: per-job cancellation discards stale work.
  - S5 (**GPUI memory lifecycle**): a background RGBA → BGRA → `RenderImage` pipeline driven through a scripted scroll, zoom and document close. It records **three separate series**: CPU `RenderImage` bytes, in-flight raster jobs, and per-window atlas residency (images painted and not yet passed to `drop_image`). The headless series come from the §10 `AtlasEvictor` recorder (required evidence). A native run of the demo or spike window that counts `Window::drop_image` calls is recorded as observed, or as "not observed" when no native window is accessible. A successful build alone is not evidence for S5.
  - S6 (**120px Browse/Select prototype**): a catalog grid at card size 120 with mixed-aspect pages (portrait, landscape and square). The pure routing helper `catalog_hit(point, grid) -> Option<(page, card_local NormPt)>` and the mode state machine are tested headless. The tests show that Browse click/Enter emits `PageActivated`, that a Select drag captures to the starting card, records a lasso and emits no activation, and that Esc cancels with no event. The same three interactions are observed natively, or recorded as "not observed".

## 10. `PageBitmapCache` & Residency (`emaki-pdf-gpui::cache`)

- One `Entity<PageBitmapCache>` per window, created by the host and passed to every PDF view and embed in that window. That is the only sharing mechanism, with no gpui `Global`.
- Key: `(source_id, page, Lod::{Thumbnail, Page}, width_px)`. Value: `Arc<RenderImage>` plus its byte size and a `painted` flag. Budgets: `max_entries` (default 256) and `max_bytes` (default 512 MiB CPU). LRU order is updated whenever a view requests a key during render.
- **Consumers & demand**: every view or embed that displays pages calls `register_consumer(source_id) -> ConsumerId` once. It then calls `set_demand(consumer, keys: &[CacheKey])` every frame with its visible + overscan keys. The cache's demand set is the **union over all consumers**. RGBA → BGRA swizzle happens on the background task before `RenderImage::new(Frame)`. Jobs run on `cx.background_executor()`. In-flight jobs are tracked as `key → (CancelToken, generation)`. A job is cancelled only when its key leaves the union demand, or when its LOD/size is superseded. A completed job whose generation is stale is discarded without being inserted.
- **Owning window**: `PageBitmapCache::new(window_handle: AnyWindowHandle)` is created by the host inside the window it serves and stores that handle. Every painted entry removed for any reason is first queued in `pending_atlas_drops`, together with its `EvictReason`. Queued drops are delivered by `flush(&mut self, evictor: &mut impl AtlasEvictor)`. `flush` is called (a) at the end of each consumer's render (where a `&mut Window` is available) and (b) from a deferred task after any release. In case (b), `cx.defer` calls `window_handle.update(cx, |_, window, cx| cache.update(cx, |c, _| c.flush(window)))`. If the window is already closed, `update` fails, its atlas no longer exists, and the queued `Arc`s are dropped with reason `WindowClosed` without calling `drop_image`. Every painted removal is therefore delivered to the owning live atlas exactly once, or discarded together with that atlas.
- **Closing a consumer**: views and embeds register `cx.on_release(|this, cx| this.cache.update(cx, |c, cx| c.release_consumer(this.consumer, cx))).detach()` when they are created. `on_release` provides only `&mut App`, so `release_consumer` takes no `Window`. It **withdraws only that consumer's demand**, queues any removals, and schedules the deferred `flush` described above. Keys still demanded by another consumer keep their entries and in-flight jobs untouched. Entries that are no longer demanded become ordinary LRU candidates. **Source-wide cleanup** (remove every entry and job for `source_id` and queue painted entries with `SourceReleased`) runs only when the source's last consumer is released, that is, when its consumer count reaches 0. Retired embeds release their consumer the same way (§12.2).
- **Offscreen withdrawal without release**: a retained pane that stops rendering would otherwise pin its last demand. So every PDF view and embed exposes `set_visible(&mut self, visible: bool, cx)`. `set_visible(false)` immediately calls `set_demand(consumer, &[])` (the consumer stays registered and the view keeps all its state). Jobs leaving the union demand are cancelled, and its entries become LRU candidates. `set_visible(true)` marks the view so that its next render rebuilds demand. The strip host calls these from `on_visibility`: Offscreen gives `false`, and Active or Overscan give `true` (design-carousel-strip §6.2).
- **Eviction and admission (both budgets are hard caps)**: `PageBitmapCache::evict` runs at the end of each frame's render pass, followed by `flush`. Victims are chosen in this order until `live_entries ≤ max_entries` and `live_bytes ≤ max_bytes`:
  1. entries not demanded by any consumer, least recently used first;
  2. demanded Page-LOD entries, least recently requested first (their consumers fall back to the Thumbnail tier, or to a placeholder);
  3. **demanded Thumbnail entries, least recently requested first**.
  **Admission**: a completed job is inserted only if, after applying steps 1–3 to entries **older** than it, it fits in both budgets. Otherwise it is refused. A single item larger than `max_bytes` is always refused, and the config requires `max_entries ≥ 1`. Refused or demand-evicted keys are marked `Deferred`. A deferred key that is still demanded is **reconsidered** (one new raster attempt, then admission as above) only when one of these **retry triggers** occurs:
    - (a) budget is freed: an entry is evicted, a consumer is released, or the budget is increased;
    - (b) the requesting consumer's own demand set changes (scroll, zoom or visibility);
    - (c) a **union-demand change makes capacity reclaimable**: after a `set_demand` from any consumer (including `set_visible(false)`), at least one resident entry has become undemanded. That entry is a step-1 victim the admission may evict.
    Triggers are edge events. A frame whose union demand and budgets equal the previous frame's never re-queues a deferred key, which prevents raster retry loops.
  **Display while deferred**: the view paints a neutral placeholder card of the page's aspect ratio with its page number. Highlights are still painted, because `NormRect::to_px` needs no bitmap.
  For every painted entry removed, the cache drops the `Arc` and delivers `drop_image(arc, reason)` **exactly once** through `flush`. `reason` is one of `EvictReason::{Lru, DemandPressure, SourceReleased}`, plus `WindowClosed`, which is discarded without a drop call. `impl AtlasEvictor for gpui::Window` forwards to `Window::drop_image` (gpui-pre 0.3.14 `window.rs`). A test recorder implements the same trait so the residency test runs headless (no display). `RenderImage::new` needs no window.
- **Required test (bounded residency)**: a synthetic 500-page source with a 12-page visible window scrolled across all pages and back. Invariants checked every frame: `live_entries ≤ max_entries`, `live_bytes ≤ max_bytes`, `drop_image` called once per evicted painted image, and `inserted − evicted == live`.
- **Required test (two-consumer close)**: consumers A and B of the same source both demand and paint key K. After `release_consumer(A)`, K is still live, its job (if any) is not cancelled, and the recorder logs **no** `drop_image` for K. After `release_consumer(B)` and the deferred `flush` with a live window (the recorder), the recorder logs exactly one `drop_image(K, SourceReleased)`, and the source has no entries or jobs. The recorder distinguishes `Lru`, `DemandPressure` and `SourceReleased` throughout. A variant releases the last consumer after the window has closed (the flush target is unavailable). The pending drops are then discarded as `WindowClosed` with no recorder call and no panic.
- **Required test (Offscreen without release)**: consumers A and B demand the shared key K, and A also demands key J. `set_visible(false)` on A empties A's demand while A stays registered. K stays live and its job is not cancelled, because B still demands it. J's job is cancelled and J becomes an LRU candidate. `set_visible(true)` followed by A's next `set_demand` restores A's demand without re-registering.
- **Required tests (demanded-thumbnail pressure)**:
  - *Entry cap*: `max_entries = 256` and 257 distinct Thumbnail keys are demanded across catalog consumers, with no undemanded and no Page-LOD entries. After maintenance `live_entries ≤ 256`, and exactly one key is `Deferred` (the least recently requested). Every painted thumbnail actually evicted produces one `DemandPressure` record. No new raster job is issued for the deferred key while budgets and demand stay unchanged across 10 further frames.
  - *Byte cap*: the same setup with `max_bytes` below the size of the demanded thumbnails gives `live_bytes ≤ max_bytes` with the same deferral and recording rules.
  - *Oversized item*: a single thumbnail larger than `max_bytes` is refused and never inserted.
  - *Reclaimed capacity (trigger c)*: `max_entries = 1`. Consumer A's thumbnail A is resident and painted. Consumer B, in another retained pane, demands thumbnail B, which is `Deferred`. A then calls `set_visible(false)`, while B's demand stays unchanged and nobody is released. B is reconsidered **without changing its own demand**. Its completed raster evicts A (exactly one `drop_image(A, Lru)` through `flush`) and is admitted, so `live_entries` never exceeds 1. Ten further frames with unchanged demand issue no new job and record no further eviction.
- All cache behaviour is tested-only (no Lean model).

## 11. Views (`emaki-pdf-gpui`)

- **Overlay** (`overlay.rs`): `paint_highlights(bounds, page_px, &[NormRect], color, window)` uses `NormRect::to_px` against the page's integer pixel size inside `bounds`. `paint_lasso(points, window)` uses `PathBuilder::stroke`. This painter is shared by catalog, reader and embeds.
- **`PageCatalogView`**: `new(source: Arc<dyn PageSource>, cache, cx)`. `set_card_size(px)` is clamped to `120..=360`. `set_highlights(Vec<PageHighlight>)`. Grid: `cols = max(1, floor((w + gap) / (card + gap)))`, cell height = `card × 4/3`, and the page is fitted inside its cell with its aspect ratio preserved. It is rendered with gpui `uniform_list` over rows, with one row of overscan, and requests Thumbnail LOD. Modes are `Browse` (default; a click or Enter emits `PageActivated(u32)`, arrows move the focus) and `Select` (a drag records a lasso on the starting card, `PageActivated` is suppressed, Esc cancels). Event: `PageCatalogEvent::{PageActivated(u32), SelectionExtracted(SelectionExtracted)}`.
- **`PageReaderView`**: `new(source, cache, cx)`. Layout is `ReaderLayout::{Continuous, Single}` with zoom `25..=400%`. Continuous layout uses `emaki_core::Heightmap` with one block per page (height = page height at zoom + gap) for virtualization and scroll anchoring. Single layout shows one page, and PageUp/PageDown change it. Progressive LOD: a cached Thumbnail is drawn scaled as soon as it exists, Page LOD is requested, and the view swaps when that tile is ready. Tools are `ReaderTool::{Browse, TextDrag, Lasso}`. While dragging it shows a live preview (it recomputes `select_lasso` at most once per frame and paints the `sentence_rects`), and on release it emits `PageReaderEvent::SelectionExtracted`. `go_to_page(u32)`.
- Every catalog view, reader view and page embed registers one cache consumer when it is created. It calls `set_demand` each frame while visible and `release_consumer` from a detached `cx.on_release`, and it exposes `set_visible(bool)` (§10). Deferred keys are shown as placeholder cards with highlights (§10).
- Both views accept page subsets (`PageRange`), so book embeds can restrict them (§12). Both render without a display only through their pure helpers (grid math, visible-range math). Their GPUI rendering is verified by `mise run build` and by manual demo observation.

## 12. Embedding Contract (TASK-PDF-009)

### 12.0 Markdown entry (`emaki_gpui::kit::pdf_embed::markdown_document`)
- `markdown_document(markdown: &str) -> DocumentSource` is a small line-based adapter. It is not a Markdown engine, so ordinary Markdown is untouched.
  - **Fence rule (same as `emaki-core/src/highlight/markdown.rs`)**: the adapter tracks `in_fence` while scanning lines. A line whose `trim_start()` begins with three backticks toggles `in_fence` and is kept literally. Lines inside a fence are never converted.
  - **Converted lines**: a line **outside a fence** whose trimmed content is exactly `![[<target>]]` and whose `<target>` path contains `.pdf` (case-insensitive) is replaced by a single `U+FFFC` through `RichStore::insert_element`, with `ElementDisplay::Block` and `MediaKind::Custom { kind, payload: <target> verbatim }`.
  - **Kind selection**: the kind is chosen only from the fragment key. `#page=` gives `kind = "pdf-page"` with metrics 600×420. `#pages=`, or no fragment, gives `kind = "pdf-book"` with metrics 600×480. A bare `x.pdf` means `pages=all`.
  - **Output**: `DocumentSource::Rich { text, store, canvases: vec![] }`.
  - **No embeds**: if no line matches, it returns `DocumentSource::Text { text, language: LanguageId::Markdown }` unchanged, so existing Markdown behaviour is preserved.
  - **Validation is deferred**: the adapter never validates. The raw payload reaches the renderer, so invalid selectors and crops end at the §12.1 fallback card.
  - **Accepted limitation**: a document that contains embeds is shown as Rich plain text, so Markdown syntax highlighting is lost for that document.
- **Rich editor entry**: `RichEditorPart::insert_custom("pdf-page" | "pdf-book", payload, cx)` (existing API). It produces the same `MediaKind::Custom` record, so both hosts reach the same renderer, resolver and validation.
- **Demo**:
  - The document pane is built with `markdown_document` from Markdown containing one valid `pdf-page` with a crop, one valid `pdf-book` (`pages=2-3&view=catalog`), one invalid crop (`#page=1&crop=-0.2,0.1,0.5,0.8`) and one out-of-range page (`#page=99`).
  - The rich pane inserts one valid and one invalid embed through `insert_custom`.
- **Required tests**:
  - both Markdown spellings produce the expected `Custom` kind and payload;
  - a document whose only directive `![[example.pdf#page=1]]` sits between fence lines stays `DocumentSource::Text` and is byte-identical to the input, with no resolver call;
  - a mixed document with that fenced example plus the same directive outside the fence produces exactly one custom element (the outside line), and the fenced line is kept verbatim;
  - a document without embeds stays `DocumentSource::Text` with `LanguageId::Markdown`;
  - **bare target end to end**: `![[example.pdf]]` outside a fence becomes `pdf-book` with payload `example.pdf`. `PdfEmbedSpec::parse` accepts it as all pages in reader view, and `resolve(page_count)` returns `0..page_count`. `![[example.pdf#]]` and `![[example.pdf#pages=]]` still reach the fallback;
  - `PdfEmbedSpec::parse` rejects each invalid example (§12.1).

### 12.1 Payload grammar & validation (`emaki-page-core::embed_spec`, tested-only, aligned with `Rich.lean`)
- `pdf-page`: `<src>#page=<N>[&crop=<x0>,<y0>,<x1>,<y1>]`. `N` is a decimal integer ≥ 1.
  - **Raw crop validation happens before conversion**: each of the 4 fields must parse as a finite decimal. A crop is rejected if any value is `< 0` or `> 1`, if `x0 ≥ x1` or `y0 ≥ y1` (zero area or inverted), or if it does not have exactly 4 fields.
  - Only a crop that passes is quantized with `NormRect::from_unit` (§8.1). The result is then checked with `is_pos_area()` (`MediaKind.Wf` for `pdfPage`).
  - Nothing is clamped or rounded into validity. For example, `-0.2,0.1,0.5,0.8`, `0.5,0.1,0.5,0.8`, `0.6,0.1,0.5,0.8`, `0,0,1.5,1` and `nan,0,1,1` are all rejected.
- `pdf-book`: `<src>[#pages=<all|M-N>[&view=<catalog|reader>]]` with `1 ≤ M ≤ N` (`PdfPageSpec.Wf`). A **bare `<src>` with no `#` is valid** and means `pages=all, view=reader`. A `#` followed by an empty or malformed fragment (for example `x.pdf#`, `x.pdf#pages=`, `x.pdf#pages=3-1` or `x.pdf#foo=1`) is rejected and shows the fallback. The default view is `reader`. Unknown keys and duplicate keys are rejected.
- `PdfEmbedSpec::parse(kind, payload) -> Result<PdfEmbedSpec, SpecError>`, then `resolve(page_count) -> Result<ResolvedPages, SpecError::OutOfRange>` (a 1-based input becomes a 0-based `PageRange`). **Intentional divergence**: invalid input is **rejected** and shown as a fallback card. It is not silently clamped (Lean `clampPdfPageSpec` is a normalizer and is not used for user input).
- Fallback card text: `PDF not found: <src>` when the resolver returns `None`, and `Invalid PDF embed: <reason>` for parse or range errors. The card is shown at the element's measured height, and the document never panics.

### 12.2 Kit hook (additive, compatible)
- **Render dispatch stays by kind; lifecycle is a separate notification**. `CustomElementRenderer` gains three defaulted methods:
  - `render_element(&self, ctx: CustomElementCtx, kind, payload, window, cx) -> AnyElement`, which delegates to the existing `render`. `CustomElementCtx { host: EntityId, document_rev: u64, element_id: u64 }`.
  - `host_document(&self, doc: &HostDocument, cx: &mut App)`, a no-op by default. `HostDocument { host: EntityId, document_rev: u64, live: Vec<(u64 /*element_id*/, String /*kind*/, String /*payload*/)> }` lists **all** `MediaKind::Custom` elements currently in the host's store. The list may be empty, including when a Rich source is replaced with Text or Stream.
  - `release_host(&self, host: EntityId, cx: &mut App)`, a no-op by default.
- **Registry**: `CustomElementRegistry` gains `render_element_or_placeholder(ctx, kind, …)`. Like the existing `render_or_placeholder`, it looks the renderer up **by kind** and calls only that renderer. The registry also gains `notify_host_document(&HostDocument, cx)` and `release_host(host, cx)`, which call each **distinct** registered renderer exactly once (deduplicated with `Rc::ptr_eq`, so a renderer registered for both `"pdf-page"` and `"pdf-book"` is notified once).
- **Host changes** (`DocumentViewPart`, `RichEditorPart`): each keeps a `document_rev: u64`.
  - `document_rev` increments **only** on `DocumentViewPart::set_source` and on a **successful** `RichEditorPart::load_json`.
  - `RichEditorPart::clear` is an ordinary undoable edit, as in the existing code (`rich_editor/view.rs:113` records an edit). It does not change `document_rev`.
  - The host calls `customs.notify_host_document(..)` **independently of rendering**: at the end of `set_source`, at the end of a successful `load_json`, and in `RichEditorPart::changed(true, ..)`. `changed` is the existing path every edit, clear, undo and redo goes through. The notification is sent once at construction as well.
  - Blocks call `render_element_or_placeholder` with the current `document_rev`.
  - Each host registers a detached `cx.on_release(|this, cx| this.customs.release_host(host_id, cx))`.
  - The existing `render` / `render_or_placeholder` signatures and behaviour stay unchanged.
- **`emaki_gpui::kit::PdfEmbedRenderer`**: `new(resolver: Rc<dyn PdfSourceResolver>, cache: Entity<PageBitmapCache>, highlights: Rc<dyn Fn(u64 /*source_id*/) -> Vec<PageHighlight>>)`. It is registered for the kinds `"pdf-page"` and `"pdf-book"`.
- **State identity and lifetime**: state is owned per host and per document. The renderer keeps `HashMap<EntityId /*host*/, HostEmbeds { document_rev, live: HashMap<(u64 /*element_id*/, String /*kind*/, String /*payload*/), EmbedState>, tombstones }>`.
  - **Reuse**: an embed view is reused only when `(host, document_rev, element_id, kind, payload)` all match. Any difference creates a new view bound to the newly resolved source. That covers an element id reused after undo followed by a different insert, a same-id element in a replaced document, and an edited payload.
  - **Reconciliation** happens in `host_document`, never in render. (1) If `doc.document_rev` is newer than the stored rev, every entry and tombstone of the older rev is retired at once, whether or not the new list is empty. (2) Within the current rev, a live entry whose `(element_id, kind, payload)` is absent from `doc.live` moves to the tombstones. That covers deleting the last anchor and `clear`. **On that move the view's `set_visible(false)` is called**, so its cache demand is withdrawn at once (other consumers' demand is untouched). Its view state and its consumer registration are kept for undo. (3) A `doc.live` entry that matches a tombstone revives it with its view state intact. That covers undo of a delete or of a clear. The revived view is then set to the **host's current visibility**: `set_visible(true)` only if the host is visible, so its next render rebuilds demand. A hidden host issues no raster request until it is shown again. `host_document` records each reported `(element_id, kind, payload)` as *reported*, but it never creates a view.
  - **First mount**: `render_element(ctx, kind, payload)` reuses a live entry when `(ctx.host, ctx.document_rev, ctx.element_id, kind, payload)` match. Otherwise it **creates** the view when either of these holds:
    - the anchor is currently reported for that host and rev with the same id, kind and payload. This is the normal path: the construction notification happens before the first paint;
    - the host has not reported that id yet.
    A new view starts with the host's current visibility. A render whose `document_rev` is older than the stored rev returns an empty element of the measured height and creates nothing.
  - Tombstones are bounded to the 16 most recent and kept only for the current `document_rev`. An entry evicted from the bound is retired, and a later restore re-creates the view with fresh scroll and tool state.
  - **Host release**: `release_host` retires all of that host's entries.
  - **Host visibility**: `PdfEmbedRenderer::set_host_visible(host, visible, cx)` stores the host's visibility (default visible) and forwards `set_visible` (§10) to every live embed of that host. Tombstoned embeds are already invisible and stay so. A strip host calls it when a document pane becomes Offscreen or visible again (design-carousel-strip §6.2). Embeds created while their host is hidden start out invisible.
  - **Retiring** an entry drops its view. That releases its cache consumer (§10), so source cleanup happens only after the last consumer is gone.
  - Two simultaneous embeds of the same PDF (different element ids) get independent views and consumers but share the window cache.
- **Required tests** (headless, via the pure `HostEmbeds` bookkeeping helper):
  - (a) a same-id replacement (`a.pdf`, then `set_source` or `load_json` with id 1 = `b.pdf`) creates a new state bound to `b.pdf` and retires the old one;
  - (b) delete then undo in the same document revives the original state;
  - (c) undo of an insert followed by a different insert that reuses the id yields a new state;
  - (d) two simultaneous embeds of one PDF have distinct states and two consumers;
  - (e) host release retires everything;
  - (f) the tombstone bound is 16;
  - (g) deleting the **last** PDF anchor (`live = []`, same rev) moves its entry to tombstones without any render call, and undo revives it;
  - (h) `set_source(DocumentSource::Text{..})` on a host that held one PDF embed (new rev, `live = []`) retires the entry and releases its consumer without any render call;
  - (i) `clear` then undo on a `RichEditorPart` with two embeds revives both original states (same rev);
  - (j) a registry with a renderer for `"pdf-page"`/`"pdf-book"` and an unrelated renderer for `"chart"` sends `render_element` only to the renderer registered for the element's kind, and sends one `host_document` per distinct renderer;
  - (k) **construction → notify → first render**: a host built with one valid PDF anchor sends `host_document` with that anchor first. The first `render_element` with a matching rev, id, kind and payload creates exactly one view and registers one consumer. A second render reuses it;
  - (l) **delete/undo demand**: deleting a rendered anchor tombstones it, empties its demand (`set_demand(consumer, [])`) and keeps its state and consumer. Undo while the host is visible revives the same state and rebuilds demand on the next render. Undo while the host is hidden (`set_host_visible(false)`) revives the state with empty demand and issues no raster request until `set_host_visible(true)` and a render. A second consumer's demand for a shared key is never affected.
- `PdfSourceResolver` (in `emaki-pdf-gpui`): `fn resolve(&self, src: &str) -> Option<Arc<dyn PageSource>>`. It is synchronous, and the host owns file I/O.
- `PdfPageEmbed` renders one page (the Page LOD sized to the element width, with the crop applied by drawing the cropped normalized window) and its highlights. `PdfBookEmbed` wraps a `PageCatalogView` or `PageReaderView` restricted to the resolved range, inside a fixed-height viewport (the element's metric height). **Nested scrolling**: the inner view consumes a wheel event only when it can still scroll in that direction. Otherwise the event propagates to the document.
- **Single gesture owner**: this follows from how the kit is built. `LassoOverlay` replaces the part while outer lasso mode is on, so it receives every pointer event and the embed is just an atomic `MediaElement` target. When outer lasso mode is off, a gesture inside an embed whose tool is `TextDrag`/`Lasso` is handled by that embed (`cx.stop_propagation()`), and the embed emits `SelectionExtracted` with `embed_id = element_id` and full-page rects.

## 13. Fixtures (all generated or authored in-repo; no copyrighted content)

- **PDF**: `crates/emaki-pdf-hayro/src/sample.rs` is a dependency-free minimal PDF writer (objects, xref, uncompressed content streams). It is `pub` because the demo uses it too, and tests use it to build the fixtures at test time:
  (a) an English page in standard-14 Helvetica, two columns, with `/Rotate 90` and a `/CropBox`. Column 1 contains a sentence that soft-wraps: line 1 runs from the column's left edge (10% of page width) to its right edge (about 45%). Line 2 starts back at 10%, one line lower, and holds the terminator. That return is an x-jump larger than 25% of the page width. Required assertions:
     - a lasso on a line-2 word expands to the full two-line sentence (and a lasso on a line-1 word expands to the same sentence);
     - none of the resulting `expanded` ranges or `sentence_rects` come from column 2;
     - column 2 forms its own block(s).
     An unrotated variant of the same layout is also generated, so segmentation is tested with and without rotation;
  (b) a Japanese page using a Type0/CIDFontType0 font that references the **non-embedded** `Adobe-Japan1` ordering, with `/W` widths and a ToUnicode CMap, plus a second text run that deliberately has no ToUnicode (so it must degrade);
  (c) one RGB image XObject placed directly and twice more through a transformed Form XObject, under a clip.
  No font program is embedded, so no font licence is involved. The Japanese acceptance covers **extraction** (glyph boxes + Unicode). Raster of non-embedded CJK glyphs may use a fallback and is not asserted.
- **Images**: PNG/JPEG/WebP pages are encoded at test time with `image` into `std::env::temp_dir()` subfolders.
- **OCR**: `crates/emaki-page-images/tests/fixtures/{two_column.ocr.json, repeated_words.ocr.json}` are small hand-authored JSON files.
- The demo builds its PDF at runtime with `emaki_pdf_hayro::sample::demo_pdf()` (a multi-page English/Japanese/image document from the same writer), so no PDF binary is committed.

## 14. Lean & Oracle

- `PageView.lean` needs **no change** for this scope: `NormRect.toPx`, `expandToSentence` and `supportsTextSelection` already exist with proofs.
- Add an oracle subcommand `pageview` to `proofs/Main.lean`, following the `runLines` convention. Input line: `x0 y0 x1 y1 w h`. Output: `px0 py0 px1 py1`. The Rust test is `crates/emaki-page-core/tests/lean_oracle.rs`, which copies the zero-dependency `compare` helper (seeded xorshift, ≥ 200 generated cases plus boundary fixtures: w/h ∈ {1, 120, 4000}, rects touching 0 and 10000, and zero-width rects). It skips or fails the same way as the existing families (`EMAKI_REQUIRE_ORACLE=1` turns an absent binary into a failure).
- `expand_to_sentence` is already oracle-compared by the existing `lasso` family, so it is not duplicated.

## 15. Proved vs Tested Matrix

| Behaviour | Status |
| --- | --- |
| `NormRect` projection in bounds and positive area preserved | **Proved** (`toPx_in_bounds`, `toPx_pos_area`) + **oracle** `pageview` |
| Sentence expansion contains the raw hit | **Proved** (`expandToSentence_contains`, `expandBlockHit_sound`) + oracle `lasso` (existing) |
| Degenerate polygon → empty | **Proved** (`filterHits_degenerate_empty`) + Rust test |
| Text selection availability by source kind | **Proved** (`supportsTextSelection` theorems) + Rust test |
| Block-scoped merge, OCR word mapping, sidecar round-trip (exhaustive 0..=10000), OCR text search, Markdown embed adapter, embed spec validation, embed state identity/lifetime | Tested-only |
| hayro extraction/segmentation, raster sizes, cancellation | Tested-only |
| Cache bounded residency, two-consumer close, closed-window discard, Offscreen withdrawal, demanded-thumbnail entry/byte caps with deferral, `drop_image` exactly once with reason | Tested-only (headless recorder) |
| Embed lifecycle (`host_document` reconciliation with empty lists, clear/undo, kind-only render dispatch), Markdown fence rule | Tested-only |
| Spike S5 residency series and S6 120px Browse/Select | Headless tests + native observation recorded as observed / not observed |
| Catalog/reader/embed rendering, nested scroll, gesture ownership | `mise run build` + manual demo observation (no display in CI) |

## 16. Verification (maps to the overview's V1–V4)

- Inner loop: `mise run check-pkg emaki-page-core` / `emaki-page-images` / `emaki-pdf-hayro` / `emaki-pdf-gpui`, and `mise run check-gpui`.
- Gate (every wave): `mise run verify`. Final: `mise run verify && mise run formal:verify && mise run build`, plus `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose`. The oracle log must contain `lean_oracle: COMPARED family=pageview … mismatches=0` and no `SKIPPED` line.
- The plan's V2 "< 0.5s" and V3 bare-cargo commands are replaced by these mise tasks (AGENTS.md forbids bare cargo).
