#+build darwin
package emaki_strip_window

// The headless host core: ownership, pane registry, ordered result consumption, metrics,
// scheduling state and close. Native hooks (native.odin) and Metal encoding (encode.odin) sit
// on top; the replay and the host tests drive these same procedures with a fake clock and
// fake endpoints.
//
// Single owner: every procedure runs on one serialized UI owner. `busy` guards the whole
// dispatch: an operation that arrives while another runs is rejected (ordinary input),
// retained (terminal release or cancel), coalesced (latest resize) or latched (blur, close).
//
// After each controller call the host consumes `result_events` in order, then capture
// instructions, the replay request and the scheduling fields, exactly once, before the next
// mutation. Nothing here keeps a second model: order, weights, tiers, focus, camera, wheel
// serials and pan state all come from the controller.

import retry_gate "../draw_gate"
import "base:intrinsics"
import "base:runtime"
import strip "../strip"
import carousel "../strip_controller"
import gest "../strip_gesture"
import NS "core:sys/darwin/Foundation"

Host_Status :: enum u8 {
	Ok,
	Closed, // not live
	Busy, // a dispatch is running (nested call)
	Invalid, // bad input, unregistered ID or controller refusal
	Capacity, // a configured limit would be exceeded
	Out_Of_Memory,
	Exhausted, // an identity or counter is used up
}

Up :: enum u8 {
	Recs,
	Hits,
	Slots,
	Cache,
	Controller,
}
Ups :: bit_set[Up;u8]

// Injected endpoints. Every procedure is optional: a nil one is skipped but counted.
Env :: struct {
	// lifetime: the refusal is borrowed for the callback.
	refused: proc(user: rawptr, refusal: ^Refusal),
	user:        rawptr,
	display:     proc(user: rawptr), // request one display
	close:       proc(user: rawptr), // request an orderly close
	defer_frame: proc(user: rawptr) -> bool, // abandon the running draw attempt
	arm_wake:    proc(user: rawptr, deadline_ms: u64), // replaces any earlier wake
	cancel_wake: proc(user: rawptr),
	observe:     proc(user: rawptr, e: strip.Event), // ordered strip events
	text:        Text_Backend,
}

Host_Config :: struct {
	limits:        carousel.Limits,
	controller:    carousel.Config,
	clip:          Maybe(gest.Rect), // optional host clip in window points
	cache_entries: int, // zero selects TEXT_CACHE_MAX_ENTRIES
	cache_bytes:   int, // zero selects TEXT_CACHE_MAX_BYTES
}

host_default_config :: proc() -> Host_Config {
	return Host_Config {
		limits = carousel.Limits{columns = 64, panes = 64, stack = 8, title_bytes = 4096, triggers = 4},
		controller = carousel.default_config(),
	}
}

// Copied hit row of the displayed sample. Clipped rows are in strip order.
Hit :: struct {
	id:   Pane_Id,
	rect: Rect, // full bounds in window points
	clip: Rect, // effective clip
}

Pane_Rec :: struct {
	gate: retry_gate.Gate,
	hold, drawn: bool,
	note: retry_gate.Text,
	used:       bool,
	dying:      bool, // detached: waiting for in-flight references to retire before destroy
	id:         Pane_Id,
	kind:       carousel.Pane_Kind,
	user:       rawptr,
	ops:        Pane_Ops,
	refs:       int, // custom operations in unretired slots
	has_tier:   bool,
	tier:       Tier,
	focused:    bool, // delivered focus state
	has_placed: bool,
	placed:     Placement,
	claims_cmd_j: bool, // from the Registration
}

Frame_Meta :: struct {
	seq:        u32,
	gen:        u64,
	panes:      int, // panes drawn
	headers:    int,
	retains:    bool,
	overview:   bool,
	focus_pane: Pane_Id,
	has_focus:  bool,
}

// Published on the main thread only during the custom retire callbacks.
// A discarded frame was never committed, including rollback during compose.
Retirement :: enum u8 {Pending, Discard, Success, Failure}

// One completion slot. `state` and the block are touched by the completion thread only
// through the atomic state (draw/native files); everything else is main-thread.
Slot_Res :: struct {
	list:  Draw_List,
	retiring: Retirement,
	live:  bool, // the list holds payloads that must be retired
	meta:  Frame_Meta,
	state: u32, // atomic completion state
	block: ^NS.Block,
	inc:   u64,
	sub:   bool, // the lifecycle recorded a release obligation
}

Cancel_Source :: enum {None, Loss, Revoke, Remove, Mode, Metrics, Blur, Close, Replace, Pan, Missing}

