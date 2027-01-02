#+build darwin
package document_host_native

// Surface owns one Host presentation: the rich_layout plan, the rich_paint
// painter and the single outstanding draw settlement. The Host stays the
// single document owner; the Surface borrows it, a caller renderer and a
// caller text painter between attach and detach. Keep the Surface at a
// stable address and do not copy a live value.

import "core:math"
import dh ".."
import "../../lasso"
import rich "../../rich"
import gpu "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import window "../../../vendor/gekko/window"
import rl "../../rich_layout"
import rp "../../rich_paint"
import mv "../../markup_view"

Surface :: struct {
	ink: Ink,
	has_ink: bool,
	overlay_frame: Panel_Frame,
	action_label: string, // lifetime: application owns label through safe close
	action_rect: gpu.Rect,
	action_stamp: dh.Stamp,
	action_draw: text.Draw, // lifetime: the overlay cache pins the sprite until frame retirement
	preview: rp.Media_Provider,
	lasso_sink: Lasso_Sink,
	// Legacy viewers retain picks through their copy sink. An action can retain them independently.
	lasso_copy: dh.Copy_Sink,
	retain_pick: bool,
	picked: lasso.Selection,
	display_window: ^window.Window, // optional redraw after a native keyboard action
	host:           ^dh.Host,
	providers:      Providers,
	blocks:         Block_Hooks, // borrowed until detach; see surface_set_blocks
	// Immutable styling policy for a logical line, evaluated on cold layout only.
	line_foreground: proc(display: string) -> rl.Color,
	// Borrowed presentation of a bound Djot projection. See surface_set_markup.
	markup:         ^mv.View,
	markup_epoch:   u64,
	layout:         Layout,
	painter:        rp.Painter,
	draw:           Draw,
	renderer:       ^gpu.Renderer,
	text_painter:   ^text.Painter,
	media_ctx:      media_context,
	width, height:  i32,
	scale:          f32,
	has_metrics:    bool,
	host_lifetime:  u64,
	prepared_epoch: u64,
	prepared:       bool,
	ready:          bool,
	attached:       bool,
	drag_anchor:    int,
	has_anchor:     bool,
	media_press:    bool,
	press_x, press_y: f64,
	fit:            bool, // fit media to panel width in published prepares
	stamp:          dh.Stamp,
	has_stamp:      bool,
	pub_raw:        []rl.Media, // visible fitted slots, panel coords (owned)
	pub_clip:       []rl.Media,
	shaped_lines:   u64,
	panels_encoded: u64,
	provider_calls: u64,
	provider_fallbacks: u64,
	lines_compared: u64,
	lines_reused:   u64,
	rows_measured:  u64,
	warm_reuses:    u64,
	fast_reuses:    u64, // scroll/selection/scale-only republishes reusing shapes
	// Warm-frame key: an unchanged prepare returns the live stamp with no
	// shaping, measure, publish or provider work.
	warm_valid:     bool,
	warm_epoch:     u64,
	warm_version:   u64,
	warm_generation: u64,
	warm_anchor:    uint,
	warm_head:      uint,
	warm_scroll:    f32,
	warm_width:     i32,
	warm_height:    i32,
	warm_scale:     f32,
	warm_fit:       bool,
	// elements sorted once per (source epoch, DV version); the warm path
	// reuses this instead of copying and sorting every element per frame.
	els_cache:      []rich.Rich_Element,
	els_epoch:     u64,
	els_version:   u64,
	els_valid:     bool,
	overlay:        Overlay_Cache,
	overlay_quads:  []gpu.Quad, // per-encode scratch built by overlay preflight
	overlay_draws:  []text.Draw, // pinned sprites for the pending encode
}

// Surface_Stats are deterministic Surface work counters. Glyph counters are
// read live from rich_paint stats when attached.
Surface_Stats :: struct {
	shaped_lines, panels_encoded, provider_calls, provider_fallbacks: u64,
	glyph_hits, glyph_misses, glyph_uploads: u64,
	lines_compared, lines_reused, warm_reuses, fast_reuses: u64,
}

surface_stats :: proc(s: ^Surface) -> (Surface_Stats, bool) {
	if s == nil || !s.ready {
		return {}, false
	}
	out := Surface_Stats{s.shaped_lines, s.panels_encoded, s.provider_calls, s.provider_fallbacks, 0, 0, 0, s.lines_compared, s.lines_reused, s.warm_reuses, s.fast_reuses}
	if s.attached {
		rp_stats := rp.painter_stats(&s.painter)
		out.glyph_hits = rp_stats.glyph_hits
		out.glyph_misses = rp_stats.glyph_misses
		out.glyph_uploads = rp_stats.uploads
	}
	return out, true
}

