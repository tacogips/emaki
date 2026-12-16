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
import mp "../media_playback"
import av "../media_playback/avfoundation"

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
	store: r.Rich_Store,
	session: mp.Session,
	initialized,disposed,projected: bool,
	failure: mp.Error,
}

Host :: struct {
	self: ^Host,
	panel: ^re.Panel,
	thread: int,
	lifetime: u64,
	serials: d.Identity_Counter,
	source: mp.Source,
	output: mp.Output,
	allocator: runtime.Allocator,
	residents: [2]Resident,
	busy,closing,blocked,invalid: bool,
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
attach :: proc(h: ^Host,p: ^re.Panel,allocator: runtime.Allocator,source := mp.Source{},output := mp.Output{}) -> re.Error {
	if h == nil || p == nil || allocator.procedure == nil {return .Invalid}
	if h.self != nil {return .Busy}
	src := source
	if src == {} {src = av.source_with_mode(.Prefer_Native)}
	if !mp.source_valid(src) || mp.output_valid(output) != .None {return .Invalid}
	lifetime := new_lifetime()
	if lifetime == 0 {return .Overflow}
	h^ = {self=h,panel=p,thread=int(sync.current_thread_id()),lifetime=lifetime,
	      source=src,output=output,allocator=allocator}
	e := re.attach_media_observer(p,{user=h,invalidated=invalidate,layout=observe})
	if e != .None {h^ = {}}
	return e
}

@(private)
available :: proc(h: ^Host) -> bool {
	return h != nil && h.self == h && h.thread == int(sync.current_thread_id()) && !h.busy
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
revoke :: proc(s: ^Resident) {
	s.layout = 0
	if s.key.state == .Live || s.key.state == .Failed {
		move(s,.Revoke)
		stop(s)
	}
}

@(private)
drain :: proc(s: ^Resident) {
	if s.initialized {
		if !s.disposed || !mp.join_ready(&s.session) {return}
		if mp.join_destroy(&s.session).kind != .OK {return}
		s.initialized = false
	}
	if s.projected {r.store_destroy(&s.store);s.projected = false}
	if s.key.state == .Draining {move(s,.Drained);s^ = {}}
}

@(private)
matches :: proc(key: d.Resident_Key,el: r.Rich_Element) -> bool {
	v,ok := el.media.(r.Video)
	return ok && key.id == el.id && d.same_key(key.src,key.poster_present,key.poster,v.src,v.poster.present,v.poster.value)
}

@(private)
invalidate :: proc(user: rawptr,items: []r.Rich_Element,replaced: bool) {
	h := (^Host)(user)
	if !available(h) || h.closing {return}
	h.busy = true
	defer h.busy = false
	h.blocked = false
	for &s in h.residents {
		s.layout = 0
		if s.key.state != .Live && s.key.state != .Failed {continue}
		keep := false
		if !replaced {
			for el in items {
				if matches(s.key,el) {keep = true;break}
			}
		}
		if !keep {revoke(&s)}
	}
}

@(private)
start :: proc(h: ^Host,s: ^Resident,el: r.Rich_Element) {
	serial,ok := d.issue_identity(&h.serials)
	if !ok {h.invalid = true;return}
	v := el.media.(r.Video)
	s.incarnation = serial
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
	else {move(s,.Setup_Ok)}
}

@(private)
observe :: proc(user: rawptr,view: rl.View,items: []r.Rich_Element,vp: re.Viewport,generation: u64) {
	h := (^Host)(user)
	if !available(h) || h.closing {return}
	h.busy = true
	defer h.busy = false
	h.invalid = true
	// An inconsistent snapshot has no authoritative demand. Revoke existing
	// residents on every early return, rather than retaining invisible workers.
	defer if h.invalid {
		h.blocked = false
		for &s in h.residents {revoke(&s)}
	}
	keys: [2]d.Resident_Key
	for &s,i in h.residents {s.layout = 0;keys[i] = s.key}
	selected: [2]d.Demand_Key
	requests: [2]rp.Media_Request
	elements: [2]r.Rich_Element
	count,matched := 0,0
	m := vp.metrics
	origin := [2]f64{vp.bounds.x,vp.bounds.y}
	mask := rp.rect_intersect(rp.rect_intersect(vp.bounds,vp.clip),{0,0,m.width,m.height})
	mask = rp.rect_intersect(rp.irect_to_rect(view.inputs.viewport,origin),mask)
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
		if !video || count == 2 || !d.supported_key(v.src,v.poster.present,v.poster.value) {continue}
		req := rp.Media_Request{id=raw.id,logical={m.width,m.height},pixels={m.pixel_w,m.pixel_h},
		                        scale={f64(m.pixel_w)/m.width,f64(m.pixel_h)/m.height}}
		valid,visible: bool
		req.slot,req.clip,req.clip_px,valid,visible = rp.media_placement(raw.rect,view.media[published].rect,origin,mask,req.logical,req.pixels)
		if !valid {return}
		if !visible {continue}
		selected[count] = {el.id,v.src,v.poster.present,v.poster.value}
		requests[count],elements[count] = req,el
		count += 1
	}
	if matched != len(view.media) {return}
	plan,ok := d.plan_reconcile(keys,selected[:count])
	if !ok {return}
	h.invalid,h.blocked = false,plan.blocked
	for &s,i in h.residents {if plan.revoke[i] {revoke(&s)}}
	for &s,i in h.residents {
		if j := plan.admit[i]; j >= 0 {start(h,&s,elements[j])}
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
	if s.initialized || s.projected {return .Busy}
	s.layout = 0
	move(s,.Retry)
	h.blocked = true
	return .None
}

// Pump at most one delivery per active source. Never join a live worker.
service :: proc(h: ^Host) -> re.Error {
	if !available(h) || h.closing {return .Busy}
	h.busy = true
	freed := false
	for &s in h.residents {
		if s.key.state == .Live {
			phase := mp.snapshot(&s.session).phase
			if phase == .Probing || phase == .Decoding {
				result := mp.pump(&s.session)
				if mp.snapshot(&s.session).phase == .Unavailable {
					s.failure = result.err
					move(&s,.Unavailable)
					stop(&s)
				}
			}
		}
		if s.key.state == .Draining || s.key.state == .Failed {
			drain(&s)
			if s.key.state == .Free {freed = true}
		}
	}
	h.busy = false
	if freed && h.blocked {return re.reconcile_media(h.panel,h)}
	return .Invalid if h.invalid else .None
}

// Retry Busy on the owner thread until every asynchronous source is gone.
close :: proc(h: ^Host) -> re.Error {
	if h == nil || h.self == nil {return .None}
	if !available(h) {return .Busy}
	if !h.closing {
		if e := re.detach_media_observer(h.panel,h); e != .None {return e}
		h.closing = true
	}
	h.busy = true
	done := true
	for &s in h.residents {
		revoke(&s)
		if s.key.state == .Draining {drain(&s)}
		if s.key.state != .Free {done = false}
	}
	h.busy = false
	if !done {return .Busy}
	h^ = {}
	return .None
}
