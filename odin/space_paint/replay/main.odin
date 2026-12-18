package main

// Quint replay of paint.qnt through the production decisions reducer.
// Only op, idx, token, dimArg and obs drive operations; status, live,
// legal, slots and pins are read back from a fresh reducer (ceiling 4)
// and compared, with shadow pins and legality reconstructed
// independently from the actual prior ledger and each event.

import "core:fmt"
import "core:mem"
import "core:os"
import dec "../decisions"
import q "../../../vendor/raven/quint-odin"

VARS := []string{"slots", "pins", "live", "op", "idx", "token", "dimArg", "obs", "status", "legal"}

Exp_Slot :: struct {
	ph:     int,
	gen:    int,
	extent: int,
}

Exp_Pin :: struct {
	serial: int,
	dim:    int,
}

Action :: struct {
	op:     string,
	idx:    int,
	token:  int,
	dim:    int,
	obs:    int,
}

Expected :: struct {
	op:     string,
	idx:    int,
	token:  int,
	dim:    int,
	obs:    int,
	status: string,
	live:   bool,
	legal:  bool,
	slots:  [2]Exp_Slot,
	pins:   [2]Exp_Pin,
}

State :: struct {
	red:       dec.State,
	ind_pins:  [2]dec.Pin,
	ind_legal: bool,
	started:   bool,
	op:        string,
	idx:       int,
	token:     int,
	dim:       int,
	obs:       int,
}

fault :: proc(msg: string) -> q.Decode_Error {
	return q.Decode_Fault{.Type_Mismatch, msg, 0}
}

get_int :: proc(row: q.Record, name: string) -> (int, q.Decode_Error) {
	raw, e := q.require_field(row, name)
	if e != nil {
		return 0, q.in_field(e, name)
	}
	n, e2 := q.expect_int(raw, int)
	if e2 != nil {
		return 0, q.in_field(e2, name)
	}
	return n, nil
}

range_int :: proc(v: int, lo, hi: int) -> q.Decode_Error {
	if v < lo || v > hi {
		return fault("integer out of range")
	}
	return nil
}

in_range :: proc(v: int, lo, hi: int, field: string) -> q.Decode_Error {
	if e := range_int(v, lo, hi); e != nil {
		return q.in_field(e, field)
	}
	return nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	_ = a
	q.require_exact_fields(row, VARS) or_return
	opv, e0 := q.require_field(row, "op")
	if e0 != nil {
		return {}, q.in_field(e0, "op")
	}
	r.op = q.expect_string(opv) or_return
	r.idx = get_int(row, "idx") or_return
	if e := in_range(r.idx, 0, 1, "idx"); e != nil {
		return {}, e
	}
	r.token = get_int(row, "token") or_return
	if e := in_range(r.token, 0, 4, "token"); e != nil {
		return {}, e
	}
	r.dim = get_int(row, "dimArg") or_return
	if e := in_range(r.dim, 0, 2, "dimArg"); e != nil {
		return {}, e
	}
	r.obs = get_int(row, "obs") or_return
	if e := in_range(r.obs, 0, 2, "obs"); e != nil {
		return {}, e
	}
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	_ = a
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.idx = get_int(row, "idx") or_return
	r.token = get_int(row, "token") or_return
	r.dim = get_int(row, "dimArg") or_return
	r.obs = get_int(row, "obs") or_return
	r.status = q.expect_string(q.field_value(row, "status")) or_return
	livev, e1 := q.require_field(row, "live")
	if e1 != nil {
		return {}, q.in_field(e1, "live")
	}
	r.live = q.expect_bool(livev) or_return
	legalv, e2 := q.require_field(row, "legal")
	if e2 != nil {
		return {}, q.in_field(e2, "legal")
	}
	r.legal = q.expect_bool(legalv) or_return
	sraw, e3 := q.require_field(row, "slots")
	if e3 != nil {
		return {}, q.in_field(e3, "slots")
	}
	slots := q.expect_list(sraw) or_return
	if len(slots) != 2 {
		return {}, q.in_field(fault("slots length is not 2"), "slots")
	}
	for item, i in slots {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"ph", "gen", "extent"}) or_return
		ph := get_int(rec, "ph") or_return
		gen := get_int(rec, "gen") or_return
		ext := get_int(rec, "extent") or_return
		if e := in_range(ph, 0, 4, "slots/ph"); e != nil {
			return {}, q.in_index(e, i)
		}
		if e := in_range(gen, 0, 4, "slots/gen"); e != nil {
			return {}, q.in_index(e, i)
		}
		if e := in_range(ext, 0, 2, "slots/extent"); e != nil {
			return {}, q.in_index(e, i)
		}
		r.slots[i] = Exp_Slot{ph = ph, gen = gen, extent = ext}
	}
	praw, e4 := q.require_field(row, "pins")
	if e4 != nil {
		return {}, q.in_field(e4, "pins")
	}
	pins := q.expect_list(praw) or_return
	if len(pins) != 2 {
		return {}, q.in_field(fault("pins length is not 2"), "pins")
	}
	for item, i in pins {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"serial", "dim"}) or_return
		ser := get_int(rec, "serial") or_return
		dim := get_int(rec, "dim") or_return
		if e := in_range(ser, 0, 4, "pins/serial"); e != nil {
			return {}, q.in_index(e, i)
		}
		if e := in_range(dim, 0, 2, "pins/dim"); e != nil {
			return {}, q.in_index(e, i)
		}
		r.pins[i] = Exp_Pin{serial = ser, dim = dim}
	}
	return r, nil
}

