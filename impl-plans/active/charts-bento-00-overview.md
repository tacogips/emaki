# Implementation Plan: Reusable GPUI Charts & Translucent Bento Kit (`charts-bento-00-overview`)

- **Task ID**: `charts-bento-20261211`.
- **Issue / Request**: `local-request:emaki-gpui-charts-and-bento` — add reusable `kit::charts` (`math` facade over `emaki_core::charts`, `StackedBarChart`, `DonutGauge`, `QuotaBar`) and translucent vibrancy `kit::bento` (`BentoTheme`, `bento_card`, `bento_section_header`, `bento_stat_tile`) primitives to `crates/emaki-gpui`, with pure chart algorithms/tests in `crates/emaki-core` and discrete/fixed-point invariants proved in `proofs/Emaki/Charts.lean`.
- **Design (source of truth)**: `design-docs/specs/design-charts-and-bento.md` (374 lines, accepted by Step 3).
- **Branch**: `main` (local-only, `gitPush=false`). Original HEAD `7b0555be669900f881d521f1b06503d9cae927d5`.

## Sub-Plan Index (DAG, 4 waves, 5 executable plans)

| Wave | `planId` | `dependsOn` | Exclusive `writePaths` | Sequential `sharedPaths` |
| --- | --- | --- | --- | --- |
| 1 | `charts-bento-01-lean-charts-spec` | — | `proofs/Emaki/Charts.lean`, `proofs/Emaki.lean` | — |
| 1 | `charts-bento-02-gpui-bento` | — | `crates/emaki-gpui/src/kit/bento.rs` | `crates/emaki-gpui/src/kit/mod.rs` (bento exports only) |
| 2 | `charts-bento-03-core-charts-math` | `01` | `crates/emaki-core/src/lib.rs`, `crates/emaki-core/src/charts/{mod,scale,tooltip,arc}.rs` | — |
| 3 | `charts-bento-04-gpui-charts-gauges` | `02`, `03` | `crates/emaki-gpui/src/kit/charts/{math,donut_gauge,quota_bar}.rs` | `crates/emaki-gpui/src/kit/charts/mod.rs`, `crates/emaki-gpui/src/kit/mod.rs` |
| 4 | `charts-bento-05-gpui-stacked-bar` | `04` | `crates/emaki-gpui/src/kit/charts/stacked_bar.rs` | `crates/emaki-gpui/src/kit/charts/mod.rs`, `crates/emaki-gpui/src/kit/mod.rs` |

Why this DAG:
- **Wave 1** runs Lean formal specs (`01`) and GPUI Bento primitives (`02`) in parallel with zero overlapping files.
- **Wave 2** (`03`) implements `emaki-core::charts` strictly after `01` passes `mise run formal:verify` (enforcing `AGENTS.md` Lean-first rule).
- **Wave 3** (`04`) builds the `kit::charts::math` facade, `ChartTheme` (integrating `BentoTheme` from `02`), `ThresholdPalette`, `DonutGauge`, and `QuotaBar`.
- **Wave 4** (`05`) builds the interactive `StackedBarChart` on top of `04` and completes the `kit::charts` / `kit::mod` export surface.
- Every plan compiles and passes its own targeted tests independently; no two plans in the same wave ever write the same file.

## Pre-existing Uncommitted Work (Must Be Preserved Untouched)
The worktree contains pre-existing uncommitted tracked changes (`crates/emaki-gpui/src/kit/code_editor.rs`, `crates/emaki-gpui/src/kit/input.rs`, `crates/emaki-gpui/src/kit/mod.rs`, `crates/emaki-pdf-gpui/src/lib.rs`, `design-docs/specs/design-gpui-port.md`, `design-docs/user-qa/gpui-port-qa.md`, `impl-plans/active/vimbar-*`) and untracked files (`crates/emaki-gpui/src/kit/icon_button.rs`, `crates/emaki-gpui/src/kit/list_nav.rs`, `crates/emaki-pdf-gpui/src/viewport.rs`).
- Plans `02`, `04`, and `05` append ONLY their specific module/export lines to `crates/emaki-gpui/src/kit/mod.rs` on top of existing uncommitted lines; never revert, reformat, or delete unrelated lines in `kit/mod.rs`.
- No plan touches `crates/emaki-gpui/src/lib.rs` (its existing `pub use kit::*;` already re-exports all `kit::*` additions), `code_editor.rs`, `input.rs`, `icon_button.rs`, `list_nav.rs`, `crates/emaki-pdf-gpui/`, `Cargo.toml`, `Cargo.lock`, `design-docs/`, `impl-plans/active/vimbar-*`, or legacy `src/`, `test/`, `examples/`.

