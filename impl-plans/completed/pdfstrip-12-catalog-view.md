# pdfstrip-12-catalog-view (TASK-PDF-007)

- **planId**: `pdfstrip-12-catalog-view` · **planPath**: `impl-plans/active/pdfstrip-12-catalog-view.md` · **Wave** 4 · **dependsOn**: `pdfstrip-09-pdf-cache-overlay`
- **Design**: design-pdf-viewer.md §3.4, §11 (`PageCatalogView`), §10 (consumer lifecycle, `set_visible`, Deferred placeholders). Read the S6 entry in the Spike Record (`impl-plans/progress/pdfstrip-05-hayro-spike.md`).

## Intent & Context
Build a virtualized photo-catalog card grid over any `Arc<dyn PageSource>`. It shows saved-note highlights at every card size and supports Browse activation and Select/lasso extraction.

## Non-goals
- No reader view and no embeds.
- No cache changes. If you need a change in `cache.rs`, record it under Needs reconciliation.
- No `lib.rs` re-exports.

## File-level changes and contract
- `crates/emaki-pdf-gpui/src/catalog_grid.rs`: you take over plan 05's pure helpers. Keep them, and add:
  - `visible_rows(scroll_y, viewport_h, m, page_count) -> Range<usize>` (one row of overscan)
  - `to_norm(frac: (f32, f32)) -> NormPt`, via `NormPt::from_local` semantics
- `crates/emaki-pdf-gpui/src/catalog_view.rs`:
  - `pub struct PageCatalogView` with:
    - `new(source: Arc<dyn PageSource>, cache: Entity<PageBitmapCache>, window, cx)`: registers a consumer, plus a detached `on_release` → `release_consumer`
    - `set_card_size(px)` (clamped to 120..=360), `set_highlights(Vec<PageHighlight>)`, `set_range(Range<u32>)` (used for book embeds), `set_mode(CatalogMode)`
    - `set_visible(bool, cx)`: forwards to the cache, and rebuilds demand on the next render
  - `pub enum PageCatalogEvent { PageActivated(u32), SelectionExtracted(SelectionExtracted) }`
  - Render:
    - use gpui `uniform_list` over rows;
    - request Thumbnail LOD keys for the visible rows (`width_px` = card × scale factor, long side ≤ 720);
    - paint the bitmap when it is `Ready` (and `mark_painted`);
    - paint a neutral placeholder card with the page number when it is `Deferred`, `Pending` or `Missing`;
    - always paint highlights with `overlay::paint_highlights`;
    - call `cache.flush(window)` at the end of render.
  - Input:
    - Browse: click or Enter → `PageActivated`; arrow keys move the focus.
    - Select: a drag records a lasso on the starting card (`GestureMachine`), and on release runs `select_lasso(source.text_layer(page), &source.image_regions(page), &points, ctx)` → emit the result. Esc cancels.
    - Live lasso stroke via `overlay::paint_lasso`.

## Patterns to imitate
- `crates/emaki-gpui/src/kit/document_view.rs` (`Render`, focus and event emitter shape).
- `uniform_list` usage in gpui-pre examples (reference only).

## Pitfalls
- A Select drag must never emit `PageActivated`.
- Lasso points are normalized relative to the **starting** card, even when the pointer leaves it.
- Do not call cache maintenance from `on_release` with a Window.
- Placeholder cards still show highlights.
- Mixed aspect ratios are letterboxed inside fixed cells.

## Tests (pure)
- `visible_rows` at the top, in the middle and at the end, with overscan.
- `to_norm(0, 0)` → (0, 0); `to_norm(1, 1)` → (10000, 10000).
- `GestureMachine` regression (plan 05's tests still pass).
- `set_card_size(50)` clamps to 120 (pure clamp helper).

## Acceptance Criteria
1. `mise run check-pkg emaki-pdf-gpui` exits 0.
2. `mise x -- cargo nextest run -p emaki-pdf-gpui catalog` passes.
3. Every file is under 1000 lines.

## Verification
These are the commands above. Record the exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-12-catalog-view.md`

Implementation completed for review: catalog view and pure grid helpers are in place; scoped checks and workspace verification passed. Formal review and serial integration reconciliation remain pending.
