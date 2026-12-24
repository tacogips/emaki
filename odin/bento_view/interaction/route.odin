package bento_interaction

// Layout driver, hit testing and routed input.
//
// Every public entry first revalidates layout (stale targets are invalidated before
// dispatch), then applies one event serially. Exactly one of idle, armed, pointer drag and
// keyboard drag owns capture at a time. Grid sessions are only started, moved, committed
// and cancelled through the public bento_grid API and always with the revision and token
// the view saved at begin.

import bg "../../bento_grid"
import popup "../../../vendor/gekko/popup"

MAX_COORD :: f64(1.0e7)

// ---------------------------------------------------------------------------
// Effects

@(private)
begin_dispatch :: proc(v: ^View) {
	v.n_effects = 0
	v.effect_overflow = false
	v.begin_rev = v.visual_rev
}

@(private)
push_effect :: proc(v: ^View, e: Effect) {
	if v.n_effects >= MAX_EFFECTS {
		v.effect_overflow = true
		return
	}
	v.effects[v.n_effects] = e
	v.n_effects += 1
}

@(private)
mark :: proc(v: ^View) {
	v.visual_rev += 1
	v.dirty = true
}

@(private)
finish :: proc(v: ^View, consumed: bool) -> Result {
	r := Result {
		status   = .Ok,
		grid     = v.last_grid,
		changed  = v.last_changed,
		consumed = consumed,
		redraw   = v.visual_rev != v.begin_rev,
		effects  = v.effects[:v.n_effects],
	}
	if v.effect_overflow {
		r.status = .Overflow
	}
	return r
}

// ---------------------------------------------------------------------------
// Layout driver

@(private)
current_stamp :: proc(v: ^View) -> Layout_Stamp {
	s := bg.grid_session_state(&v.grid)
	st := Layout_Stamp {
		content_rev = v.content_rev,
		metrics_rev = v.metrics_rev,
		grid_rev    = bg.grid_revision(&v.grid),
		scale       = v.metrics.scale,
	}
	if s.active {
		st.preview_token = s.token
		st.preview_has = s.has_target
		if s.has_target {
			st.preview_target = s.target
		}
	}
	return st
}

@(private)
metrics_valid :: proc(m: View_Metrics) -> bool {
	ok :: proc(x: f32) -> bool {
		return x == x && x - x == 0
	}
	if !(ok(m.width) && ok(m.height) && ok(m.scale) && ok(m.margin) && ok(m.min_column_width) && ok(m.column_gap) && ok(m.row_gap)) {
		return false
	}
	return m.width >= 0 && m.height >= 0 && m.scale >= 0 && m.margin >= 0 && m.min_column_width > 0 && m.column_gap >= 0 && m.row_gap >= 0
}

@(private)
enter_suspend :: proc(v: ^View) {
	if !v.suspended {
		v.suspended = true
		cancel_capture(v, .Resize)
		if v.has_hover {
			v.has_hover = false
			push_effect(v, Effect{kind = .Hover_Changed})
		}
		v.tooltip_on = false
		mark(v)
	}
}

// ensure_layout republishes geometry whenever content, metrics, scale, grid revision or the
// preview target changed. It returns whether drawing and targeting are live.
@(private)
ensure_layout :: proc(v: ^View) -> bool {
	if !v.ready || !v.have_metrics {
		return false
	}
	m := v.metrics
	if !(m.width > 0 && m.height > 0 && m.scale > 0) {
		enter_suspend(v)
		v.stamp_valid = false
		return false
	}
	if v.stamp_valid && !v.suspended && current_stamp(v) == v.stamp {
		return true
	}
	if !relayout(v) {
		v.stamp_valid = false
		return false
	}
	v.suspended = false
	v.stamp = current_stamp(v)
	v.stamp_valid = true
	v.stats.layouts += 1
	mark(v)
	retarget(v) // after the new targets are live: hover follows the unchanged pointer
	return true
}