## Execution Protocol (Every Sub-Plan)
1. **Mode check.** Log `runtimeVariables.workflowMode`, `planning_only`, and `workflowInput.executionMode` at the top of `impl-plans/progress/<planId>.md`. Full implementation proceeds whenever `workflowMode == "issue-resolution"` and `planning_only != true`.
2. **Intent snapshot.** Before the first edit, copy the plan's "File-level changes" section verbatim into `impl-plans/progress/<planId>.md`.
3. **Fresh read & SHA-256 hashes.** Before each edit to an existing file, re-read it and record `shasum -a 256 <file>` (pre). After each edit, record the post hash.
4. **Drift detection.** If a pre-hash differs from your previous post-hash, re-read and re-apply only your own intent without reverting others' edits. Log unexpected conflicts in unowned files under `## Needs reconciliation`.
5. **Strict write ownership.** Edit only your plan's `writePaths`, `sharedPaths`, and your own progress log (`impl-plans/progress/<planId>.md`). Never run workspace-wide `cargo fmt`; format only your own `.rs` files with `mise x -- rustfmt --edition 2024 <files>`.
6. **No worker git operations.** No `git commit`, `git branch`, `git worktree`, `git stash`, `git checkout`, or `git push`. Single branch (`main`), single working directory.
7. **Cargo & Lean commands.** Run all commands through `mise` (`mise run ...` or `mise x -- ...`). Never invoke bare `cargo` or `lake`, never set `CARGO_TARGET_DIR`/`--target-dir`, never override `CARGO_HOME`.
8. **Evidence logs.** Redirect every verification command's complete output to `tmp/charts-bento-20261211/<planId>/<step>.log` and record the exact command, exit status, and log path in `impl-plans/progress/<planId>.md`.
9. **Workspace lints & file-size cap.** Every `*.rs` file must remain strictly under 1000 lines. Workspace lints (`unsafe_code = deny`, `unused_must_use = deny`, `clippy::all = deny`) are mandatory; no blanket `#[allow(...)]`; no `.unwrap()`/`.expect()` in production code; zero new third-party dependencies.

## Serial Reconciliation & Final Verification Gate (Reconcile / Integration Review)
Run serially after waves complete (not inside sibling worker plans):
1. `mise run formal:verify` (exits 0; zero `sorry`/`admit`/`native_decide`/custom `axiom` in `proofs/Emaki/Charts.lean` and `proofs/Emaki.lean`).
2. `mise run verify:fast` (L1: `fmt-check` + `clippy-core` + `test-core`).
3. `mise x -- cargo check -p emaki-gpui`
4. `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`
5. `mise x -- cargo test -p emaki-gpui`
6. `mise run verify` (L3: workspace `fmt-check` + `clippy --workspace --all-targets -D warnings` + all nextest).
7. `wc -l` on every new/modified `.rs` file (each `< 1000`).
8. Preservation check: `git diff --exit-code -- crates/emaki-gpui/src/lib.rs src test examples` exits 0; pre-existing uncommitted files (`Cargo.toml`, `Cargo.lock`, `crates/emaki-core/src/vim.rs`, `crates/emaki-gpui/src/kit/code_editor.rs`, `crates/emaki-gpui/src/kit/input.rs`, `crates/emaki-pdf-gpui/src/lib.rs`, `design-docs/specs/design-gpui-port.md`, `design-docs/user-qa/gpui-port-qa.md`) retain their pre-run SHA-256 hashes recorded at the start of Wave 1 (`charts-bento-02-gpui-bento`).

## Completion Criteria
- [ ] `proofs/Emaki/Charts.lean` proves all 7 stated invariants cleanly under `mise run formal:verify` (plan 01).
- [ ] `kit::bento` (`BentoTheme`, `bento_card`, `bento_section_header`, `bento_stat_tile`) compiles, exports via `kit::mod`, and passes headless unit tests (plan 02).
- [ ] `emaki_core::charts` implements all pure chart geometry/layout/tooltip/X-axis/arc/threshold algorithms and passes its scoped core verification (file-scoped `rustfmt --edition 2024 --check`, `mise run check`, `mise run clippy-core`, `mise run test-core`) (plan 03).
- [ ] `kit::charts::math` facade, `ChartTheme`, `ThresholdPalette`, `DonutGauge`, and `QuotaBar` compile, export cleanly without collisions, and pass tests (plan 04).
- [ ] `kit::charts::StackedBarChart` implements interactive hover, paint-phase pointer bridge, 2-pass post-wrap `RowsOnly`/`WholePanel` tooltip scroll, width-aware X-axis labels, and legend toggles, passing all tests (plan 05).
- [ ] Final serial verification gate passes with exit status 0 and all pre-existing uncommitted work is preserved untouched.

## Progress Log
(workflow finalization only; workers write to `impl-plans/progress/<planId>.md`)
