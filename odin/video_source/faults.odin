#+build darwin
package video_source

@(private)
Fault :: enum { Control, Scratch, Acquire, Draw, Cancel }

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