@(private)
relayout :: proc(v: ^View) -> bool {
	m := v.metrics
	window := Rect{0, 0, m.width, m.height}
	area := Rect{m.margin, m.margin, max(m.width - 2 * m.margin, 0), 0}
	th, ok := layout_toolbar(v, area, window)
	if !ok {
		return false
	}
	v.toolbar = Rect{area.x, area.y, area.w, th}
	vy := m.margin + th
	if th > 0 {
		vy += TOOLBAR_GAP
	}
	v.viewport = Rect{m.margin, vy, max(m.width - 2 * m.margin, 0), max(m.height - vy - m.margin, 0)}
	if rect_empty(v.viewport) {
		enter_suspend(v)
		return false
	}
	gm := bg.Metrics {
		x                = 0,
		y                = 0,
		width            = v.viewport.w,
		min_column_width = m.min_column_width,
		column_gap       = m.column_gap,
		row_gap          = m.row_gap,
		force_single     = m.force_single,
	}
	out := bg.grid_set_metrics(&v.grid, bg.grid_revision(&v.grid), gm)
	v.stats.grid_calls += 1
	v.last_grid = out.status
	if out.status != .Ok {
		enter_suspend(v)
		return false
	}
	reconcile_capture(v)

	_, cells, height, narrow := bg.grid_committed(&v.grid)
	ns, np, lok := layout_bank(v, cells, v.store.slots_a, v.store.pl_a)
	if !lok {
		return false
	}
	v.n_slots_a, v.n_pl_a = ns, np
	v.content_h = height
	v.narrow = narrow

	v.preview_bank = false
	pv := bg.grid_view(&v.grid)
	if pv.dragging && pv.has_target {
		ns2, np2, pok := layout_bank(v, pv.cells, v.store.slots_b, v.store.pl_b)
		if !pok {
			return false
		}
		v.n_slots_b, v.n_pl_b = ns2, np2
		v.preview_bank = true
	}

	// Scroll bound after every extent change.
	v.max_scroll = max(height - v.viewport.h, 0)
	clamped := scroll_clamp(v.scroll, height, v.viewport.h)
	if clamped != v.scroll {
		v.scroll = clamped
		push_effect(v, Effect{kind = .Scrolled, value = clamped})
	}

	// Focus order, then repair against the previous order.
	n_old := v.n_order_a
	copy(v.store.order_b[:n_old], v.store.order_a[:n_old])
	v.n_order_b = n_old
	build_order(v)
	repair_focus(v)
	v.tooltip_on = false
	return true
}

@(private)
build_order :: proc(v: ^View) {
	n := 0
	ord := v.store.order_a
	for i in 0 ..< v.n_tool {
		s := &v.store.tool[i]
		if s.interactive && s.enabled && n < len(ord) {
			ord[n] = s.key
			n += 1
		}
	}
	for pi in 0 ..< v.n_pl_a {
		pl := v.store.pl_a[pi]
		for k in 0 ..< pl.count {
			s := &v.store.slots_a[pl.first + k]
			if s.interactive && s.enabled && n < len(ord) {
				ord[n] = s.key
				n += 1
			}
		}
	}
	v.n_order_a = n
}

@(private)
order_index :: proc(ord: []Key, n: int, k: Key) -> int {
	for i in 0 ..< n {
		if ord[i] == k {
			return i
		}
	}
	return -1
}

@(private)
counterpart :: proc(k: Key) -> (Key, bool) {
	c := k
	#partial switch k.role {
	case .Chip_Remove:
		c.role = .Chip_Add
		return c, true
	case .Chip_Add:
		c.role = .Chip_Remove
		return c, true
	}
	return k, false
}

// panel_counterpart finds the restore or remove action for the same panel when the exact
// counterpart key does not exist: a hidden panel's control maps to a toolbar Chip_Add for
// that panel, and a toolbar Chip_Add maps to the toolbar Chip_Remove for the same panel.
@(private)
panel_counterpart :: proc(v: ^View, cur: Key) -> (Key, bool) {
	if !cur.has_panel {
		return {}, false
	}
	want := Role.Chip_Add
	if cur.scope == .Toolbar && cur.role == .Chip_Add {
		want = .Chip_Remove
	}
	for i in 0 ..< v.n_order_a {
		k := v.store.order_a[i]
		if k.scope == .Toolbar && k.role == want && k.has_panel && k.panel == cur.panel {
			return k, true
		}
	}
	return {}, false
}

@(private)
set_focus :: proc(v: ^View, k: Key, has: bool) {
	if v.has_focus == has && (!has || v.focus == k) {
		return
	}
	v.has_focus = has
	v.focus = k if has else Key{}
	push_effect(v, Effect{kind = .Focus_Changed, key = v.focus, flag = has})
	mark(v)
}

// repair_focus keeps a surviving focus, otherwise prefers the same panel's restore action,
// then the next surviving key in the old order, then the previous one, then the first
// enabled key, then none.
@(private)
repair_focus :: proc(v: ^View) {
	if !v.has_focus {
		return
	}
	cur := v.focus
	if order_index(v.store.order_a, v.n_order_a, cur) >= 0 {
		return
	}
	v.stats.focus_repairs += 1
	if c, ok := counterpart(cur); ok && order_index(v.store.order_a, v.n_order_a, c) >= 0 {
		set_focus(v, c, true)
		return
	}
	if c, ok := panel_counterpart(v, cur); ok {
		set_focus(v, c, true)
		return
	}
	pos := order_index(v.store.order_b, v.n_order_b, cur)
	if pos >= 0 {
		for i in pos + 1 ..< v.n_order_b {
			k := v.store.order_b[i]
			if order_index(v.store.order_a, v.n_order_a, k) >= 0 {
				set_focus(v, k, true)
				return
			}
		}
		for i := pos - 1; i >= 0; i -= 1 {
			k := v.store.order_b[i]
			if order_index(v.store.order_a, v.n_order_a, k) >= 0 {
				set_focus(v, k, true)
				return
			}
		}
	}
	if v.n_order_a > 0 {
		set_focus(v, v.store.order_a[0], true)
		return
	}
	set_focus(v, Key{}, false)
}

// ---------------------------------------------------------------------------
// Coordinates and hits

// screen = viewport origin + content - (0, scroll)
@(private)
to_content :: proc(v: ^View, x, y: f32) -> (f32, f32) {
	return x - v.viewport.x, y - v.viewport.y + v.scroll
}

