# Page catalog geometry and interaction

Port all of crates/emaki-pdf-gpui/src/catalog_grid.rs including its tests into odin/page_catalog/. Read .raven/reference/page-catalog/catalog_grid.rs and catalog_view.rs prepared by the workflow's reference.py from baseline 6937479572a8e8fa83aecd514469fa73a44d409d. Extract the wheel boundary policy and page range mapping used by the view. This reusable headless package precedes native catalog painting. Keep raster jobs, cache, database, native input and GPU resources out. Use existing odin/page.Norm_Pt conventions and inspect odin/pdf_viewport and odin/lasso for existing helpers. No dependency on Bukko or a concrete document backend.

Use Odin dev-2026-12. Optimize for large documents with O(1) geometry and hit tests, bounded visible spans with overscan, caller-owned storage and no per-event allocation. Require a single coordinate convention shared by layout, paint rectangles and hits. Cover centered aspect fit, gutters, letterboxes, scrolling, partial rows, card clamps, fractional scale, empty ranges, nonzero start, malformed inputs, integer overflow and nonfinite values. Retain the captured page and rectangle across motion, clamp selected points, include release, handle browse, Enter, Escape, replacement, mode and document changes, prevent stale activation and define storage exhaustion without silent truncation. Evidence must distinguish intentional corrections from parity. Document slice lifetimes and error atomicity.

Follow AGENTS.md and the Odin, package design, Raven Lean and Raven Quint skills. Prove visibility bounds, valid absolute page translation and normalized bounds in Lean, compare evaluated Lean outputs against actual Odin on a boundary corpus and test float rounding separately. Exercise real Odin gestures with directed and random replay of Quint via pinned .raven/raven using the Rust backend only. Require nonvacuous witnesses for each outcome and overflow. Run debug and speed tests with memory tracking. Require successful baseline before targeted negative controls, reject crashes, missing rows, unrelated errors and vacuous mutants. Add #+test to every test-only Odin source. Keep tests and Raven replay out of production compiler inputs.

Write only under odin/page_catalog/ and scratch under .raven. Do not modify git, workflow, vendor or siblings. Provide check.py there, invoked from repository root after mise run build:port-raven. Record fresh per-run evidence with commands, seeds and exit codes, fail closed. Read previous findings and .raven/page-catalog-workflow.log on retries. If local execution is denied, report unverified steps and continue assigned edits. The workflow runs verification independently.

Prepare the frozen sources before design and run from the repository root.

    python3 -B .riela/workflows/page-catalog/reference.py
    python3 -B .riela/workflows/page-catalog/routes.py
    riela workflow run page-catalog --workflow-definition-dir .riela/workflows --max-steps 60
