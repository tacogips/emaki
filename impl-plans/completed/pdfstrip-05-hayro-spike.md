# pdfstrip-05-hayro-spike (TASK-PDF-002)

- **planId**: `pdfstrip-05-hayro-spike` · **planPath**: `impl-plans/active/pdfstrip-05-hayro-spike.md` · **Wave** 2 · **dependsOn**: `pdfstrip-01-workspace-scaffold`
- **Design**: design-pdf-viewer.md §9 (spike outputs S1–S6), §13 (fixtures), §10 (residency series), §3.4 (Browse/Select).

## Intent & Context
Validate the upstream API assumptions before the backend (plan 08), the cache (plan 09) and the catalog (plan 12) are frozen. Produce the dependency-free PDF fixture writer that tests and the demo reuse. Record every output S1–S6 as **confirmed** (with evidence) or **unresolved** (with the observation and the chosen fallback) in the `## Spike Record` section of the progress log. That section is the TASK-PDF-002 Spike Record that plans 08, 09 and 12 must read first.

## Non-goals
- No production backend API (plan 08 owns `document.rs`, `raster.rs` and `extract.rs`).
- No cache entity (plan 09).
- No views.
- No new dependencies.
- No committed PDF binaries.

## File-level changes
- `crates/emaki-pdf-hayro/src/sample.rs` (`pub`). A minimal uncompressed PDF writer (objects, xref, trailer) and these builders:
  - `pub fn english_two_column(rotated: bool) -> Vec<u8>`: standard-14 Helvetica, with `/Rotate 90` plus a `/CropBox` when `rotated`. Column 1 holds the soft-wrapped sentence from design §13(a): line 1 runs from 10% to about 45% of the page width, and line 2 returns to 10% one line lower and holds the terminator. Column 2 holds separate text.
  - `pub fn japanese_cid() -> Vec<u8>`: Type0/CIDFontType0 using the non-embedded Adobe-Japan1 ordering, with `/W` and a ToUnicode CMap for run 1. Run 2 has **no** ToUnicode.
  - `pub fn repeated_image() -> Vec<u8>`: an 8×8 RGB image XObject placed directly and twice through a transformed Form XObject under a rectangular clip.
  - `pub fn demo_pdf() -> Vec<u8>`: 4+ pages combining the above, plus one plain image page.
  - Each builder documents the expected glyph and image positions in normalized units, so tests can assert against them.
- `crates/emaki-pdf-hayro/tests/spike.rs`:
  - S1: a prototype `hayro_interpret::Device` that collects glyph boxes (`draw_glyph_run`, `Glyph::as_unicode`) and image placements (`draw_image`, clip stack). Assert alignment on all three fixtures within ±1% of the documented positions.
  - S2: a compile-time `Send + Sync` check of `hayro::Pdf` (a `fn assert_send_sync<T: Send + Sync>()` helper). Record the result. If the check would not compile, record that and test the re-parse-per-call fallback instead.
  - S3: render at 8192×8192 versus beyond the u16 limit (expect clamping in the prototype) with an opaque white background, and check that alpha is 255.
  - S4: a pre-cancelled token → the prototype returns Cancelled before rendering; cancelling between parse and render → the stale result is discarded.
- `crates/emaki-pdf-gpui/src/catalog_grid.rs` (pure; plan 12 later builds on it):
  - `pub struct GridMetrics { pub card: f32, pub gap: f32, pub cols: usize, pub cell_h: f32 }`
  - `pub fn grid_metrics(width: f32, card: f32, gap: f32) -> GridMetrics`: card clamped to `120..=360`, `cols = max(1, floor((w+gap)/(card+gap)))`, `cell_h = card*4/3`.
  - `pub fn fit_page(cell_w, cell_h, aspect) -> (x, y, w, h)` (aspect preserved).
  - `pub fn catalog_hit(point: (f32, f32), scroll_y: f32, m: &GridMetrics, aspects: &[f32]) -> Option<(u32, (f32, f32))>`: returns the page and the card-local fraction in `0..=1`; `None` in gaps or letterbox bars.
  - `pub enum CatalogMode { Browse, Select }` and `pub struct GestureMachine`, with `on_down`/`on_move`/`on_up`/`on_key_enter`/`on_escape` returning `GestureOutcome::{None, Activate(u32), LassoDone { page: u32, points: Vec<(f32, f32)> }, Cancelled}`. A Select drag captures the starting card and never emits Activate.
- `crates/emaki-pdf-gpui/tests/spike_residency.rs` (S5, headless):
  - Synthetic RGBA → BGRA swizzle → `gpui::RenderImage::new(...)`.
  - A scripted scroll over 120 pages, a zoom change and a document close, driving a minimal in-test LRU (cap 24) and a recorder.
  - Assert and record three separate series per step: CPU bytes, in-flight jobs and atlas-resident (painted and not dropped).
  - Every evicted painted image is recorded once.
- `## Spike Record` in the progress log: S1–S6 status, evidence (test names and numbers), fallbacks, and the native-observation status of S5/S6 (`observed` or `not observed`; a native window is optional and not required for CI).

## Pitfalls
- hayro 0.9 has no cancellation API. Cancellation is per job only; do not fake mid-render interruption.
- `Pixmap` dimensions are u16.
- Fixtures must embed **no** font program. Raster output of the CJK run is not asserted.
- `catalog_grid.rs` must not depend on `emaki-page-core` types yet, because plan 03 runs in parallel. Use plain `(f32, f32)` fractions.
- Do not add `emaki-pdf-hayro` as a dependency of `emaki-pdf-gpui`.

## Tests (`input → expected`)
- S1 fixture (a) rotated → glyph boxes of "Alpha" land in the documented normalized rect after `/Rotate`. Fixture (b) run 1 → Unicode "日本語"-style text is recovered; run 2 → no Unicode. Fixture (c) → 3 image regions.
- `grid_metrics(1000, 120, 8)` → cols 7. `catalog_hit` on a gap → None. Browse click → `Activate(page)`. Select drag → `LassoDone` with no Activate. Escape mid-drag → `Cancelled`.
- S5 → the three series are recorded, `atlas_resident ≤ cap`, and the drop count equals the number of evicted painted images.

## Acceptance Criteria
1. `mise run check-pkg emaki-pdf-hayro` and `mise run check-pkg emaki-pdf-gpui` exit 0.
2. `mise x -- cargo nextest run -p emaki-pdf-hayro -p emaki-pdf-gpui` passes (spike and grid tests).
3. The progress log contains `## Spike Record` with exactly six entries S1..S6, each either `confirmed` or `unresolved` with a fallback.
4. No `*.pdf` file is added to the repository (`git status --short | rg '\.pdf$'` prints nothing).

## Verification
These are the commands above, with exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-05-hayro-spike.md` (contains the Spike Record)

- Implementation complete; S1 has a documented fallback. Independent review pending.
