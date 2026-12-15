package bento_interaction

// Measured layout. The grid is the only card layout authority: cells come from
// bento_grid.grid_committed (hits, scroll extent) and grid_view (paint). Inside one card
// this file lays out the header and a wrapping body of controls from actual shaped text
// widths, and publishes clipped slots that the painter and the hit test share.

import bg "../../bento_grid"

HEADER_H :: f32(26)
CARD_BORDER :: f32(1)
BODY_GAP :: f32(10) // gap between card sections
FLOW_GAP :: f32(8)
GRIP_SLOT_W :: f32(16)
HEADER_ITEM_GAP :: f32(8)

Flow :: struct {
	x0, x1:  f32, // content span
	x, y:    f32, // cursor
	row_h:   f32,
}

Ctx :: struct {
	v:       ^View,
	slots:   []Slot,
	n:       int,
	failed:  bool,
	clip:    Rect, // parent clip of the card (card inner rectangle or toolbar)
	panel:   i32,
	scope:   Scope,
	pid:     u64,
}

@(private)
push_slot :: proc(c: ^Ctx, s: Slot) {
	if c.n >= len(c.slots) {
		c.failed = true
		return
	}
	c.slots[c.n] = s
	c.n += 1
}

@(private)
make_key :: proc(c: ^Ctx, role: Role, it: ^Item_Rec, panel_chrome: bool) -> Key {
	k := Key{scope = c.scope, role = role}
	if c.scope == .Panel {
		k.has_panel = true
		k.panel = c.pid
	}
	if !panel_chrome && it != nil {
		k.local = it.id
		if it.has_target && c.scope == .Toolbar {
			k.has_panel = true
			k.panel = it.target
		}
	}
	return k
}

@(private)
text_at :: proc(v: ^View, src: Str, font: Font, avail: f32, box: Rect, align: Align) -> Text_Place {
	s := view_str(v, src)
	shown, ell := truncate(v, s, font, avail)
	return Text_Place{src = src, shown = u32(shown), ellipsis = ell, box = box, font = font, align = align}
}

@(private)
line_box :: proc(x, y, w, h: f32, font: Font) -> Rect {
	lh := font_line_height(font)
	return Rect{x, y + (h - lh) * 0.5, w, lh}
}

// ---------------------------------------------------------------------------
// Item geometry

@(private)
item_font :: proc(it: ^Item_Rec) -> Font {
	if it.kind == .Pill && it.selected {
		return .Xs_Semibold
	}
	return .Xs
}

// item_extent returns the intrinsic size of an item inside a flow `avail` wide and whether
// it is a block (full width, own row).
@(private)
item_extent :: proc(v: ^View, it: ^Item_Rec, avail: f32) -> (w, h: f32, block: bool) {
	label := view_str(v, it.label)
	switch it.kind {
	case .Toggle:
		if it.compact {
			return 30, 17, false
		}
		return 40, 22, false
	case .Pill:
		tw := text_width(v, label, item_font(it))
		return min(tw + 20, max(avail, 0)), 26, false
	case .Header_Button, .Sidebar_Toggle:
		return 26, 26, false
	case .Icon_Button:
		return 28, 28, false
	case .Icon_Label_Button:
		tw := text_width(v, label, .Xs)
		return min(tw + 37, max(avail, 0)), 26, false
	case .Badge:
		tw := text_width(v, label, .Xs)
		extra: f32 = 0
		if it.icon != .None {
			extra = 15
		}
		return min(14 + tw + extra, max(avail, 0)), 20, false
	case .Chip:
		tw := text_width(v, label, .Xs)
		tail: f32 = 10
		if it.removable {
			tail = 28
		}
		return min(10 + tw + tail, max(avail, 0)), 24, false
	case .Add_Chip:
		tw := text_width(v, label, .Xs)
		return min(tw + 20, max(avail, 0)), 24, false
	case .Stat_Tile:
		tw: f32 = 112
		if it.width > 0 {
			tw = it.width
		}
		th: f32 = 68
		if it.detail.len > 0 {
			th = 86
		}
		return min(tw, max(avail, 0)), th, false
	case .Spinner:
		return avail, max(it.min_height, SPINNER_SIZE), true
	case .Label:
		return avail, 16, true
	case .Icon_Glyph:
		s := icon_default_size(it.icon)
		if it.width > 0 {
			s = it.width
		}
		return s, s, false
	}
	return 0, 0, false
}

