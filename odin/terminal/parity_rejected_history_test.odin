#+test
package emaki_terminal

import "core:testing"

// A rejection while browsing must preserve both the recalled command and the
// owned draft. Check their actual contents by navigating after the failure.
@(test)
parity_rejected_history_edit :: proc(t: ^testing.T) {
	for i in 0..<6 {
		f: Fail_Alloc
		s: Session
		new_session(t, &s, fail_alloc_make(&f, context.allocator))
		defer session_destroy(&s)
		run_command(t, &s, "first", "")
		run_command(t, &s, "日本", "")
		type_text(t, &s, "😺draft")
		recalled, err := session_history_step(&s, -1)
		if !testing.expect(t, recalled && err == .None && session_input(&s) == "日本") {return}
		p := session_prompt_start(&s)
		session_select(&s, p+6, p)
		start, stop := p, p+3
		insert := "語"
		expected, failure := Edit_Status.Rejected_Range, Error.None
		rev := s.revision
		switch i {
		case 0: start = p-1
		case 1: start, stop = stop, start
		case 2: start, expected = p+1, .Rejected_Boundary
		case 3: insert, expected = "x\ny", .Rejected_Input
		case 4: s.revision, expected, failure = max(u64), .Failed, .Overflow
		case 5: expected, failure = .Failed, .Out_Of_Memory
		}
		before := take_snap2(&s, context.allocator)
		defer free_snap2(&before, context.allocator)
		if i == 5 {arm(&f, 1)}
		status, result := session_replace(&s, start, stop, insert)
		if i == 5 {
			testing.expect(t, f.failed)
			arm(&f, 0)
		}
		testing.expect_value(t, status, expected)
		testing.expect_value(t, result, failure)
		after := take_snap2(&s, context.allocator)
		defer free_snap2(&after, context.allocator)
		testing.expect(t, snap2_equal(before, after))
		if i == 4 {s.revision = rev}
		for text,j in ([]string{"first","日本","😺draft"}) {
			ok, move_err := session_history_step(&s, -1 if j == 0 else 1)
			testing.expect(t, ok && move_err == .None)
			testing.expect_value(t, session_input(&s), text)
		}
	}
}
