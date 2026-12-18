#+build darwin
package main

// Differential vector harness: prints decisions results for a fixed
// enumeration that controls.py recomputes independently from the Lean
// definitions and compares line by line.

import "core:fmt"
import d "../decisions"

b2i :: proc(b: bool) -> int {
	return 1 if b else 0
}

main :: proc() {
	k := d.Key{lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
	stale := k
	stale.placements += 1
	maxk := d.Key{
		lifetime = max(u64), surface = max(u64), frame = max(u64), batch = max(u64),
		layout = max(u64), damage = max(u64), placements = max(u64),
	}
	for pi in 0 ..< 8 {
		p := d.Phase(pi)
		for fi in 0 ..< 6 {
			f := d.Fact(fi)
			fmt.printfln(
				"step %d %d %d %d %d %d %d %d",
				pi, fi,
				int(d.step(k, stale, p, f)), b2i(d.releases(k, stale, p, f)),
				int(d.step(k, k, p, f)), b2i(d.releases(k, k, p, f)),
				int(d.step(maxk, maxk, p, f)), b2i(d.releases(maxk, maxk, p, f)),
			)
		}
	}
	for pi in ([3]int{5, 6, 4}) {
		p := d.Phase(pi)
		for live_is_k in 0 ..< 2 {
			live := k if live_is_k == 1 else stale
			for t2 in 0 ..< 2 {
				for o2 in 0 ..< 2 {
					for a2 in 0 ..< 2 {
						fmt.printfln(
							"pub %d %d %d %d %d %d",
							pi, live_is_k, t2, o2, a2,
							b2i(d.publish(k, k, live, p, .Drained, t2 == 1, o2 == 1, a2 == 1)),
						)
					}
				}
			}
		}
	}
	for pinned in 0 ..< 2 {
		for retired in 0 ..< 2 {
			fmt.printfln("admit %d %d %d", pinned, retired, b2i(d.admit_drain(pinned == 1, retired == 1)))
		}
	}
	events := []d.Key_Event{
		{key = k, fact = .Authorize}, {key = k, fact = .Success},
		{key = k, fact = .Drained}, {key = k, fact = .Drained}, {key = stale, fact = .Drained},
	}
	fmt.printfln("count_rel %d", d.count_releases(k, .Recording, events))
	fmt.printfln("count_rel_gone %d", d.count_releases(k, .Gone, events))
	obs := []d.Observation{
		{key = k, fact = .Success, live = k, token = true, pass_ok = true, open_now = true},
		{key = k, fact = .Drained, live = stale, token = true, pass_ok = true, open_now = true},
		{key = k, fact = .Drained, live = k, token = true, pass_ok = true, open_now = true},
	}
	fmt.printfln("count_pub %d", d.count_publications(k, .Uncertain, obs))
}