@(private)
to_screen :: proc(v: ^View, r: Rect) -> Rect {
	return rect_offset(r, v.viewport.x, v.viewport.y - v.scroll)
}

Hit :: struct {
	ok:      bool,
	key:     Key,
	kind:    Slot_Kind,
	enabled: bool,
	item:    i32,
	panel:   u64, // owning panel id for panel slots
	in_panel: bool,
	rect:    Rect, // screen space
	has_desc: bool,
}

@(private)
slot_hit :: proc(v: ^View, s: ^Slot, screen: Rect) -> Hit {
	h := Hit {
		ok       = true,
		key      = s.key,
		kind     = s.kind,
		enabled  = s.enabled,
		item     = s.item,
		in_panel = s.panel >= 0,
		rect     = screen,
	}
	if s.panel >= 0 {
		h.panel = v.store.panels[s.panel].id
	}
	if s.item >= 0 {
		h.has_desc = v.store.items[s.item].description.len > 0
	}
	return h
}

// hit_test finds the topmost interactive slot under a screen point using half-open
// rectangles and reverse paint order. Inert decorations are transparent.
@(private)
hit_test :: proc(v: ^View, x, y: f32) -> Hit {
	if v.suspended || !v.stamp_valid {
		return Hit{}
	}
	if rect_contains(v.toolbar, x, y) {
		for i := v.n_tool - 1; i >= 0; i -= 1 {
			s := &v.store.tool[i]
			if s.interactive && rect_contains(s.clip, x, y) {
				return slot_hit(v, s, s.rect)
			}
		}
		return Hit{}
	}
	if !rect_contains(v.viewport, x, y) {
		return Hit{}
	}
	cx, cy := to_content(v, x, y)
	for pi := v.n_pl_a - 1; pi >= 0; pi -= 1 {
		pl := v.store.pl_a[pi]
		if !rect_contains(pl.cell, cx, cy) {
			continue
		}
		for k := pl.count - 1; k >= 0; k -= 1 {
			s := &v.store.slots_a[pl.first + k]
			if s.interactive && rect_contains(s.clip, cx, cy) {
				return slot_hit(v, s, to_screen(v, s.rect))
			}
		}
		return Hit{}
	}
	return Hit{}
}

// find_slot looks a key up in the committed layout.
@(private)
find_slot :: proc(v: ^View, k: Key) -> (s: ^Slot, ok: bool) {
	for i in 0 ..< v.n_tool {
		if v.store.tool[i].interactive && v.store.tool[i].key == k {
			return &v.store.tool[i], true
		}
	}
	for pi in 0 ..< v.n_pl_a {
		pl := v.store.pl_a[pi]
		for j in 0 ..< pl.count {
			sl := &v.store.slots_a[pl.first + j]
			if sl.interactive && sl.key == k {
				return sl, true
			}
		}
	}
	return nil, false
}

// A first-click query must not rebuild layout, advance a revision, or
// arm controls. Require the same clipped, topmost grip used by pointer_down.
view_grip_at :: proc(v: ^View, x, y: f64) -> bool {
	if v == nil || !v.ready || !v.have_metrics || v.suspended || !v.stamp_valid ||
	   v.capture.kind != .Idle || !coord_ok(x, y) || current_stamp(v) != v.stamp {
		return false
	}
	h := hit_test(v, f32(x), f32(y))
	return h.ok && h.enabled && h.kind == .Grip
}

// view_slot_rect is the screen rectangle of a live interactive key. Tests and hosts use it
// to aim synthetic events; production routing never reads it back.
view_slot_rect :: proc(v: ^View, k: Key) -> (r: Rect, ok: bool) {
	if !ensure_layout(v) {
		return {}, false
	}
	s, found := find_slot(v, k)
	if !found {
		return {}, false
	}
	if s.panel < 0 {
		return s.rect, true
	}
	return to_screen(v, s.rect), true
}

// view_clip_rect is the clipped hit area of a key in screen space (empty when clipped away).
view_clip_rect :: proc(v: ^View, k: Key) -> (r: Rect, ok: bool) {
	if !ensure_layout(v) {
		return {}, false
	}
	s, found := find_slot(v, k)
	if !found {
		return {}, false
	}
	if s.panel < 0 {
		return s.clip, true
	}
	return rect_intersect(to_screen(v, s.clip), v.viewport), true
}

// view_cell_rect is the committed content-space cell of a panel id.
view_cell_rect :: proc(v: ^View, id: u64) -> (r: Rect, ok: bool) {
	if !ensure_layout(v) {
		return {}, false
	}
	for i in 0 ..< v.n_pl_a {
		if v.store.pl_a[i].id == id {
			return v.store.pl_a[i].cell, true
		}
	}
	return {}, false
}

// retarget recomputes hover from the last pointer position (after scroll, relayout).
@(private)
retarget :: proc(v: ^View) {
	if v.capture.kind == .Pointer_Drag || v.capture.kind == .Keyboard_Drag {
		return
	}
	if !v.has_ptr {
		return
	}
	update_hover(v, v.ptr.x, v.ptr.y)
}

