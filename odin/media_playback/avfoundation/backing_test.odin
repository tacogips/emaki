#+build darwin
#+test
package avfoundation

import "core:testing"

@(test)
test_emission_references_outlive_run :: proc(t: ^testing.T) {
	refs := 1 // run owner
	backing_emit_add(&refs)
	testing.expect_value(t, refs, 2)
	testing.expect(t, !backing_drop(&refs)) // release first emission
	backing_emit_add(&refs)
	testing.expect(t, !backing_drop(&refs)) // release run owner
	testing.expect_value(t, refs, 1)
	testing.expect(t, backing_drop(&refs)) // final emission owns last ref
}

@(test)
test_overlapping_emissions_hold_independent_references :: proc(t: ^testing.T) {
	refs := 1 // run owner
	backing_emit_add(&refs)
	backing_emit_add(&refs)
	testing.expect_value(t, refs, 3)
	testing.expect(t, !backing_drop(&refs)) // close the run first
	testing.expect_value(t, refs, 2)
	testing.expect(t, !backing_drop(&refs)) // either emission may retire first
	testing.expect_value(t, refs, 1)
	testing.expect(t, backing_drop(&refs))
	testing.expect_value(t, refs, 0)
}
