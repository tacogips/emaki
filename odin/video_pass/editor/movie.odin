#+build darwin
package video_pass_editor

import "base:runtime"
import gpu "../../../vendor/gekko/gpu"
import pb "../../../vendor/gekko/pixel_buffer"
import vp "../"
import mp "../../media_playback"
import av "../../media_playback/avfoundation"
import re "../../rich_editor"
import rp "../../rich_paint"
import "../../rich"
import vs "../../video_source"

// One visible movie, at a stable address on the editor thread. The projection
// owns its media strings. Neither playback nor retirement writes editor history.
Movie :: struct {
	self: ^Movie,
	panel: ^re.Panel,
	renderer: ^gpu.Renderer,
	store: rich.Rich_Store,
	session: mp.Session,
	bridge: vs.Bridge,
	place: vp.Placement,
	started, attached, closing: bool,
}

@(private)
movie_request :: proc(panel: ^re.Panel, id: u64) -> (req: rp.Media_Request, ok: bool) {
	view, live := re.view(panel)
	if !live {return}
	v := panel.vp
	m := v.metrics
	if m.width <= 0 || m.height <= 0 {return}
	origin := [2]f64{v.bounds.x, v.bounds.y}
	mask := rp.rect_intersect(rp.rect_intersect(v.bounds, v.clip), {0,0,m.width,m.height})
	mask = rp.rect_intersect(rp.irect_to_rect(view.inputs.viewport, origin), mask)
	req = {id=id, logical={m.width,m.height}, pixels={m.pixel_w,m.pixel_h},
	       scale={f64(m.pixel_w)/m.width, f64(m.pixel_h)/m.height}}
	for raw in view.raw_media {
		if raw.id != id {continue}
		req.slot = rp.irect_to_rect(raw.rect, origin)
		for pub in view.media {
			if pub.id != id {continue}
			req.clip = rp.rect_intersect(rp.rect_intersect(req.slot, rp.irect_to_rect(pub.rect, origin)), mask)
			req.clip_px, ok = rp.rect_pixel_box(req.clip, m.width, m.height, m.pixel_w, m.pixel_h)
			return
		}
	}
	return
}

// Always drain movie_close after an open attempt, including failed setup.
movie_open :: proc(m: ^Movie, panel: ^re.Panel, id: u64, renderer: ^gpu.Renderer,
                   mode: av.Output_Mode, allocator: runtime.Allocator) -> pb.Status {
	if !vp.on_main_thread() {return .Owner}
	if m == nil || panel == nil || renderer == nil {return .Input}
	if m.self != nil || panel.busy != 0 {return .Busy}
	req, visible := movie_request(panel, id)
	if !visible {return .Input}
	state := re.state(panel)
	for item in state.content.elements {
		if item.id != id {continue}
		if _, video := item.media.(rich.Video); !video {return .Input}
		m.self, m.panel = m, panel
		rich.store_init(&m.store, allocator)
		projected := item
		projected.pos = 0
		if rich.store_restore(&m.store, rich.PLACEHOLDER, nil, nil, []rich.Rich_Element{projected}) != .None {
			return .Input
		}
		video := rich.elements(&m.store)[0].media.(rich.Video)
		if mp.session_init(&m.session, av.source_with_mode(mode), {}, allocator) != .None {return .Input}
		m.started = true
		if mp.bind(&m.session, &m.store, id) != .None {return .Input}
		st := vs.init(&m.bridge, &m.session, renderer, 1, allocator)
		if st != .Ok {return st}
		m.attached = true
		m.renderer = renderer
		// An empty source is an unsupported video: it stays an unselected
		// placeholder (matte/controls, no import) instead of failing the
		// frame. A present empty poster is a distinct key with no image:
		// has_poster tracks presence, poster carries its (empty) bytes.
		m.place = {video=true, selected=len(video.src) != 0, request=req, source=video.src, bridge=&m.bridge,
		           has_poster=video.poster.present, poster=video.poster.value,
		           layout=state.generation, damage=state.generation, incarnation=mp.session_id(&m.session)}
		return .Ok
	}
	return .Input
}

// Freeze the current display for the next batch. Use as Hooks.snapshot:
// the walker invokes it once before the media scan, strictly outside
// with_pass. This is the only place a consumer lease is taken to learn
// readiness; the stamp is copied by value and balanced by release here.
movie_snapshot :: proc(user: rawptr) {
	m := (^Movie)(user)
	if !vp.on_main_thread() || m == nil || m.self != m || !m.attached || m.closing {return}
	s := re.state(m.panel)
	if s.current {m.place.damage = s.generation}
	if m.place.decoded && mp.display_current(&m.session, m.place.stamp) {return}
	m.place.decoded, m.place.stamp = false, {}
	frame, read := mp.acquire_frame(&m.session)
	if read.kind == .OK {
		m.place.decoded, m.place.stamp = true, frame.stamp
		mp.release_frame(&frame)
	}
}

// Use as Hooks.resolve. Strictly read-only against the frozen snapshot:
// scan, in-pass emission and publication checks may all ask about the
// same display, and none may acquire/release a frame or mutate m.place
// while with_pass is open. The application supplies matte and controls
// via Hooks.paint. A damage-only advance reuses the confirmed geometry:
// freshness is checked against damage, and the returned copy is stamped
// with the batch (layout, damage) once the request geometry reconfirms.
movie_resolve :: proc(user: rawptr, req: rp.Media_Request, ordinal: int, layout, damage: u64) -> (vp.Placement, bool) {
	m := (^Movie)(user)
	if !vp.on_main_thread() || m == nil || m.self != m || !m.attached || m.closing {return {}, false}
	s := re.state(m.panel)
	if !s.current || s.generation != damage || layout == 0 || layout > damage {return {}, false}
	// The batch layout must be exactly the geometry generation confirmed
	// at movie_open (or the last reconfirmed placement): a stale layout
	// from before an undo/redo or relayout never matches, even when it is
	// still <= damage. Only damage advances on reuse.
	if layout != m.place.layout {return {}, false}
	if req.id != m.place.request.id {return {}, true}
	if req != m.place.request {return {}, false}
	out := m.place
	out.damage = damage
	return out, true
}

// Retry Busy after retiring GPU work and pumping the event loop.
movie_close :: proc(m: ^Movie) -> pb.Status {
	if !vp.on_main_thread() {return .Owner}
	if m == nil {return .Input}
	if m.self == nil {return .Ok}
	if m.self != m {return .Owner}
	if m.panel.busy != 0 {return .Busy}
	m.closing = true
	if m.attached {
		st := vs.destroy(&m.bridge)
		if st != .Ok {return st}
		m.attached = false
	}
	if m.started {
		mp.dispose(&m.session)
		if mp.join_destroy(&m.session).kind != .OK {return .Busy}
	}
	rich.store_destroy(&m.store)
	m^ = {}
	return .Ok
}
