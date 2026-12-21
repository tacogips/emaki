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

Open gaps. Native Enter and IME input are not driven through a live window for either kind. Pointer and scroll routing to a configured scene, focus handle forwarding and the stacked half and half render layout are not asserted against the original.
