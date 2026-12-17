#+test
package editor_video_decisions

import "core:testing"

// Exercise every combination, including each single missing authorization fact.
// Establishing those facts and retiring the receipt remain host responsibilities.
@(test)
publication_requires_every_fact :: proc(t: ^testing.T) {
	for mask in 0..<16 {
		live := mask & 1 != 0
		current := mask & 2 != 0
		terminal := mask & 4 != 0
		receipt := mask & 8 != 0
		testing.expect(t, publishable(live, current, terminal, receipt) == (mask == 15))
	}
}
