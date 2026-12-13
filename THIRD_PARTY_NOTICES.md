# Third-party notices

The emaki grammars are original work distributed under emaki's MIT license. No third-party grammar text is included.

## References consulted, not copied

- Sublime Text default packages (the syntect defaults), under a permissive custom default license with file-specific exceptions: https://github.com/sublimehq/Packages/blob/master/LICENSE
- chilla's project-authored Swift and Nix grammars, MIT licensed: https://github.com/tacogips/chilla

## Comparison spike only, not distributed

The external tree-sitter comparison uses the following packages; none is shipped with emaki:

- `web-tree-sitter` 0.25.10 — MIT
- `tree-sitter-wasms` 0.1.13 — Unlicense; its prebuilt grammar binaries derive from their respective grammars.
- `tree-sitter-typescript` 0.20.5, `tree-sitter-python` 0.21.0, `tree-sitter-rust` 0.20.4, `tree-sitter-html` 0.20.0, `tree-sitter-javascript` 0.20.3, and `tree-sitter-css` 0.20.0 — MIT each
- `vite` 8.3.1 — MIT

## GPUI kit references

The following Apache-2.0 sources were studied, not copied; no snippets were adapted:

- Text and input: gpui-pre `examples/input.rs`, gpui-base `src/input/editor/display_map`.
- Code editor and document view: gpui-pre `examples/input.rs`, gpui-base `src/input/editor` and `display_map`.
- Rich editor: gpui-component `src/text`.
- Canvas and lasso: gpui-pre `examples/painting.rs`.
- Media: gpui-pre `examples/image.rs`.
- Widgets: gpui-component `src/button`.
- Stream composer: gpui-pre entity and event APIs in `src/`.

Zed `crates/editor/src/element.rs`, gutter and cursor were studied as design references only; no Zed code was adapted.

## Runtime dependencies (PDF viewer)

- `hayro` 0.9.0 and `hayro-interpret` 0.9.0 — Apache-2.0 OR MIT
- `image` 0.25.10 (png/jpeg/webp) — MIT OR Apache-2.0
- `serde` 1.0.229 and `serde_json` 1.0.154 — MIT OR Apache-2.0

Test and demo PDFs are generated at runtime by `emaki_pdf_hayro::sample`; no font programs or third-party PDFs are bundled.

## Diagram shapes

`serde` 1.0.229 and `serde_json` 1.0.154 (MIT OR Apache-2.0) are also used by `emaki-diagram-core`. Emaki bundles only original MIT-licensed shape definitions; no ECMA-376 `presetShapeDefinitions.xml` files or derived ECMA preset data are bundled.

## Typography, justification, and state-machine primitives

The following MIT-licensed algorithms and designs from Anomaly's Rune (`https://github.com/anomalyco/rune`, MIT, Copyright Anomaly) were adapted for `emaki-core` and `emaki-gpui`:

- `emaki-core::justify` — adapted from `rune-justify` (Knuth-Plass total-fit paragraph solver) and `rune-text/src/layout/pretty.rs` (orphan-avoiding pretty line breaking).
- `emaki-core::typography` — zero-allocation single-line whitespace collapsing (`collapse_whitespace`), UAX #9 first-strong direction detection, CSS font-family list parsing, and typographic style tokens informed by `rune-text` and `rune-core::tok`.
- `emaki-core::machine` — `Attempt`, `Seq`, and `Effects` adapted from `rune-core::machine`.
- `emaki-gpui::fonts` and `emaki-gpui::kit::text_cache` — case-insensitive font fallback resolution and split shape-key / layout-key text caching informed by `rune-text`.

## Markup preview dependencies

- `jotdown` 0.10.0 — MIT
- `mitex` 0.2.4 — Apache-2.0
- `typst`, `typst-layout`, `typst-render` and `typst-assets` 0.15.1 — Apache-2.0

Distributors of binaries using `emaki-markup` should include the [typst-assets 0.15.1 NOTICE](https://docs.rs/crate/typst-assets/0.15.1/source/NOTICE) with its bundled font licenses for Libertinus Serif, New Computer Modern and DejaVu Sans Mono.
