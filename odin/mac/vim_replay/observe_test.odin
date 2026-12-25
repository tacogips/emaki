#+build darwin
#+test
package main

// The observer reads the live history only: a front eviction leaves dead slots behind.

import "core:slice"
import "core:testing"
import "../../document"
import "../../editor"

@(test)
observer_reads_the_live_history :: proc(t: ^testing.T) {
	// lifetime: this test owns the state; cleanup releases the engine and its history.
	s: State
	if !testing.expect(t, apply_init(&s, Action{op = "init", iln = 3, iv = true})) {return}
	defer cleanup(&s)
	h := editor.engine_history(&s.eng)
	document.history_destroy(h)
	document.history_init(h, 500)
	text := "abcdefghijklmnopqrstuvwxyz"
	for i in 0 ..< 6 {
		e: document.History_Entry
		if !testing.expect_value(t, document.entry_init_with_bytes(&e, text[:i + 1], text[:i + 10], {}, {}, 100), document.Error.None) {return}
		if !testing.expect_value(t, document.history_push(h, &e), document.Error.None) {document.entry_destroy(&e); return}
	}
	o := observe(&s, context.temp_allocator)
	testing.expectf(t, slice.equal(o.us, []int{6, 5, 4, 3, 2}), "undo lengths %v", o.us)
	testing.expect_value(t, len(o.rs), 0)

	for _ in 0 ..< 4 {
		out: document.History_Entry
		found, err := document.history_undo(h, &out)
		testing.expect(t, found && err == .None)
		document.entry_destroy(&out)
	}
	h.budget = 300
	document.history_trim(h)
	testing.expect(t, h.undone_head > 0, "the redo stack must hold a dead slot")
	o = observe(&s, context.temp_allocator)
	testing.expectf(t, len(o.us) == 0, "undo lengths %v", o.us)
	// entries 2, 3, 4 remain (after lengths 12, 13, 14), the next redo first
	testing.expectf(t, slice.equal(o.rs, []int{12, 13, 14}), "redo lengths %v", o.rs)

	// A compact clone is observed the same way.
	compact: document.History
	if !testing.expect_value(t, document.history_clone(&compact, h), document.Error.None) {return}
	original := h^
	h^ = compact
	c := observe(&s, context.temp_allocator)
	h^ = original
	document.history_destroy(&compact)
	testing.expect(t, slice.equal(o.us, c.us) && slice.equal(o.rs, c.rs), "the compact clone is observed differently")
}
