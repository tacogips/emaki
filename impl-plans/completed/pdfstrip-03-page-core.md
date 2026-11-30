# pdfstrip-03-page-core

- **planId**: `pdfstrip-03-page-core` · **planPath**: `impl-plans/active/pdfstrip-03-page-core.md` · **Wave** 2 · **dependsOn**: `pdfstrip-01-workspace-scaffold`
- **Design**: design-pdf-viewer.md §8.1–§8.4 (coords, model, selection, search), §12.1 (embed spec), §14 (`pageview` oracle). Oracle grammar: `pdfstrip-02` (the `pageview` line is `x0 y0 x1 y1 w h` → `px0 py0 px1 py1`).

## Intent & Context
Build the zero-dependency page model shared by every backend and view. Its geometry is bit-identical to `PageView.lean`. It reuses `emaki_core::lasso` for hit-testing and sentence expansion, and must not re-implement either.

## Non-goals
- No third-party deps.
- No rendering and no I/O.
- No OCR JSON (that is plan 07).
- No changes to `emaki-core`.

## File-level changes and pinned contract
- `crates/emaki-page-core/src/lib.rs`: `pub mod coords; pub mod embed_spec; pub mod model; pub mod search; pub mod selection;` plus re-exports of the main types.
- `src/coords.rs`:
  - `pub const NORM_SCALE: u32 = 10_000;`
  - `#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)] pub struct NormPt { pub x: u16, pub y: u16 }` and `pub struct NormRect { pub x0: u16, pub y0: u16, pub x1: u16, pub y1: u16 }`
  - `NormRect::is_wf`, `is_pos_area`, `to_px(self, w: u32, h: u32) -> PxRect` (u64 arithmetic; floor for the low edges, `min(w, ceil)` for the high edges)
  - `pub struct PxRect { pub x0: u32, pub y0: u32, pub x1: u32, pub y1: u32 }`
  - `NormRect::from_unit([f64; 4]) -> Result<NormRect, CoordError>`: validate first (finite, in `0..=1`, `x0≤x1`, `y0≤y1`); snap to the integer when `|s−round(s)| ≤ 1e-6`; otherwise floor the low edges and ceil the high edges.
  - `to_unit_string(n: u16) -> String` (`format!("{}.{:04}", n/10000, n%10000)`)
  - `NormPt::from_local(px: f32, py: f32, w: f32, h: f32) -> NormPt` (floor, clamped)
  - `NormRect::bbox(points: &[NormPt]) -> Option<NormRect>`
  - Conversions to `emaki_core::lasso::{SurfacePt, HitBox}` in fixed-point units.
- `src/model.rs`: `PageSourceKind`, `PageMeta`, `TextLayer`, `TextBlock`, `WordBox`, `ImageRegion`, `PageHighlight`, `CancelToken`, `RgbaBitmap`, `RenderError`, `trait PageSource: Send + Sync`, and `TextLayer::validate(&mut self)` (drops words with empty, out-of-bounds or non-char-boundary ranges). Use the exact signatures in design §8.2. `PageHighlight.color` is `emaki_core::palette::Rgba`.
- `src/selection.rs`: `SelectionCtx`, `SelectionExtracted`, and `select_lasso(layer: Option<&TextLayer>, regions: &[ImageRegion], poly: &[NormPt], ctx: SelectionCtx) -> Option<SelectionExtracted>`, implementing the algorithm in design §8.3. It returns `None` when the polygon has fewer than 3 points or zero area (shoelace = 0).
- `src/search.rs`: `TextMatch { page, block_id, range, rects }`, `find_text(source: &dyn PageSource, query: &str) -> Vec<TextMatch>` (design §8.4), and `find_text_in_layer(page: u32, layer: &TextLayer, query) -> Vec<TextMatch>` (pure helper used by the tests).
- `src/embed_spec.rs`: `PdfEmbedSpec::{Page { src, page: u32, crop: Option<NormRect> }, Book { src, pages: PageSel, view: EmbedView }}`, `PageSel::{All, Range(u32, u32)}`, `EmbedView::{Reader, Catalog}`, `SpecError`, `PdfEmbedSpec::parse(kind: &str, payload: &str)` and `resolve(&self, page_count: u32) -> Result<std::ops::Range<u32>, SpecError>` (0-based). The grammar is in design §12.1, **including a bare book `<src>` meaning All/Reader**, and the rejection of `x.pdf#`, `#pages=`, `#pages=3-1`, `#foo=1`, unknown or duplicate keys, and invalid raw crops.
- `tests/lean_oracle.rs`: copy the zero-dependency `compare` helper from `crates/emaki-core/tests/lean_oracle.rs:compare`. It must handle `EMAKI_ORACLE_PATH` and `EMAKI_REQUIRE_ORACLE` and print the SKIPPED/COMPARED lines exactly. Fix the binary path relative to this crate (`../../proofs/.lake/build/bin/oracle`). Run a `pageview` family: ≥ 200 xorshift cases (seed `0x0123_4567_89ab_cdef`) with x0≤x1 and y0≤y1 in 0..=10000 and w/h in 1..=4000, plus fixtures w/h ∈ {1,120,4000}, edges at 0 and 10000, and zero-width rects.

