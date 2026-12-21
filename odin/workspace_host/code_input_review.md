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

## Hop and submit mapping

The Rust `key_down` gives a live Hop session precedence, then starts a word hop on Command-J and emits `Submitted` on Command-Enter. `code_hop.odin` binds the existing `hop.Session` with the Rust label policy to the Code engine. It adds no scanner or label model. The session generation is the engine revision and the scan rows come from `engine_visible_lines`.

| Rust behavior | Odin owner | Test |
| --- | --- | --- |
| Command-J starts a word hop from the selection head over the visible rows | `code_hop_key`, `code_hop_start` | `code_hop_select_cancel_and_repeat` |
| A label key jumps and collapses the selection with no edit or revision change | `code_hop_text`, `code_hop_result` | `code_hop_select_cancel_and_repeat` |
| Escape cancels without moving | `code_hop_key` | `code_hop_select_cancel_and_repeat`, `code_hop_precedes_vim` |
| A key outside the labels cancels and is consumed | `code_hop_text` | `code_hop_select_cancel_and_repeat` |
| An edit after the start makes the next key cancel as stale | `code_hop_text` | `code_hop_stale_invalid_and_trivial` |
| An invalid scalar cancels and is consumed | `code_hop_text` | `code_hop_stale_invalid_and_trivial` |
| One target jumps at once and no target cancels at once | `code_hop_start` | `code_hop_stale_invalid_and_trivial` |
| A repeated Command-J does not restart or jump | `code_hop_key` | `code_hop_select_cancel_and_repeat` |
| Hop keys run before Vim and IME text | `code_hop_key`, `code_hop_text` ahead of `code_modal` | `code_hop_precedes_vim` |
| Command-Enter emits Submitted and inserts no newline, also read-only and on repeat | `code_hop_key`, `Observer.submitted` | `code_command_enter_submits` |
| A live Hop session consumes Command-Enter first | `code_hop_key` | `code_command_enter_submits` |

The Code pane has no marked text state in the host, so committed text is the only input that Hop can race. Precedence over a composition is not exercised.

## Open behavior

The Hop label overlay is not drawn in the Code pane. Rust rendered each label at its target. The host selects and jumps by key but shows no labels.

Command-J is the strip chord `Focus_Pane_Down`, and `host_key` offers every chord to the strip before the pane. The tests start Hop through `code_key`. Delivery of Command-J to a focused Code pane through `host_key` is therefore not proven. A design decision must say whether Hop or the strip owns the chord before this row can close.

Command-Enter reaches the pane through `host_key` and is tested there. The workspace consumer must supply `Observer.submitted` to act on it.
