#+test
package emaki_terminal

// Allocation-failure and lifetime tests. Every public operation that allocates is
// failed at each of its allocation points in turn. A failure must report
// Out_Of_Memory, leave every observable field untouched, leak nothing and let the
// same operation succeed on retry. The tracking allocator catches leaks and bad frees.

import "core:mem"
import "core:testing"

Alloc_Op :: enum {
	Insert,
	Paste,
	Backspace,
	Cut,
	History_Up,
	Vim_X,
	Submit_Run,
	Submit_Cd,
	Submit_Clear,
	Submit_Empty,
	Complete_Cd,
	Complete_Output,
	Retire,
}

// Build the pre-state for `op` with all allocations unarmed.
prep_alloc_op :: proc(t: ^testing.T, s: ^Session, a: mem.Allocator, op: Alloc_Op, req: ^Request) {
	new_session(t, s, a)
	run_command(t, s, "one", "1\n")
	p := session_prompt_start(s)
	switch op {
	case .Insert, .Paste, .Backspace, .History_Up:
		type_text(t, s, "dr")
	case .Cut:
		type_text(t, s, "dr")
		session_select(s, p, p + 2)
	case .Vim_X:
		type_text(t, s, "dr")
		session_key(s, "escape", false)
		session_select(s, p, p)
	case .Submit_Run:
		type_text(t, s, "ls")
	case .Submit_Cd:
		type_text(t, s, "cd /q/r")
	case .Submit_Clear:
		type_text(t, s, "clear")
	case .Submit_Empty:
	case .Complete_Cd:
		type_text(t, s, "cd /q/r")
		req^ = submit_request(t, s)
	case .Complete_Output:
		type_text(t, s, "ls")
		req^ = submit_request(t, s)
	case .Retire:
		type_text(t, s, "sleep")
		req^ = submit_request(t, s)
		stop, changed := session_cancel(s)
		testing.expect(t, stop.active && changed)
	}
}

// Only an explicit Out_Of_Memory permits a retry. Every other result must
// commit exactly one document revision and have the expected operation status.
apply_alloc_op :: proc(t: ^testing.T, s: ^Session, op: Alloc_Op, req: ^Request) -> bool {
	rev := session_revision(s)
	history := session_history_len(s)
	err: Error
	switch op {
	case .Insert, .Paste, .Backspace, .Cut:
		st: Edit_Status
		if op == .Insert {
			st, err = session_insert_text(s, "é😀")
		} else if op == .Paste {
			st, err = session_paste(s, "é😀")
		} else if op == .Backspace {
			st, err = session_backspace(s)
		} else {
			st, err = session_cut(s)
		}
		testing.expect_value(t, st, Edit_Status.Failed if err == .Out_Of_Memory else Edit_Status.Applied)
	case .History_Up:
		changed: bool
		changed, err = session_history_step(s, -1)
		testing.expect_value(t, changed, err == .None)
	case .Vim_X:
		res := session_key(s, "x", false)
		err = res.err
		if err == .None {testing.expect(t, res.consumed && res.changed)}
	case .Submit_Run, .Submit_Cd, .Submit_Clear, .Submit_Empty:
		serial := s.next_serial
		out: Request
		status: Submit_Status
		out, status, err = session_submit(s, session_last_delivery(s) + 1)
		dispatch := op == .Submit_Run || op == .Submit_Cd
		if err == .Out_Of_Memory {
			testing.expect_value(t, status, Submit_Status.Failed)
		} else {
			want := Submit_Status.Dispatched
			if op == .Submit_Clear {want = .Cleared}
			if op == .Submit_Empty {want = .Empty}
			testing.expect_value(t, status, want)
			if op != .Submit_Empty {history += 1}
			testing.expect_value(t, session_history_len(s), history)
		}
		if dispatch && err == .None {
			kind, live := session_live(s)
			testing.expect(t, req.allocator.procedure == nil && out.allocator.procedure != nil)
			testing.expect_value(t, out.generation, session_generation(s))
			testing.expect_value(t, out.serial, serial)
			testing.expect_value(t, live, serial)
			testing.expect_value(t, s.next_serial, serial + 1)
			testing.expect_value(t, out.kind, kind)
			testing.expect_value(t, out.kind, Request_Kind.Run if op == .Submit_Run else Request_Kind.Change_Dir)
			testing.expect_value(t, out.command, "ls" if op == .Submit_Run else "cd /q/r")
			testing.expect_value(t, out.path, "" if op == .Submit_Run else "/q/r")
			testing.expect_value(t, out.cwd, session_cwd(s))
			req^ = out
		} else {
			testing.expect(t, out.allocator.procedure == nil && out.serial == 0)
			testing.expect_value(t, s.next_serial, serial)
			if out.allocator.procedure != nil {request_destroy(&out)}
		}
	case .Complete_Cd, .Complete_Output, .Retire:
		st: Complete_Status
		if op == .Retire {
			st, err = session_retire(s, req.generation, req.serial)
		} else {
			c := Completion{generation = req.generation, serial = req.serial, kind = .Run, stdout = "\x1b[31mred\x1b[0m ok\n", stderr = "err"}
			if op == .Complete_Cd {
				c = {generation = req.generation, serial = req.serial, kind = .Change_Dir, stdout = "x\n", cwd = "/q/r"}
			}
			st, err = session_complete(s, c)
		}
		testing.expect_value(t, st, Complete_Status.Failed if err == .Out_Of_Memory else Complete_Status.Applied)
		if err == .None {testing.expect(t, session_phase(s) == .Ready)}
	}
	if err == .Out_Of_Memory {return true}
	testing.expect_value(t, err, Error.None)
	testing.expectf(t, session_revision(s) == rev + 1, "%v must commit once", op)
	return false
}

