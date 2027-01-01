# Rich submission in the classic workspace

Design only, pending independent approval. At Rust revision `6937479`,
`kit/rich_editor/view.rs` lines 371–377 emit the payload-free
`RichEditorEvent::Submitted` on platform Enter and return before editing.
The gap recorded in `exports.md` is delivery to a workspace consumer.

## Contract and invariant

Append optional `Observer.rich_submitted: proc(user: rawptr, index: int, key: u64)`
in `workspace.odin`. For each admitted Rich keyboard delivery, call it exactly
once iff installed and the single `rich_editor.dispatch` result has
`handled && submitted && err == .None` and settlement leaves the workspace
live and healthy. Otherwise call it zero times. In `rich.odin` notify only in
`rich_key`, after `rich_settle_result` and before returning the existing reply.
Pass `obs.user`, zero-based `b.spec_index` and `b.ws.dec_keys[b.spec_index]`
by value. Use the registration key even if display order differs. Never
derive identity from a key code, title, text, focus lookup or index arithmetic.

The UI-thread call is synchronous within the pane delivery. The caller keeps
user storage valid through destroy. As in `design.md`, observers cannot
reenter the host, mutate or destroy the workspace, or retain callback
borrows. Queue follow-up commands by value for the next service tick.
No text read or copy for notification, edit, allocation, retry or retained event.
Preserve handled and damage flags even with a nil observer. Existing named
and zero initializers keep their behavior. Review positional literals for
the added field. Only `code_hop_key` calls `Observer.submitted` for Code,
with Hop precedence unchanged. Neither callback counts GPU submissions.

## Admission and failure policy

Keep `workspace_key` Command suppression during composition (panel active
or bridge marked), digit routing and key-down gate. Preserve `sw.host_key`
strip precedence, active mounted child selection, `dispatch_pane_event`
identity and decision delivery gates, and configured panel focus. Text
fallback, IME, pointer, wheel, layout and frame callbacks never notify.

These are expectations for keys reaching `dispatch.odin/key_event`.
The host must not decode a second chord or dispatch twice.

| Focused panel | Expected result |
| --- | --- |
| Ordinary Rich, Command-Return or keypad Enter (36 or 76) | Handled submission on every delivery including repeat and extra modifiers. Direct strip delivery during composition still submits without resolving the mark. |
| Ordinary Rich, Command-S or plain Enter | No submission. Command-S passes through. Enter retains normal composition resolution and newline behavior. |
| Source mode or save shortcut enabled, Command-S or Command-Enter | The focused panel commits a live mark and places the caret behind it before submitting. If the commit fails, submission is suppressed. The workspace’s native route consumes either key before panel delivery and keeps the mark. Shift, Control or Option added to the chord leaves it unhandled. |

Classic Rich initialization exposes neither a read-only switch nor a mode
selector. Preserve the editor's non-editing submit decision without a
writability check. Keep standalone reading and Code read-only policy intact.
Preserve named-key conversion and layout shortcut precedence, including
physical fallback only for absent shortcuts. Failed conversion, unready panel,
invalid metrics, configuration or layout failure stop before key dispatch.
Suppress notification on any dispatch error. Retain existing Component
failure for allocation, native, overflow or bridge sync failure. Pure submits
change no input, selection or content, so settlement normally skips sync.
Do not force a sync or notify from the shared settlement routine.

## Acceptance after approval

Add Darwin `#+test` files under this package and `consumer/`, both already
run by `mise run test:workspace-host` at none and speed. Retain existing
Code, ownership and rich-editor tests.

1. Initialize through public Config with distinct recording callbacks and
   a caller-owned sentinel. Exercise the imported API from consumer. In an
   attached, sized workspace focus Rich at a nonzero spec index. Drive
   `sw.host_key` through actual pane routing. Compare each callback against
   the registered pane snapshot and exact user pointer. Check both Enter
   codes, repeat, changed seed content, nil and Code-only observers.
   Assert consumption, unchanged text, revision, selection and history,
   no added damage or GPU accounting, and zero Code calls.
2. Switch focus to Code and require only Code submission. Check blur,
   ordinary typing, plain Enter, unrelated commands, invalid shortcut,
   failed configuration and a dispatch refusal. Assert counts after each
   delivery and verify normal edits still occur where expected.
3. Exercise native `workspace_key` suppression with marked input and a
   fresh submission after composition ends. Separately drive the table
   through the strip, identifying any fixture-only mode settings. Check
   mark preservation, layout-derived S, modifier rejection and repeat.
   Distinguish injected failures from source review, especially bridge
   failure on non-submit paths. Never manufacture a successful Result.

No new state machine, imports or algorithm. Existing Quint and Lean
contracts cover admission and lifetime within their existing scope.
Callback counts require integration tests. Leave all 90 transferred paths,
tasks and 13 open parity rows unchanged. No parity claim.

## Implementation status

The slot is in `workspace.odin` and the notification in `rich.odin`. Tests are
`rich_submit_test.odin` here and in `consumer/`. They drive `sw.host_key` on a
real strip layout without a GPU, and `workspace_key` for composition
suppression. The save-shortcut and source modes, the failed configuration and
the dead-input refusal and the unhealthy pane or workspace flags are fixture
injections.

Not exercised: a live window, native IME or `client_equivalent` delivery, GPU
drawing, bridge-sync failure and allocation failure. `exports.md` is frozen and
still describes the earlier gap.

Implementation ran no builds or tests because commands needed approval.
Verification owns the pinned checks and release targets. The coordinator owns
integrated `mise run test`.
