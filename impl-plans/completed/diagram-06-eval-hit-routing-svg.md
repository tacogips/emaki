# diagram-06-eval-hit-routing-svg

- **planId**: `diagram-06-eval-hit-routing-svg` · **planPath**: `impl-plans/active/diagram-06-eval-hit-routing-svg.md` · **Wave** 3 · **dependsOn**: `diagram-03-core-math-ports`, `diagram-04-shape-model-jsonl`, `diagram-05-spatial-index`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §4, §6.2, §6.4–§6.6. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Implement the pure geometry, hit-testing, connector routing, and SVG export layer of `emaki-diagram-core` (`eval.rs`, `hit_test.rs`, `routing.rs`, `svg.rs`). Runs in Wave 3 in parallel with `diagram-07-reducer-oracle` and `diagram-08-bundled-flowchart-lib`.

## Non-goals
- Do not modify `formula.rs`, `camera.rs`, `port.rs`, `shape.rs`, `model.rs`, `jsonl.rs`, `spatial.rs`, `reducer.rs`, or `command.rs`.
- No GPUI types or display dependencies.

## File-level changes
1. `crates/emaki-diagram-core/src/eval.rs`:
   - `pub enum EvaluatedCmd { MoveTo(f64, f64), LineTo(f64, f64), QuadTo { cx: f64, cy: f64, x: f64, y: f64 }, CubicTo { c1x: f64, c1y: f64, c2x: f64, c2y: f64, x: f64, y: f64 }, ArcTo { rx: f64, ry: f64, start_rad: f64, sweep_rad: f64, end_x: f64, end_y: f64, center_x: f64, center_y: f64 }, Close }`
   - `pub struct EvaluatedPath { pub fill: PathFillMode, pub stroke: bool, pub cmds: Vec<EvaluatedCmd> }`
   - `pub struct EvaluatedPort { pub id: String, pub local_x: f64, pub local_y: f64, pub world_x: f64, pub world_y: f64, pub dir_deg: f64, pub has_span: bool }`
   - `pub struct EvaluatedHandle { pub index: usize, pub world_x: f64, pub world_y: f64 }`
   - `pub struct EvaluatedTextRect { pub slot: String, pub center_x: f64, pub center_y: f64, pub aabb: WorldRect }`
   - `pub struct EvaluatedShape { pub paths: Vec<EvaluatedPath>, pub local_paths: Vec<EvaluatedPath>, pub ports: Vec<EvaluatedPort>, pub handles: Vec<EvaluatedHandle>, pub text_rects: Vec<EvaluatedTextRect>, pub world_aabb: WorldRect, pub missing_shape: bool }`
   - `pub fn evaluate_shape(def: &ShapeDef, el: &Element) -> EvaluatedShape`:
     - Evaluates guides at `(w_fp, h_fp) = (round(el.w * 100), round(el.h * 100))` via `formula::eval_guides`.
     - Resolves each `PathDef`: if `path.w`/`path.h` are set, scales coordinates `(val / path.w) * el.w`, `(val / path.h) * el.h`; otherwise scales guide coords by `1.0 / 100.0`.
     - Implements DrawingML `arcTo(wR, hR, stAng, swAng)`: computes ellipse center from current point `(cx, cy) = (cur_x - rx * cos(st), cur_y - ry * sin(st))` and end point `(cx + rx * cos(st + sw), cy + ry * sin(st + sw))`; transforms points into world space (flip before rotate about `(el.w/2, el.h/2)`). Note: when `el.rot != 0` or `flip_x != flip_y`, `ArcTo` in world `paths` can be flattened or converted to cubic beziers so world rendering and SVG stay exact under arbitrary rotation and reflection!
     - Evaluates ports via `port::transform_port` and `port::transform_dir`, adjust handles (`ahXY` and `ahPolar`), and `textRect`/`labelSlots` (computing transformed center and AABB of the 4 transformed corners; labels never mirrored).
   - `pub fn fallback_shape(el: &Element) -> EvaluatedShape`: dashed placeholder rectangle (`missing_shape = true`) with center text rect.
   - `pub fn flatten_path(cmds: &[EvaluatedCmd]) -> Vec<(Vec<(f64, f64)>, bool)>`: flattens curves (`16` steps per bezier / per 90° arc) into `(polyline, closed)` contours.
   - `pub fn drag_adjust_handle(def: &ShapeDef, el: &Element, handle_idx: usize, wx: f64, wy: f64) -> BTreeMap<String, i64>`: inverse-transforms `(wx, wy)` via `port::inverse_transform_f64`, then runs 20-iteration monotone binary search on each referenced adjust variable's `[lo, hi]` bounds using the pure guide evaluator (§6.5).
   - `pub fn element_world_aabb(el: &Element, stroke_width: f64) -> WorldRect`.