Cancel_Receipt :: struct {
	capture: Child_Capture,
	source: Cancel_Source,
	serial: int,
}

Child_Capture :: struct {
	active: bool,
	id:     Pane_Id,
	button: carousel.Button,
	token:  u64,
}

Sched :: struct {
	has:      bool,
	deadline: u64,
	token:    carousel.Timer_Token,
	armed:    bool,
}

Counters :: struct {
	refusals: u64,
	inputs:           int, // physical input operations accepted
	nested_dropped:   int,
	stale:            int,
	tier_events:      int,
	layout_calls:     int,
	child_draws:      int,
	child_events:     int,
	child_cancels:    int,
	frames:           int, // composed samples (controller frames)
	commits:          int, // attempts reconciled as committed
	completions:      int,
	abandoned:        int,
	display_requests: int,
	close_requests:   int,
	defers:           int,
	arms:             int,
	cancels:          int,
	timer_services:   int,
	replays:          int, // synthetic pairs delivered
	replays_dropped:  int,
	capture_acquires: int,
	capture_releases: int,
	destroys:         int,
	resizes:          int,
	focus_calls:      int,
}

PENDING_ACTIONS :: 4

Host :: struct {
	gate: retry_gate.Gate,
	refusal: Refusal,
	culprit: Pane_Id,
	stopped_short: bool,
	attempt_seq: u32,
	owner:         ^Host, // self while live: rejects copies and reinitialization
	allocator:     runtime.Allocator,
	env:           Env,
	cfg:           Host_Config,
	up:            Ups,
	ctx:           runtime.Context,
	ctl:           carousel.Controller,
	recs:          []Pane_Rec,
	nrecs:         int,
	hits:          []Hit,
	nhits:         int,
	hits_ok:       bool, // the copied hits belong to a published sample and nothing invalidated them
	hits_gen:      u64, // controller generation of the displayed sample
	lc:            Lifecycle,
	slots:         [SLOT_COUNT]Slot_Res,
	cache:         Text_Cache,
	metrics:       Metrics_In,
	have_metrics:  bool,
	busy:          bool,
	active:        bool, // window effective focus
	fchild_has:    bool,
	fchild:        Pane_Id,
	child_cap:     Child_Capture,
	// Borrowed only during the synchronous Cancel callback, after child_cap
	// has been cleared. A busy host by itself is not evidence of a Cancel.
	canceling:     Child_Capture,
	cancel_loss:   bool,
	cancel_current, cancel_pending, cancel_returned: Cancel_Receipt,
	leaving: int,
	win_capture:   bool,
	sched:         Sched,
	replay_has:    bool,
	replay:        carousel.Replay_Pair,
	next_token:    u64,
	anim:          bool, // the controller asked for the next animation frame
	leaked:        bool,
	failed:        bool,
	// Work retained while `busy`.
	pend_resize:   Maybe(Metrics_In),
	pend_up:       Maybe(Pointer_In),
	pend_blur:     bool,
	pend_gain:     bool, // a focus gain arrived while busy (applied after any latched blur)
	pend_close:    bool,
	pend_actions:  [PENDING_ACTIONS]carousel.Command_Action,
	npend_actions: int,
	cnt:           Counters,
}

g_host_epoch: u64

fresh_epoch :: proc() -> (u64, bool) {
	for {
		old := intrinsics.atomic_load(&g_host_epoch)
		if old >= max(u64) - 1 {
			return 0, false
		}
		if _, swapped := intrinsics.atomic_compare_exchange_strong(&g_host_epoch, old, old + 1); swapped {
			return old + 1, true
		}
	}
}

// ---- lifetime ---------------------------------------------------------------------------------