@(private)
update_hover :: proc(v: ^View, x, y: f32) {
	h := hit_test(v, x, y)
	if h.ok && h.enabled {
		if !v.has_hover || v.hover != h.key {
			v.has_hover = true
			v.hover = h.key
			v.tooltip_on = h.has_desc
			push_effect(v, Effect{kind = .Hover_Changed, key = h.key, flag = true})
			mark(v)
		}
		return
	}
	if v.has_hover {
		v.has_hover = false
		v.hover = Key{}
		v.tooltip_on = false
		push_effect(v, Effect{kind = .Hover_Changed})
		mark(v)
	}
}

// ---------------------------------------------------------------------------
// Capture

@(private)
release_grid_session :: proc(v: ^View, c: Capture) {
	tok, _, active := bg.grid_session(&v.grid)
	if active && tok == c.token {
		st := bg.grid_cancel(&v.grid, c.rev, tok)
		v.stats.grid_calls += 1
		v.last_grid = st
	}
}

// cancel_capture ends whatever owns capture. A drag also releases its still-current grid
// session explicitly.
@(private)
cancel_capture :: proc(v: ^View, reason: Cancel_Reason) {
	c := v.capture
	switch c.kind {
	case .Idle:
		return
	case .Armed:
		v.capture = {}
	case .Pointer_Drag, .Keyboard_Drag:
		release_grid_session(v, c)
		mod := bg.Modality.Pointer if c.kind == .Pointer_Drag else bg.Modality.Keyboard
		push_effect(v, Effect{kind = .Drag_Cancelled, key = c.key, id = c.dragged, modality = mod, reason = reason})
		v.capture = {}
	}
	v.stats.cancels += 1
	mark(v)
}

// reconcile_capture drops a drag whose grid session the grid already retired (any changed
// edit retires it) without calling grid_cancel on a stale owner.
@(private)
reconcile_capture :: proc(v: ^View) {
	c := v.capture
	if c.kind != .Pointer_Drag && c.kind != .Keyboard_Drag {
		return
	}
	tok, _, active := bg.grid_session(&v.grid)
	if active && tok == c.token {
		return
	}
	mod := bg.Modality.Pointer if c.kind == .Pointer_Drag else bg.Modality.Keyboard
	push_effect(v, Effect{kind = .Drag_Cancelled, key = c.key, id = c.dragged, modality = mod, reason = .Content_Changed})
	v.capture = {}
	v.stats.cancels += 1
	mark(v)
}

@(private)
next_capture_seq :: proc(v: ^View) -> (u64, bool) {
	if v.capture_seq == max(u64) {
		return 0, false
	}
	v.capture_seq += 1
	return v.capture_seq, true
}

// ---------------------------------------------------------------------------
// Activation

@(private)
fire :: proc(v: ^View, key: Key, kind: Slot_Kind, item: i32) {
	owner := key.local
	if it := view_item(v, item); it != nil && it.has_target {
		owner = it.target
	}
	#partial switch kind {
	case .Hide:
		push_effect(v, Effect{kind = .Hide_Panel, key = key, id = key.panel})
	case .Chip_Remove:
		push_effect(v, Effect{kind = .Chip_Remove, key = key, id = owner})
	case .Add_Chip:
		push_effect(v, Effect{kind = .Chip_Add, key = key, id = owner})
	case .Grip:
		// Activation of a grip is a drag, never a plain effect.
	case:
		flag := false
		if it := view_item(v, item); it != nil {
			flag = !it.selected
			if kind == .Sidebar_Toggle {
				flag = !it.collapsed
			}
		}
		push_effect(v, Effect{kind = .Activated, key = key, id = key.local, flag = flag})
	}
	mark(v)
}

// ---------------------------------------------------------------------------
// Public entry points

// view_resize publishes window metrics. A changed viewport or scale cancels capture before
// anything else is dispatched.
view_resize :: proc(v: ^View, m: View_Metrics) -> Result {
	if v == nil || !v.ready {
		return Result{status = .Not_Ready}
	}
	begin_dispatch(v)
	if !metrics_valid(m) {
		return Result{status = .Invalid_Input, effects = v.effects[:0]}
	}
	if v.have_metrics && v.metrics == m {
		return finish(v, false)
	}
	cancel_capture(v, .Resize)
	v.metrics = m
	v.have_metrics = true
	v.metrics_rev += 1
	v.stamp_valid = false
	v.tooltip_on = false
	mark(v)
	ensure_layout(v)
	return finish(v, false)
}

// view_set_visible edits panel visibility through the grid. A changed edit retires any grid
// session; the capture follows through reconcile_capture.
view_set_visible :: proc(v: ^View, id: u64, visible: bool) -> Result {
	if v == nil || !v.ready {
		return Result{status = .Not_Ready}
	}
	begin_dispatch(v)
	ensure_layout(v)
	out := bg.grid_set_visible(&v.grid, bg.grid_revision(&v.grid), id, visible)
	v.stats.grid_calls += 1
	v.last_grid = out.status
	v.last_changed = out.changed
	if out.status != .Ok {
		r := finish(v, false)
		r.status = .Grid_Failed
		return r
	}
	if out.changed {
		reconcile_capture(v)
		v.stamp_valid = false
		mark(v)
		ensure_layout(v)
	}
	return finish(v, true)
}

