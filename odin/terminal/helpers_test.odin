#+test
package emaki_terminal

import "core:mem"
import "core:testing"

// begin_track wraps the current allocator in a tracking allocator. Declare
// `defer end_track(t, &tr)` FIRST so owners destroyed by later defers are
// released before the leak check runs.
begin_track :: proc(tr: ^mem.Tracking_Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(tr, context.allocator)
	return mem.tracking_allocator(tr)
}

end_track :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator) {
	testing.expectf(t, len(tr.allocation_map) == 0, "%d leaked allocations", len(tr.allocation_map))
	testing.expectf(t, len(tr.bad_free_array) == 0, "%d bad frees", len(tr.bad_free_array))
	mem.tracking_allocator_destroy(tr)
}

// Fail_Alloc fails the fail_at-th (1-based) allocating call after arm().
Fail_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int, // 0 = never
	failed:  bool,
}

fail_alloc_proc :: proc(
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
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.fail_at < 0 || f.calls == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_alloc_make :: proc(f: ^Fail_Alloc, backing: mem.Allocator) -> mem.Allocator {
	f^ = Fail_Alloc{backing = backing}
	return mem.Allocator{procedure = fail_alloc_proc, data = f}
}

arm :: proc(f: ^Fail_Alloc, n: int) {
	f.calls = 0
	f.fail_at = n
	f.failed = false
}

// ---------------------------------------------------------------------------

new_session :: proc(
	t: ^testing.T,
	s: ^Session,
	a: mem.Allocator,
	cwd := "/work/proj",
	home := "/home/u",
	loc := #caller_location,
) {
	err := session_init(s, Config{cwd = cwd, home = home, generation = 7}, a)
	testing.expect_value(t, err, Error.None, loc = loc)
	session_set_focus(s, true)
}

type_text :: proc(t: ^testing.T, s: ^Session, text: string, loc := #caller_location) {
	st, err := session_insert_text(s, text)
	testing.expect_value(t, st, Edit_Status.Applied, loc = loc)
	testing.expect_value(t, err, Error.None, loc = loc)
}

// Submit with a fresh delivery and expect a dispatched request.
submit_request :: proc(t: ^testing.T, s: ^Session, loc := #caller_location) -> Request {
	req, st, err := session_submit(s, s.last_delivery + 1)
	testing.expect_value(t, st, Submit_Status.Dispatched, loc = loc)
	testing.expect_value(t, err, Error.None, loc = loc)
	return req
}

complete_with :: proc(
	t: ^testing.T,
	s: ^Session,
	req: ^Request,
	stdout: string,
	stderr := "",
	loc := #caller_location,
) {
	c := Completion {
		generation = req.generation,
		serial     = req.serial,
		kind       = req.kind,
		stdout     = stdout,
		stderr     = stderr,
	}
	st, err := session_complete(s, c)
	testing.expect_value(t, st, Complete_Status.Applied, loc = loc)
	testing.expect_value(t, err, Error.None, loc = loc)
	request_destroy(req)
}

// Type, submit and complete one command with the given stdout.
run_command :: proc(t: ^testing.T, s: ^Session, cmd, stdout: string, loc := #caller_location) {
	type_text(t, s, cmd, loc)
	req := submit_request(t, s, loc)
	complete_with(t, s, &req, stdout, loc = loc)
}

// Snapshot of the observable state for rollback comparison.
Snap :: struct {
	text:     string,
	p:        uint,
	sel:      Selection_Copy,
	spans:    int,
	history:  int,
	phase:    Phase,
	revision: u64,
	issued:   u64,
	accepted: u64,
	cwd:      string,
}

Selection_Copy :: struct {
	anchor, head: uint,
}

take_snap :: proc(s: ^Session, a: mem.Allocator) -> Snap {
	text := session_text(s)
	cp := make([]u8, len(text), a)
	copy(cp, transmute([]u8)text)
	cwd := make([]u8, len(s.cwd), a)
	copy(cwd, transmute([]u8)s.cwd)
	return Snap {
		text = string(cp),
		p = s.prompt_start,
		sel = {s.selection.anchor, s.selection.head},
		spans = len(s.spans),
		history = len(s.history),
		phase = s.phase,
		revision = s.revision,
		issued = s.issued,
		accepted = s.accepted,
		cwd = string(cwd),
	}
}

free_snap :: proc(sn: ^Snap, a: mem.Allocator) {
	delete(sn.text, a)
	delete(sn.cwd, a)
	sn^ = {}
}

snap_equal :: proc(x, y: Snap) -> bool {
	if x.text != y.text || x.p != y.p || x.sel != y.sel || x.spans != y.spans {
		return false
	}
	if x.history != y.history || x.phase != y.phase || x.revision != y.revision {
		return false
	}
	return x.issued == y.issued && x.accepted == y.accepted && x.cwd == y.cwd
}
