#+test
#+build darwin
package terminal_view

import "core:testing"

@(test)
parity_rebase_run :: proc(t: ^testing.T) {
	a, b := rebase_run(5, 9, 6, 8)
	if !testing.expectf(t, a == 0 && b == 2,
		"crop [5,9) to [6,8) expected [0,2) actual [%d,%d)", a, b) {return}
	for lo in 0..<8 {
		for hi in lo+1..=8 {
			for start in 0..<hi {
				for stop in max(lo,start)+1..=9 {
					left, right := rebase_run(start, stop, lo, hi)
					testing.expect(t, 0 <= left && left < right && right <= hi-lo)
					for x in 0..<hi-lo {
						testing.expect(t, (left <= x && x < right) == (start <= lo+x && lo+x < stop))
					}
				}
			}
		}
	}
}
