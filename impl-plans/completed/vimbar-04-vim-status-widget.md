# vimbar-04-vim-status-widget

- **planId**: `vimbar-04-vim-status-widget`. **planPath**: `impl-plans/active/vimbar-04-vim-status-widget.md`.
- **Wave**: 2. **dependsOn**: `vimbar-01-core-pending-display`. The live `2g` test needs C1.
- **Design**: `design-docs/specs/design-gpui-port.md` §3.7.3, "Status bar" and "Deterministic tests" item 6. `design-docs/user-qa/gpui-port-qa.md` Q2: the status bar is composed by the host (accepted).
- **Progress log**: `impl-plans/progress/vimbar-04-vim-status-widget.md`. **Evidence**: `tmp/vimbar-20261211/vimbar-04-vim-status-widget/`.

## Intent & Context
Any `emaki-gpui` host, including `bukko`, should be able to render a single-line Vim status bar from `emaki_core::VimSnapshot`. The snapshot has these fields:
- `mode`
- `label: &'static str`, one of `NORMAL`, `INSERT`, `VISUAL`, `V-LINE`, `REPLACE` or `OP-PENDING`
- `pending: String`
- `prompt: Option<(PromptKind, String)>`, where `PromptKind::prefix()` is `:`, `/` or `?`
- `message: Option<String>`
- `cursor_shape`

All of these are defined in `crates/emaki-core/src/vim.rs` and re-exported at `crates/emaki-core/src/lib.rs:58`. The widget is a stateless function. The host places it under the editor and re-renders when it receives `CodeEditorEvent::VimStateChanged` (plan 03).

## Non-goals
- No `CodeEditorConfig::show_vim_status` and no changes to `CodeEditorPart`.
- No per-mode colour scheme beyond the theme fields below. No icons, no click handling.
- Do not edit `crates/emaki-gpui/src/lib.rs`. It already has `pub use kit::*;`, so `kit` exports reach the crate root.
- Do not edit any other file.

## Pinned contract (plan 05 and hosts use it)
- `#[derive(Debug, Clone, Copy)] pub struct VimStatusTheme { pub background: Hsla, pub border: Hsla, pub text: Hsla, pub badge_bg: Hsla, pub badge_text: Hsla, pub message_text: Hsla, pub pending_text: Hsla }`, with `impl Default` giving a neutral dark palette.
- `#[derive(Debug, Clone, PartialEq, Eq)] pub struct VimStatusLine { pub left: String, pub message: Option<String>, pub pending: Option<String> }`
- `pub fn vim_status_line(snapshot: &VimSnapshot) -> VimStatusLine`
  - If `snapshot.prompt` is `Some((kind, text))`, `left` is `kind.prefix()` followed by `text`, for example `:wq` or `/foo`.
  - Otherwise `left` is `format!("-- {} --", snapshot.label)`.
  - `message` is `Some` only when it is non-empty. `pending` is `Some` only when it is non-empty.
- `pub fn vim_status_bar(snapshot: &VimSnapshot, theme: VimStatusTheme) -> Div`
  - One row: `w_full`, `flex_none`, `flex_row`, `items_center`, a horizontal gap, a top border in `theme.border`, and a `theme.background` fill.
  - The left element is a badge (`badge_bg`/`badge_text`) for a mode, or plain `theme.text` for a prompt.
  - The middle element is `flex_1`, `overflow_hidden`, single line, and shows `message` in `message_text`.
  - The right element is `pending` in `pending_text`.
  - It is built only from `vim_status_line`'s output; there is no formatting logic in the render code.
- `crates/emaki-gpui/src/kit/mod.rs` adds `pub mod vim_status;` and `pub use vim_status::{VimStatusLine, VimStatusTheme, vim_status_bar, vim_status_line};`, each in alphabetical position, following the existing style.

## File-level changes
- `crates/emaki-gpui/src/kit/vim_status.rs` (new): a module doc, the items above, and a `#[cfg(test)] mod tests`.
- `crates/emaki-gpui/src/kit/mod.rs`: only the two lines above. The file has pre-existing uncommitted edits (`icon_button`, `list_nav` modules and exports) that must be preserved byte for byte.