## Patterns to imitate
- `crates/emaki-core/src/lasso.rs:select` and `expand_block_hit` (call them; do not copy them).
- `crates/emaki-core/tests/lean_oracle/stream_lasso.rs` (xorshift case generation).

## Pitfalls
- Text ranges are **UTF-8 byte** offsets (`expand_to_sentence` uses bytes). Test them with CJK and emoji.
- Merge per `block_id` only, and never across blocks.
- `expanded_text` joins the merged spans with `"\n"` in reading order.
- `to_px` must use u64 so `10000 * 4000` cannot overflow.
- Run `from_unit` validation **before** snapping, because `-0.00000001` must be rejected.
- Do not clamp invalid crops.

## Tests (`input → expected`)
- `to_px`:
  - full rect at 120×160 → `0 0 120 160`
  - `[1,1,2,2]` at 120 px → positive area (x0 < x1)
  - a property loop over 120..=4000 → in bounds, and positive area is preserved for `is_pos_area` rects
- `from_unit`:
  - all 10001 canonical decimals round-trip as low and high edges
  - `0.00074` → low 7, high 8
  - `-0.0001`, `1.00001`, NaN and inverted input → Err
- Selection:
  - Hand-built 2-column `TextLayer` (block 0: "Alpha one. Beta two.", block 1: "Gamma three."). A lasso around "two" → expanded is "Beta two." only; no block-1 rects.
  - A lasso spanning both columns → two separate expanded spans joined by `\n`.
  - A CJK block "猫です。犬です。" with a lasso on 犬 → expands to "犬です。".
  - Zero-area polygon → None.
  - No text layer → `crop_rect = Some(bbox)`.
  - An `ImageRegion` hit → included, and `crop_rect = None`.
- `find_text`: repeated word → two matches with increasing ranges; empty query → []; source without a text layer → [].
- `embed_spec`:
  - `a.pdf#page=3&crop=0.1,0.1,0.5,0.5` → Page with a crop
  - `a.pdf` (book) → All/Reader
  - `a.pdf#pages=2-4&view=catalog` → Range
  - rejections: `#page=0`, `crop=-0.2,0.1,0.5,0.8`, `0.5,0.1,0.5,0.8`, `0,0,1.5,1`, `nan,0,1,1`, `x.pdf#`, `x.pdf#pages=`, `#pages=3-1`, `#foo=1`, duplicate `page`
  - `resolve(5)` of `page=6` → OutOfRange; `pages=2-3` → `1..3`.

## Acceptance Criteria
1. `mise run check-pkg emaki-page-core` exits 0.
2. Filtered tests pass: `mise x -- cargo nextest run -p emaki-page-core`. This is the only cargo invocation, and it runs through `mise x`.
3. Run `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-page-core --no-capture` against the oracle binary that plan 02 built in wave 1 (`proofs/.lake/build/bin/oracle`). The log must contain `lean_oracle: COMPARED family=pageview` with `mismatches=0` and no `SKIPPED`. Do **not** run `mise run formal:verify`: Lean builds are serialized to plans 02 and 15, so that parallel workers never run `lake` concurrently. If the binary is missing, record the result as blocked.
4. `crates/emaki-page-core/Cargo.toml` still has only the `emaki-core` dependency.
5. Every `.rs` file is under 1000 lines.

## Verification
These are the commands above. Record each exit code and the COMPARED line.

## Progress log
`impl-plans/progress/pdfstrip-03-page-core.md`

## Implementation status (2026-11-30)

Implemented and owner-scoped checks passed: 8 tests, including 260 pageview oracle comparisons with zero mismatches. See `impl-plans/progress/pdfstrip-03-page-core.md` for evidence and the serial review handoff.