@(test)
test_alloc_every_operation_is_atomic_under_failure :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	for op in Alloc_Op {
		injected := 0
		for n in 1 ..= 48 {
			f: Fail_Alloc
			fa := fail_alloc_make(&f, a)
			s: Session
			req: Request
			prep_alloc_op(t, &s, fa, op, &req)
			before := take_snap2(&s, a)

			arm(&f, n)
			oom := apply_alloc_op(t, &s, op, &req)
			arm(&f, 0)

			if oom {
				injected += 1
				after := take_snap2(&s, a)
				after.last_delivery = before.last_delivery // a submit consumes its delivery
				testing.expectf(t, snap2_equal(before, after), "op %v, failure %d: state changed", op, n)
				free_snap2(&after, a)
				check_invariants(t, &s)
				testing.expectf(t, !apply_alloc_op(t, &s, op, &req), "op %v, failure %d: retry failed", op, n)
			}
			check_invariants(t, &s)
			free_snap2(&before, a)
			if req.allocator.procedure != nil {
				request_destroy(&req)
			}
			session_destroy(&s)
		}
		testing.expectf(t, injected > 0, "op %v never hit an allocation failure", op)
	}
}

@(test)
test_alloc_destroy_in_every_phase :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	for stage in 0 ..< 6 {
		s: Session
		new_session(t, &s, a)
		req: Request
		run_command(t, &s, "first", "\x1b[32mok\x1b[0m\n")
		type_text(t, &s, "draft")
		session_history_step(&s, -1) // browsing with an owned draft
		switch stage {
		case 1: // Running
			session_history_step(&s, 1)
			req = submit_request(t, &s)
		case 2: // Cancelling
			session_history_step(&s, 1)
			req = submit_request(t, &s)
			session_cancel(&s)
		case 3: // Closed while Running
			session_history_step(&s, 1)
			req = submit_request(t, &s)
			session_close(&s)
		case 4: // Hop capture active
			session_key(&s, "escape", false)
			session_begin_owner(&s, .Hop)
		case 5: // after clear
			session_history_step(&s, 1)
			session_select(&s, session_prompt_start(&s), session_len(&s))
			session_backspace(&s)
			type_text(t, &s, "clear")
			cleared := submit_request_or_clear(t, &s)
			testing.expect(t, cleared)
		}
		check_invariants(t, &s)
		if req.allocator.procedure != nil {
			request_destroy(&req)
		}
		session_destroy(&s)
		testing.expect(t, !s.ready)
	}
}

// Submit and expect the exact `clear` builtin (no request).
submit_request_or_clear :: proc(t: ^testing.T, s: ^Session, loc := #caller_location) -> bool {
	req, st, err := session_submit(s, session_last_delivery(s) + 1)
	testing.expect_value(t, st, Submit_Status.Cleared, loc = loc)
	testing.expect_value(t, err, Error.None, loc = loc)
	testing.expect_value(t, req.kind, Request_Kind.None, loc = loc)
	return st == .Cleared
}

@(test)
test_alloc_repeated_close_and_late_results_are_harmless :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s: Session
	new_session(t, &s, a)
	defer session_destroy(&s)

	type_text(t, &s, "ls")
	req := submit_request(t, &s)
	defer request_destroy(&req)
	stop := session_close(&s)
	testing.expect(t, stop.active && stop.serial == req.serial && stop.generation == req.generation)
	before := take_snap2(&s, a)
	defer free_snap2(&before, a)
	for _ in 0 ..< 3 {
		stop = session_close(&s)
		testing.expect(t, !stop.active)
		st, err := session_complete(&s, Completion{generation = req.generation, serial = req.serial, kind = .Run, stdout = "late\n"})
		testing.expect_value(t, st, Complete_Status.Closed)
		testing.expect_value(t, err, Error.None)
		rst, _ := session_retire(&s, req.generation, req.serial)
		testing.expect_value(t, rst, Complete_Status.Closed)
		cstop, changed := session_cancel(&s)
		testing.expect(t, !cstop.active && !changed)
		tr1 := session_set_focus(&s, true)
		testing.expect(t, !tr1.changed)
		testing.expect(t, !session_begin_owner(&s, .Hop))
		testing.expect(t, !session_begin_owner(&s, .Composing))
		_, ss, _ := session_submit(&s, session_last_delivery(&s) + 1)
		testing.expect_value(t, ss, Submit_Status.Rejected_Phase)
		key := session_key(&s, "x", false)
		testing.expect(t, !key.consumed && !key.changed)
	}
	after := take_snap2(&s, a)
	defer free_snap2(&after, a)
	after.last_delivery = before.last_delivery
	testing.expect(t, snap2_equal(before, after))
	check_invariants(t, &s)
}