op_code :: proc(op: string) -> (int, bool) {
	switch op {
	case "acquire":
		return 0, true
	case "encode":
		return 1, true
	case "abort":
		return 2, true
	case "submit":
		return 3, true
	case "poll":
		return 4, true
	case "drain":
		return 5, true
	}
	return -1, false
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if s.started || a.op != "init" || a.idx != 0 || a.token != 0 || a.dim != 0 || a.obs != 0 {
		return false
	}
	s.red = dec.fresh(4)
	s.ind_pins = {}
	s.ind_legal = true
	s.started = true
	s.op = a.op
	s.idx = a.idx
	s.token = a.token
	s.dim = a.dim
	s.obs = a.obs
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.started {
		return false
	}
	code_op, known := op_code(a.op)
	if !known {
		return false
	}
	if a.idx < 0 || a.idx > 1 || a.token < 0 || a.token > 4 {
		return false
	}
	if a.op == "acquire" {
		if a.token != 0 || a.dim < 1 || a.dim > 2 || a.obs > 1 {
			return false
		}
	} else if a.op == "drain" {
		if a.token != 0 || a.dim != 0 || a.obs != 0 {
			return false
		}
	} else if a.op == "poll" {
		if a.dim != 0 || a.obs > 2 {
			return false
		}
	} else {
		if a.dim != 0 || a.obs > 1 {
			return false
		}
	}
	prior_slots := s.red.slots
	prior_pins := s.ind_pins
	ev := dec.Event{op = code_op, idx = a.idx, token = u64(a.token), dim = u64(a.dim), obs = a.obs}
	code := dec.apply(&s.red, ev)
	// Independent shadow reconstruction from the actual prior ledger.
	slot := prior_slots[a.idx]
	p := prior_pins[a.idx]
	is_drain := a.op == "drain"
	is_acquire := a.op == "acquire"
	is_poll := a.op == "poll"
	is_abort := a.op == "abort"
	closing := is_drain && code == .Ok
	new_pin := is_acquire && code == .Ok
	drop_pin := p.serial > 0 && u64(a.token) == p.serial && a.obs != 0 &&
		((is_poll && slot.phase == 4) || (is_abort && slot.phase >= 1 && slot.phase <= 3))
	next_pin := p
	if new_pin {
		next_pin = dec.Pin{serial = slot.gen + 1, dim = u64(a.dim)}
	} else if drop_pin {
		next_pin = dec.FREE_PIN
	}
	s.ind_pins = prior_pins
	s.ind_pins[a.idx] = next_pin
	// Legality is computed from the actual post-state slot, not a
	// locally recomputed advance. On closing drain the reducer
	// zeroes both slots after the advance; the model's legal
	// predicate evaluates the advance itself (prior gen/extent
	// with idle phase), so use that form for the closing step.
	actual_post := s.red.slots[a.idx]
	if closing {
		actual_post = dec.Slot{phase = 0, gen = slot.gen, extent = slot.extent}
	}
	legal := true
	if new_pin && p != dec.FREE_PIN {
		legal = false
	}
	if closing && prior_pins != ([2]dec.Pin{}) {
		legal = false
	}
	if slot.phase != 0 && (actual_post.gen != slot.gen || actual_post.extent != slot.extent) {
		legal = false
	}
	if slot.phase == 4 && !drop_pin && actual_post != slot {
		legal = false
	}
	if code != .Ok && code != .Gpu_Error && code != .Discard && actual_post != slot {
		legal = false
	}
	if !is_drain && !is_acquire && u64(a.token) != slot.gen && actual_post != slot {
		legal = false
	}
	s.ind_legal = legal
	s.op = a.op
	s.idx = a.idx
	s.token = a.token
	s.dim = a.dim
	s.obs = a.obs
	return true
}

