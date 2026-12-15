#+build darwin
package bento_view

// Composition of every Bento surface from the archived sources: bento.rs primitives,
// icon_button.rs and bento_icons.rs controls, and the grid chip and placeholder of
// bento_grid.rs. Geometry comes from interaction (measured slots); this file only chooses
// colors and shapes and lowers them to instances and text sprites.

import bi "interaction"

DISABLED_OPACITY :: f32(0.42)

// Ctl is one control resolved to screen space and plain strings. View slots and standalone
// controls both lower through draw_ctl, so there is a single drawing path.
Ctl_Text :: struct {
	text:     string, // the full source text
	shown:    int,
	ellipsis: bool,
	box:      bi.Rect,
	font:     bi.Font,
	align:    bi.Align,
}

Ctl :: struct {
	kind:       bi.Slot_Kind,
	rect, clip: bi.Rect, // screen space
	enabled:    bool,
	selected:   bool,
	collapsed:  bool,
	compact:    bool,
	removable:  bool,
	hovered:    bool,
	pressed:    bool,
	focused:    bool, // keyboard focus ring
	icon:       bi.Icon,
	icon_rect:  bi.Rect,
	ntext:      int,
	texts:      [bi.MAX_TEXTS]Ctl_Text,
	tone:       bi.Tone,
	has_color:  bool,
	color:      bi.Hsla,
	phase:      f32,
}

@(private = "file")
tone_color :: proc(th: ^bi.Bento_Theme, c: ^Ctl, fallback: bi.Hsla) -> bi.Hsla {
	if c.has_color {
		return c.color
	}
	switch c.tone {
	case .Default:
		return fallback
	case .Accent:
		return th.accent
	case .Positive:
		return th.positive
	case .Warning:
		return th.warning
	case .Critical:
		return th.critical
	case .Muted:
		return th.text_muted
	}
	return fallback
}

@(private = "file")
op_of :: proc(c: ^Ctl) -> f32 {
	return 1 if c.enabled else DISABLED_OPACITY
}

@(private = "file")
shell :: proc(b: ^B, c: ^Ctl, bg, border: bi.Hsla, radius: f32) {
	op := op_of(c)
	b_rrect(b, c.rect, radius, rgba_of(bg, op), c.clip)
	b_border(b, c.rect, radius, 1, rgba_of(border, op), c.clip)
}

@(private = "file")
ring :: proc(b: ^B, th: ^bi.Bento_Theme, c: ^Ctl, radius: f32) {
	if c.focused {
		b_border(b, c.rect, radius, 2, rgba_of(th.accent), c.clip)
	}
}

@(private = "file")
press_overlay :: proc(b: ^B, th: ^bi.Bento_Theme, c: ^Ctl, radius: f32) {
	if c.pressed && c.enabled {
		b_rrect(b, c.rect, radius, rgba_of(th.border), c.clip)
	}
}

@(private = "file")
ctl_text :: proc(b: ^B, c: ^Ctl, i: int, color: bi.Hsla) {
	if i >= c.ntext {
		return
	}
	t := c.texts[i]
	b_text(b, t.text, t.shown, t.ellipsis, t.font, rgba_of(color, op_of(c)), t.box, t.align, c.clip)
}

@(private = "file")
ctl_icon :: proc(b: ^B, c: ^Ctl, icon: bi.Icon, r: bi.Rect, color: bi.Hsla) {
	buf: [bi.MAX_ICON_PRIMS]bi.Prim
	sink := bi.Prim_Sink {
		out = buf[:],
	}
	if !bi.icon_prims(icon, r, &sink) {
		b_fail(b, .Overflow)
		return
	}
	b_prims(b, sink.out[:sink.n], rgba_of(color, op_of(c)), c.clip)
}

// draw_grip paints the 2x3 drag grip: six 2.5 dots at 0.65 opacity.
draw_grip :: proc(b: ^B, x, y: f32, color: bi.Hsla, clip: bi.Rect) {
	rgba := rgba_of(color, bi.GRIP_OPACITY)
	for row in 0 ..< bi.GRIP_ROWS {
		for col in 0 ..< bi.GRIP_COLS {
			d := bi.grip_dot(x, y, col, row)
			b_disc(b, {d.x + d.w * 0.5, d.y + d.h * 0.5}, d.w * 0.5, rgba, clip)
		}
	}
}

