package media_playback

// Deterministic drive reducer (port of kit/media/driver.rs). It reads no clock,
// touches no thread, store or provider. The interpreter answers each Action with
// one Input and owns frame bytes keyed by slot.
//
// Interpreter contract:
//   Open    -> Opened{err}            (a failed open owes no Close)
//   Read    -> Item{item, slot, pts_ms, elapsed_ms, err}
//   Wait    -> Wake{elapsed_ms}
//   Show    -> Ack{accepted}          (the lease moves into delivery, even if rejected)
//   Release -> Done{elapsed_ms}       (drops the unseen lease of Action.slot)
//   Close   -> Done
//   Cancel may replace any pending answer. With an outstanding Show,
//   Cancel.accepted tells whether the lease was already delivered.
//   After Item(Frame) the interpreter adopts the lease only when Drive.took is
//   set; otherwise it releases the incoming frame itself.

import "../rich"

Request :: struct {
	start_slot, estimated_end: u64,
	playing, exact_end, pin_first: bool,
	info:                      Info,
}

Outcome_Kind :: enum u8 {
	None,
	Stopped,
	Failed,
	Ended,
}

Outcome :: struct {
	kind: Outcome_Kind,
	last: rich.Opt(u64),
	err:  Error,
}

Input_Kind :: enum u8 {
	Start,
	Opened,
	Item,
	Wake,
	Ack,
	Done,
	Cancel,
}

Input :: struct {
	kind:                        Input_Kind,
	item:                        Item_Kind,
	slot, pts_ms, elapsed_ms:    u64,
	err:                         Error,
	accepted:                    bool,
}

Action_Kind :: enum u8 {
	None,
	Open,
	Read,
	Wait,
	Show,
	Release,
	Close,
	Finish,
}

Action :: struct {
	kind:    Action_Kind,
	slot:    u64,
	wait_ms: u64,
	outcome: Outcome,
}

Read_Mode :: enum u8 {
	Normal,
	Lookahead,
	Paused_Check,
	Recovery,
}

WAIT_SLICE_MS :: 10

Drive :: struct {
	request:      Request,
	mode:         Read_Mode,
	action:       Action,
	continuation: Action, // kind Read: read next; kind None: re-decide the candidate
	candidate:    rich.Opt(u64), // unseen lease in the interpreter table
	shown:        rich.Opt(u64), // lease moved to delivery, awaiting Ack
	last:         rich.Opt(u64), // last accepted slot
	pending:      Outcome,
	elapsed_ms:   u64,
	due_ms:       u64,
	origin_ms:    u64,
	resolution:   u64,
	cand_pts:     u64,
	first_slot:   u64,
	expect:       u64,
	opened:       bool,
	recovered:    bool,
	// bookkeeping
	have_expect:  bool,
	exhausted:    bool,
	pinned:       bool,
	terminating:  bool,
	reopen:       bool,
	cancelled:    bool,
	started:      bool,
	done:         bool,
	took:         bool,
}

drive_init :: proc(r: Request) -> Drive {
	d: Drive
	d.request = r
	d.pinned = r.pin_first
	d.first_slot = r.start_slot
	d.resolution = resolution_ms(r.info.rate)
	if r.info.rate != 0 {
		d.origin_ms, _ = grid_ms(r.start_slot, r.info.rate)
	}
	return d
}

@(private = "file")
emit :: proc(d: ^Drive, kind: Action_Kind, slot: u64 = 0, wait: u64 = 0) -> Action {
	d.action = Action {
		kind    = kind,
		slot    = slot,
		wait_ms = wait,
	}
	return d.action
}

@(private = "file")
fail :: proc(d: ^Drive, e: Error) -> Action {
	d.pending = Outcome {
		kind = .Failed,
		err  = e if e != .None else .Protocol,
	}
	return finish_step(d)
}

