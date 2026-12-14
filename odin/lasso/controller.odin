package lasso

// Revision-gated lasso controller. One serialized, non-reentrant owner:
// the host calls it from a single thread and never from inside a call.
// States are Idle, Drawing and Pending. A stroke token increases across
// terminal resets; delayed events (publish, tick) carry the token they were
// scheduled for and obsolete tokens are ignored before any input is read.

Phase :: enum u8 {
	Idle,
	Drawing,
	Pending,
}

Cancel_Reason :: enum u8 {
	None,
	Escape,
	Invalid_Polygon,
	Stale_Layout,
}

Event_Kind :: enum u8 {
	None,
	Emitted,
	Cancelled,
}

// Event is the single terminal result of one call. The caller owns
// selection (when Emitted) and releases it with selection_destroy.
Event :: struct {
	kind:      Event_Kind,
	token:     u64,
	reason:    Cancel_Reason,
	selection: Selection,
}

// Surface is what the host offers for one attempt. Absence is explicit: a
// missing frame or snapshot is not revision zero. The host certifies the
// frame is current for its layout inputs and pairs it with the matching
// document snapshot; emission requires the two revisions to be equal.
Surface :: struct {
	frame:    Maybe(Frame),
	snapshot: Maybe(Snapshot),
}

MAX_TICKS :: 2

Controller :: struct {
	allocator:      Allocator,
	phase:          Phase,
	token:          u64, // last issued token; 0 before the first stroke
	points:         []Point, // allocated storage, owned
	count:          uint, // samples in use
	ticks:          u8, // delivered frame ticks while Pending (0 or 1)
	start_revision: Maybe(u64), // provenance only
}

controller_init :: proc(c: ^Controller, a: Allocator) {
	c^ = Controller {
		allocator = a,
	}
}

// controller_destroy releases the point storage without emitting anything and
// zeros the owner; a destroyed controller must be re-initialized.
controller_destroy :: proc(c: ^Controller) {
	free_n(c.points, c.allocator)
	c^ = {}
}

controller_phase :: proc(c: ^Controller) -> Phase {
	return c.phase
}

controller_token :: proc(c: ^Controller) -> u64 {
	return c.token
}

controller_ticks :: proc(c: ^Controller) -> u8 {
	return c.ticks
}

// controller_points borrows the staged samples until the next call.
controller_points :: proc(c: ^Controller) -> []Point {
	return c.points[:c.count]
}

@(private)
retire :: proc(c: ^Controller) {
	free_n(c.points, c.allocator)
	c.points = nil
	c.count = 0
	c.ticks = 0
	c.start_revision = nil
	c.phase = .Idle
}

@(private)
cancel :: proc(c: ^Controller, reason: Cancel_Reason) -> Event {
	ev := Event {
		kind   = .Cancelled,
		token  = c.token,
		reason = reason,
	}
	retire(c)
	return ev
}

@(private)
emit :: proc(c: ^Controller, sel: Selection) -> Event {
	ev := Event {
		kind      = .Emitted,
		token     = c.token,
		selection = sel,
	}
	retire(c)
	return ev
}

// ensure_room guarantees space for `extra` more samples, atomically: on
// failure the old storage and count are untouched.
@(private)
ensure_room :: proc(c: ^Controller, extra: uint) -> Error {
	need, ok := add_checked(c.count, extra)
	if !ok {
		return .Overflow
	}
	if need <= uint(len(c.points)) {
		return .None
	}
	capacity := max(8, uint(len(c.points)))
	for capacity < need {
		if capacity > max(uint) / 2 {
			return .Overflow
		}
		capacity *= 2
	}
	grown, err := alloc_n(Point, capacity, c.allocator)
	if err != .None {
		return err
	}
	copy(grown, c.points[:c.count])
	free_n(c.points, c.allocator)
	c.points = grown
	return .None
}

// attempt tries one emission. ready is false for every unavailable cause:
// no frame, no snapshot, unequal revisions (checked before any read) and a
// missing hit block. Hard errors are returned as err and never as
// unavailability.
@(private)
attempt :: proc(c: ^Controller, s: Surface) -> (sel: Selection, ready: bool, err: Error) {
	frame, has_frame := s.frame.?
	snap, has_snap := s.snapshot.?
	if !has_frame || !has_snap || frame.revision != snap.revision {
		return {}, false, .None
	}
	sel, err = extract(c.points[:c.count], frame.targets, snap.blocks, c.allocator)
	if err == .Missing_Block {
		return {}, false, .None
	}
	if err != .None {
		return {}, false, err
	}
	return sel, true, .None
}