draw_ctl :: proc(b: ^B, th: ^bi.Bento_Theme, ic: ^bi.Icon_Theme, c: ^Ctl) {
	if b.err != .Ok || bi.rect_empty(bi.rect_intersect(c.rect, c.clip)) {
		return
	}
	op := op_of(c)
	r := c.rect
	switch c.kind {
	case .Grip:
		color := th.text_secondary if c.hovered || c.pressed else th.text_muted
		gx := r.x + (r.w - bi.GRIP_W) * 0.5
		gy := r.y + (r.h - bi.GRIP_H) * 0.5
		if c.focused {
			b_border(b, r, 6, 2, rgba_of(th.accent), c.clip)
		}
		draw_grip(b, gx, gy, color, c.clip)
	case .Hide:
		bg := th.surface_elevated if c.hovered else th.surface_subtle
		border := th.border if c.hovered else th.border_subtle
		shell(b, c, bg, border, 6)
		press_overlay(b, th, c, 6)
		ctl_icon(b, c, .Close_X, c.icon_rect, th.text_secondary)
		ring(b, th, c, 6)
	case .Header:
		ctl_text(b, c, 0, th.text_secondary)
		ctl_text(b, c, 1, th.text_muted)
	case .Toggle:
		track := th.positive if c.selected else th.border
		h := r.h
		b_rrect(b, r, h * 0.5, rgba_of(track, op), c.clip)
		d: f32 = 13 if c.compact else 18
		kx := r.x + r.w - 2 - d if c.selected else r.x + 2
		knob := bi.Rect{kx, r.y + (h - d) * 0.5, d, d}
		b_rrect(b, knob, d * 0.5, rgba_of(bi.hsla(0, 0, 1, 0.96), op), c.clip)
		b_border(b, knob, d * 0.5, 1, rgba_of(bi.hsla(0, 0, 0, 0.12), op), c.clip)
		press_overlay(b, th, c, h * 0.5)
		ring(b, th, c, h * 0.5)
	case .Pill:
		active := c.selected
		bg := th.accent_muted if active else (th.surface_elevated if c.hovered else th.surface_subtle)
		border := th.accent if active else th.border_subtle
		shell(b, c, bg, border, 6)
		press_overlay(b, th, c, 6)
		ctl_text(b, c, 0, th.text_primary if active else th.text_secondary)
		ring(b, th, c, 6)
	case .Header_Button:
		bg := th.surface_elevated if c.hovered else th.surface_subtle
		border := th.border if c.hovered else th.border_subtle
		shell(b, c, bg, border, 6)
		press_overlay(b, th, c, 6)
		ctl_text(b, c, 0, th.text_secondary if c.enabled else th.text_muted)
		ring(b, th, c, 6)
	case .Sidebar_Toggle:
		bg := th.surface_elevated if c.hovered else th.surface_subtle
		border := th.border if c.hovered else th.border_subtle
		shell(b, c, bg, border, 6)
		press_overlay(b, th, c, 6)
		g := bi.Rect{r.x + (r.w - 16) * 0.5, r.y + (r.h - 12) * 0.5, 16, 12}
		b_border(b, g, 2.5, 1, rgba_of(th.text_secondary, op), c.clip)
		if !c.collapsed {
			b_rrect(b, bi.Rect{g.x + 1, g.y + 1, 4, g.h - 2}, 0, rgba_of(th.text_secondary, 0.45 * op), c.clip)
		}
		b_rrect(b, bi.Rect{g.x + 5, g.y + 1, 1, g.h - 2}, 0, rgba_of(th.text_secondary, op), c.clip)
		ring(b, th, c, 6)
	case .Icon_Button:
		bgc, fg, border := bi.button_colors(ic^, c.selected)
		if c.hovered && !c.selected {
			bgc = ic.hover_bg
		}
		shell(b, c, bgc, border, 6)
		press_overlay(b, th, c, 6)
		ctl_icon(b, c, c.icon, c.icon_rect, fg)
		ring(b, th, c, 6)
	case .Icon_Label_Button:
		bgc, fg, border := bi.button_colors(ic^, c.selected)
		if c.hovered && !c.selected {
			bgc = ic.hover_bg
		}
		shell(b, c, bgc, border, 5)
		press_overlay(b, th, c, 5)
		ctl_icon(b, c, c.icon, c.icon_rect, fg)
		ctl_text(b, c, 0, fg)
		ring(b, th, c, 5)
	case .Badge:
		col := tone_color(th, c, th.text_secondary)
		b_rrect(b, r, r.h * 0.5, rgba_of(bi.with_opacity(col, 0.16), op), c.clip)
		b_border(b, r, r.h * 0.5, 1, rgba_of(bi.with_opacity(col, 0.38), op), c.clip)
		if c.icon != .None {
			ctl_icon(b, c, c.icon, c.icon_rect, col)
		}
		ctl_text(b, c, 0, col)
	case .Chip_Body:
		shell(b, c, th.surface_subtle, th.border_subtle, r.h * 0.5)
		ctl_text(b, c, 0, th.text_secondary)
	case .Chip_Remove:
		if c.hovered || c.pressed {
			b_rrect(b, bi.rect_inset(r, 1), (r.h - 2) * 0.5, rgba_of(th.surface_elevated, op), c.clip)
		}
		ctl_icon(b, c, .Close_X, c.icon_rect, th.text_primary if c.hovered else th.text_muted)
		ring(b, th, c, r.h * 0.5)
	case .Add_Chip:
		bg := th.surface_elevated if c.hovered else th.accent_muted
		shell(b, c, bg, bi.with_opacity(th.accent, 0.6), r.h * 0.5)
		press_overlay(b, th, c, r.h * 0.5)
		ctl_text(b, c, 0, th.text_primary)
		ring(b, th, c, r.h * 0.5)
	case .Stat_Tile:
		shell(b, c, th.surface_subtle, th.border_subtle, th.tile_radius)
		ctl_text(b, c, 0, th.text_muted)
		ctl_text(b, c, 1, th.text_primary)
		ctl_text(b, c, 2, th.text_secondary)
	case .Spinner:
		buf: [4]bi.Prim
		sink := bi.Prim_Sink {
			out = buf[:],
		}
		if !bi.spinner_prims(c.icon_rect, c.phase, &sink) {
			b_fail(b, .Overflow)
			return
		}
		if sink.n >= 2 {
			b_prims(b, sink.out[:1], rgba_of(th.border_subtle), c.clip)
			b_prims(b, sink.out[1:sink.n], rgba_of(th.accent), c.clip)
		}
		ctl_text(b, c, 0, th.text_muted)
	case .Label:
		ctl_text(b, c, 0, tone_color(th, c, th.text_secondary))
	case .Icon_Glyph:
		ctl_icon(b, c, c.icon, c.icon_rect, tone_color(th, c, th.text_secondary))
	}
}