@(private = "file")
finish_step :: proc(d: ^Drive) -> Action {
	d.terminating = true
	if d.candidate.present {
		s := d.candidate.value
		d.candidate = {}
		return emit(d, .Release, s)
	}
	if d.opened {
		d.opened = false
		return emit(d, .Close)
	}
	if d.reopen && d.pending.kind == .None && !d.cancelled {
		d.reopen = false
		d.terminating = false
		d.recovered = true
		d.mode = .Recovery
		d.have_expect = false
		d.exhausted = false
		d.first_slot = 0
		return emit(d, .Open, 0)
	}
	d.done = true
	out := d.pending
	if out.kind == .None {
		out.kind = .Stopped
	}
	if out.kind == .Ended {
		out.last = d.last
	}
	d.action = Action {
		kind    = .Finish,
		outcome = out,
	}
	return d.action
}

@(private = "file")
show_candidate :: proc(d: ^Drive) -> Action {
	s := d.candidate.value
	d.candidate = {}
	d.shown = rich.Opt(u64){true, s}
	if d.mode == .Lookahead {
		d.mode = .Normal
	}
	return emit(d, .Show, s)
}

@(private = "file")
decide :: proc(d: ^Drive) -> Action {
	if !d.request.playing {
		return show_candidate(d)
	}
	switch present_decision(d.elapsed_ms, d.cand_pts, d.origin_ms, d.resolution, d.pinned) {
	case .Wait:
		due := d.cand_pts - d.origin_ms if d.cand_pts > d.origin_ms else 0
		d.due_ms = due
		return emit(d, .Wait, d.candidate.value, min(u64(WAIT_SLICE_MS), due - d.elapsed_ms))
	case .Show:
		return show_candidate(d)
	case .Lookahead:
		d.mode = .Lookahead
		return emit(d, .Read)
	}
	return show_candidate(d)
}

// validate checks the exact first slot, consecutive slots and grid timestamps.
@(private = "file")
validate :: proc(d: ^Drive, slot, pts: u64) -> Error {
	if d.exhausted {
		return .Overflow
	}
	want := d.expect if d.have_expect else d.first_slot
	if slot != want {
		return .Discontinuity
	}
	g, e := grid_ms(slot, d.request.info.rate)
	if e != .None {
		return e
	}
	if pts != g {
		return .Discontinuity
	}
	return .None
}

@(private = "file")
accept_slot :: proc(d: ^Drive, slot: u64) {
	nxt, e := next_slot(slot)
	if e != .None {
		d.exhausted = true
		d.have_expect = false
	} else {
		d.expect = nxt
		d.have_expect = true
	}
}

@(private = "file")
on_cancel :: proc(d: ^Drive, in_: Input) -> Action {
	d.cancelled = true
	d.reopen = false
	d.pending = Outcome {
		kind = .Stopped,
	}
	if d.action.kind == .Show && d.shown.present {
		s := d.shown.value
		d.shown = {}
		if !in_.accepted {
			d.terminating = true
			return emit(d, .Release, s)
		}
	}
	d.shown = {}
	return finish_step(d)
}

@(private = "file")
on_item :: proc(d: ^Drive, in_: Input) -> Action {
	switch in_.item {
	case .Invalid:
		return fail(d, .Protocol)
	case .Cancelled:
		d.pending = Outcome {
			kind = .Stopped,
		}
		return finish_step(d)
	case .Failure:
		if d.mode == .Lookahead {
			d.pending = Outcome {
				kind = .Failed,
				err  = in_.err if in_.err != .None else .Protocol,
			}
			return show_candidate(d)
		}
		return fail(d, in_.err)
	case .EOF:
		switch d.mode {
		case .Lookahead:
			d.pending = Outcome {
				kind = .Ended,
			}
			return show_candidate(d)
		case .Recovery:
			d.pending = Outcome {
				kind = .Ended,
			}
			if d.candidate.present {
				return show_candidate(d)
			}
			return finish_step(d)
		case .Paused_Check:
			d.pending = Outcome {
				kind = .Ended,
			}
			return finish_step(d)
		case .Normal:
			if !d.recovered && !d.last.present && d.request.start_slot > 0 && !d.request.exact_end {
				d.reopen = true
				return finish_step(d)
			}
			d.pending = Outcome {
				kind = .Ended,
			}
			return finish_step(d)
		}
	case .Frame:
		return on_frame(d, in_)
	}
	return fail(d, .Protocol)
}

