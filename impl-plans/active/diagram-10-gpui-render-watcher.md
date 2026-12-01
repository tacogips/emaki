# diagram-10-gpui-render-watcher

- **planId**: `diagram-10-gpui-render-watcher` · **planPath**: `impl-plans/active/diagram-10-gpui-render-watcher.md` · **Wave** 4 · **dependsOn**: `diagram-01-workspace-scaffold`, `diagram-06-eval-hit-routing-svg`, `diagram-08-bundled-flowchart-lib`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §8.1, §8.3. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Implement the GPUI diagram canvas renderer (`crates/emaki-gpui/src/kit/diagram_canvas/render.rs`) directly on `gpui-pre 0.3.14` (`PathBuilder`, `window.paint_path`, `window.paint_quad`, `window.text_system().shape_text`, `window.with_content_mask`) AND the std-only external `.shapes.jsonl` hot-reload file watcher (`crates/emaki-gpui/src/kit/diagram_canvas/watcher.rs`) with headless unit tests. Runs in parallel with Wave 4 plan `diagram-09-command-api`.

## Non-goals
- Do NOT use Vello, wgpu, Skia, or `notify` crate.
- Do not edit `draw_canvas.rs`, `diagram_canvas/mod.rs`, `diagram_canvas/input.rs`, or `app.rs`.
- Tests must NOT require a display.

## File-level changes
1. `crates/emaki-gpui/src/kit/diagram_canvas/render.rs`:
   - `pub struct PreviewElement { pub id: Option<String>, pub element: Element }`
   - `pub struct PreviewConnector { pub from: (f64, f64), pub to: (f64, f64), pub routing: RoutingKind }`
   - `pub struct RenderOverlayState`: `selected_ids: BTreeSet<String>`, `hovered_port: Option<(String, String)>`, `show_ports_for: Option<String>`, `marquee_world: Option<WorldRect>`, `preview_elements: Vec<PreviewElement>`, `preview_connector: Option<PreviewConnector>`, `editing_label: Option<(String, String)>` (`target_id, draft_text`).
   - `pub const HANDLE_RADIUS_PX: f32 = 4.5; pub const ROTATE_HANDLE_OFFSET_PX: f32 = 24.0;`
   - `#[derive(Debug, Clone, Copy, PartialEq, Eq)] pub enum ResizeHandle { Nw, N, Ne, E, Se, S, Sw, W }`
   - `pub struct SelectionHandles { pub resize: [(ResizeHandle, (f64, f64)); 8], pub rotate: (f64, f64) }`
   - Pure helper `pub fn selection_handles_world(el: &Element, zoom: f64) -> SelectionHandles` (8 corner/edge resize handle positions + 1 rotation handle position in world space, respecting element rotation!) so both `render.rs` and `input.rs` share the exact same handle geometry!
   - Pure helper `pub fn parse_hex_color(hex: &str, opacity: f32) -> Option<gpui::Hsla>` and `pub fn shade_fill_color(base: gpui::Hsla, mode: PathFillMode) -> Option<gpui::Hsla>` (implementing `Norm`, `None`, `Lighten`, `LightenLess`, `Darken`, `DarkenLess`).
   - `pub fn paint_diagram(bounds: Bounds<Pixels>, doc: &DiagramDoc, scene_id: &str, catalog: &ShapeCatalog, spatial: &SpatialIndex, camera: &DiagramCamera, overlay: &RenderOverlayState, window: &mut Window, cx: &mut App)`:
     - Clips entire canvas paint to `bounds` via `window.with_content_mask(Some(ContentMask { bounds }))`.
     - Paints adaptive infinite world dot grid (scaled step when zoomed out so grid never turns solid).
     - Computes `visible = camera.visible_world_rect(w, h)` and queries `spatial.query_rect(visible)` (viewport culling!).
     - Paints visible elements and connectors in `(z, id)` order:
       - Converts `EvaluatedPath` commands (`MoveTo`, `LineTo`, `QuadTo`, `CubicTo`, `ArcTo`, `Close`) into `PathBuilder::fill()` (`FillRule::NonZero` or `EvenOdd`) and `PathBuilder::stroke(px(sw))` with `LineCap`, `LineJoin`, `miter_limit`, and `dash_array` (converted from `stroke_dash_array` or `dash` preset `"dashed"`/`"dotted"`).
       - Missing shapes render with dashed fallback border and shape ID text.
       - Paints element labels inside `text_rects` using `window.text_system().shape_text(...)` upright centered at the transformed `textRect` center and clipped to the screen-projected AABB of the transformed `textRect` via `window.with_content_mask(...)` (§8.1, DR-04).
       - Paints routed connectors, arrowheads (`arrowhead_geometry`), and connector midpoint labels.
     - Paints selection outlines, 8 resize handles, 1 rotation handle, amber diamond adjust handles (`eval.handles` for single selected element), port snap rings, marquee selection box, and live drag previews (`preview_elements`, `preview_connector`).
   - Headless unit tests in `render.rs`: `parse_hex_color`, `shade_fill_color`, `selection_handles_world` (unrotated and rotated 90°).
