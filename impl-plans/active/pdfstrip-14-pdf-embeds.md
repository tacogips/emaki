# pdfstrip-14-pdf-embeds (TASK-PDF-009)

- **planId**: `pdfstrip-14-pdf-embeds` · **planPath**: `impl-plans/active/pdfstrip-14-pdf-embeds.md` · **Wave** 5 · **dependsOn**: `pdfstrip-06-kit-hooks`, `pdfstrip-12-catalog-view`, `pdfstrip-13-reader-view`
- **Design**: design-pdf-viewer.md §6, §12.1 (validation + fallback), §12.2 (renderer, state identity, first mount, tombstone demand withdrawal, host visibility, single gesture owner, nested scrolling).

## Intent & Context
Render PDF page and book embeds inside `DocumentViewPart` and `RichEditorPart` through the plan 06 hooks. Every embed shares the window cache and validates its payload, and each has its own state per `(host, document_rev, element_id, kind, payload)`.

## Non-goals
- No changes to plan 06's hook contracts or to `HostEmbeds` (record any need under Needs reconciliation).
- No Markdown parsing (plan 06's `markdown_document`).
- No demo wiring.

## File-level changes and contract
- `crates/emaki-pdf-gpui/src/embed.rs`:
  - `pub trait PdfSourceResolver { fn resolve(&self, src: &str) -> Option<Arc<dyn PageSource>>; }`
  - `pub enum EmbedOutcome { Page { source, page: u32, crop: Option<NormRect> }, Book { source, range: Range<u32>, view: EmbedView }, Fallback(String) }`
  - `pub fn resolve_embed(kind, payload, resolver: &dyn PdfSourceResolver) -> EmbedOutcome` (pure):
    - `PdfEmbedSpec::parse` fails → `Fallback("Invalid PDF embed: <reason>")`
    - the resolver returns None → `Fallback("PDF not found: <src>")`
    - `resolve(page_count)` fails → `Fallback("Invalid PDF embed: page out of range")`
  - `pub struct PdfPageEmbed`, `new(source, page, crop, cache, embed_id, window, cx)`:
    - draws the Page LOD at the element width, with the crop applied as a normalized window;
    - draws highlights;
    - its TextDrag/Lasso tool emits `SelectionExtracted` with `embed_id = Some(element_id)` and **full-page** rects;
    - when the tool is active it calls `cx.stop_propagation()` on mouse-down;
    - provides `set_visible`.
  - `pub struct PdfBookEmbed`, `new(source, range, view, cache, embed_id, window, cx)`:
    - wraps a `PageCatalogView` or `PageReaderView` (`set_range`) in a fixed-height viewport;
    - nested scroll: consume a wheel event only if the inner view `can_scroll` in that direction, otherwise let it propagate;
    - provides `set_visible`, which forwards to the inner view.
  - `pub struct FallbackCard`: a simple element with the message, at the element height.
- `crates/emaki-gpui/src/kit/pdf_embed/renderer.rs`:
  - `pub struct PdfEmbedRenderer`, `new(resolver: Rc<dyn PdfSourceResolver>, cache: Entity<PageBitmapCache>, highlights: Rc<dyn Fn(u64) -> Vec<PageHighlight>>)`, holding `RefCell<HashMap<EntityId, HostEmbeds<EmbedSlot>>>`.
  - `enum EmbedSlot { Page(Entity<PdfPageEmbed>), Book(Entity<PdfBookEmbed>), Fallback(SharedString) }`. Do not name it `EmbedView`, which would collide with `emaki_page_core::embed_spec::EmbedView`.
  - `impl CustomElementRenderer`:
    - `render_element`: use `HostEmbeds::lookup`. `Live` → return the view. `MayCreate` → call `resolve_embed`, create the page/book entity (or a fallback view), `insert`, and apply the host's visibility. `Stale` → return an empty element of the measured height.
    - `host_document`: apply the effects. `Retire` → drop the state (its `on_release` releases the cache consumer). `Hide` → `set_visible(false)`. `Show` → `set_visible(true)`.
    - `release_host`: release everything for that host.
    - Legacy `render` → render a fallback that says it needs a host context.
  - `pub fn set_host_visible(&self, host: EntityId, visible: bool, cx: &mut App)`
  - `pub fn register(self: Rc<Self>, registry: &CustomElementRegistry)`: registers both kinds.
  - Visibility forwarding matches on `EmbedSlot` and calls the typed `set_visible`. `Fallback` ignores it.

## Pitfalls
- Never clamp an invalid spec. Invalid specs always produce a fallback card.
- Two embeds of the same PDF use two consumers but the same cache.
- Delete followed by undo must revive the same entity. Do not create a new one when the lookup says `Live` after a `Show`.
- Rects emitted from cropped embeds are full-page normalized.
- Do not add the outer-lasso handling: `LassoOverlay` already replaces the part while it is active.

## Tests (pure)
- `resolve_embed`:
  - valid page → `Page`; bare `x.pdf` → `Book` with `0..count` and `Reader`;
  - `#page=99` with 4 pages → `Fallback` out of range;
  - crop `-0.2,0.1,0.5,0.8` → `Fallback` invalid;
  - unknown src → `Fallback` "PDF not found: …";
  - `x.pdf#pages=` → `Fallback`.
- Effect application: with a fake `S` that counts `set_visible` calls, drive `HostEmbeds` effects through the renderer's pure `apply_effects` helper → Hide/Show call counts match the design (test (l) behaviour), and Retire drops the state.

## Acceptance Criteria
1. `mise run check-pkg emaki-pdf-gpui` and `mise run check-gpui` exit 0.
2. `mise x -- cargo nextest run -p emaki-pdf-gpui embed` and `mise x -- cargo nextest run -p emaki-gpui pdf_embed` pass.
3. Every file is under 1000 lines.

## Verification
These are the commands above. Record the exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-14-pdf-embeds.md`

## Implementation status
Partial implementation; blocked on catalog nested scrolling. `PageCatalogView` does not expose directional scroll state, and `catalog_view.rs` is outside this plan's write paths. Reconcile ownership and implement the directional propagation contract before completion and review.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 1)
- **Blocker:** wave-007, `implementation-dependency`.
  - `PageCatalogView` keeps its `UniformListScrollHandle` private and has no directional scroll query.
  - In gpui-pre 0.3.14 the list's scroll listener (`div.rs` `paint_scroll_listener`) never calls `stop_propagation`, so a wheel event inside a catalog book embed also scrolls the host. That violates the design §12.2 nested-scroll rule.
  - `catalog_view.rs` was outside this plan's write paths.
- **Decision (ownership):** add `crates/emaki-pdf-gpui/src/catalog_view.rs` to this plan's `writePaths`.
  - Plan 12 is an accepted predecessor of this plan, and plan 11 (concurrent) never touches the file, so there is a single writer.
  - `catalog_grid.rs`, `cache.rs`, `reader_view.rs` and `lib.rs` stay out of scope.
- **Additive contract for `catalog_view.rs`:** existing APIs and behaviour are unchanged.
  1. Add `pub fn can_scroll(&self, dir: ScrollDir) -> bool` on `PageCatalogView`.
     - Reuse `crate::reader_view::ScrollDir`; do not add a new enum.
     - Read `base_handle.offset().y` and `base_handle.max_offset().y` from the scroll handle state. gpui offsets are ≤ 0 while scrolled.
     - `Up` is `offset_y < 0`. `Down` is `-offset_y < max_offset_y`.
     - If `max_offset_y <= 0`, both directions return false.
  2. Add a private pure helper `wheel_consumes(offset_y: f32, max_offset_y: f32, delta_y: f32) -> bool` and use it from `can_scroll`.
     - `delta_y > 0` means Up and `delta_y < 0` means Down.
     - `delta_y == 0` returns false.
  3. Wheel propagation:
     - Decide from the **pre-event** offset, captured in the Capture phase. A `canvas` paint closure registers `window.on_mouse_event` for `ScrollWheelEvent`. When `phase == DispatchPhase::Capture` and the catalog hitbox is hovered, it stores the decision in an `Rc<Cell<bool>>`.
     - The root div's `.on_scroll_wheel` (Bubble) calls `cx.stop_propagation()` only when that cell is true.
     - Change nothing else in scrolling, demand, flush, `set_visible`, lasso or activation.
  4. In `embed.rs`, add `PdfBookEmbed::can_scroll(&self, dir: ScrollDir, cx: &App) -> bool`, delegating to the inner reader or catalog.
     - Add no extra wheel listener. Both inner views now consume the event exactly when they can scroll; otherwise it bubbles to the host.
- **Pitfalls:**
  - Never stop propagation unconditionally, because that traps the host scroll at the edges.
  - Never decide from the post-scroll offset, because a stale "can scroll" swallows host scrolling at an edge.
  - Keep the change additive. Diff it against the accepted plan 12 hash `a623792b…` (from plan 12's `final-hashes.txt`) and record the pre and post hashes under `tmp/pdfstrip-20261130/pdfstrip-14-pdf-embeds/`.
- **Added tests:** add `#[cfg(test)] mod catalog_scroll_tests` in `catalog_view.rs`, so the `catalog` filter selects it.
  - `wheel_consumes(0, 500, +40)` → false
  - `wheel_consumes(0, 500, -40)` → true
  - `wheel_consumes(-500, 500, -40)` → false
  - `wheel_consumes(-200, 500, +40)` → true
  - `wheel_consumes(-100, 0, -40)` → false
  - `wheel_consumes(-200, 500, 0)` → false
- **Added acceptance and verification:**
  - `mise x -- cargo nextest run -p emaki-pdf-gpui catalog` passes, covering the new tests plus the existing plan 05/12 catalog tests.
  - `mise x -- cargo nextest run -p emaki-pdf-gpui --test spike_residency` passes.
  - `catalog_view.rs` stays under 1000 lines.
- **Native observation:** native nested-scroll behaviour is recorded as observed or not observed by plan 15. It is not a CI gate.
- **Build output:** cargo/mise output goes to the gitignored `target/` or a `/tmp` target, never to the writePaths.
