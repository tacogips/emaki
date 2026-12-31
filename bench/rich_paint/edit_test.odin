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

// 2026-12-31 baseline from one tracked event of each kind, after one insertion.
RETAINED_SLAB_CONTROL :: #config(EDIT_BENCH_RETAINED_SLAB_CONTROL, 0)
RETAINED_ROWS_2048 :: Retained_Work{38, 13_110_665, 364_551 - RETAINED_SLAB_CONTROL, 12_878_792, 81_921, 2048, 2048, 83_968}
RETAINED_ROWS_16384 :: Retained_Work{41, 104_631_689, 2_916_359, 103_023_560, 655_361, 16384, 16384, 671_744}

@(test)
retained_edit_workload_counts :: proc(tt: ^testing.T) {
	small, large: [Edit_Kind]Retained_Work
	small[.Right], small[.Scroll] = RETAINED_ROWS_2048, RETAINED_ROWS_2048
	large[.Right], large[.Scroll] = RETAINED_ROWS_16384, RETAINED_ROWS_16384
	testing.expect(tt, edit_workload("edit_rows_2048", 2048, false, false, 0, 1, 1, retained_bounds = &small))
	testing.expect(tt, edit_workload("edit_rows_16384", 16384, false, false, 0, 1, 1, retained_bounds = &large))
}
