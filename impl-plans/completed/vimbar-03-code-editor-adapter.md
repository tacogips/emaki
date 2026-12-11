# vimbar-03-code-editor-adapter

- **planId**: `vimbar-03-code-editor-adapter`. **planPath**: `impl-plans/active/vimbar-03-code-editor-adapter.md`.
- **Wave**: 1. **dependsOn**: none.
- **Design**: `design-docs/specs/design-gpui-port.md` §3.7.3: "Adapter rules", "Shared event-producing path" and "Deterministic tests" items 1-5 (revision 2, accepted), plus baseline defects 1-4.
- **Progress log**: `impl-plans/progress/vimbar-03-code-editor-adapter.md`. **Evidence**: `tmp/vimbar-20261211/vimbar-03-code-editor-adapter/`.

## Intent & Context
`CodeEditorPart` (`crates/emaki-gpui/src/kit/code_editor.rs`, 759 lines including uncommitted user edits) has four problems:
- It routes keys with the stale `self.config.vim` (`key_down`, around :253-258).
- It drops Escape in Insert mode (`key_down_command` maps `EditCommand::Escape` to `None`).
- It inherits `accepts_text_input() == true`, so a macOS IME can consume Normal-mode keys before `key_down` runs.
- It has no Vim state event and no snapshot API.

This plan fixes all four in the adapter. The testable logic goes into a shared, display-free module that the GPUI methods wrap.

**Before the first edit**, log `shasum -a 256` of `crates/emaki-gpui/src/kit/input.rs` and of every file under `crates/emaki-pdf-gpui/src/`. Reconciliation uses these values to prove the files were not touched.

## Non-goals
- Do not edit `crates/emaki-gpui/src/kit/input.rs` (979 lines; `map_keystroke` stays as it is), `kit/mod.rs`, `emaki-core`, `app.rs`/`main.rs` or any other file.
- Do not revert, restructure or reformat the pre-existing uncommitted edits in `code_editor.rs`: `key_down_command`, the `stop_propagation` calls, `show_cursor`, and the existing tests `printable_keys_defer_to_ime_without_double_insertion` and `handled_edit_commands_remain_active_in_key_down`. Build on top of them.
- No `CodeEditorConfig::show_vim_status`, no status bar rendering in the part, no changes to `render`.
- Do not enable the `gpui` test-support feature or add dependencies.
- `format()`, the hop paths, `Cmd+J` and `Cmd+Enter` handling stay unchanged.

## Pinned contract (other plans and hosts rely on this)
- `CodeEditorEvent` gains the unit variant `VimStateChanged`, keeping the existing derives `Debug, Clone, PartialEq, Eq`.
- `impl CodeEditorPart`:
  - `pub fn set_vim_enabled(&mut self, enabled: bool, cx: &mut Context<Self>)`
  - `pub fn vim_snapshot(&self) -> Option<emaki_core::VimSnapshot>`, which delegates to `self.engine.vim_snapshot()`.
- `impl EntityInputHandler for CodeEditorPart` overrides the trait's existing `accepts_text_input` method. Use the exact signature from `gpui-pre 0.3.14`'s `EntityInputHandler`; confirm it with `mise run check-gpui`. It returns `dispatch::text_input_accepted(&self.engine)`.
- New child module `crates/emaki-gpui/src/kit/code_editor/dispatch.rs`, declared as `mod dispatch;` in `code_editor.rs`. All items are `pub(super)`:
  - `enum KeyDispatch { Ignored, Handled, Apply(EditCommand) }`
  - `fn text_input_accepted(engine: &EditorEngine) -> bool`, which is `engine.allows_text_input()`
  - `fn dispatch_key(_config: &CodeEditorConfig, engine: &mut EditorEngine, surface: &mut SurfaceState, key: &str, mods: KeyMods, emit: impl FnMut(CodeEditorEvent)) -> KeyDispatch`
  - `fn apply_engine_update<R>(engine: &mut EditorEngine, surface: &mut SurfaceState, f: impl FnOnce(&mut EditorEngine) -> R, emit: impl FnMut(CodeEditorEvent)) -> R`
  - `fn apply_vim_toggle(config: &mut CodeEditorConfig, engine: &mut EditorEngine, surface: &mut SurfaceState, enabled: bool, emit: impl FnMut(CodeEditorEvent))`
  - `fn accept_text(engine, surface, range: Option<Range<usize>>, text: &str, emit) -> bool`
  - `fn accept_marked_text(engine, surface, range: Option<Range<usize>>, text: &str, selection: Option<Range<usize>>, emit) -> bool`
  - private `fn vim_state(engine: &EditorEngine) -> (bool, Option<VimSnapshot>)`

  `dispatch.rs` calls the parent's private `key_down_command` and `format_engine` through `super::`; a child module may use its parent's private items. Leave both functions where they are.

