# vimbar-01-core-pending-display

- **planId**: `vimbar-01-core-pending-display`. **planPath**: `impl-plans/active/vimbar-01-core-pending-display.md`.
- **Wave**: 1. **dependsOn**: none.
- **Design**: `design-docs/specs/design-gpui-port.md` §3.7.3, "C1: display-only pending retention" (revision 3) and baseline defect 5.
- **Progress log**: `impl-plans/progress/vimbar-01-core-pending-display.md`. **Evidence**: `tmp/vimbar-20261211/vimbar-01-core-pending-display/`.

## Intent & Context
The Vim status bar (plan 04) must show pending count and operator keys such as `2g`, taken from a live `VimSnapshot`.

Today, `VimController::handle_key` in `crates/emaki-core/src/vim.rs` works like this:
- The digit branch (around :267-282) pushes each digit into `self.pending` and accumulates `self.count`.
- The Normal and Visual dispatch then runs `self.count = None; self.pending.clear();` (around :347-348) *before* `match key`.
- The `"g"` arm (around :356) and the `"d" | "c" | "y"` arm (around :438-441) then push only the prefix key.

So after `2`, `g` the snapshot shows `"g"` instead of `"2g"`.

C1 is **display-only**. The typed digits stay in the `pending` string when a prefix starts. The numeric `count` field is still reset, so execution does not change.

## Non-goals (do not do these)
- Do **not** keep `self.count` across prefix entry. `2gg` must still go to line 1, `2dd` must still delete one line, and the digit branch's `0` guard (`count.is_some()`) must behave as today.
- Do not change `VimSnapshot`, `VimMode`, `snapshot()`, `handle_escape`, `blur`, the digit branch, the operator-pending branch or the `g`-pending branch.
- Do not add commands. Do not fix `d2d`.
- Do not edit `proofs/`, `crates/emaki-core/src/editor.rs`, `crates/emaki-core/src/lib.rs` or any other file.
- No new `.unwrap()`/`.expect()` in production code. Pre-existing ones are left alone.

## File-level changes
- `crates/emaki-core/src/vim.rs`
  - In `VimController::handle_key`, at the Normal/Visual dispatch, take the current `pending` text before the clear. Normally it holds only the count digits, because the `g`-pending, operator-pending and visual-operator paths have already returned. In the pre-existing edge case of a digit typed after `g` (for example `2`, `g`, `3`, `g`) it can also hold a stale `g`. The display then shows `2g3g`. That is accepted as display-only: execution and `count` still match the baseline. Do not add logic for it. The idiom is `let typed_count = std::mem::take(&mut self.pending);`, followed by the existing `self.count = None;`.
  - In the `"g"` arm and the `"d" | "c" | "y"` arm only, set `pending` to the typed digits followed by the prefix key.
  - Every other arm leaves `pending` empty, exactly as the current clear does.
  - Add the regression tests below to the existing `#[cfg(test)]` module in `vim.rs`. Keep the file under 1000 lines (797 today). If adding the tests would push it to 1000 or more, put them in a new child module `crates/emaki-core/src/vim/pending_tests.rs`, declared with `#[cfg(test)] mod pending_tests;`, and log that.

## Patterns to imitate
- The existing tests in `crates/emaki-core/src/vim.rs`, for example the Escape test near :760, which calls `vim.handle_key("escape", false, &doc, Selection::cursor(2))`.
- For edit results, use `crate::editor::EditorEngine` with `EditorConfig { vim_enabled: true, ..Default::default() }` and `handle_vim_key`. This is the same shape as `crates/emaki-gpui/src/kit/code_editor.rs:vim_dd_is_one_undo_entry`. The new caret starts at byte 0.