surface_init :: proc(s: ^Surface, h: ^dh.Host, providers := Providers{}) -> Error {
	if s == nil || h == nil {
		return .Bad_Input
	}
	if s.ready {
		return .Layout
	}
	lifetime := dh.lifetime(h)
	if lifetime == 0 {
		return .Host
	}
	if e := layout_init(&s.layout); e != .None {
		return e
	}
	s.host = h
	s.providers = providers
	s.host_lifetime = lifetime
	s.media_ctx.surface = s
	s.ready = true
	return .None
}

// surface_attach borrows a ready renderer and the text painter created for
// that same renderer. It configures rich_paint for one frame and allows the
// visible text panels plus one media panel.
surface_attach :: proc(s: ^Surface, renderer: ^gpu.Renderer, tp: ^text.Painter) -> Error {
	if s == nil || !s.ready {
		return .Layout
	}
	if s.attached {
		return .Bad_Input
	}
	if renderer == nil || tp == nil {
		return .Bad_Input
	}
	if dh.lifetime(s.host) != s.host_lifetime {
		return .Host
	}
	limits := rp.DEFAULT_LIMITS
	limits.max_panels = 4097
	limits.max_frames = 1
	if err := rp.painter_init(&s.painter, renderer, tp, context.allocator, limits); err != .None {
		return .Paint
	}
	s.renderer = renderer
	s.text_painter = tp
	s.media_ctx.renderer = renderer
	s.attached = true
	return .None
}

surface_resize :: proc(s: ^Surface, width, height: i32, scale: f32) -> Error {
	if s == nil || !s.ready {
		return .Layout
	}
	if width < 0 || height < 0 || math.is_nan(scale) || math.is_inf(scale) || scale <= 0 {
		return .Bad_Input
	}
	if width != s.width || height != s.height || scale != s.scale {_ = surface_pan(s, .Cancel, 0, 0)}
	// A backing-scale or width change alone retires the Host publication
	// and advances its geometry epoch (design.md): configure updates the
	// metrics, bumps row_revision and invalidates the DV pair, so
	// host.frame(old_stamp) is false immediately. Height-only changes are
	// retired by set_viewport below. The retained per-line plans (keyed by
	// logical inputs and logical width) stay reusable on the next cold
	// prepare; a scale-only change needs no reshaping.
	// A collapsed viewport cannot be configured, but must still revoke
	// the last row ticket so external consumers cannot hit stale geometry.
	if s.has_metrics && s.width > 0 && s.height > 0 && (width == 0 || height == 0) {
		if dh.invalidate_rows(s.host) != .None {return .Host}
	}
	geometry_changed := s.has_metrics && (s.width != width || s.scale != scale)
	s.width, s.height, s.scale, s.has_metrics = width, height, scale, true
	s.prepared = false
	s.has_stamp = false
	if geometry_changed && width >= 1 && height >= 1 {
		if e := dh.configure(s.host, {width = f32(width), height = f32(height), scale = scale, fit = s.fit}); e != .None {
			return .Host
		}
	}
	if height >= 1 {
		if e := dh.set_viewport(s.host, f32(height)); e != .None {
			return .Host
		}
	}
	return .None
}

// surface_set_fit selects fit-to-width (never upscale) for media in
// published prepares. It takes effect on the next published prepare.
surface_set_fit :: proc(s: ^Surface, fit: bool) {
	if s != nil {
		s.fit = fit
		s.has_stamp = false
	}
}

// surface_prepare shapes the current Host text at the resized metrics. The
// returned view borrows the Surface plan until the next prepare or destroy.
surface_prepare :: proc(s: ^Surface) -> (rl.View, Error) {
	if s == nil || !s.ready || !s.has_metrics {
		return {}, .Layout
	}
	if dh.lifetime(s.host) != s.host_lifetime {
		return {}, .Host
	}
	view, err := layout_host(&s.layout, s.host, s.width, s.height, scale = s.scale)
	if err != .None {
		s.prepared = false
		return {}, err
	}
	snap, ok := dh.snapshot(s.host)
	if !ok {
		s.prepared = false
		return {}, .Host
	}
	s.prepared_epoch = snap.source_epoch
	s.prepared = true
	return view, .None
}

// surface_encode encodes the prepared view with typed block dispatch.
// candidate is the window frame sequence (0 for offscreen targets). Any
// rich_paint failure aborts the reserved frame inside encode and leaves the
// Surface idle for a retry; a provider Failed poisons the same way.
surface_encode :: proc(s: ^Surface, dst: Target, clear: gpu.Clear_Color, candidate: u32 = 0) -> (u64, Error) {
	if s == nil || !s.ready || !s.attached || !s.prepared || !s.layout.valid {
		return 0, .Layout
	}
	if dst.renderer != s.renderer {
		return 0, .Bad_Input
	}
	surface_begin_blocks(s)
	s.media_ctx.renderer = dst.renderer
	seq, err := encode_draw_media(&s.draw, &s.painter, dst, rl.view(&s.layout.plan), clear, candidate, media_provider(&s.media_ctx))
	if err != .None {
		if err == .Busy {
			return 0, .Busy
		}
		return 0, .Encode
	}
	return seq, .None
}

