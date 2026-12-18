package media_playback

// Owner-side session: binds one real rich.Video element, issues bounded
// background jobs and commits their events into the rich playback row. Only the
// owner thread calls the command procedures; workers see copied values only.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import "../rich"

Session :: struct {
	impl: rawptr,
}

Direction :: enum u8 {
	Forward,
	Backward,
}

Status_Kind :: enum u8 {
	OK,
	Empty,
	Busy,
	Not_Ready,
	Disposed,
	Stale,
	Failed,
}

Status :: struct {
	kind:            Status_Kind,
	err:             Error,
	display_changed: bool,
}

Identity :: struct {
	binding_gen, request_gen: u64,
}

Phase :: enum u8 {
	Detached,
	Probing,
	Idle,
	Decoding,
	Unavailable,
	Disposed,
}

Job_Kind :: enum u8 {
	Probe,
	Play,
	Seek,
	Step,
}

Job :: struct {
	id:         Identity,
	kind:       Job_Kind,
	element_id: u64,
	path:       string,
	output:     Output,
	source:     Source,
	request:    Request,
	token:      ^Cancel,
	epoch_ms:   u64,
	sequence:   u64,
	drive:      Drive,
	owner:      rawptr,
}

Event_Kind :: enum u8 {
	Probe,
	Show,
	Finish,
}

Event :: struct {
	id:       Identity,
	sequence: u64,
	kind:     Event_Kind,
	info:     Info,
	err:      Error,
	frame:    Frame,
	outcome:  Outcome,
}

Ack :: struct {
	id:       Identity,
	sequence: u64,
	accepted: bool,
	status:   Status,
}

Snapshot :: struct {
	binding_gen, request_gen, element_id: u64,
	phase:                                Phase,
	current, active, pending:             Identity,
	request:                              Request,
	kind:                                 Job_Kind,
	sequence:                             u64,
	shown_slot, last_ack:                 rich.Opt(u64),
	outcome:                              Outcome,
	action:                               Action,
	mode:                                 Read_Mode,
	recovery_count:                       u8,
	occupied_slots, lease_balance:        u8,
	consumer_held:                        bool,
	diagnostic:                           Error,
}

// JOIN_TIMEOUT_MS bounds join_destroy; tests may lower it.
JOIN_TIMEOUT_MS: u64 = 20_000

Session_Impl :: struct {
	session_id:     u64,
	display_valid:  bool,
	display_stamp:  Display_Stamp,
	allocator:      runtime.Allocator,
	src:            Source,
	out_spec:       Output,
	threaded:       bool,
	mu:             sync.Mutex,
	cv:             sync.Cond,
	threads:        [2]^thread.Thread,
	shutdown:       bool,
	disposed:       bool,
	store:          ^rich.Rich_Store,
	element_id:     u64,
	path:           string,
	binding_gen:    u64,
	request_gen:    u64,
	phase:          Phase,
	current:        Identity,
	active_id:      Identity,
	pending_id:     Identity,
	has_pending:    bool,
	active:         bool,
	pend:           Job,
	active_token:   ^Cancel,
	cancel_req:     bool,
	svc_busy:       int,
	event:          Event,
	has_event:      bool,
	ack:            Ack,
	has_ack:        bool,
	sequence:       u64,
	kind:           Job_Kind,
	request:        Request,
	has_info:       bool,
	info:           Info,
	shown_slot:     rich.Opt(u64),
	last_ack:       rich.Opt(u64),
	step_target:    u64,
	step_unacked:   bool,
	outcome:        Outcome,
	action:         Action,
	mode:           Read_Mode,
	recovery_count: u8,
	diagnostic:     Error,
	leases:         [LEASE_SLOTS]Lease_Slot,
	display:        ^Lease_Slot,
	consumer:       ^Lease_Slot,
	consumer_held:  bool,
}

now_ms :: proc() -> u64 {
	t := time.tick_now()
	return u64(t._nsec / 1_000_000)
}

@(private)
st :: proc(k: Status_Kind, e: Error = .None) -> Status {
	return Status{kind = k, err = e}
}

@(private)
impl_of :: proc(s: ^Session) -> ^Session_Impl {
	if s == nil || s.impl == nil {
		return nil
	}
	return cast(^Session_Impl)s.impl
}

// ---------------------------------------------------------------------------
// Lifetime

@(private)
last_session: u64

@(private)
reserve_id :: proc(counter: ^u64) -> u64 {
	for {
		n := sync.atomic_load(counter)
		if n == max(u64) {return 0}
		if _, ok := sync.atomic_compare_exchange_strong(counter, n, n+1); ok {return n+1}
	}
}

session_id :: proc(s: ^Session) -> u64 {
	impl := impl_of(s)
	if impl == nil {return 0}
	return impl.session_id
}

// Owner thread only. Like acquire_frame, this observes the bound rich row.
// It never detaches a stale row or consumes a display reference.
display_current :: proc(s: ^Session, stamp: Display_Stamp) -> bool {
	impl := impl_of(s)
	if impl == nil || impl.disposed || impl.session_id != stamp.session_id || !row_valid(impl) {
		return false
	}
	sync.mutex_lock(&impl.mu)
	defer sync.mutex_unlock(&impl.mu)
	return impl.display_valid && impl.display != nil && impl.display_stamp == stamp
}

