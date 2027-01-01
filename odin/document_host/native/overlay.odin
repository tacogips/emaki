#+build darwin
package document_host_native

// Frame overlays drawn after the rich_paint panels on the same encoder:
// the clipped lasso polyline (gpu.emit_quads), the streaming dot on the
// last line of a streaming entry, and Hop labels. Text overlays use a
// Surface-owned text.Sprite cache keyed by label bytes and actual scale,
// capped at 4097 entries and 16 MiB; entries referenced by an outstanding
// draw stay pinned until abandonment or terminal settlement. Entries are
// heap pointers, so cache growth/eviction never relocates a sprite that a
// pending draw already references.

import controls "../../controls"
import measure "../../controls/measure"
import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"

import host ".."
import "../../lasso"
import rl "../../rich_layout"
import gpu "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import ui "../../../vendor/gekko/ui"

OVERLAY_MAX_SPRITES :: 4097
OVERLAY_MAX_BYTES :: 16 * 1024 * 1024
OVERLAY_MAX_QUADS :: 65536
FONT_SIZE_F64 :: 14.0

Sprite_Entry :: struct {
	label:  string, // owned label bytes (scale is in sprite.scale)
	sprite: text.Sprite,
	text:   controls.Text,
	color: rl.Color,
	pinned: bool,
	cost:   int,
}

Overlay_Cache :: struct {
	entries: [dynamic]^Sprite_Entry,
	caps:    measure.Caps,
	bytes:   int,
}

overlay_destroy :: proc(c: ^Overlay_Cache) {
	if c == nil {
		return
	}
	for e in c.entries {
		overlay_entry_destroy(e, c.entries.allocator)
	}
	delete(c.entries)
	c^ = {}
}

overlay_entry_destroy :: proc(e: ^Sprite_Entry, a: runtime.Allocator) {
	text.sprite_destroy(&e.sprite)
	if e.label != "" {
		delete(e.label, a)
	}
	free(e, a)
}

// Evict unpinned entries oldest-first until `cost` more bytes fit.
overlay_evict :: proc(c: ^Overlay_Cache, cost: int) -> bool {
	if cost > OVERLAY_MAX_BYTES {
		return false
	}
	for len(c.entries) >= OVERLAY_MAX_SPRITES || cost > OVERLAY_MAX_BYTES - c.bytes {
		victim := -1
		for e, i in c.entries {
			if !e.pinned {
				victim = i
				break
			}
		}
		if victim < 0 {
			return false
		}
		e := c.entries[victim]
		c.bytes -= e.cost
		overlay_entry_destroy(e, c.entries.allocator)
		ordered_remove(&c.entries, victim)
	}
	return true
}

// overlay_sprite returns the cached sprite for `label` at the Surface
// scale, pinning it for the outstanding draw. Nil means the working set
// cannot fit within the cache limits.
overlay_sprite :: proc(s: ^Surface, label: string, color: rl.Color) -> ^Sprite_Entry {
	if s.text_painter == nil || label == "" {
		return nil
	}
	scale := f64(s.scale)
	if !(scale > 0) || math.is_nan(scale) || math.is_inf(scale) {
		return nil
	}
	c := &s.overlay
	for e in c.entries {
		if e.sprite.scale == ([2]f64{scale, scale}) && e.label == label && e.color == color {
			e.pinned = true
			return e
		}
	}
	if c.entries.allocator.procedure == nil {
		c.entries.allocator = context.allocator
	}
	a := c.entries.allocator
	e, err := new(Sprite_Entry, a)
	if err != nil {
		return nil
	}
	retained := false
	defer if !retained {
		overlay_entry_destroy(e, a)
	}
	e.label, err = strings.clone(label, a)
	if err != nil {
		return nil
	}
	e.color = color
	line: text.Line
	if text.line_init(&line, label, "", FONT_SIZE_F64, a) != .None {
		return nil
	}
	defer text.line_destroy(&line)
	bm: text.Bitmap
	defer text.bitmap_destroy(&bm)
	if text.rasterize(&bm, &line, color, {scale, scale}, a, OVERLAY_MAX_BYTES) != .None {
		return nil
	}
	cap, cap_err := measure.caps_get(&c.caps, "", FONT_SIZE_F64, {scale, scale}, allocator = a)
	if cap_err != .None || text.upload(&e.sprite, s.text_painter, &bm) != .None {
		return nil
	}
	e.text = measure.of_bitmap(text.line_metrics(&line), &bm, cap, color[3])
	e.cost = e.sprite.width * e.sprite.height * 4
	if !overlay_evict(c, e.cost) {
		return nil
	}
	if _, append_err := append(&c.entries, e); append_err != nil {
		return nil
	}
	e.pinned = true
	c.bytes += e.cost
	retained = true
	return e
}

