# gpui-port-11-code-editor-part

- **planId**: `gpui-port-11-code-editor-part` · **planPath**: `impl-plans/active/gpui-port-11-code-editor-part.md`
- **Wave**: 2 (continuation session-995) · **dependsOn**: `gpui-port-07-gpui-text-foundation` (accepted dependency: `gpui-port-01-core-file-splits`). Use the A1 caller loop exactly as pinned in plan 07 (`catch_up_highlight()` returns true when done; re-request visible tokens after it makes progress).
- **Design**: §3.1 (single state owner; Format/Vim edits keep undo = spike a), §3.2 (highlighting), §3.4 (format contract), §3.7 row `CodeEditorPart`, §3.7.1 (`LassoSurface` implementation).

## Intent & Context
Implement `kit::code_editor::CodeEditorPart`, an interactive code editor built on `TextElement` and the `kit::input` glue (plan 07), with `EditorEngine` as the only state owner. It includes Vim (`VimController` through `EditorEngine::handle_vim_key`), the Hop label overlay (`HopSession`), and undoable Format (`Cmd+Shift+F` / `:format`).

## Non-goals
- No Tree-sitter, LSP, folding UI or multi-cursor. No core edits; if an API is missing, log a blocker. No lasso overlay attachment (plan 15 wires it in the demo).

## Pinned contract
- `pub struct CodeEditorConfig { pub language: LanguageId, pub vim: bool, pub line_numbers: bool, pub read_only: bool, pub wrap: bool }` (`Default`).
- `pub struct CodeEditorPart`: implements `Render + Focusable + EventEmitter<CodeEditorEvent> + EntityInputHandler + TextHost + LassoSurface`.
- `pub fn new(text: impl Into<String>, config: CodeEditorConfig, window: &mut Window, cx: &mut Context<Self>) -> Self`
- `pub fn engine(&self) -> &EditorEngine`, `pub fn update_engine<R>(&mut self, f: impl FnOnce(&mut EditorEngine) -> R, cx: &mut Context<Self>) -> R`. The latter calls `SurfaceState::invalidate` and `cx.notify()`.
- `pub fn text(&self) -> String`, `pub fn set_text(&mut self, text, cx)`
- `pub fn format(&mut self, cx) -> bool`: `emaki_core::format::format_document` applied as **one** undoable edit through `apply_edit(.., record_history = true)`. Invalid JSON → unchanged plus a diagnostic event.
- `pub enum CodeEditorEvent { Changed { revision: u64 }, Submitted, FormatDiagnostic(String) }`. `Submitted` (`Cmd+Enter`) is used by `StreamComposer` (plan 14).
- `LassoSurface` implementation:
  - `block_of(line)` = `(line as u64, line_start_byte)`, so each line is a block (design §3.6 uses `LineOrStatement` granularity for code).
  - `block_text(id, rev)` returns the line text only if `surface.is_current(rev, live_inputs)`.

## File-level changes
- `crates/emaki-gpui/src/kit/code_editor.rs` (split to `kit/code_editor/hop_overlay.rs` if it nears 1000 lines).

## Patterns to imitate
- Current behaviour reference: `crates/emaki-gpui/src/app.rs` Code mode (format, Hop key flow) for UX parity. Do not copy its `gpui_component` usage.
- `gpui-base-0.11.0/src/input/editor/mod.rs` and Zed gutter/cursor (approach only; cite in module docs).

## Pitfalls
- Every mutation path (typing, IME commit, paste, Vim operators, Hop jump, Format, undo/redo) goes through `EditorEngine` and calls `invalidate()` synchronously before returning.
- Format must be a single history entry: undo once restores the exact pre-format text.
- Vim normal mode must not insert text; use `EditorEngine::allows_text_input`.
- Two instances must not share state (spike d). No statics or globals.

## Tests (pure, via `EditorEngine` helpers driven by the part's command layer; no window needed) (input → expected)
- `{"a":1}` → format → pretty JSON. Undo once → original (spike a: Format).
- Vim `dd` on a 3-line doc, then undo → restored (spike a: Vim).
- Invalid JSON `1 2` → text unchanged, `FormatDiagnostic` emitted.
- `block_text` with a stale revision → `None`.

