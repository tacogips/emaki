#+test
package terminal_process

import "base:runtime"
import "core:mem"
import "core:testing"
import term ".."

// Independent checks. The reference model below is written from the stage table in
// design.md, not from ledger.odin, so a shared misreading is unlikely. No process,
// descriptor or thread is created.

KEY_A :: Key{1, 1, .Run}
KEY_B :: Key{2, 1, .Run} // same serial, newer generation

Ref :: struct {
	phase:    int, // 0 idle, 1 queued, 2 working, 3 published, 4 held
	who:      int, // 0 = A, 1 = B, meaningful when phase != 0
	stop:     bool,
	shut:     bool,
	started:  u64,
	released: u64,
}

EVENT_COUNT :: 11

ref_apply :: proc(r: ^Ref, ev: int) -> int {
	switch ev {
	case 0, 1:
		k := ev
		if r.shut {
			return int(Start_Status.Shutdown)
		}
		if r.phase != 0 {
			return int(Start_Status.Busy)
		}
		r.phase, r.who, r.stop = 1, k, false
		r.started += 1
		return int(Start_Status.Accepted)
	case 2:
		if r.phase == 1 {
			r.phase = 2
			return 1
		}
		return 0
	case 3, 4:
		k := ev - 3
		if r.phase == 0 || r.who != k {
			return int(Stop_Status.Stale)
		}
		if r.phase == 1 || r.phase == 2 {
			r.stop = true
			return int(Stop_Status.Recorded)
		}
		return int(Stop_Status.Late)
	case 5:
		if r.phase == 2 {
			r.phase = 3
			return 1
		}
		return 0
	case 6:
		if r.phase == 3 {
			r.phase = 4
			return 1 + (2 if r.stop else 0)
		}
		return 0
	case 7, 8:
		k := ev - 7
		if r.phase == 4 && r.who == k {
			r.phase, r.stop = 0, false
			r.released += 1
			return 1
		}
		return 0
	case 9:
		r.shut = true
		if r.phase == 1 || r.phase == 2 {
			r.stop = true
		}
		return 0
	case 10:
		if r.phase == 3 {
			r.phase, r.stop = 0, false
			r.released += 1
			return 1
		}
		return 0
	}
	return -1
}

ledger_apply :: proc(l: ^Ledger, ev: int) -> int {
	switch ev {
	case 0:
		return int(ledger_start(l, KEY_A))
	case 1:
		return int(ledger_start(l, KEY_B))
	case 2:
		_, ok := ledger_take(l)
		return 1 if ok else 0
	case 3:
		return int(ledger_stop(l, term.Stop{true, KEY_A.generation, KEY_A.serial}))
	case 4:
		return int(ledger_stop(l, term.Stop{true, KEY_B.generation, KEY_B.serial}))
	case 5:
		return 1 if ledger_publish(l) else 0
	case 6:
		_, stopped, ok := ledger_poll(l)
		if !ok {
			return 0
		}
		return 1 + (2 if stopped else 0)
	case 7:
		return 1 if ledger_release(l, KEY_A) else 0
	case 8:
		return 1 if ledger_release(l, KEY_B) else 0
	case 9:
		ledger_shutdown(l)
		return 0
	case 10:
		return 1 if ledger_discard_published(l) else 0
	}
	return -1
}

ledger_matches_ref :: proc(l: ^Ledger, r: ^Ref) -> bool {
	if int(l.stage) != r.phase || l.stop != r.stop || l.shutdown != r.shut {
		return false
	}
	if l.started != r.started || l.released != r.released {
		return false
	}
	if r.phase != 0 {
		want := KEY_A if r.who == 0 else KEY_B
		if l.key != want {
			return false
		}
	}
	return true
}

@(test)
ledger_agrees_with_independent_model_on_every_sequence :: proc(t: ^testing.T) {
	// All 11^5 event strings, comparing return codes and the whole state after each step.
	total := 1
	for _ in 0 ..< 5 {
		total *= EVENT_COUNT
	}
	for code in 0 ..< total {
		l: Ledger
		r: Ref
		c := code
		for _ in 0 ..< 5 {
			ev := c % EVENT_COUNT
			c /= EVENT_COUNT
			got := ledger_apply(&l, ev)
			want := ref_apply(&r, ev)
			if got != want || !ledger_matches_ref(&l, &r) || !ledger_balanced(&l) {
				testing.fail_now(t, "ledger diverged from the reference model")
			}
		}
	}
}

@(test)
ledger_start_counter_saturation_is_refused_not_wrapped :: proc(t: ^testing.T) {
	l := Ledger {
		started  = max(u64),
		released = max(u64),
	}
	testing.expect_value(t, ledger_start(&l, KEY_A), Start_Status.Invalid)
	testing.expect_value(t, l.stage, Stage.Idle)
	testing.expect_value(t, l.started, max(u64))
}

