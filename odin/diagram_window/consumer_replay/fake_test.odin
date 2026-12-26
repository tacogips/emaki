#+build darwin
#+test
package main

import "core:mem"
import "core:testing"

// Refuses the n-th allocation made through it and forwards everything else.
Deny :: struct {
	backing:  mem.Allocator,
	calls, n: int,
}

deny_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	d := (^Deny)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		d.calls += 1
		if d.calls == d.n {
			return nil, .Out_Of_Memory
		}
	}
	return d.backing.procedure(d.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// The fake and its four strings are refused in turn: no reader, nothing kept, then a retry. A
// refused document open stays an observation, not a harness failure.
@(test)
test_refused_fake_allocations_fail_init :: proc(t: ^testing.T) {
	s: State
	defer drop_host(&s)
	a := Action{op = "init"}
	for n in 1 ..= 5 {
		d := Deny{backing = context.allocator, n = n}
		s.fake_allocator = {procedure = deny_proc, data = &d}
		testing.expectf(t, !apply_init(&s, a), "allocation %d was ignored", n)
		testing.expect(t, s.h == nil && s.fake == nil)
		s.fake_allocator = {}
		testing.expect(t, apply_init(&s, a), "retry")
		drop_host(&s)
	}
}
