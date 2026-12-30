#+test
package main

import "base:runtime"
import "core:testing"

// Refuses the allocation after `left` granted ones.
Refuser :: struct {
	backing:       runtime.Allocator,
	left, refused: int,
}

refuser_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	r := (^Refuser)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if r.left == 0 {
			r.refused += 1
			return nil, .Out_Of_Memory
		}
		r.left -= 1
	}
	return r.backing.procedure(r.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
refused_decode_is_not_an_empty_string :: proc(t: ^testing.T) {
	// lifetime: refuser outlives the calls made while it is the temporary allocator.
	refuser := Refuser{context.temp_allocator, 0, 0}
	kept := context.temp_allocator
	context.temp_allocator = {refuser_proc, &refuser}
	out, ok := unhex("41")
	context.temp_allocator = kept
	testing.expectf(t, !ok && out == "" && refuser.refused == 1, "%q %v after %d refusals", out, ok, refuser.refused)
	out, ok = unhex("41")
	testing.expect(t, ok && out == "A")
	free_all(context.temp_allocator)
}

// Four decodes and one reconstruction; refusing any of them fails the vector.
@(test)
refused_splice_storage_fails_the_vector :: proc(t: ^testing.T) {
	fields := [7]string{"splice", "61", "6162", "1", "1", "62", "6162"}
	for n in 0 ..< 5 {
		refuser := Refuser{context.temp_allocator, n, 0}
		kept := context.temp_allocator
		context.temp_allocator = {refuser_proc, &refuser}
		got := splice_outcome(fields[:])
		context.temp_allocator = kept
		// The fifth allocation is the reconstruction: an empty join would also differ from "ab".
		want := Splice_Outcome.Rebuild_Refused if n == 4 else Splice_Outcome.Mismatch
		testing.expectf(t, got == want && refuser.refused > 0, "allocation %d: %v after %d refusals", n, got, refuser.refused)
		testing.expect(t, splice_vector(fields[:]))
		free_all(context.temp_allocator)
	}
}

@(test)
unequal_reconstruction_is_a_mismatch_not_a_refusal :: proc(t: ^testing.T) {
	fields := [7]string{"splice", "61", "6162", "1", "1", "62", "6163"}
	testing.expect_value(t, splice_outcome(fields[:]), Splice_Outcome.Mismatch)
	testing.expect(t, !splice_vector(fields[:]))
	free_all(context.temp_allocator)
}