// ---------------------------------------------------------------------------
// Cards, placeholder, chip, tooltip

// draw_card paints the card surface: translucent fill and a unit border at the card radius.
draw_card :: proc(b: ^B, th: ^bi.Bento_Theme, r, clip: bi.Rect) {
	b_rrect(b, r, th.card_radius, rgba_of(th.surface), clip)
	b_border(b, r, th.card_radius, 1, rgba_of(th.border), clip)
}

// draw_placeholder paints the marked drop target of bento_ghost_placeholder: muted accent
// fill at 0.32, two point accent border at 0.75, label at 0.85 and "Drop here", then three
// skeleton bars at 0.72, 0.52 and 0.85 of the inner width. It clips to the supplied cell
// even when the cell is shorter than the design height.
draw_placeholder :: proc(b: ^B, th: ^bi.Bento_Theme, r, clip: bi.Rect, title: string) {
	c := bi.rect_intersect(r, clip)
	b_rrect(b, r, th.card_radius, rgba_of(bi.with_opacity(th.accent_muted, 0.32)), c)
	b_border(b, r, th.card_radius, 2, rgba_of(bi.with_opacity(th.accent, 0.75)), c)
	inset: f32 = 2 + 14
	ix, iy := r.x + inset, r.y + inset
	iw := r.w - 2 * inset
	if !(iw > 0) {
		return
	}
	// Header row: label left, "Drop here" right.
	drop := "Drop here"
	dw := b_measure(b, drop, .Xs)
	box := bi.Rect{ix, iy, iw, 16}
	right := bi.Rect{ix + iw - dw, iy, dw, 16}
	avail := max(iw - dw - 8, 0)
	shown, ell := b_fit(b, title, .Xs_Semibold, avail)
	b_text(b, title, shown, ell, .Xs_Semibold, rgba_of(bi.with_opacity(th.text_primary, 0.85)), bi.Rect{box.x, box.y, avail, 16}, .Left, c)
	b_text(b, drop, len(drop), false, .Xs, rgba_of(th.accent), right, .Left, c)
	y := iy + 16 + 10 + 4
	fracs := [3]f32{0.72, 0.52, 0.85}
	for f in fracs {
		b_rrect(b, bi.Rect{ix, y, iw * f, 10}, 5, rgba_of(bi.with_opacity(th.accent, 0.18)), c)
		y += 10 + 8
	}
}

