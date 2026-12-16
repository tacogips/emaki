#+test
package stream_composer

import "base:runtime"
import "core:testing"

@(test)
test_event_clone_allocation_failure_preserves_source :: proc(t: ^testing.T) {
	input := [5]u8{'x', 0, 0xe7, 0x8c, 0xab}
	source := Event{id = 91, text = string(input[:])}
	f := Fail_Allocator{backing = context.allocator, fail_at = 0}
	allocator := runtime.Allocator{procedure = fail_alloc, data = &f}
	clone, err := clone_event(source, allocator)
	testing.expect(t, err == .Allocation && clone == Event{})
	testing.expect(t, source.id == 91 && source.text == "x\x00猫")
	destroy_event(&clone, allocator)
	f.fail_at = max(int)
	clone, err = clone_event(source, allocator)
	testing.expect(t, err == .None && clone.id == 91 && clone.text == "x\x00猫")
	input[0] = 'z'
	testing.expect(t, clone.text == "x\x00猫")
	destroy_event(&clone, allocator)
}
