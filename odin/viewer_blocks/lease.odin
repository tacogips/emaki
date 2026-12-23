package viewer_blocks

// Value decisions for the rich viewer block owner. This package has no
// platform, IO, registry or GPU imports. The native owner in
// document_host/native and the external replay call these same procedures.
//
// A Lease tracks one owner's resource authority. Bind advances the resource
// generation when the source epoch changes. A pin freezes one nonzero
// increasing request serial together with the epoch and generation. While a
// pin is held nothing may be replaced or closed. Only the matching discard
// before submission or the matching terminal report after submission
// releases it. Publication needs a successful terminal report and an
// unchanged live epoch. This models decisions only. It does not prove pixels.

Phase :: enum u8 {
	Idle,
	Pinned,
	Submitted,
}

Status :: enum u8 {
	None,
	Busy, // a pin is held, nothing changed
	Closed,
	Rejected, // wrong phase, wrong serial or zero epoch, nothing changed
	Exhausted, // a counter is at its maximum, nothing changed
	Unbound,
}

Lease :: struct {
	closed:         bool,
	bound:          bool,
	epoch:          u64, // source epoch the resources were prepared for
	generation:     u64, // advances on every replacement
	live_epoch:     u64, // the host's current epoch as last observed
	last_serial:    u64,
	phase:          Phase,
	pin_serial:     u64,
	pin_epoch:      u64,
	pin_generation: u64,
	pins:           u64,
	releases:       u64,
	publications:   u64,
}

// lease_bind prepares resources for a source epoch. The same epoch is a
// cache hit. A different epoch replaces the resources and advances the
// generation. A held pin returns Busy and changes nothing.
lease_bind :: proc(l: ^Lease, epoch: u64) -> Status {
	if l.closed {return .Closed}
	if epoch == 0 {return .Rejected}
	if l.phase != .Idle {return .Busy}
	if l.bound && l.epoch == epoch {
		l.live_epoch = epoch
		return .None
	}
	if l.generation == max(u64) {return .Exhausted}
	l.generation += 1
	l.epoch = epoch
	l.live_epoch = epoch
	l.bound = true
	return .None
}

// lease_observe records an external epoch change. It never touches a pin.
lease_observe :: proc(l: ^Lease, epoch: u64) -> Status {
	if l.closed {return .Closed}
	l.live_epoch = epoch
	return .None
}

// lease_pin starts one request and returns its serial. Zero is never issued.
lease_pin :: proc(l: ^Lease) -> (serial: u64, status: Status) {
	if l.closed {return 0, .Closed}
	if !l.bound {return 0, .Unbound}
	if l.phase != .Idle {return 0, .Busy}
	if l.last_serial == max(u64) {return 0, .Exhausted}
	l.last_serial += 1
	l.phase = .Pinned
	l.pin_serial = l.last_serial
	l.pin_epoch = l.epoch
	l.pin_generation = l.generation
	l.pins += 1
	return l.pin_serial, .None
}

lease_submit :: proc(l: ^Lease, serial: u64) -> Status {
	if l.phase != .Pinned || serial != l.pin_serial {return .Rejected}
	l.phase = .Submitted
	return .None
}

// lease_discard releases an unsubmitted pin.
lease_discard :: proc(l: ^Lease, serial: u64) -> Status {
	if l.phase != .Pinned || serial != l.pin_serial {return .Rejected}
	l.phase = .Idle
	l.releases += 1
	return .None
}

// lease_terminal releases a submitted pin. Publication needs success and
// unchanged authority. A stale success still releases the pin.
lease_terminal :: proc(l: ^Lease, serial: u64, success: bool) -> (publish: bool, status: Status) {
	if l.phase != .Submitted || serial != l.pin_serial {return false, .Rejected}
	l.phase = .Idle
	l.releases += 1
	publish = success && l.pin_epoch == l.live_epoch && l.pin_generation == l.generation
	if publish {l.publications += 1}
	return publish, .None
}

// lease_close is inert when repeated and refuses while a pin is held.
lease_close :: proc(l: ^Lease) -> Status {
	if l.closed {return .None}
	if l.phase != .Idle {return .Busy}
	l.closed = true
	l.bound = false
	return .None
}

// lease_invariants is an independent check used by tests and replay.
lease_invariants :: proc(l: Lease) -> bool {
	held: u64 = 0 if l.phase == .Idle else 1
	if l.pins != l.releases + held {return false}
	if l.publications > l.releases {return false}
	if l.closed && (l.phase != .Idle || l.bound) {return false}
	if l.phase != .Idle {
		if !l.bound || l.pin_serial != l.last_serial || l.pin_epoch != l.epoch || l.pin_generation != l.generation {
			return false
		}
	}
	return l.pin_serial <= l.last_serial
}

// ----- admission and outcomes -----

MAX_BLOCKS :: 64
MAX_TEXT_BYTES :: 64 << 10
MAX_ENCODED_BYTES :: 16 << 20
MAX_VIDEOS :: 2
MAX_DIAGRAMS :: 4
MAX_RASTER_AXIS :: 2048
MAX_RASTER_BYTES :: 16 << 20

// admit_total accepts adding `amount` to `used` only when the sum is
// representable and stays within `cap`. It never wraps.
admit_total :: proc(used, amount, cap: u64) -> bool {
	if amount > cap || used > cap {return false}
	return amount <= cap - used
}

// admit_raster checks one RGBA raster against the per-axis and byte caps.
admit_raster :: proc(width, height: u64, used_bytes: u64) -> bool {
	if width == 0 || height == 0 || width > MAX_RASTER_AXIS || height > MAX_RASTER_AXIS {return false}
	return admit_total(used_bytes, width * height * 4, MAX_RASTER_BYTES)
}

Resource :: enum u8 {
	Present,
	Missing, // no asset supplied for the exact key
	Unavailable, // asset known but cannot be decoded or opened
	Unconfigured, // no owner for this kind
	Over_Cap,
	Stale, // authority changed
	Alloc_Error,
	Backend_Invalid,
	Draw_Error,
}

Outcome :: enum u8 {
	Draw, // the provider may emit and report Drawn on success
	Decline, // Unsupported: nothing was written, the placeholder is drawn
	Fail, // Failed: the whole command is discarded
}

// outcome_for maps a resource state to the typed provider decision.
outcome_for :: proc(r: Resource) -> Outcome {
	switch r {
	case .Present:
		return .Draw
	case .Missing, .Unavailable, .Unconfigured, .Over_Cap:
		return .Decline
	case .Stale, .Alloc_Error, .Backend_Invalid, .Draw_Error:
		return .Fail
	}
	return .Fail
}
