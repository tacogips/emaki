#+test
package decisions_consumer

import "core:testing"
import decisions "../../decisions"

@(test)
selection_order_and_duplicate_rejection :: proc(t: ^testing.T) {
	candidates := [?]decisions.Candidate{
		{0, false, true}, {1, true, false}, {2, true, true},
		{3, true, true}, {4, true, true},
	}
	selected, ok := decisions.select_candidates(candidates[:])
	testing.expect(t, ok)
	testing.expect_value(t, selected.count, 2)
	testing.expect_value(t, selected.indices[0], 2)
	testing.expect_value(t, selected.indices[1], 3)
	// Even an ineligible duplicate after the first two selections invalidates
	// the entire snapshot and returns no partial admission decisions.
	candidates[4] = {2, false, false}
	selected, ok = decisions.select_candidates(candidates[:])
	testing.expect(t, !ok)
	testing.expect_value(t, selected.count, 0)
	selected, ok = decisions.select_candidates(nil)
	testing.expect(t, ok)
	testing.expect_value(t, selected.count, 0)
}

@(test)
selection_exhaustive_small_snapshots :: proc(t: ^testing.T) {
	// Enumerate all eligibility combinations independently of provider order.
	for mask in 0..<256 {
		candidates: [4]decisions.Candidate
		expected: [2]int
		count := 0
		for i in 0..<len(candidates) {
			supported := (mask & (1 << uint(2*i))) != 0
			visible := (mask & (1 << uint(2*i+1))) != 0
			candidates[i] = {u64(10-i), supported, visible}
			if supported && visible && count < 2 {
				expected[count] = i
				count += 1
			}
		}
		selected, ok := decisions.select_candidates(candidates[:])
		testing.expect(t, ok)
		testing.expect_value(t, selected.count, count)
		for i in 0..<count {
			testing.expect_value(t, selected.indices[i], expected[i])
		}
		for i in 0..<len(candidates) {
			for j in i+1..<len(candidates) {
				duplicate := candidates
				duplicate[j].id = duplicate[i].id
				rejected, valid := decisions.select_candidates(duplicate[:])
				testing.expect(t, !valid)
				testing.expect_value(t, rejected.count, 0)
			}
		}
	}
}