// surface_encode_view encodes a caller-assembled view (for example a text
// view carrying Host media slots) instead of the prepared plan.
surface_encode_view :: proc(s: ^Surface, dst: Target, view: rl.View, clear: gpu.Clear_Color, candidate: u32 = 0) -> (u64, Error) {
	if s == nil || !s.ready || !s.attached || !s.prepared {
		return 0, .Layout
	}
	if dst.renderer != s.renderer {
		return 0, .Bad_Input
	}
	surface_begin_blocks(s)
	s.media_ctx.renderer = dst.renderer
	seq, err := encode_draw_media(&s.draw, &s.painter, dst, view, clear, candidate, media_provider(&s.media_ctx))
	if err != .None {
		if err == .Busy {
			return 0, .Busy
		}
		return 0, .Encode
	}
	return seq, .None
}

surface_abandoned :: proc(s: ^Surface, seq: u64) -> rp.Error {
	if s == nil {
		return .Bad_Input
	}
	err := abandoned(&s.draw, seq)
	if err == .None {
		overlay_release_pins(s)
	}
	return err
}

surface_submitted :: proc(s: ^Surface, seq: u64) -> rp.Error {
	if s == nil {
		return .Bad_Input
	}
	return submitted(&s.draw, seq)
}

surface_settle :: proc(s: ^Surface, seq: u64, status: Terminal) -> rp.Error {
	if s == nil {
		return .Bad_Input
	}
	err := settle(&s.draw, seq, status)
	if err == .None {
		overlay_release_pins(s)
	}
	return err
}

// surface_poll_window reconciles the outstanding draw against a Gekko
// window GPU snapshot sampled outside the draw callback.
surface_poll_window :: proc(s: ^Surface, snap: window.Gpu_Snapshot) -> rp.Error {
	if s == nil {
		return .Bad_Input
	}
	seq := s.draw.sequence
	err := poll_window(&s.draw, seq, snap)
	if seq != 0 && s.draw.sequence == 0 {
		overlay_release_pins(s)
	}
	return err
}

// surface_detach releases the painter borrow. An outstanding draw blocks
// detach (Busy) so GPU pins are never dropped underneath a live frame.
surface_detach :: proc(s: ^Surface) -> Error {
	if s == nil || !s.ready {
		return .Layout
	}
	if s.draw.sequence != 0 {
		return .Busy
	}
	surface_detach_blocks(s)
	if s.attached {
		if err := rp.painter_destroy(&s.painter); err != .None {
			return .Paint
		}
		s.attached = false
		s.renderer = nil
		s.text_painter = nil
		s.media_ctx.renderer = nil
	}
	s.prepared = false
	s.has_stamp = false
	s.warm_valid = false
	els_free(s)
	overlay_destroy(&s.overlay)
	pub_free(s)
	return .None
}

@(private)
pub_free :: proc(s: ^Surface) {
	if s.pub_raw != nil {
		delete(s.pub_raw, context.allocator)
		s.pub_raw = nil
	}
	if s.pub_clip != nil {
		delete(s.pub_clip, context.allocator)
		s.pub_clip = nil
	}
}

surface_destroy :: proc(s: ^Surface) -> Error {
	if s == nil || !s.ready {
		return .None
	}
	if e := surface_detach(s); e != .None {
		return e
	}
	lasso.selection_destroy(&s.picked)
	layout_destroy(&s.layout)
	s^ = {}
	return .None
}

// surface_index_at_point maps a window point through the prepared plan.
surface_index_at_point :: proc(s: ^Surface, x, y: f64) -> (int, bool) {
	if s == nil || !s.ready || !s.prepared {
		return 0, false
	}
	return index_at_point(&s.layout, s.host, x, y)
}

// surface_selection_anchor returns the assigned selection anchor of the Host
// in UTF-16 units. The drag flag is not consulted: Up clears it.
surface_selection_anchor :: proc(s: ^Surface) -> (u64, bool) {
	snap, ok := dh.snapshot(s.host)
	if !ok {
		return 0, false
	}
	return byte_to_units16(s.host, snap.selection.anchor), true
}

