#+test
package emaki_terminal

import "core:testing"
import "core:strings"

// A reversed selection crossing the protected prompt cannot be cut or pasted.
@(test)
parity_reversed_crossing_cut_and_paste_are_atomic :: proc(t: ^testing.T) {
	s: Session
	new_session(t, &s, context.allocator)
	defer session_destroy(&s)
	type_text(t, &s, "日😀")
	p := s.prompt_start
	_ = session_select(&s, p + 7, p - 1)
	selection, revision := s.selection, s.revision
	expected := strings.concatenate({BANNER, "emaki:proj$ 日😀"}, context.temp_allocator)
	for op in 0 ..< 2 {
		st: Edit_Status
		err: Error
		if op == 0 {
			st, err = session_cut(&s)
		} else {
			st, err = session_paste(&s, "replacement")
		}
		testing.expect_value(t, st, Edit_Status.Rejected_Range)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, session_text(&s), expected)
		testing.expect(t, s.selection == selection && s.revision == revision)
	}
}
