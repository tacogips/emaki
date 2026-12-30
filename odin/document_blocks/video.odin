#+build darwin
package document_blocks

// Video players. players.Pool decides which visible videos own one; this file applies the
// decisions to a session, its one-element store and its frame texture.

import pl "./players"
import ed "../editor_video/decisions"
import ma "../media_access"
import mp "../media_playback"
import rich "../rich"
import dh "../document_host"
import gpu "../../vendor/gekko/gpu"
import gimg "../../vendor/gekko/images"

// Worker thread. The document string reaches the real source only as the checked path.
@(private)
guard_probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	g := (^Guard)(ctx)
	checked, why := ma.check(g.roots, path, g.allocator)
	if why != .None {return {}, .Path}
	defer delete(checked, g.allocator)
	return g.source.probe(g.source.ctx, checked, out, c)
}

@(private)
guard_open :: proc(ctx: rawptr, path: string, info: mp.Info, start_slot: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	g := (^Guard)(ctx)
	checked, why := ma.check(g.roots, path, g.allocator)
	if why != .None {return {}, .Path}
	defer delete(checked, g.allocator)
	return g.source.open(g.source.ctx, checked, info, start_slot, c)
}

// The record keeps what outlives a player: refusal, failure and the shown position.
@(private)
video_record :: proc(b: ^Blocks, id: u64, src: string) -> ^Video_Record {
	for v, i in b.videos {
		if v.id != id {continue}
		if v.src == src {return v}
		delete(v.src, b.allocator)
		free(v, b.allocator)
		ordered_remove(&b.videos, i)
		break
	}
	v, err := new(Video_Record, b.allocator)
	if err != nil {return nil}
	copied, ok := clone(b, src)
	if !ok {
		free(v, b.allocator)
		return nil
	}
	path, why := ma.check(&b.roots, src, b.allocator)
	delete(path, b.allocator)
	if why == .Out_Of_Memory {
		delete(copied, b.allocator)
		free(v, b.allocator)
		return nil
	}
	v^ = {id = id, src = copied, refusal = why}
	if _, aerr := append(&b.videos, v); aerr != nil {
		delete(copied, b.allocator)
		free(v, b.allocator)
		return nil
	}
	return v
}

@(private)
record_of :: proc(b: ^Blocks, id: u64) -> ^Video_Record {
	for v in b.videos {
		if v.id == id {return v}
	}
	return nil
}

@(private)
player_of :: proc(b: ^Blocks, element: u64) -> (^Player, int) {
	for x, i in b.pool.players {
		if x.phase == .Live && x.element == element {return &b.players[i], i}
	}
	return nil, -1
}

// The pool has given slot i to an element. Every failure retires the slot again.
@(private)
player_start :: proc(b: ^Blocks, i: int) {
	b.starts += 1
	element := b.pool.players[i].element
	p := &b.players[i]
	p^ = {element = element}
	err := player_open(b, p)
	if err == .None {return}
	if v := record_of(b, element); v != nil {v.failure = err}
	if pl.fail(&b.pool, i) == .Dispose {player_dispose(b, i)}
}

@(private)
player_open :: proc(b: ^Blocks, p: ^Player) -> mp.Error {
	elements, ok := dh.rich_elements(b.surface.host)
	if !ok {return .Invalid_Element}
	el, found := element_of(elements, p.element)
	if !found {return .Invalid_Element}
	rich.store_init(&p.store, b.allocator)
	p.store_ready = true
	item := el
	item.pos = 0
	if rich.store_restore(&p.store, rich.PLACEHOLDER, nil, nil, []rich.Rich_Element{item}) != .None {return .Allocation}
	// lifetime: the guard and the store outlive the session, which player_join joins.
	if e := mp.session_init(&p.session, b.guarded, {}, b.allocator); e != .None {return e}
	p.initialized = true
	if e := mp.bind(&p.session, &p.store, p.element); e != .None {return e}
	if v := record_of(b, p.element); v != nil && v.position > 0 {
		p.resume, p.resume_slot = true, v.position
	}
	return .None
}

@(private)
player_dispose :: proc(b: ^Blocks, i: int) {
	p := &b.players[i]
	if p.store_ready {
		view, found := rich.playback(&p.store, p.element)
		// A player that never reached its recorded position keeps the record.
		if v := record_of(b, p.element); v != nil && found && !p.resume {v.position = view.position_slot}
	}
	if p.initialized {mp.dispose(&p.session)}
	release_texture(b, &p.texture)
}