// A Surface has at most one outstanding draw; release every pin once that
// draw is abandoned or terminally settled.
overlay_release_pins :: proc(s: ^Surface) {
	if s == nil {
		return
	}
	for e in s.overlay.entries {
		e.pinned = false
	}
}

// The part of a segment inside the closed pane [0,0,w,h]. False when outside.
clip_segment :: proc(
	x0, y0, x1, y1, w, h: f64,
) -> (cx0, cy0, cx1, cy1: f64, ok: bool) {
	t0, t1 := ui.area_clip_segment({x0, y0}, {x1, y1}, gpu.Rect{0, 0, w, h}) or_return
	dx, dy := x1 - x0, y1 - y0
	return x0 + t0 * dx, y0 + t0 * dy, x0 + t1 * dx, y0 + t1 * dy, true
}

// surface_overlay_prepare runs before any encoder opens: it rasterizes,
// uploads and pins every text sprite the frame needs (streaming dots,
// Hop labels) and batches the lasso quads. False means the working set
// cannot fit the sprite cache; the caller refuses with .Limit before
// encoding, so no upload or eviction ever happens mid-encoder.
surface_overlay_prepare :: proc(user: rawptr) -> bool {
	s := (^Surface)(user)
	if s == nil || !s.has_stamp || s.width < 1 || s.height < 1 {
		return false
	}
	frame, current := host.frame(s.host, s.stamp)
	if !current {
		return false
	}
	scratch := context.temp_allocator
	origin := s.overlay_frame.origin
	s.action_rect, s.action_draw = {}, {}
	pane := gpu.Rect{origin.x, origin.y, f64(s.width), f64(s.height)}
	if s.overlay_frame.has_clip {
		clip, ok := ui.area_intersect(pane, s.overlay_frame.clip)
		if !ok {s.overlay_quads, s.overlay_draws = nil, nil; return true}
		pane = clip
	}
	ink := surface_ink(s)
	// Lasso polyline: clipped segments rasterized as unit steps along the
	// dominant axis, batched into one emit_quads call.
	quads := make([dynamic]gpu.Quad, 0, 64, scratch)
	// Use the published, clipped text and media targets for previews. Keep
	// at least half the batch available for the stroke itself.
	_, _, polygon := host.overlay_segment(s.host, 1)
	if polygon || len(s.picked.text) > 0 {
		for target in frame.targets {
			if len(quads) >= OVERLAY_MAX_QUADS/2 {break}
			b := target.box
			if polygon {
				if !host.overlay_hit(s.host,b) {continue}
			} else if !lasso.selection_marks(&s.picked, target) {continue}
			w, h := f64(b.x1)-f64(b.x0), f64(b.y1)-f64(b.y0)
			if w <= 0 || h <= 0 {continue}
			append(&quads, gpu.Quad{bounds = {origin.x + f64(b.x0), origin.y + f64(b.y0), w, h},
			                         clip = pane, rgba = {0.1, 0.35, 0.95, 0.22}})
		}
	}
	for i := 0; ; i += 1 {
		a_pt, b_pt, found := host.overlay_segment(s.host, i)
		if !found { break }
		cx0, cy0, cx1, cy1, cok := clip_segment(f64(a_pt.x), f64(a_pt.y), f64(b_pt.x), f64(b_pt.y), f64(s.width), f64(s.height))
		if !cok {
			continue
		}
		steps := int(max(abs(cx1 - cx0), abs(cy1 - cy0)))
		if steps < 1 {
			steps = 1
		}
		for k in 0 ..= steps {
			if len(quads) >= OVERLAY_MAX_QUADS {
				break
			}
			t := f64(k) / f64(steps)
			append(&quads, gpu.Quad{bounds = {origin.x + cx0 + (cx1-cx0)*t, origin.y + cy0 + (cy1-cy0)*t, 1, 1}, clip = pane, rgba = {0.1, 0.2, 0.9, 0.88}})
		}
		if len(quads) >= OVERLAY_MAX_QUADS {
			break
		}
	}
	// Text overlays: streaming dots over the visible window only, then
	// Hop labels in reverse rank order so the nearest target (rank 0,
	// emitted last) paints on top.
	draws := make([dynamic]text.Draw, 0, 8, scratch)
	scroll, scroll_ok := host.scroll_top(s.host)
	if !scroll_ok {
		return false
	}
	vf, vl := visible_line_window(s, f64(scroll), f64(s.height))
	for li in vf ..< vl {
		if !host.streaming_indicator(s.host, uint(li)) {
			continue
		}
		panel_top := s.layout.tops[li] - f64(scroll)
		e := overlay_sprite(s, "●", ink.text)
		if e == nil {
			return false
		}
		sw := f64(e.sprite.width) / f64(s.scale)
		x := f64(s.width) - 4 - sw
		append(&draws, text.Draw{sprite = &e.sprite, baseline = {origin.x + x, origin.y + panel_top + FONT_SIZE_F64}, clip = pane})
	}
	if targets, tok := host.hop_targets(s.host); tok && len(targets) > 0 {
		label_buf: [64]u8
		for ti := len(targets) - 1; ti >= 0; ti -= 1 {
			label, x0, y0, _, lok := surface_hop_label(s, ti, label_buf[:])
			if !lok {
				continue
			}
			e := overlay_sprite(s, label, ink.text)
			if e == nil {
				return false
			}
			append(&draws, text.Draw{sprite = &e.sprite, baseline = {origin.x + x0, origin.y + y0 + FONT_SIZE_F64}, clip = pane})
		}
	}
	if s.action_label != "" {surface_action_prepare(s, pane)}
	s.overlay_quads = quads[:]
	s.overlay_draws = draws[:]
	return true
}