## File-level changes
- `crates/emaki-gpui/src/kit/code_editor.rs`:
  - `key_down_command`: keep its 4-argument signature. Before calling `input::map_keystroke`, add: if `vim_enabled && !mods.cmd && (key == "escape" || (mods.ctrl && key == "["))`, return `Some(EditCommand::VimKey { key: "escape".into(), ctrl: false })`. With Vim off, Escape still maps to `None`.
  - `key_down`: after the hop, `Cmd+J` and `Cmd+Enter` blocks (unchanged), build `KeyMods` as today and call `dispatch::dispatch_key(&self.config, &mut self.engine, &mut self.surface, &key.key, mods, |e| cx.emit(e))`.
    - `Handled` -> `cx.notify()` and `cx.stop_propagation()`.
    - `Apply(EditCommand::Format)` -> `self.format(cx)` and `cx.stop_propagation()`.
    - `Apply(other)` -> the existing `input::apply_command_with_gpui_clipboard` + `Changed` + `notify` code, then `cx.stop_propagation()`.
    - `Ignored` -> return with no `stop_propagation`.
    - After this change, `key_down` must contain no reference to `self.config.vim`.
  - `update_engine`: the body becomes `dispatch::apply_engine_update(..)` followed by `cx.notify()`.
  - Add `set_vim_enabled` (`dispatch::apply_vim_toggle(&mut self.config, ..)` then `cx.notify()`) and `vim_snapshot`.
  - `replace_text_in_range` / `replace_and_mark_text_in_range`: call `dispatch::accept_text` / `dispatch::accept_marked_text` with `|e| cx.emit(e)`. On `true`, call `window.notify_text_input_changed(&self.focus)` and `cx.notify()`. The gate now lives in the shared function.
  - Add the `accepts_text_input` override.
  - Add `mod dispatch;` and `#[cfg(test)] mod vim_tests;`.
- `crates/emaki-gpui/src/kit/code_editor/dispatch.rs` (new) implements the rules below.
- `crates/emaki-gpui/src/kit/code_editor/vim_tests.rs` (new) holds the tests below.

## Rules each shared function must follow
- **`dispatch_key`**
  1. `route = key_down_command(key, mods, engine.vim_enabled(), engine.allows_text_input())`. Never read `_config.vim`. `None` -> `Ignored`.
  2. `VimKey { key, ctrl }`:
     - If `key == "escape"` and `engine.composition().is_some()`, return `Ignored` without emitting anything.
     - Otherwise take `before = vim_state` and `old = revision`, call `engine.handle_vim_key`, then `surface.invalidate()`. Emit `Changed { revision }` if the revision changed.
     - If the ex result is `("format", _)`, run `format_engine(engine, &mut emit)`. If it returns true, invalidate and emit `Changed` with the new revision.
     - Finally emit `VimStateChanged` if `vim_state(engine) != before`. Return `Handled`.
  3. Any other command -> `Apply(cmd)`, with no events.
