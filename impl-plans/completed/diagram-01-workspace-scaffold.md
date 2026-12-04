# diagram-01-workspace-scaffold

- **planId**: `diagram-01-workspace-scaffold` · **planPath**: `impl-plans/active/diagram-01-workspace-scaffold.md` · **Wave** 1 · **dependsOn**: none
- **Design**: `design-docs/specs/design-diagram-shapes.md` §2.1, §3, §8.4. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Create the workspace crate and module skeleton for `emaki-diagram-core` and `emaki-gpui::kit::diagram_canvas` in Wave 1 so every subsequent plan fills in its own disjoint files without touching Cargo manifests, `Cargo.lock`, or module index files. Reuses existing workspace-pinned `serde =1.0.229` and `serde_json =1.0.154` (zero new third-party dependencies). Keeps `crates/emaki-core` completely untouched and zero-dependency.

## Non-goals
- No feature logic beyond module declarations, empty doc-comment stubs, and the `PaneKind::DiagramCanvas` enum variant.
- No changes to `crates/emaki-core/` or `crates/emaki-gpui/src/kit/draw_canvas.rs`.
- No changes to `default-members` in root `Cargo.toml`.
- No new third-party crates.

## File-level changes
1. `Cargo.toml` (root):
   - Add `"crates/emaki-diagram-core"` to `[workspace] members` (keep `default-members = ["crates/emaki-core"]` unchanged).
   - Add `emaki-diagram-core = { path = "crates/emaki-diagram-core" }` to `[workspace.dependencies]` (imitate `emaki-page-core = { path = "crates/emaki-page-core" }`).
2. `crates/emaki-diagram-core/Cargo.toml`:
   - Imitate `crates/emaki-page-core/Cargo.toml`: inherit `version/edition/rust-version/license/repository.workspace = true`, `[lints] workspace = true`.
   - `[dependencies]`: `emaki-core.workspace = true`, `serde.workspace = true`, `serde_json.workspace = true`.
3. `crates/emaki-diagram-core/src/lib.rs`:
   - Crate doc comment plus 13 `pub mod` declarations in alphabetical order: `camera`, `command`, `eval`, `formula`, `hit_test`, `jsonl`, `model`, `port`, `reducer`, `routing`, `shape`, `spatial`, `svg`.
4. Stub files (one-line module doc comment each, compiling cleanly under `clippy::all = deny`):
   - `crates/emaki-diagram-core/src/{camera,command,eval,formula,hit_test,jsonl,model,port,reducer,routing,shape,spatial,svg}.rs`
5. `crates/emaki-gpui/Cargo.toml`:
   - Add `emaki-diagram-core.workspace = true` to `[dependencies]`. Leave all other dependencies and platform targets untouched.
6. `crates/emaki-gpui/src/kit/mod.rs`:
   - Add `pub mod diagram_canvas;` in alphabetical order (between `custom_element` and `document_view`). Add no re-exports yet (plan 12 adds them).
7. `crates/emaki-gpui/src/kit/carousel_strip.rs`:
   - Add `DiagramCanvas` variant to `pub enum PaneKind` (after `DrawCanvas`, before `Custom`).
8. GPUI diagram canvas stub files:
   - `crates/emaki-gpui/src/kit/diagram_canvas/mod.rs`: doc comment plus `pub mod input; pub mod render; pub mod watcher;`.
   - `crates/emaki-gpui/src/kit/diagram_canvas/{input,render,watcher}.rs`: one-line doc-comment stubs.
9. `THIRD_PARTY_NOTICES.md`:
   - Update `## Runtime dependencies (PDF viewer)` note (or add a brief `## Diagram shapes` section) stating: `serde` 1.0.229 and `serde_json` 1.0.154 (MIT OR Apache-2.0) are also used by `emaki-diagram-core`; emaki bundles only original MIT-licensed shape definitions (no ECMA-376 `presetShapeDefinitions.xml` files or derived ECMA preset data are bundled).
10. `Cargo.lock`:
   - Regenerated only as a side effect of `mise run check-pkg emaki-diagram-core` (adds the local `emaki-diagram-core` package entry). Never hand-edit.