// surface_overlay_draw only emits the preflighted quads and pinned
// sprites on the open encoder; it performs no upload or eviction.
surface_overlay_draw :: proc(user: rawptr, enc: ^gpu.Encoder, target: ^gpu.Target, logical: [2]f64, pixels: [2]int) -> bool {
	s := (^Surface)(user)
	if s == nil || enc == nil || target == nil || !s.has_stamp {
		return false
	}
	if len(s.overlay_quads) > 0 {
		stats: gpu.Encode_Stats
		gpu.emit_quads(s.renderer, enc, logical, pixels, s.overlay_quads, &stats)
	}
	if len(s.overlay_draws) > 0 {
		if text.emit_draws(s.text_painter, enc, target, logical, s.overlay_draws, nil) != .None {
			return false
		}
	}
	if s.action_rect.width > 0 {
		r := s.action_rect
		gpu.emit_quads(s.renderer, enc, logical, pixels, []gpu.Quad{{bounds = r, clip = r, rgba = surface_ink(s).action_fill}}, nil)
		if text.emit_draws(s.text_painter, enc, target, logical, []text.Draw{s.action_draw}, nil) != .None {return false}
	}
	return true
}

// surface_hop_label places the label of the hop target at `index`: the text, written into
// `buf`, and its position in surface points (x, and the top and bottom of its line).
surface_hop_label :: proc(s: ^Surface, index: int, buf: []u8) -> (label: string, x, y0, y1: f64, ok: bool) {
	if s == nil || s.host == nil {
		return
	}
	targets, tok := host.hop_targets(s.host)
	if !tok || index < 0 || index >= len(targets) || targets[index].depth <= 0 {
		return
	}
	text_of_label := hop_label_text(targets[index], buf)
	if text_of_label == "" {
		return
	}
	units := byte_to_units16(s.host, targets[index].byte)
	x0, top, _, bottom, _, bok := surface_bounds16(s, {location = units, length = 0})
	if !bok {
		return
	}
	return text_of_label, x0, top, bottom, true
}

// hop_label_text renders a target's visible suffix runes into caller
// storage; the sprite cache copies the label before the buffer is reused.
hop_label_text :: proc(tgt: host.Hop_Target, buf: []u8) -> string {
	n := 0
	for j in 0 ..< tgt.depth {
		r := tgt.label[j]
		if r == 0 {
			break
		}
		enc, w := utf8.encode_rune(r)
		n += copy(buf[n:], enc[:w])
	}
	return string(buf[:n])
}
