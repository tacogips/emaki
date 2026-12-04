# diagram-09-command-api

- **planId**: `diagram-09-command-api` · **planPath**: `impl-plans/active/diagram-09-command-api.md` · **Wave** 4 · **dependsOn**: `diagram-05-spatial-index`, `diagram-06-eval-hit-routing-svg`, `diagram-07-reducer-oracle`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §7 (7.1–7.3). Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Implement the typed, atomic, MCP-ready internal command API (`DiagramSession`, `DiagramCommand`, `CommandResponse`, `CommandError`, JSON wire parser/serializer with strict unknown-field rejection, ID prefix lookup, `list_shapes`, compact `scene_outline`, `get_element`, `export_svg`, `export_jsonl`, and `replace_catalog` for hot reload) in `crates/emaki-diagram-core/src/command.rs`, plus integration tests in `crates/emaki-diagram-core/tests/command_api.rs`.

## Non-goals
- Do NOT implement an MCP server, stdio JSON-RPC loop, HTTP server, or network transport.
- Do not modify `reducer.rs`, `eval.rs`, `svg.rs`, or `emaki-gpui`.

## File-level changes
1. `crates/emaki-diagram-core/src/command.rs`:
   - `pub enum CommandErrorCode { InvalidJson, UnknownCommand, UnknownOp, UnknownField, MissingField, InvalidValue, NotFound, AmbiguousId, DuplicateId, InvalidShape, InvalidPort, InvalidGeometry, CycleDetected }`
   - `#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)] pub struct CommandError { pub code: CommandErrorCode, pub op_index: Option<usize>, pub field: Option<String>, pub message: String, pub candidates: Vec<String> }` (converting seamlessly from `ReducerError`).
   - `#[derive(Debug, Clone, Serialize, Deserialize)] #[serde(tag = "cmd", rename_all = "snake_case", deny_unknown_fields)] pub enum DiagramCommand` (command tag names match §7.1 snake_case; per-field wire names use camelCase matching §2.2/§7.1 — `panX`, `panY`, `screenX`, `screenY`, `viewportW`, `viewportH`; `ApplyOps { ops: Vec<ReducerOp> }` directly consumes plan 07's `ReducerOp` serde contract (`#[serde(tag = "op", rename_all = "snake_case")]`, `"ref"`, camelCase fields, `DeleteMode`, `BatchOutcome`) and plan 04's serde wire shapes for `ConnectorEndpoint`, `VisualStyle`, `RoutingKind`, `RoutingAxis`, `Arrowheads`, `SceneRouting` without modifying `reducer.rs` or `model.rs`):
     - `ApplyOps { ops: Vec<ReducerOp> }`
     - `Undo`
     - `Redo`
     - `SetCamera { #[serde(rename = "panX")] pan_x: f64, #[serde(rename = "panY")] pan_y: f64, zoom: f64 }`
     - `ZoomAt { #[serde(rename = "screenX")] screen_x: f64, #[serde(rename = "screenY")] screen_y: f64, zoom: f64 }`
     - `FitToContent { #[serde(rename = "viewportW")] viewport_w: f64, #[serde(rename = "viewportH")] viewport_h: f64, margin: Option<f64> }`
     - `ListShapes { namespace: Option<String>, category: Option<String> }`
     - `SceneOutline { scene: Option<String>, ids: Option<OutlineIdMode> }` (`Short` default | `Full`)
     - `GetElement { id: String }`
     - `ExportSvg { scene: Option<String>, padding: Option<f64>, background: Option<String> }`
     - `ExportJsonl`
   - `pub enum CommandResponse` (serializing clean typed JSON payloads for each command: `Applied { created, touched, can_undo, can_redo }`, `History { changed, can_undo, can_redo }`, `Camera { pan_x, pan_y, zoom }`, `Shapes { shapes: Vec<ShapeSummary> }`, `Outline { text: String, element_count: usize, connector_count: usize }`, `ElementDetail(serde_json::Value)`, `Svg { svg: String }`, `Jsonl { jsonl: String }`).
   - `pub struct DiagramSession`:
     - Holds `doc: DiagramDoc`, `history: DiagramHistory`, `catalog: ShapeCatalog`, `camera: DiagramCamera`, `spatial: SpatialIndex`.
     - Constructors: `new(doc: DiagramDoc, catalog: ShapeCatalog) -> Self`, `from_jsonl(jsonl: &str, catalog: ShapeCatalog) -> Result<Self, JsonlError>`.
     - Accessors: `doc()`, `catalog()`, `camera()`, `spatial()`, `can_undo()`, `can_redo()`.
     - `pub fn execute(&mut self, cmd: DiagramCommand) -> Result<CommandResponse, CommandError>`:
       - Mutations call `reducer::apply_batch` / `undo` / `redo` and rebuild `spatial` index (elements via `eval::element_world_aabb` + connectors via `routing::route_connector`).
       - `SetCamera` / `ZoomAt` / `FitToContent` delegate to `DiagramCamera` without touching `history`.
       - `ListShapes` returns all matching shapes with `id`, `name`, `category`, `defaultSize`, `avLst` defaults, `ahLst` bounds, `ports` (with `hasSpan`), `labelSlots`.
       - `SceneOutline` formats a compact nodetto-inspect-style indented outline: document header, scene line, elements ordered by row/top-to-bottom `(y, x)` showing `<shape> <short_id> "<label>" @x,y WxH [rot=..] [flip=..]`, then connectors `conn <short_id> <from_short>.<port> -> <to_short>.<port> "<label>"`.
       - `GetElement` resolves full or unique `>= 6`-char prefix ID and returns full JSON including resolved world port positions and effective merged style.
       - `ExportSvg` delegates to `svg::export_svg`; `ExportJsonl` delegates to `jsonl::serialize_doc_jsonl`.
     - `pub fn execute_json(&mut self, request_json: &str) -> Result<String, CommandError>`: pre-validates top-level command keys and (for `apply_ops`) iterates `"ops"` using `reducer::known_op_fields(op_name)` from plan 07 so unknown op names return `CommandErrorCode::UnknownOp` and unknown op fields return `CommandErrorCode::UnknownField` with exact 0-based `op_index` and `field` name before deserializing `DiagramCommand`, executing, and serializing `CommandResponse` to compact JSON.
     - `pub fn replace_catalog(&mut self, catalog: ShapeCatalog) -> Vec<String>`: replaces `self.catalog`, rebuilds `self.spatial`, collects any stale-port warnings across existing connectors without failing or mutating `self.doc` or `self.history`!
     - Include clear rustdoc on `DiagramSession` showing a concise host-app 1:1 MCP tool wiring pattern (no MCP dependency).
