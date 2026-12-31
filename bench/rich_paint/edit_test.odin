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