// view_cancel is the close and blur path: it releases capture and hover and dismisses the
// tooltip. The reason is carried by the cancel effect.
view_cancel :: proc(v: ^View, reason: Cancel_Reason) -> Result {
	if v == nil || !v.ready {
		return Result{status = .Not_Ready}
	}
	begin_dispatch(v)
	ensure_layout(v)
	cancel_capture(v, reason)
	if v.has_hover {
		v.has_hover = false
		v.hover = Key{}
		push_effect(v, Effect{kind = .Hover_Changed})
	}
	v.tooltip_on = false
	v.has_ptr = false
	mark(v)
	return finish(v, true)
}

view_route :: proc(v: ^View, ev: Event) -> Result {
	if v == nil || !v.ready {
		return Result{status = .Not_Ready}
	}
	begin_dispatch(v)
	v.stats.events += 1
	ensure_layout(v)
	switch e in ev {
	case Pointer_Event:
		return route_pointer(v, e)
	case Scroll_Event:
		return route_scroll(v, e)
	case Key_Event:
		return route_key(v, e)
	case Focus_Event:
		if !e.active {
			cancel_capture(v, .Focus_Lost)
			v.has_ptr = false
			if v.has_hover {
				v.has_hover = false
				v.hover = Key{}
				push_effect(v, Effect{kind = .Hover_Changed})
			}
			v.tooltip_on = false
			mark(v)
		}
		return finish(v, false)
	case Cancel_Event:
		cancel_capture(v, .Closed)
		if v.has_hover {
			v.has_hover = false
			v.hover = Key{}
			push_effect(v, Effect{kind = .Hover_Changed})
		}
		v.tooltip_on = false
		v.has_ptr = false
		mark(v)
		return finish(v, true)
	}
	return finish(v, false)
}

@(private)
coord_ok :: proc(x, y: f64) -> bool {
	return x == x && y == y && abs(x) <= MAX_COORD && abs(y) <= MAX_COORD
}

@(private)
route_pointer :: proc(v: ^View, e: Pointer_Event) -> Result {
	if !coord_ok(e.x, e.y) {
		r := finish(v, false)
		r.status = .Invalid_Input
		return r
	}
	if v.suspended {
		return finish(v, false)
	}
	x, y := f32(e.x), f32(e.y)
	switch e.kind {
	case .Enter, .Move:
		v.ptr = {x, y}
		v.has_ptr = true
		#partial switch v.capture.kind {
		case .Armed:
			// A move without the button ends a press that never saw its release.
			v.capture = {}
			mark(v)
		case .Pointer_Drag:
			cancel_capture(v, .Released_Outside)
		// Retire the preview and its stale hover in this dispatch. A later query
		// must not silently change the target before the next input arrives.
		if ensure_layout(v) {
			update_hover(v, x, y)
		}
		case .Keyboard_Drag:
			return finish(v, false)
		}
		update_hover(v, x, y)
		return finish(v, false)
	case .Leave:
		v.has_ptr = false
		if v.has_hover {
			v.has_hover = false
			v.hover = Key{}
			push_effect(v, Effect{kind = .Hover_Changed})
			mark(v)
		}
		if v.tooltip_on {
			v.tooltip_on = false
			mark(v)
		}
		return finish(v, false)
	case .Down:
		v.ptr = {x, y}
		v.has_ptr = true
		return pointer_down(v, x, y)
	case .Drag:
		v.ptr = {x, y}
		v.has_ptr = true
		return pointer_drag(v, x, y)
	case .Up:
		v.ptr = {x, y}
		v.has_ptr = true
		return pointer_up(v, x, y)
	}
	return finish(v, false)
}

@(private)
pointer_down :: proc(v: ^View, x, y: f32) -> Result {
	if v.capture.kind != .Idle {
		return finish(v, v.capture.kind != .Keyboard_Drag) // ignore nested starts
	}
	h := hit_test(v, x, y)
	if !h.ok {
		return finish(v, false)
	}
	if v.tooltip_on {
		v.tooltip_on = false
		mark(v)
	}
	if !h.enabled {
		return finish(v, true) // disabled dominates and absorbs the press
	}
	v.focus_visible = false
	set_focus(v, h.key, true)
	seq, ok := next_capture_seq(v)
	if !ok {
		r := finish(v, true)
		r.status = .Exhausted
		return r
	}
	if h.kind != .Grip {
		v.capture = Capture{kind = .Armed, key = h.key, seq = seq}
		mark(v)
		return finish(v, true)
	}
	cx, cy := to_content(v, x, y)
	begin_rev := bg.grid_revision(&v.grid)
	tok, st := bg.grid_begin_pointer(&v.grid, begin_rev, cx, cy)
	v.stats.grid_calls += 1
	v.last_grid = st
	if st != .Ok {
		r := finish(v, true)
		if st == .Exhausted {
			r.status = .Exhausted
		}
		return r
	}
	v.capture = Capture {
		kind    = .Pointer_Drag,
		key     = h.key,
		token   = tok,
		dragged = h.panel,
		point   = {x, y},
		seq     = seq,
		rev     = begin_rev,
	}
	push_effect(v, Effect{kind = .Drag_Started, key = h.key, id = h.panel, modality = .Pointer})
	mark(v)
	return finish(v, true)
}