// draw_chip paints the floating drag chip of BentoDragChip: padding 12 x 7, radius 8,
// elevated surface, accent border, semibold primary label. It clips to the window.
draw_chip :: proc(b: ^B, th: ^bi.Bento_Theme, at: [2]f32, title: string, window: bi.Rect) {
	tw := b_measure(b, title, .Xs_Semibold)
	r := bi.Rect{at.x, at.y, tw + 24 + 2, 16 + 14 + 2}
	b_rrect(b, r, 8, rgba_of(th.surface_elevated), window)
	b_border(b, r, 8, 1, rgba_of(th.accent), window)
	box := bi.Rect{r.x + 13, r.y + 8, tw, 16}
	b_text(b, title, len(title), false, .Xs_Semibold, rgba_of(th.text_primary), box, .Left, window)
}

// draw_tooltip paints the standalone tooltip: padding 8 x 4, radius 5, opaque elevated
// surface, border and primary text.
draw_tooltip :: proc(b: ^B, ic: ^bi.Icon_Theme, r: bi.Rect, text: string, window: bi.Rect) {
	b_rrect(b, r, 5, rgba_of(ic.tooltip_bg), window)
	b_border(b, r, 5, 1, rgba_of(ic.tooltip_border), window)
	avail := r.w - 18
	shown, ell := b_fit(b, text, .Xs, avail)
	b_text(b, text, shown, ell, .Xs, rgba_of(ic.tooltip_text), bi.Rect{r.x + 9, r.y + 5, max(avail, 0), 16}, .Left, window)
}

// ---------------------------------------------------------------------------
// Slots

@(private = "file")
shift_rect :: proc(r: bi.Rect, ox, oy: f32) -> bi.Rect {
	return bi.rect_offset(r, ox, oy)
}

// ctl_from_slot resolves a measured slot to screen space. `clip` is the parent clip in
// screen space (the viewport for cards, the window for the toolbar).
ctl_from_slot :: proc(v: ^bi.View, snap: ^bi.Snapshot, s: ^bi.Slot, ox, oy: f32, parent: bi.Rect) -> Ctl {
	c := Ctl {
		kind      = s.kind,
		rect      = shift_rect(s.rect, ox, oy),
		clip      = bi.rect_intersect(shift_rect(s.clip, ox, oy), parent),
		enabled   = s.enabled,
		icon      = s.icon,
		icon_rect = shift_rect(s.icon_rect, ox, oy),
		ntext     = int(s.ntext),
	}
	if s.interactive {
		c.hovered = s.enabled && snap.has_hover && snap.hover == s.key
		c.pressed = snap.has_pressed && snap.pressed == s.key && c.hovered
		c.focused = snap.has_focus && snap.focus == s.key && snap.focus_visible
	}
	if it := bi.view_item(v, s.item); it != nil {
		c.selected = it.selected
		c.collapsed = it.collapsed
		c.compact = it.compact
		c.removable = it.removable
		c.tone = it.tone
		c.has_color = it.has_color
		c.color = it.color
		c.phase = it.phase + snap.spinner_phase
		if s.kind == .Chip_Remove || s.kind == .Chip_Body {
			// the chip body and its remove button share the item's disabled state
			c.enabled = !it.disabled
		}
	}
	for i in 0 ..< c.ntext {
		tp := s.texts[i]
		c.texts[i] = Ctl_Text {
			text     = bi.view_str(v, tp.src),
			shown    = int(tp.shown),
			ellipsis = tp.ellipsis,
			box      = shift_rect(tp.box, ox, oy),
			font     = tp.font,
			align    = tp.align,
		}
	}
	return c
}
