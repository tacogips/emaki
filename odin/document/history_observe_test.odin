#+test
package document

import "core:testing"

// After front eviction the dead slots stay in front of the live entries. A compact clone has none,
// and both must compare as the same history.
@(test)
evicted_history_equals_its_compact_clone :: proc(t: ^testing.T) {
	// lifetime: this test owns both histories until the deferred destroy.
	h, c: History
	history_init(&h, 500)
	defer history_destroy(&h)
	defer history_destroy(&c)
	text := "abcdefgh"
	for i in 0 ..< 6 {
		e: History_Entry
		if !testing.expect_value(t, entry_init_with_bytes(&e, text[:i + 1], text[:i + 2], {}, {}, 100), Error.None) {return}
		if !testing.expect_value(t, history_push(&h, &e), Error.None) {entry_destroy(&e); return}
	}
	if !testing.expect_value(t, history_clone(&c, &h), Error.None) {return}
	testing.expect_value(t, h.done_head, 1) // the raw array still holds the dead slot
	testing.expect_value(t, history_undo_depth(&h), uint(5))
	testing.expect_value(t, history_undo_depth(&c), uint(5))
	testing.expect(t, history_same(&h, &c), "a compact clone must equal its source")
	testing.expect_value(t, stack_bytes(h.done), stack_bytes(c.done))

	// Redo entries after the front trim, then a trim that reaches the front of the redo stack.
	for _ in 0 ..< 4 {
		out: History_Entry
		found, err := history_undo(&h, &out)
		testing.expect(t, found && err == .None)
		entry_destroy(&out)
	}
	h.budget = 300
	history_trim(&h)
	testing.expect(t, h.undone_head > 0, "the redo stack must hold a dead slot")
	c2: History
	defer history_destroy(&c2)
	if !testing.expect_value(t, history_clone(&c2, &h), Error.None) {return}
	testing.expect_value(t, history_redo_depth(&h), uint(3))
	testing.expect(t, history_same(&h, &c2), "a compact clone must equal its trimmed source")

	// A changed live value is still a difference.
	c2.undone[c2.undone_head].bytes += 1
	testing.expect(t, !history_same(&h, &c2), "a changed live entry must be unequal")
	c2.undone[c2.undone_head].bytes -= 1
	c2.undone[c2.undone_head].after_sel.head += 1
	testing.expect(t, !history_same(&h, &c2), "a changed live selection must be unequal")
}