@(private)
pointer_drag :: proc(v: ^View, x, y: f32) -> Result {
	c := v.capture
	#partial switch c.kind {
	case .Armed:
		return finish(v, true)
	case .Pointer_Drag:
		px, py: f32
		if rect_contains(v.viewport, x, y) {
			px, py = to_content(v, x, y)
		} else {
			// A finite point outside the viewport is a guaranteed grid miss: the grid sees a
			// point left of every row, while the chip keeps following the real pointer.
			px, py = bg.grid_metrics(&v.grid).x - 1, bg.grid_metrics(&v.grid).y - 1
		}
		_, st := bg.grid_move_pointer(&v.grid, c.rev, c.token, px, py)
		v.stats.grid_calls += 1
		v.last_grid = st
		if st != .Ok {
			rejected := st
			cancel_capture(v, .Grid_Rejected)
			ensure_layout(v)
			v.last_grid = rejected
			return finish(v, true)
		}
		v.capture.point = {x, y}
		mark(v)
		ensure_layout(v)
		return finish(v, true)
	case .Keyboard_Drag:
		return finish(v, false)
	}
	return finish(v, false)
}

@(private)
pointer_up :: proc(v: ^View, x, y: f32) -> Result {
	c := v.capture
	#partial switch c.kind {
	case .Armed:
		v.capture = {}
		mark(v)
		h := hit_test(v, x, y)
		if h.ok && h.enabled && h.key == c.key {
			fire(v, h.key, h.kind, h.item)
		}
		update_hover(v, x, y)
		return finish(v, true)
	case .Pointer_Drag:
		return finish_pointer_drag(v, x, y)
	}
	// Duplicate or unmatched up: no action.
	return finish(v, false)
}

@(private)
finish_pointer_drag :: proc(v: ^View, x, y: f32) -> Result {
	c := v.capture
	if !rect_contains(v.viewport, x, y) {
		cancel_capture(v, .Released_Outside)
		// Retire the preview and its stale hover in this dispatch. A later query
		// must not silently change the target before the next input arrives.
		if ensure_layout(v) {
			update_hover(v, x, y)
		}
		return finish(v, true)
	}
	cx, cy := to_content(v, x, y)
	out := bg.grid_commit_pointer(&v.grid, c.rev, c.token, cx, cy)
	v.stats.grid_calls += 1
	v.last_grid = out.status
	v.last_changed = out.changed
	switch out.status {
	case .Ok:
		v.capture = {}
		push_effect(v, Effect{kind = .Drag_Committed, key = c.key, id = c.dragged, flag = out.changed, modality = .Pointer})
		mark(v)
		ensure_layout(v)
		return finish(v, true)
	case .No_Target:
		cancel_capture(v, .No_Target)
		ensure_layout(v)
		v.last_grid = .No_Target
		return finish(v, true)
	case .Idle, .Busy, .Not_Hit, .Unknown_Id, .Hidden_Id, .Same_Id, .Stale_Revision, .Stale_Token, .Wrong_Mode, .Invalid_Input, .Capacity, .Exhausted, .Invalid_Geometry:
		// A failed terminal event: clean up only the still-current capture, and keep the
		// grid's rejection visible as the result status.
		rejected := out.status
		cancel_capture(v, .Grid_Rejected)
		ensure_layout(v)
		v.last_grid = rejected
		return finish(v, true)
	}
	return finish(v, true)
}

@(private)
route_scroll :: proc(v: ^View, e: Scroll_Event) -> Result {
	if !coord_ok(e.x, e.y) || !coord_ok(e.dx, e.dy) {
		r := finish(v, false)
		r.status = .Invalid_Input
		return r
	}
	if v.suspended {
		return finish(v, false)
	}
	if !rect_contains(v.viewport, f32(e.x), f32(e.y)) {
		return finish(v, false)
	}
	if v.capture.kind != .Idle {
		cancel_capture(v, .Wheel)
		ensure_layout(v)
	}
	if v.tooltip_on {
		// Any wheel input over the viewport dismisses the tooltip, even when clamped.
		v.tooltip_on = false
		mark(v)
	}
	delta := f32(e.dy)
	if !e.precise {
		delta *= SCROLL_LINE
	}
	set_scroll(v, v.scroll - delta)
	return finish(v, true)
}

@(private)
set_scroll :: proc(v: ^View, want: f32) {
	next := scroll_clamp(want, v.content_h, v.viewport.h)
	if next == v.scroll {
		return
	}
	v.scroll = next
	v.tooltip_on = false
	push_effect(v, Effect{kind = .Scrolled, value = next})
	mark(v)
	retarget(v)
}

// view_scroll_to sets the scroll offset (clamped), for hosts and tests.
view_scroll_to :: proc(v: ^View, offset: f32) -> Result {
	if v == nil || !v.ready {
		return Result{status = .Not_Ready}
	}
	begin_dispatch(v)
	ensure_layout(v)
	if !finite_f(offset) {
		r := finish(v, false)
		r.status = .Invalid_Input
		return r
	}
	set_scroll(v, offset)
	return finish(v, true)
}

