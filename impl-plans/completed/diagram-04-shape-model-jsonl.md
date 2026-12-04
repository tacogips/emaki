# diagram-04-shape-model-jsonl

- **planId**: `diagram-04-shape-model-jsonl` · **planPath**: `impl-plans/active/diagram-04-shape-model-jsonl.md` · **Wave** 1 · **dependsOn**: `diagram-01-workspace-scaffold` (accepted)
- **Design**: `design-docs/specs/design-diagram-shapes.md` §2.1–§2.3, §4, §6.1. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Implement the pure data schemas, external `.shapes.jsonl` shape-library loader/validator, diagram document model (supporting all lossless nodetto mapping fields and forward-compatible unknown-field/unknown-record preservation), and deterministic JSONL reader/writer in `crates/emaki-diagram-core/src/{shape,model,jsonl}.rs`. Runs in Wave 1 in parallel with `diagram-02-lean-diagram-specs` (since `diagram-01-workspace-scaffold` and `diagram-05-spatial-index` are already accepted).

## Non-goals
- Do not implement formula evaluation (`formula.rs`), path evaluation (`eval.rs`), or command execution (`command.rs`).
- Do not create a nodetto JSONL importer/converter.
- Do not touch `Cargo.toml` or `emaki-core`.

## File-level changes
1. `crates/emaki-diagram-core/src/shape.rs`:
   - `pub type ExtraMap = BTreeMap<String, serde_json::Value>;`
   - `pub struct LibraryHeader { pub v: u32, pub namespace: String, pub name: Option<String>, pub license: Option<String>, pub extra: ExtraMap }`
   - `pub enum CoordExpr { Lit(i64), Var(String) }` (deserializes JSON integer as `Lit` or string as `Var`).
   - `pub struct AdjustValueDef { pub name: String, pub val: i64 }`
   - `pub struct GuideDef { pub name: String, pub op: String, pub args: Vec<CoordExpr> }`
   - `pub enum AdjustHandleDef`: `Xy { gd_ref_x, gd_ref_y, x, y, min_x, max_x, min_y, max_y }` and `Polar { gd_ref_r, gd_ref_ang, cx, cy, min_r, max_r, min_ang, max_ang }` (tagged by `"kind": "xy" | "polar"`).
   - `pub struct PortSpan { pub x1: CoordExpr, pub y1: CoordExpr, pub x2: CoordExpr, pub y2: CoordExpr }`
   - `pub struct PortDef { pub id: String, pub x: CoordExpr, pub y: CoordExpr, pub dir: Option<CoordExpr>, pub span: Option<PortSpan>, pub extra: ExtraMap }`
   - `pub struct TextRectDef { pub l: CoordExpr, pub t: CoordExpr, pub r: CoordExpr, pub b: CoordExpr }`
   - `pub struct LabelSlotDef { pub id: String, pub rect: TextRectDef }`
   - `pub enum PathFillMode { Norm, None, Lighten, LightenLess, Darken, DarkenLess }` (default `Norm`)
   - `pub enum PathCmd { MoveTo { x, y }, LnTo { x, y }, ArcTo { w_r, h_r, st_ang, sw_ang }, QuadBezTo { cx, cy, x, y }, CubicBezTo { c1x, c1y, c2x, c2y, x, y }, Close }` (tagged by `"op"`).
   - `pub struct PathDef { pub w: Option<i64>, pub h: Option<i64>, pub fill: PathFillMode, pub stroke: bool, pub cmds: Vec<PathCmd>, pub extra: ExtraMap }`
   - `pub struct ShapeDef { pub v: u32, pub id: String, pub name: String, pub category: Option<String>, pub default_size: [f64; 2], pub av_lst: Vec<AdjustValueDef>, pub gd_lst: Vec<GuideDef>, pub ah_lst: Vec<AdjustHandleDef>, pub ports: Vec<PortDef>, pub text_rect: Option<TextRectDef>, pub label_slots: Vec<LabelSlotDef>, pub style_defaults: Option<VisualStyle>, pub path_lst: Vec<PathDef>, pub extra: ExtraMap }`
   - `pub struct ShapeLoadError { pub line: usize, pub field: Option<String>, pub message: String }`
   - `pub struct ShapeCatalog` (`BTreeMap<String, ShapeDef>` + headers): `new()`, `load_jsonl_str(&mut self, text: &str) -> Result<usize, ShapeLoadError>`, `from_jsonl_str(text: &str) -> Result<Self, ShapeLoadError>`, `get(&self, id: &str) -> Option<&ShapeDef>`, `list(&self, namespace: Option<&str>, category: Option<&str>) -> Vec<&ShapeDef>`, `len(&self) -> usize`, `is_empty(&self) -> bool`.
   - Validation rules on load (§4): reject duplicate shape IDs within a file, duplicate port IDs within a shape, empty `pathLst`, unknown guide op names (validate against the 17 DrawingML op strings), forward or unknown guide variable references (checking built-in names `l..7cd8`, `avLst`, and prior `gdLst` names in order!), and invalid `defaultSize` (`<= 0` or non-finite).
