#+build darwin
package editor_video

// Ordered-host loan seam: exclusive binding, scoped resident loans, the
// frozen snapshot the composer walks read, stage painting split from
// draw_video, and the guarded control snapshot/validation the window
// service tick offers. The plain observer path (attach/service/press/
// capture/region) is unchanged when no ordered owner is bound.

import "core:sync"
import d "decisions"
import re "../rich_editor"
import r "../rich"
import rp "../rich_paint"
import mp "../media_playback"
import vs "../video_source"
import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"

Frozen_Place :: struct {
	slot:            int,
	incarnation:     u64,
	id:              u64,
	layout:          u64,
	request:         rp.Media_Request,
	source:          string, // resident-owned while pinned
	poster:          string, // resident-owned while pinned
	has_poster:      bool,
	decoded:         bool,
	content_visible: bool,
	failed:          bool,
	stamp:           mp.Display_Stamp,
	visual:          u64,
	bridge:          ^vs.Bridge,
	thumbnail:       ^Thumbnail,
	state:           r.Playback_State,
	position:        u64,
	duration:        u64,
}

@(private)
visual_pack :: proc(s: ^Resident) -> u64 {
	v := s.visual
	h: u64 = 1469598103934665603
	mix :: proc(h: u64, x: u64) -> u64 {
		return (h ~ x) * 1099511628211
	}
	h = mix(h, u64(v.state))
	h = mix(h, u64(v.resume))
	h = mix(h, v.position)
	h = mix(h, v.duration)
	h = mix(h, u64(v.rate))
	h = mix(h, u64(v.diagnostic))
	h = mix(h, v.stamp.session_id)
	h = mix(h, v.stamp.sequence)
	h = mix(h, v.stamp.slot)
	h = mix(h, v.stamp.id.binding_gen)
	h = mix(h, v.stamp.id.request_gen)
	h = mix(h, s.incarnation)
	return h
}

@(private)
owner_thread :: proc(h: ^Host) -> bool {
	return h != nil && h.self == h && h.thread == int(sync.current_thread_id())
}

// Bind one ordered owner by stable address, lifetime, panel, thread and
// renderer. Refuses outstanding capture, region or foreign-renderer debt.
ordered_bind :: proc(h: ^Host, renderer: ^gpu.Renderer) -> re.Error {
	if h == nil || renderer == nil {
		return .Invalid
	}
	if !owner_thread(h) || h.busy || h.panel == nil || h.panel.busy != 0 {
		return .Busy
	}
	if h.ordered_bound || h.closing || h.capture.pending || h.capture.encoding {
		return .Busy
	}
	for &s in h.residents {
		if s.pinned || s.region.phase != .Vacant {
			return .Busy
		}
		if s.bridge.self != nil && s.bridge.renderer != renderer {
			return .Busy
		}
	}
	h.ordered_bound = true
	h.bound_renderer = renderer
	return .None
}

@(private)
any_pinned :: proc(h: ^Host) -> bool {
	for &s in h.residents {
		if s.pinned {return true}
	}
	return false
}

ordered_loan_open :: proc(h: ^Host) -> (u64, bool) {
	if !owner_thread(h) || !h.ordered_bound || h.busy || h.closing || h.panel.busy != 0 || h.active_loan != 0 {
		return 0, false
	}
	if h.loan_serial == max(u64) {
		return 0, false
	}
	h.ordered_freeze_status = .Ok
	h.loan_serial += 1
	h.active_loan = h.loan_serial
	return h.active_loan, true
}

ordered_loan_close :: proc(h: ^Host, serial: u64) {
	if owner_thread(h) && h.active_loan == serial {
		h.active_loan = 0
	}
}

ordered_unpin_all :: proc(h: ^Host, serial: u64) {
	if !owner_thread(h) {
		return
	}
	for &s in h.residents {
		if s.pinned && s.pin_serial == serial {
			s.pinned = false
			s.pin_serial = 0
			if s.key.state == .Draining || s.key.state == .Failed {
				h.reconcile_pending = true
			}
		}
	}
	if h.active_loan == serial {
		h.active_loan = 0
	}
}