## Pitfalls
- Existing prefix detection must keep working with a leading digit. `self.pending.ends_with('g')` (the `g`-pending branch) and `self.pending.chars().last()` (the operator-pending branch's `op`) both still work on `"2g"`/`"2d"`. Do not rewrite them.
- The `"x"`, motion, `i`/`a`/`o`/`v`/`V` and other arms must end with `pending == ""`, as today.
- Visual mode: `d`/`x`/`c`/`y` return from the visual branch before this point, so only `g` gets the digits there.

## Tests (input -> expected). Test names contain `vim` and `pending`.
Use `"one\ntwo\nthree"` with the caret at byte 0 (line 1).
- `2` -> `snapshot().pending == "2"`. `g` -> `"2g"` (fails on the current code, which gives `"g"`). `g` -> `""`, and the caret is at byte 0 (the baseline `gg` target is line 1).
- `2`, `d` -> pending `"2d"`, mode `OperatorPending` (fails today with `"d"`). `d` -> pending `""`, mode Normal, and through `EditorEngine` the text is exactly `"two\nthree"` (baseline single-line delete).
- `2`, `d`, `0` -> mode Normal, pending `""`, text unchanged. Then `i` -> mode Insert, pending `""`.
- `2`, `g`, `escape` -> mode Normal, pending `""`.
- A bare `d` -> pending `"d"`. A bare `gg` puts the caret at byte 0. A bare `dd` on the same document leaves `"two\nthree"`.

## Verification (each exit 0; full logs under the evidence directory)
1. `mise exec -- rustfmt --edition 2024 --check crates/emaki-core/src/vim.rs` (and `vim/pending_tests.rs` if created) shows no diff.
2. `mise run check` exits 0.
3. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo nextest run -p emaki-core -E 'test(/vim/)'`: all pass, and at least 5 new tests are listed.
4. `mise run clippy-core` exits 0. It runs clippy on `emaki-core` (all targets, `-D warnings`) and is blocking. This plan owns all `emaki-core` changes in this run.
5. `mise run test-core` exits 0. It runs all `emaki-core` tests, Lean-oracle tests included, and is blocking.
6. `git diff --stat -- proofs crates/emaki-core/src/editor.rs crates/emaki-core/src/lib.rs` is empty.
7. `wc -l crates/emaki-core/src/vim.rs` is below 1000.

Workspace-wide format, lint and full-test gates are not part of this plan's verification. They run serially in reconciliation after the wave (see `vimbar-00-overview.md`).

## Done criteria (mechanical)
- The new tests exist and pass.
- The `count` reset at prefix entry is still present. Check with `grep -n "self.count = None" crates/emaki-core/src/vim.rs`: the same or a larger number of sites than before.
- Only the owned files changed. The progress log has the intent snapshot, the hashes and all command/exit/log entries.

## Amendment 2026-12-11 (blocked-wave-scope-or-contract, round 1)
- **Blocker.** In wave 1 the worker stopped before editing anything. It read `runtimeVariables.workflowInput.executionMode = "feature-development"` as conflicting with Step 6's "full issue-resolution mode" prerequisite. No file was changed (`changedFiles: []`, checkpoint `a75af3f`).
- **Decision: additive mode-authority readback rule** (`vimbar-00-overview.md` protocol item 11). There is no redesign and no change to scope, ownership or verification.
  - **The Step 6 mode prerequisite is decided only by the workflow mode.** Read `runtimeVariables.workflowMode` and the manifest `workflowMode` (`impl-plans/active/vimbar-20261211-dispatch.json`). Both are `"issue-resolution"`. Also read `planning_only`, which is `false` in the Step 5 output that accepted these plans.
  - **`workflowInput.executionMode = "feature-development"` is not a workflow mode.** It classifies the change being resolved and does not restrict implementation. The same input's `requestedBehavior` explicitly asks for code, tests and `Cargo.toml` changes.
  - The resume criterion "dispatch in full issue-resolution mode" is therefore already met. Implement this plan as written above.
- **When to stop instead.** Stop only if a *different* field explicitly forbids implementation: `workflowMode` is not `issue-resolution`, `planning_only` is `true`, or an explicit design-only/review-only flag is set. Record that field's name and value as the blocker evidence.
- **Progress log.** Before the intent snapshot, log the three values: `workflowMode`, `planning_only` and `workflowInput.executionMode`.

## Implementation progress 2026-12-11
- [x] Display-only prefix retention and five live regression tests implemented; numeric count reset preserved.
- [x] Assigned scoped gates passed on the shared working tree; see `impl-plans/progress/vimbar-01-core-pending-display.md` for hashes and evidence. Formal review and serial workspace verification remain downstream.
