# Code pane key dispatch correspondence

This file maps the Rust Code editor key dispatch onto the workspace host. It records behavior only and states no reviewer verdict.

The production entry point is `sw.host_key`. It reaches `code_key` in `events.odin`, which sends Command chords to `code_shortcut`, Control chords to `code_readline` in `code_input.odin`, and Vim keys to `vim_route.dispatch_key`. Text events reach `code_modal` or `engine_insert_text`. Formatting runs in `code_format`.

## Rust to Odin mapping

| Rust behavior | Odin owner | Test through `host_key` |
| --- | --- | --- |
| `map_keystroke` Command chords select all, copy, cut, paste, undo and redo | `code_shortcut` | `code_focused_commands`, `code_clipboard_transactions` |
| Ctrl-A, E, F, B, P, N, H, D move or delete, with Shift extending | `code_readline`, `readline.command` | `code_readline_commands` |
| Ctrl-K kills to line end and joins the next line at a line end | `readline.deletion` kill-end | `code_readline_commands` |
| Ctrl-U kills to line start | `readline.deletion` kill-start | `code_readline_commands` |
| Ctrl-W deletes the selection or the previous word | `readline.deletion` delete-word | `code_readline_commands` |
| Readline keys yield to Vim outside Insert mode | `code_key` gate on `engine_allows_text_input` | `code_readline_vim_precedence` |
| Command-Shift-F formats once, with one undo entry and no entry when unchanged | `code_format` | `code_format_undo`, `code_format_languages` |
| Invalid JSON leaves text, revision and selection unchanged and reports a diagnostic | `code_format`, `code_format_note` | `code_format_invalid_json` |
| Ex `:format` formats and rejects arguments | `code_modal` with `allow_format` | `code_vim_format` |
| Modal text gate and Ctrl-[ mapping | `code_key` gate on `engine_allows_text_input` | `code_readline_vim_precedence` |
| Ex prompt text stays out of the document | `code_modal` | `code_vim_format` |
| Escape and Command-Escape decoding | `vim_route.decide` | `odin/mac/vim_route/route_test.odin` through `test:vim-route` |
| Modal gating and dd as one undo entry | `vim_route.dispatch_key`, engine | `tests/editor_integration/vim_test.odin` and `odin/editor/vim_binding_test.odin` |
| A marked composition receives the first Escape | `vim_route.decide` | `odin/mac/vim_route/route_test.odin` |
| Read-only denies edits and still consumes the shortcut | `code_shortcut`, `code_format` | `code_clipboard_transactions`, `code_format_undo` |

## Retired framework details

The Rust `CodeEditorEvent` stream carried `Changed`, `VimStateChanged` and `FormatDiagnostic` through GPUI. The host replaces it with the `Reply.damage` flag and the header note from `code_format_note`. The order of the two notifications on a runtime toggle has no Odin observer, so the new test checks the resulting mode, the text gate, the revision and the text instead.

## Open behavior

Command-J starts a word hop and Command-Enter emits `Submitted` in the Rust `key_down`. `code_shortcut` returns unhandled for both and the host has no Submitted callback. The first missing user-facing operation is Command-J hop jump in the Code pane.
