#+test
package editor_video_decisions

import "core:testing"

@(test)
selection_order_and_duplicate_snapshot :: proc(t: ^testing.T) {
	candidates := []Candidate{
		{id = 1, supported = false, pixel_visible = true},
		{id = 2, supported = true, pixel_visible = false},
		{id = 3, supported = true, pixel_visible = true},
		{id = 4, supported = true, pixel_visible = true},
		{id = 5, supported = true, pixel_visible = true},
	}
	selection, ok := select_candidates(candidates)
	testing.expect(t, ok && selection.count == 2 && selection.indices == [2]int{2, 3})
	// Duplicate IDs invalidate the snapshot even beyond the two selected slots.
	candidates[4].id = 1
	_, ok = select_candidates(candidates)
	testing.expect(t, !ok)
}
