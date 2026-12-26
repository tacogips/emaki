#+build darwin
#+test
package emaki_diagram_window

// Allocation tests with a tracking allocator over the test allocator: every owner has one
// destroy, failed opens leave nothing, steady-state interaction does not grow and the pure
// translation and lifecycle procedures allocate nothing. Fault injection fails the Nth
// allocation of host_open_document (the Host struct itself is allocated first, outside the
// injected allocator, so the unwinding under test is the document owners').

import "core:mem"
import "core:testing"
import input "../diagram_input"
import window "../../vendor/gekko/window"

Fail_Nth :: struct {
	inner:     mem.Allocator,
	countdown: int, // allocations left before failing; negative never fails
	failures:  int,
}

fail_nth_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	s := (^Fail_Nth)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if s.countdown == 0 {
			s.failures += 1
			return nil, .Out_Of_Memory
		}
		if s.countdown > 0 {
			s.countdown -= 1
		}
	}
	return s.inner.procedure(s.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

// Exercises every hook once or more. Outcomes are checked by other tests; here only the
// ownership of whatever the events allocate matters.
workout :: proc(h: ^Host) {
	drag_box(h, 90, 210) // move, undo, redo
	_ = press(h, window.KEY_Z, {.Command})
	_ = press(h, window.KEY_Z, {.Command, .Shift})
	ptr(h, .Down, 10, 10) // marquee over both boxes
	ptr(h, .Drag, 150, 100)
	ptr(h, .Drag, 330, 160)
	ptr(h, .Up, 330, 160)
	_ = press(h, window.KEY_A, {.Command})
	_ = press(h, window.KEY_H) // flips
	_ = press(h, window.KEY_V)
	_ = press(h, window.KEY_Z, {.Command})
	_ = press(h, window.KEY_Z, {.Command})
	ptr(h, .Down, 90, 90, 2) // label draft: multibyte text, backspace, commit
	ptr(h, .Up, 90, 90, 2)
	_ = press(h, 0, {}, "é日")
	_ = press(h, 0, {}, "x")
	_ = press(h, window.KEY_DELETE)
	_ = press(h, window.KEY_RETURN)
	ptr(h, .Down, 90, 90, 2) // and a cancelled one
	ptr(h, .Up, 90, 90, 2)
	_ = press(h, 0, {}, "gone")
	_ = press(h, window.KEY_ESCAPE)
	_ = press(h, window.KEY_2) // insert
	_ = press(h, window.KEY_RIGHT_BRACKET)
	ptr(h, .Down, 20, 200)
	ptr(h, .Drag, 100, 260)
	ptr(h, .Up, 100, 260)
	_ = press(h, window.KEY_3) // connectors between the boxes
	ptr(h, .Down, 100, 90)
	ptr(h, .Drag, 150, 90)
	ptr(h, .Up, 250, 90)
	_ = press(h, window.KEY_4)
	ptr(h, .Down, 100, 60)
	ptr(h, .Drag, 150, 60)
	ptr(h, .Up, 250, 60)
	_ = press(h, window.KEY_1)
	_ = press(h, window.KEY_DELETE) // delete the selection
	_ = press(h, window.KEY_Z, {.Command})
	host_scroll(nil, h, window.Scroll{x = 100, y = 100, dx = 5, dy = -9, precise = true})
	host_scroll(nil, h, window.Scroll{x = 100, y = 100, dy = 2, modifiers = {.Command}})
	_ = press(h, window.KEY_MINUS)
	_ = press(h, window.KEY_EQUAL, {.Shift})
	_ = press(h, window.KEY_0)
	m := h.metrics
	m.scale, m.pixel_w, m.pixel_h, m.revision = 2, int(m.width * 2), int(m.height * 2), m.revision + 1
	host_resize(nil, h, m)
	host_focus(nil, h, false)
	host_focus(nil, h, true)
}

@(test)
workout_leaves_no_allocation_behind :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	for round in 0 ..< 12 {
		h, ok := host_make_open(TWO_BOXES, round % 4 == 3) // every fourth host is read-only
		if !testing.expect(t, ok, "open") {
			return
		}
		testing.expect(t, len(track.allocation_map) > 0, "the host owns allocations while open")
		workout(h)
		if ok2, why := lc_invariants(&h.lc); !ok2 {
			testing.expectf(t, false, "round %d: %s", round, why)
		}
		host_free(h)
		if len(track.allocation_map) != 0 {
			testing.expectf(t, false, "round %d: %d live allocations after destroy (%d bytes)", round, len(track.allocation_map), track.current_memory_allocated)
			return
		}
	}
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
destroy_is_idempotent_and_safe_on_a_never_opened_host :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	h, h_err := host_make(false) // nothing acquired
	assert(h_err == nil)
	host_destroy(h)
	host_destroy(h)
	free(h, h.allocator)
	testing.expect_value(t, len(track.allocation_map), 0)
	h2, ok := host_make_open(SMOKE_FIXTURE, false)
	if !testing.expect(t, ok) {return}
	host_destroy(h2)
	host_destroy(h2) // the second destroy finds nothing owned
	testing.expect(t, .Session not_in h2.up && .Controller not_in h2.up && .Catalog not_in h2.up && .Presenter not_in h2.up)
	free(h2, h2.allocator)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
failed_opens_leave_nothing_whatever_allocation_fails :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	failed_runs, opened := 0, false
	// Every countdown up to 600, then geometrically larger ones until the open succeeds
	// (the builtin catalog makes the full allocation count of an open large).
	n := 0
	for n < 20_000_000 {
		h, h_err := host_make(false)
		assert(h_err == nil)
		fa := Fail_Nth {
			inner     = mem.tracking_allocator(&track),
			countdown = n,
		}
		h.allocator = mem.Allocator{procedure = fail_nth_proc, data = &fa}
		ok := host_open_document(h, TWO_BOXES, "inject")
		if ok {
			opened = true
			testing.expect_value(t, fa.failures, 0)
			testing.expect(t, host_single_authority(h))
			host_free(h)
			testing.expect_value(t, len(track.allocation_map), 0)
			break // every later countdown succeeds as well
		}
		failed_runs += 1
		testing.expectf(t, h.lc.phase != .Live, "n=%d: a failed open never leaves a live lifecycle", n)
		testing.expectf(t, fa.failures > 0, "n=%d: the open failed without an allocation failing: %s", n, diag_text(h))
		host_free(h)
		if len(track.allocation_map) != 0 {
			testing.expectf(t, false, "n=%d: %d live allocations after a failed open", n, len(track.allocation_map))
			return
		}
		n += 1 if n < 600 else n / 8 + 1
	}
	testing.expect(t, opened, "the sweep reached a countdown large enough to open")
	testing.expectf(t, failed_runs > 20, "only %d injected failures: the sweep is not meaningful", failed_runs)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
repeated_edit_undo_redo_does_not_grow_memory :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	h, ok := host_make_open(SMOKE_FIXTURE, false)
	if !testing.expect(t, ok) {return}
	defer host_free(h)
	cycle :: proc(host: ^Host) {
		drag_box(host, 90, 210)
		_ = press(host, window.KEY_Z, {.Command})
		_ = press(host, window.KEY_Z, {.Command, .Shift})
		_ = press(host, window.KEY_Z, {.Command})
	}
	for _ in 0 ..< 30 { // warm up capacities
		cycle(h)
	}
	warm_bytes, warm_live := track.current_memory_allocated, len(track.allocation_map)
	for _ in 0 ..< 400 {
		cycle(h)
	}
	grown := track.current_memory_allocated - warm_bytes
	testing.expectf(t, grown <= 8192, "400 cycles grew live memory by %d bytes", grown)
	testing.expectf(t, len(track.allocation_map) <= warm_live + 8, "live allocation count %d -> %d", warm_live, len(track.allocation_map))
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect(t, h.lc.clean)
}

