#+build darwin
#+test
package main

import "core:testing"

@(test)
media_edit_workload_counts_native_lines :: proc(tt: ^testing.T) {
	// Sample all three insert positions without timing or tracking a full benchmark round.
	testing.expect(tt, edit_workload("edit_media_2048", 2048, false, true, 0, 3, 1))
}

@(test)
source_edit_workload_counts_native_lines :: proc(tt: ^testing.T) {
	testing.expect(tt, edit_workload("edit_source_2048", 2048, false, false, 0, 3, 1, source = true))
}

@(test)
emoji_edit_workload_counts_native_lines :: proc(tt: ^testing.T) {
	testing.expect(tt, edit_workload("edit_emoji_2048", 2048, false, false, 0, 3, 1, emoji = true))
}

// Tracked right and scroll events after one insertion, plus the 32nd Shift-down.
RETAINED_SLAB_CONTROL :: #config(EDIT_BENCH_RETAINED_SLAB_CONTROL, 0)
RETAINED_RIGHT_2048 :: Retained_Work{14, 29_760, 0 - RETAINED_SLAB_CONTROL, 0, 0, 159, 39, 83_968}
RETAINED_RIGHT_16384 :: Retained_Work{14, 29_760, 0 - RETAINED_SLAB_CONTROL, 0, 0, 180, 39, 671_744}
RETAINED_SCROLL_2048 :: Retained_Work{14, 29_760, 0, 0, 0, 122, 39, 83_968}
RETAINED_SCROLL_16384 :: Retained_Work{14, 29_760, 0, 0, 0, 134, 39, 671_744}

RETAINED_EXTEND_2048 :: Retained_Work{26, 38_400, 0, 0, 0, 201, 39, 83_968}
RETAINED_EXTEND_16384 :: Retained_Work{26, 38_400, 0, 0, 0, 225, 39, 671_744}

@(test)
retained_edit_workload_counts :: proc(tt: ^testing.T) {
	small, large: [Edit_Kind]Retained_Work
	small[.Right], small[.Scroll], small[.Extend] = RETAINED_RIGHT_2048, RETAINED_SCROLL_2048, RETAINED_EXTEND_2048
	large[.Right], large[.Scroll], large[.Extend] = RETAINED_RIGHT_16384, RETAINED_SCROLL_16384, RETAINED_EXTEND_16384
	testing.expect(tt, edit_workload("edit_rows_2048", 2048, false, false, 0, 1, 1, retained_bounds = &small))
	testing.expect(tt, edit_workload("edit_rows_16384", 16384, false, false, 0, 1, 1, retained_bounds = &large))
}

@(test)
large_edit_conversion_counts :: proc(tt: ^testing.T) {
	ascii, mixed: [Edit_Kind][2]int
	ascii[.Insert], ascii[.Compose_Update] = {0, 0}, {24, 1_343_500}
	mixed[.Insert], mixed[.Compose_Update] = {0, 0}, {24, 759_768}
	testing.expect(tt, edit_workload("edit_rows_16384", 16384, false, false, 1, 1, 1, conversion_expected = &ascii))
	testing.expect(tt, edit_workload("edit_mixed_16384", 16384, true, false, 1, 1, 1, conversion_expected = &mixed))
}
