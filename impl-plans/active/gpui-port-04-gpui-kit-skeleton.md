# gpui-port-04-gpui-kit-skeleton

- **planId**: `gpui-port-04-gpui-kit-skeleton` · **planPath**: `impl-plans/active/gpui-port-04-gpui-kit-skeleton.md`
- **Wave**: 1 · **dependsOn**: none
- **Design**: §3.5 (the `image =0.25.10` dependency), §3.7 (kit layout, `kit::widgets`), §3.10 (`gpui-component` is removed later by plan 15), §4 (file layout).

## Intent & Context
Create the shared GPUI registry files once, so that wave 2–4 part plans can work in parallel without touching shared files:
- the `kit` module tree with **placeholder** files for every kit module,
- the small `widgets` helpers that replace `gpui_component::Button`,
- the `image` workspace pin used for `RenderImage` frames.

## Non-goals
- No part logic. Do not remove `gpui-component` (plan 15) and do not touch `app.rs`, `main.rs`, `rich_view.rs`, `draw_canvas.rs`, `term_view.rs` or `color.rs`. No re-exports of part types (plan 15 adds them).

## File-level changes
1. Root `Cargo.toml` `[workspace.dependencies]`: add `image = { version = "=0.25.10", default-features = false }` with a one-line comment ("RenderImage frames for kit::media; same version gpui-pre resolves"). `Cargo.lock` must keep a **single** `image` version. Verify with `grep -n 'name = "image"' -A1 Cargo.lock`.
2. `crates/emaki-gpui/Cargo.toml`: add `image.workspace = true` under `[dependencies]`. Change nothing else.
3. `Cargo.lock`: only the change cargo makes automatically for the new edge (the `emaki-gpui` dependency list). Do not run `cargo update`.
4. `crates/emaki-gpui/src/lib.rs`: add `pub mod kit;` (keep the existing modules and re-exports).
5. `crates/emaki-gpui/src/kit/mod.rs`: module docs (cite design §3.7) and `pub mod` declarations, in this order: `layout, lasso_surface, custom_element, text_element, input, widgets, media, draw_canvas, lasso_overlay, code_editor, document_view, rich_editor, stream_composer`. No re-exports yet.
6. Placeholder files, each containing only a `//!` doc line naming the owning plan:
   - `kit/layout.rs`, `kit/lasso_surface.rs`, `kit/custom_element.rs`, `kit/text_element.rs`, `kit/input.rs` → gpui-port-07
   - `kit/media.rs` → 08
   - `kit/draw_canvas.rs` → 09
   - `kit/lasso_overlay.rs` → 10
   - `kit/code_editor.rs` → 11
   - `kit/document_view.rs` → 12
   - `kit/rich_editor.rs` → 13
   - `kit/stream_composer.rs` → 14
7. `crates/emaki-gpui/src/kit/widgets.rs` (implemented here). Pinned API:
   - `pub fn button(id: impl Into<ElementId>, label: impl Into<SharedString>) -> Stateful<Div>`: a styled clickable `div()` (padding, rounded corners, hover background). Callers chain `.on_click(...)`.
   - `pub fn toggle_button(id, label, active: bool) -> Stateful<Div>`
   - `pub fn toolbar() -> Div` (a horizontal flex row with a gap)
   - Colours come from `emaki_core::palette` (or the local `crate::color` helper, **read-only use**). Disabled styling is `pub fn disabled(el: Stateful<Div>) -> Stateful<Div>`, which lowers opacity and does not attach a handler.

## Patterns to imitate
- gpui element building in `crates/emaki-gpui/src/term_view.rs` (`div()`, `px`, `prelude::*`); button styling idea from `.mise/cache/cargo/registry/src/index.crates.io-1949cf8c6b5b557f/gpui-component-0.11.0/src/button` (reference only; do not copy).

## Pitfalls
- An empty placeholder module must compile without warnings. A `//!` doc line is enough; do not add `#![allow]`.
- Do not add `image` features. The workspace pin is `default-features = false`, and gpui's own features unify.
- If `Cargo.lock` ends up with two `image` versions, the pin is wrong. Fix it to the version gpui resolves, and record the change.

## Tests (input → expected)
- No unit tests are needed for placeholders. `widgets` is display-bound; compile-checking is enough.

## Verification (each must exit 0)
- `mise run check-gpui` → compiles with the new tree.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/lib.rs crates/emaki-gpui/src/kit/*.rs` → no diff (blocking).
- `mise x -- taplo fmt --check Cargo.toml crates/emaki-gpui/Cargo.toml` → clean (blocking; this plan is the only wave-1 owner of these files).
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → **advisory**. It blocks only on diagnostics in this plan's own writePaths. Diagnostics in other files (for example plan 03's `rich_view.rs` arm) are recorded in the Progress Log as sibling drift and are not edited. The serial post-wave gate (overview Execution Protocol item 8) enforces the crate-wide result.
- `grep -c 'name = "image"' Cargo.lock` → `1`.

## Done criteria
- All 14 kit files exist (`mod.rs` plus 13 modules). `widgets.rs` compiles with the pinned functions. The `image` pin is present with a single lock version. The progress log has hashes.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 1)
- **Trigger**: integration-review finding `SR1-P04-ORDER` (mid). The declaration order pinned in change 5 conflicts with rustfmt, and suppression attributes are forbidden (review comm-025784).
- **Decision**: rustfmt's alphabetical `pub mod` order in `crates/emaki-gpui/src/kit/mod.rs` **satisfies change 5**. Module declaration order has no semantic effect. The intent is that all 13 modules are declared, so later waves own disjoint files. `#[rustfmt::skip]` or any other suppression stays forbidden.
- **Remaining work (evidence only; no source change expected)**:
  1. Re-run this plan's verification on the current tree and save fresh logs under `tmp/gpui-port-20261130/gpui-port-04-gpui-kit-skeleton/`. They must be newer than the mod.rs mtime.
  2. Record current sha256 for every writePath in the Progress Log.
  3. Report status completed when all blocking gates pass.
- No change to writePaths.

## Progress Log
(worker appends here)

- 2026-11-30: Created all 14 kit files, implemented the four widget helpers, registered the module and pinned image 0.25.10 while retaining gpui-component. Source SHA-256 hashes: `tmp/gpui-port-20261130/gpui-port-04-gpui-kit-skeleton/source-sha256.txt`; per-edit preimages and intentions are alongside them.
- Moving shared tree: `mise run check-gpui`, scoped rustfmt, taplo, image version count and advisory GPUI clippy passed. An initial check encountered an absent sibling `stream` module; the final rerun passed after that module appeared. Logs are in the plan evidence directory. Serial post-wave verification and review remain downstream.
- `mise run verify` also passed on the moving shared tree: 25 tests passed; see `verify.log`.
- Review P04-TI-01: removed all module-level rustfmt skips, restoring traversal of all 14 kit files. `check-gpui` passes, but scoped rustfmt and `mise run verify` fail because rustfmt sorts the pinned declarations; the review explicitly forbids reordering. Resolution requires reconciling those instructions. Current hashes and complete logs: `tmp/gpui-port-20261130/gpui-port-04-gpui-kit-skeleton/ti01-*`.