@(test)
ledger_stale_release_by_older_generation_is_refused :: proc(t: ^testing.T) {
	l: Ledger
	ledger_start(&l, KEY_B)
	ledger_take(&l)
	ledger_publish(&l)
	ledger_poll(&l)
	testing.expect(t, !ledger_release(&l, KEY_A)) // same serial, other generation
	testing.expect_value(t, l.stage, Stage.Held)
	testing.expect(t, ledger_release(&l, KEY_B))
}

// Boundary: the retained-byte cap is inclusive.

cap_script :: proc(n: int, cap: int) -> (res: Exec_Result, reaps: int, closes: int) {
	data := make([]u8, n)
	defer delete(data)
	for i in 0 ..< n {
		data[i] = 'y'
	}
	s := Script {
		out_data   = data,
		chunk      = 3,
		exit_at_ns = 0,
		stop_after = -1,
	}
	cfg := DEFAULT_EXEC_CONFIG
	cfg.max_stream = cap
	res = run_script(&s, cfg)
	return res, s.reaps, s.closes
}

@(test)
exec_cap_boundary_is_inclusive :: proc(t: ^testing.T) {
	exact, reaps1, _ := cap_script(10, 10)
	defer exec_result_destroy(&exact)
	testing.expect_value(t, len(exact.stdout), 10)
	testing.expect(t, !exact.stdout_truncated, "exactly the cap is not truncation")
	testing.expect_value(t, reaps1, 1)

	over, reaps2, closes2 := cap_script(11, 10)
	defer exec_result_destroy(&over)
	testing.expect_value(t, len(over.stdout), 10)
	testing.expect(t, over.stdout_truncated)
	testing.expect_value(t, reaps2, 1)
	testing.expect_value(t, closes2, 2)

	zero, _, _ := cap_script(5, 0)
	defer exec_result_destroy(&zero)
	testing.expect_value(t, len(zero.stdout), 0)
	testing.expect(t, zero.stdout_truncated)
}

@(test)
exec_read_error_closes_stream_flags_truncation_and_reaps :: proc(t: ^testing.T) {
	s := Script {
		exit_at_ns = 0,
		stop_after = -1,
	}
	ops := script_ops(&s)
	ops.read = proc(ctx: rawptr, fd: i32, buf: []u8) -> (int, Read_Status) {
		if fd == 10 {
			return 0, .Error
		}
		return 0, .Eof
	}
	spec := Spec{"/bin/sh", {"sh", "-c", "fixed"}, "/", .Sanitized}
	res := run_exec(&ops, &spec, &s, script_stopped, DEFAULT_EXEC_CONFIG, context.allocator)
	defer exec_result_destroy(&res)
	testing.expect(t, res.stdout_truncated && !res.stderr_truncated)
	testing.expect_value(t, s.closes, 2)
	testing.expect_value(t, s.reaps, 1)
}

@(test)
exec_turn_budget_does_not_starve_the_other_stream :: proc(t: ^testing.T) {
	big := make([]u8, 100_000)
	defer delete(big)
	s := Script {
		out_data   = big,
		err_data   = transmute([]u8)string("e"),
		chunk      = 16 * 1024,
		exit_at_ns = 0,
		stop_after = -1,
	}
	cfg := DEFAULT_EXEC_CONFIG
	cfg.turn_bytes = 16 * 1024
	res := run_script(&s, cfg)
	defer exec_result_destroy(&res)
	testing.expect_value(t, string(res.stderr[:]), "e")
	testing.expect_value(t, len(res.stdout), 100_000)
}

// Allocation failure: capture must not crash, must flag, and cleanup must still run.

failing_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	#partial switch mode {
	case .Free, .Free_All:
		return nil, .None
	}
	return nil, .Out_Of_Memory
}

@(test)
exec_allocation_failure_is_flagged_and_cleanup_completes :: proc(t: ^testing.T) {
	s := Script {
		out_data   = transmute([]u8)string("data"),
		err_data   = transmute([]u8)string("more"),
		exit_at_ns = 0,
		stop_after = -1,
	}
	ops := script_ops(&s)
	spec := Spec{"/bin/sh", {"sh", "-c", "fixed"}, "/", .Sanitized}
	failing := runtime.Allocator {
		procedure = failing_alloc_proc,
		data      = nil,
	}
	res := run_exec(&ops, &spec, &s, script_stopped, DEFAULT_EXEC_CONFIG, failing)
	defer exec_result_destroy(&res)
	testing.expect(t, res.alloc_failed)
	testing.expect(t, res.stdout_truncated && res.stderr_truncated)
	testing.expect_value(t, len(res.stdout), 0)
	testing.expect_value(t, s.reaps, 1)
	testing.expect_value(t, s.closes, 2)
}
