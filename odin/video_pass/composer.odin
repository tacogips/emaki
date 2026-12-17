#+build darwin
package video_pass

import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"
import rp "../rich_paint"
import vs "../video_source"
import mp "../media_playback"
import d "decisions"

foreign import system_lib "system:System"
@(private)
foreign system_lib {
	pthread_main_np :: proc "c" () -> i32 ---
}

on_main_thread :: proc() -> bool {return pthread_main_np() == 1}

@(private)
lifetime: u64

// All composer operations run on the main thread. A callback entered by one
// composer must not start work on another composer while the first owns a pass.
@(private)
composer_busy: bool

Composer :: struct {
	self: ^Composer,
	painter: ^rp.Painter,
	renderer: ^gpu.Renderer,
	snapshot: gpu.Renderer,
	panel: rawptr,
	host, owner, serial: u64,
	busy, active, closing, closed, terminal_ok, terminal_seen: bool,
	batch: Batch,
	state: d.Disposition_State,
	binding: rp.Frame_Binding,
	key: Batch_Key,
	target: uintptr,
	size: [2]int,
	publication: [2]d.Publication_Entry,
}

Authority :: struct {
	host, layout, damage: u64,
	panel: rawptr,
	user: rawptr,
	current: proc(user: rawptr, panel: rawptr, host, layout, damage: u64) -> bool,
	resolve: proc(user: rawptr, req: rp.Media_Request, ordinal: int, layout, damage: u64) -> (Placement, bool),
}

// Stable identity for reports after the owner has released its command.
Batch_Key :: struct {
	pass: vs.Pass_Key,
	host: u64,
	panel: rp.Panel_Handle,
	command, target: uintptr,
}

Report :: struct {
	key: Batch_Key,
	command: uintptr,
	frame: rp.Frame_Handle,
	damage: u64,
	accepted, retired, publish: bool,
	stage: Stage,
	ordinal: int,
	painter: rp.Error,
	status, pass: pb.Status,
	results: [2]vs.Result,
	cleanup: [2]pb.Status,
}

init :: proc(c: ^Composer, painter: ^rp.Painter, renderer: ^gpu.Renderer, panel: rawptr, host: u64) -> pb.Status {
	if !on_main_thread() {return .Owner}
	if c == nil || painter == nil || renderer == nil || panel == nil || host == 0 {return .Input}
	if composer_busy {return .Busy}
	if c.self != nil {return .Busy}
	id, ok := d.next_serial(&lifetime)
	if !ok {return .Exhausted}
	c^ = {self=c, painter=painter, renderer=renderer, snapshot=renderer^, panel=panel, host=host, owner=id}
	return .Ok
}

@(private)
guard :: proc(c: ^Composer) -> pb.Status {
	if !on_main_thread() || c == nil || c.self != c {return .Owner}
	if c.closed {return .Closed}
	if c.busy || composer_busy {return .Busy}
	return .Ok
}

close :: proc(c: ^Composer) -> pb.Status {
	if st := guard(c); st != .Ok {return st}
	c.closing = true
	if c.active {return .Busy}
	c.closed = true
	return .Ok
}

@(private)
report :: proc(c: ^Composer, st: pb.Status, publish := false) -> Report {
	b := &c.batch
	r := Report{frame=c.binding.frame, damage=b.damage, key=c.key, command=c.binding.command, accepted=b.accepted, stage=b.failed,
	            ordinal=b.ordinal, painter=b.painter, status=st, pass=b.pass, retired=!c.active, publish=publish}
	for e, i in b.entries[:b.count] {r.results[i], r.cleanup[i] = e.result, e.cleanup}
	return r
}

@(private)
matches :: proc(c: ^Composer, a: Authority) -> bool {
	b := &c.batch
	if c.closing || a.panel != c.panel || a.host != c.host || a.layout != b.layout || a.damage != b.damage ||
	   a.current == nil || c.renderer^ != c.snapshot || !a.current(a.user, c.panel, c.host, b.layout, b.damage) {return false}
	for e in b.entries[:b.count] {
		if a.resolve == nil {return false}
		p, ok := a.resolve(a.user, e.place.request, e.ordinal, b.layout, b.damage)
		if !ok || p != e.place {return false}
	}
	return true
}

