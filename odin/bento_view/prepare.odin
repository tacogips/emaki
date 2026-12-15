#+build darwin
package bento_view

// painter_prepare: stage one frame. Everything the pass needs (instance records, text
// sprites, ordered spans) is built before any encoder is opened and published only when the
// whole build succeeds. The view is read through its snapshot, which borrows view storage
// only during this call: no view pointer, temporary string or borrowed slice survives into
// encoding. Work is proportional to the visible cards: cards outside the viewport are
// culled before any instance is written and before any text is shaped.

import bi "interaction"

MAX_TARGET_AXIS :: 16384

// Target is the attachment the frame is staged for: the logical size in points and the
// exact pixel extent (window.Metrics width/height and pixel_w/pixel_h).
Target :: struct {
	logical: [2]f64,
	pixels:  [2]int,
}

// Standalone is one control drawn in arbitrary bounds with no view and no grid: the same
// drawing path as view slots, with the geometry derived from `rect`.
Standalone :: struct {
	kind:      bi.Slot_Kind,
	rect:      bi.Rect, // logical points, window space
	clip:      bi.Rect, // zero means the whole window
	disabled:  bool,
	selected:  bool,
	collapsed: bool,
	compact:   bool,
	hovered:   bool,
	pressed:   bool,
	focused:   bool,
	icon:      bi.Icon,
	label:     string, // borrowed only during painter_prepare
	title:     string,
	detail:    string,
	tone:      bi.Tone,
	has_color: bool,
	color:     bi.Hsla,
	phase:     f32,
}

// Scene_Input is everything one frame shows. The slices and pointers are borrowed only
// during painter_prepare. `content_rev` must change whenever the host changes standalone
// content, the theme pointers' values or the background, so an unchanged frame can be
// served again.
Scene_Input :: struct {
	view:           ^bi.View, // nil: standalone controls only
	theme:          ^bi.Bento_Theme, // standalone only; nil selects the dark theme
	icon_theme:     ^bi.Icon_Theme, // standalone only; nil derives it from the theme
	background:     bi.Hsla,
	has_background: bool,
	content_rev:    u64,
	standalone:     []Standalone,
	tooltip:        string, // standalone tooltip text (empty: none)
	tooltip_rect:   bi.Rect,
}

@(private)
life_status :: proc(r: bi.Life_Result) -> Status {
	switch r {
	case .Ok:
		return .Ok
	case .Stale, .Wrong_Owner:
		return .Stale
	case .Wrong_Phase, .Protocol:
		return .Protocol
	case .Busy:
		return .Busy
	case .Closed:
		return .Closed
	case .Overflow:
		return .Overflow
	case .Bad_Argument:
		return .Bad_Argument
	}
	return .Protocol
}

@(private)
target_valid :: proc(t: Target) -> bool {
	ok_f :: proc(v: f64) -> bool {
		return v > 0 && v < 1.0e9
	}
	return t.pixels.x > 0 && t.pixels.y > 0 && t.pixels.x <= MAX_TARGET_AXIS && t.pixels.y <= MAX_TARGET_AXIS && ok_f(t.logical.x) && ok_f(t.logical.y)
}

// scale_for_target is device pixels per logical point on each axis.
@(private)
scale_for_target :: proc(t: Target) -> (s: [2]f64, ok: bool) {
	if !target_valid(t) {
		return {}, false
	}
	s = {f64(t.pixels.x) / t.logical.x, f64(t.pixels.y) / t.logical.y}
	if !(s.x > 0 && s.x < 1.0e6 && s.y > 0 && s.y < 1.0e6) {
		return {}, false
	}
	return s, true
}

// painter_prepare reserves the one frame generation, stages `in_` for `target` (logical
// points and actual attachment pixels) and returns the token that encode, discard and
// retirement must present. On failure nothing is published, the generation is retired as a
// failed stage and the same call can be repeated. Busy means the previous frame is still
// in flight; the host defers and retries after reconciling.
painter_prepare :: proc(p: ^Painter, in_: Scene_Input, target: Target) -> (tok: bi.Token, st: Status) {
	if p == nil || !p.ready {
		return {}, .Not_Ready
	}
	if !target_valid(target) {
		return {}, .Zero_Target
	}
	t, r := bi.life_reserve(&p.life)
	if r != .Ok {
		return {}, life_status(r)
	}
	st = stage_frame(p, in_, target)
	if st != .Ok {
		frame_reset(p)
		bi.life_stage_failed(&p.life, t)
		p.stats.stage_failures += 1
		return {}, st
	}
	bi.life_staged(&p.life, t)
	return t, .Ok
}

