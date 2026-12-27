#+test
package main

import term "../.."
import "base:runtime"
import "core:strings"
import "core:testing"

@(private = "file")
Refuse_All :: struct {
	backing:  runtime.Allocator,
	armed:    bool,
	refusals: int,
}

@(private = "file")
refuse_all :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Refuse_All)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.armed {
			f.refusals += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// A snapshot of the session text that cannot be copied stops the apply before the session or
// the ledger is asked, so the failure cannot be reported as a changed session.
@(test)
refused_snapshot_stops_the_apply :: proc(t: ^testing.T) {
	s, serr := new(State)
	if !testing.expect(t, serr == nil && s != nil) {return}
	defer free(s)
	defer cleanup(s)
	// lifetime: f outlives the allocator below, which is in use until this procedure returns.
	f := Refuse_All{backing = context.allocator}
	context.allocator = {procedure = refuse_all, data = &f}
	steps := [?]Action{{op = "init"}, {op = "mint"}, {op = "start", in_kind = "run"}, {op = "take"}, {op = "publish"}}
	if !testing.expect(t, apply_init(s, steps[0])) {return}
	for a in steps[1:] {
		if !testing.expect(t, apply_step(s, a) && s.ok, a.op) {return}
	}
	// A stale serial: the session must refuse it and keep everything.
	refused := Action{op = "apply", in_gen = 1, in_serial = int(s.last_key.serial) + 1, in_kind = "run"}
	phase := term.session_phase(&s.sess)
	kind, serial := term.session_live(&s.sess)
	text, terr := strings.clone(term.session_text(&s.sess), f.backing)
	if !testing.expect(t, terr == nil && len(text) > 0, "the snapshot is not empty") {return}
	defer delete(text, f.backing)
	ledger := s.l
	f.armed = true
	stepped := apply_step(s, refused)
	f.armed = false
	testing.expect_value(t, f.refusals, 1)
	testing.expect(t, !stepped, "the driver reports the failed copy")
	testing.expect_value(t, s.apply_calls, 0)
	testing.expect_value(t, s.poll_calls, 0)
	testing.expect_value(t, term.session_phase(&s.sess), phase)
	live_kind, live_serial := term.session_live(&s.sess)
	testing.expect(t, live_kind == kind && live_serial == serial && term.session_text(&s.sess) == text)
	testing.expect(t, s.l == ledger)

	// The same action with a valid snapshot reaches the session, which refuses it.
	testing.expect(t, apply_step(s, refused))
	testing.expect_value(t, s.apply_calls, 1)
	testing.expect_value(t, s.poll_calls, 0)
	testing.expect(t, s.apply_contract && !s.ok && term.session_text(&s.sess) == text && s.l == ledger)
}
