# Implementation Plan: Live Vim editing, Vim state events and the Vim status bar (`vimbar-00-overview`)

- **Task ID**: `vimbar-20261211`. **Manifest**: `impl-plans/active/vimbar-20261211-dispatch.json`.
- **Design (source of truth)**: `design-docs/specs/design-gpui-port.md` §3.7.3, revision 3, accepted by Step 3. Also `design-docs/user-qa/gpui-port-qa.md` Q2: the status bar is composed by the host (accepted).
- **Issue**: workflowInput, "Fix live Vim mode editing in CodeEditorPart, emit Vim state changes, add reusable bottom Vim status bar widget, and align serde/serde_json pins". No GitHub issue.
- **Branch**: `main` (local only, `gitPush=false`). Original HEAD `7b0555be669900f881d521f1b06503d9cae927d5`.

## Sub-Plan Index (DAG, 3 waves)

| Wave | planId | dependsOn | Owns |
| --- | --- | --- | --- |
| 1 | `vimbar-01-core-pending-display` | — | `crates/emaki-core/src/vim.rs` (C1: display-only pending digits, plus regression) |
| 1 | `vimbar-02-serde-pins` | — | `Cargo.toml`, `Cargo.lock` |
| 1 | `vimbar-03-code-editor-adapter` | — | `kit/code_editor.rs`, `kit/code_editor/dispatch.rs` (new), `kit/code_editor/vim_tests.rs` (new) |
| 2 | `vimbar-04-vim-status-widget` | 01 | `kit/vim_status.rs` (new), `kit/mod.rs` (export lines only) |
| 3 | `vimbar-05-demo-vim-host` | 03, 04 | `crates/emaki-gpui/src/main.rs`, `crates/emaki-gpui/src/app.rs` (`--vim` flag, `VimEditorPane`) |

Every file has exactly one owner. Wave 2 depends on wave 1 only because the live `2g` formatter test needs C1. Wave 3 uses the public APIs pinned by plans 03 and 04.

## Pre-existing uncommitted work (must be preserved)
`crates/emaki-gpui/src/kit/code_editor.rs`, `kit/input.rs`, `kit/mod.rs`, `crates/emaki-pdf-gpui/src/lib.rs`, and the untracked `kit/icon_button.rs`, `kit/list_nav.rs` and `crates/emaki-pdf-gpui/src/viewport.rs` contain user work that is not committed.
- Plans 03 and 04 edit `code_editor.rs` and `mod.rs` *on top of* that work. They never revert, reformat or restructure lines they do not need.
- No plan touches `input.rs` (979 lines), `emaki-pdf-gpui`, `icon_button.rs` or `list_nav.rs`.

## Execution Protocol (every sub-plan)
1. **Intent snapshot.** Before the first edit, copy the plan's "File-level changes" section verbatim into your progress log `impl-plans/progress/<planId>.md`.
2. **Fresh read and hashes.** Before each edit, re-read the target file and log `shasum -a 256 <file>` (pre). After the edit, log the post hash.
3. **Drift detection.** If a pre-hash differs from your last post-hash, someone else changed the file. Re-read it and re-apply only your own intent. Never revert changes you did not make. A conflict in a file you do not own is logged under `## Needs reconciliation`; you do not fix it.
4. **Ownership.** Edit only your plan's `writePaths` and your own progress log. No workspace-wide `cargo fmt`. Format only your own files with `mise exec -- rustfmt --edition 2024 <files>`. Only plan 02 changes `Cargo.lock`.
5. **No git operations by workers.** No commit, branch, worktree, stash or checkout. One branch (`main`), one working directory. No push.
6. **Commands.** Cargo runs only as `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo ...`, or through `mise run <task>`. Never use `--release`. Never set `CARGO_TARGET_DIR` or `--target-dir`.
7. **Evidence.** Write each command's full output to `tmp/vimbar-20261211/<planId>/<step>.log` (gitignored). Log the command, its exit status and the log path in your progress log. An incomplete log is not a pass.
8. **Gates.**
   - Per-plan blocking gates: `rustfmt --check` on your own files, a type-check of your crate, and filtered `nextest` for your tests.
   - Advisory: crate-wide `clippy -p emaki-gpui` and workspace `fmt-check`. They block only on diagnostics inside your own paths. Record sibling diagnostics as drift.
   - Serial post-wave gate, run by reconciliation: `mise run verify` after each wave.