@(private = "file")
stage_frame :: proc(p: ^Painter, in_: Scene_Input, target: Target) -> Status {
	f := &p.frame
	lw, lh := target.logical.x, target.logical.y

	snap: bi.Snapshot
	have_view := in_.view != nil
	if have_view {
		ok: bool
		snap, ok = bi.view_snapshot(in_.view)
		if p.measure.failed {
			// The cached frame and the view's metrics hold zero-width text: reinstall the
			// measurer, which invalidates the view's layout, and let the host retry.
			painter_attach(p, in_.view)
			return .Measure_Failed
		}
		if !ok {
			return .Suspended
		}
		m := snap.metrics
		if abs(f64(m.width) - lw) > 1.0e-3 || abs(f64(m.height) - lh) > 1.0e-3 {
			return .Bad_Argument // the target does not match the view's published metrics
		}
	}

	key := Frame_Key {
		stamp   = snap.stamp,
		logical = target.logical,
		pixels  = target.pixels,
		content = in_.content_rev,
		view    = uintptr(in_.view),
	}
	if f.key_valid && f.key == key && f.target == target && !p.measure.failed {
		p.stats.prepares += 1
		p.stats.reuses += 1
		return .Ok
	}

	frame_reset(p)
	scale, ok := scale_for_target(target)
	if !ok {
		return .Zero_Target
	}
	f.target = target
	f.scale = scale
	b := B {
		p     = p,
		f     = f,
		lw    = lw,
		lh    = lh,
		w     = target.pixels.x,
		h     = target.pixels.y,
		scale = scale,
	}
	window := bi.Rect{0, 0, f32(lw), f32(lh)}

	theme := bi.theme_dark()
	icons := bi.icon_theme_from_bento(theme)
	if have_view {
		theme = snap.theme
		icons = snap.icon_theme
	} else {
		if in_.theme != nil {
			theme = in_.theme^
			icons = bi.icon_theme_from_bento(theme)
		}
		if in_.icon_theme != nil {
			icons = in_.icon_theme^
		}
	}

	if in_.has_background {
		b_rrect(&b, window, 0, rgba_of(in_.background), window)
	}
	if have_view {
		draw_view(&b, in_.view, &snap, &theme, &icons, window)
	}
	for i in 0 ..< len(in_.standalone) {
		c := ctl_from_standalone(&b, &in_.standalone[i], window)
		draw_ctl(&b, &theme, &icons, &c)
	}
	tip_text, tip_rect := in_.tooltip, in_.tooltip_rect
	if have_view && snap.tooltip.active {
		tip_text = bi.view_str(in_.view, snap.tooltip.text)
		tip_rect = snap.tooltip.rect
	}
	if len(tip_text) > 0 && !bi.rect_empty(tip_rect) {
		draw_tooltip(&b, &icons, tip_rect, tip_text, window)
	}
	if have_view && snap.has_ghost {
		title := bi.view_panel_title_by_id(in_.view, snap.dragged)
		draw_chip(&b, &theme, {snap.ghost.x, snap.ghost.y}, title, window)
	}

	// A measurement failure anywhere in the build answered zero widths: the scene is
	// rejected before it is published, whatever secondary error it caused.
	if p.measure.failed {
		if have_view {
			painter_attach(p, in_.view)
		} else {
			p.measure.failed = false
		}
		return .Measure_Failed
	}
	if b.err != .Ok {
		return b.err
	}
	if st := upload_instances(p); st != .Ok {
		return st
	}
	p.stats.instances = u64(len(f.inst))
	p.stats.spans = u64(len(f.spans))
	p.stats.prepares += 1
	p.stats.rebuilds += 1
	f.key = key
	f.key_valid = true
	return .Ok
}

// draw_view paints cards in paint order, then the fixed toolbar. Cards outside the
// viewport are culled before any work.
@(private = "file")
draw_view :: proc(b: ^B, v: ^bi.View, snap: ^bi.Snapshot, th: ^bi.Bento_Theme, ic: ^bi.Icon_Theme, window: bi.Rect) {
	vp := snap.viewport
	ox, oy := snap.origin.x, snap.origin.y
	for pl in snap.panels {
		cell := bi.rect_offset(pl.cell, ox, oy)
		if bi.rect_empty(bi.rect_intersect(cell, vp)) {
			b.p.stats.skipped_cards += 1
			continue
		}
		b.p.stats.visible_cards += 1
		if pl.placeholder {
			draw_placeholder(b, th, cell, vp, bi.view_panel_title(v, int(pl.panel)))
			continue
		}
		if snap.dragging && pl.id == snap.dragged {
			continue // the dragged card's content is skipped while it is carried
		}
		draw_card(b, th, cell, vp)
		for k in 0 ..< pl.count {
			s := &snap.slots[pl.first + k]
			c := ctl_from_slot(v, snap, s, ox, oy, vp)
			draw_ctl(b, th, ic, &c)
		}
	}
	for i in 0 ..< len(snap.tool_slots) {
		s := &snap.tool_slots[i]
		c := ctl_from_slot(v, snap, s, 0, 0, window)
		draw_ctl(b, th, ic, &c)
	}
}