2. `crates/emaki-diagram-core/src/model.rs` (shared serde wire contract consumed identically by `jsonl.rs`, `reducer.rs` in plan 07, and `command.rs` in plan 09):
   - `#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct VisualStyle`: all rendered fields from design §2.3 (`fill`, `stroke`, `stroke_width`, `stroke_cap`, `stroke_join`, `stroke_miter_limit`, `stroke_dash_array`, `stroke_dash_offset`, `dash`, `corner_radius`, `opacity`, `color`, `font_size`, `font_family`, `font_weight`, `font_style`, `line_height`, `letter_spacing`, `text_align`, `text_decoration`, `vertical_align`; all `Option<...>` with `#[serde(default, skip_serializing_if = "Option::is_none")]`) + `#[serde(flatten)] pub extra: ExtraMap` (catching advanced nodetto style fields losslessly).
   - `#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct StyleClass { pub id: String, pub extends: Option<String>, pub style: VisualStyle, #[serde(flatten)] pub extra: ExtraMap }`
   - `#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct SceneRouting { pub routing: RoutingKind, #[serde(default, skip_serializing_if = "Option::is_none")] pub avoid: Option<bool> }`
   - `pub struct Scene { pub id: String, pub name: String, pub kind: Option<String>, pub order: Option<String>, pub routing: Option<SceneRouting>, pub extra: ExtraMap }`
   - `pub struct Element`: `id`, `scene: Option<String>` (`"s"`), `shape`, `x, y, w, h: f64`, `rot: f64` (default 0), `flip_x: bool`, `flip_y: bool`, `z: String`, `adj: BTreeMap<String, i64>`, `class: Option<String>`, `style: Option<VisualStyle>`, `labels: BTreeMap<String, String>`, `hidden: bool`, `locked: bool`, `name: Option<String>`, `label_bounds: Option<[f64; 4]>`, `text_resize: Option<String>`, `text_padding: Option<f64>`, `extra: ExtraMap`.
   - `#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)] #[serde(untagged)] pub enum ConnectorEndpoint`:
     - `Attached { el: String, port: String, #[serde(default, skip_serializing_if = "Option::is_none")] pos: Option<f64>, #[serde(flatten)] extra: ExtraMap }` (wire shape: `{"el":"...","port":"...","pos"?:0.5}`)
     - `Free { pt: [f64; 2], #[serde(flatten)] extra: ExtraMap }` (wire shape: `{"pt":[x,y]}`)
     - Note: `ConnectorEndpoint::validate_not_mixed` (or custom `Deserialize` guard) rejects objects containing both `pt` and `el`/`port` (design §2.3 mutual exclusion).
   - Wire enums (shared by `jsonl.rs` and `ReducerOp`):
     - `#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "kebab-case")] pub enum RoutingKind { #[default] Straight, Orthogonal, Manual }` (`"straight" | "orthogonal" | "manual"`).
     - `#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "kebab-case")] pub enum RoutingAxis { #[default] Auto, Horizontal, Vertical }` (`"auto" | "horizontal" | "vertical"`).
     - `#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "kebab-case")] pub enum ArrowheadKind` (all 10 nodetto kinds: `"none" | "arrow" | "triangle" | "dot" | "open" | "diamond" | "diamond-open" | "circle" | "bar" | "crow-foot"`).
     - `#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct Arrowheads { pub start: Option<ArrowheadKind>, pub end: Option<ArrowheadKind> }`.
   - `pub struct Connector`: `id`, `scene: Option<String>` (`"s"`), `from`, `to`, `routing`, `axis`, `bend`, `lane`, `avoid`, `waypoints: Vec<[f64; 2]>`, `heads`, `label`, `label_pos`, `label_offset: Option<[f64; 2]>`, `z: String`, `class: Option<String>`, `style: Option<VisualStyle>`, `extra: ExtraMap`.
   - `pub struct UnknownRecord { pub kind: String, pub data: ExtraMap }`
   - `pub struct DiagramDoc { pub v: u32, pub id: String, pub title: String, pub libraries: Vec<String>, pub styles: Vec<StyleClass>, pub scenes: Vec<Scene>, pub elements: Vec<Element>, pub connectors: Vec<Connector>, pub unknown_records: Vec<UnknownRecord>, pub extra: ExtraMap }`.
   - Helpers: `DiagramDoc::new(id, title)` (with default scene `"main"`), `DiagramDoc::default_scene_id(&self) -> &str`, `DiagramDoc::resolve_style(...) -> VisualStyle` (resolving `extends` with cycle guard -> class -> inline over shape `styleDefaults`), `pub fn quantize_pos(pos: f64) -> Result<u32, String>` (rejects non-finite or outside `[0.0, 1.0]`; returns `round(pos * 10_000.0) as u32`).