// Only the synchronous walker borrows the pass descriptor and encoder.
// After admission, command and target addresses are opaque identity cookies.
encode_prepared :: proc(c: ^Composer, panel: rawptr, handle: rp.Panel_Handle, target: rp.Scope_Target,
                        layout, damage: u64, hooks: Hooks) -> Report {
	if st := guard(c); st != .Ok {return {status=st}}
	if c.closing {return {status=.Closed}}
	if c.active {return {status=.Busy}}
	if panel != c.panel || target.renderer != c.renderer || c.renderer^ != c.snapshot {return {status=.Stale}}
	c.busy = true
	composer_busy = true
	defer {c.busy = false; composer_busy = false}
	serial, ok := d.next_serial(&c.serial)
	if !ok {return {status=.Exhausted}}
	return encode_locked(c, handle, target, layout, damage, hooks, serial)
}

Prepare :: proc(panel: rawptr, painter: ^rp.Painter, frame: rp.Frame_Handle, layout, damage: u64) -> (rp.Panel_Handle, rp.Error)
Leave :: proc(panel: rawptr)

// On successful prepare, the binding holds its panel guard until leave.
// Until admission the frame belongs to this function, never to the caller.
encode_frame :: proc(c: ^Composer, panel: rawptr, cmd: ^gpu.Command, pass: ^gpu.Pass, logical: [2]f64,
                     options: pb.Pass_Options, layout, damage: u64, prepare: Prepare, leave: Leave, hooks: Hooks) -> Report {
	if st := guard(c); st != .Ok {return {status=st}}
	if c.closing {return {status=.Closed}}
	if c.active {return {status=.Busy}}
	if panel != c.panel || c.renderer^ != c.snapshot {return {status=.Stale}}
	if pass == nil || prepare == nil || leave == nil {return {status=.Input}}
	c.busy = true
	composer_busy = true
	defer {c.busy = false; composer_busy = false}
	target := gpu.color_target(pass)
	if gpu.check_overlay(c.renderer, cmd, target, options.pixels) != .None {return {status=.Target}}
	clear := options.load == .Clear
	if !clear && options.load != .Load {return {status=.Input}}
	serial, ok := d.next_serial(&c.serial)
	if !ok {return {status=.Exhausted}}
	frame, err := rp.begin_frame(c.painter, cmd, pass, target, logical, clear, options.clear)
	if err != .None {return {status=.Input, painter=err}}
	handle, e := prepare(panel, c.painter, frame, layout, damage)
	out := Report{frame=frame, damage=damage, status=.Input, painter=e}
	if e == .None {
		defer leave(panel)
		if handle.frame == frame {
			t := rp.Scope_Target{command=cmd, pass=pass, renderer=c.renderer, target=target, logical=logical,
			                     pixels=options.pixels, parent=options.parent, clear=clear, color=options.clear}
			out = encode_locked(c, handle, t, layout, damage, hooks, serial)
		} else {
			out.painter = .Stale
		}
	}
	if !out.accepted {
		if abort_err := rp.abort(c.painter, frame); abort_err != .None {
			out.frame, out.stage, out.painter = frame, .Cleanup, abort_err
		}
	}
	return out
}