## Verification (each must exit 0)
- `mise run check-gpui`
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::code_editor/)'`
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/code_editor.rs` (plus any `kit/code_editor/*.rs`) → no diff (blocking).
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → **advisory**. It blocks only on diagnostics in this plan's own writePaths. Other files' diagnostics are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide result.

## Done criteria
- Pinned API present. Tests pass. No `gpui_component` import. The progress log has hashes and references.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 1)
- **Blocker resolved**: design §3.4 says invalid JSON must be returned unchanged with a diagnostic. `format::format_document` returns only `String`, and the strict parser in `rich/json.rs` is `pub(super)` inside an accepted plan's frozen module. The "no core edits" non-goal is narrowed to the single additive edit below. `crates/emaki-core/src/format.rs` is added to this plan's `sharedPaths`. Plan 06 now `dependsOn` this plan, so no other plan edits `format.rs` in the same wave.
- **Additive core contract** in `crates/emaki-core/src/format.rs`. This is Rust-only: tested, not proved.
  - `#[derive(Debug, Clone, PartialEq, Eq)] pub struct FormatDiagnostic { pub message: String, pub offset: usize }`. `offset` is the UTF-8 byte offset of the first error.
  - `pub fn format_document_checked(lang: LanguageId, text: &str) -> Result<String, FormatDiagnostic>`. For `LanguageId::Json`, run a private strict validator first. On `Err`, return the diagnostic and do not format. On `Ok`, return `format_document(lang, text)`. Every other language returns `Ok(format_document(lang, text))`.
  - The private `fn validate_json_strict(text: &str) -> Result<(), FormatDiagnostic>` is an allocation-light recursive-descent check of RFC 8259 syntax. It accepts surrounding whitespace and exactly one value, and rejects trailing input (`1 2`), trailing commas, unterminated strings, bad escapes and bare words other than `true`, `false` and `null`. Imitate the structure of `crates/emaki-core/src/rich/json.rs:Parser` (read only; **do not edit or widen** `rich/json.rs`, which belongs to accepted plan 03). Do not build a `Value`.
  - **Invariants**: `format_document` and `format_json` keep their exact signatures and behaviour. Do not edit `crates/emaki-core/src/lib.rs` (plan 15 owns re-exports), so call the function as `emaki_core::format::format_document_checked`. Lean is unaffected: `proofs/Emaki/Format.lean` states `PreservesSemantics` over an abstract `parse : List Char → Option AST`, and this API is the Rust analogue of `parse = none → unchanged`. Record "tested, not proved" in the module doc.
- **`CodeEditorPart::format`** calls `format_document_checked(engine.language(), text)`. On `Err(d)` it emits `CodeEditorEvent::FormatDiagnostic(d.message)` (the pinned `String` payload is unchanged) and makes no edit and no history entry, then returns `false`. On `Ok(s)`: if `s == text` it returns `false` with no history entry; otherwise it applies one `apply_edit(.., record_history = true)` and returns `true`.
- **Added core tests** in `format.rs`, run with `cargo nextest -E 'test(/format/)'`:
  - `format_document_checked(Json, "1 2")` → `Err` with offset 2.
  - `"{\"a\":1,}"` → `Err`.
  - `"\"abc"` → `Err`.
  - `" {\"a\":[1,true,null,\"x\\n\"]} "` → `Ok` equal to `format_json` of the same input.
  - `(Rust, "fn a(){}\n")` → `Ok(format_document(Rust, ..))`.
  - An existing `format_json` test still passes unchanged.
- **Verification** (each must exit 0; logs go under `tmp/gpui-port-20261130/gpui-port-11-code-editor-part/amend1-*.log`):
  - `mise run check`
  - `mise x -- cargo nextest run -p emaki-core -E 'test(/format/)'` (≥ 5 new tests pass)
  - `mise run check-gpui`
  - `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::code_editor/)'`
  - `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/code_editor.rs crates/emaki-core/src/format.rs`
  - `git diff -- crates/emaki-core/src/format.rs` shows additions only: no removed or changed lines in existing functions.
- **Cargo output**: the mise cargo tasks write the shared generated cache `target/` (owned as an artifactRoot by plan 08 in this run). Write it only through those mise tasks. Never set `CARGO_TARGET_DIR` and never edit files inside `target/`.

## Progress Log
(worker appends here)

- 2026-11-30 Step 6: blocked before implementation. Design §3.4 requires strict JSON validation and a diagnostic (including `1 2`), but `format_document` returns only `String` and the strict parser in `rich/json.rs` is private. This plan forbids core edits; an approved public core validation/diagnostic API or an accepted plan amendment is needed before implementation can satisfy the contract. Evidence: `tmp/gpui-port-20261130/gpui-port-11-code-editor-part/api-boundary.log` and `pre-hashes.txt`. No editor source was changed; required verification remains pending.