@(private)
invalidate_display_locked :: proc(impl: ^Session_Impl) {
	// Keep the historical image for stepping and lease accounting. Only a
	// later accepted Show may make a frame acquirable again.
	impl.display_valid = false
	impl.display_stamp = {}
}

session_init :: proc(s: ^Session, src: Source, out_spec: Output, a: runtime.Allocator) -> Error {
	return session_init_mode(s, src, out_spec, a, true)
}

session_init_manual :: proc(s: ^Session, src: Source, out_spec: Output, a: runtime.Allocator) -> Error {
	return session_init_mode(s, src, out_spec, a, false)
}

@(private)
session_init_mode :: proc(
	s: ^Session,
	src: Source,
	out_spec: Output,
	a: runtime.Allocator,
	threaded: bool,
) -> Error {
	if s == nil || s.impl != nil || !source_valid(src) {
		return .Protocol
	}
	if e := output_valid(out_spec); e != .None {
		return e
	}
	impl, merr := new(Session_Impl, a)
	if merr != nil {
		return .Allocation
	}
	impl.session_id = reserve_id(&last_session)
	if impl.session_id == 0 {
		free(impl, a)
		return .Overflow
	}
	impl.allocator = a
	impl.src = src
	impl.out_spec = out_spec
	impl.threaded = threaded
	impl.binding_gen = 0
	impl.phase = .Detached
	if threaded {
		started := 0
		for i in 0 ..< 2 {
			t := thread.create(worker_main if i == 0 else canceller_main)
			if t == nil {
				break
			}
			t.data = impl
			impl.threads[i] = t
			thread.start(t)
			started += 1
		}
		if started != 2 {
			sync.mutex_lock(&impl.mu)
			impl.shutdown = true
			sync.cond_broadcast(&impl.cv)
			sync.mutex_unlock(&impl.mu)
			for i in 0 ..< started {
				thread.join(impl.threads[i])
				thread.destroy(impl.threads[i])
			}
			free(impl, a)
			return .Allocation
		}
	}
	s.impl = impl
	return .None
}

dispose :: proc(s: ^Session) {
	impl := impl_of(s)
	if impl == nil {
		return
	}
	sync.mutex_lock(&impl.mu)
	if impl.disposed {
		sync.mutex_unlock(&impl.mu)
		return
	}
	impl.disposed = true
	impl.shutdown = true
	impl.phase = .Disposed
	dropped := retire_locked(impl)
	disp := impl.display
	impl.display = nil
	invalidate_display_locked(impl)
	impl.shown_slot = {}
	impl.store = nil
	sync.cond_broadcast(&impl.cv)
	sync.mutex_unlock(&impl.mu)
	drop_free(impl, &dropped)
	if disp != nil {
		lease_unref(disp, false)
	}
}

// Owner-only, non-blocking readiness check. The owner must not call this
// concurrently with join_destroy; a true result does not transfer ownership.
join_ready :: proc(s: ^Session) -> bool {
	impl := impl_of(s)
	if impl == nil {
		return false
	}
	sync.mutex_lock(&impl.mu)
	defer sync.mutex_unlock(&impl.mu)
	if !impl.disposed || impl.consumer_held {
		return false
	}
	if !impl.threaded {
		return impl.svc_busy == 0 && !impl.active
	}
	for t in impl.threads {
		if t != nil && !thread.is_done(t) {
			return false
		}
	}
	return true
}

join_destroy :: proc(s: ^Session) -> Status {
	impl := impl_of(s)
	if impl == nil {
		return st(.Disposed)
	}
	sync.mutex_lock(&impl.mu)
	if !impl.disposed {
		sync.mutex_unlock(&impl.mu)
		return st(.Failed, .Protocol)
	}
	busy := impl.consumer_held || (!impl.threaded && (impl.svc_busy > 0 || impl.active))
	sync.mutex_unlock(&impl.mu)
	if busy {
		return st(.Busy)
	}
	if impl.threaded {
		deadline := now_ms() + JOIN_TIMEOUT_MS
		for i in 0 ..< 2 {
			t := impl.threads[i]
			if t == nil {
				continue
			}
			for !thread.is_done(t) {
				if now_ms() > deadline {
					return st(.Failed, .Protocol)
				}
				time.sleep(time.Millisecond)
			}
		}
		for i in 0 ..< 2 {
			if impl.threads[i] != nil {
				thread.join(impl.threads[i])
				thread.destroy(impl.threads[i])
				impl.threads[i] = nil
			}
		}
	}
	// Re-check after the threads are gone: a late consumer release is a bug.
	sync.mutex_lock(&impl.mu)
	if impl.consumer_held {
		sync.mutex_unlock(&impl.mu)
		return st(.Busy)
	}
	dropped := retire_locked(impl)
	sync.mutex_unlock(&impl.mu)
	drop_free(impl, &dropped)
	sync.mutex_lock(&impl.mu)
	occ, bal := lease_counts_locked(impl)
	sync.mutex_unlock(&impl.mu)
	assert(occ == 0 && bal == 0, "media_playback: lease references outstanding at join_destroy")
	a := impl.allocator
	if len(impl.path) > 0 {
		delete(impl.path, a)
	}
	free(impl, a)
	s.impl = nil
	return st(.OK)
}

