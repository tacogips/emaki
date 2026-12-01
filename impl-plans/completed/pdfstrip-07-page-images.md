# pdfstrip-07-page-images (TASK-PDF-004)

- **planId**: `pdfstrip-07-page-images` · **planPath**: `impl-plans/active/pdfstrip-07-page-images.md` · **Wave** 3 · **dependsOn**: `pdfstrip-03-page-core`
- **Design**: design-pdf-viewer.md §5, §8.4 (sidecar v1, decimal round-trip, search, word mapping), §13 (image + OCR fixtures).

## Intent & Context
Provide the scanned-page source (PNG/JPEG/WebP) and the companion OCR sidecar v1, so that image pages gain text search, highlights and lasso + sentence selection through the shared `emaki-page-core` API.

## Non-goals
- No OCR execution and no file watching.
- No new dependencies (use `image`, `serde`, `serde_json` from the scaffold).
- No GPUI.

## File-level changes and contract
- `crates/emaki-page-images/src/lib.rs`: `pub mod deck; pub mod ocr;` plus re-exports.
- `src/ocr.rs`:
  - `pub struct OcrPageLayer { pub page_width: u32, pub page_height: u32, pub language: Option<String>, pub blocks: Vec<OcrBlock> }`, `OcrBlock { text, words: Vec<OcrWord> }`, `OcrWord { text, rect: NormRect, confidence: Option<f32> }`.
  - `parse_ocr_sidecar(&str) -> Result<OcrPageLayer, OcrError>`: use private serde DTOs with `f64` rects, then `NormRect::from_unit`. Reject a version other than 1, a missing `blocks`, bad rects and confidence outside 0..=1. Ignore unknown fields.
  - `serialize_ocr_sidecar(&OcrPageLayer) -> String`: write rect numbers as JSON numbers whose text is `to_unit_string(n)`.
    - Build the rect arrays by string formatting.
    - Strings (`text`, `language`) may still be escaped with `serde_json::to_string(&str)`.
    - Do not route coordinates through `f64` formatting.
  - `OcrPageLayer::to_text_layer() -> TextLayer`: block id = index. Words are mapped by forward cursor search; a word that is not found gets an empty range at the cursor. Call `validate()` at the end.
- `src/deck.rs`:
  - `pub struct ImagePageSource`, with `from_paths(Vec<PathBuf>) -> Result<Self, DeckError>` (reads dimensions with `image::image_dimensions`, without a full decode) and `attach_ocr(page: u32, OcrPageLayer)`.
  - `impl PageSource`:
    - kind `ScannedImage { has_ocr }`
    - `source_id` = a stable FNV-1a hash of the joined paths (hand-written; no new dependency)
    - `render`: decode, then `image::imageops::resize(.., FilterType::Triangle)` to the requested size, returning RGBA8, checking the cancel token before decode and before resize
    - `text_layer`: the cached `to_text_layer` result
    - `image_regions`: empty
- `tests/fixtures/two_column.ocr.json` and `tests/fixtures/repeated_words.ocr.json`: small hand-authored files in v1 format. Use a two-column layout, and in the second file a block that contains one word twice.
- `tests/deck_ocr.rs`: the integration tests below. Generate PNG/JPEG/WebP pages at test time with `image` into a fresh `std::env::temp_dir()` subfolder that is unique per test.

## Patterns to imitate
- `crates/emaki-core/src/rich/persist.rs` (DTO and error style).

## Pitfalls
- Never parse coordinates as f32.
- The round-trip test compares **models**, not JSON bytes.
- WebP *encoding* support in `image` 0.25 may be lossless-only. If WebP encoding is unavailable, generate the WebP fixture with the lossless encoder, or record in the log why only decode is tested. Do not add dependencies.
- Temporary files must not be written into the repository.

## Tests (`input → expected`)
- Round-trip:
  - every integer 0..=10000 as low and high edges: `parse(serialize(m)) == m`
  - `0.00074` → x0 7, serialized `0.0007`, reparsed 7; as x1 → 8 → `0.0008` → 8
  - version 2 → Err; rect `[-0.0001,0,1,1]` → Err; confidence 1.5 → Err; an unknown field → accepted
- Word mapping: `repeated_words` → the two occurrences map to distinct increasing ranges.
- Search: `find_text` on an `ImagePageSource` with `repeated_words` attached → 2 matches; the same page without OCR → [].
- Selection: `two_column` lasso on a column-1 word → the sentence comes from column 1 only (`select_lasso`).
- Deck: a 3-image deck (PNG, JPEG, WebP) → `page_count` 3, the metas have the image aspect, and `render(0, 120, 160)` → a 120×160 RGBA buffer. A pre-cancelled token → `Err(Cancelled)`. No OCR → `supports_text_selection() == false`, and a lasso yields `crop_rect` only.

## Acceptance Criteria
1. `mise run check-pkg emaki-page-images` exits 0.
2. `mise x -- cargo nextest run -p emaki-page-images` passes, including the exhaustive round-trip test.
3. No binary fixtures are committed (only the two `.ocr.json` files).

## Verification
These are the commands above. Record the exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-07-page-images.md`

Implementation-phase status: delivered; scoped checks pass. Independent review and serial workspace verification remain pending; see the progress log.
