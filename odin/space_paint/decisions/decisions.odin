package decisions

// Pure slot lifetime and texture budget decisions shared by production
// and replay. Phases: 0 idle, 1 reserved, 2 encoded, 3 discard only,
// 4 submitted. Ops: 0 acquire, 1 encode, 2 abort, 3 submit, 4 poll,
// 5 drain. Evidence obs: 0 unavailable, pending or failed, 1 success,
// 2 terminal failure (poll only).

Slot :: struct {
	phase:  int,
	gen:    u64,
	extent: u64,
}

Pin :: struct {
	serial: u64,
	dim:    u64,
}

Code :: enum u8 {
	Ok,
	Closed,
	Busy,
	Stale,
	Exhausted,
	Unavailable,
	Discard,
	Pending,
	Gpu_Error,
}

Event :: struct {
	op:    int,
	idx:   int,
	token: u64,
	dim:   u64,
	obs:   int,
}

State :: struct {
	live:     bool,
	slots:    [2]Slot,
	pins:     [2]Pin,
	status:   Code,
	legal:    bool,
	ceiling:  u64,
	started:  bool,
}

EMPTY_SLOT :: Slot{}
FREE_PIN :: Pin{}

fresh :: proc(ceiling: u64) -> State {
	return State{live = true, status = .Ok, legal = true, ceiling = ceiling, started = true}
}

pin_of :: proc(s: Slot) -> Pin {
	if s.phase == 0 {
		return FREE_PIN
	}
	return Pin{serial = s.gen, dim = s.extent}
}

result :: proc(slots: [2]Slot, live: bool, ev: Event, ceiling: u64) -> Code {
	if !live {
		return .Closed
	}
	if ev.idx < 0 || ev.idx > 1 {
		return .Stale
	}
	s := slots[ev.idx]
	if ev.op == 5 {
		idle := slots[0].phase == 0 && slots[1].phase == 0
		return .Ok if idle else .Busy
	}
	if ev.op == 0 {
		if s.phase != 0 {
			return .Busy
		}
		if s.gen == ceiling {
			return .Exhausted
		}
		return .Unavailable if ev.obs == 0 else .Ok
	}
	if ev.token == 0 || ev.token != s.gen {
		return .Stale
	}
	if ev.op == 1 {
		if s.phase != 1 {
			return .Busy
		}
		return .Discard if ev.obs == 0 else .Ok
	}
	if ev.op == 2 {
		if s.phase == 0 || s.phase == 4 {
			return .Busy
		}
		return .Pending if ev.obs == 0 else .Ok
	}
	if ev.op == 3 {
		if s.phase != 2 {
			return .Busy
		}
		return .Pending if ev.obs == 0 else .Ok
	}
	if ev.op == 4 {
		if s.phase != 4 {
			return .Busy
		}
		if ev.obs == 0 {
			return .Pending
		}
		return .Gpu_Error if ev.obs == 2 else .Ok
	}
	return .Busy
}

advance :: proc(s: Slot, ev: Event, code: Code) -> Slot {
	if code == .Discard {
		return Slot{phase = 3, gen = s.gen, extent = s.extent}
	}
	if code == .Gpu_Error {
		return Slot{phase = 0, gen = s.gen, extent = s.extent}
	}
	if code != .Ok {
		return s
	}
	switch ev.op {
	case 0:
		return Slot{phase = 1, gen = s.gen + 1, extent = ev.dim}
	case 1:
		return Slot{phase = 2, gen = s.gen, extent = s.extent}
	case 3:
		return Slot{phase = 4, gen = s.gen, extent = s.extent}
	case:
		return Slot{phase = 0, gen = s.gen, extent = s.extent}
	}
}

// apply mirrors the model act step: result, advance, pin ledger and the
// legal predicate are all derived from the prior slots and this event.
apply :: proc(st: ^State, ev: Event) -> Code {
	if ev.idx < 0 || ev.idx > 1 {
		st.status = .Stale
		return .Stale
	}
	s := st.slots[ev.idx]
	p := st.pins[ev.idx]
	code := result(st.slots, st.live, ev, st.ceiling)
	n := advance(s, ev, code)
	closing := ev.op == 5 && code == .Ok
	new_pin := ev.op == 0 && code == .Ok
	drop_pin := p.serial > 0 && ev.token == p.serial && ev.obs != 0 &&
		((ev.op == 4 && s.phase == 4) || (ev.op == 2 && s.phase >= 1 && s.phase <= 3))
	next_pin := p
	if new_pin {
		next_pin = Pin{serial = s.gen + 1, dim = ev.dim}
	} else if drop_pin {
		next_pin = FREE_PIN
	}
	legal := true
	if new_pin && p != FREE_PIN {
		legal = false
	}
	if closing && st.pins != ([2]Pin{}) {
		legal = false
	}
	if s.phase != 0 && (n.gen != s.gen || n.extent != s.extent) {
		legal = false
	}
	if s.phase == 4 && !drop_pin && n != s {
		legal = false
	}
	if code != .Ok && code != .Gpu_Error && code != .Discard && n != s {
		legal = false
	}
	if ev.op != 5 && ev.op != 0 && ev.token != s.gen && n != s {
		legal = false
	}
	st.live = st.live && !closing
	if closing {
		st.slots = {}
	} else {
		st.slots[ev.idx] = n
	}
	st.pins[ev.idx] = next_pin
	st.status = code
	st.legal = legal
	return code
}

Usage :: struct {
	count: int,
	bytes: u64,
}

BANK_MAX_COUNT :: 32
BANK_MAX_BYTES :: u64(134217728)
MAX_AXIS_RASTER :: 4096

raster_bytes :: proc(w, h: int) -> u64 {
	if w < 1 || w > MAX_AXIS_RASTER || h < 1 || h > MAX_AXIS_RASTER {
		return 0
	}
	return 4 * u64(w) * u64(h)
}

reserve :: proc(u: Usage, w, h: int) -> (Usage, bool) {
	b := raster_bytes(w, h)
	if b == 0 || u.count < 0 || u.count >= BANK_MAX_COUNT {
		return u, false
	}
	if u.bytes > BANK_MAX_BYTES - b {
		return u, false
	}
	return Usage{count = u.count + 1, bytes = u.bytes + b}, true
}

// book folds reserve over a selected set of raster sizes from zero.
book :: proc(sizes: [][2]int) -> (Usage, bool) {
	u := Usage{}
	for s in sizes {
		v, ok := reserve(u, s.x, s.y)
		if !ok {
			return u, false
		}
		u = v
	}
	return u, true
}

fits :: proc(u: Usage) -> bool {
	return u.count >= 0 && u.count <= BANK_MAX_COUNT && u.bytes <= BANK_MAX_BYTES
}