@(private)
reveal_rect :: proc(v: ^View, r: Rect) {
	want := v.scroll
	if r.y < want {
		want = r.y
	} else if r.y + r.h > want + v.viewport.h {
		want = r.y + r.h - v.viewport.h
	}
	set_scroll(v, want)
}

// ---------------------------------------------------------------------------
// Keyboard

@(private)
route_key :: proc(v: ^View, e: Key_Event) -> Result {
	if !e.down || v.suspended {
		return finish(v, false)
	}
	drag := v.capture.kind == .Keyboard_Drag || v.capture.kind == .Pointer_Drag
	switch e.code {
	case .Other:
		return finish(v, false)
	case .Tab:
		if drag {
			return finish(v, true) // block focus traversal during a drag
		}
		return key_tab(v, e.shift)
	case .Escape:
		#partial switch v.capture.kind {
		case .Keyboard_Drag, .Pointer_Drag:
			cancel_capture(v, .Escape)
			ensure_layout(v)
			return finish(v, true)
		case .Armed:
			v.capture = {}
			mark(v)
			return finish(v, true)
		}
		return finish(v, false)
	case .Space, .Return:
		if e.is_repeat {
			return finish(v, v.has_focus || v.capture.kind == .Keyboard_Drag)
		}
		if v.capture.kind == .Keyboard_Drag {
			return key_commit(v)
		}
		if v.capture.kind != .Idle {
			return finish(v, true)
		}
		return key_activate(v)
	case .Up, .Down, .Left, .Right:
		if v.capture.kind == .Keyboard_Drag {
			return key_navigate(v, e.code)
		}
		return finish(v, false)
	}
	return finish(v, false)
}

@(private)
key_tab :: proc(v: ^View, back: bool) -> Result {
	n := v.n_order_a
	if n == 0 {
		return finish(v, false)
	}
	i := -1
	if v.has_focus {
		i = order_index(v.store.order_a, n, v.focus)
	}
	next: int
	if i < 0 {
		next = n - 1 if back else 0
	} else if back {
		next = (i - 1 + n) % n
	} else {
		next = (i + 1) % n
	}
	v.focus_visible = true
	k := v.store.order_a[next]
	set_focus(v, k, true)
	if s, ok := find_slot(v, k); ok && s.panel >= 0 {
		reveal_rect(v, s.rect)
	}
	mark(v)
	return finish(v, true)
}

@(private)
key_activate :: proc(v: ^View) -> Result {
	if !v.has_focus {
		return finish(v, false)
	}
	s, ok := find_slot(v, v.focus)
	if !ok || !s.enabled {
		return finish(v, false)
	}
	if s.kind == .Grip {
		return key_begin_drag(v, s)
	}
	h := slot_hit(v, s, s.rect)
	fire(v, h.key, h.kind, h.item)
	return finish(v, true)
}

@(private)
key_begin_drag :: proc(v: ^View, s: ^Slot) -> Result {
	id := v.store.panels[s.panel].id
	seq, ok := next_capture_seq(v)
	if !ok {
		r := finish(v, true)
		r.status = .Exhausted
		return r
	}
	begin_rev := bg.grid_revision(&v.grid)
	tok, st := bg.grid_begin_keyboard(&v.grid, begin_rev, id)
	v.stats.grid_calls += 1
	v.last_grid = st
	if st != .Ok {
		r := finish(v, true)
		if st == .Exhausted {
			r.status = .Exhausted
		}
		return r
	}
	v.capture = Capture {
		kind    = .Keyboard_Drag,
		key     = s.key,
		token   = tok,
		dragged = id,
		seq     = seq,
		rev     = begin_rev,
	}
	push_effect(v, Effect{kind = .Drag_Started, key = s.key, id = id, modality = .Keyboard})
	mark(v)
	return finish(v, true)
}

@(private)
direction_of :: proc(c: Key_Code) -> bg.Direction {
	#partial switch c {
	case .Up:
		return .Up
	case .Left:
		return .Left
	case .Right:
		return .Right
	}
	return .Down
}

@(private)
key_navigate :: proc(v: ^View, code: Key_Code) -> Result {
	c := v.capture
	n := v.n_pl_a
	if n <= 1 {
		return finish(v, true) // no candidate: stay cancellable
	}
	cur := c.anchor if c.has_anchor else c.dragged
	pos := -1
	for i in 0 ..< n {
		if v.store.pl_a[i].id == cur {
			pos = i
			break
		}
	}
	if pos < 0 {
		for i in 0 ..< n {
			if v.store.pl_a[i].id == c.dragged {
				pos = i
				break
			}
		}
	}
	if pos < 0 {
		return finish(v, true)
	}
	step := 1
	if code == .Up || code == .Left {
		step = -1
	}
	cand: u64
	found := false
	p := pos
	for _ in 0 ..< n {
		p = (p + step + n) % n
		if v.store.pl_a[p].id != c.dragged {
			cand = v.store.pl_a[p].id
			found = true
			break
		}
	}
	if !found {
		return finish(v, true)
	}
	st := bg.grid_move_keyboard(&v.grid, c.rev, c.token, cand, direction_of(code))
	v.stats.grid_calls += 1
	v.last_grid = st
	if st != .Ok {
		return finish(v, true)
	}
	v.capture.anchor = cand
	v.capture.has_anchor = true
	set_focus(v, c.key, true) // focus stays on the dragged key
	ensure_layout(v)
	reveal_rect(v, v.store.pl_a[p].cell)
	mark(v)
	return finish(v, true)
}