status_name :: proc(c: dec.Code) -> string {
	switch c {
	case .Ok:
		return "ok"
	case .Closed:
		return "closed"
	case .Busy:
		return "busy"
	case .Stale:
		return "stale"
	case .Exhausted:
		return "exhausted"
	case .Unavailable:
		return "unavailable"
	case .Discard:
		return "discard"
	case .Pending:
		return "pending"
	case .Gpu_Error:
		return "gpuError"
	}
	return "?"
}

cf :: proc(diffs: ^[dynamic]q.Field_Diff, ok: ^bool, field: string, want, got: $T) {
	if !q.check_field(diffs, field, want, got) {
		ok^ = false
	}
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	cf(diffs, &ok, "op", e.op, s.op)
	cf(diffs, &ok, "idx", e.idx, s.idx)
	cf(diffs, &ok, "token", e.token, s.token)
	cf(diffs, &ok, "dimArg", e.dim, s.dim)
	cf(diffs, &ok, "obs", e.obs, s.obs)
	cf(diffs, &ok, "status", e.status, status_name(s.red.status))
	cf(diffs, &ok, "live", e.live, s.red.live)
	cf(diffs, &ok, "legal", e.legal, s.ind_legal)
	cf(diffs, &ok, "legal.producer", s.ind_legal, s.red.legal)
	// Quint safe invariant checked on the actual reducer state:
	// legal (both the independent shadow and the producer), and
	// closed implies empty slots, generations and phases in
	// range, and a pin exactly mirroring every live slot.
	safe_ok := s.ind_legal && s.red.legal
	for i in 0 ..< 2 {
		sl := s.red.slots[i]
		pin := s.red.pins[i]
		if !s.red.live && sl != dec.EMPTY_SLOT {
			safe_ok = false
		}
		if sl.gen > s.red.ceiling || sl.phase < 0 || sl.phase > 4 {
			safe_ok = false
		}
		if sl.phase == 0 {
			if pin != dec.FREE_PIN {
				safe_ok = false
			}
		} else {
			if pin.serial != sl.gen || sl.gen == 0 || pin.dim != sl.extent || (pin.dim != 1 && pin.dim != 2) {
				safe_ok = false
			}
		}
	}
	cf(diffs, &ok, "safe", true, safe_ok)
	for i in 0 ..< 2 {
		cf(diffs, &ok, fmt.tprintf("slots[%d].ph", i), e.slots[i].ph, s.red.slots[i].phase)
		cf(diffs, &ok, fmt.tprintf("slots[%d].gen", i), e.slots[i].gen, int(s.red.slots[i].gen))
		cf(diffs, &ok, fmt.tprintf("slots[%d].extent", i), e.slots[i].extent, int(s.red.slots[i].extent))
		cf(diffs, &ok, fmt.tprintf("pins[%d].serial", i), e.pins[i].serial, int(s.ind_pins[i].serial))
		cf(diffs, &ok, fmt.tprintf("pins[%d].dim", i), e.pins[i].dim, int(s.ind_pins[i].dim))
		cf(diffs, &ok, fmt.tprintf("pins[%d].serial.producer", i), int(s.ind_pins[i].serial), int(s.red.pins[i].serial))
		cf(diffs, &ok, fmt.tprintf("pins[%d].dim.producer", i), int(s.ind_pins[i].dim), int(s.red.pins[i].dim))
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	s^ = {}
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", os.args[0])
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	driver := q.Driver(State, Expected, Action) {
		name = "space_paint",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
	passed := 0
	code := 0
	for path in os.args[1:] {
		f: q.Failure
		if q.replay_file(driver, path, &f) {
			passed += 1
			continue
		}
		q.print_failure(f, os.args[0])
		q.destroy_failure(&f)
		code = 1
		break
	}
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		os.exit(3)
	}
	if code == 0 {
		fmt.printfln("Replayed %d traces", passed)
	}
	os.exit(code)
}