- **`apply_engine_update`**: take `before` and `old`, run `f`, `surface.invalidate()`, emit `Changed` if the revision changed, then `VimStateChanged` if the Vim state changed. Return `f`'s result.
- **`apply_vim_toggle`**: take `before`, set `config.vim = enabled`, call `engine.set_vim_enabled(enabled)`, `surface.invalidate()`, then `VimStateChanged` if the state changed. **Never emit `Changed`**, even though the engine bumps its revision.
- **`accept_text` / `accept_marked_text`**: if `!text_input_accepted(engine)`, return `false` with no events. Otherwise call `input::replace_text_in_range_with_surface` / `input::replace_and_mark_text_in_range_with_surface`. On `true`, emit `Changed { revision }` and return `true`.
- **Event order**: every `Changed` from an action comes before its `VimStateChanged`.

## Patterns to imitate
- `code_editor.rs:format_engine(engine, emit)`: the emit-sink style for testable event production.
- The existing tests in `code_editor.rs` (`printable_keys_defer_to_ime_without_double_insertion`): pure tests driven through `EditorEngine` and `SurfaceState::default()`.

## Pitfalls
- In `key_down`, the `emit` closure borrows `cx` while `self.engine`, `self.surface` and `self.config` are borrowed field by field. Pass the fields, not `self`.
- `stop_propagation` must run for `Handled` and `Apply`, never for `Ignored`. Otherwise printable Insert-mode keys would stop reaching the platform text input, and the IME guard would block the IME's Escape.
- The core has no Replace-entry key, so Replace is covered only through `VimMode::allows_text_input`. Do not add one.
- `engine.set_vim_enabled` and `set_doc` bump the revision. That is why `update_engine` emits `Changed` for a toggle while `set_vim_enabled` does not. Keep both behaviours.
- Keep `code_editor.rs` well under 1000 lines. All new tests go in `vim_tests.rs`.

## Tests (`vim_tests.rs`; every test pushes into a `Vec<CodeEditorEvent>` sink and asserts the exact sequence)
1. **Runtime toggle with a stale config**: `"one\ntwo"`, `config = CodeEditorConfig::default()` (`vim == false`).
   1. `apply_engine_update(.., |e| e.set_vim_enabled(true), ..)` -> events `[Changed{..}, VimStateChanged]`, and `config.vim` is still `false`.
   2. `accept_text(None, "q")` -> `false`, the text is unchanged, no events.
   3. `dispatch_key(&config, "i", plain)` -> `Handled`, `[VimStateChanged]`, mode Insert.
   4. `dispatch_key("x")` -> `Ignored`, no events. Then `accept_text(None, "x")` -> `true`, `[Changed{..}]`, and the text is exactly `"xone\ntwo"`.
   5. `dispatch_key("escape")` -> `Handled`, `[VimStateChanged]`, mode Normal.
   6. `dispatch_key("d")` -> `[VimStateChanged]`.
   7. `dispatch_key("d")` -> `[Changed{..}, VimStateChanged]`, and the text is exactly `"two"`.
2. **Convenience toggle**:
   - `apply_vim_toggle(true)` on a non-Vim engine -> `[VimStateChanged]` (no `Changed`), and `config.vim == true`.
   - Repeating it -> no events.
   - `apply_vim_toggle(false)` -> `[VimStateChanged]`, and `text_input_accepted == true`.
3. **Gate**:
   - `text_input_accepted` is `false` in Normal, after `v` (Visual), and after `:` (prompt open). It is `true` after `i`.
   - `accept_marked_text` in Normal -> `false`, no events.
4. **IME guard**:
   - In Insert, `accept_marked_text(None, "か", None)` -> `true` and `engine.composition().is_some()`.
   - Then `dispatch_key("escape")` -> `Ignored`, no events, mode still Insert.
   - Then `input::unmark_text_with_surface`, and `dispatch_key("escape")` -> `Handled`, mode Normal.
