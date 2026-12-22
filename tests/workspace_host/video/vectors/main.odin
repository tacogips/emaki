// Prints the production decisions on the boundary vectors, in the format of
// the Lean oracle that check.py builds from the generated bindings.
package main

import "core:fmt"
import d "../../../../odin/workspace_host/video/decisions"

main :: proc() {
	values := [4]u64{0, 1, max(u64)-1, max(u64)}
	flags := [2]bool{false, true}
	for e in values {
		fmt.printfln("advance %d %d", e, d.advance(e))
	}
	for t in values {
		for e in values {
			for closed in flags {
				for eligible in flags {
					fmt.printfln("publishable %d %d %v %v %v", t, e, closed, eligible, d.publishable(t, e, closed, eligible))
				}
			}
		}
	}
}