@(private)
encode_locked :: proc(c: ^Composer, handle: rp.Panel_Handle, target: rp.Scope_Target,
                      layout, damage: u64, hooks: Hooks, serial: u64) -> Report {
	// Stage the new batch without destroying the retired tombstone: a
	// pre-admission refusal (visit_panel rejects before the visitor runs)
	// must leave the prior retired identity untouched so duplicate
	// detection for that batch still reports .Duplicate, not .Stale.
	saved_batch, saved_binding, saved_key := c.batch, c.binding, c.key
	saved_state, saved_publication := c.state, c.publication
	saved_size, saved_target := c.size, c.target
	saved_terminal_ok, saved_terminal_seen, saved_active := c.terminal_ok, c.terminal_seen, c.active
	c.batch = {key={c.owner, serial}, layout=layout, damage=damage, ordinal=-1}
	c.binding = {handle.frame, c.owner, serial, uintptr(target.command)}
	c.size, c.target = target.pixels, uintptr(target.target)
	c.key = {c.batch.key, c.host, handle, c.binding.command, c.target}
	c.state, c.publication = {}, {}
	c.terminal_ok, c.terminal_seen = false, false
	new_key, new_command := c.key, c.binding.command
	w := Walk{b=&c.batch, target=target, hooks=hooks, ordinal=-1}
	w.target.binding = c.binding
	err := rp.visit_panel(c.painter, handle, w.target, visit, &w)
	if !c.batch.accepted {
		c.batch, c.binding, c.key = saved_batch, saved_binding, saved_key
		c.state, c.publication = saved_state, saved_publication
		c.size, c.target = saved_size, saved_target
		c.terminal_ok, c.terminal_seen, c.active = saved_terminal_ok, saved_terminal_seen, saved_active
		return {key=new_key, command=new_command, frame=handle.frame, damage=damage,
		        accepted=false, retired=true, stage=.Finish, ordinal=-1, painter=err, status=.Encoding}
	}
	c.active = true
	if err != .None {
		fail(&w, .Finish, err)
		return report(c, .Encoding)
	}
	return report(c, .Ok)
}

@(private)
check :: proc(c: ^Composer, key: Batch_Key, cookie: uintptr) -> pb.Status {
	if st := guard(c); st != .Ok {return st}
	if !c.batch.accepted || key != c.key || !d.command_matches(c.binding.command, cookie) {return .Stale}
	if !c.active {return .Duplicate}
	return .Ok
}

authorize_commit :: proc(c: ^Composer, key: Batch_Key, cmd: ^gpu.Command, target: ^gpu.Target, a: Authority) -> pb.Status {
	if st := check(c, key, uintptr(cmd)); st != .Ok {return st}
	if c.state.phase != .Recording || c.batch.failed != .None {return .Phase}
	if uintptr(target) != c.target {return .Stale}
	c.busy = true
	composer_busy = true
	defer {c.busy = false; composer_busy = false}
	if !matches(c, a) {c.batch.failed = .Authorize; return .Stale}
	for e in c.batch.entries[:c.batch.count] {
		if e.result.phase == .Ready || (e.result.phase == .Bound && !vs.current(e.place.bridge, e.result.receipt)) {
			c.batch.failed = .Authorize
			return .Stale
		}
	}
	if gpu.check_overlay(c.renderer, cmd, target, c.size) != .None {c.batch.failed = .Authorize; return .Target}
	if e := rp.freeze_frame(c.painter, c.binding); e != .None {
		c.batch.failed, c.batch.painter = .Authorize, e
		return .Phase
	}
	if !d.disposition_step(&c.state, .Authorize) {return .Phase}
	return .Ok
}

@(private)
transfer :: proc(c: ^Composer) -> pb.Status {
	if c.state.phase != .Uncertain {return .Phase}
	err := rp.transfer_frozen(c.painter, c.binding)
	if err != .None {
		c.batch.failed, c.batch.painter = .Transfer, err
		d.disposition_step(&c.state, .Submit_Transfer_Failed)
		return .Encoding
	}
	if !d.disposition_step(&c.state, .Submit_Transferred) {return .Phase}
	return .Ok
}

report_submission :: proc(c: ^Composer, key: Batch_Key, cookie: uintptr) -> pb.Status {
	if st := check(c, key, cookie); st != .Ok {return st}
	c.busy = true
	composer_busy = true
	defer {c.busy = false; composer_busy = false}
	return transfer(c)
}

