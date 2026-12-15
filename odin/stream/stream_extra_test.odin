#+test
package emaki_stream

// Independent additions: randomized allocation faults against the scan-based
// model, commit points of the consumer submit, id edge cases and snapshot
// independence. Shares only the helpers in helpers_test.odin.

import "core:testing"
import document "../document"

// Every step arms the fault allocator for a random allocation index. A failed
// step must report Out_Of_Memory and leave the whole state equal to the model
// (which is not advanced); a successful step must advance both identically.
@(test)
test_differential_with_random_faults :: proc(t: ^testing.T) {
	pieces := [?]string{"a", "漢", "😀", "xyz-longer-chunk-0123456789", "\x00"}
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	m := model_init()
	defer model_destroy(&m)
	seed := u64(0x2545f4914f6cdd1d)
	failures := 0
	for step in 0 ..< 1200 {
		r := next_xorshift(&seed)
		p := pieces[(r >> 8) % u64(len(pieces))]
		id := (r >> 16) % (u64(len(m.entries)) + 2)
		arm := -1
		if (r >> 28) % 3 == 0 {
			arm = int((r >> 30) % 3)
		}
		fault_reset(&f, arm)
		err := Error.None
		switch r % 4 {
		case 0:
			_, err = stream_start_stream(&s)
			if err == .None {
				model_start(&m)
			}
		case 1:
			_, err = stream_append_by_id(&s, id, p)
			if err == .None {
				model_append(&m, id, p)
			}
		case 2:
			_, err = stream_edit_composer(&s, edit{0, 0, p}, document.selection_cursor(uint(len(p))))
			if err == .None {
				model_edit(&m, edit{0, 0, p}, document.selection_cursor(uint(len(p))))
			}
		case:
			gid, ok, e := stream_submit_composer(&s)
			err = e
			if e == .None {
				mid, mok := model_submit(&m)
				testing.expectf(t, ok == mok && gid == mid, "step %d submit result", step)
			}
		}
		fault_reset(&f, -1)
		if err != .None {
			testing.expectf(t, err == .Out_Of_Memory, "step %d err %v", step, err)
			failures += 1
		}
		if !model_matches(t, &s, &m, "fault-diff") {
			testing.expectf(t, false, "diverged at step %d", step)
			return
		}
	}
	testing.expect(t, failures > 0)
}

// stream_submit_text has two commit points: the draft replacement, then the
// submit. After any single failure nothing is published to history; the draft
// is either the old text (replacement failed) or the new text (submit failed).
@(test)
test_submit_text_fault_commit_points :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	stream_edit_composer(&s, edit{0, 0, "old"}, sel{})
	done := false
	for k in 0 ..< 8 {
		fault_reset(&f, k)
		id, ok, err := stream_submit_text(&s, "new")
		fault_reset(&f, -1)
		if err == .None {
			testing.expect(t, ok && id == 0)
			testing.expect_value(t, k, 3) // replacement, entry, table
			done = true
			break
		}
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, !ok)
		testing.expect_value(t, stream_count(&s), 0)
		testing.expect_value(t, stream_next_id(&s), 0)
		testing.expect_value(t, stream_composer(&s), "old" if k == 0 else "new")
		testing.expect(t, stream_is_well_formed(&s))
	}
	testing.expect(t, done)
	v, vok := stream_entry_at(&s, 0)
	testing.expect(t, vok && v.role == .User && v.content == "new" && !v.streaming)
	testing.expect_value(t, stream_composer(&s), "")
	testing.expect_value(t, stream_selection(&s), sel{})
}

// Id edge cases: the last representable id is usable, max(u64) is never a
// valid target, and a rejected successor leaves the draft in place.
@(test)
test_id_edges :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	a, _ := stream_start_stream(&s)
	stream_edit_composer(&s, edit{0, 0, "x"}, sel{})
	s.next_id = max(u64) - 1
	id, ok, err := stream_submit_composer(&s)
	testing.expect(t, ok && err == .None && id == max(u64) - 1 && s.next_id == max(u64))
	testing.expect(t, stream_is_well_formed(&s))
	applied, aerr := stream_append_by_id(&s, max(u64), "q")
	testing.expect(t, !applied && aerr == .None)
	applied, aerr = stream_append_by_id(&s, max(u64) - 1, "q") // user entry, not streaming
	testing.expect(t, !applied && aerr == .None)
	testing.expect(t, !stream_finish_by_id(&s, max(u64)))
	testing.expect(t, stream_finish_by_id(&s, a))
	_, found := stream_entry_by_id(&s, max(u64))
	testing.expect(t, !found)
	_, found = stream_entry_at(&s, max(uint))
	testing.expect(t, !found)
	// next_id is exhausted: submit and start are rejected, the draft survives.
	stream_edit_composer(&s, edit{0, 0, "keep"}, sel{})
	_, sok, serr := stream_submit_composer(&s)
	testing.expect(t, !sok && serr == .Overflow)
	_, terr := stream_start_stream(&s)
	testing.expect_value(t, terr, Error.Overflow)
	_, tok, terr2 := stream_submit_text(&s, "other")
	testing.expect(t, !tok && terr2 == .Overflow)
	testing.expect_value(t, stream_composer(&s), "other") // replaced draft stays
	testing.expect_value(t, stream_count(&s), 2)
}

// A snapshot is independent of the original in both directions, and its
// streaming flags and lengths evolve separately.
@(test)
test_snapshot_both_directions_independent :: proc(t: ^testing.T) {
	f: Fault
	s: Stream
	new_stream(&s, &f)
	defer stream_destroy(&s)
	_, ok, _ := stream_submit_text(&s, "hi")
	testing.expect(t, ok)
	a, _ := stream_start_stream(&s)
	stream_append_by_id(&s, a, "x")

	fc: Fault
	snap: Stream
	testing.expect_value(t, stream_snapshot(&snap, &s, fault_make(&fc)), Error.None)
	defer stream_destroy(&snap)

	stream_append_by_id(&snap, a, "y")
	v, _ := stream_entry_by_id(&s, a)
	testing.expect_value(t, v.content, "x")
	stream_append_by_id(&s, a, "z")
	sv, _ := stream_entry_by_id(&snap, a)
	testing.expect_value(t, sv.content, "xy")
	stream_finish_by_id(&snap, a)
	v, _ = stream_entry_by_id(&s, a)
	sv, _ = stream_entry_by_id(&snap, a)
	testing.expect(t, v.streaming && !sv.streaming)
	testing.expect_value(t, v.content, "xz")
	stream_edit_composer(&s, edit{0, 0, "draft"}, sel{})
	testing.expect_value(t, stream_composer(&snap), "")
	testing.expect(t, stream_is_well_formed(&s) && stream_is_well_formed(&snap))
}
