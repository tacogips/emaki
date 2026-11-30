# pdfstrip-13-reader-view (TASK-PDF-008)

- **planId**: `pdfstrip-13-reader-view` · **planPath**: `impl-plans/active/pdfstrip-13-reader-view.md` · **Wave** 4 · **dependsOn**: `pdfstrip-09-pdf-cache-overlay`
- **Design**: design-pdf-viewer.md §11 (`PageReaderView`), §10 (consumer lifecycle, `set_visible`, Deferred placeholders), §8.3 (selection).

## Intent & Context
Build a virtualized continuous or single-page reader with progressive LOD (a thumbnail first, then a crisp Page tile), zoom, and TextDrag/Lasso tools with a live sentence-expansion preview.

## Non-goals
- No catalog and no embeds.
- No cache changes (record any need under Needs reconciliation).
- No search UI.

## File-level changes and contract
- `crates/emaki-pdf-gpui/src/reader_view.rs`:
  - `pub struct PageReaderView` with:
    - `new(source, cache, window, cx)`: consumer plus a detached `on_release`
    - `set_layout(ReaderLayout::{Continuous, Single})`, `set_zoom(pct)` (clamped to 25..=400), `go_to_page(u32)`, `set_tool(ReaderTool::{Browse, TextDrag, Lasso})`, `set_highlights(Vec<PageHighlight>)`, `set_range(Range<u32>)`, `set_visible(bool, cx)`
    - `can_scroll(dir: ScrollDir) -> bool` (used by book embeds for nested scrolling)
  - `pub enum PageReaderEvent { SelectionExtracted(SelectionExtracted), PageChanged(u32) }`
  - Continuous layout: an `emaki_core::Heightmap` with one block per page (height = page height at zoom + gap), using it for the visible-range computation and scroll anchoring. Single layout: PageUp/PageDown change the page.
  - Rendering per visible page:
    - if a Page-LOD entry at the current device width is Ready, draw it;
    - otherwise draw the Thumbnail entry scaled up if it is Ready;
    - otherwise draw a placeholder;
    - then highlights;
    - then the live selection preview (`sentence_rects` from `select_lasso`, recomputed at most once per frame during a drag);
    - then the lasso stroke.
  - Demand both the Thumbnail and Page keys for visible pages; Page LOD has a long side ≤ 4096.
  - Call `cache.flush(window)` at the end of render.
  - TextDrag turns the drag rectangle into a 4-point polygon and uses the same `select_lasso` path.
  - Pure helpers in the same file, with tests: `visible_pages(heightmap, scroll_y, viewport_h) -> Range<u32>`, `page_lod_width(display_w, scale) -> u32` (capped), `drag_rect_polygon(a, b) -> [NormPt; 4]`.

## Patterns to imitate
- `crates/emaki-core/src/heightmap.rs` API (`Heightmap`, `BlockEntry`).
- `crates/emaki-gpui/src/kit/document_view.rs` (scroll anchor handling).

## Pitfalls
- Scroll anchoring must keep the top-visible page stable across a zoom change.
- Swapping the thumbnail for the Page tile must not flicker: keep drawing the thumbnail until the Page tile is Ready.
- `set_visible(false)` empties demand without dropping state.
- The preview runs at most once per frame.
- Emitted rects stay **full-page normalized**.

## Tests (pure)
- `visible_pages` at the start, middle and end, and after a zoom change.
- `page_lod_width(3000, 2.0)` → capped at 4096.
- `drag_rect_polygon` with reversed corners → a normalized, ordered quad.
- `set_zoom(10)` → 25.

## Acceptance Criteria
1. `mise run check-pkg emaki-pdf-gpui` exits 0.
2. `mise x -- cargo nextest run -p emaki-pdf-gpui reader` passes.
3. `reader_view.rs` is under 1000 lines.

## Verification
These are the commands above. Record the exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-13-reader-view.md`

## Implementation status
Reader implementation and scoped checks completed; workspace verification passed on the shared tree. Formal review and serial reconciliation remain pending. See the progress log.

PS13-F1 focus repair implemented and verified; independent re-review is pending.
