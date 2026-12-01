# pdfstrip-08 progress

Implemented shared parsed PDF, FNV identity, oriented metadata, per-page cached extraction, white aspect-preserving capped raster rendering and job-boundary cancellation. The extraction device collects transformed glyph metrics and clipped image placements, segments words, lines and blocks, and validates text ranges. The S1 fallback uses approximate em metrics; unmapped glyphs are skipped.

Tests cover thumbnail, HiDPI, 8192 cap, pre-cancellation, invalid page, four-thread rendering, both orientations of wrapped-sentence lasso selection, distinct columns, mapped Japanese with the fixture’s unmapped CID run, and three image placements. The fixture’s unmapped CID does not establish behavior of all Adobe-Japan1 CIDs.

`mise run check-pkg emaki-pdf-hayro` exited 0; `mise x -- cargo nextest run -p emaki-pdf-hayro` passed 7/7 with 0 skipped. Scoped clippy exited 0. `mise run verify` passed 202/202 on the moving shared tree; serial integration must rerun it. Accepted predecessor and spike hash checks exited 0. Logs are in `tmp/pdfstrip-20261130/pdfstrip-08-pdf-hayro/`. Independent review remains pending.