## Existing code to imitate
- `crates/emaki-page-core/Cargo.toml` (manifest inheritance & lints).
- `crates/emaki-gpui/src/kit/mod.rs` (alphabetical module layout).
- `crates/emaki-gpui/src/kit/carousel_strip.rs:PaneKind` (enum style).

## Invariants & Pitfalls
- `crates/emaki-core/Cargo.toml` must stay untouched and have zero third-party deps.
- Format only owned TOML files with `mise x -- taplo fmt Cargo.toml crates/emaki-diagram-core/Cargo.toml crates/emaki-gpui/Cargo.toml`.
- Format only owned Rust files with `mise x -- rustfmt --edition 2024 <owned .rs files>`.
- Do NOT touch `proofs/` (owned by sibling Wave 1 plan `diagram-02`).
- Workspace-wide `mise run verify` runs in Wave 1 serial reconciliation (consistent with `diagram-00-index.md` protocol item 7); keep plan-local verification strictly package/file scoped.

## Acceptance Criteria
1. `mise run check-pkg emaki-diagram-core` and `mise run check-gpui` both exit 0 (updating `Cargo.lock` with zero new external downloads).
2. `mise x -- cargo clippy -p emaki-diagram-core -p emaki-gpui --all-targets -- -D warnings` exits 0.
3. Scoped format checks (`mise x -- rustfmt --edition 2024 --check <owned .rs files>` and `mise x -- taplo fmt --check Cargo.toml crates/emaki-diagram-core/Cargo.toml crates/emaki-gpui/Cargo.toml`) exit 0.
4. `rg -n 'serde|hayro' crates/emaki-core/Cargo.toml` prints nothing.
5. `rg -n 'DiagramCanvas' crates/emaki-gpui/src/kit/carousel_strip.rs` matches `PaneKind::DiagramCanvas`.
6. Every declared path in `writePaths` exists.

## Verification
- `mise run check-pkg emaki-diagram-core` → exit 0 (resolves `emaki-diagram-core` and regenerates `Cargo.lock`).
- `mise run check-gpui` → exit 0.
- `mise x -- cargo clippy -p emaki-diagram-core -p emaki-gpui --all-targets -- -D warnings` → exit 0.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-diagram-core/src/lib.rs crates/emaki-diagram-core/src/camera.rs crates/emaki-diagram-core/src/command.rs crates/emaki-diagram-core/src/eval.rs crates/emaki-diagram-core/src/formula.rs crates/emaki-diagram-core/src/hit_test.rs crates/emaki-diagram-core/src/jsonl.rs crates/emaki-diagram-core/src/model.rs crates/emaki-diagram-core/src/port.rs crates/emaki-diagram-core/src/reducer.rs crates/emaki-diagram-core/src/routing.rs crates/emaki-diagram-core/src/shape.rs crates/emaki-diagram-core/src/spatial.rs crates/emaki-diagram-core/src/svg.rs crates/emaki-gpui/src/kit/mod.rs crates/emaki-gpui/src/kit/carousel_strip.rs crates/emaki-gpui/src/kit/diagram_canvas/mod.rs crates/emaki-gpui/src/kit/diagram_canvas/input.rs crates/emaki-gpui/src/kit/diagram_canvas/render.rs crates/emaki-gpui/src/kit/diagram_canvas/watcher.rs` → exit 0.
- `mise x -- taplo fmt --check Cargo.toml crates/emaki-diagram-core/Cargo.toml crates/emaki-gpui/Cargo.toml` → exit 0.
- `rg -n 'serde|hayro' crates/emaki-core/Cargo.toml` → exit 1 (no matches).
- Note: workspace-wide `mise run verify` runs in Wave 1 reconciliation after joining with sibling plan `diagram-02`.

## Progress log
`impl-plans/progress/diagram-01-workspace-scaffold.md`


## Implementation status

Scaffold and plan-scoped checks completed; see the progress log. Formal review and serial wave reconciliation remain downstream.
