#+build darwin
package editor_video

import "base:runtime"
import "base:intrinsics"
import "core:sync"
import d "decisions"
import re "../rich_editor"
import r "../rich"
import rl "../rich_layout"
import rp "../rich_paint"
import ma "../media_access"
import mp "../media_playback"
import rm "../rich_media"
import vs "../video_source"
import pb "../../vendor/gekko/pixel_buffer"
import "../media_playback/platform"

MAX_MOVIES :: d.MAX_RESIDENTS

Binding :: struct {
	lifetime,incarnation,id,layout: u64,
	slot: int,
}

@(private)
Resident :: struct {
	key: d.Resident_Key,
	src,poster: [d.MAX_PATH_BYTES]u8,
	incarnation,layout: u64,
	request: rp.Media_Request,
	visual: Visual,
	thumbnail: ^Thumbnail,
	token: Placement_Token,
	bridge: vs.Bridge,
	setup: pb.Status,
	region: Region_Record,
	store: r.Rich_Store,
	session: mp.Session,
	initialized,disposed,projected: bool,
	failure: mp.Error,
	poster_picture: Poster,
}

Host :: struct {
	self: ^Host,
	panel: ^re.Panel,
	thread: int,
	lifetime: u64,
	serials: d.Identity_Counter,
	source: mp.Source,
	output: mp.Output,
	posters: []Preloaded_Poster,
	allocator: runtime.Allocator,
	residents: [MAX_MOVIES]Resident,
	capture: Capture,
	// Poster files are opened only below these folders, on one loader worker, and
	// painted with one painter of each kind.
	roots: ma.Roots,
	loader: rm.Loader,
	paint: Painters,
	busy,closing,blocked,invalid,retry_damage,reconcile_pending: bool,
}

@(private)
last_host: u64

@(private)
new_lifetime :: proc() -> u64 {
	for {
		old := intrinsics.atomic_load(&last_host)
		if old == max(u64) {return 0}
		if _,ok := intrinsics.atomic_compare_exchange_strong(&last_host,old,old+1); ok {return old+1}
	}
}

// The allocator and source context must support worker threads and outlive
// close. Keep the address of the zero-initialized host stable until it drains.
attach :: proc(h: ^Host,p: ^re.Panel,allocator: runtime.Allocator,source := mp.Source{},output := mp.Output{}, posters: []Preloaded_Poster = nil, poster_roots: []string = nil) -> re.Error {
	if h == nil || p == nil || allocator.procedure == nil {return .Invalid}
	if h.self != nil {return .Busy}
	src := source
	if src == {} {src = platform.source()}
	if !mp.source_valid(src) || mp.output_valid(output) != .None || !valid_posters(posters) {return .Invalid}
	lifetime := new_lifetime()
	if lifetime == 0 {return .Overflow}
	roots: ma.Roots
	if len(poster_roots) > 0 && ma.roots_init(&roots, poster_roots, allocator) != .None {return .Invalid}
	h^ = {self=h,panel=p,thread=int(sync.current_thread_id()),lifetime=lifetime,
	      source=src,output=output,posters=posters,allocator=allocator,roots=roots}
	e := re.attach_media_observer(p,{user=h,invalidated=invalidate,layout=observe,service=turn,needs_service=needs_turn,press=press,draw_video=draw_video,closing=begin_close})
	if e != .None {
		ma.roots_destroy(&h.roots)
		h^ = {}
		return e
	}
	// An already current panel delivered its layout synchronously. Schedule
	// reconciliation and damage so an existing frame displays the new host.
	if re.state(p).current {h.reconcile_pending = true}
	return e
}

@(private)
available :: proc(h: ^Host) -> bool {
	return h != nil && h.self == h && h.thread == int(sync.current_thread_id()) && !h.busy
}

// Only the synchronous panel callback belonging to our guarded capture may
// reenter the host. A copied host or a callback on another thread has no authority.
@(private)
capture_callback :: proc(h: ^Host) -> bool {
	return h != nil && h.self == h && h.thread == int(sync.current_thread_id()) &&
	       h.busy && h.capture.encoding && h.panel != nil && h.panel.busy != 0
}

@(private)
move :: proc(s: ^Resident,action: d.Slot_Action) {
	state,ok := d.slot_transition(s.key.state,action,false)
	assert(ok)
	s.key.state = state
}

@(private)
stop :: proc(s: ^Resident) {
	if s.initialized && !s.disposed {
		mp.dispose(&s.session)
		s.disposed = true
	}
}

@(private)
revoke :: proc(h: ^Host, s: ^Resident) {
	poster_drop(h, s)
	s.token = {}
	s.layout = 0
	if s.key.state == .Live || s.key.state == .Failed {
		move(s,.Revoke)
		stop(s)
	}
}

