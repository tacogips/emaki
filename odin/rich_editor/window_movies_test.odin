#+build darwin
#+test
package rich_editor

import "base:intrinsics"
import "core:testing"

@(test)
movies_retire_once :: proc(t: ^testing.T) {
	Result_Log :: struct {count: int, submitted, success: bool}
	record :: proc(user: rawptr, submitted, success: bool) {
		log := (^Result_Log)(user)
		log.count += 1
		log.submitted, log.success = submitted, success
	}
	log: Result_Log
	// lifetime: this test owns log through every synchronous retirement.
	host: Host
	host.chrome.movies = {user = &log, retired = record}
	for state in ([?]u32{SLOT_OK, SLOT_ERR, SLOT_PENDING, SLOT_FREE}) {
		slot := &host.slots[0]
		slot.chrome = true
		intrinsics.atomic_store_explicit(&slot.state, state, .Release)
		log = {}
		retire_slot(&host, 0)
		retire_slot(&host, 0)
		testing.expect_value(t, log.count, 1)
		testing.expect_value(t, log.submitted, state == SLOT_OK || state == SLOT_ERR)
		testing.expect_value(t, log.success, state == SLOT_OK)
	}
}