// Ordered-owner-only teardown after composer close. Preflight zero loans,
// captures and region debts; destroy each remaining matching bridge and
// clear the binding last. Successful partial releases are preserved.
ordered_unbind :: proc(h: ^Host, renderer: ^gpu.Renderer) -> re.Error {
	if h == nil || renderer == nil {
		return .Invalid
	}
	if !owner_thread(h) || h.busy || h.panel == nil || h.panel.busy != 0 {
		return .Busy
	}
	if !h.ordered_bound {
		return .Invalid
	}
	if h.bound_renderer != renderer {
		return .Invalid
	}
	if h.active_loan != 0 || any_pinned(h) || h.capture.pending || h.capture.encoding {
		return .Busy
	}
	for &s in h.residents {
		if s.region.phase != .Vacant {
			return .Busy
		}
	}
	for &s in h.residents {
		if s.bridge.self != nil && s.bridge.renderer == renderer {
			st := vs.destroy(&s.bridge)
			if st == .Busy {
				return .Busy
			}
			if st != .Ok {
				return .Invalid
			}
		}
	}
	h.ordered_bound = false
	h.bound_renderer = nil
	return .None
}

ordered_reconcile_pending :: proc(h: ^Host) -> bool {
	return owner_thread(h) && h.reconcile_pending
}

// Freeze one bounded snapshot before the composer scan. Runs outside the
// pass under the panel guard: pins participating residents (including
// fallback visuals), sets up capacity-one bridges for decoded content and
// tests display_current once per candidate. Never acquires a frame.
ordered_freeze :: proc(h: ^Host, renderer: ^gpu.Renderer, layout_gen: u64, out: []Frozen_Place) -> (int, bool) {
	if !owner_thread(h) || !h.ordered_bound || h.active_loan == 0 || h.closing || renderer == nil || layout_gen == 0 {
		return 0, false
	}
	if h.panel == nil || h.panel.busy != 1 {
		return 0, false
	}
	view, live := re.view(h.panel)
	if !live {
		return 0, false
	}
	h.busy = true
	defer h.busy = false
	h.ordered_freeze_status = .Ok
	st := re.state(h.panel)
	count := 0
	matched := 0
	for raw, i in view.raw_media {
		for prior in view.raw_media[:i] {
			if prior.id == raw.id {return 0, false}
		}
		published := -1
		for pub, j in view.media {
			if pub.id != raw.id {continue}
			if published >= 0 {return 0, false}
			published = j
		}
		if published < 0 {continue}
		matched += 1
		el: r.Rich_Element
		found := false
		for item in st.content.elements {
			if item.id != raw.id {continue}
			if found {return 0, false}
			el, found = item, true
		}
		if !found {return 0, false}
		v, video := el.media.(r.Video)
		if !video {continue}
		req, valid, visible := request_for_slot(view, h.panel.vp, raw, view.media[published])
		if !valid {return 0, false}
		if !visible || count == len(out) || !d.supported_key(v.src, v.poster.present, v.poster.value) {continue}
		// Find the resident for this exact slot/request/layout.
		slot := -1
		for &s, si in h.residents {
			if s.key.id == raw.id && s.layout == layout_gen && s.request == req &&
			   (s.key.state == .Live || s.key.state == .Failed) && matches(s.key, el) {
				slot = si
				break
			}
		}
		if slot < 0 {continue}
		s := &h.residents[slot]
		s.pinned = true
		s.pin_serial = h.active_loan
		_, cov := content_region(req)
		place := Frozen_Place {
			slot            = slot,
			incarnation     = s.incarnation,
			id              = raw.id,
			layout          = layout_gen,
			request         = req,
			source          = s.key.src,
			poster          = s.key.poster,
			has_poster      = s.key.poster_present,
			content_visible = cov == .Visible,
			failed          = s.key.state == .Failed,
			visual          = visual_pack(s),
			thumbnail       = s.thumbnail,
			state           = s.visual.state,
			position        = s.visual.position,
			duration        = s.visual.duration,
		}
		if s.key.state == .Live && cov == .Visible && s.visual.stamp.session_id != 0 &&
		   mp.display_current(&s.session, s.visual.stamp) {
			bridge_status := setup_bridge(h, s, renderer)
			if bridge_status != .Ok || s.bridge.self == nil {
				h.ordered_freeze_status = bridge_status if bridge_status != .Ok else .Device
				return 0, false
			}
			place.decoded = true
			place.stamp = s.visual.stamp
			place.bridge = &s.bridge
		}
		out[count] = place
		count += 1
	}
	if matched != len(view.media) {
		return 0, false
	}
	return count, true
}