@(private)
drain :: proc(h: ^Host, s: ^Resident) {
	if s.region.phase != .Vacant {return}
	if s.bridge.self != nil && vs.destroy(&s.bridge) != .Ok {return}
	if s.initialized {
		if !s.disposed || !mp.join_ready(&s.session) {return}
		if mp.join_destroy(&s.session).kind != .OK {return}
		s.initialized = false
	}
	if s.projected {r.store_destroy(&s.store);s.projected = false}
	if s.key.state == .Draining {
		poster_release(h, s)
		move(s,.Drained)
		s^ = {}
	}
}

@(private)
matches :: proc(key: d.Resident_Key,el: r.Rich_Element) -> bool {
	v,ok := el.media.(r.Video)
	return ok && key.id == el.id && d.same_key(key.src,key.poster_present,key.poster,v.src,v.poster.present,v.poster.value)
}

@(private)
invalidate :: proc(user: rawptr,items: []r.Rich_Element,replaced: bool) {
	h := (^Host)(user)
	// A capture holds the host guard while encode_frame may synchronously
	// invalidate a failed layout under the panel guard. This callback must
	// revoke authority even though ordinary reentry remains forbidden.
	if (!available(h) && !capture_callback(h)) || h.closing {return}
	was_busy := h.busy
	h.busy = true
	defer h.busy = was_busy
	h.blocked = false
	h.reconcile_pending = false
	clear_tokens(h)
	for &s in h.residents {
		s.layout = 0
		if s.key.state != .Live && s.key.state != .Failed {continue}
		keep := false
		if !replaced {
			for el in items {
				if matches(s.key,el) {keep = true;break}
			}
		}
		if !keep {revoke(h, &s)}
	}
}

@(private)
start :: proc(h: ^Host,s: ^Resident,el: r.Rich_Element) {
	serial,ok := d.issue_identity(&h.serials)
	if !ok {h.invalid = true;return}
	v := el.media.(r.Video)
	s.incarnation = serial
	if v.poster.present && len(v.poster.value) > 0 {
		for poster in h.posters {
			if poster.path == v.poster.value {s.thumbnail = poster.image; break}
		}
		if s.thumbnail == nil {poster_open(h, s, v.poster.value)}
	}
	s.key.id = el.id
	copy(s.src[:],transmute([]u8)v.src)
	s.key.src = string(s.src[:len(v.src)])
	if v.poster.present {
		s.key.poster_present = true
		copy(s.poster[:],transmute([]u8)v.poster.value)
		s.key.poster = string(s.poster[:len(v.poster.value)])
	}
	move(s,.Admit)
	r.store_init(&s.store,h.allocator)
	s.projected = true
	item := el
	item.pos = 0
	if r.store_restore(&s.store,r.PLACEHOLDER,nil,nil,[]r.Rich_Element{item}) != .None {
		s.failure = .Allocation
	} else {
		s.failure = mp.session_init(&s.session,h.source,h.output,h.allocator)
		if s.failure == .None {
			s.initialized = true
			s.failure = mp.bind(&s.session,&s.store,el.id)
		}
	}
	if s.failure != .None {move(s,.Setup_Failed);stop(s)}
	else {
		move(s,.Setup_Ok)
		// Bind can change the playback row before the first worker delivery.
		// Publish that state immediately instead of presenting a zero-value
		// visual until the first service turn.
		_ = refresh(s, mp.Status{})
	}
}

@(private)
observe :: proc(user: rawptr,view: rl.View,items: []r.Rich_Element,vp: re.Viewport,generation: u64) {
	h := (^Host)(user)
	// Capture keeps the host busy across encode_frame, but that call may build
	// a fresh layout and synchronously deliver it under the panel's guard.
	// Admit only that owner-thread callback while preserving the outer guard.
	if (!available(h) && !capture_callback(h)) || h.closing {return}
	was_busy := h.busy
	h.busy = true
	defer h.busy = was_busy
	h.invalid = true
	// An inconsistent snapshot has no authoritative demand. Revoke existing
	// residents on every early return, rather than retaining invisible workers.
	defer if h.invalid {
		h.blocked = false
		h.reconcile_pending = false
		for &s in h.residents {revoke(h, &s)}
	}
	// Exhaustion is permanent for this host, including snapshots with no
	// demand. Never restore authority after an identity could not be issued.
	if h.serials.exhausted {return}
	keys: [MAX_MOVIES]d.Resident_Key
	for &s,i in h.residents {s.layout = 0;keys[i] = s.key}
	selected: [MAX_MOVIES]d.Demand_Key
	requests: [MAX_MOVIES]rp.Media_Request
	elements: [MAX_MOVIES]r.Rich_Element
	count,matched := 0,0
	for raw,i in view.raw_media {
		for prior in view.raw_media[:i] {if prior.id == raw.id {return}}
		published := -1
		for pub,j in view.media {
			if pub.id != raw.id {continue}
			if published >= 0 {return}
			published = j
		}
		if published < 0 {continue}
		matched += 1
		index := -1
		for el,j in items {
			if el.id != raw.id {continue}
			if index >= 0 {return}
			index = j
		}
		if index < 0 {return}
		el := items[index]
		v,video := el.media.(r.Video)
		if !video || count == MAX_MOVIES || !d.supported_key(v.src,v.poster.present,v.poster.value) {continue}
		req,valid,visible := request_for_slot(view,vp,raw,view.media[published])
		if !valid {return}
		if !visible {continue}
		selected[count] = {el.id,v.src,v.poster.present,v.poster.value}
		requests[count],elements[count] = req,el
		count += 1
	}
	if matched != len(view.media) {return}
	plan,ok := d.plan_reconcile(keys,selected[:count])
	if !ok {return}
	h.invalid,h.blocked,h.reconcile_pending = false,plan.blocked,false
	for &s,i in h.residents {if plan.revoke[i] {revoke(h, &s)}}
	for &s,i in h.residents {
		if j := plan.admit[i]; j >= 0 {
			start(h,&s,elements[j])
			if h.invalid {return}
		}
		if s.key.state != .Live && s.key.state != .Failed {continue}
		for el,j in elements[:count] {
			if matches(s.key,el) {s.layout,s.request = generation,requests[j];break}
		}
	}
}