// False while the session threads are still running. wait blocks until they end or the
// join times out.
@(private)
player_join :: proc(b: ^Blocks, i: int, wait := false) -> bool {
	p := &b.players[i]
	if p.initialized {
		if !wait && !mp.join_ready(&p.session) {return false}
		if mp.join_destroy(&p.session).kind != .OK {return false}
		p.initialized = false
	}
	if p.store_ready {rich.store_destroy(&p.store)}
	p^ = {}
	if pl.drained(&b.pool, i) {b.joins += 1}
	return true
}

@(private)
player_fail :: proc(b: ^Blocks, i: int, err: mp.Error) {
	if v := record_of(b, b.players[i].element); v != nil {v.failure = err if err != .None else .Protocol}
	if pl.fail(&b.pool, i) == .Dispose {player_dispose(b, i)}
}

@(private)
player_turn :: proc(b: ^Blocks, i: int) -> (redraw, again: bool) {
	p := &b.players[i]
	if !p.initialized {return}
	snap := mp.snapshot(&p.session)
	result: mp.Status
	if snap.phase == .Probing || snap.phase == .Decoding {
		result = mp.pump(&p.session)
		snap = mp.snapshot(&p.session)
	}
	view, found := rich.playback(&p.store, p.element)
	if !found || snap.phase == .Unavailable || view.state == .Unavailable {
		err := snap.diagnostic
		if err == .None {err = result.err}
		player_fail(b, i, err)
		return true, true
	}
	if result.display_changed {
		if err := player_present(b, p); err != .None {
			player_fail(b, i, err)
			return true, true
		}
		redraw = true
	}
	if p.resume && snap.phase == .Idle {
		p.resume = false
		if view.rate > 0 {
			ms := (p.resume_slot * 1000 + u64(view.rate) - 1) / u64(view.rate)
			_ = mp.seek_ms(&p.session, ms)
		}
		redraw = true
		snap = mp.snapshot(&p.session)
		view, _ = rich.playback(&p.store, p.element)
	}
	if u8(view.state) != p.state || view.position_slot != p.position {
		p.state, p.position = u8(view.state), view.position_slot
		redraw = true
	}
	again = snap.phase == .Probing || snap.phase == .Decoding || p.resume
	return
}

// Upload the frame the session shows now. A frame that is not RGBA is unsupported.
@(private)
player_present :: proc(b: ^Blocks, p: ^Player) -> mp.Error {
	frame, status := mp.acquire_frame(&p.session)
	if status.kind != .OK {return .None}
	defer mp.release_frame(&frame)
	if frame.kind != .RGBA {return .Unsupported}
	if b.surface == nil || b.surface.renderer == nil {return .None}
	texture, err := gimg.upload_rgba8(gpu.borrow_device(b.surface.renderer), int(frame.w), int(frame.h), frame.stride, frame.bytes)
	if err != .None {return .Allocation}
	release_texture(b, &p.texture) // a command that drew it retains it
	p.texture, p.width, p.height = texture, int(frame.w), int(frame.h)
	b.uploads += 1
	return .None
}

// Whether the controls of a live player take input, and whether they show pause.
@(private)
transport :: proc(p: ^Player) -> (enabled, pause: bool) {
	if !p.initialized || p.resume {return false, false}
	view, found := rich.playback(&p.store, p.element)
	if !found {return false, false}
	#partial switch view.state {
	case .Ready, .Paused, .Ended:
		return true, false
	case .Playing:
		return true, true
	case .Loading:
		return view.resume_state == .Playing, view.resume_state == .Playing
	}
	return false, false
}

@(private)
control_rect :: proc(r: gpu.Rect) -> ed.Control_Rect {
	return {r.x, r.y, r.width, r.height}
}

@(private)
video_press :: proc(b: ^Blocks, id: u64, slot, clip: gpu.Rect, x, y: f64) -> bool {
	v := record_of(b, id)
	if v == nil || v.refusal != .None || v.failure != .None {return false}
	hit, fraction := ed.control_hit(control_rect(slot), control_rect(clip), x, y)
	if hit == .None {return false}
	p, _ := player_of(b, id)
	if p == nil {
		pl.want(&b.pool, id)
		return true
	}
	enabled, pause := transport(p)
	if !enabled {return false}
	switch hit {
	case .None:
	case .Toggle:
		if pause {_ = mp.pause(&p.session)} else {_ = mp.play(&p.session)}
	case .Seek:
		units, valid := ed.seek_units(fraction)
		view, found := rich.playback(&p.store, p.element)
		if !valid || !found || view.duration_ms == 0 {return false}
		_ = mp.seek_ms(&p.session, ed.seek_ms(view.duration_ms, units))
	}
	return true
}
