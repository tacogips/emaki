# pdfstrip-15-demo-integration

- **planId**: `pdfstrip-15-demo-integration` · **planPath**: `impl-plans/active/pdfstrip-15-demo-integration.md` · **Wave** 6 · **dependsOn**: `pdfstrip-07-page-images`, `pdfstrip-08-pdf-hayro`, `pdfstrip-11-strip-view`, `pdfstrip-14-pdf-embeds`
- **Design**: design-carousel-strip.md §7 (demo composition and native observations), §8 (cross-pane routing), §6.2 (`on_visibility` → `set_visible` / `set_host_visible`); design-pdf-viewer.md §12.0 (demo embeds), §16 (final gates).

## Intent & Context
Compose the public kit parts and PDF views on one `CarouselStripView` in the demo. Add the final public re-exports. Run the full gate set, and update the two overview plans truthfully.

## Non-goals
- No new library features.
- No changes to the internals of other plans' modules. If you find a bug there, record it under Needs reconciliation and in the overview as open.
- No WASM work.

## File-level changes
- `crates/emaki-gpui/src/app.rs`: replace the `Mode` tab layout with a `CarouselStripView` main surface, keeping the existing parts. The panes are:
  - `CodeEditorPart`
  - `DocumentViewPart`, built from `markdown_document(DEMO_MD)`. `DEMO_MD` contains `![[demo.pdf#page=1&crop=0.1,0.1,0.9,0.5]]`, `![[demo.pdf#pages=2-3&view=catalog]]`, `![[demo.pdf#page=1&crop=-0.2,0.1,0.5,0.8]]`, `![[demo.pdf#page=99]]`, plus a fenced example of the directive, which must stay literal.
  - `RichEditorPart`, with one valid and one invalid `insert_custom("pdf-page", …)`
  - `PageReaderView` and `PageCatalogView`, stacked in one column (consume)
  - `DrawCanvasPart`
  The PDF comes from `emaki_pdf_hayro::sample::demo_pdf()`, served by a demo `PdfSourceResolver` for `"demo.pdf"`. Create one `PageBitmapCache` per window with `window.window_handle()`. Wiring:
  - `on_visibility` for the PDF panes calls `set_visible(tier != Offscreen)`. For the document and rich panes it calls `PdfEmbedRenderer::set_host_visible(host_id, …)`.
  - `PageActivated` in the catalog → `dispatch(OpenAdjacent { reader pane })` + `reader.go_to_page`.
  - `PageReaderEvent::SelectionExtracted` → `rich.insert_text("> " + expanded_text + "\n")` + `dispatch(OpenAdjacent { rich pane })`.
  - `bind_default_keys(cx)`.
  - The existing lasso toggle keeps working inside its panes.
  Keep `app.rs` under 1000 lines. Split it into `crates/emaki-gpui/src/app_panes.rs` if needed (it is in writePaths, and `main.rs` declares it).
- `crates/emaki-gpui/src/main.rs`: only the needed module or init changes (keymap binding at startup).
- `crates/emaki-gpui/src/kit/mod.rs`: add re-exports: `CarouselStripView`, `CarouselStripEvent`, `StripConfig`, `StripPaneEntry`, `PaneKind`, `SnapMode`, `VisibilityTier`, `bind_default_keys`, `markdown_document`, `PdfEmbedRenderer`, `CustomElementCtx`, `HostDocument`.
- `crates/emaki-pdf-gpui/src/lib.rs`: re-export `PageBitmapCache`, `CacheConfig`, `AtlasEvictor`, `EvictReason`, `PageCatalogView`, `PageCatalogEvent`, `PageReaderView`, `PageReaderEvent`, `PdfPageEmbed`, `PdfBookEmbed`, `PdfSourceResolver`.
- `impl-plans/active/pdf-viewer-00-overview.md` and `impl-plans/active/carousel-strip-00-overview.md`: tick only the criteria that have evidence. Mark V-STRIP-2's wasm32 check and all WASM items as **deferred**. List every manual observation from strip §7 as `observed` or `not observed`. Link the progress logs.

## Pitfalls
- The demo must not panic when it has no video or PDF file: everything is generated in memory.
- Do not create one cache per view.
- `on_visibility` closures capture weak handles: use `WeakEntity`, never strong cycles.
- Never claim an observation that was not performed.

## Acceptance Criteria (final gates; this plan runs alone in wave 6)
1. `mise run verify` exits 0 (fmt-check, workspace clippy `-D warnings`, all nextest tests).
2. `mise run formal:verify` exits 0.
3. `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` exits 0. The log contains `lean_oracle: COMPARED family=strip … mismatches=0` and `lean_oracle: COMPARED family=pageview … mismatches=0`, and no `SKIPPED` line.
4. `mise run build` exits 0 (the demo links on macOS).
5. Both overview files are updated truthfully, with the WASM items marked deferred.
6. The manual observation list (strip §7) is recorded in the progress log.

## Verification
These are the commands above. Save each full log under `impl-plans/progress/pdfstrip-15-logs/` (`verify.log`, `formal.log`, `oracle.log`, `build.log`), and record the exit codes plus the COMPARED lines in the progress log.

## Progress log
`impl-plans/progress/pdfstrip-15-demo-integration.md`

## Implementation progress (2026-11-30)

Demo integration, exports and final-source gates are recorded in [the progress log](../progress/pdfstrip-15-demo-integration.md). Manual checks are recorded as not observed. Formal review remains pending.
