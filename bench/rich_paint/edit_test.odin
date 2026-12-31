#+build darwin
#+test
package main

import "core:testing"

@(test)
media_edit_workload_counts_native_lines :: proc(tt: ^testing.T) {
	// Sample all three insert positions without timing or tracking a full benchmark round.
	testing.expect(tt, edit_workload("edit_media_2048", 2048, false, true, 0, 3, 1))
}