// place_item publishes the slots of one item into rect r (flow space).
@(private)
place_item :: proc(c: ^Ctx, idx: i32, it: ^Item_Rec, r: Rect) {
	v := c.v
	base := Slot {
		rect    = r,
		clip    = rect_intersect(r, c.clip),
		enabled = !it.disabled,
		item    = idx,
		panel   = c.panel,
		icon    = it.icon,
	}
	label := it.label
	switch it.kind {
	case .Toggle:
		s := base
		s.kind = .Toggle
		s.interactive = true
		s.key = make_key(c, .Toggle, it, false)
		push_slot(c, s)
	case .Pill:
		s := base
		s.kind = .Pill
		s.interactive = true
		s.key = make_key(c, .Pill, it, false)
		f := item_font(it)
		s.ntext = 1
		s.texts[0] = text_at(v, label, f, r.w - 20, line_box(r.x + 10, r.y, r.w - 20, r.h, f), .Center)
		push_slot(c, s)
	case .Header_Button:
		s := base
		s.kind = .Header_Button
		s.interactive = true
		s.key = make_key(c, .Header_Button, it, false)
		s.ntext = 1
		s.texts[0] = text_at(v, label, .Xs, r.w - 2, line_box(r.x + 1, r.y, r.w - 2, r.h, .Xs), .Center)
		push_slot(c, s)
	case .Sidebar_Toggle:
		s := base
		s.kind = .Sidebar_Toggle
		s.interactive = true
		s.key = make_key(c, .Sidebar_Toggle, it, false)
		push_slot(c, s)
	case .Icon_Button:
		s := base
		s.kind = .Icon_Button
		s.interactive = true
		s.key = make_key(c, .Icon_Button, it, false)
		s.icon_rect = Rect{r.x + (r.w - 15) * 0.5, r.y + (r.h - 15) * 0.5, 15, 15}
		push_slot(c, s)
	case .Icon_Label_Button:
		s := base
		s.kind = .Icon_Label_Button
		s.interactive = true
		s.key = make_key(c, .Icon_Label_Button, it, false)
		s.icon_rect = Rect{r.x + 9, r.y + (r.h - 14) * 0.5, 14, 14}
		tx := r.x + 9 + 14 + 5
		avail := r.x + r.w - 9 - tx
		s.ntext = 1
		s.texts[0] = text_at(v, label, .Xs, avail, line_box(tx, r.y, max(avail, 0), r.h, .Xs), .Left)
		push_slot(c, s)
	case .Badge:
		s := base
		s.kind = .Badge
		tx := r.x + 7
		if it.icon != .None {
			s.icon_rect = Rect{r.x + 7, r.y + (r.h - 11) * 0.5, 11, 11}
			tx += 15
		}
		avail := r.x + r.w - 7 - tx
		s.ntext = 1
		s.texts[0] = text_at(v, label, .Xs, avail, line_box(tx, r.y, max(avail, 0), r.h, .Xs), .Left)
		push_slot(c, s)
	case .Chip:
		s := base
		s.kind = .Chip_Body
		tail: f32 = 10
		if it.removable {
			tail = 28
		}
		avail := r.w - 10 - tail
		s.ntext = 1
		s.texts[0] = text_at(v, label, .Xs, avail, line_box(r.x + 10, r.y, max(avail, 0), r.h, .Xs), .Left)
		push_slot(c, s)
		if it.removable {
			rr := Rect{r.x + r.w - 24, r.y + (r.h - 20) * 0.5, 20, 20}
			x := base
			x.kind = .Chip_Remove
			x.rect = rr
			x.clip = rect_intersect(rr, rect_intersect(r, c.clip))
			x.interactive = true
			x.key = make_key(c, .Chip_Remove, it, false)
			x.icon = .Close_X
			x.icon_rect = Rect{rr.x + (rr.w - 15) * 0.5, rr.y + (rr.h - 15) * 0.5, 15, 15}
			push_slot(c, x)
		}
	case .Add_Chip:
		s := base
		s.kind = .Add_Chip
		s.interactive = true
		s.key = make_key(c, .Chip_Add, it, false)
		avail := r.w - 20
		s.ntext = 1
		s.texts[0] = text_at(v, label, .Xs, avail, line_box(r.x + 10, r.y, max(avail, 0), r.h, .Xs), .Left)
		push_slot(c, s)
	case .Stat_Tile:
		s := base
		s.kind = .Stat_Tile
		ix := r.x + 1 + 12
		avail := r.w - 2 * 13
		y := r.y + 1 + 10
		s.ntext = 2
		s.texts[0] = text_at(v, it.title, .Xs, avail, Rect{ix, y, max(avail, 0), 16}, .Left)
		y += 16 + 2
		s.texts[1] = text_at(v, label, .Lg_Semibold, avail, Rect{ix, y, max(avail, 0), 28}, .Left)
		if it.detail.len > 0 {
			y += 28 + 2
			s.ntext = 3
			s.texts[2] = text_at(v, it.detail, .Xs, avail, Rect{ix, y, max(avail, 0), 16}, .Left)
		}
		push_slot(c, s)
	case .Spinner:
		s := base
		s.kind = .Spinner
		lw := text_width(v, view_str(v, label), .Xs)
		total := SPINNER_SIZE + 10 + lw
		sx := r.x + max((r.w - total) * 0.5, 0)
		cy := r.y + r.h * 0.5
		s.icon_rect = Rect{sx, cy - SPINNER_SIZE * 0.5, SPINNER_SIZE, SPINNER_SIZE}
		tx := sx + SPINNER_SIZE + 10
		avail := r.x + r.w - tx
		s.ntext = 1
		s.texts[0] = text_at(v, label, .Xs, avail, line_box(tx, r.y, max(avail, 0), r.h, .Xs), .Left)
		push_slot(c, s)
	case .Label:
		s := base
		s.kind = .Label
		s.ntext = 1
		s.texts[0] = text_at(v, label, .Xs, r.w, line_box(r.x, r.y, r.w, r.h, .Xs), .Left)
		push_slot(c, s)
	case .Icon_Glyph:
		s := base
		s.kind = .Icon_Glyph
		s.icon_rect = r
		push_slot(c, s)
	}
}