2. `crates/emaki-diagram-core/tests/command_api.rs`:
   - Wire round-trip test: serialize and deserialize a JSON `apply_ops` batch exercising all §7.1 op names (`add_element`, `update_element`, `move_elements`, `delete_elements`, `add_connector`, `update_connector`, `delete_connectors`, `upsert_style`, `delete_style`, `set_scene_meta`), `"ref"`, camelCase fields (`flipX`, `flipY`, `labelPos`, `labelOffset`), and attached/free `ConnectorEndpoint` objects into `Vec<ReducerOp>` and verify identical round-trip via `execute_json`.
   - End-to-end JSON command tests: atomic `apply_ops` with `ref` chaining (add 2 shapes + connect them in 1 batch -> 1 undo removes all 3, 1 redo restores all 3); failing op in batch returns structured `CommandError` naming 0-based `op_index` + `field` and leaves session unchanged; unknown top-level/op field returns `UnknownField` naming `op_index` + `field`; 6-char ID prefix works for `get_element`, `update_element`, `delete_elements`, and ambiguous prefix returns `AmbiguousId` with `candidates`; `list_shapes`, `scene_outline`, `export_svg`, `export_jsonl` return expected outputs; `replace_catalog` removing a port returns warning while subsequent `move_elements` and `undo`/`redo` succeed.

## Pitfalls
- Make sure `serde(deny_unknown_fields)` (or manual field checking before serde deserialization) produces `CommandError { code: UnknownField, op_index, field, .. }` instead of an opaque `InvalidJson` string! Inspect JSON object keys for `apply_ops` ops so `op_index` and `field` are always populated accurately.
- Keep `command.rs` under 1000 lines (split helpers privately inside `command.rs` concisely; if close to 800 lines, keep formatting compact).
- Verify `FitToContent` handles an empty scene gracefully (resets to default camera `(0, 0, 1.0)` rather than NaN/panic).

## Acceptance Criteria
Implementation checks passed on the shared tree; formal review and serial integration remain downstream. See the progress log for evidence.
1. `mise run check-pkg emaki-diagram-core` exits 0.
2. `mise x -- cargo nextest run -p emaki-diagram-core --test command_api` exits 0.
3. `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` exits 0.
4. `crates/emaki-diagram-core/src/command.rs` is under 1000 lines.

## Verification
- `mise run check-pkg emaki-diagram-core` → exit 0.
- `mise x -- cargo nextest run -p emaki-diagram-core --test command_api` → exit 0.
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-09-command-api.md`