// Initializes a zero host in place. Rejects live reinitialization and copies. Acquires in a
// fixed order and unwinds in reverse on any failure, leaving the host zero.
host_init :: proc(h: ^Host, env: Env, cfg: Host_Config, allocator := context.allocator) -> Host_Status {
	if h == nil || h.owner != nil {
		return .Closed
	}
	lim := cfg.limits
	if lim.panes <= 0 || lim.columns <= 0 || lim.stack <= 0 || lim.panes > 1 << 20 || lim.columns > 1 << 20 {
		return .Invalid
	}
	if env.text.make == nil || env.text.destroy == nil {
		return .Invalid
	}
	epoch, eok := fresh_epoch()
	if !eok {
		return .Exhausted
	}
	h^ = {}
	h.allocator = allocator
	h.env = env
	h.cfg = cfg
	h.cfg.controller.triggers = nil
	h.ctx = context
	h.owner = h
	h.next_token = 1

	// Recs have room for every live pane plus the panes waiting on in-flight references.
	nrec := lim.panes * 2
	recs, rerr := make([]Pane_Rec, nrec, allocator)
	if rerr != nil {
		return host_init_fail(h, .Out_Of_Memory)
	}
	h.recs = recs
	h.up += {.Recs}
	hits, herr := make([]Hit, lim.panes, allocator)
	if herr != nil {
		return host_init_fail(h, .Out_Of_Memory)
	}
	h.hits = hits
	h.up += {.Hits}
	for i in 0 ..< SLOT_COUNT {
		draw_list_init(&h.slots[i].list, allocator)
	}
	h.up += {.Slots}
	ce := cfg.cache_entries if cfg.cache_entries > 0 else TEXT_CACHE_MAX_ENTRIES
	cb := cfg.cache_bytes if cfg.cache_bytes > 0 else TEXT_CACHE_MAX_BYTES
	if st := tc_init_status(&h.cache, env.text, ce, cb, allocator); st != .Ok {
		return host_init_fail(h, .Out_Of_Memory if st == .Allocation else .Invalid)
	}
	h.up += {.Cache}
	ccfg := cfg.controller
	if cst := carousel.init(&h.ctl, lim, ccfg, allocator); cst != .Ok {
		return host_init_fail(h, ctl_status(cst))
	}
	h.up += {.Controller}
	if !lc_open(&h.lc, epoch) {
		return host_init_fail(h, .Exhausted)
	}
	return .Ok
}

@(private = "file")
host_init_fail :: proc(h: ^Host, st: Host_Status) -> Host_Status {
	_ = host_unwind(h) // no acquisition exists before init completes: the cache holds no pin
	h^ = {}
	return st
}

// Releases owners in reverse acquisition order. Safe after a partial init (which holds no
// acquisitions). Returns false, with nothing released, while the text cache still holds a pin:
// the host keeps ownership and no native resource may be torn down.
@(private = "file")
host_unwind :: proc(h: ^Host) -> bool {
	if .Cache in h.up && tc_pin_count(&h.cache) != 0 {
		return false
	}
	if .Controller in h.up {
		carousel.release(&h.ctl)
		h.up -= {.Controller}
	}
	if .Cache in h.up {
		if !tc_destroy_strict(&h.cache) {
			return false
		}
		h.up -= {.Cache}
	}
	if .Slots in h.up {
		for i in 0 ..< SLOT_COUNT {
			draw_list_destroy(&h.slots[i].list)
		}
		h.up -= {.Slots}
	}
	if .Hits in h.up {
		delete(h.hits, h.allocator)
		h.hits = nil
		h.up -= {.Hits}
	}
	if .Recs in h.up {
		delete(h.recs, h.allocator)
		h.recs = nil
		h.up -= {.Recs}
	}
	return true
}

host_live :: proc(h: ^Host) -> bool {
	return h != nil && h.owner == h && lc_live(&h.lc)
}

// Accepting input: live, not failed and not in the middle of teardown.
host_accepting :: proc(h: ^Host) -> bool {
	return host_live(h) && !h.failed
}

// ---- registry --------------------------------------------------------------------------------

