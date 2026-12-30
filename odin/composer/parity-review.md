# Stream composer behavior mapping

This note maps `crates/emaki-gpui/src/kit/stream_composer.rs` to the Odin controller and the native adapter. It records references only and gives no reviewer verdict. Both kinds are `Mode.Code` and `Mode.Rich`.

## Controller

Every test named here loops over both kinds.

| Rust outcome | Odin behavior | Test |
| --- | --- | --- |
| Composer owns focus and an empty draft | `controller_set_focus`, `controller_draft` | `controller_lifecycle` |
| Submit assigns an id and clears the draft | `controller_submit` | `controller_submitted_after_stream`, `controller_submit_keeps_grapheme_clusters` |
| Empty submit leaves state unchanged | `.Empty` result | `controller_instances_have_independent_history` |
| User and stream ids are distinct, late and unknown appends are ignored | `controller_start_stream`, `controller_append_by_id`, `controller_finish_by_id` | `controller_history_snapshot_and_interleaving`, `controller_finish_user_reports_existing_id` |
| Independent states per composer | one history per controller | `controller_instances_have_independent_history` |
| Allocation failure leaves draft and history intact | staged engines | `public_allocator_failure_sweep` |
| Unfocused submit keeps the draft | `.Deferred` result | `controller_unfocused_submit_keeps_draft` |
| Invalid UTF-8 input is refused | `Edit_Error.Invalid_Utf8` | `controller_invalid_utf8_input_is_rejected` |

## Native adapter

These tests run without a window and cover both kinds in `native/adapter_outcomes_test.odin`.

| User outcome | Odin behavior | Test |
| --- | --- | --- |
| Submit notifies the host once with live text and refuses re-entry | `submit`, `on_submitted` | `native_submit_notifies_for_both_kinds` |
| Unfocused submit keeps the draft and sends no callback, then refocus delivers it | `submit` returns `.Deferred` | `native_unfocused_submit_keeps_live_draft_for_both_kinds` |
| Empty submit neither notifies nor repaints | `submit` | `native_empty_submit_changes_nothing_for_both_kinds` |
| Stream start, append and finish mark the entry dirty and request a repaint | `start_stream`, `append_by_id`, `finish_by_id`, `dirty_entries`, `clear_dirty` | `native_stream_lifecycle_and_errors_for_both_kinds` |
| Unknown ids, late appends and invalid UTF-8 propagate as results and stay clean | `append_by_id`, `finish_by_id` | `native_stream_lifecycle_and_errors_for_both_kinds` |
| An owned snapshot is stable under later appends and is released | `snapshot`, `history_snapshot_destroy` | `native_snapshot_is_owned_and_released_for_both_kinds` |
| A busy adapter refuses every mutation | `busy` guard | `native_busy_adapter_refuses_every_mutation` |
| Routing setup rejects bad panes and scale, key events need the first responder, window blur drops focus | `configure_routing`, `route_key`, `route_focus` | `native_routing_guards_and_blur` |
| Scroll over a pane scrolls that pane only, line steps use the font size, precise steps are unscaled, results clamp, unchanged offsets do not repaint and the scene scale maps pointer coordinates | `route_scroll`, `route_pick`, `configure_routing`, `history_scroll` | `native_scroll_routes_by_pane_with_scene_scale` |
| Pointer presses over the history never take focus, other pointer kinds are ignored and a press over the editor cannot focus without the native responder | `route_pointer`, `set_focus` | `native_pointer_routing_needs_the_native_responder` |
| History sits above the editor in logical points and host close and resize hooks are preserved | `sync_panes`, `routing_hooks` | `native_scroll_routes_by_pane_with_scene_scale`, `native_routing_hooks_install_every_route_and_keep_host_close` |
| History scroll over overflowing rows moves only the history offset, clamps at both ends and repaints once per change | `route_scroll`, `history_scroll` | `native_history_scroll_moves_only_the_history_pane_for_both_kinds` |
| Plain Return inserts a newline and never submits, Command Return and Command Enter each submit a non-empty draft once and an empty draft submits nothing | `native_key_down`, `native_shortcut`, `submit` | journey steps Newline and Modified, built and run by `odin/composer/check.py` for both kinds under -o:none and -o:speed |
| Marked text is a preview, Command Return is deferred while marked even with a non-empty draft, insertText and unmarkText commit it, Escape and cancelOperation discard it | `native_mark`, `native_insert`, `native_unmark`, `native_cancel` | journey steps Marked, Committed and Discarded |
| A press over the history leaves focus alone, a press over the editor grants native first responder focus and places the cursor at the hit offset, history scroll moves only the history | `route_pointer`, `set_focus`, `draft_hit_test`, `route_scroll` | journey steps Pointer and Scrolled |

The journey runs in a non-activating window and fails if the application becomes active or the window becomes key. Its new steps assert state from the controller and adapter. The pixel oracle in `tests/native_parity/run.py` is not changed.

Open gaps. The journey steps and the windowless adapter tests passed in the earlier `mise run verify:composer` runs (21 adapter tests and the journey in `-o:none` and `-o:speed`, exit 0) and independent review approved them. This tree did not rerun them. Focus handle forwarding is replaced by the native first responder grant in `set_focus`. The host supplies the history and editor heights through the committed scene, so the equal half and half split of the original is not reproduced. That platform replacement has no pixel comparison against GPUI layout, and window level layout, focus handle routing and the equal split remain unverified. The row stays open.

## Embedded panes in the workspace

`native/embedded.odin` drives the same controller and adapter inside a host
window, without a window or GPU object of its own, and the workspace Stream pane
mounts it in Code mode ([design](../../docs/migration/emaki-stream-pane.md)).
This restores the equal half and half split for the embedded path, and the
input rows there use one measured height for painting, carets and hit tests.
The windowed composer keeps its scene layout and its row height mismatch.
`mise run verify:stream-pane` runs the five embedded tests, the workspace tests,
the never-shown selector fixture and six mutation controls. Rich mode, wrapping,
horizontal scrolling of the input and a visible window run remain open.

## Wrapped history

Both hosts now wrap the history and support selection, copy, lasso and Hop
([design](../../docs/migration/emaki-stream-history.md)). `odin/stream_history`
holds the chunk index, the selection and the copy. In `native/`,
`history_rows.odin` shapes the visible rows, `history_input.odin` handles
pointer, keys and copy, and `history_overlay.odin` handles labels and the lasso.
`mise run verify:stream-history` runs the proof, the model replay, the tests in
`native/history_view_test.odin` and the consumer tests, and seven mutation
controls. The history follows new output only while it is at the end; a submit
no longer moves it. Open: the streaming marker, search and Vim motions in the
history, timer scrolling outside the pane, right-to-left selection rectangles,
and a visible window run.
