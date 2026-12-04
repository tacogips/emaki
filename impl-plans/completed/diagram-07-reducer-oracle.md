# diagram-07-reducer-oracle

- **planId**: `diagram-07-reducer-oracle` · **planPath**: `impl-plans/active/diagram-07-reducer-oracle.md` · **Wave** 3 · **dependsOn**: `diagram-02b-lean-reducer`, `diagram-03-core-math-ports`, `diagram-04-shape-model-jsonl`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §5.4, §5.5, §7.2. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Port `proofs/Emaki/DiagramReducer.lean` into `crates/emaki-diagram-core/src/reducer.rs` (Catalog-independent `DocState.Wf`, op-level `Catalog` shape/port/span validation, `DeleteMode::Cascade` and `DeleteMode::Detach` with center fallback via `transform_port`, atomic `apply_batch` as a single undo step, `undo`/`redo` inverse, ID prefix resolution `MIN_PREFIX = 6`, and batch `ref` resolution), and verify bit-identical parity against the Wave 2 (`diagram-02b-lean-reducer`) oracle via `crates/emaki-diagram-core/tests/lean_oracle.rs` (`diagram_reducer` family under `EMAKI_REQUIRE_ORACLE=1`).

## Non-goals
- Do not modify `proofs/` or run `mise run formal:verify` (reuse Wave 2's compiled oracle binary).
- Do not implement `command.rs` (owned by Wave 4 plan `diagram-09`).

## File-level changes
1. `crates/emaki-diagram-core/src/reducer.rs`:
   - `pub const MIN_PREFIX: usize = 6;`
   - `pub enum ReducerErrorCode { UnknownField, MissingField, InvalidValue, NotFound, AmbiguousId, DuplicateId, InvalidShape, InvalidPort, InvalidGeometry, CycleDetected }`
   - `pub struct ReducerError { pub code: ReducerErrorCode, pub op_index: Option<usize>, pub field: Option<String>, pub message: String, pub candidates: Vec<String> }` (`op_index` is strictly **0-based**, matching the index in the `ops` slice).
   - `#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "snake_case")] pub enum DeleteMode { #[default] Cascade, Detach }` (wire values: `"cascade"`, `"detach"`).
   - `pub struct DiagramHistory { undo: Vec<DiagramDoc>, redo: Vec<DiagramDoc> }` with `can_undo()`, `can_redo()`, `undo_len()`, `redo_len()`, `clear()`.
   - **Owned serde wire contract for `ReducerOp`** (consumed by plan 09 `DiagramCommand::ApplyOps` without modifying `reducer.rs`; uses plan 04's `ConnectorEndpoint`, `VisualStyle`, `RoutingKind`, `RoutingAxis`, `Arrowheads`, `SceneRouting` serde shapes):
     - `#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)] #[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)] pub enum ReducerOp` with per-field camelCase wire names matching design §2.2/§7.1 (using `#[serde(rename = "ref")]` for `ref_name`, `#[serde(rename = "flipX")]` for `flip_x`, `#[serde(rename = "flipY")]` for `flip_y`, `#[serde(rename = "labelPos")]` for `label_pos`, `#[serde(rename = "labelOffset")]` for `label_offset`, `#[serde(default)]` on optional fields and `DeleteMode`):
       - `AddElement` (`op: "add_element"`): `id?`, `"ref"?` (`ref_name`), `scene?`, `shape`, `x`, `y`, `w?`, `h?`, `rot?`, `flipX?`, `flipY?`, `adj?`, `class?`, `style?`, `labels?`, `z?`
       - `UpdateElement` (`op: "update_element"`): `id`, `shape?`, `x?`, `y?`, `w?`, `h?`, `rot?`, `flipX?`, `flipY?`, `adj?`, `class?`, `style?`, `labels?`, `z?`, `hidden?`, `locked?`, `name?`
       - `MoveElements` (`op: "move_elements"`): `ids`, `dx`, `dy`
       - `DeleteElements` (`op: "delete_elements"`): `ids`, `mode?` (default `DeleteMode::Cascade`)
       - `AddConnector` (`op: "add_connector"`): `id?`, `"ref"?` (`ref_name`), `scene?`, `from`, `to`, `routing?`, `axis?`, `bend?`, `lane?`, `avoid?`, `waypoints?`, `heads?`, `label?`, `labelPos?`, `labelOffset?`, `class?`, `style?`, `z?`
       - `UpdateConnector` (`op: "update_connector"`): `id`, `from?`, `to?`, `routing?`, `axis?`, `bend?`, `lane?`, `avoid?`, `waypoints?`, `heads?`, `label?`, `labelPos?`, `labelOffset?`, `class?`, `style?`, `z?`
       - `DeleteConnectors` (`op: "delete_connectors"`): `ids`
       - `UpsertStyle` (`op: "upsert_style"`): `id`, `extends?`, `style`
       - `DeleteStyle` (`op: "delete_style"`): `id`
       - `SetSceneMeta` (`op: "set_scene_meta"`): `scene?`, `name?`, `routing?`
     - Export `pub fn known_op_fields(op_name: &str) -> Option<&'static [&'static str]>` returning the exact allowed JSON key slice (including `"op"`) for each of the 10 §7.1 op names, or `None` for an unknown op name, so plan 09's `execute_json` can report structured `UnknownOp`/`UnknownField` errors with exact 0-based `op_index` and `field` without editing `reducer.rs`.
   - `#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)] #[serde(rename_all = "camelCase")] pub struct BatchOutcome { pub created_ids: Vec<(Option<String>, String)>, pub touched_count: usize }`
   - `pub fn resolve_id(doc: &DiagramDoc, refs: &BTreeMap<String, String>, query: &str, field: &str, op_index: Option<usize>) -> Result<String, ReducerError>`: (1) exact batch `ref`, (2) exact full ID (element or connector), (3) unique prefix of len `>= MIN_PREFIX` (returns `NotFound` or `AmbiguousId` with sorted `candidates`).
   - `pub fn short_ids(ids: &[&str]) -> BTreeMap<String, String>`: shortest unique prefix of length `>= 6` for each ID.
   - `pub fn apply_batch(doc: &mut DiagramDoc, history: &mut DiagramHistory, catalog: &ShapeCatalog, ops: &[ReducerOp]) -> Result<BatchOutcome, ReducerError>`:
     - Clones `doc` into tentative working copy; runs all ops sequentially accumulating `refs`.
     - Enforces op-level `Catalog` preconditions (§5.4): `AddElement` shape exists; `AddConnector`/`UpdateConnector` touched attached endpoints exist + port exists + (if `pos` set) `pos` in `[0, 1]` and port has `span`; shape-changing `UpdateElement` new shape exists and all connectors attached to that element remain valid on the new shape.
     - Rejects non-positive/non-finite `w`/`h`, duplicate IDs across elements+connectors, and cycles in `StyleClass::extends`.
     - `DeleteElements` with `DeleteMode::Detach` converts attached endpoints on deleted elements into `Free { pt }` using `lerp_span` (if `pos` + `span`) or `(port.x, port.y)` -> `transform_port`, falling back to element center `(ex + w/2, ey + h/2)` if shape or port is missing from `catalog`!
     - On ANY error: returns `Err(e)` leaving `doc` and `history` byte-for-byte untouched!
     - On success with non-empty `ops`: pushes old `doc` as ONE undo snapshot, clears `history.redo`, replaces `doc`.
   - `pub fn undo(doc: &mut DiagramDoc, history: &mut DiagramHistory) -> bool` and `pub fn redo(doc: &mut DiagramDoc, history: &mut DiagramHistory) -> bool` (Catalog-independent!).
2. `crates/emaki-diagram-core/tests/lean_oracle.rs`:
   - Imitate `crates/emaki-page-core/tests/lean_oracle.rs`.
   - `#[test] fn diagram_reducer()` driving `>= 250` deterministic seeded sequences of batches (add/update/shape-change/connect/spanned-port-pos/invalid-port-rollback/cascade-delete/detach-delete/detach-missing-port-fallback/undo/redo) comparing Rust `apply_batch`/`undo`/`redo` state against `proofs/.lake/build/bin/oracle diagram_reducer` with `mismatches=0`.

## Existing code to imitate
- `crates/emaki-page-core/tests/lean_oracle.rs` (oracle test harness).
- `crates/emaki-core/src/canvas.rs:CanvasDoc` (undo/redo stack discipline).

## Pitfalls
- Make sure `DeleteMode::Detach` after a hot reload removes a referenced port produces the EXACT same `(ex + w/2, ey + h/2)` coordinates as `DiagramReducer.lean`!
- Unrelated ops (e.g. `MoveElements`, `Undo`, `Redo`) MUST succeed even when another connector in the document references a port removed by a hot reload (`DR-01`).
- Ensure `apply_batch` with empty `ops` is a no-op that does NOT push an empty undo entry.
- Generate deterministic unique IDs when `id` is omitted (e.g. monotonic counter or prefixed deterministic IDs that never collide with existing IDs in `doc`).

## Test cases
- Batch atomicity: 3-op batch where op #2 has invalid port leaves `doc` and `history` unchanged and reports `op_index = Some(2)`, `field = Some("to.port")`, `code = InvalidPort`.
- Hot-reload survival (`DR-01`): create element + connector on port `"e"`, swap catalog with `"e"` removed, run `MoveElements` on another element (succeeds!), run `DeleteElements(Detach)` on the element (falls back to center!), run `Undo`/`Redo` (succeeds!).
- Span validation (`DR-02`): `AddConnector` with `pos: 0.25` succeeds on a port with `span` and fails with `InvalidPort` on a port without `span`.
- ID prefix lookup: 6-char unique prefix resolves; 5-char prefix returns `NotFound`; ambiguous 6-char prefix returns `AmbiguousId` with `candidates`.
- Oracle test `diagram_reducer`: `>= 250` cases, `0` mismatches under `EMAKI_REQUIRE_ORACLE=1`.

## Acceptance Criteria
1. `mise run check-pkg emaki-diagram-core` exits 0.
2. `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-diagram-core --test lean_oracle --no-capture` exits 0 and prints `COMPARED family=diagram_reducer` with `mismatches=0`.
3. `mise x -- cargo nextest run -p emaki-diagram-core reducer` passes all unit tests.
4. `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` exits 0.

## Verification
- `mise run check-pkg emaki-diagram-core` → exit 0.
- `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-diagram-core --test lean_oracle --no-capture` → exit 0, `COMPARED family=diagram_reducer`, `mismatches=0`.
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-07-reducer-oracle.md`

## Amendment 2026-12-01 (blocked-wave-scope-or-contract, round 1)

- **Additive contract alignment**: `crates/emaki-diagram-core/tests/lean_oracle.rs` must emit the exact `diagram_reducer` grammar pinned in `impl-plans/active/diagram-02b-lean-reducer.md` (Amendment 2026-12-01, round 1), including subOp tags `0..8` and step tags `8` (batch), `9` (undo), `10` (redo), and `11` (`replaceCatalog`), using step `11` to drive hot-reload stale-port `DeleteMode::Detach` center-fallback and Catalog-independent `undo`/`redo` differential test cases against `proofs/.lake/build/bin/oracle diagram_reducer`.
- **Wave ordering (session-1005 blocked-wave-scope-or-contract, round 1)**: `dependsOn` adds `diagram-06-eval-hit-routing-svg` so `crates/emaki-diagram-core/src/shape.rs` (`AdjustHandleDef::Polar` amendment) and `eval.rs`/`hit_test.rs`/`routing.rs`/`svg.rs` are settled and post-wave `mise run verify` is green before `diagram-07-reducer-oracle` runs in Wave 2. Complete `reducer.rs` (operation wire contract, `apply_batch`, `undo`/`redo`, unit tests) and `tests/lean_oracle.rs` and run all required behavioral tests + Clippy gates.

## Amendment 2026-12-01 (blocked-wave-scope-or-contract, round 2)

- **Blocker resolved (incomplete `reducer.rs` + missing `tests/lean_oracle.rs` + `rustfmt`)**: `diagram-06-eval-hit-routing-svg` and `diagram-08-bundled-flowchart-lib` are now accepted dependencies. Resume from committed `crates/emaki-diagram-core/src/reducer.rs` (438 lines), complete atomic `apply_batch` (tentative clone, Catalog shape/port/span preconditions, geometry/duplicate/cycle checks, `DeleteMode::Cascade` and `DeleteMode::Detach` with center fallback), add the required reducer unit tests (incl. 0-based `op_index`, `DR-01`, `DR-02`, ID prefix lookup), create `crates/emaki-diagram-core/tests/lean_oracle.rs` (`>= 250` cases against existing `proofs/.lake/build/bin/oracle diagram_reducer` using step-11 `replaceCatalog`), format both owned files with `mise x -- rustfmt --edition 2024 crates/emaki-diagram-core/src/reducer.rs crates/emaki-diagram-core/tests/lean_oracle.rs` so post-wave `mise run verify` (`fmt-check`) passes cleanly, and pass all four scoped verification commands (`check-pkg`, `EMAKI_REQUIRE_ORACLE=1 ... --test lean_oracle`, `nextest ... reducer`, `clippy`).