2. `crates/emaki-gpui/src/kit/diagram_canvas/watcher.rs`:
   - `pub const DEFAULT_POLL_INTERVAL_MS: u64 = 250;`
   - `pub const BUNDLED_FLOWCHART_JSONL: &str = include_str!("../../../assets/shapes/flowchart.shapes.jsonl");`
   - `#[derive(Debug, Clone, PartialEq, Eq)] pub struct FileFingerprint { pub len: u64, pub modified_nanos: u128, pub hash: u64 }` (computed with std-only `fs::metadata` + FNV-1a 64-bit hash of file bytes; zero extra crates).
   - `#[derive(Debug, Clone)] pub struct ReloadOutcome { pub changed: bool, pub catalog: Option<ShapeCatalog>, pub errors: Vec<String> }`
   - `pub struct LibraryWatcher`:
     - Holds `include_bundled: bool`, `paths: Vec<PathBuf>`, `fingerprints: BTreeMap<PathBuf, FileFingerprint>`.
     - `new(include_bundled: bool, paths: Vec<PathBuf>) -> Self`
     - `pub fn load_initial(&mut self) -> (ShapeCatalog, Vec<String>)`: loads `BUNDLED_FLOWCHART_JSONL` (if `include_bundled`) and overlays all configured external `.shapes.jsonl` files, recording initial fingerprints; any file error is returned in `errors` while keeping valid shapes loaded.
     - `pub fn poll_changes(&mut self) -> ReloadOutcome`: checks all watched paths; if any fingerprint changed (or a previously missing file appeared), rebuilds a candidate `ShapeCatalog`. If ALL files parse cleanly, returns `ReloadOutcome { changed: true, catalog: Some(new_catalog), errors: vec![] }`. If any file has a syntax/validation error, returns `ReloadOutcome { changed: true, catalog: None, errors }` so the caller retains its previous valid catalog and surfaces the error!
     - `pub fn force_reload(&mut self) -> ReloadOutcome`: unconditional reload for deterministic tests (`reload_libraries()`).
   - Headless unit tests in `watcher.rs` (using a unique temp directory under `std::env::temp_dir()` cleaned up after test): initial load includes bundled 11 shapes + external shape; editing the external `.shapes.jsonl` file causes `poll_changes()` to return `changed: true, catalog: Some(...)` with the updated shape; corrupting the file causes `poll_changes()` to return `catalog: None` and non-empty `errors` (preserving caller's prior valid catalog); fixing the file recovers cleanly!

## Existing code to imitate
- `crates/emaki-gpui/src/kit/draw_canvas.rs` (GPUI `PathBuilder`, `window.paint_path`, `window.paint_quad`, dot grid).
- `crates/emaki-pdf-gpui/src/reader_view.rs` (`window.text_system().shape_line` / `shape_text` painting).

## Pitfalls
- Verify `PathBuilder::arc_to` vs flattening: since `eval.rs` already flattens or converts rotated/flipped arcs cleanly (or emits `ArcTo`), handle all `EvaluatedCmd` variants including `ArcTo` cleanly without NaN radii (skip degenerate `rx <= 0 || ry <= 0`).
- Remember `gpui::ContentMask` intersects with the outer canvas bounds — compute the intersection of the text-rect AABB with `bounds` before calling `window.with_content_mask` so clipped text never bleeds outside the pane!
- Keep both `render.rs` and `watcher.rs` strictly under 1000 lines.

## Acceptance Criteria
1. `mise run check-gpui` exits 0.
2. `mise x -- cargo nextest run -p emaki-gpui diagram_canvas` exits 0 (headless, no display required).
3. `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` exits 0.
4. Both `render.rs` and `watcher.rs` are under 1000 lines.

## Verification
- `mise run check-gpui` → exit 0.
- `mise x -- cargo nextest run -p emaki-gpui diagram_canvas` → exit 0.
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-10-gpui-render-watcher.md`

## Amendment 2026-12-01 (blocked-wave-scope-or-contract, round 1)

- **Scoped Clippy verification**: use `--no-deps` (`mise x -- cargo clippy -p emaki-gpui --all-targets --no-deps -- -D warnings`) so parallel Wave 3 edits in `diagram-09-command-api` (`crates/emaki-diagram-core/src/command.rs`) cannot trigger cross-crate Clippy failures during per-plan verification; full workspace Clippy (`mise run verify`) runs serially after Wave 3.

## Implementation status

Scoped checks pass on the moving shared tree. Acceptance remains open: selectable even-odd fill requires a model/evaluator seam outside this plan's write paths, and workspace verification is blocked by formatting in the sibling-owned reducer. See the progress log for evidence.

## Amendment 2026-12-01 (blocked-wave-scope-or-contract, round 2)

- **Blocker 1 resolved (`fill-rule` contract)**: `PathDef` (`crates/emaki-diagram-core/src/shape.rs`) and `EvaluatedPath` (`crates/emaki-diagram-core/src/eval.rs`) intentionally carry `fill: PathFillMode` only — no per-path `fillRule` field is specified in `design-docs/specs/design-diagram-shapes.md` §4, and **no edits to `shape.rs` or `eval.rs` are required or authorized**.
  - **Accepted fill-rule contract for `crates/emaki-gpui/src/kit/diagram_canvas/render.rs`**: use `gpui::FillRule::EvenOdd` for filled diagram shape paths (`EvaluatedPath` where `fill != PathFillMode::None`, matching `hit_test.rs` / design §6.2 even-odd contour semantics) and `gpui::FillRule::NonZero` for arrowheads and UI handle overlays. Add a focused headless unit test in `render.rs` verifying the shape fill rule helper returns `FillRule::EvenOdd` and the overlay/arrowhead fill rule helper returns `FillRule::NonZero`.
- **Blocker 2 resolved (sibling `reducer.rs` formatting in `mise run verify`)**: per `impl-plans/active/diagram-00-index.md` protocol item 7, do **NOT** run workspace-wide `mise run verify` or `mise run fmt-check` inside this plan while a sibling plan runs in parallel. Format ONLY owned files (`mise x -- rustfmt --edition 2024 crates/emaki-gpui/src/kit/diagram_canvas/render.rs crates/emaki-gpui/src/kit/diagram_canvas/watcher.rs`) and run ONLY this plan's scoped verification commands (`mise run check-gpui`, `mise x -- cargo nextest run -p emaki-gpui diagram_canvas`, `mise x -- cargo clippy -p emaki-gpui --all-targets --no-deps -- -D warnings`, `wc -l crates/emaki-gpui/src/kit/diagram_canvas/{render,watcher}.rs`). Full workspace `mise run verify` runs serially during post-wave reconciliation.