// ---------------------------------------------------------------------------
// Internal bookkeeping

Dropped :: struct {
	frame:   Frame,
	job:     Job,
	has_job: bool,
}

// retire_locked invalidates publication synchronously and latches the active
// token. Resources to free outside the lock are returned.
@(private)
retire_locked :: proc(impl: ^Session_Impl) -> Dropped {
	d: Dropped
	if impl.has_pending {
		d.job = impl.pend
		d.has_job = true
		impl.pend = {}
		impl.has_pending = false
		impl.pending_id = {}
	}
	impl.current = {}
	impl.sequence = 0
	if impl.active && impl.active_token != nil {
		cancel_latch(impl.active_token)
		impl.cancel_req = true
	}
	if impl.has_event {
		d.frame = impl.event.frame
		impl.event = {}
		impl.has_event = false
	}
	impl.has_ack = false
	sync.cond_broadcast(&impl.cv)
	return d
}

@(private)
drop_free :: proc(impl: ^Session_Impl, d: ^Dropped) {
	if d.frame.release != nil {
		release_frame(&d.frame)
	}
	if d.has_job {
		free_job(&d.job, impl.allocator)
		d.has_job = false
	}
}

@(private)
free_job :: proc(j: ^Job, a: runtime.Allocator) {
	if len(j.path) > 0 {
		delete(j.path, a)
	}
	if j.token != nil {
		for service_claim(j.token) {}
		cancel_free(j.token)
	}
	j^ = {}
}

@(private)
set_display :: proc(impl: ^Session_Impl, sl: ^Lease_Slot, stamp := Display_Stamp{}) {
	sync.mutex_lock(&impl.mu)
	old := impl.display
	impl.display = sl
	invalidate_display_locked(impl)
	if sl != nil {
		sl.orig.stamp = stamp
		impl.display_stamp = stamp
		impl.display_valid = true
		impl.shown_slot = rich.Opt(u64){true, sl.orig.slot}
	} else {
		impl.shown_slot = {}
	}
	sync.mutex_unlock(&impl.mu)
	if old != nil {
		lease_unref(old, false)
	}
}

@(private)
row_valid :: proc(impl: ^Session_Impl) -> bool {
	if impl.store == nil {
		return false
	}
	found := false
	for el in rich.elements(impl.store) {
		if el.id == impl.element_id {
			v, ok := el.media.(rich.Video)
			found = ok && v.src == impl.path
			break
		}
	}
	if !found {
		return false
	}
	_, ok := rich.playback(impl.store, impl.element_id)
	return ok
}

@(private)
row_mut :: proc(impl: ^Session_Impl) -> ^rich.Media_Playback {
	if impl.store == nil {
		return nil
	}
	return rich.playback_mut(impl.store, impl.element_id)
}

// detach forgets the store without writing the row.
@(private)
detach :: proc(impl: ^Session_Impl, phase: Phase) {
	sync.mutex_lock(&impl.mu)
	dropped := retire_locked(impl)
	disp := impl.display
	impl.display = nil
	invalidate_display_locked(impl)
	impl.shown_slot = {}
	impl.store = nil
	impl.phase = phase
	impl.has_info = false
	sync.mutex_unlock(&impl.mu)
	drop_free(impl, &dropped)
	if disp != nil {
		lease_unref(disp, false)
	}
}

// fail_row records an allocation-style failure with the allocation-free fallback.
@(private)
fail_row :: proc(impl: ^Session_Impl, err: Error) -> Status {
	p := row_mut(impl)
	if p != nil {
		_ = rich.failed(p, "")
	}
	sync.mutex_lock(&impl.mu)
	dropped := retire_locked(impl)
	impl.phase = .Unavailable
	impl.diagnostic = err
	sync.mutex_unlock(&impl.mu)
	drop_free(impl, &dropped)
	set_display(impl, nil)
	return st(.Failed, err if err != .None else .Allocation)
}

// gate validates the binding and phase for a transport command.
@(private)
gate :: proc(impl: ^Session_Impl) -> Status {
	if impl == nil || impl.disposed {
		return st(.Disposed)
	}
	if impl.store == nil {
		return st(.Not_Ready)
	}
	if !row_valid(impl) {
		detach(impl, .Detached)
		return st(.Stale)
	}
	if impl.phase != .Idle && impl.phase != .Decoding {
		return st(.Not_Ready)
	}
	return st(.OK)
}

