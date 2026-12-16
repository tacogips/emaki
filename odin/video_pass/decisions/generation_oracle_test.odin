#+test
package video_pass_decisions

import "core:testing"

// Equality must hold across the whole generation width, including wrap edges.
@(test)
publication_generation_boundaries :: proc(t: ^testing.T) {
	values := [6]u64{0, 1, 0xffff_ffff, 0x1_0000_0000, 0xffff_ffff_ffff_fffe, 0xffff_ffff_ffff_ffff}
	for actual in values {
		for current in values {
			s := Publication_State{
				encoded = true, terminal_success = true, painter_retired = true,
				debt_free = true, authority_current = true,
				damage_generation = actual, current_damage_generation = current,
			}
			testing.expect_value(t, publication_allowed(s), actual == current)
		}
	}
}