9. **Line cap and lints.** Every `*.rs` file stays under 1000 lines. `clippy::all` and `unsafe_code` are deny. No blanket `allow`. No new `.unwrap()`/`.expect()` in production code.
10. **Lean.** No plan changes `proofs/`. C1 changes only a transition that `proofs/Emaki/Vim.lean` does not model. If a worker finds that it does touch a modelled transition, the worker stops and logs a blocker; it does not edit Lean.
11. **Mode authority (amendment 2026-12-11, round 1).**
    - The Step 6 "full issue-resolution mode" prerequisite is met when `runtimeVariables.workflowMode` and the manifest `workflowMode` are `issue-resolution` and `planning_only` is not `true`.
    - `workflowInput.executionMode` (`feature-development`) classifies the change. It is not a workflow mode and never blocks implementation.
    - Log all three values at the start of the progress log.
    - This applies to every sub-plan, including the pending plans 04 and 05.

## Serial reconciliation / final gate (reconcile and integration review, not workers)
- After each wave: `mise run verify`.
- Final:
  - `mise run verify:fast`
  - `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo fmt -p emaki-gpui -- --check`
  - `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo clippy -p emaki-gpui --all-targets -- -D warnings`
  - `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo nextest run -p emaki-gpui -E 'test(code_editor) | test(vim_status)'`
  - `mise run verify`
  - `mise run build`
  - `git diff --exit-code 7b0555b -- proofs src test examples` must exit 0.
  - `crates/emaki-pdf-gpui/src/` already had uncommitted changes before this run, so `git diff` cannot be used for it. Each file's `shasum -a 256` must equal the value plan 03 recorded at its start.
  - `shasum -a 256 crates/emaki-gpui/src/kit/input.rs` must equal the pre-run value that plan 03 records as the first entry in its progress log. input.rs carries pre-existing uncommitted edits and must not change in this run.
  - `wc -l` on every changed `.rs` file (each < 1000)
  - the native macOS check from plan 05, recorded as run or not run
- `mise run formal:verify` runs only if `proofs/` changed. It must not have.

## Completion Criteria (ticked only from evidence in the sub-plan progress logs)
- [x] C1: live snapshots show `2g`/`2d`; `2dd` and `2d0i` keep baseline behaviour (plan 01).
- [x] `serde =1.0.230`, `serde_json =1.0.157`, and `Cargo.lock` matches (plan 02).
- [x] Routing reads the engine; Vim Escape; `accepts_text_input`; `VimStateChanged`; `set_vim_enabled`; `vim_snapshot`; shared dispatch path tests (plan 03).
- [x] `vim_status.rs` widget, its exports and formatting tests including the live `2g` (plan 04).
- [x] Demo `--vim` host, and the native macOS check recorded (plan 05; recorded as NOT RUN, which the plan allows).
- [x] The final gate above exits 0.

## Progress Log
(workflow finalization only; workers write to `impl-plans/progress/<planId>.md`)

- 2026-12-11 (Step 8 docs refresh): test-integrity, adversarial review and integration review (comm-000075) accepted all five slices. Final gate: `mise run verify` exit 0, 380/380 (`tmp/vimbar-20261211/reconcile-wave-005/nextest.log`, `tmp/vimbar-20261211/vimbar-05-demo-vim-host/final-verify.log`). `mise run build` exit 0. vimbar did not change `proofs/`. Open manual item: the native macOS IME check (`mise run run -- --vim`) is NOT RUN. The plans are archived to `impl-plans/completed/`. The dispatch manifest stays at `impl-plans/active/vimbar-20261211-dispatch.json`.