@(private)
flow_begin :: proc(x0, y0, w: f32) -> Flow {
	return Flow{x0 = x0, x1 = x0 + w, x = x0, y = y0}
}

@(private)
flow_newline :: proc(f: ^Flow) {
	if f.x > f.x0 || f.row_h > 0 {
		f.y += f.row_h + FLOW_GAP
		f.x = f.x0
		f.row_h = 0
	}
}

// flow_place wraps rows and places one item.
@(private)
flow_place :: proc(c: ^Ctx, f: ^Flow, idx: i32, it: ^Item_Rec) {
	avail := f.x1 - f.x0
	w, h, block := item_extent(c.v, it, avail)
	if block {
		flow_newline(f)
		place_item(c, idx, it, Rect{f.x0, f.y, avail, h})
		f.y += h + FLOW_GAP
		f.row_h = 0
		f.x = f.x0
		return
	}
	if f.x > f.x0 && f.x + w > f.x1 {
		flow_newline(f)
	}
	place_item(c, idx, it, Rect{f.x, f.y, w, h})
	f.x += w + FLOW_GAP
	f.row_h = max(f.row_h, h)
}

// flow_bottom is the y just below the last row (zero rows give the start y).
@(private)
flow_bottom :: proc(f: ^Flow) -> f32 {
	if f.x > f.x0 || f.row_h > 0 {
		return f.y + f.row_h
	}
	// After a block the cursor already includes the trailing gap.
	if f.y > 0 {
		return f.y - FLOW_GAP
	}
	return f.y
}

// ---------------------------------------------------------------------------
// Cards