@(private)
key_commit :: proc(v: ^View) -> Result {
	c := v.capture
	out := bg.grid_commit_keyboard(&v.grid, c.rev, c.token)
	v.stats.grid_calls += 1
	v.last_grid = out.status
	v.last_changed = out.changed
	#partial switch out.status {
	case .Ok:
		v.capture = {}
		push_effect(v, Effect{kind = .Drag_Committed, key = c.key, id = c.dragged, flag = out.changed, modality = .Keyboard})
		mark(v)
		ensure_layout(v)
		return finish(v, true)
	case .No_Target:
		return finish(v, true) // stays cancellable
	}
	rejected := out.status
	cancel_capture(v, .Grid_Rejected)
	ensure_layout(v)
	v.last_grid = rejected
	return finish(v, true)
}

// ---------------------------------------------------------------------------
// Snapshot and tooltip

// view_tooltip computes the hover description box, kept inside the window.
view_tooltip :: proc(v: ^View) -> Tooltip {
	if !v.tooltip_on || !v.has_hover || v.suspended {
		return Tooltip{}
	}
	s, ok := find_slot(v, v.hover)
	if !ok || s.item < 0 {
		return Tooltip{}
	}
	it := &v.store.items[s.item]
	if it.description.len == 0 {
		return Tooltip{}
	}
	desc := view_str(v, it.description)
	m := v.metrics
	sr := s.rect
	if s.panel >= 0 {
		sr = to_screen(v, s.rect)
	}
	at, placed := popup.place(
		{f64(sr.x), f64(sr.y), f64(sr.w), f64(sr.h)},
		{f64(text_width(v, desc, .Xs)) + 16 + 2, 26},
		{0, 0, f64(m.width), f64(m.height)},
		{side = .Below, flip = .Always, gap = 4},
	)
	if !placed {
		return Tooltip{}
	}
	r := at.rect
	return Tooltip{active = true, rect = {f32(r.x), f32(r.y), f32(r.w), f32(r.h)}, text = it.description, key = v.hover}
}

// view_snapshot revalidates layout and returns the read-only picture the painter draws.
// The slices borrow view storage until the next successful mutation.
view_snapshot :: proc(v: ^View) -> (snap: Snapshot, ok: bool) {
	if v == nil || !v.ready {
		return {}, false
	}
	live := ensure_layout(v)
	snap.theme = v.theme
	snap.icon_theme = v.icons
	snap.metrics = v.metrics
	snap.suspended = !live
	if !live {
		return snap, false
	}
	snap.viewport = v.viewport
	snap.toolbar = v.toolbar
	snap.scroll = v.scroll
	snap.max_scroll = v.max_scroll
	snap.origin = {v.viewport.x, v.viewport.y - v.scroll}
	snap.tool_slots = v.store.tool[:v.n_tool]
	if v.preview_bank {
		snap.panels = v.store.pl_b[:v.n_pl_b]
		snap.slots = v.store.slots_b[:v.n_slots_b]
	} else {
		snap.panels = v.store.pl_a[:v.n_pl_a]
		snap.slots = v.store.slots_a[:v.n_slots_a]
	}
	gs := bg.grid_session_state(&v.grid)
	if gs.active && v.capture.kind != .Idle {
		snap.dragging = true
		snap.dragged = gs.dragged
		snap.modality = gs.modality
		snap.has_target = gs.has_target
		if gs.modality == .Pointer && v.capture.kind == .Pointer_Drag {
			// The chip follows the real pointer, not the grid's forced-miss point.
			snap.has_ghost = true
			snap.ghost = Rect{v.capture.point.x - gs.grab.x, v.capture.point.y - gs.grab.y, gs.size.x, gs.size.y}
		}
	}
	snap.focus = v.focus
	snap.has_focus = v.has_focus
	snap.focus_visible = v.focus_visible
	snap.hover = v.hover
	snap.has_hover = v.has_hover
	if v.capture.kind == .Armed {
		snap.pressed = v.capture.key
		snap.has_pressed = true
	}
	if v.has_hover {
		if hs, found := find_slot(v, v.hover); found && hs.interactive && hs.enabled {
			snap.pointer_cursor = true
		}
	}
	snap.tooltip = view_tooltip(v)
	snap.spinner_phase = v.spinner_phase
	snap.grid_revision = bg.grid_revision(&v.grid)
	snap.narrow = v.narrow
	snap.height = v.content_h
	snap.stamp = v.visual_rev + v.content_rev * 1_000_003 + v.metrics_rev * 9_999_991
	return snap, true
}
