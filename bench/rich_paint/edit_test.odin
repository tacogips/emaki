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

// One tracked event of each kind after one insertion, with separate costs
// for the frame-only scroll and the selection-changing right arrow.
RETAINED_SLAB_CONTROL :: #config(EDIT_BENCH_RETAINED_SLAB_CONTROL, 0)
RETAINED_RIGHT_2048 :: Retained_Work{29, 12_766_985, 364_551 - RETAINED_SLAB_CONTROL, 12_731_336, 0, 2048, 39, 83_968}
RETAINED_RIGHT_16384 :: Retained_Work{29, 101_879_561, 2_916_359 - RETAINED_SLAB_CONTROL, 101_843_912, 0, 16_384, 39, 671_744}
RETAINED_SCROLL_2048 :: Retained_Work{14, 29_760, 0, 0, 0, 122, 39, 83_968}
RETAINED_SCROLL_16384 :: Retained_Work{14, 29_760, 0, 0, 0, 134, 39, 671_744}

@(test)
retained_edit_workload_counts :: proc(tt: ^testing.T) {
	small, large: [Edit_Kind]Retained_Work
	small[.Right], small[.Scroll] = RETAINED_RIGHT_2048, RETAINED_SCROLL_2048
	large[.Right], large[.Scroll] = RETAINED_RIGHT_16384, RETAINED_SCROLL_16384
	testing.expect(tt, edit_workload("edit_rows_2048", 2048, false, false, 0, 1, 1, retained_bounds = &small))
	testing.expect(tt, edit_workload("edit_rows_16384", 16384, false, false, 0, 1, 1, retained_bounds = &large))
}
