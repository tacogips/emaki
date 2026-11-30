# gpui-port-01-core-file-splits

- **planId**: `gpui-port-01-core-file-splits` · **planPath**: `impl-plans/active/gpui-port-01-core-file-splits.md`
- **Wave**: 1 · **dependsOn**: none
- **Design**: `design-docs/specs/design-gpui-port.md` §3.11 (file-size rule), §3.2 (visible-first highlighting convergence test)
- **Protocol**: follow "Execution Protocol" in `impl-plans/active/gpui-port-00-overview.md`.

## Intent & Context
`crates/emaki-core/src/highlight.rs` is 979 lines and `crates/emaki-core/src/vim.rs` is 868, both near the 1000-line cap (AGENTS.md rule 7). Later plans (06 parity fixes) may edit them. Split both by feature into submodules **without changing behaviour or public paths**. Also add the §3.2 convergence test, which shows that visible-first highlighting converges to full tokenisation after offscreen edits.

## Non-goals
- No behaviour changes to tokenisers, the Vim state machine or the highlighter algorithm. If the convergence test fails, record it as a blocker in the progress log instead of rewriting the algorithm. (Plan 06 owns later parity fixes.)
- No new languages, no Tree-sitter, no edits to `lib.rs` or any other module.

## File-level changes
1. `crates/emaki-core/src/highlight.rs`: keep it as the module root. It keeps `LineToken`, `TokenSpan`, `LanguageId`, `TokenizerState`, `tokenize_line`, `start_state` and `IncrementalHighlighter`, and declares private submodules `mod json; mod rust; mod typescript; mod markdown;`.
2. New `crates/emaki-core/src/highlight/json.rs` (`tokenize_json_line`, `match_json_literal`, `match_json_number`), `highlight/rust.rs` (`tokenize_rust_line`, `is_rust_keyword`, `is_rust_primitive_type`), `highlight/typescript.rs` (`tokenize_ts_line`), `highlight/markdown.rs` (`tokenize_markdown_line`). Use `pub(super)` visibility. Move the existing per-language unit tests next to their tokeniser, or keep them in the root `mod tests`.
3. `crates/emaki-core/src/vim.rs`: keep it as the root with the public types (`VimMode`, `CursorShape`, `PromptKind`, `VimSnapshot`, `VimEffect`, `clamp_normal_col`, `VimController`). Move the word-motion helpers (`is_word_char`, `next_word_start`, `prev_word_start`, `next_word_end`) to `crates/emaki-core/src/vim/motions.rs` (`pub(super)`). If the root is still over 800 lines, move large private `impl VimController` blocks (for example operator handling) into `vim/operators.rs` as a separate `impl` block.
4. Add a test `highlight_converges_after_offscreen_edit` (in `highlight.rs` tests or `highlight/tests.rs`).

## Patterns to imitate
- Existing private-function layout in `crates/emaki-core/src/highlight.rs:tokenize_rust_line`; root re-export style in `crates/emaki-core/src/lib.rs`.

## Pitfalls
- Public paths `emaki_core::highlight::*` and `emaki_core::vim::*`, plus the re-exports in `lib.rs`, must keep compiling unchanged. Do not touch `lib.rs`.
- Move code verbatim (cut/paste), adjusting only visibility and `use` lines. Do not "clean up" logic.
- Do not use a `mod.rs` + directory layout that requires deleting `highlight.rs`. Keep the `highlight.rs` + `highlight/` layout.

## Tests (input → expected)
- Rust doc of 300 lines, small `max_lines_per_frame` (e.g. 16). Viewport lines 200..230: call `tokens_for_lines`; insert `/*` at line 10 through `Document` edit + `invalidate_from`; loop `catch_up` + `tokens_for_lines(200,230)` until not approximate → tokens equal a full tokenisation from line 0 (all lines inside a block comment). Then remove `/*` → converges back to the original tokens.
- Scroll jump: fresh highlighter, request lines 250..260 directly → the first result may be approximate; after `catch_up` loops it equals full tokenisation.
- All existing highlight and vim tests still pass unchanged.

## Verification (each must exit 0)
- `mise run check` → compiles.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-core/src/highlight.rs crates/emaki-core/src/highlight/*.rs crates/emaki-core/src/vim.rs crates/emaki-core/src/vim/*.rs` → no diff (blocking).
- `mise x -- cargo nextest run -p emaki-core -E 'test(/highlight|vim/)'` → all highlight and vim tests pass, including the new convergence test (blocking).
- `mise run clippy-core` → **advisory**. It blocks only on diagnostics in this plan's own writePaths. Diagnostics in sibling files are recorded as sibling drift and are not edited. The serial post-wave gate (overview Execution Protocol item 8) enforces the crate-wide `verify:fast`.
- `wc -l crates/emaki-core/src/highlight.rs crates/emaki-core/src/highlight/*.rs crates/emaki-core/src/vim.rs crates/emaki-core/src/vim/*.rs` → every file < 1000 lines; the roots are ideally < 600.

## Done criteria
- All the above commands pass. The `git diff` for `lib.rs` is empty. The progress log records file hashes and the convergence test result.

## Progress Log
(worker appends here)