@(private)
stage_job :: proc(impl: ^Session_Impl, kind: Job_Kind) -> (Job, Error) {
	if impl.request_gen == max(u64) {
		return {}, .Overflow
	}
	path, perr := strings.clone(impl.path, impl.allocator)
	if perr != nil {
		return {}, .Allocation
	}
	tok, terr := cancel_new(impl.allocator)
	if terr != .None {
		delete(path, impl.allocator)
		return {}, .Allocation
	}
	j := Job {
		kind       = kind,
		element_id = impl.element_id,
		path       = path,
		output     = impl.out_spec,
		source     = impl.src,
		token      = tok,
		owner      = impl,
	}
	return j, .None
}

// commit_job replaces any queued work, invalidates the old request, latches the
// old active token and queues the new job. Publication rights move first.
@(private)
commit_job :: proc(impl: ^Session_Impl, j: ^Job, req: Request) {
	sync.mutex_lock(&impl.mu)
	dropped := retire_locked(impl)
	invalidate_display_locked(impl)
	impl.request_gen += 1
	j.id = Identity{impl.binding_gen, impl.request_gen}
	j.request = req
	j.drive = drive_init(req)
	impl.pend = j^
	impl.has_pending = true
	impl.pending_id = j.id
	impl.current = j.id
	impl.sequence = 1
	impl.kind = j.kind
	impl.request = req
	impl.outcome = {}
	impl.last_ack = {}
	impl.recovery_count = 0
	impl.phase = .Probing if j.kind == .Probe else .Decoding
	sync.cond_broadcast(&impl.cv)
	sync.mutex_unlock(&impl.mu)
	j^ = {}
	drop_free(impl, &dropped)
}

@(private)
retire_now :: proc(impl: ^Session_Impl, phase: Phase) {
	sync.mutex_lock(&impl.mu)
	dropped := retire_locked(impl)
	impl.phase = phase
	sync.mutex_unlock(&impl.mu)
	drop_free(impl, &dropped)
}

@(private)
shown_or_zero :: proc(impl: ^Session_Impl) -> u64 {
	return impl.shown_slot.value if impl.shown_slot.present else 0
}

// ---------------------------------------------------------------------------
// bind

bind :: proc(s: ^Session, store: ^rich.Rich_Store, id: u64) -> Error {
	impl := impl_of(s)
	if impl == nil || impl.disposed {
		return .Protocol
	}
	if store == nil {
		return .Invalid_Element
	}
	path_src := ""
	found := false
	for el in rich.elements(store) {
		if el.id == id {
			v, ok := el.media.(rich.Video)
			if ok {
				path_src = v.src
				found = true
			}
			break
		}
	}
	if !found {
		return .Invalid_Element
	}
	if _, ok := rich.playback(store, id); !ok {
		return .Invalid_Element
	}
	if len(path_src) == 0 || len(path_src) > MAX_PATH_BYTES || !utf8.valid_string(path_src) {
		return .Path
	}
	for i in 0 ..< len(path_src) {
		if path_src[i] == 0 {
			return .Path
		}
	}
	if impl.binding_gen == max(u64) {
		return .Overflow
	}
	new_path, perr := strings.clone(path_src, impl.allocator)
	if perr != nil {
		return .Allocation
	}
	// The probe job copies from the new path, so stage it after installing it.
	old_path := impl.path
	old_store := impl.store
	old_id := impl.element_id
	impl.path = new_path
	impl.store = store
	impl.element_id = id
	job, jerr := stage_job(impl, .Probe)
	if jerr != .None {
		impl.path = old_path
		impl.store = old_store
		impl.element_id = old_id
		delete(new_path, impl.allocator)
		return jerr
	}
	// Settle the previous still-matching row like pause.
	if old_store != nil {
		saved_path, saved_id := impl.path, impl.element_id
		impl.path, impl.store, impl.element_id = old_path, old_store, old_id
		if row_valid(impl) {
			p := row_mut(impl)
			view, _ := rich.playback(old_store, old_id)
			if view.state == .Loading {
				_ = rich.presented(p, shown_or_zero(impl))
			}
			rich.pause(p)
		}
		impl.path, impl.store, impl.element_id = saved_path, store, saved_id
	}
	sync.mutex_lock(&impl.mu)
	impl.binding_gen += 1
	impl.has_info = false
	impl.diagnostic = .None
	impl.step_unacked = false
	disp := impl.display
	impl.display = nil
	invalidate_display_locked(impl)
	impl.shown_slot = {}
	sync.mutex_unlock(&impl.mu)
	if disp != nil {
		lease_unref(disp, false)
	}
	commit_job(impl, &job, Request{})
	if len(old_path) > 0 {
		delete(old_path, impl.allocator)
	}
	return .None
}

// ---------------------------------------------------------------------------
// Transport commands

@(private)
begin_request :: proc(impl: ^Session_Impl, j: ^Job, start: u64, playing: bool) -> Status {
	p := row_mut(impl)
	view, _ := rich.playback(impl.store, impl.element_id)
	if p == nil {
		free_job(j, impl.allocator)
		return st(.Stale)
	}
	req := Request {
		start_slot    = start,
		estimated_end = view.last_slot,
		playing       = playing,
		exact_end     = view.last_slot_exact,
		pin_first     = true,
		info          = impl.info,
	}
	if e := rich.begin_loading(p); e != .None {
		free_job(j, impl.allocator)
		return fail_row(impl, .Allocation)
	}
	commit_job(impl, j, req)
	return st(.OK)
}