// ctl_from_standalone derives the inner geometry of a standalone control from its rect
// with the same constants the measured layout uses.
@(private = "file")
ctl_from_standalone :: proc(b: ^B, s: ^Standalone, window: bi.Rect) -> Ctl {
	r := s.rect
	clip := s.clip
	if bi.rect_empty(clip) {
		clip = window
	}
	c := Ctl {
		kind      = s.kind,
		rect      = r,
		clip      = bi.rect_intersect(r, bi.rect_intersect(clip, window)),
		enabled   = !s.disabled,
		selected  = s.selected,
		collapsed = s.collapsed,
		compact   = s.compact,
		hovered   = s.hovered && !s.disabled,
		pressed   = s.pressed && !s.disabled,
		focused   = s.focused,
		icon      = s.icon,
		tone      = s.tone,
		has_color = s.has_color,
		color     = s.color,
		phase     = s.phase,
	}
	text :: proc(b: ^B, c: ^Ctl, i: int, str: string, font: bi.Font, box: bi.Rect, align: bi.Align) {
		shown, ell := b_fit(b, str, font, box.w)
		c.texts[i] = Ctl_Text{text = str, shown = shown, ellipsis = ell, box = box, font = font, align = align}
		c.ntext = max(c.ntext, i + 1)
	}
	lb :: proc(x, y, w, h: f32, font: bi.Font) -> bi.Rect {
		lh := bi.font_line_height(font)
		return bi.Rect{x, y + (h - lh) * 0.5, w, lh}
	}
	#partial switch s.kind {
	case .Header:
		// bento_section_header: semibold title left, optional right-aligned subtitle
		// (`detail`) after an 8 pt gap. Both truncate inside the row.
		tw := min(b_measure(b, s.label, .Xs_Semibold), r.w)
		text(b, &c, 0, s.label, .Xs_Semibold, lb(r.x, r.y, tw, r.h, .Xs_Semibold), .Left)
		if len(s.detail) > 0 {
			sx := r.x + tw + 8
			text(b, &c, 1, s.detail, .Xs, lb(sx, r.y, max(r.x + r.w - sx, 0), r.h, .Xs), .Right)
		}
	case .Pill:
		f := bi.Font.Xs_Semibold if s.selected else bi.Font.Xs
		text(b, &c, 0, s.label, f, lb(r.x + 10, r.y, r.w - 20, r.h, f), .Center)
	case .Header_Button:
		text(b, &c, 0, s.label, .Xs, lb(r.x + 1, r.y, r.w - 2, r.h, .Xs), .Center)
	case .Icon_Button, .Hide, .Chip_Remove:
		c.icon_rect = bi.Rect{r.x + (r.w - 15) * 0.5, r.y + (r.h - 15) * 0.5, 15, 15}
		if s.kind != .Icon_Button {
			c.icon = .Close_X
		}
	case .Icon_Label_Button:
		c.icon_rect = bi.Rect{r.x + 9, r.y + (r.h - 14) * 0.5, 14, 14}
		tx := r.x + 9 + 14 + 5
		text(b, &c, 0, s.label, .Xs, lb(tx, r.y, max(r.x + r.w - 9 - tx, 0), r.h, .Xs), .Left)
	case .Badge:
		tx := r.x + 7
		if s.icon != .None {
			c.icon_rect = bi.Rect{r.x + 7, r.y + (r.h - 11) * 0.5, 11, 11}
			tx += 15
		}
		text(b, &c, 0, s.label, .Xs, lb(tx, r.y, max(r.x + r.w - 7 - tx, 0), r.h, .Xs), .Left)
	case .Chip_Body:
		avail := r.w - 10 - (28 if s.collapsed else 10) // collapsed marks a removable chip body
		text(b, &c, 0, s.label, .Xs, lb(r.x + 10, r.y, max(avail, 0), r.h, .Xs), .Left)
	case .Add_Chip:
		text(b, &c, 0, s.label, .Xs, lb(r.x + 10, r.y, max(r.w - 20, 0), r.h, .Xs), .Left)
	case .Stat_Tile:
		ix := r.x + 13
		avail := max(r.w - 26, 0)
		y := r.y + 11
		text(b, &c, 0, s.title, .Xs, bi.Rect{ix, y, avail, 16}, .Left)
		y += 18
		text(b, &c, 1, s.label, .Lg_Semibold, bi.Rect{ix, y, avail, 28}, .Left)
		if len(s.detail) > 0 {
			y += 30
			text(b, &c, 2, s.detail, .Xs, bi.Rect{ix, y, avail, 16}, .Left)
		}
	case .Spinner:
		lw := b_measure(b, s.label, .Xs)
		total := bi.SPINNER_SIZE + 10 + lw
		sx := r.x + max((r.w - total) * 0.5, 0)
		cy := r.y + r.h * 0.5
		c.icon_rect = bi.Rect{sx, cy - bi.SPINNER_SIZE * 0.5, bi.SPINNER_SIZE, bi.SPINNER_SIZE}
		tx := sx + bi.SPINNER_SIZE + 10
		text(b, &c, 0, s.label, .Xs, lb(tx, r.y, max(r.x + r.w - tx, 0), r.h, .Xs), .Left)
	case .Label:
		text(b, &c, 0, s.label, .Xs, lb(r.x, r.y, r.w, r.h, .Xs), .Left)
	case .Icon_Glyph:
		c.icon_rect = r
	}
	return c
}
