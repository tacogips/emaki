# vimbar-05-demo-vim-host

- **planId**: `vimbar-05-demo-vim-host`. **planPath**: `impl-plans/active/vimbar-05-demo-vim-host.md`.
- **Wave**: 3. **dependsOn**: `vimbar-03-code-editor-adapter`, `vimbar-04-vim-status-widget`.
- **Design**: `design-docs/specs/design-gpui-port.md` §3.7.3, "Demo host for the native check" and "Native macOS check".
- **Progress log**: `impl-plans/progress/vimbar-05-demo-vim-host.md`. **Evidence**: `tmp/vimbar-20261211/vimbar-05-demo-vim-host/`.

## Intent & Context
The macOS IME routing fix (`accepts_text_input`) and the composition Escape guard can only be confirmed natively. The demo binary (`crates/emaki-gpui/src/main.rs` with clap `Cli`, and `crates/emaki-gpui/src/app.rs:EmakiWorkspace::new`, 524 lines) has no way to enable Vim at runtime. This plan adds a `--vim` flag. The flag enables Vim **after** construction through `update_engine`, the original defect path, which leaves `config.vim == false`. It also shows `vim_status_bar` under the Code pane, which serves as the reference host composition.

## Non-goals
- Do not change any `kit/` file, `emaki-core`, the strip config or other panes.
- No runtime toggle button or keybinding: the flag is enough.
- Do not call `CodeEditorPart::set_vim_enabled` for `--vim`; it would sync the config and stop exercising the stale-config path.
- No new dependencies.

## File-level changes
- `crates/emaki-gpui/src/main.rs`:
  - `Cli` gains `#[arg(long)] vim: bool`, with the doc comment `/// Enable Vim modal editing in the code editor pane after start-up (runtime toggle path).`
  - Destructure it and pass it to `EmakiWorkspace::new` as a new trailing `vim: bool` parameter, placed before `window`.
- `crates/emaki-gpui/src/app.rs`:
  - `EmakiWorkspace::new` takes `vim: bool`. After the `editor` entity is created (around :190), if `vim`, run `editor.update(cx, |part, cx| { part.update_engine(|e| e.set_vim_enabled(true), cx); })`. Add a one-line comment saying this intentionally leaves `config.vim` stale.
  - New private `struct VimEditorPane { editor: Entity<CodeEditorPart>, theme: VimStatusTheme, _subscription: Subscription }`, built with `cx.new` like `doc_pane`/`ReaderPane`.
    - Its constructor subscribes with `cx.subscribe(&editor, ..)` and calls `cx.notify()` on `CodeEditorEvent::VimStateChanged` only.
    - Its `Render` is a `flex_col` `size_full` column: the editor in a `flex_1 min_h_0` child, then `vim_status_bar(&snap, self.theme)` only when `self.editor.read(cx).vim_snapshot()` is `Some(snap)`.
  - The Code pane's `StripPaneEntry.view` becomes the `VimEditorPane` entity instead of `editor.into()`. Any other use of `editor` (for example subscriptions or lasso) keeps referring to the `CodeEditorPart` entity.
  - Imports: `CodeEditorEvent`, `VimStatusTheme` and `vim_status_bar` from `emaki_gpui::kit` (or the crate-root re-exports), and `Subscription` from gpui if it is not already imported.

## Patterns to imitate
- `crates/emaki-gpui/src/app.rs:ReaderPane` and `lasso_pane!` (`DocumentPane`): wrapper pane entities around a part.
- `crates/emaki-gpui/src/app.rs` `cx.subscribe(&stream, ..)` (around :454): the subscription style.

## Pitfalls
- Without `--vim`, the behaviour is unchanged. The bar is hidden because `vim_snapshot()` is `None`, and the editor fills the pane.
- Clicking the editor still focuses it: `CodeEditorPart::mouse_down` calls `window.focus`. Do not add focus handling to the wrapper.
- Keep `app.rs` under 1000 lines. Do not edit `--focus` handling or the other panes.
- No `.unwrap()`/`.expect()` added. `main.rs`'s existing `.expect` on `open_window` stays.

## Tests
There is no pure logic, so there are no unit tests. Compilation, clippy, the build and the native check are the evidence.

## Verification (each exit 0 unless stated; full logs under the evidence directory)
1. `mise exec -- rustfmt --edition 2024 --check crates/emaki-gpui/src/main.rs crates/emaki-gpui/src/app.rs` shows no diff.
2. `mise run check-gpui` exits 0.
3. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo clippy -p emaki-gpui --all-targets -- -D warnings` exits 0. At wave 3 every sibling has landed, so this check is blocking.
4. `mise run build` exits 0.
5. `mise exec -- env RUSTC_WRAPPER="" CARGO_TERM_QUIET=true cargo run -p emaki-gpui -- --help` lists `--vim`. Log the output.
6. **Native macOS check (manual).** Needs a desktop session. Run the built demo with `--vim`, click into the Code pane, and select a Japanese IME input source with no marked text:
   1. Press `i`: the mode is Insert, no `i` is inserted, and the bar shows `-- INSERT --`.
   2. Compose and commit with the IME: the text arrives once.
   3. Start a composition and press Escape: the composition is cancelled and the mode stays Insert. Press Escape again: the mode is Normal.
   4. Type `2g`: the bar shows `2g`. Type `g`: it clears and the caret goes to line 1.
   5. Repeat step 1 with an ASCII input source.

   Record each step's result. If no GUI session is available, write "native check NOT RUN" with the reason. It is never a pass.

## Done criteria
- `--vim` exists and the demo builds. The bar is wired through `VimStateChanged`.
- Only `main.rs` and `app.rs` changed, and both are under 1000 lines.
- The native check is recorded as run (with per-step results) or as NOT RUN.
- The progress log has the intent snapshot, hashes, and command/exit/log entries.

## Implementation progress (2026-12-11)
- Implemented the runtime `--vim` path and event-driven host status bar; source files are below 1000 lines.
- Required compilation, clippy, build, help and formatting checks passed; workspace verification passed 380 tests. See `impl-plans/progress/vimbar-05-demo-vim-host.md` for evidence.
- Native macOS IME check: NOT RUN (no interactive desktop and Japanese input-source session available to this worker). Formal reviews remain downstream.