@(test)
rejected_and_ignored_events_retain_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	h, ok := host_make_open(SMOKE_FIXTURE, true) // read-only: every edit is refused
	if !testing.expect(t, ok) {return}
	defer host_free(h)
	nan := f_nan()
	burst :: proc(host: ^Host, bad: f64) {
		ptr(host, .Up, 90, 90) // orphan release
		ptr(host, .Drag, 100, 100) // drag without press
		ptr(host, .Down, bad, 5)
		ptr(host, .Down, 1.0e12, 5)
		drag_box(host, 90, 210) // refused edit
		_ = press(host, window.KEY_DELETE)
		_ = press(host, window.KEY_Z, {.Command})
		_ = press(host, window.KEY_H)
		_ = press(host, window.KEY_2)
		_ = press(host, window.KEY_S, {.Command})
		_ = press(host, 200) // unknown key
		_ = press(host, 0, {}, "", .Flags_Changed)
		host_scroll(nil, host, window.Scroll{x = bad, dy = 1})
		host_focus(nil, host, true)
		host.busy = true // nested dispatch is dropped
		_ = dispatch(host, input.Key_Event{cmd = .Select_All})
		host.busy = false
	}
	for _ in 0 ..< 10 {
		burst(h, nan)
	}
	before := track.current_memory_allocated
	count := len(track.allocation_map)
	for _ in 0 ..< 500 {
		burst(h, nan)
	}
	testing.expectf(t, track.current_memory_allocated - before <= 512, "retained %d bytes over 500 bursts", track.current_memory_allocated - before)
	testing.expectf(t, len(track.allocation_map) <= count + 2, "allocation count %d -> %d", count, len(track.allocation_map))
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect_value(t, h.io_calls, 0)
}

