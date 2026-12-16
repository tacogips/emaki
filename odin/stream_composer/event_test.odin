#+test
package stream_composer

import "core:testing"

@(test)
test_event_clone_owns_exact_bytes :: proc(t: ^testing.T) {
	input := [7]u8{'a', 0, 0xe7, 0x8c, 0xab, '\n', ' '}
	e, err := clone_event(Event{17, string(input[:])}, context.allocator)
	testing.expect(t, err == .None)
	input[0] = 'b'
	testing.expect(t, e.id == 17 && e.text == "a\x00猫\n ")
	destroy_event(&e, context.allocator)
	testing.expect(t, e == Event{})
	destroy_event(&e, context.allocator)
	empty, empty_err := clone_event(Event{42, ""}, context.allocator)
	testing.expect(t, empty_err == .None && empty.id == 42 && len(empty.text) == 0)
	destroy_event(&empty, context.allocator)
}
