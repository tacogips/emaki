# pdfstrip-12 catalog view progress

- W5-BLOCK-12: implemented the virtualized catalog, cache consumer lifecycle, visible thumbnail demand, fitted cards and highlights, Browse navigation and Select lasso. Native interaction remains not observed (S6).
- `mise run check-pkg emaki-pdf-gpui`: exit 0.
- `mise x -- cargo nextest run -p emaki-pdf-gpui catalog`: exit 0, 3 passed (10 filtered).
- `mise x -- cargo nextest run -p emaki-pdf-gpui --test spike_residency`: exit 0, 1 passed.
- `mise run verify`: exit 0, 203 passed; shared-tree result, serial integration gate remains pending.
- Source files are under 1000 lines. Detailed logs and hashes: `tmp/pdfstrip-20261130/pdfstrip-12-catalog-view/`.
- Formal test-integrity and adversarial reviews remain pending.
