package main

import "core:fmt"
import d "../../decisions"

// Enumerate inputs, not expected results; the implementation supplies outputs.
main :: proc() {
	for p in 0 ..< 3 {
		for ok in 0 ..< 2 {
			for encoded in 0 ..< 2 {
				e := d.region_effect(d.Phase(p), ok == 1, encoded == 1)
				fmt.printf("region %d %d %d | %d %d %d\n", p, ok, encoded,
				           u8(e.phase), int(e.bound), int(e.cancel))
			}
		}
		for success in 0 ..< 2 {
			e := d.cancel_effect(d.Phase(p), success == 1)
			fmt.printf("cancel %d %d | %d %d %d\n", p, success,
			           u8(e.phase), int(e.retired), int(e.publishable))
		}
		for result in 0 ..< 4 {
			for fresh in 0 ..< 2 {
				e := d.poll_effect(d.Phase(p), d.Poll_Result(result), fresh == 1)
				fmt.printf("poll %d %d %d | %d %d %d\n", p, result, fresh,
				           u8(e.phase), int(e.retired), int(e.publishable))
			}
		}
	}
}