ordered_freeze_error :: proc(h: ^Host) -> pb.Status {
	if !owner_thread(h) {return .Owner}
	return h.ordered_freeze_status
}

// Live revalidation of a frozen place outside the pass: exact resident
// identity, layout authority, visual values, bridge and display stamp.
ordered_matches :: proc(h: ^Host, place: Frozen_Place, layout_now: u64) -> bool {
	if !owner_thread(h) || !h.ordered_bound || place.slot < 0 || place.slot >= len(h.residents) {
		return false
	}
	s := &h.residents[place.slot]
	if h.closing {
		return false
	}
	if !s.pinned || s.incarnation != place.incarnation || s.key.id != place.id || s.request != place.request || s.layout != layout_now || place.layout != layout_now {
		return false
	}
	if s.key.state != .Live && s.key.state != .Failed {
		return false
	}
	if visual_pack(s) != place.visual {
		return false
	}
	if place.decoded {
		if place.bridge == nil || place.bridge != &s.bridge || s.bridge.self == nil {
			return false
		}
		if s.visual.stamp != place.stamp || !mp.display_current(&s.session, place.stamp) {
			return false
		}
	}
	return true
}

ordered_visual :: proc(h: ^Host, id: u64) -> (state: r.Playback_State, position: u64, duration: u64, stamp: mp.Display_Stamp, ok: bool) {
	if !owner_thread(h) {
		return
	}
	for &s in h.residents {
		if s.key.id == id && s.layout != 0 && (s.key.state == .Live || s.key.state == .Failed) {
			return s.visual.state, s.visual.position, s.visual.duration, s.visual.stamp, true
		}
	}
	return
}

// --- stage painting (split from draw_video; same helpers, same order) -----

ordered_stage_matte :: proc(h: ^Host, place: Frozen_Place, renderer: ^gpu.Renderer, enc: ^gpu.Encoder, req: rp.Media_Request) -> bool {
	if !owner_thread(h) {
		return false
	}
	batch: Chrome
	add_quad(&batch, req.clip, req.slot, {0.04, 0.055, 0.08, 1})
	gpu.emit_quads(renderer, enc, req.logical, req.pixels, batch.quads[:batch.count], nil)
	return true
}

ordered_stage_poster :: proc(h: ^Host, place: Frozen_Place, renderer: ^gpu.Renderer, enc: ^gpu.Encoder, req: rp.Media_Request) -> bool {
	if !owner_thread(h) {
		return false
	}
	if place.thumbnail == nil {
		return true // missing thumbnail: successful no-op, never poster pixels
	}
	quads: [32]gpu.Quad
	req_local := req
	for first := 0; first < place.thumbnail.width * place.thumbnail.height; first += len(quads) {
		n := poster_batch(place.thumbnail, &req_local, first, &quads)
		gpu.emit_quads(renderer, enc, req.logical, req.pixels, quads[:n], nil)
	}
	return true
}

ordered_stage_controls :: proc(h: ^Host, place: Frozen_Place, renderer: ^gpu.Renderer, enc: ^gpu.Encoder, req: rp.Media_Request) -> bool {
	if !owner_thread(h) {
		return false
	}
	visual: Visual
	failed := place.failed
	if place.slot >= 0 && place.slot < len(h.residents) {
		s := &h.residents[place.slot]
		if s.pinned && s.incarnation == place.incarnation && s.key.id == place.id {
			visual = s.visual
			failed = s.key.state == .Failed
		}
	}
	if place.stamp.session_id != 0 {
		visual.stamp = place.stamp
	}
	batch: Chrome
	req_local := req
	controls(&batch, &req_local, visual, failed)
	gpu.emit_quads(renderer, enc, req.logical, req.pixels, batch.quads[:batch.count], nil)
	return true
}

