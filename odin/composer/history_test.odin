#+test
package composer

import "core:testing"
import stream "../stream"

@(test)
submit_history_preserves_text_and_ids :: proc(t: ^testing.T) {
	history: stream.Stream
	stream.stream_init(&history)
	defer stream.stream_destroy(&history)
	id, ok, err := submit_history(&history, "日本語😀\n")
	testing.expect(t, ok && err == .None && id == 0)
	entry, found := stream.stream_entry_at(&history, 0)
	testing.expect(t, found && entry.id == 0 && entry.role == .User && entry.content == "日本語😀\n")
	testing.expect(t, stream.stream_composer(&history) == "")
	_, empty_ok, empty_err := submit_history(&history, "")
	testing.expect(t, !empty_ok && empty_err == .None && stream.stream_count(&history) == 1)
}

@(test)
submit_history_interleaves_distinct_stream_ids :: proc(t: ^testing.T) {
 history: stream.Stream
 stream.stream_init(&history)
 defer stream.stream_destroy(&history)
 user, ok, err := submit_history(&history, "日本語😀\n")
 testing.expect(t, ok && err == .None && user == 0)
 first, first_err := stream.stream_start_stream(&history)
 second, second_err := stream.stream_start_stream(&history)
 testing.expect(t, first_err == .None && second_err == .None && first == 1 && second == 2)
 applied, append_err := stream.stream_append_by_id(&history, second, "二😀")
 testing.expect(t, applied && append_err == .None)
 applied, append_err = stream.stream_append_by_id(&history, first, "一")
 testing.expect(t, applied && append_err == .None)
 testing.expect(t, stream.stream_finish_by_id(&history, second))
 applied, append_err = stream.stream_append_by_id(&history, second, "lost")
 testing.expect(t, !applied && append_err == .None)
 entry, found := stream.stream_entry_by_id(&history, first)
 testing.expect(t, found && entry.content == "一" && entry.streaming)
 entry, found = stream.stream_entry_by_id(&history, second)
 testing.expect(t, found && entry.content == "二😀" && !entry.streaming)
 entry, found = stream.stream_entry_by_id(&history, user)
 testing.expect(t, found && entry.content == "日本語😀\n" && entry.role == .User)
}

@(test)
controller_history_snapshot_and_interleaving :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) { history_snapshot_and_interleaving_case(t, mode) }
}

history_snapshot_and_interleaving_case :: proc(t: ^testing.T, mode: Mode) {
 c: Controller
 cfg := config_default(); cfg.mode = mode
 err := controller_init(&c, cfg)
 testing.expect(t, err == .None)
 if err != .None { return }
 defer controller_destroy(&c)
 a, ae := controller_start_stream(&c)
 b, be := controller_start_stream(&c)
 testing.expect(t, ae == .None && be == .None && a == 0 && b == 1)
 applied, e := controller_append_by_id(&c, b, "二😀")
 testing.expect(t, applied && e == .None)
 applied, e = controller_append_by_id(&c, a, "一")
 testing.expect(t, applied && e == .None)
 snapshot: History_Snapshot
 se := controller_snapshot(&c, &snapshot)
 testing.expect(t, se == .None)
 if se != .None { return }
 defer history_snapshot_destroy(&snapshot)
 testing.expect(t, controller_finish_by_id(&c, b))
 testing.expect(t, controller_finish_by_id(&c, b))
 applied, e = controller_append_by_id(&c, b, "late")
 testing.expect(t, !applied && e == .None)
 applied, e = controller_append_by_id(&c, a, "続")
 testing.expect(t, applied && e == .None)
 applied, e = controller_append_by_id(&c, 999, "誤😀")
 testing.expect(t, !applied && e == .None)
 testing.expect(t, !controller_finish_by_id(&c, 999))
 live, found := controller_history_entry_by_id(&c, a)
 testing.expect(t, found && live.content == "一続" && live.streaming)
 old: History_Entry
 old, found = history_snapshot_entry_by_id(&snapshot, a)
 testing.expect(t, found && old.content == "一" && old.streaming)
 old, found = history_snapshot_entry_at(&snapshot, 1)
 testing.expect(t, found && old.content == "二😀" && old.streaming)
 live, found = controller_history_entry_at(&c, 1)
 testing.expect(t, found && live.content == "二😀" && !live.streaming)
 testing.expect(t, controller_history_count(&c) == 2 && history_snapshot_count(&snapshot) == 2)
}

@(test)
submit_history_after_stream_starts :: proc(t: ^testing.T) {
 history: stream.Stream
 stream.stream_init(&history)
 defer stream.stream_destroy(&history)
 assistant, start_err := stream.stream_start_stream(&history)
 testing.expect(t, start_err == .None && assistant == 0)
 user, submitted, err := submit_history(&history, "日本語😀\n")
 testing.expect(t, submitted && err == .None && user == 1)
 entry, found := stream.stream_entry_by_id(&history, user)
 testing.expect(t, found && entry.role == .User && entry.content == "日本語😀\n")
 applied, append_err := stream.stream_append_by_id(&history, assistant, "reply")
 testing.expect(t, applied && append_err == .None)
 entry, found = stream.stream_entry_by_id(&history, user)
 testing.expect(t, found && entry.content == "日本語😀\n")
}

@(test)
controller_finish_user_reports_existing_id :: proc(t: ^testing.T) {
 for mode in ([]Mode{.Code, .Rich}) { finish_user_reports_existing_id_case(t, mode) }
}

finish_user_reports_existing_id_case :: proc(t: ^testing.T, mode: Mode) {
 c: Controller
 cfg := config_default(); cfg.mode = mode
 err := controller_init(&c, cfg)
 testing.expect(t, err == .None)
 if err != .None { return }
 defer controller_destroy(&c)
 controller_set_focus(&c, true)
 ok, edit_err := controller_insert(&c, "日本😀")
 testing.expect(t, ok && edit_err == .None)
 result, submitted, submit_err := controller_submit(&c)
 testing.expect(t, result == .Submitted && submit_err == .None && submitted.id == 0)
 testing.expect(t, controller_finish_by_id(&c, submitted.id))
 entry, found := controller_history_entry_by_id(&c, submitted.id)
 testing.expect(t, found && entry.role == .User && entry.content == "日本😀" && !entry.streaming)
 testing.expect(t, !controller_finish_by_id(&c, submitted.id + 1))
}