2. `crates/emaki-diagram-core/src/hit_test.rs`:
   - `pub enum HitTarget { Element(String), Connector(String) }`
   - `pub const HIT_SLOP_PX: f64 = 6.0;`
   - `pub fn point_in_polygon_evenodd(x: f64, y: f64, poly: &[(f64, f64)]) -> bool`
   - `pub fn point_to_segment_dist(px: f64, py: f64, ax: f64, ay: f64, bx: f64, by: f64) -> f64`
   - `pub fn hit_test_element(el: &Element, eval: &EvaluatedShape, stroke_width: f64, wx: f64, wy: f64, zoom: f64) -> bool`: inverse-transforms `(wx, wy)` to local space, checks padded local bbox, tests flattened `local_paths` (even-odd fill for `fill != None`, segment distance `<= max(stroke_width / 2, HIT_SLOP_PX / zoom)` for stroked contours).
   - `pub fn hit_test_point(doc: &DiagramDoc, catalog: &ShapeCatalog, spatial: &SpatialIndex, scene_id: &str, wx: f64, wy: f64, zoom: f64) -> Option<HitTarget>`: queries `spatial.query_point`, scans in reverse `(z, id)` order, skips `hidden` elements, tests real outlines and routed connector polylines.
   - `pub fn marquee_select(doc: &DiagramDoc, spatial: &SpatialIndex, scene_id: &str, rect: WorldRect) -> Vec<String>`.
3. `crates/emaki-diagram-core/src/routing.rs`:
   - `pub const PORT_STUB: f64 = 20.0; pub const LANE_STEP: f64 = 12.0;`
   - `pub struct ArrowheadShape { pub filled: bool, pub cmds: Vec<EvaluatedCmd> }`
   - `pub struct RoutedConnector { pub points: Vec<(f64, f64)>, pub start_dir: (f64, f64), pub end_dir: (f64, f64), pub label_pos: (f64, f64), pub aabb: WorldRect, pub stale_port_warning: Option<String> }`
   - `pub fn resolve_endpoint(doc: &DiagramDoc, catalog: &ShapeCatalog, ep: &ConnectorEndpoint) -> (f64, f64, Option<(f64, f64)>, Option<String>)`:
     - Uses `port::lerp_span` (if `pos` set and port has `span`) else `(port.x, port.y)` -> `port::transform_port` and `port::transform_dir`; if shape or port is missing (e.g. post-hot-reload), returns element center `(ex + w/2, ey + h/2)` + `Some(warning)`.
   - `pub fn route_connector(doc: &DiagramDoc, catalog: &ShapeCatalog, conn: &Connector, obstacles: &[WorldRect]) -> RoutedConnector`: straight, orthogonal (`PORT_STUB`, `axis`, `bend`, `lane`, bounded deterministic obstacle-avoidance shift when `avoid == true`), and manual `(u, v)` endpoint-centre basis waypoints.
   - `pub fn arrowhead_geometry(kind: ArrowheadKind, tip: (f64, f64), dir: (f64, f64), stroke_width: f64) -> Option<ArrowheadShape>` covering all 10 nodetto arrowhead kinds.
4. `crates/emaki-diagram-core/src/svg.rs`:
   - `pub struct SvgExportOptions { pub scene: Option<String>, pub padding: f64, pub background: Option<String> }` (`Default`: `padding = 16.0`).
   - `pub fn export_svg(doc: &DiagramDoc, catalog: &ShapeCatalog, opts: &SvgExportOptions) -> String`: deterministic standalone `<svg xmlns="http://www.w3.org/2000/svg" viewBox="...">`, elements and connectors in `(z, id)` paint order, DrawingML fill-shade modulation (`lighten`/`lightenLess`/`darken`/`darkenLess`), stroke dash/cap/join, arrowheads, upright `<text>` labels clipped via `<clipPath>` to the `textRect` AABB (matching GPUI §8.1), XML entity escaping (`&`, `<`, `>`, `"`, `'`).

## Pitfalls
- For real-outline hit testing on a diamond/triangle/ellipse: clicking inside the bounding box corner OUTSIDE the diamond outline MUST return `false`! Verify this in unit tests!
- Keep `eval.rs`, `hit_test.rs`, `routing.rs`, and `svg.rs` each well under 1000 lines.
- DrawingML `arcTo` sweeps clockwise in +Y-down coordinates; verify `rounded-rect` and `ellipse` start/end points close seamlessly with zero jump.

## Test cases
- Real-outline hit test: diamond `(0,0)-(100,100)` hits `(50,50)` and misses corner `(5,5)`; rotated 45° rect hits rotated interior and misses unrotated corner; stroked-only open path hits within slop and misses center.
- Adjust-handle inverse drag: dragging `rounded-rect` adjust handle to `25%` of `ss` solves `adj ≈ 25000`; reversed handle (`x = w - r`) solves monotonically in `[lo, hi]`.
- Routing: straight 2-point route; orthogonal exits along rotated/flipped port normal by `PORT_STUB` and avoids an intervening obstacle box when `avoid = true`; `pos = 0.25` on a spanned port attaches at 25% along the transformed span; missing port after hot reload falls back to element center with `stale_port_warning.is_some()`.
- SVG export: valid `<svg>` with deterministic output across repeated calls, escapes `<>&"` in labels, includes `<clipPath>` for text rects.

