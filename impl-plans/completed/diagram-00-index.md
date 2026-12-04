# Data-Driven Diagram & Shape Drawing — Plan Index (`diagram-*`, run 2026-12-01)

- **Design (source of truth)**: `design-docs/specs/design-diagram-shapes.md` (accepted by Step 3 design review `comm-026401`; proof-boundary clarification accepted in session-1003 `comm-026453`).
- **Issue**: `diagram-shapes-session-1005` (HEAD baseline `a095a928`, session-1003 checkpoint `5c852d1` after toolchain fix `30a3366` and round-1 amendment `4b68751`).
- **Implementer**: GPT-6.1 Terra, one plan per native fanout branch. All dependency-ready plans in a wave start together on the same branch and working directory.
- **Out of scope**: `emaki-wasm`, web frontend, legacy TypeScript (`src/`, `test/`, `examples/`), MCP server or network transport (internal command API + host-app wiring docs only), Vello/wgpu/Skia renderers, nodetto JSONL converter, bundling ECMA-376 copyrighted preset XML files, and overloading `DrawCanvasPart`.

## Accepted Dependencies (completed; do not re-implement)

- `diagram-01-workspace-scaffold` (session-1002: workspace Cargo manifests, `emaki-diagram-core` + `diagram_canvas` stubs, `PaneKind::DiagramCanvas`, `THIRD_PARTY_NOTICES.md`)
- `diagram-05-spatial-index` (session-1002: `crates/emaki-diagram-core/src/spatial.rs` uniform-grid spatial index + unit tests)
- `diagram-02-lean-diagram-specs` (session-1003 Wave 1: `DiagramFormula`, `DiagramCamera`, `DiagramPort` Lean proofs + oracle handlers)
- `diagram-04-shape-model-jsonl` (session-1003 Wave 1: `crates/emaki-diagram-core/src/{shape,model,jsonl}.rs` + unit tests)
- `diagram-02b-lean-reducer` (session-1005 Wave 1: `DiagramReducer.lean` all 9 theorems proved + step-11 `replaceCatalog` oracle handler + `formal:verify`)
- `diagram-03-core-math-ports` (session-1005 Wave 1: `crates/emaki-diagram-core/src/{formula,camera,port}.rs` + 3-family `lean_oracle_math` parity)
- `diagram-06-eval-hit-routing-svg` (session-1005 round-1 Wave 1: `shape.rs` `AdjustHandleDef::Polar { r, ang }` + `eval.rs`, `hit_test.rs`, `routing.rs`, `svg.rs` + tests)
- `diagram-08-bundled-flowchart-lib` (session-1005 round-1 Wave 2: bundled 11-shape MIT `flowchart.shapes.jsonl` + headless `flowchart_library` tests)

## Waves (DAG — remaining pending plans after session-1005 round-2 amendment)

| Wave | Plan | dependsOn |
| --- | --- | --- |
| 1 | `diagram-07-reducer-oracle` | 02b (accepted), 03 (accepted), 04 (accepted), 06 (accepted) |
| 1 | `diagram-10-gpui-render-watcher` | 01 (accepted), 06 (accepted), 08 (accepted) |
| 2 | `diagram-09-command-api` | 05 (accepted), 06 (accepted), 07 |
| 3 | `diagram-11-gpui-part-input` | 09, 10 |
| 4 | `diagram-12-demo-docs-integration` | 11 |

After each wave, serial reconciliation runs `mise run verify` on the combined tree before the next wave starts.

## Crate dependency summary (fixed by plan 01; no later plan edits a manifest)
- `emaki-core` → unchanged, zero third-party dependencies (`default-members = ["crates/emaki-core"]`).
- `emaki-diagram-core` → `emaki-core`, `serde`, `serde_json` (all `.workspace = true`; zero new third-party pins).
- `emaki-gpui` adds `emaki-diagram-core.workspace = true`.

## Common execution protocol (every plan)

1. **Fresh reads**: before each edit, re-read the target file and record its SHA-256 (`shasum -a 256 <file>`) in your progress log. After the edit, record the new hash. If the pre-edit hash differs from the last hash you recorded, stop editing that file, record `DRIFT <path>` in the log, and continue only on unaffected owned files.
2. **Ownership**: write only your plan's `writePaths`. If a file outside them needs a change, record the need under `## Needs reconciliation` with the exact diff intent and do not edit it.
3. **Intent snapshot**: the first entry in your progress log quotes this plan's Acceptance Criteria verbatim. Do not change it later.
4. **Progress log**: `impl-plans/progress/<planId>.md`, written only by you. Record a timestamped step list, pre/post SHA-256 hashes, each verification command with exit code and last 20 lines of output, and a final `STATUS: done|blocked` line.
5. **Commands**: only `mise run …` / `mise x -- …` tasks (AGENTS.md). Never bare `cargo`. No git commits, branches, worktrees, or pushes. If `mise` reports `Tool not installed: core:rust@1.100.0`, run `mise install` once and continue (do not treat it as a plan blocker).
6. **Lints & size**: `clippy::all = deny`, `unsafe_code = deny`. Any narrowly scoped `#[allow(...)]` needs a one-line reason. Every `*.rs` file stays strictly under 1000 lines.
7. **Scoped verification**: run only your plan's scoped `mise run check-pkg ...` / `mise run check-gpui` / filtered nextest commands. Workspace-wide `mise run verify`, `mise run fmt`, and `mise run build` belong to reconciliation and plan 12. Format only owned Rust files with `mise x -- rustfmt --edition 2024 <your files>`.
8. **Lean builds are serialized**: `diagram-02-lean-diagram-specs` and `diagram-02b-lean-reducer` are accepted; among remaining plans only `diagram-12-demo-docs-integration` (Wave 4) runs `mise run formal:verify` and declares `proofs/.lake/build` as an artifact root. `diagram-07` (Wave 1) reads `proofs/.lake/build/bin/oracle` with `EMAKI_REQUIRE_ORACLE=1` without rebuilding `proofs/`.
9. **Branch note**: continuation builds on `main` at `5c852d1` (after `30a3366` and `4b68751`, above `a095a928`; never check out stale `bc7b2620`). No git operations by workers.