// restore_loading leaves Loading with the given slot, if currently Loading.
@(private)
restore_loading :: proc(impl: ^Session_Impl, slot: u64) -> rich.Error {
	p := row_mut(impl)
	view, _ := rich.playback(impl.store, impl.element_id)
	if view.state == .Loading {
		return rich.presented(p, slot)
	}
	return rich.Error.None
}

play :: proc(s: ^Session) -> Status {
	impl := impl_of(s)
	if g := gate(impl); g.kind != .OK {
		return g
	}
	if !impl.has_info {
		return st(.Not_Ready)
	}
	view, _ := rich.playback(impl.store, impl.element_id)
	job, jerr := stage_job(impl, .Play)
	if jerr != .None {
		return st(.Failed, jerr)
	}
	p := row_mut(impl)
	slot := view.position_slot
	if impl.kind == .Step && impl.step_unacked {
		slot = impl.step_target
	}
	if e := restore_loading(impl, slot); e != .None {
		free_job(&job, impl.allocator)
		return fail_row(impl, .Allocation)
	}
	rich.play(p)
	impl.step_unacked = false
	nv, _ := rich.playback(impl.store, impl.element_id)
	return begin_request(impl, &job, nv.position_slot, true)
}

pause :: proc(s: ^Session) -> Status {
	impl := impl_of(s)
	if g := gate(impl); g.kind != .OK {
		return g
	}
	p := row_mut(impl)
	if impl.phase == .Decoding {
		retire_now(impl, .Idle)
		if e := restore_loading(impl, shown_or_zero(impl)); e != .None {
			return fail_row(impl, .Allocation)
		}
	}
	rich.pause(p)
	return st(.OK)
}

seek_ms :: proc(s: ^Session, t: u64) -> Status {
	impl := impl_of(s)
	if g := gate(impl); g.kind != .OK {
		return g
	}
	if !impl.has_info {
		return st(.Not_Ready)
	}
	job, jerr := stage_job(impl, .Seek)
	if jerr != .None {
		return st(.Failed, jerr)
	}
	p := row_mut(impl)
	view, _ := rich.playback(impl.store, impl.element_id)
	slot := view.position_slot
	if impl.kind == .Step && impl.step_unacked {
		slot = impl.step_target
	}
	if e := restore_loading(impl, slot); e != .None {
		free_job(&job, impl.allocator)
		return fail_row(impl, .Allocation)
	}
	target := rich.seek(p, t)
	impl.step_unacked = false
	nv, _ := rich.playback(impl.store, impl.element_id)
	return begin_request(impl, &job, target, nv.state == .Playing)
}

step :: proc(s: ^Session, dir: Direction) -> Status {
	impl := impl_of(s)
	if g := gate(impl); g.kind != .OK {
		return g
	}
	if !impl.has_info {
		return st(.Not_Ready)
	}
	prior := shown_or_zero(impl)
	view, _ := rich.playback(impl.store, impl.element_id)
	target: u64
	switch dir {
	case .Backward:
		target = prior - 1 if prior > 0 else 0
	case .Forward:
		if view.last_slot_exact && prior >= view.last_slot {
			target = view.last_slot
		} else {
			n, e := next_slot(prior)
			if e != .None {
				return st(.Failed, .Overflow)
			}
			target = n
		}
	}
	job, jerr := stage_job(impl, .Step)
	if jerr != .None {
		return st(.Failed, jerr)
	}
	p := row_mut(impl)
	if e := restore_loading(impl, prior); e != .None {
		free_job(&job, impl.allocator)
		return fail_row(impl, .Allocation)
	}
	rich.pause(p)
	nv, _ := rich.playback(impl.store, impl.element_id)
	if nv.state == .Ended {
		_ = rich.seek(p, 0)
		if e := rich.presented(p, prior); e != .None {
			free_job(&job, impl.allocator)
			return fail_row(impl, .Allocation)
		}
	}
	status := begin_request(impl, &job, target, false)
	if status.kind == .OK {
		impl.step_target = target
		impl.step_unacked = true
	}
	return status
}

cancel :: proc(s: ^Session) -> Status {
	impl := impl_of(s)
	if impl == nil || impl.disposed {
		return st(.Disposed)
	}
	if impl.store == nil {
		return st(.OK)
	}
	if !row_valid(impl) {
		detach(impl, .Detached)
		return st(.Stale)
	}
	switch impl.phase {
	case .Probing:
		detach(impl, .Detached)
		return st(.OK)
	case .Idle, .Decoding:
		return pause(s)
	case .Detached, .Unavailable, .Disposed:
	}
	return st(.OK)
}

// ---------------------------------------------------------------------------
// Pump, delivery and consumer access

