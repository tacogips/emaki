#+test
package document_view

import "core:testing"

@(test)
entry_offsets_follow_an_entry_across_replacements :: proc(t: ^testing.T) {
	before := open_entries(t, {{id = 1, role = .User, content = "ab"}, {id = 2, role = .Assistant, content = "日x"}})
	defer destroy(&before)
	second, found := entry(&before, 2)
	testing.expect(t, found)

	id, offset, ok := entry_position(&before, second.start + 3)
	testing.expect(t, ok)
	testing.expect_value(t, id, u64(2))
	testing.expect_value(t, offset, uint(3))

	after := open_entries(t, {{id = 2, role = .Assistant, content = "日x grown"}, {id = 1, role = .User, content = "a"}})
	defer destroy(&after)
	moved, _ := entry(&after, 2)
	at, kept := entry_byte(&after, id, offset)
	testing.expect(t, kept)
	testing.expect_value(t, at, moved.start + 3)

	// Inside a code point, past the end of a shortened entry and a missing id
	// all have no position.
	_, inside := entry_byte(&after, 2, 1)
	testing.expect(t, !inside)
	_, shortened := entry_byte(&after, 1, 2)
	testing.expect(t, !shortened)
	_, missing := entry_byte(&after, 3, 0)
	testing.expect(t, !missing)
}

@(test)
selection_is_kept_only_with_both_endpoints :: proc(t: ^testing.T) {
	at, ok := resolve_offset(true, 4, 9, 5)
	testing.expect(t, ok)
	testing.expect_value(t, at, uint(9))
	_, past := resolve_offset(true, 4, 9, 6)
	testing.expect(t, !past)
	_, absent := resolve_offset(false, 4, 9, 0)
	testing.expect(t, !absent)
	_, reversed := resolve_offset(true, 9, 4, 0)
	testing.expect(t, !reversed)

	a, h, kept := resolve_selection(7, true, 2, true)
	testing.expect(t, kept)
	testing.expect_value(t, a, uint(7))
	testing.expect_value(t, h, uint(2))
	a, h, kept = resolve_selection(7, true, 2, false)
	testing.expect(t, !kept && a == 0 && h == 0)
	a, h, kept = resolve_selection(7, false, 2, true)
	testing.expect(t, !kept && a == 0 && h == 0)
}