## Patterns to imitate
- `crates/emaki-gpui/src/kit/icon_button.rs:IconTheme`: a `Hsla` theme struct with `Default`, and `div()`-based styling.
- `crates/emaki-gpui/src/kit/widgets` (`toolbar`): row styling with gpui `div()` builders.

## Pitfalls
- Read `snapshot.label` (`&'static str`). Do not re-derive it from the mode with your own mapping.
- An empty `message` (`Some("")`) or empty `pending` must give `None`, so the bar shows no empty segment.
- Do not use `.unwrap()`/`.expect()` in the widget.
- Snapshots in the tests must come from a **live** `EditorEngine` (`crates/emaki-core/src/editor.rs`, `EditorConfig { vim_enabled: true, .. }`, `handle_vim_key`, `vim_snapshot()`), not from struct literals. The only exception is the empty-string case, which needs a crafted snapshot.

## Tests (`vim_status.rs` `mod tests`; test names contain `vim_status`) (situation -> expected `vim_status_line`)
- Fresh Vim engine -> `left == "-- NORMAL --"`, `message == None`, `pending == None`.
- After `i` -> `"-- INSERT --"`. After `v` from Normal -> `"-- VISUAL --"`. After `V` -> `"-- V-LINE --"`. After `d` -> `"-- OP-PENDING --"` with `pending == Some("d")`.
- `:`, `w`, `q` -> `left == ":wq"`. `/`, `f`, `o`, `o` -> `left == "/foo"`.
- **Live `2g`**: `2`, `g` -> `pending == Some("2g")` and `left == "-- NORMAL --"`. This depends on plan 01.
- A failed search (`/`, `z`, `z`, `z`, `enter` on a document without `zzz`) -> `message == Some(..)` containing `Pattern not found`.
- A crafted snapshot (clone of a live one with `message = Some(String::new())` and `pending = String::new()`) -> both `None`.
- `vim_status_bar(&snap, VimStatusTheme::default())` builds without panicking, for both a mode snapshot and a prompt snapshot.

## Verification (each exit 0; full logs under the evidence directory)
1. `mise exec -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/vim_status.rs crates/emaki-gpui/src/kit/mod.rs` shows no diff. If `mod.rs` shows a diff only in pre-existing lines, log it as drift and do not reformat it.
2. `mise run check-gpui` exits 0.
3. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo nextest run -p emaki-gpui -E 'test(vim_status)'`: all pass, at least 7 tests.
4. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo clippy -p emaki-gpui --all-targets -- -D warnings`: blocking for this plan's files.
5. `git diff -- crates/emaki-gpui/src/kit/mod.rs` compared with the pre-edit diff (logged) shows exactly the two added lines.
6. `wc -l crates/emaki-gpui/src/kit/vim_status.rs` is below 1000.

## Done criteria
- The pinned items are exported. Check with `grep -n "vim_status" crates/emaki-gpui/src/kit/mod.rs`: 2 lines.
- The tests pass, including the live `2g`.
- The progress log has the intent snapshot, hashes, and command/exit/log entries.

## Implementation progress 2026-12-11
- [x] Implemented and exported the pinned stateless status formatter and widget.
- [x] Live-engine formatting tests and mode/prompt widget construction pass; scoped GPUI checks pass.
- [x] Preserved pre-existing `mod.rs` content with exactly two additions. Evidence and hashes are in the plan-local progress log.
- [x] Independent review and final integration verification passed (integration review comm-000075; `mise run verify` exit 0, 380/380).
- [x] VIMBAR-INT-04-EVIDENCE: `tmp/vimbar-20261211/vimbar-04-vim-status-widget/verification-hash.log` sha256 `c9fccd64cf323913f4af8c39f80ceb7ef8cef43796a0eedfe1c21e0866428ce3` records four passing checks and source hashes.