// layout_card publishes the chrome and body slots of one card at `cell` (content space).
@(private)
layout_card :: proc(c: ^Ctx, panel_idx: int, cell: Rect) {
	v := c.v
	p := &v.store.panels[panel_idx]
	inner_clip := rect_inset(cell, CARD_BORDER)
	c.clip = inner_clip
	c.panel = i32(panel_idx)
	c.scope = .Panel
	c.pid = p.id

	inset := v.theme.card_padding + CARD_BORDER
	ix := cell.x + inset
	iy := cell.y + inset
	iw := cell.w - 2 * inset
	ih := cell.h - 2 * inset
	if !(iw > 0) || !(ih > 0) {
		return
	}

	// Fixed action space first: grip left, hide right.
	grip := Rect{ix, iy, min(GRIP_SLOT_W, iw), HEADER_H}
	hide := Rect{ix + iw - min(HEADER_H, iw), iy, min(HEADER_H, iw), HEADER_H}
	if iw < GRIP_SLOT_W + HEADER_H {
		hide = Rect{}
	}
	gs := Slot {
		kind        = .Grip,
		key         = Key{scope = .Panel, has_panel = true, panel = p.id, role = .Grip},
		interactive = true,
		enabled     = true,
		rect        = grip,
		clip        = rect_intersect(grip, inner_clip),
		item        = -1,
		panel       = c.panel,
	}
	push_slot(c, gs)
	if !rect_empty(hide) {
		hs := Slot {
			kind        = .Hide,
			key         = Key{scope = .Panel, has_panel = true, panel = p.id, role = .Hide},
			interactive = true,
			enabled     = true,
			rect        = hide,
			clip        = rect_intersect(hide, inner_clip),
			icon        = .Close_X,
			icon_rect   = Rect{hide.x + (hide.w - 15) * 0.5, hide.y + (hide.h - 15) * 0.5, 15, 15},
			item        = -1,
			panel       = c.panel,
		}
		push_slot(c, hs)
	}

	// Title and subtitle between the fixed actions.
	tx := ix + GRIP_SLOT_W + HEADER_ITEM_GAP
	right := ix + iw
	if !rect_empty(hide) {
		right = hide.x - HEADER_ITEM_GAP
	}
	avail := right - tx
	hd := Slot {
		kind  = .Header,
		rect  = Rect{tx, iy, max(avail, 0), HEADER_H},
		item  = -1,
		panel = c.panel,
	}
	hd.clip = rect_intersect(hd.rect, inner_clip)
	if avail > 0 {
		title := view_str(v, p.title)
		tw := min(text_width(v, title, .Xs_Semibold), avail)
		hd.ntext = 1
		hd.texts[0] = text_at(v, p.title, .Xs_Semibold, avail, line_box(tx, iy, tw, HEADER_H, .Xs_Semibold), .Left)
		if p.has_subtitle {
			sx := tx + tw + HEADER_ITEM_GAP
			sav := right - sx
			if sav > 0 {
				hd.ntext = 2
				hd.texts[1] = text_at(v, p.subtitle, .Xs, sav, line_box(sx, iy, sav, HEADER_H, .Xs), .Right)
			}
		}
	}
	push_slot(c, hd)

	// Body.
	f := flow_begin(ix, iy + HEADER_H + BODY_GAP, iw)
	for k in 0 ..< p.count {
		idx := p.first + k
		flow_place(c, &f, i32(idx), &v.store.items[idx])
	}
}

// layout_bank lays out every cell into slots/layouts. The preview bank passes the
// projected cells, so the placeholder cell becomes a slotless Panel_Layout.
@(private)
layout_bank :: proc(v: ^View, cells: []bg.Cell, slots: []Slot, pls: []Panel_Layout) -> (ns, np: int, ok: bool) {
	if len(cells) > len(pls) {
		return 0, 0, false
	}
	c := Ctx {
		v     = v,
		slots = slots,
	}
	for cell in cells {
		idx, found := panel_index(v, cell.id)
		if !found {
			return 0, 0, false
		}
		pl := Panel_Layout {
			id          = cell.id,
			panel       = i32(idx),
			cell        = cell.rect,
			placeholder = cell.placeholder,
			first       = c.n,
		}
		if !cell.placeholder {
			layout_card(&c, idx, cell.rect)
			if c.failed {
				return 0, 0, false
			}
		}
		pl.count = c.n - pl.first
		pls[np] = pl
		np += 1
	}
	return c.n, np, true
}

// layout_toolbar lays the fixed toolbar out in screen space inside `area` and returns its
// height. The toolbar does not scroll.
@(private)
layout_toolbar :: proc(v: ^View, area: Rect, window: Rect) -> (h: f32, ok: bool) {
	n := v.store.ntool
	v.n_tool = 0
	if n == 0 {
		return 0, true
	}
	c := Ctx {
		v     = v,
		slots = v.store.tool,
		scope = .Toolbar,
		panel = -1,
		clip  = rect_intersect(area, window),
	}
	// The clip height is unknown until the flow ends; use the window height as the bound.
	c.clip = Rect{area.x, area.y, area.w, max(window.h - area.y, 0)}
	f := flow_begin(area.x, area.y, area.w)
	for i in 0 ..< n {
		flow_place(&c, &f, i32(i), &v.store.items[i])
	}
	if c.failed {
		return 0, false
	}
	v.n_tool = c.n
	bottom := flow_bottom(&f)
	return max(bottom - area.y, 0), true
}