binding :: proc(h: ^Host,id: u64) -> (Binding,bool) {
	if !available(h) || h.closing || h.invalid {return {},false}
	for &s,i in h.residents {
		if s.key.id == id && s.layout != 0 && (s.key.state == .Live || s.key.state == .Failed) {
			return {h.lifetime,s.incarnation,id,s.layout,i},true
		}
	}
	return {},false
}

// Live bindings in the current layout. The result borrows the caller's out.
visible :: proc(h: ^Host, out: ^[MAX_MOVIES]Binding) -> []Binding {
	if !available(h) || h.closing || h.invalid || out == nil {return nil}
	count := 0
	for &s, i in h.residents {
		if s.key.state != .Live || s.layout == 0 {continue}
		out[count] = {h.lifetime, s.incarnation, s.key.id, s.layout, i}
		count += 1
	}
	return out[:count]
}

failure_of :: proc(h: ^Host, id: u64) -> (mp.Error, bool) {
	b, found := binding(h, id)
	if !found || h.residents[b.slot].key.state != .Failed {return .None, false}
	return h.residents[b.slot].failure, true
}

current :: proc(h: ^Host,b: Binding) -> bool {
	if !available(h) || h.closing || h.invalid || b.slot < 0 || b.slot >= len(h.residents) {return false}
	s := &h.residents[b.slot]
	return b.layout != 0 && s.layout == b.layout && b.id == s.key.id && s.key.state == .Live &&
	       d.current_identity(h.lifetime,s.incarnation,s.key.state,b.lifetime,b.incarnation)
}

// Retry a confirmed failed resident only after its session and projection have
// drained. The old incarnation loses authority before capacity is reused.
retry :: proc(h: ^Host, b: Binding) -> re.Error {
	if !available(h) || h.closing {return .Busy}
	if h.invalid || b.slot < 0 || b.slot >= len(h.residents) {return .Stale}
	s := &h.residents[b.slot]
	if b.layout == 0 || b.layout != s.layout || b.id != s.key.id ||
	   !d.current_identity(h.lifetime,s.incarnation,s.key.state,b.lifetime,b.incarnation) {
		return .Stale
	}
	if s.key.state != .Failed {return .Invalid}
	if s.initialized || s.projected || s.bridge.self != nil || s.region.phase != .Vacant {return .Busy}
	s.layout = 0
	s.token = {}
	move(s,.Retry)
	h.blocked = true
	h.retry_damage = true
	return .None
}

// Pump at most one delivery per active source. Never join a live worker.
service :: proc(h: ^Host) -> re.Error {
	if !available(h) || h.closing {return .Busy}
	return re.service_media(h.panel,h)
}

// Retry Busy on the owner thread until every asynchronous source is gone.
@(private)
begin_close :: proc(user: rawptr) {
	h := (^Host)(user)
	if !available(h) || h.closing {return}
	h.closing = true
	h.busy = true
	clear_tokens(h)
	for &s in h.residents {revoke(h, &s)}
	h.busy = false
}

close :: proc(h: ^Host) -> re.Error {
	if h == nil || h.self == nil {return .None}
	if !available(h) {return .Busy}
	if h.panel.busy != 0 {return .Busy}
	h.closing = true
	h.busy = true
	done := true
	for &s in h.residents {
		revoke(h, &s)
		if s.key.state == .Draining {drain(h, &s)}
		if s.key.state != .Free {done = false}
	}
	h.busy = false
	if !done || h.capture.pending {return .Busy}
	// Every resident is Free: join the loader and release the painters and roots.
	rm.close(&h.loader)
	release_painters(h)
	ma.roots_destroy(&h.roots)
	if e := re.detach_media_observer(h.panel,h); e != .None {return e}
	h^ = {}
	return .None
}