// controller_start begins a stroke at the first local sample. A missing
// sample (no bounds) is ignored. Replacing a Drawing stroke is silent;
// replacing a Pending one returns one Stale_Layout cancellation for the old
// token. Failure leaves the old stroke untouched.
controller_start :: proc(c: ^Controller, sample: Maybe(Point), start_revision: Maybe(u64) = nil) -> (ev: Event, err: Error) {
	p, ok := sample.?
	if !ok {
		return {}, .None
	}
	if c.token == max(u64) {
		return {}, .Overflow
	}
	buf, alloc_err := alloc_n(Point, 8, c.allocator)
	if alloc_err != .None {
		return {}, alloc_err
	}
	if c.phase == .Pending {
		ev = Event {
			kind   = .Cancelled,
			token  = c.token,
			reason = .Stale_Layout,
		}
	}
	free_n(c.points, c.allocator)
	c.points = buf
	c.points[0] = p
	c.count = 1
	c.ticks = 0
	c.token += 1
	c.phase = .Drawing
	c.start_revision = start_revision
	return ev, .None
}

// controller_move appends one sample while Drawing.
controller_move :: proc(c: ^Controller, sample: Maybe(Point)) -> Error {
	p, ok := sample.?
	if !ok || c.phase != .Drawing {
		return .None
	}
	if err := ensure_room(c, 1); err != .None {
		return err
	}
	c.points[c.count] = p
	c.count += 1
	return .None
}

// controller_release ends drawing. The optional final sample is included
// once. Fewer than three samples cancel Invalid_Polygon; otherwise the
// points freeze and one attempt runs with zero ticks. Unavailable stays
// Pending. A hard error restores Drawing with the points as before the call,
// so a retry appends the endpoint exactly once.
controller_release :: proc(c: ^Controller, last: Maybe(Point), s: Surface) -> (ev: Event, err: Error) {
	if c.phase != .Drawing {
		return {}, .None
	}
	p, has_last := last.?
	extra: uint = 1 if has_last else 0
	total, ok := add_checked(c.count, extra)
	if !ok {
		return {}, .Overflow
	}
	if total < 3 {
		return cancel(c, .Invalid_Polygon), .None
	}
	if has_last {
		if rerr := ensure_room(c, 1); rerr != .None {
			return {}, rerr
		}
		c.points[c.count] = p
		c.count += 1
	}
	sel, ready, aerr := attempt(c, s)
	if aerr != .None {
		if has_last {
			c.count -= 1
		}
		return {}, aerr
	}
	if !ready {
		c.phase = .Pending
		c.ticks = 0
		return {}, .None
	}
	return emit(c, sel), .None
}

// controller_publish retries immediately for the pending stroke `token`
// without advancing the tick budget.
controller_publish :: proc(c: ^Controller, token: u64, s: Surface) -> (ev: Event, err: Error) {
	if c.phase != .Pending || token != c.token {
		return {}, .None
	}
	sel, ready, aerr := attempt(c, s)
	if aerr != .None {
		return {}, aerr
	}
	if !ready {
		return {}, .None
	}
	return emit(c, sel), .None
}

// controller_tick delivers one frame tick for `token`: it retries, and a
// miss on the second tick cancels Stale_Layout. A hard error leaves the
// tick budget unchanged.
controller_tick :: proc(c: ^Controller, token: u64, s: Surface) -> (ev: Event, err: Error) {
	if c.phase != .Pending || token != c.token {
		return {}, .None
	}
	sel, ready, aerr := attempt(c, s)
	if aerr != .None {
		return {}, aerr
	}
	if ready {
		return emit(c, sel), .None
	}
	if c.ticks + 1 >= MAX_TICKS {
		return cancel(c, .Stale_Layout), .None
	}
	c.ticks += 1
	return {}, .None
}

// controller_escape cancels a Drawing or Pending stroke once.
controller_escape :: proc(c: ^Controller) -> Event {
	if c.phase == .Idle {
		return {}
	}
	return cancel(c, .Escape)
}