// Binary search over the sorted table. Dying records stay in place until they retire.
find_rec_any :: proc(h: ^Host, id: Pane_Id) -> int {
	lo, hi := 0, h.nrecs
	for lo < hi {
		mid := lo + (hi - lo) / 2
		v := h.recs[mid].id
		if v == id {
			return mid
		}
		if v < id {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return -1
}

find_rec :: proc(h: ^Host, id: Pane_Id) -> int {
	i := find_rec_any(h, id)
	if i >= 0 && h.recs[i].dying {
		return -1
	}
	return i
}

host_live_count :: proc(h: ^Host) -> int {
	n := 0
	for i in 0 ..< h.nrecs {
		if !h.recs[i].dying {
			n += 1
		}
	}
	return n
}

host_dying_count :: proc(h: ^Host) -> int {
	return h.nrecs - host_live_count(h)
}

rec_remove_at :: proc(h: ^Host, i: int) {
	copy(h.recs[i:h.nrecs - 1], h.recs[i + 1:h.nrecs])
	h.nrecs -= 1
	h.recs[h.nrecs] = {}
}

// Calls destroy once, removes the record.
rec_destroy_at :: proc(h: ^Host, i: int) {
	rec := h.recs[i]
	rec_remove_at(h, i)
	if rec.ops.destroy != nil {
		rec.ops.destroy(rec.id, rec.user)
	}
	h.cnt.destroys += 1
}

// ---- guards ------------------------------------------------------------------------------------

host_enter :: proc(h: ^Host) -> bool {
	if h.busy {
		h.cnt.nested_dropped += 1
		return false
	}
	h.busy = true
	return true
}

// Leaves the section and applies what arrived while it was held, each item cleared before
// it is applied so the unwind cannot recurse into itself. Order is fixed: pending teardown
// first (a latched close discards every other retained item; nothing fresh is admitted),
// then the items that invalidate hits and replays (blur and a gain that followed it, the
// newest resize), then the retained terminal pointer up, the queued synthetic click and
// the queued actions.
// A deferred close or resize can finish inside an outer leave. Only the
// outermost return releases the caller's borrow of the child registration.
@(private)
finish_leave :: proc(h: ^Host) {
	h.leaving -= 1
	if h.leaving == 0 && h.cancel_pending.source != .None {
		h.cancel_returned = h.cancel_pending
		h.cancel_pending = {}
	}
}

host_leave :: proc(h: ^Host, now: u64) {
	h.leaving += 1
	defer finish_leave(h)
	h.busy = false
	if h.pend_close {
		h.pend_close = false
		host_close(h) // clears the retained up, resize, blur, gain, replay and actions
		return
	}
	if h.pend_blur {
		gain := h.pend_gain
		h.pend_blur = false
		h.pend_gain = false
		host_focus(h, false, now)
		if gain {
			host_focus(h, true, now)
		}
	} else if h.pend_gain {
		h.pend_gain = false
		host_focus(h, true, now)
	}
	if m, has := h.pend_resize.?; has {
		h.pend_resize = nil
		host_resize(h, m, now)
	}
	if up, has := h.pend_up.?; has {
		h.pend_up = nil
		_ = host_pointer(h, up, now)
	}
	host_replay_run(h, now)
	for h.npend_actions > 0 && !h.busy && host_accepting(h) {
		a := h.pend_actions[0]
		copy(h.pend_actions[:h.npend_actions - 1], h.pend_actions[1:h.npend_actions])
		h.npend_actions -= 1
		_ = host_action(h, a, now)
	}
}

// An observer may enqueue an owned command for the next turn.
host_enqueue_action :: proc(h: ^Host, a: carousel.Command_Action) -> bool {
	if h.npend_actions >= PENDING_ACTIONS {
		return false
	}
	h.pend_actions[h.npend_actions] = a
	h.npend_actions += 1
	return true
}

// ---- endpoints ---------------------------------------------------------------------------------

host_request_display :: proc(h: ^Host) {
	h.cnt.display_requests += 1
	if h.env.display != nil {
		h.env.display(h.env.user)
	}
}

host_request_close :: proc(h: ^Host) {
	h.cnt.close_requests += 1
	if h.env.close != nil {
		h.env.close(h.env.user)
	}
}

host_defer_frame :: proc(h: ^Host) -> bool {
	h.cnt.defers += 1
	if h.env.defer_frame == nil {
		return true
	}
	return h.env.defer_frame(h.env.user)
}

// Content changed (child or strip): one coalesced display request.
host_damage :: proc(h: ^Host) {
	if lc_changed(&h.lc, true, false) {
		host_request_display(h)
	}
}

// Latches a failure and asks for an orderly close.
host_fail :: proc(h: ^Host) {
	h.failed = true
	lc_fail(&h.lc)
	host_cancel_wake(h)
	host_request_close(h)
}

host_cancel_wake :: proc(h: ^Host) {
	if h.sched.has || h.sched.armed {
		h.cnt.cancels += 1
		if h.env.cancel_wake != nil {
			h.env.cancel_wake(h.env.user)
		}
	}
	h.sched = {}
}

// ---- result consumption -------------------------------------------------------------------------

// Consumes one controller result in the required order: events, capture, replay request,
// scheduling and damage. Called exactly once per controller call, before the next mutation.
// Committed prefix effects are consumed even when status reports a later failure.
//
// `damage` is false for the frame result of the draw attempt that is composing the very
// state those events describe: the image being drawn already shows them, so they must not
// bump the revision or request another display. Continued animation is requested only after
// that attempt encodes (host_end_attempt).
host_apply :: proc(h: ^Host, res: ^carousel.Result, damage := true) {
	evs := carousel.result_events(res)
	for e in evs {
		switch e.kind {
		case .Layout_Changed:
			h.hits_ok = false
		case .Focus_Changed, .Camera_Target:
		case .Mode_Changed:
			h.hits_ok = false
			deliver_child_cancel(h, .Mode)
		case .Pane_Removed:
			host_detach(h, e.pane)
		}
		if h.env.observe != nil {
			h.env.observe(h.env.user, e)
		}
	}
	switch res.capture {
	case .None:
	case .Acquire:
		h.win_capture = true
		h.cnt.capture_acquires += 1
	case .Release:
		h.win_capture = false
		h.cnt.capture_releases += 1
	}
	if res.has_replay {
		h.replay_has = true
		h.replay = res.replay
	}
	if res.status != .Invalid_State {
		host_schedule(h, res)
	}
	h.anim = res.redraw_next_frame
	if damage && (len(evs) > 0 || res.redraw_now || res.redraw_next_frame) {
		host_damage(h)
	}
	host_reconcile_focus(h)
}

// Replaces the scheduled wheel wake from the result's absolute deadline and full token.
// Independent of damage and animation. An unchanged deadline arms nothing new.
host_schedule :: proc(h: ^Host, res: ^carousel.Result) {
	if res.has_deadline {
		if h.sched.has && h.sched.deadline == res.deadline_ms && h.sched.token == res.token && h.sched.armed {
			return
		}
		h.sched = Sched {
			has      = true,
			deadline = res.deadline_ms,
			token    = res.token,
			armed    = true,
		}
		h.cnt.arms += 1
		if h.env.arm_wake != nil {
			h.env.arm_wake(h.env.user, res.deadline_ms)
		}
		return
	}
	if h.sched.has {
		h.cnt.cancels += 1
		if h.env.cancel_wake != nil {
			h.env.cancel_wake(h.env.user)
		}
		h.sched = {}
	}
}

// Detaches a removed pane: cancel its capture, blur it, drop a replay aimed at it, then
// destroy once (or after its in-flight references retire).
host_detach :: proc(h: ^Host, id: Pane_Id) {
	i := find_rec(h, id)
	if i < 0 {
		return
	}
	if h.child_cap.active && h.child_cap.id == id {
		deliver_child_cancel(h, .Remove)
	}
	if h.replay_has && h.replay.target == id {
		h.replay_has = false
		h.cnt.replays_dropped += 1
	}
	if h.fchild_has && h.fchild == id {
		h.fchild_has = false
		if h.recs[i].focused {
			h.recs[i].focused = false
			child_focus(h, &h.recs[i], false)
		}
	}
	h.recs[i].dying = true
	for k in 0 ..< h.nhits {
		if h.hits[k].id == id {
			h.hits_ok = false
		}
	}
	if h.recs[i].refs == 0 {
		rec_destroy_at(h, i)
	}
}

child_focus :: proc(h: ^Host, rec: ^Pane_Rec, active: bool) {
	h.cnt.focus_calls += 1
	if rec.ops.focus != nil {
		rec.ops.focus(rec.id, rec.user, active)
	}
}

// Effective focus is the controller's focused pane in an active window while that pane is
// mounted (its delivered tier is not Offscreen). Logical focus stays with the controller
// while a child is unmounted: the child is blurred and receives no input, and focus returns
// when it is mounted again (host_compose reconciles after delivering tiers). Blur the old
// child before focusing the next; reconcile after every result.
host_reconcile_focus :: proc(h: ^Host) {
	want_has := false
	want: Pane_Id
	if h.active {
		if snap, ok := carousel.snapshot(&h.ctl); ok && snap.has_focus_pane {
			if i := find_rec(h, snap.focus_pane); i >= 0 && h.recs[i].has_tier && h.recs[i].tier != .Offscreen {
				want_has = true
				want = snap.focus_pane
			}
		}
	}
	if want_has == h.fchild_has && (!want_has || want == h.fchild) {
		return
	}
	if h.fchild_has {
		if i := find_rec(h, h.fchild); i >= 0 && h.recs[i].focused {
			h.recs[i].focused = false
			child_focus(h, &h.recs[i], false)
		}
	}
	h.fchild_has = want_has
	h.fchild = want
	if want_has {
		i := find_rec(h, want)
		h.recs[i].focused = true
		child_focus(h, &h.recs[i], true)
	}
}

// ---- child events -------------------------------------------------------------------------------

child_event :: proc(h: ^Host, rec: ^Pane_Rec, e: Event) -> Reply {
	if rec.ops.event == nil {
		return {}
	}
	h.cnt.child_events += 1
	r := rec.ops.event(rec.id, rec.user, e)
	if r.damage {
		host_damage(h)
	}
	return r
}

// Cancels a delivered child capture exactly once. No up without a delivered down.
host_cancel_child :: proc(h: ^Host) {
	deliver_child_cancel(h, .Revoke)
}

// A controller receipt for a missing button is distinct from a strip
// lifecycle transition (resize, visibility, focus or close).
host_cancel_lost_child :: proc(h: ^Host) {
	deliver_child_cancel(h, .Loss)
}

@(private)
deliver_child_cancel :: proc(h: ^Host, source: Cancel_Source) {
	if !h.busy || !h.child_cap.active || h.canceling.active || h.cancel_current.source != .None {
		return
	}
	saved := h.child_cap
	i := find_rec(h, saved.id)
	if i < 0 {h.child_cap = {}; return}
	h.cnt.child_cancels += 1
	h.cancel_current = {saved, source, h.cnt.child_cancels}
	defer h.cancel_current = {}
	if before := h.recs[i].ops.before_cancel; before != nil {
		before(saved.id, h.recs[i].user, h.cancel_current)
	}
	h.child_cap = {}
	{
		h.cancel_pending = h.cancel_current
		h.canceling, h.cancel_loss = saved, source == .Loss
		defer h.canceling, h.cancel_loss = {}, false
		_ = child_event(h, &h.recs[i], Cancel_Event{token=saved.token})
	}
}

// ---- registration ---------------------------------------------------------------------------------

ctl_status :: proc(s: carousel.Status) -> Host_Status {
	switch s {
	case .Ok:
		return .Ok
	case .Insufficient_Capacity, .Size_Overflow:
		return .Capacity
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Exhausted_Ids:
		return .Exhausted
	case .Invalid_State, .Invalid_Input, .Stale, .Unrepresentable:
		return .Invalid
	}
	return .Invalid
}

// Registers a pane. The record is reserved and every fallible check is done before the
// controller call. On success the returned ID is installed before observers run and the
// registration's destroy becomes the host's responsibility. On any failure ownership stays
// with the caller.
host_add_pane :: proc(h: ^Host, reg: Registration, now: u64) -> (id: Pane_Id, st: Host_Status) {
	if !host_accepting(h) {
		return 0, .Closed
	}
	if !host_enter(h) {
		return 0, .Busy
	}
	defer host_leave(h, now)
	if host_live_count(h) >= h.cfg.limits.panes || h.nrecs >= len(h.recs) {
		return 0, .Capacity
	}
	res := carousel.add_pane(&h.ctl, reg.kind, reg.title, reg.width)
	if res.status != .Ok || !res.has_id {
		host_apply(h, &res)
		if res.status == .Ok {
			return 0, .Invalid
		}
		return 0, ctl_status(res.status)
	}
	h.recs[h.nrecs] = Pane_Rec {
		used = true,
		id   = res.id,
		kind = reg.kind,
		user = reg.user,
		ops  = reg.ops,
		claims_cmd_j = reg.claims_cmd_j,
	}
	h.nrecs += 1
	host_apply(h, &res)
	return res.id, .Ok
}

// Activates an existing pane without replacing its adapter.
host_open_pane :: proc(h: ^Host, id: Pane_Id, now: u64) -> Host_Status {
	if !host_accepting(h) {
		return .Closed
	}
	if !host_enter(h) {
		return .Busy
	}
	defer host_leave(h, now)
	res := carousel.open_pane(&h.ctl, id)
	host_apply(h, &res)
	return ctl_status(res.status)
}

// Removal always goes through the controller; the host detaches on Pane_Removed.
host_close_pane :: proc(h: ^Host, id: Pane_Id, now: u64) -> Host_Status {
	if !host_accepting(h) {
		return .Closed
	}
	if !host_enter(h) {
		return .Busy
	}
	defer host_leave(h, now)
	res := carousel.close_pane(&h.ctl, id)
	host_apply(h, &res)
	return ctl_status(res.status)
}

// ---- metrics -----------------------------------------------------------------------------------------

host_resize :: proc(h: ^Host, m: Metrics_In, now: u64) {
	if !host_accepting(h) {
		return
	}
	if h.busy {
		h.pend_resize = m // the newest sample wins
		h.cnt.nested_dropped += 1
		return
	}
	h.busy = true
	defer host_leave(h, now)
	host_metrics_apply(h, m)
}

// Publishes metrics: geometry to the controller, damage to the lifecycle. Identical values
// (revision aside) change nothing. A pixel-only or scale-only change invalidates drawing but
// does not remeasure.
host_metrics_apply :: proc(h: ^Host, m: Metrics_In) {
	if h.have_metrics {
		o := h.metrics
		if o.width == m.width && o.height == m.height && o.scale == m.scale && o.pixel_w == m.pixel_w && o.pixel_h == m.pixel_h {
			h.metrics.revision = m.revision
			return
		}
	}
	retry_gate.clear(&h.gate)
	for &rec in h.recs[:h.nrecs] {
		retry_gate.clear(&rec.gate)
		rec.hold = false
	}
	old := h.metrics
	had := h.have_metrics
	h.metrics = m
	h.have_metrics = true
	h.cnt.resizes += 1
	h.hits_ok = false
	valid := metrics_ok(m)
	if valid && (!had || old.width != m.width || old.height != m.height) {
		deliver_child_cancel(h, .Metrics) // the child's drag basis changed
		clip: Maybe(gest.Rect)
		clip = h.cfg.clip
		res := carousel.measure(&h.ctl, gest.Pos{}, u64(m.width), m.height, clip)
		host_apply(h, &res)
	} else if had && (old.scale != m.scale || old.pixel_w != m.pixel_w || old.pixel_h != m.pixel_h) {
		deliver_child_cancel(h, .Metrics)
	}
	if lc_resize(&h.lc, valid) {
		host_request_display(h)
	}
}

// Window-space strip rectangle (origin is the window's top-left).
host_strip_rect :: proc(h: ^Host) -> Rect {
	return Rect{0, 0, f64(u64(h.metrics.width)), h.metrics.height}
}

// Host clip in f64 window points. The drawable extent bounds it.
host_extent :: proc(h: ^Host) -> Rect {
	return Rect{0, 0, h.metrics.width, h.metrics.height}
}

host_effective_clip :: proc(h: ^Host) -> Rect {
	r := rect_intersect(host_strip_rect(h), host_extent(h))
	if c, has := h.cfg.clip.?; has {
		r = rect_intersect(r, Rect{f64(c.x), f64(c.y), f64(c.w), f64(c.h)})
	}
	return r
}

// ---- activity, wake, tick ---------------------------------------------------------------------------

// Window effective focus changes. Loss deactivates the controller once (a repeated loss is a
// no-op), consumes its settlement and release effects, invalidates a deferred replay
// (counted), cancels child capture and blurs the focused child. Gain restores effective
// child focus. Every real change repaints: the focused border and the caret depend on it.
host_focus :: proc(h: ^Host, active: bool, now: u64) {
	if !host_accepting(h) {
		return
	}
	if h.busy {
		// A blur is never dropped: it is latched, and a gain that follows it is replayed
		// after it so the final state is the last one requested.
		if !active {
			h.pend_blur = true
			h.pend_gain = false // a trailing blur supersedes any earlier latched gain
		} else if h.pend_blur || !h.active {
			h.pend_gain = true
		}
		h.cnt.nested_dropped += 1
		return
	}
	if active == h.active {
		return
	}
	h.busy = true
	defer host_leave(h, now)
	if active {
		h.active = true
		host_reconcile_focus(h)
		host_damage(h)
		return
	}
	h.active = false
	if h.replay_has {
		h.replay_has = false
		h.cnt.replays_dropped += 1
	}
	deliver_child_cancel(h, .Blur)
	res := carousel.deactivate(&h.ctl, now)
	host_apply(h, &res, false)
	host_reconcile_focus(h)
	host_damage(h)
}

// A scheduled wheel wake fired. Early wakes keep the deadline and re-arm; a stale token has
// no effect. A timer alone never requests a display: only the result's own damage does.
host_timer :: proc(h: ^Host, now: u64) {
	if !host_accepting(h) || !h.sched.has {
		return
	}
	if !host_enter(h) {
		return
	}
	defer host_leave(h, now)
	h.cnt.timer_services += 1
	h.sched.armed = false
	res := carousel.timer(&h.ctl, h.sched.token, now)
	if res.status == .Stale {
		h.cnt.stale += 1
	}
	host_apply(h, &res)
	if h.sched.has && !h.sched.armed {
		h.sched.armed = true
		h.cnt.arms += 1
		if h.env.arm_wake != nil {
			h.env.arm_wake(h.env.user, h.sched.deadline)
		}
	}
}

// Capacity may have returned: one wake for the retained damage.
host_tick :: proc(h: ^Host, now: u64) {
	if !host_live(h) || h.failed {return}
	_ = retry_gate.due(&h.gate, now)
	if !retry_gate.ready(h.gate, now) {return}
	pane_due := false
	for &rec in h.recs[:h.nrecs] {
		if rec.used && !rec.dying && retry_gate.due(&rec.gate, now) {pane_due = true}
	}
	if pane_due {host_damage(h)}
	if lc_tick(&h.lc) {
		host_request_display(h)
	}
}

// Whether a service timer still has a reason to run: retained damage, an unfinished slot or
// a pending wheel wake. At idle this is false and nothing polls.
host_needs_service :: proc(h: ^Host) -> bool {
	if h.lc.phase != .Live {
		return lc_occupied(&h.lc) > 0
	}
	if retry_gate.pending(h.gate) {return true}
	for &rec in h.recs[:h.nrecs] {
		if rec.used && !rec.dying && retry_gate.pending(rec.gate) {return true}
	}
	return h.lc.deferred || lc_occupied(&h.lc) > 0
}

// ---- close -----------------------------------------------------------------------------------------

// Requested or native close, or failure. Stops admission, invalidates timers and cancels
// outstanding input work without forcing a wheel commit. Repeated calls are harmless. A close
// that arrives while a dispatch runs is latched and applied first on its unwind.
host_close :: proc(h: ^Host) {
	if h == nil || h.owner != h {
		return
	}
	if h.busy {
		h.pend_close = true
		return
	}
	h.leaving += 1
	defer finish_leave(h)
	lc_close(&h.lc)
	if h.replay_has {
		h.replay_has = false
		h.cnt.replays_dropped += 1
	}
	h.pend_up = nil
	h.pend_resize = nil
	h.pend_blur = false
	h.pend_gain = false
	h.npend_actions = 0
	if h.child_cap.active {
		h.busy = true
		deliver_child_cancel(h, .Close)
		h.busy = false
	}
	host_cancel_wake(h)
}

// Destroys children, cache, slots and controller once every slot is free. Returns false
// while a dispatch is running (a reentrant call from a callback; the close it requested is
// latched), while a slot is occupied or while storage is pinned. The focused child is
// blurred before any child state is released.
host_destroy :: proc(h: ^Host) -> bool {
	if h == nil || h.owner != h {
		return true
	}
	if h.busy {
		host_close(h) // latches the close; teardown happens on a later top-level call
		return false
	}
	if h.leaked || h.lc.pinned {
		return false
	}
	host_close(h)
	if h.lc.phase != .Destroyed { // already torn down by an earlier lc_teardown: nothing to wait for
		if !lc_drain(&h.lc) || !lc_teardown(&h.lc) {
			return false
		}
	}
	h.busy = true // callbacks issued during teardown are rejected as nested
	// Retire anything a slot still lists (abandoned frames), then blur and destroy panes.
	for i in 0 ..< SLOT_COUNT {
		slot_retire(h, i)
	}
	if tc_pin_count(&h.cache) != 0 {
		// A pin outlived slot retirement: keep every resource, the cache and its sprites
		// included, and report that the host did not tear down.
		h.busy = false
		return false
	}
	for i in 0 ..< h.nrecs {
		if h.recs[i].focused {
			h.recs[i].focused = false
			child_focus(h, &h.recs[i], false)
		}
	}
	h.fchild_has = false
	for h.nrecs > 0 {
		i := h.nrecs - 1
		h.recs[i].dying = true
		h.recs[i].refs = 0
		rec_destroy_at(h, i)
	}
	if !host_unwind(h) {
		h.busy = false
		return false
	}
	h.busy = false
	h.owner = nil
	return true
}

// ---- small helpers ---------------------------------------------------------------------------------

pan_mods :: proc "contextless" (m: Mods) -> gest.Pan_Modifiers {
	return gest.Pan_Modifiers{alt = .Option in m, shift = .Shift in m, control = .Control in m, platform = .Command in m}
}

ctl_mods :: proc "contextless" (m: Mods) -> carousel.Modifiers {
	return carousel.Modifiers{platform = .Command in m, shift = .Shift in m, alt = .Option in m, control = .Control in m}
}

// Hardware key codes of the strip chords (kVK_ANSI_* and arrow keys).
key_from_code :: proc "contextless" (code: u16) -> carousel.Key {
	switch code {
	case 4:
		return .H
	case 38:
		return .J
	case 40:
		return .K
	case 37:
		return .L
	case 15:
		return .R
	case 3:
		return .F
	case 31:
		return .O
	case 43:
		return .Comma
	case 47:
		return .Period
	case 123:
		return .Left
	case 124:
		return .Right
	}
	return .Other
}

// The slot resources (tests).
slot_ptr :: proc(h: ^Host, i: int) -> ^Slot_Res {
	return &h.slots[i]
}