pump :: proc(s: ^Session) -> Status {
	impl := impl_of(s)
	if impl == nil || impl.disposed {
		return st(.Disposed)
	}
	sync.mutex_lock(&impl.mu)
	if !impl.has_event {
		sync.mutex_unlock(&impl.mu)
		return st(.Empty)
	}
	ev := impl.event
	impl.event = {}
	impl.has_event = false
	sync.cond_broadcast(&impl.cv)
	sync.mutex_unlock(&impl.mu)
	ack := deliver(s, &ev)
	return ack.status
}

@(private)
post_ack :: proc(impl: ^Session_Impl, ack: Ack) {
	sync.mutex_lock(&impl.mu)
	if impl.active && ack.id == impl.active_id {
		impl.ack = ack
		impl.has_ack = true
		sync.cond_broadcast(&impl.cv)
	}
	sync.mutex_unlock(&impl.mu)
}

@(private)
outcome_equal :: proc(a, b: Outcome) -> bool {
	return a.kind == b.kind && a.err == b.err && a.last.present == b.last.present && (!a.last.present || a.last.value == b.last.value)
}

// deliver consumes the event, even if rejected, and returns the tagged Ack.
deliver :: proc(s: ^Session, event: ^Event) -> Ack {
	impl := impl_of(s)
	ack := Ack {
		id       = event.id,
		sequence = event.sequence,
	}
	if impl == nil {
		release_frame(&event.frame)
		ack.status = st(.Disposed)
		return ack
	}
	sync.mutex_lock(&impl.mu)
	valid := !impl.disposed && impl.store != nil && impl.current.request_gen != 0 && event.id == impl.current && impl.active && impl.active_id == impl.current && event.sequence == impl.sequence
	if valid {
		switch event.kind {
		case .Probe:
			valid = impl.kind == .Probe
		case .Show:
			valid = impl.kind != .Probe && impl.action.kind == .Show && event.frame.slot == impl.action.slot && event.frame.release != nil
		case .Finish:
			valid = impl.kind != .Probe && impl.action.kind == .Finish && outcome_equal(impl.action.outcome, event.outcome)
		}
	}
	if valid {
		if event.kind == .Show {
			impl.sequence += 1
		} else {
			impl.current = {} // consume terminal permission before applying
			impl.sequence = 0
		}
	}
	sync.mutex_unlock(&impl.mu)
	if !valid {
		release_frame(&event.frame)
		ack.status = st(.Stale)
		if impl.disposed {
			ack.status = st(.Disposed)
		}
		post_ack(impl, ack)
		return ack
	}
	if !row_valid(impl) {
		release_frame(&event.frame)
		detach(impl, .Detached)
		ack.status = st(.Stale)
		post_ack(impl, ack)
		return ack
	}
	switch event.kind {
	case .Probe:
		apply_probe(impl, event, &ack)
	case .Show:
		apply_show(impl, event, &ack)
	case .Finish:
		apply_finish(impl, event, &ack)
	}
	post_ack(impl, ack)
	return ack
}

@(private)
apply_probe :: proc(impl: ^Session_Impl, ev: ^Event, ack: ^Ack) {
	p := row_mut(impl)
	err := ev.err
	if err == .None {
		err = info_check(ev.info, impl.out_spec)
	}
	if err != .None {
		alloc_failed := false
		if e := rich.failed(p, error_text(err)); e != .None {
			_ = rich.failed(p, "")
			alloc_failed = true
		}
		set_display(impl, nil)
		sync.mutex_lock(&impl.mu)
		impl.phase = .Unavailable
		impl.diagnostic = err
		impl.outcome = Outcome{kind = .Failed, err = err}
		sync.mutex_unlock(&impl.mu)
		if alloc_failed {
			ack.accepted = false
			ack.status = st(.Failed, .Allocation)
			return
		}
		ack.accepted = true
		ack.status = st(.OK)
		return
	}
	rich.loaded(p, ev.info.duration_ms, ev.info.rate)
	_ = rich.seek(p, 0)
	sync.mutex_lock(&impl.mu)
	impl.info = ev.info
	impl.has_info = true
	impl.phase = .Idle
	sync.mutex_unlock(&impl.mu)
	ack.accepted = true
	ack.status = st(.OK)
}

@(private)
apply_show :: proc(impl: ^Session_Impl, ev: ^Event, ack: ^Ack) {
	p := row_mut(impl)
	slot := ev.frame.slot
	if e := rich.presented(p, slot); e != .None {
		release_frame(&ev.frame)
		ack.accepted = false
		ack.status = fail_row(impl, .Allocation)
		return
	}
	sl := cast(^Lease_Slot)ev.frame.token
	ev.frame = {} // the mailbox reference becomes the display reference
	set_display(impl, sl, {impl.session_id, ev.id, ev.sequence, slot})
	sync.mutex_lock(&impl.mu)
	impl.last_ack = rich.Opt(u64){true, slot}
	impl.step_unacked = false
	sync.mutex_unlock(&impl.mu)
	ack.accepted = true
	ack.status = Status {
		kind            = .OK,
		display_changed = true,
	}
}

