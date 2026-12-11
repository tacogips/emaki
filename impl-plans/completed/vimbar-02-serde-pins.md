# vimbar-02-serde-pins

- **planId**: `vimbar-02-serde-pins`. **planPath**: `impl-plans/active/vimbar-02-serde-pins.md`.
- **Wave**: 1. **dependsOn**: none.
- **Design**: `design-docs/specs/design-gpui-port.md` §3.7.3, "Workspace pins".
- **Progress log**: `impl-plans/progress/vimbar-02-serde-pins.md`. **Evidence**: `tmp/vimbar-20261211/vimbar-02-serde-pins/`.

## Intent & Context
Downstream path consumers such as `bukko`, which shares `noko`, need this workspace to pin `serde =1.0.230` and `serde_json =1.0.157`. Today the root `Cargo.toml` `[workspace.dependencies]` has `serde = { version = "=1.0.229", features = ["derive"] }` and `serde_json = "=1.0.154"` (lines 51-52). `Cargo.lock` has `serde`, `serde_core` and `serde_derive` at 1.0.229 and `serde_json` at 1.0.154. The workspace users are `crates/emaki-diagram-core` and `crates/emaki-page-images`, both through `.workspace = true`.

## Non-goals
- Do not edit any member `Cargo.toml`. Do not add crates or features. Do not run `cargo update` without `-p`. Do not touch any other pin.
- Do not edit Rust sources.

## File-level changes
- `Cargo.toml`: exactly two lines change, to `serde = { version = "=1.0.230", features = ["derive"] }` and `serde_json = "=1.0.157"`.
- `Cargo.lock`: regenerated only through:
  1. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo update --offline -p serde --precise 1.0.230`
  2. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo update --offline -p serde_json --precise 1.0.157`

  The intake states that both versions are in the local registry cache. If `--offline` fails, run the same commands without `--offline` once and log both outputs. If that also fails, stop and log a blocker; do not hand-edit the lockfile.

## Pitfalls
- Edit `Cargo.toml` first, then run the two updates back to back. Sibling wave-1 plans may run cargo in the meantime. Because the pins are exact, any automatic re-resolution gives the same versions, but verify the final lock state at the end.
- `serde_core` and `serde_derive` must move to 1.0.230 along with `serde`.
- Any other `Cargo.lock` package change must be listed in the progress log with a reason (for example a dependency that `serde_json` 1.0.157 newly requires). Do not revert it by hand.

## Verification (each exit 0; full logs under the evidence directory)
1. `grep -n -A1 'name = "serde' Cargo.lock` shows `serde`, `serde_core` and `serde_derive` at `1.0.230` and `serde_json` at `1.0.157`.
2. `git diff -- Cargo.toml` shows exactly the two pin lines changed.
3. `git diff --stat -- Cargo.lock` is logged, and every changed package is listed in the progress log.
4. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo check --locked -p emaki-diagram-core -p emaki-page-images` exits 0, so the lock is consistent and the serde users build.
5. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo nextest run -p emaki-diagram-core -p emaki-page-images` passes.

## Done criteria
- The pins and lock entries match. `--locked` check passes. Only `Cargo.toml` and `Cargo.lock` changed. The progress log has hashes and command/exit/log entries.

## Amendment 2026-12-11 (blocked-wave-scope-or-contract, round 1)
- **Blocker.** In wave 1 the worker stopped before editing anything. It read `runtimeVariables.workflowInput.executionMode = "feature-development"` as conflicting with Step 6's "full issue-resolution mode" prerequisite. No file was changed (`changedFiles: []`, checkpoint `a75af3f`).
- **Decision: additive mode-authority readback rule** (`vimbar-00-overview.md` protocol item 11). There is no redesign and no change to scope, ownership or verification.
  - **The Step 6 mode prerequisite is decided only by the workflow mode.** Read `runtimeVariables.workflowMode` and the manifest `workflowMode` (`impl-plans/active/vimbar-20261211-dispatch.json`). Both are `"issue-resolution"`. Also read `planning_only`, which is `false` in the Step 5 output that accepted these plans.
  - **`workflowInput.executionMode = "feature-development"` is not a workflow mode.** It classifies the change being resolved and does not restrict implementation. The same input's `requestedBehavior` §4 explicitly asks for the `Cargo.toml` serde/serde_json pin change.
  - The resume criterion is therefore already met. Implement this plan as written above. The Step 6 mode restriction does not need amending.
- **When to stop instead.** Stop only if a *different* field explicitly forbids implementation: `workflowMode` is not `issue-resolution`, `planning_only` is `true`, or an explicit design-only/review-only flag is set. Record that field's name and value as the blocker evidence.
- **Progress log.** Before the intent snapshot, log the three values: `workflowMode`, `planning_only` and `workflowInput.executionMode`.