@(private)
reconcile :: proc(c: ^Composer, a: Authority) -> Report {
	b := &c.batch
	discard := c.state.phase == .Discarded
	st := pb.Status.Ok
	debt := false
	for &e, i in b.entries[:b.count] {
		if e.result.phase == .Vacant {continue}
		if discard {
			e.cleanup = vs.discarded(e.place.bridge, e.result.receipt)
			if e.cleanup == .Ok {e.result.phase = .Vacant}
		} else {
			e.cleanup, c.publication[i].publishable = vs.poll(e.place.bridge, e.result.receipt)
			if e.cleanup == .Ok || e.cleanup == .GPU_Error {
				e.result.phase = .Vacant
				c.publication[i].issued, c.publication[i].retired = true, true
			}
		}
		if e.result.phase != .Vacant {debt = true}
		if st == .Ok || st == .Pending {
			if e.cleanup != .Ok {st = e.cleanup}
		}
	}
	if !c.state.painter_retired {
		err: rp.Error
		effect := d.release_effect(c.state, c.terminal_seen)
		if effect == .Abort {
			err = rp.release_discarded(c.painter, c.binding)
			if err == .None {d.disposition_step(&c.state, .Discard_Retired)}
		} else if c.terminal_seen {
			if effect == .Wait {return report(c, .Phase)}
			if effect == .Complete {
				err = rp.complete_owned(c.painter, c.binding)
			} else {
				err = rp.release_terminal(c.painter, c.binding)
				if err != .None {d.disposition_step(&c.state, .Terminal_Retirement_Failed)}
			}
			if err == .None {d.disposition_step(&c.state, .Terminal_Retired)}
		}
		if err != .None {
			if b.failed == .None {b.failed, b.painter = .Cleanup, err}
			return report(c, .Phase)
		}
	}
	if debt || !c.state.painter_retired {return report(c, .Pending if st == .Ok else st)}
	c.active = false
	if discard {return report(c, st)}
	if !c.terminal_ok {return report(c, .GPU_Error)}
	if b.failed != .None {return report(c, .Encoding)}
	current := matches(c, a)
	for &p, i in c.publication {
		if !p.issued {continue}
		e := &b.entries[i]
		p.current = current && mp.display_current(e.place.bridge.session, e.result.receipt.stamp)
	}
	can_publish := d.publication_allowed({true, c.terminal_ok, c.state.painter_retired, !debt, current,
	                                      b.damage, a.damage, c.publication})
	if !can_publish && st == .Ok {st = .Stale}
	return report(c, st, can_publish)
}

report_discard :: proc(c: ^Composer, key: Batch_Key, cookie: uintptr) -> Report {
	if st := check(c, key, cookie); st != .Ok {return {status=st}}
	c.busy = true
	composer_busy = true
	defer {c.busy = false; composer_busy = false}
	if !d.disposition_step(&c.state, .Discard_Proof) {return report(c, .Phase)}
	return reconcile(c, {})
}

report_terminal :: proc(c: ^Composer, key: Batch_Key, cookie: uintptr, success: bool, a: Authority) -> Report {
	if st := check(c, key, cookie); st != .Ok {return {status=st}}
	c.busy = true
	composer_busy = true
	defer {c.busy = false; composer_busy = false}
	if c.terminal_seen {return report(c, .Duplicate)}
	if c.state.phase == .Uncertain {transfer(c)}
	if c.state.phase != .Submitted_With_Token && c.state.phase != .Submitted_No_Token {return report(c, .Phase)}
	c.terminal_seen, c.terminal_ok = true, success
	return reconcile(c, a)
}

drain :: proc(c: ^Composer, key: Batch_Key, cookie: uintptr, a: Authority) -> Report {
	if st := check(c, key, cookie); st != .Ok {return {status=st}}
	c.busy = true
	composer_busy = true
	defer {c.busy = false; composer_busy = false}
	if c.state.phase == .Recording || c.state.phase == .Uncertain {return report(c, .Phase)}
	return reconcile(c, a)
}