@(private)
apply_finish :: proc(impl: ^Session_Impl, ev: ^Event, ack: ^Ack) {
	p := row_mut(impl)
	out := ev.outcome
	phase := Phase.Idle
	diag := Error.None
	alloc_failed := false
	switch out.kind {
	case .None, .Stopped:
		view, _ := rich.playback(impl.store, impl.element_id)
		if view.state == .Loading {
			_ = rich.presented(p, shown_or_zero(impl))
		}
	case .Failed:
		if e := rich.failed(p, error_text(out.err)); e != .None {
			_ = rich.failed(p, "")
			alloc_failed = true
		}
		set_display(impl, nil)
		phase = .Unavailable
		diag = out.err
		ack.status.display_changed = true
	case .Ended:
		same := out.last.present == impl.last_ack.present && (!out.last.present || out.last.value == impl.last_ack.value)
		if !same {
			ack.accepted = false
			ack.status = st(.Failed, .Protocol)
			sync.mutex_lock(&impl.mu)
			impl.phase = .Idle
			sync.mutex_unlock(&impl.mu)
			return
		}
		if e := rich.stream_ended(p, out.last); e != .None {
			_ = rich.failed(p, "")
			set_display(impl, nil)
			ack.accepted = false
			ack.status = st(.Failed, .Allocation)
			sync.mutex_lock(&impl.mu)
			impl.phase = .Unavailable
			impl.diagnostic = .No_Frames if !out.last.present else .Allocation
			sync.mutex_unlock(&impl.mu)
			return
		}
		if !out.last.present {
			set_display(impl, nil)
			phase = .Unavailable
			diag = .No_Frames
			ack.status.display_changed = true
		}
	}
	sync.mutex_lock(&impl.mu)
	impl.outcome = out
	impl.phase = phase
	if diag != .None {
		impl.diagnostic = diag
	}
	sync.mutex_unlock(&impl.mu)
	if alloc_failed {
		ack.accepted = false
		ack.status = st(.Failed, .Allocation)
		return
	}
	ack.accepted = true
	ack.status.kind = .OK
}

acquire_frame :: proc(s: ^Session) -> (Frame, Status) {
	impl := impl_of(s)
	if impl == nil || impl.disposed {
		return {}, st(.Disposed)
	}
	if impl.store != nil && !row_valid(impl) {
		detach(impl, .Detached)
		return {}, st(.Stale)
	}
	sync.mutex_lock(&impl.mu)
	defer sync.mutex_unlock(&impl.mu)
	if impl.display == nil || !impl.display_valid {
		return {}, st(.Empty)
	}
	if impl.consumer_held {
		return {}, st(.Busy)
	}
	sl := impl.display
	sl.refs += 1
	impl.consumer_held = true
	impl.consumer = sl
	return lease_wrap(sl, true), st(.OK)
}

snapshot :: proc(s: ^Session) -> Snapshot {
	impl := impl_of(s)
	if impl == nil {
		return Snapshot{phase = .Disposed}
	}
	sync.mutex_lock(&impl.mu)
	defer sync.mutex_unlock(&impl.mu)
	occ, bal := lease_counts_locked(impl)
	return Snapshot {
		binding_gen = impl.binding_gen,
		request_gen = impl.request_gen,
		element_id = impl.element_id,
		phase = impl.phase,
		current = impl.current,
		active = impl.active_id if impl.active else Identity{},
		pending = impl.pending_id,
		request = impl.request,
		kind = impl.kind,
		sequence = impl.sequence,
		shown_slot = impl.shown_slot,
		last_ack = impl.last_ack,
		outcome = impl.outcome,
		action = impl.action,
		mode = impl.mode,
		recovery_count = impl.recovery_count,
		occupied_slots = u8(occ),
		lease_balance = u8(bal),
		consumer_held = impl.consumer_held,
		diagnostic = impl.diagnostic,
	}
}

// ---------------------------------------------------------------------------
// Executor side

take_work :: proc(s: ^Session) -> (Job, Status) {
	impl := impl_of(s)
	if impl == nil {
		return {}, st(.Disposed)
	}
	return take_work_impl(impl)
}

@(private)
take_work_impl :: proc(impl: ^Session_Impl) -> (Job, Status) {
	sync.mutex_lock(&impl.mu)
	defer sync.mutex_unlock(&impl.mu)
	if impl.active {
		return {}, st(.Busy)
	}
	if !impl.has_pending {
		return {}, st(.Empty)
	}
	j := impl.pend
	impl.pend = {}
	impl.has_pending = false
	impl.pending_id = {}
	impl.active = true
	impl.active_id = j.id
	impl.active_token = j.token
	impl.action = {}
	impl.mode = .Normal
	j.epoch_ms = now_ms()
	sync.cond_broadcast(&impl.cv)
	return j, st(.OK)
}