// --- guarded control snapshot and Down validation (window service tick) ---

ordered_controls :: proc(h: ^Host, view: ^re.Service_View) -> re.Error {
	if !owner_thread(h) || h.closing {
		return .Invalid
	}
	if !view.current {
		view.control_count = 0
		return .None
	}
	v, live := re.view(h.panel)
	if !live {
		return .Invalid
	}
	st := re.state(h.panel)
	count := 0
	for raw, i in v.raw_media {
		if count >= len(view.controls) {break}
		for prior in v.raw_media[:i] {
			if prior.id == raw.id {return .Invalid}
		}
		published := -1
		for pub, j in v.media {
			if pub.id != raw.id {continue}
			if published >= 0 {return .Invalid}
			published = j
		}
		if published < 0 {continue}
		req, valid, visible := request_for_slot(v, h.panel.vp, raw, v.media[published])
		if !valid {return .Invalid}
		if !visible || req.clip.width <= 0 || req.clip.height <= 0 {continue}
		is_video := false
		seen_el := 0
		for item in st.content.elements {
			if item.id != raw.id {continue}
			seen_el += 1
			if seen_el > 1 {return .Invalid}
			_, is_video = item.media.(r.Video)
		}
		if !is_video {continue}
		for &s in h.residents {
			if s.key.id == raw.id && s.layout == view.layout_gen && s.request == req &&
			   (s.key.state == .Live || s.key.state == .Failed) {
				view.controls[count] = {
					id        = raw.id,
					slot      = i,
					slot_rect = req.slot,
					clip      = req.clip,
					state     = s.visual.state,
					position  = s.visual.position,
					duration  = s.visual.duration,
				}
				count += 1
				break
			}
		}
	}
	view.control_count = count
	return .None
}

ordered_validate_down :: proc(h: ^Host, view: re.Service_View, x, y: f64) -> re.Error {
	if !owner_thread(h) || h.closing {
		return .Invalid
	}
	v, live := re.view(h.panel)
	if !live {
		return .Invalid
	}
	st := re.state(h.panel)
	for raw, i in v.raw_media {
		for prior in v.raw_media[:i] {
			if prior.id == raw.id {return .Invalid}
		}
		seen_pub := 0
		for pub in v.media {
			if pub.id == raw.id {
				seen_pub += 1
				if seen_pub > 1 {return .Invalid}
			}
		}
	}
	for i := len(v.raw_media) - 1; i >= 0; i -= 1 {
		raw := v.raw_media[i]
		for pub in v.media {
			if pub.id != raw.id {continue}
			req, valid, visible := request_for_slot(v, h.panel.vp, raw, pub)
			if !valid {return .Invalid}
			c := req.clip
			if !visible || x < c.x || y < c.y || x >= c.x + c.width || y >= c.y + c.height {break}
			slot := req.slot
			hit, _ := d.control_hit(control_rect(slot), control_rect(c), x, y)
			if hit == .None {return .Invalid}
			box := gpu.Rect{slot.x, slot.y + slot.height - 20, 24, 20}
			if hit == .Seek {
				box.x += 24
				box.width = slot.width - 24
			}
			if _, ok := rp.rect_pixel_box(rp.rect_intersect(box, c), req.logical.x, req.logical.y, req.pixels.x, req.pixels.y); !ok {
				return .Invalid
			}
			is_video := false
			seen_el := 0
			for item in st.content.elements {
				if item.id != raw.id {continue}
				seen_el += 1
				if seen_el > 1 {return .Invalid}
				_, is_video = item.media.(r.Video)
			}
			if !is_video {return .Invalid}
			// The first covering slot must be exactly an offered record:
			// same resident, original ordinal and effective clip. Never
			// fall through an occluder.
			for ci in 0 ..< view.control_count {
				rec := view.controls[ci]
				if rec.id == raw.id && rec.slot == i && rec.clip == c && rec.slot_rect == slot {
					return .None
				}
			}
			return .Invalid
		}
	}
	return .Invalid
}
