#+test
#+build darwin
package file_editor_tests

import "base:runtime"
import "core:testing"
import ed "../../odin/editor"
import fe "../../odin/file_editor"
import hl "../../odin/highlight"
import fx "fixture"

// Fail_Alloc fails exactly one allocation, the fail_at-th request counted from calls = 0.
// The editor heightmap traps on failure, so the session gets a separate reliable map
// allocator and only the recoverable owners see injected failures.
Fail_Alloc :: struct {
	backing:  runtime.Allocator,
	calls:    int,
	fail_at:  int,
	injected: int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.fail_at != 0 && f.calls == f.fail_at {
			f.injected += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

failing :: proc(f: ^Fail_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = fail_proc, data = f}
}

SWEEP_LIMIT :: 600

@(test)
init_allocation_sweep_never_leaks_or_half_initializes :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	passes := 0
	for n in 1 ..< SWEEP_LIMIT {
		fa := Fail_Alloc {
			backing = context.allocator,
			fail_at = n,
		}
		cfg := fe.Config {
			root          = w.root,
			cwd           = w.root,
			argv          = {"bin", "a.txt"},
			host          = fx.host_of(&w.f),
			map_allocator = context.allocator,
		}
		s: fe.Session
		err := fe.session_init(&s, cfg, failing(&fa))
		if err == .None {
			startup := fe.session_startup_error(&s)
			testing.expect(t, startup == .None || startup == .Allocation)
			if startup == .Allocation {
				testing.expect_value(t, ed.engine_text(fe.session_engine(&s)), "")
			} else {
				testing.expect_value(t, ed.engine_text(fe.session_engine(&s)), "a\n")
			}
			testing.expect_value(t, fe.session_destroy(&s), fe.Error.None)
		} else {
			testing.expect_value(t, err, fe.Error.Allocation)
		}
		if fa.injected == 0 {
			break
		}
		passes += 1
	}
	testing.expect(t, passes > 3, "the sweep injected too few failures to mean anything")
	testing.expect(t, passes < SWEEP_LIMIT - 1, "the sweep never completed without a failure")
}

@(test)
open_and_save_allocation_sweeps_keep_state_and_disk :: proc(t: ^testing.T) {
	w: World
	if !world_begin(t, &w) {return}
	defer world_end(&w)
	fx.put(w.root, "a.txt", "a\n")
	fx.put(w.root, "o.txt", "other\n")
	opens, saves, save_as := 0, 0, 0

	for n in 1 ..< SWEEP_LIMIT {
		fa := Fail_Alloc {
			backing = context.allocator,
		}
		if !start(t, &w, {"bin", "a.txt"}, alloc = failing(&fa), map_alloc = context.allocator) {return}
		w.f.open_pick = fx.pick(path_of(&w, "o.txt"))
		before := snap(&w)
		fa.fail_at = fa.calls + n
		out := fe.dispatch(&w.s, fe.Cmd_Open{})
		injected := fa.injected > 0
		if injected {
			opens += 1
		}
		if out.kind != .Done {
			expect_outcome(t, out, .Failed, .Allocation)
			expect_snap(t, &w, before)
			// The same command succeeds afterwards.
			expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Open{}), .Done)
		}
		testing.expect_value(t, text_of(&w), "other\n")
		fe.session_destroy(&w.s)
		w.up = false
		if !injected {
			break
		}
	}

	for n in 1 ..< SWEEP_LIMIT {
		fx.put(w.root, "a.txt", "a\n")
		fa := Fail_Alloc {
			backing = context.allocator,
		}
		if !start(t, &w, {"bin", "a.txt"}, alloc = failing(&fa), map_alloc = context.allocator) {return}
		append_text(t, &w, "x")
		before := snap(&w)
		fa.fail_at = fa.calls + n
		out := fe.dispatch(&w.s, fe.Cmd_Save{})
		injected := fa.injected > 0
		if injected {
			saves += 1
		}
		if out.kind == .Done {
			testing.expect_value(t, disk(&w, "a.txt"), "a\nx") // a swallowed title allocation failure
		} else {
			if out.err == .Post_Publish {
				// The allocation for the verification read failed after the rename.
				testing.expect_value(t, disk(&w, "a.txt"), "a\nx")
				testing.expect(t, fe.session_save_blocked(&w.s))
				testing.expect(t, fe.session_dirty(&w.s))
			} else {
				expect_outcome(t, out, .Failed, .Allocation)
				expect_snap(t, &w, before)
				testing.expect_value(t, disk(&w, "a.txt"), "a\n")
				testing.expect_value(t, len(fx.names(w.root, "")), 2) // a.txt, o.txt and no staging
				expect_outcome(t, fe.dispatch(&w.s, fe.Cmd_Save{}), .Done)
				testing.expect_value(t, disk(&w, "a.txt"), "a\nx")
			}
		}
		fe.session_destroy(&w.s)
		w.up = false
		if !injected {
			break
		}
	}

	// Save As that changes the language runs the staged clone path.
	for n in 1 ..< SWEEP_LIMIT {
		fx.remove(w.root, "b.rs")
		fa := Fail_Alloc {
			backing = context.allocator,
		}
		if !start(t, &w, {"bin"}, alloc = failing(&fa), map_alloc = context.allocator) {return}
		append_text(t, &w, "fn x() {}\n")
		w.f.save_pick = fx.pick(path_of(&w, "b.rs"))
		before := snap(&w)
		fa.fail_at = fa.calls + n
		out := fe.dispatch(&w.s, fe.Cmd_Save_As{})
		injected := fa.injected > 0
		if injected {
			save_as += 1
		}
		final := out
		if out.kind != .Done {
			if out.err == .Post_Publish {
				testing.expect_value(t, disk(&w, "b.rs"), "fn x() {}\n")
			} else {
				expect_outcome(t, out, .Failed, .Allocation)
				expect_snap(t, &w, before)
				testing.expect(t, !fx.exists(w.root, "b.rs"))
				final = fe.dispatch(&w.s, fe.Cmd_Save_As{})
				expect_outcome(t, final, .Done)
			}
		}
		if final.kind == .Done {
			testing.expect_value(t, ed.engine_language(fe.session_engine(&w.s)), hl.Language_Id.Rust)
		}
		fe.session_destroy(&w.s)
		w.up = false
		if !injected {
			break
		}
	}
	testing.expect(t, opens > 3 && saves > 3 && save_as > 3, "the sweeps injected too few failures")
}