// surface_pointer routes window-space pointer phases through the prepared
// plan into the Host selection. Down focuses and anchors, Drag extends,
// Up applies once more and releases the anchor.
surface_pointer :: proc(s: ^Surface, phase: dh.Pointer_Phase, x, y: f64, shift := false) -> dh.Result {
	if s == nil || !s.ready {
		return {err = .Uninitialized}
	}
	switch phase {
	case .Down, .Drag, .Up:
	case:
		return {err = .Invalid_Data}
	}
	// Selecting the range invalidates the published frame. A matching
	// release must not re-hit blank text below the selected image.
	if s.media_press {
		s.media_press = false
		if phase == .Up && s.has_anchor && x == s.press_x && y == s.press_y {
			s.has_anchor = false
			return {consumed=true}
		}
	}
	if phase == .Down {_ = surface_pan(s, .Cancel, 0, 0)}
	if phase == .Down && !shift && s.blocks.press != nil && s.blocks.press(s.blocks.user, s, x, y) {
		s.has_anchor = false
		return {consumed = true, redraw = true}
	}
	// Media slots are tested before text: a down on a slot selects its
	// whole marker range.
	if phase == .Down {
		if slot, hit := surface_media_at_point(s, x, y); hit {
			dh.dispatch(s.host, dh.Focus(true))
			from_u := byte_to_units16(s.host, slot.marker_from)
			to_u := byte_to_units16(s.host, slot.marker_to)
			r: dh.Result
			if anchor_u, extend := surface_selection_anchor(s); shift && extend {
				s.drag_anchor = int(anchor_u)
				s.has_anchor = true
				far_u := to_u if anchor_u <= from_u else from_u
				lo, hi := min(anchor_u, far_u), max(anchor_u, far_u)
				r = dh.set_selection16(s.host, {location = lo, length = hi - lo}, anchor_u > far_u)
			} else {
				s.drag_anchor = int(from_u)
				s.has_anchor = true
				r = dh.set_selection16(s.host, {location = from_u, length = to_u - from_u}, false)
			}
			s.media_press,s.press_x,s.press_y = r.err == .None,x,y
			r.consumed = true
			return r
		}
	}
	idx, ok := surface_index_at_point(s, x, y)
	if !ok {
		if phase == .Up {
			s.has_anchor = false
		}
		return {err = .Needs_Layout, needs_layout = true, consumed = true}
	}
	switch phase {
	case .Down:
		dh.dispatch(s.host, dh.Focus(true))
		if anchor_u, extend := surface_selection_anchor(s); shift && extend {
			// The engine selection anchor is authoritative, so a Shift press
			// extends after a release, keyboard selection, wrap or scroll.
			s.drag_anchor = int(anchor_u)
			lo, hi := min(s.drag_anchor, idx), max(s.drag_anchor, idx)
			s.has_anchor = true
			r := dh.set_selection16(s.host, {location = u64(lo), length = u64(hi - lo)}, idx < s.drag_anchor)
			r.consumed = true
			return r
		}
		s.drag_anchor = idx
		s.has_anchor = true
		r := dh.set_selection16(s.host, {location = u64(s.drag_anchor), length = 0}, false)
		r.consumed = true
		return r
	case .Drag:
		if !s.has_anchor {
			return {}
		}
		lo, hi := min(s.drag_anchor, idx), max(s.drag_anchor, idx)
		r := dh.set_selection16(s.host, {location = u64(lo), length = u64(hi - lo)}, idx < s.drag_anchor)
		r.consumed = true
		return r
	case .Up:
		if !s.has_anchor {
			return {}
		}
		s.has_anchor = false
		lo, hi := min(s.drag_anchor, idx), max(s.drag_anchor, idx)
		r := dh.set_selection16(s.host, {location = u64(lo), length = u64(hi - lo)}, idx < s.drag_anchor)
		r.consumed = true
		return r
	}
	return {}
}

surface_key :: proc(s: ^Surface, key: dh.Key_Input) -> dh.Result {
	if s == nil || !s.ready {
		return {err = .Uninitialized}
	}
	if len(s.picked.text) > 0 && key.cmd && (key.rune == 'c' || key.rune == 'C') {
		snap, ok := dh.snapshot(s.host)
		if !ok || !snap.focused {return {}}
		if !lasso.selection_copy(&s.picked, s.lasso_copy.user, s.lasso_copy.write) {
			return {consumed = true, err = .Copy_Failed}
		}
		return {consumed = true, copied = true, copied_bytes = len(s.picked.text)}
	}
	result := dh.dispatch(s.host, key)
	if len(s.picked.text) > 0 && (key.special == .Escape || result.selection_changed ||
	   (key.cmd && (key.rune == 'a' || key.rune == 'A'))) {
		lasso.selection_destroy(&s.picked)
		result.redraw = true
	}
	if s.lasso_sink.receive != nil {deliver_lasso(s, result.event)}
	if s.display_window != nil && (result.redraw || result.selection_changed) {window.request_display(s.display_window)}
	return result
}

surface_scroll :: proc(s: ^Surface, delta: f32) -> dh.Error {
	if s == nil || !s.ready {
		return .Uninitialized
	}
	return dh.scroll_by(s.host, delta)
}