3. `crates/emaki-diagram-core/src/jsonl.rs`:
   - `pub struct JsonlError { pub line: usize, pub field: Option<String>, pub message: String }`
   - `pub fn parse_doc_jsonl(text: &str) -> Result<DiagramDoc, JsonlError>` (handles blank lines, `"k": "doc"|"style"|"scene"|"el"|"conn"`, preserves unknown `"k"` records in `unknown_records` and unknown fields in `extra`, defaults omitted `"s"` to the document's first/default scene).
   - `pub fn serialize_doc_jsonl(doc: &DiagramDoc) -> String`:
     - Stable record order (§6.1): `doc` first, `style` sorted by `id`, `scene` sorted by `(order, id)`, `el` sorted by `(scene, z, id)`, `conn` sorted by `(scene, z, id)`, `unknown_records` sorted by `(k, canonical_json)`.
     - Canonical key order per record type followed by `extra` keys in `BTreeMap` UTF-8 order.
     - Rounding: coordinates/sizes/angles/offsets to `0.01`, normalized fractions (`pos`, `bend`, `labelPos`, `opacity`) to `0.0001`, `-0.0` normalized to `0`, strip trailing `.0`/`.00`.
     - Omit default values (`rot == 0`, `flipX/flipY == false`, `hidden/locked == false`, empty `adj`/`labels`/`waypoints`, `"s"` when single-scene default `"main"`).

## Pitfalls
- `serde_json::Value` uses `BTreeMap` by default when `preserve_order` is off, which guarantees deterministic lexicographic key order for `extra` objects. Still write canonical JSON manually via a small helper over ordered `Vec<(&str, Value)>` for known record fields so field order matches §6.1 deterministically!
- Do NOT reject unknown fields on `.shapes.jsonl` or diagram `.jsonl` records (forward compatibility is required by design §2.1–§2.3); unknown-field rejection applies ONLY to the command API (`command.rs`).
- Watch file size: keep `shape.rs`, `model.rs`, and `jsonl.rs` each well under 1000 lines.

## Test cases
- Shape loader: valid parametric shape with `avLst`/`gdLst`/`ahLst`/`ports` (with and without `span`)/`textRect`/`pathLst` loads; simple literal shape with `path.w`/`path.h` and no guides loads; forward guide ref, unknown guide op, duplicate shape ID, duplicate port ID, and empty `pathLst` return `ShapeLoadError` naming line and field.
- Document JSONL round-trip: re-serializing a parsed document twice is byte-identical; unknown record kinds and unknown nested fields survive round-trip verbatim; `-0.0` becomes `0`; `12.50` formats as `12.5`; default `rot=0`/`flipX=false` omitted; single-scene docs omit `"s"`.
- Style inheritance: `class` extending another `class` merges cleanly; cycle in `extends` terminates without panicking.

## Acceptance Criteria
1. `mise run check-pkg emaki-diagram-core` exits 0.
2. `mise x -- cargo nextest run -p emaki-diagram-core shape` / `model` / `jsonl` all pass.
3. `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` exits 0.
4. Each owned file is under 1000 lines.

## Verification
- `mise run check-pkg emaki-diagram-core` → exit 0.
- `mise x -- cargo nextest run -p emaki-diagram-core -E 'test(shape) | test(model) | test(jsonl)'` → exit 0.
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-04-shape-model-jsonl.md`

Implementation-phase status: source and package-scoped acceptance checks completed; independent review and serial workspace verification remain downstream.
