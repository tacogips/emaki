#+test
package video_pass_decisions

import "core:testing"

// Exhaust every combination, including ignored fields on unissued entries.
@(test)
publication_truth_table :: proc(t: ^testing.T) {
	for bits in u32(0)..<u32(1 << 14) {
		flag :: proc(bits: u32, n: u32) -> bool {return bits & (1 << n) != 0}
		s := Publication_State{
			encoded = flag(bits, 0), terminal_success = flag(bits, 1),
			painter_retired = flag(bits, 2), debt_free = flag(bits, 3),
			authority_current = flag(bits, 4), damage_generation = 1,
			current_damage_generation = u64(flag(bits, 5) ? 1 : 2),
			entries = {
				{flag(bits, 6), flag(bits, 7), flag(bits, 8), flag(bits, 9)},
				{flag(bits, 10), flag(bits, 11), flag(bits, 12), flag(bits, 13)},
			},
		}
		// Form the oracle from the truth table, without calling the predicate.
		base := bits & 0x3f == 0x3f
		first := bits & (1 << 6) == 0 || bits & (7 << 7) == 7 << 7
		second := bits & (1 << 10) == 0 || bits & (7 << 11) == 7 << 11
		testing.expect_value(t, publication_allowed(s), base && first && second)
	}
}
