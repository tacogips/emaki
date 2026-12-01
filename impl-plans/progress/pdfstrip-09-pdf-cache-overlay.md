# pdfstrip-09 progress

Implementation phase complete. Design §10–11 and accepted plan 03/05 were used. Cache policy is tested, not Lean-proved. Native window atlas behavior has not been observed; the recorder exercises the production drop queue and the Window adapter forwards to `Window::drop_image`.

- `cache.rs`: per-consumer union demand, cancellation, generation validation, prioritized bounded admission, deferred retry edges, painted removal queue, and owning-window flush.
- `overlay.rs`: normalized highlight projection and highlight/lasso painters.
- `cache_residency.rs`: 500-page scroll, shared source and window-close release, offscreen cancellation, entry/byte caps, retry trigger c, oversized and stale completions. The overlay unit test checks a thin 120 px projection.
- Verification: `mise run check-pkg emaki-pdf-gpui` exit 0; `mise x -- cargo nextest run -p emaki-pdf-gpui cache overlay` exit 0 (7/7); `mise x -- cargo nextest run -p emaki-pdf-gpui spike` exit 0 (1/1, selects cache test); `mise x -- cargo nextest run -p emaki-pdf-gpui --test spike_residency` exit 0 (1/1, plan 05 spike); `mise run verify` exit 0 (197/197). Full logs under `tmp/pdfstrip-20261130/pdfstrip-09-pdf-cache-overlay/`.
- Earlier spike filter selected zero tests before the cache test was added; see `spike.log`. Earlier compilation and lint attempts are retained in the same evidence directory.
- Exact per-edit intent and snapshots are in the evidence directory. Initial cache and overlay were plan-01 scaffold contents; pre-edit SHA-256 values were not recorded. Final hashes are in `final-hashes.txt`; no independent within-node drift claim is made.
- Formal integrity/adversarial review and serial integration remain downstream.

STATUS: done (implementation phase)
