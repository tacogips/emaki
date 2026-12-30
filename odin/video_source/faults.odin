#+build darwin
package video_source

Fault :: enum { Control, Scratch, Acquire, Draw, Cancel }

@(private)
refusal: [Fault]int

when ODIN_TEST {
	@(private)
	region_faults: struct {path, size: int}
}

// Install refusals for the next `times` calls at `point` (test builds
// only; the stored plan is consulted solely under ODIN_TEST). Existing
// mutation control, published so consumer tests in other packages can
// arm the same seam the bridge tests use. Callers must clear the plan
// (times == 0) after returning every ticket.
arm_refusal :: proc(point: Fault, times: int) {
	when ODIN_TEST {refusal[point] = times}
}

// The plan exists only in test builds. Tests install it on the bridge owner
// thread, and clear it after returning every ticket.
@(private)
refuse :: #force_inline proc(point: Fault) -> bool {
	when ODIN_TEST {
		if refusal[point] > 0 {
			refusal[point] -= 1
			return refusal[point] == 0
		}
	}
	return false
}