## Acceptance Criteria
1. `mise run check-pkg emaki-diagram-core` exits 0.
2. `mise x -- cargo nextest run -p emaki-diagram-core -E 'test(eval) | test(hit_test) | test(routing) | test(svg)'` exits 0.
3. `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` exits 0.
4. All 4 files are under 1000 lines.

## Verification
- `mise run check-pkg emaki-diagram-core` → exit 0.
- `mise x -- cargo nextest run -p emaki-diagram-core -E 'test(eval) | test(hit_test) | test(routing) | test(svg)'` → exit 0.
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-06-eval-hit-routing-svg.md`

## Implementation status
Partial: polygon and segment-distance primitives have been added. Shape evaluation, full hit testing, routing, SVG export, and their acceptance tests remain outstanding; see the progress log.

Continuation 1 added partial evaluation; polar handle schema ownership is blocked as documented in the progress log. Completion criteria remain open.

## Amendment 2026-12-01 (blocked-wave-scope-or-contract, round 1)

- **Blocker resolved**: `Polar handle position expressions` — `AdjustHandleDef::Polar` in `crates/emaki-diagram-core/src/shape.rs` lacked the `r` and `ang` position expressions required by `design-docs/specs/design-diagram-shapes.md` §6.5, and `shape.rs` was outside this plan's `writePaths`.
- **Extra `writePaths` authorized (sole owner; Wave 1 runs alone to prevent any sibling clash)**:
  - `crates/emaki-diagram-core/src/shape.rs`
- **Additive schema & evaluation contract (no design change required; fulfills `design-docs/specs/design-diagram-shapes.md` §6.5)**:
  1. In `crates/emaki-diagram-core/src/shape.rs`, add two required position expression fields to `AdjustHandleDef::Polar` alongside existing fields (`gd_ref_r`, `gd_ref_ang`, `cx`, `cy`, `min_r`, `max_r`, `min_ang`, `max_ang`):
     - `pub r: CoordExpr` (JSON wire key `"r"`, radius in fixed-point guide units `COORD_SCALE = 100`)
     - `pub ang: CoordExpr` (JSON wire key `"ang"`, clockwise angle from `+X` in DrawingML `ANGLE_UNIT = 60_000`ths of a degree)
     Keep `AdjustHandleDef::Xy` and all existing `shape.rs` serde tags (`tag = "kind"`, `rename_all = "camelCase"`, `rename_all_fields = "camelCase"`) and tests unchanged.
  2. In `validate_shape` (`shape.rs`), validate any `CoordExpr::Var` referenced in `ah_lst` (`Xy`: `x`, `y`, `min_x`, `max_x`, `min_y`, `max_y`; `Polar`: `cx`, `cy`, `r`, `ang`, `min_r`, `max_r`, `min_ang`, `max_ang`) against `names`, returning `Err(("ahLst", ...))` on unknown guide references. Add a unit test in `shape.rs` verifying `{"kind":"polar","gdRefR":...,"gdRefAng":...,"cx":...,"cy":...,"r":...,"ang":...}` deserializes and rejects unknown guide refs in `r`/`ang`.
  3. In `crates/emaki-diagram-core/src/eval.rs`:
     - Forward `AdjustHandleDef::Polar` evaluation: evaluate `cx`, `cy`, `r` (scaled by `1.0 / 100.0` to local world units) and `ang` (`(val / 60_000.0).to_radians()`), place handle at local `(cx + r * ang.cos(), cy + r * ang.sin())`, then transform to world space via `world(el, lx, ly)`.
     - Inverse `drag_adjust_handle` for `AdjustHandleDef::Polar`: inverse-transform `(wx, wy)` via `port::inverse_transform_f64` into local guide space (`* 100.0`), compute target polar `(target_r, target_ang)` relative to `(eval(cx), eval(cy))` (wrapping `target_ang` in 60000ths of a degree into the handle's `[lo, hi]` interval), and run 20-iteration monotone binary search for `gd_ref_r` over `[min_r, max_r]` and `gd_ref_ang` over `[min_ang, max_ang]` via the pure guide evaluator. Add unit tests covering forward polar placement and inverse polar drag.
- **Updated verification**: include `test(shape)` in the scoped nextest filter: `mise x -- cargo nextest run -p emaki-diagram-core -E 'test(shape) | test(eval) | test(hit_test) | test(routing) | test(svg)'` (and `crates/emaki-diagram-core/src/shape.rs` stays under 1000 lines).

## Amendment continuation status

The polar schema ownership blocker is resolved; schema validation, polar handle evaluation and basic element-outline hit testing have partial implementation and focused tests. Scene hit testing, marquee, routing, SVG export, and full specified behavioral coverage remain open. See the progress log for current evidence.

## Continuation 2 status

The assigned source implementation and scoped verification are complete on the shared tree. The progress log records the evidence; independent review and serial integration follow.