5. **Mapping**:
   - `key_down_command("escape", plain, false, true) == None` (the existing assertion still holds).
   - `key_down_command("escape", plain, true, true)` and `key_down_command("[", ctrl, true, true)` both equal `Some(VimKey { key: "escape", ctrl: false })`.
   - `key_down_command("escape", cmd, true, true)` is not a Vim Escape.
6. **Plain Insert typing** through `accept_text` -> only `[Changed]`, never `VimStateChanged`.

## Verification (each exit 0; full logs under the evidence directory)
1. `mise exec -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/code_editor.rs crates/emaki-gpui/src/kit/code_editor/dispatch.rs crates/emaki-gpui/src/kit/code_editor/vim_tests.rs` shows no diff.
2. `mise run check-gpui` exits 0.
3. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo nextest run -p emaki-gpui -E 'test(code_editor)'`: all pass, including the existing code_editor tests and the new `vim_tests`.
4. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo clippy -p emaki-gpui --all-targets -- -D warnings`: blocking for diagnostics in this plan's files, advisory otherwise (log sibling drift).
5. `grep -n "config.vim" crates/emaki-gpui/src/kit/code_editor.rs crates/emaki-gpui/src/kit/code_editor/dispatch.rs` shows only the `EditorEngine::new` initialisation and `apply_vim_toggle`'s assignment. `key_down` and `dispatch_key` never read it.
6. `shasum -a 256 crates/emaki-gpui/src/kit/input.rs` equals the value logged at start.
7. `wc -l` on all three files: each is below 1000.

## Done criteria
- The pinned contract compiles. Tests 1-6 pass. input.rs is unchanged. Pre-existing tests still pass.
- No `.unwrap()`/`.expect()` was added outside `#[cfg(test)]`.
- The progress log has the intent snapshot, hashes, and command/exit/log entries.

## Amendment 2026-12-11 (blocked-wave-scope-or-contract, round 1)
- **Blocker.** In wave 1 the worker stopped before editing anything. It read `runtimeVariables.workflowInput.executionMode = "feature-development"` as conflicting with Step 6's "full issue-resolution mode" prerequisite. No file was changed (`changedFiles: []`, checkpoint `a75af3f`).
- **Decision: additive mode-authority readback rule** (`vimbar-00-overview.md` protocol item 11). There is no redesign and no change to scope, ownership or verification.
  - **The Step 6 mode prerequisite is decided only by the workflow mode.** Read `runtimeVariables.workflowMode` and the manifest `workflowMode` (`impl-plans/active/vimbar-20261211-dispatch.json`). Both are `"issue-resolution"`. Also read `planning_only`, which is `false` in the Step 5 output that accepted these plans.
  - **`workflowInput.executionMode = "feature-development"` is not a workflow mode.** It classifies the change being resolved and does not restrict implementation. The same input's `requestedBehavior` §1-§2 explicitly asks for the `CodeEditorPart` code changes and the tests.
  - The resume criterion "executionMode set to issue-resolution" is not needed. The workflow mode already is `issue-resolution`, and `executionMode` stays `feature-development` by design of the workflow input. Implement this plan as written above.
- **When to stop instead.** Stop only if a *different* field explicitly forbids implementation: `workflowMode` is not `issue-resolution`, `planning_only` is `true`, or an explicit design-only/review-only flag is set. Record that field's name and value as the blocker evidence.
- **Progress log.** Before the intent snapshot, log the three values: `workflowMode`, `planning_only` and `workflowInput.executionMode`.

## Implementation progress (2026-12-11)
- Adapter, shared dispatch and six display-free regression tests implemented; focused nextest: 12 passed, 0 failed. Formatting, GPUI check and package clippy passed. Protected input and PDF source hashes matched. Evidence and command logs: `tmp/vimbar-20261211/vimbar-03-code-editor-adapter/`.
- Package checks passed on the shared tree. Hash-bound evidence: `tmp/vimbar-20261211/vimbar-03-code-editor-adapter/verification-hash.log`; its SHA-256 is recorded in the plan-local progress log. Independent reviews and serial workspace verification remain downstream.
