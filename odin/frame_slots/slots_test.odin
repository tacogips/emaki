#+test
package emaki_frame_slots

// Every slot state around the inclusive cutoff, then completions that are early, stale,
// duplicated, failed or out of range. Each obligation is released exactly once.

import "core:testing"

@(test)
test_reconcile_cutoff_is_inclusive :: proc(t: ^testing.T) {
	for first in Slot_State {
		for second in Slot_State {
			for seq in u32(1) ..= 3 {
				slots := [SLOT_COUNT]Slot {
					{state = first, inc = 1, seq = seq, serial = 4, has_sub = true},
					{state = second, inc = 2, seq = 2, serial = 5},
				}
				before := slots
				abandoned, released := reconcile(&slots, 2)
				want_abandoned, want_released := 0, 0
				for old, i in before {
					want := old
					if old.state == .Encoded && old.seq <= 2 {
						want.state = .Submitted
					} else if old.state == .Encoded {
						want = {}
						want_abandoned += 1
						want_released += int(old.has_sub)
					}
					testing.expect_value(t, slots[i], want)
				}
				testing.expect_value(t, abandoned, want_abandoned)
				testing.expect_value(t, released, want_released)
				again_abandoned, again_released := reconcile(&slots, 2)
				testing.expect(t, again_abandoned == 0 && again_released == 0)
			}
		}
	}
}

@(test)
test_complete_matches_incarnation_and_state :: proc(t: ^testing.T) {
	for state in Slot_State {
		for has_sub in ([]bool{false, true}) {
			for ok in ([]bool{false, true}) {
				start := [SLOT_COUNT]Slot{{}, {state = state, inc = 7, seq = 1, serial = 9, has_sub = has_sub}}
				slots := start
				for bad in ([][2]int{{-1, 7}, {SLOT_COUNT, 7}, {0, 7}, {1, 6}, {1, 8}}) {
					result, released, acked := complete(&slots, bad[0], u64(bad[1]), ok)
					testing.expect(t, result == .Ignored && released == 0 && acked == 0)
					testing.expect(t, slots == start)
				}
				// Early (still Encoded) and reconciled completions are both accepted.
				live := state == .Encoded || state == .Submitted
				result, released, acked := complete(&slots, 1, 7, ok)
				testing.expect_value(t, result, Complete_Result.Done if live else Complete_Result.Ignored)
				testing.expect_value(t, released, 1 if live && has_sub else 0)
				testing.expect_value(t, acked, u64(9) if live && ok else 0)
				testing.expect(t, slots == (([SLOT_COUNT]Slot{}) if live else start))
				result, released, acked = complete(&slots, 1, 7, ok)
				testing.expect(t, result == .Ignored && released == 0 && acked == 0, "a duplicate releases nothing")
			}
		}
	}
}