@(test)
pure_procedures_allocate_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	context.temp_allocator = mem.tracking_allocator(&track)
	rng := u64(777)
	mods_all := [?]window.Modifiers{{}, {.Shift}, {.Command}, {.Control}, {.Option}, {.Command, .Shift}, {.Function}}
	texts := [?]string{"", "a", " ", "é日", "\x01", "😀", ""}
	for _ in 0 ..< 4000 {
		code := u16(xorshift(&rng) % 130)
		mods := mods_all[xorshift(&rng) % len(mods_all)]
		kind := window.Key_Kind(xorshift(&rng) % 3)
		k := window.Key{kind = kind, key_code = code, modifiers = mods, is_repeat = xorshift(&rng) % 5 == 0}
		_ = plan_key(k, texts[xorshift(&rng) % len(texts)], xorshift(&rng) % 2 == 0, xorshift(&rng) % 2 == 0)
		_, _ = plan_scroll(window.Scroll{x = 1, y = 2, dx = f64(i64(xorshift(&rng) % 2000) - 1000), dy = 3, precise = xorshift(&rng) % 2 == 0, modifiers = mods})
		_ = text_printable(texts[xorshift(&rng) % len(texts)])
		_ = metrics_ok(window.Metrics{width = 1, height = 1, scale = 1, pixel_w = int(xorshift(&rng) % 3), pixel_h = 1})
	}
	lc: Lifecycle
	_ = lc_open(&lc, 1, true)
	for i in 0 ..< 3000 {
		switch xorshift(&rng) % 8 {
		case 0:
			_ = lc_changed(&lc, lc.gen + 1, false, false)
		case 1:
			_ = lc_resize(&lc, true)
		case 2:
			d, idx := lc_begin_draw(&lc, u32(i), true)
			if d == .Go {
				lc_prepared(&lc, true)
				_ = lc_encoded(&lc, idx, true)
			}
		case 3:
			_ = lc_reconcile(&lc, u32(i))
		case 4:
			_ = lc_complete(&lc, int(xorshift(&rng) % 2), lc.slots[0].inc, true)
		case 5:
			_ = lc_tick(&lc)
		case 6:
			_, _ = lc_invariants(&lc)
		case 7:
			if lc.failed {
				_ = lc_open(&lc, u64(i) + 2, true)
			}
		}
	}
	testing.expect_value(t, track.total_allocation_count, 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
save_paths_leave_no_allocation_behind :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	fx := fixture_make("allocsave")
	defer fixture_destroy(fx)
	path := fixture_path(fx, "a.jsonl")
	testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	for scenario in 0 ..< 4 {
		h := host_over_file(t, path)
		if h == nil {
			return
		}
		drag_box(h, 90, 210)
		switch scenario {
		case 0: // verified save, then an undo and a second save
			_ = press(h, window.KEY_S, {.Command})
			_ = press(h, window.KEY_Z, {.Command})
			_ = press(h, window.KEY_S, {.Command})
		case 1: // conflict: an external writer changed the file
			testing.expect(t, write_file(path, JSONL_WITH_EXTRA + "\n"))
			_ = press(h, window.KEY_S, {.Command})
			testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
		case 2: // uncertain replacement
			h.fs.hooks.fail_verify = true
			_ = press(h, window.KEY_S, {.Command})
			h.fs.hooks.fail_verify = false
			_ = press(h, window.KEY_S, {.Command}) // disabled
		case 3: // closing with unsaved edits
			lc_close(&h.lc)
			_ = press(h, window.KEY_S, {.Command}) // refused
		}
		host_free(h)
		if len(track.allocation_map) != 0 {
			testing.expectf(t, false, "scenario %d: %d live allocations after destroy", scenario, len(track.allocation_map))
			return
		}
		testing.expect(t, write_file(path, JSONL_WITH_EXTRA))
	}
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// The action menu belongs to h.allocator: nothing may come from context.allocator, every
// injected failure (string clones and dynamic array growth) leaves no leak and a zeroed menu.
@(test)
action_menu_uses_host_allocator_and_cleans_up_every_failure :: proc(t: ^testing.T) {
	base := context.allocator
	ctx_track: mem.Tracking_Allocator
	// Tracker bookkeeping stays on base, so neither tracker records the other's internals.
	mem.tracking_allocator_init(&ctx_track, base, base)
	defer mem.tracking_allocator_destroy(&ctx_track)
	context.allocator = mem.tracking_allocator(&ctx_track)
	menu_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&menu_track, base, base)
	defer mem.tracking_allocator_destroy(&menu_track)
	for read_only in ([?]bool{false, true}) {
		h, ok := host_make_open(SMOKE_FIXTURE, read_only)
		if !testing.expect(t, ok, "open") {
			return
		}
		saved := h.allocator
		failed_runs, built := 0, false
		for n in 0 ..< 400 {
			fa := Fail_Nth {
				inner     = mem.tracking_allocator(&menu_track),
				countdown = n,
			}
			h.allocator = mem.Allocator{procedure = fail_nth_proc, data = &fa}
			before := ctx_track.total_allocation_count
			id, mok := host_action_menu(h)
			testing.expectf(t, ctx_track.total_allocation_count == before, "n=%d: the menu allocated on context.allocator", n)
			if mok {
				built = true
				testing.expect_value(t, fa.failures, 0)
				testing.expect(t, id != 0 && len(h.menu.entries) > 0)
				action_menu_release(h)
			} else {
				failed_runs += 1
				testing.expectf(t, fa.failures > 0, "n=%d: failed without an allocation failing", n)
			}
			testing.expectf(t, len(menu_track.allocation_map) == 0, "n=%d: %d leaked menu allocations", n, len(menu_track.allocation_map))
			testing.expectf(t, h.menu.id == 0 && h.menu.session_epoch == 0 && h.menu.catalog_epoch == 0 && len(h.menu.entries) == 0 && cap(h.menu.entries) == 0, "n=%d: menu not zeroed", n)
			if built {
				break
			}
		}
		h.allocator = saved
		testing.expect(t, built, "the sweep reached a countdown large enough to build the menu")
		testing.expectf(t, failed_runs > 5, "only %d injected failures", failed_runs)
		host_free(h)
	}
	testing.expect_value(t, len(ctx_track.allocation_map), 0)
	testing.expect_value(t, len(menu_track.bad_free_array), 0)
}
