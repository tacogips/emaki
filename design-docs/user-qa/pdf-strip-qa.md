# User QA: PDF Viewer & Carousel Strip (Revision 2, 2026-11-30)

These questions are non-blocking. Each has a default that the design uses
(`design-docs/specs/design-pdf-viewer.md` §7–§16, `design-carousel-strip.md` §4–§10).
Answer any of them to override the default in a later run.

1. **Should `emaki-gpui` link hayro?**
   Default: yes. `emaki-gpui` depends on `emaki-pdf-hayro` and `emaki-page-images` directly, because the demo
   binary lives in the same package.
   Alternative: move the demo into a separate `emaki-demo` crate, so that kit consumers do not compile hayro.
2. **Out-of-range or invalid PDF embed selectors.**
   Default: reject them and show a fallback card.
   Alternative: normalize them the way Lean `clampPdfPageSpec` does (silently clamp to page 1 or a valid range).
3. **Strip width presets and the Overview default zoom.**
   Defaults: presets `[1/3, 1/2, 2/3, 1]`, Overview zoom 45%, and `SnapToColumn` after a swipe.
4. **Markdown documents that contain PDF embeds.**
   Default: `markdown_document` turns such a document into a Rich document, and that document loses Markdown
   syntax highlighting.
   Alternative: carry Markdown highlighting into Rich sources, which would be extra kit work outside the current scope.
5. **Japanese PDF raster fidelity.**
   Default: assert only the extraction of a non-embedded CJK font fixture; do not check its rendered pixels.
   Alternative: commit a freely licensed subset CJK font, for example a Noto subset under the SIL OFL, so that the
   rendered pixels can be asserted too.
