#+build darwin
package editor_video

import d "decisions"
import r "../rich"
import rl "../rich_layout"
import rp "../rich_paint"
import re "../rich_editor"
import mp "../media_playback"
import gpu "../../vendor/gekko/gpu"

@(private)
request_for_slot :: proc(view: rl.View, vp: re.Viewport, raw, published: rl.Media) -> (req: rp.Media_Request, valid, visible: bool) {
	m := vp.metrics
	if m.width <= 0 || m.height <= 0 || raw.id != published.id {return}
	origin := [2]f64{vp.bounds.x, vp.bounds.y}
	mask := rp.rect_intersect(rp.rect_intersect(vp.bounds, vp.clip), {0,0,m.width,m.height})
	mask = rp.rect_intersect(rp.irect_to_rect(view.inputs.viewport, origin), mask)
	req = {id = raw.id, logical = {m.width,m.height}, pixels = {m.pixel_w,m.pixel_h},
	       scale = {f64(m.pixel_w)/m.width, f64(m.pixel_h)/m.height}}
	req.slot, req.clip, req.clip_px, valid, visible = rp.media_placement(
		raw.rect, published.rect, origin, mask, req.logical, req.pixels)
	return
}

@(private)
transport_enabled :: proc(v: Visual) -> (enabled, pause: bool) {
	#partial switch v.state {
	case .Ready, .Paused, .Ended: return true, false
	case .Playing: return true, true
	case .Loading: return v.resume == .Playing, v.resume == .Playing
	}
	return false, false
}

@(private)
apply_control :: proc(s: ^Resident, hit: d.Control_Hit, fraction: f64) -> bool {
	enabled, pause := transport_enabled(s.visual)
	if !enabled || s.key.state != .Live {return false}
	result: mp.Status
	switch hit {
	case .None: return false
	case .Toggle:
		if pause {result = mp.pause(&s.session)}
		else {result = mp.play(&s.session)}
	case .Seek:
		units, valid := d.seek_units(fraction)
		if !valid || s.visual.duration == 0 {return false}
		result = mp.seek_ms(&s.session, d.seek_ms(s.visual.duration, units))
	}
	return refresh(s, result)
}

@(private)
control_rect :: proc(rect: gpu.Rect) -> d.Control_Rect {
	return {rect.x, rect.y, rect.width, rect.height}
}

// Walk all siblings, including unsupported and excess videos. Only the
// topmost covering slot can consume this press. Disabled controls still
// shield the underlying text from unintended selection.
@(private)
press :: proc(user: rawptr, view: rl.View, items: []r.Rich_Element, vp: re.Viewport, generation: u64, x,y: f64) -> (handled, changed: bool) {
	h := (^Host)(user)
	if !available(h) || h.closing || h.invalid {return}
	h.busy = true
	defer h.busy = false
	for i := len(view.raw_media)-1; i >= 0; i -= 1 {
		raw := view.raw_media[i]
		for pub in view.media {
			if pub.id != raw.id {continue}
			req, valid, visible := request_for_slot(view, vp, raw, pub)
			if !valid {return}
			c := req.clip
			if !visible || x < c.x || y < c.y || x >= c.x+c.width || y >= c.y+c.height {break}
			slot := req.slot
			hit, fraction := d.control_hit(control_rect(slot), control_rect(c), x, y)
			if hit == .None {return}
			box := gpu.Rect{slot.x, slot.y+slot.height-20, 24, 20}
			if hit == .Seek {box.x += 24; box.width = slot.width-24}
			if _, ok := rp.rect_pixel_box(rp.rect_intersect(box,c), req.logical.x, req.logical.y, req.pixels.x, req.pixels.y); !ok {return}
			for el in items {
				if el.id != raw.id {continue}
				if _, video := el.media.(r.Video); !video {return}
				for &s in h.residents {
					if s.layout == generation && s.request == req && matches(s.key,el) {
						return true, apply_control(&s, hit, fraction)
					}
				}
				return true, false
			}
			return
		}
	}
	return
}
