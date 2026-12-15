#+test
package list_nav_consumer

import "core:mem"
import "core:testing"
import nav "emaki:list_nav"

Counter :: struct {
	attempts: int,
}

// Counts every request and refuses it, so a package that allocates also fails
// its own call.
counting_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	c := (^Counter)(allocator_data)
	c.attempts += 1
	return nil, .Out_Of_Memory
}

@(test)
host_scenario :: proc(t: ^testing.T) {
	h := Host {
		query    = "lean",
		shown    = "lean",
		fresh    = true,
		visible  = 3,
		selected = -1,
	}
	d := decide(&h, {name = "down"})
	testing.expect_value(t, d, Decision{.Target, 0, .Down})
	h.selected = 0
	d = decide(&h, {name = "up"})
	testing.expect_value(t, d, Decision{.Target, 0, .Up}) // clamped, still a target
	d = decide(&h, {name = "down", shift = true})
	testing.expect_value(t, d.kind, Decision_Kind.Pass)
	d = decide(&h, {name = "left"})
	testing.expect_value(t, d.kind, Decision_Kind.Pass)
	d = decide(&h, {name = "enter", platform = true})
	testing.expect_value(t, d, Decision{.Target, 0, .Activate})
	h.selected = 2
	d = decide(&h, {name = "enter"})
	testing.expect_value(t, d, Decision{.Target, 2, .Activate})
	h.composing = true
	d = decide(&h, {name = "enter", shift = true})
	testing.expect_value(t, d.kind, Decision_Kind.Pass)
	d = decide(&h, {name = "up"})
	testing.expect_value(t, d.kind, Decision_Kind.Pass)
	h.composing = false
	// The text was edited after the rows were published: claimed, no target.
	h.query = "leans"
	d = decide(&h, {name = "enter"})
	testing.expect_value(t, d, Decision{.No_Target, 0, .Activate})
	// Identical text but a newer generation: the host's freshness gate wins.
	h.query = "lean"
	h.fresh = false
	d = decide(&h, {name = "enter"})
	testing.expect_value(t, d, Decision{.No_Target, 0, .Activate})
	// No rows: arrows are claimed without a target.
	h.fresh = true
	h.visible = 0
	d = decide(&h, {name = "down"})
	testing.expect_value(t, d, Decision{.No_Target, 0, .Down})
	// Blank input with a cleared selection: Enter is claimed, nothing opens.
	h = Host {
		visible  = 3,
		fresh    = true,
		selected = -1,
	}
	d = decide(&h, {name = "enter"})
	testing.expect_value(t, d, Decision{.No_Target, 0, .Activate})
	h.selected = 1
	d = decide(&h, {name = "enter"})
	testing.expect_value(t, d, Decision{.Target, 1, .Activate})
	// A stale high selection repairs on arrow-up.
	h.selected = 9
	d = decide(&h, {name = "up"})
	testing.expect_value(t, d, Decision{.Target, 2, .Up})
}

@(test)
normalized_flags :: proc(t: ^testing.T) {
	// "e" + U+0301 versus "é": different bytes, equal after the host's own
	// normalization. The package only sees the flags.
	i, ok := nav.activation_target("é", "é", nil, 3)
	testing.expect(t, !ok)
	testing.expect_value(t, i, 0)
	d := activate_normalized(true, true, nil, 3)
	testing.expect_value(t, d, Decision{.Target, 0, .Activate})
	d = activate_normalized(true, false, nil, 3)
	testing.expect_value(t, d.kind, Decision_Kind.No_Target)
	d = activate_normalized(false, true, 2, 3)
	testing.expect_value(t, d.kind, Decision_Kind.No_Target)
}

@(test)
public_calls_do_not_allocate :: proc(t: ^testing.T) {
	counter: Counter
	counting := mem.Allocator {
		procedure = counting_proc,
		data      = &counter,
	}
	long := "検索\x00 lean é"
	other := "検索\x00 lean é"
	acc := 0
	{
		context.allocator = counting
		context.temp_allocator = counting
		sels := [?]Maybe(int){nil, -1, 0, 1, 2, 9, max(int)}
		ns := [?]int{min(int), -1, 0, 1, 3, max(int)}
		for sel in sels {
			for n in ns {
				for forward in ([2]bool{false, true}) {
					row, ok := nav.step_index(sel, n, forward)
					acc += row + int(ok)
				}
				row, ok := nav.activation_target(long, long, sel, n)
				acc += row + int(ok)
				row, ok = nav.activation_target(long, other, sel, n)
				acc += row + int(ok)
				row, ok = nav.activation_target_flags(true, true, sel, n)
				acc += row + int(ok)
			}
		}
		for key in nav.Key {
			for modified in ([2]bool{false, true}) {
				for composing in ([2]bool{false, true}) {
					acc += int(nav.list_key(key, modified, composing))
				}
			}
		}
		h := Host {
			query    = long,
			shown    = long,
			fresh    = true,
			visible  = 4,
			selected = 1,
		}
		acc += decide(&h, {name = "enter"}).row
		acc += activate_normalized(true, true, nil, 2).row
	}
	testing.expect_value(t, counter.attempts, 0)
	testing.expect(t, acc != 0)
}