@(private = "file")
on_frame :: proc(d: ^Drive, in_: Input) -> Action {
	if d.mode == .Paused_Check {
		d.pending = Outcome {
			kind = .Stopped,
		}
		return finish_step(d)
	}
	if err := validate(d, in_.slot, in_.pts_ms); err != .None {
		if d.mode == .Lookahead {
			d.pending = Outcome {
				kind = .Failed,
				err  = err,
			}
			return show_candidate(d)
		}
		return fail(d, err)
	}
	accept_slot(d, in_.slot)
	d.took = true
	switch d.mode {
	case .Recovery:
		if d.candidate.present {
			old := d.candidate.value
			d.candidate = rich.Opt(u64){true, in_.slot}
			d.cand_pts = in_.pts_ms
			d.continuation = Action {
				kind = .Read,
			}
			return emit(d, .Release, old)
		}
		d.candidate = rich.Opt(u64){true, in_.slot}
		d.cand_pts = in_.pts_ms
		return emit(d, .Read)
	case .Lookahead:
		old := d.candidate.value
		d.candidate = rich.Opt(u64){true, in_.slot}
		d.cand_pts = in_.pts_ms
		d.mode = .Normal
		d.continuation = Action {
			kind = .None,
		}
		return emit(d, .Release, old)
	case .Normal, .Paused_Check:
		d.candidate = rich.Opt(u64){true, in_.slot}
		d.cand_pts = in_.pts_ms
		return decide(d)
	}
	return fail(d, .Protocol)
}

@(private = "file")
on_ack :: proc(d: ^Drive, in_: Input) -> Action {
	if !in_.accepted {
		d.shown = {}
		d.pending = Outcome {
			kind = .Stopped,
		}
		return finish_step(d)
	}
	d.last = d.shown
	d.shown = {}
	d.pinned = false
	if d.pending.kind != .None {
		return finish_step(d)
	}
	if !d.request.playing {
		if d.request.start_slot < d.request.estimated_end {
			d.pending = Outcome {
				kind = .Stopped,
			}
			return finish_step(d)
		}
		d.mode = .Paused_Check
		return emit(d, .Read)
	}
	d.mode = .Normal
	return emit(d, .Read)
}

// advance applies one input and returns the next action. Mismatched inputs fail
// with Protocol; Finish is sticky.
advance :: proc(d: ^Drive, in_: Input) -> Action {
	d.took = false
	if d.done {
		return d.action
	}
	if in_.kind == .Cancel {
		return on_cancel(d, in_)
	}
	if in_.kind == .Item || in_.kind == .Wake || in_.kind == .Done || in_.kind == .Ack || in_.kind == .Opened {
		d.elapsed_ms = max(d.elapsed_ms, in_.elapsed_ms)
	}
	switch in_.kind {
	case .Start:
		if d.started {
			return fail(d, .Protocol)
		}
		d.started = true
		if d.request.info.rate == 0 {
			d.pending = Outcome {
				kind = .Failed,
				err  = .Metadata,
			}
			return finish_step(d)
		}
		return emit(d, .Open, d.request.start_slot)
	case .Opened:
		if d.action.kind != .Open {
			return fail(d, .Protocol)
		}
		if in_.err != .None {
			d.pending = Outcome {
				kind = .Failed,
				err  = in_.err,
			}
			return finish_step(d)
		}
		d.opened = true
		return emit(d, .Read)
	case .Item:
		if d.action.kind != .Read {
			return fail(d, .Protocol)
		}
		return on_item(d, in_)
	case .Wake:
		if d.action.kind != .Wait {
			return fail(d, .Protocol)
		}
		if d.elapsed_ms < d.due_ms {
			return emit(d, .Wait, d.candidate.value, min(u64(WAIT_SLICE_MS), d.due_ms - d.elapsed_ms))
		}
		return show_candidate(d)
	case .Ack:
		if d.action.kind != .Show {
			return fail(d, .Protocol)
		}
		return on_ack(d, in_)
	case .Done:
		if d.action.kind != .Release && d.action.kind != .Close {
			return fail(d, .Protocol)
		}
		if d.terminating {
			return finish_step(d)
		}
		if d.continuation.kind == .Read {
			d.continuation = {}
			return emit(d, .Read)
		}
		return decide(d)
	case .Cancel:
		return on_cancel(d, in_)
	}
	return fail(d, .Protocol)
}