service_interrupt :: proc(s: ^Session) -> Status {
	impl := impl_of(s)
	if impl == nil {
		return st(.Disposed)
	}
	sync.mutex_lock(&impl.mu)
	tok := impl.active_token
	if tok == nil {
		sync.mutex_unlock(&impl.mu)
		return st(.Empty)
	}
	impl.svc_busy += 1
	sync.mutex_unlock(&impl.mu)
	did := service_claim(tok)
	sync.mutex_lock(&impl.mu)
	impl.svc_busy -= 1
	sync.cond_broadcast(&impl.cv)
	sync.mutex_unlock(&impl.mu)
	return st(.OK) if did else st(.Empty)
}

@(private)
check_frame :: proc(j: ^Job, f: ^Frame) -> Error {
	return validate_payload(f^, j.request.info.w, j.request.info.h)
}

job_advance :: proc(j: ^Job, input: Input, incoming: ^Frame) -> Action {
	impl := cast(^Session_Impl)j.owner
	in_ := input
	slot: ^Lease_Slot
	if in_.kind == .Item && in_.item == .Frame {
		if incoming == nil {
			in_.item = .Failure
			in_.err = .Protocol
		} else if e := check_frame(j, incoming); e != .None {
			release_frame(incoming)
			in_.item = .Failure
			in_.err = e
		} else {
			sync.mutex_lock(&impl.mu)
			slot = lease_reserve_locked(impl)
			sync.mutex_unlock(&impl.mu)
			if slot == nil {
				release_frame(incoming)
				in_.item = .Failure
				in_.err = .Allocation
			} else {
				in_.slot = incoming.slot
				in_.pts_ms = incoming.pts_ms
			}
		}
	} else if incoming != nil {
		release_frame(incoming)
	}
	act := advance(&j.drive, in_)
	if slot != nil {
		if j.drive.took {
			sync.mutex_lock(&impl.mu)
			lease_adopt_locked(slot, incoming)
			sync.mutex_unlock(&impl.mu)
		} else {
			release_frame(incoming)
			sync.mutex_lock(&impl.mu)
			slot.used = false
			slot.refs = 0
			sync.cond_broadcast(&impl.cv)
			sync.mutex_unlock(&impl.mu)
		}
	}
	for act.kind == .Release {
		sync.mutex_lock(&impl.mu)
		sl := lease_find_drive_locked(impl, act.slot)
		if sl != nil {
			sl.drive = false
		}
		sync.mutex_unlock(&impl.mu)
		if sl != nil {
			lease_unref(sl, false)
		}
		act = advance(&j.drive, Input{kind = .Done, elapsed_ms = in_.elapsed_ms})
	}
	sync.mutex_lock(&impl.mu)
	impl.action = act
	impl.mode = j.drive.mode
	if j.drive.recovered && impl.current == j.id {
		impl.recovery_count = 1
	}
	sync.mutex_unlock(&impl.mu)
	return act
}

// job_event packages a probe result or the actual Show/Finish action, moving
// the Show lease out of the drive table.
job_event :: proc(j: ^Job, info: Info, err: Error) -> Event {
	impl := cast(^Session_Impl)j.owner
	j.sequence += 1
	ev := Event {
		id       = j.id,
		sequence = j.sequence,
	}
	if j.kind == .Probe {
		ev.kind = .Probe
		ev.info = info
		ev.err = err
		return ev
	}
	a := j.drive.action
	#partial switch a.kind {
	case .Show:
		ev.kind = .Show
		sync.mutex_lock(&impl.mu)
		sl := lease_find_drive_locked(impl, a.slot)
		if sl != nil {
			sl.drive = false
			ev.frame = lease_wrap(sl, false)
		}
		sync.mutex_unlock(&impl.mu)
		if sl == nil {
			ev.kind = .Finish
			ev.outcome = Outcome {
				kind = .Failed,
				err  = .Protocol,
			}
		}
	case .Finish:
		ev.kind = .Finish
		ev.outcome = a.outcome
	case:
		ev.kind = .Finish
		ev.outcome = Outcome {
			kind = .Failed,
			err  = .Protocol,
		}
	}
	return ev
}

// job_release ends an active job: drains interrupts, frees the path and token.
job_release :: proc(j: ^Job) {
	impl := cast(^Session_Impl)j.owner
	if impl == nil {
		return
	}
	// Any frame still in the drive table was never delivered.
	for {
		sync.mutex_lock(&impl.mu)
		var_sl: ^Lease_Slot
		for i in 0 ..< LEASE_SLOTS {
			sl := &impl.leases[i]
			if sl.used && sl.drive && !sl.releasing && sl.refs > 0 {
				var_sl = sl
				sl.drive = false
				break
			}
		}
		sync.mutex_unlock(&impl.mu)
		if var_sl == nil {
			break
		}
		lease_unref(var_sl, false)
	}
	sync.mutex_lock(&impl.mu)
	for impl.svc_busy > 0 {
		sync.cond_wait(&impl.cv, &impl.mu)
	}
	tok := impl.active_token
	impl.active_token = nil
	impl.cancel_req = false
	impl.active = false
	impl.active_id = {}
	impl.action = {}
	impl.mode = .Normal
	sync.cond_broadcast(&impl.cv)
	sync.mutex_unlock(&impl.mu)
	_ = tok
	free_job(j, impl.allocator)
}
