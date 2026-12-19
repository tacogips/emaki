package emaki_workspace_decision

// Portable decision core: an exact Odin rendering of workspace.qnt (and the
// Workspace.lean ledger/lookup definitions). No platform, file or device
// state lives here. Production (workspace_host) and replay both call apply;
// neither copies expected state into it.

import "core:math"

Pane :: struct {
	key:     u64,
	tier:    int, // 0 offscreen, 1 overscan, 2 active
	live:    bool,
	x, y:    u64, // ticket serials, zero is free
	issued:  u64,
	retired: u64,
	freed:   bool,
	x_inc, y_inc: u64,
	permitted, ime_pinned, bridge_gone: bool,
}

State :: struct {
	panes:    []Pane, // caller-provided fixed storage
	selected: u64,
	active:   bool,
	held:     u64,
	token, offered, offer_token, last_token: u64,
	press, last_press, interval: u64,
	terminated, stopped: bool,
	authorization, callback_borrow: Authority,
	queue: [65]Terminal,
	count: int,
}

Op :: enum u8 {
	Tier,
	Window,
	Resize,
	Cancel,
	Draw,
	Close,
	Finish,
	Down,
	Move,
	Up,
	Key,
	Select,
}

Input :: struct {
	op:  Op,
	id:  u64, // pane key; 0 is absence, never a pane
	arg: int, // tier 0..2, window active bit, draw clip bit, finish serial
}

Effects :: struct {
	mount, unmount, delivered, cancel, blur, gain, pin, release: u64,
	done:                                                       int,
}

QUIET :: Effects{}

Row :: struct {
	key:   u64,
	title: string,
}

// lookup_first/member/present: first exact (nonempty) title wins.
lookup :: proc(title: string, rows: []Row) -> u64 {
	if len(title) == 0 {
		return 0
	}
	for r in rows {
		if r.key != 0 && r.title == title {
			return r.key
		}
	}
	return 0
}

// choose_live / missing_first: exact hit, else the first live row, else 0.
choose :: proc(title: string, rows: []Row) -> u64 {
	if hit := lookup(title, rows); hit != 0 {
		return hit
	}
	for row in rows {
		if row.key != 0 {
			return row.key
		}
	}
	return 0
}

init :: proc(panes: []Pane, keys: []u64, selected: u64) -> State {
	for &p, i in panes {
		p = Pane{key = keys[i], live = true}
	}
	return State{panes = panes, selected = selected, active = true, interval = 1}
}

// snapshot is a value copy for replay comparison.
snapshot :: proc(s: ^State) -> State {
	out := s^
	if s.panes != nil {
		out.panes = make([]Pane, len(s.panes))
		copy(out.panes, s.panes)
	}
	return out
}

find :: proc(s: ^State, key: u64) -> int {
	if key == 0 {
		return -1
	}
	for p, i in s.panes {
		if p.key == key {
			return i
		}
	}
	return -1
}

known :: proc(s: ^State, key: u64) -> bool {
	return find(s, key) >= 0
}

live :: proc(s: ^State, key: u64) -> bool {
	i := find(s, key)
	return i >= 0 && s.panes[i].live
}

mounted :: proc(s: ^State, key: u64) -> bool {
	i := find(s, key)
	return i >= 0 && s.panes[i].live && s.panes[i].tier > 0
}

focus :: proc(s: ^State) -> u64 {
	if s.active && mounted(s, s.selected) {
		return s.selected
	}
	return 0
}

debt :: proc(p: Pane) -> int {
	n := 0
	if p.x != 0 {
		n += 1
	}
	if p.y != 0 {
		n += 1
	}
	return n
}

pane_of :: proc(s: ^State, key: u64) -> Pane {
	i := find(s, key)
	if i < 0 {
		// Mirrors the model for absent keys: a stable zero row, equal before
		// and after any transition that cannot target it.
		return Pane{}
	}
	return s.panes[i]
}

@(private)
change :: proc(p: Pane, o: Op, n: int) -> Pane {
	a := p
	if o == .Finish && n > 0 && u64(n) == p.x {
		a.x = 0
		a.retired += 1
	} else if o == .Finish && n > 0 && u64(n) == p.y {
		a.y = 0
		a.retired += 1
	} else if !p.live {
		a = p
	} else {
		switch o {
		case .Close:
			a.live = false
			a.tier = 0
		case .Tier:
			a.tier = n
		case .Draw:
			// Finish carries a signed int, so every issued serial must fit it.
			// Zero is reserved for an empty cell.
			if p.issued >= u64(~uint(0) >> 1) {
				break
			}
			if n == 1 && p.tier > 0 && p.x == 0 {
				a.x = p.issued + 1
				a.issued += 1
			} else if n == 1 && p.tier > 0 && p.y == 0 {
				a.y = p.issued + 1
				a.issued += 1
			}
		case .Finish:
		case .Window, .Resize, .Cancel, .Down, .Move, .Up, .Key, .Select:
		}
	}
	a.freed = !a.live && debt(a) == 0
	return a
}

// apply is the one transition shared by production and replay. It mutates
// st in place and returns the effects the model derives from (prior, next).
apply_short :: proc(st: ^State, inp: Input) -> Effects {
	o, i, n := inp.op, inp.id, inp.arg
	if o == .Tier && (n < 0 || n > 2) {
		return QUIET
	}
	// Prior values the effects read, captured by value: no allocation.
	p := pane_of(st, i)
	is_known := find(st, i) >= 0
	prior_live := live(st, i)
	prior_mounted := mounted(st, i)
	prior_focus := focus(st)
	prior_held := st.held
	prior_active := st.active
	prior_selected := st.selected

	// advance
	idx := find(st, i)
	if idx >= 0 {
		st.panes[idx] = change(st.panes[idx], o, n)
	}
	if o == .Select && prior_live {
		st.selected = i
	} else if o == .Close && i == prior_selected && prior_live {
		st.selected = 0
	}
	if o == .Window {
		st.active = n == 1
	}
	if o == .Down && prior_active && prior_held == 0 && prior_mounted {
		st.held = i
	} else if !st.active || !mounted(st, prior_held) || o == .Resize || o == .Cancel || (o == .Up && i == prior_held) {
		st.held = 0
	}

	// effects(prior, st)
	q := pane_of(st, i)
	key_ok := is_known && o == .Key && prior_focus == i
	drag_ok := is_known && (o == .Move || o == .Up) && prior_held == i
	down_ok := is_known && o == .Down && prior_held == 0 && st.held == i
	fx: Effects
	if !prior_mounted && mounted(st, i) {
		fx.mount = i
	}
	if prior_mounted && !mounted(st, i) {
		fx.unmount = i
	}
	if key_ok || drag_ok || down_ok {
		fx.delivered = i
	}
	if prior_held != st.held && o != .Up {
		fx.cancel = prior_held
	}
	if prior_focus != focus(st) {
		fx.blur = prior_focus
		fx.gain = focus(st)
	}
	if p.issued != q.issued {
		fx.pin = q.issued
	}
	if q.retired > p.retired {
		fx.done = 1
	}
	if q.freed && !p.freed {
		fx.release = i
	}
	return fx
}

// ---- shared pane geometry (pure) -------------------------------------------

Rect :: struct {
	x, y, w, h: f64,
}

finite :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

rect_empty :: proc(r: Rect) -> bool {
	return !(r.w > 0) || !(r.h > 0)
}

rect_intersect :: proc(a, b: Rect) -> Rect {
	l := max(a.x, b.x)
	t := max(a.y, b.y)
	r := min(a.x + a.w, b.x + b.w)
	bt := min(a.y + a.h, b.y + b.h)
	if !(l < r) || !(t < bt) {
		return Rect{}
	}
	return Rect{l, t, r - l, bt - t}
}

// pane_bands splits a placement into chrome, optional Vim status and body.
// chrome height c = min(24,h); status b = min(25,h-c) for Code with Vim.
pane_bands :: proc(bounds: Rect, vim_status: bool) -> (chrome, status, body: Rect) {
	c := min(24.0, bounds.h)
	if !(c > 0) {
		c = 0
	}
	chrome = Rect{bounds.x, bounds.y, bounds.w, c}
	b: f64
	if vim_status {
		b = min(25.0, bounds.h - c)
		if !(b > 0) {
			b = 0
		}
	}
	status = Rect{bounds.x, bounds.y + bounds.h - b, bounds.w, b}
	body = Rect{bounds.x, bounds.y + c, bounds.w, bounds.h - c - b}
	return
}

// metrics_bounds_ok enforces the workspace-level window metrics contract
// beyond strip_window.metrics_ok.
metrics_bounds_ok :: proc(logical_w, logical_h, scale_nominal: f64, pixel_w, pixel_h: int, scale: [2]f64) -> bool {
	if pixel_w <= 0 || pixel_w > 16384 || pixel_h <= 0 || pixel_h > 16384 {
		return false
	}
	for v in ([4]f64{logical_w, logical_h, scale_nominal, scale[0]}) {
		if !finite(v) {
			return false
		}
	}
	if !finite(scale[1]) {
		return false
	}
	if logical_w < 1 || logical_w > 16384 || logical_h < 1 || logical_h > 16384 {
		return false
	}
	if scale_nominal < 0.25 || scale_nominal > 8 || scale[0] < 0.25 || scale[0] > 8 || scale[1] < 0.25 || scale[1] > 8 {
		return false
	}
	return true
}

DRAW_ZOOM_MIN :: 0.2
DRAW_ZOOM_MAX :: 4.0
DIAGRAM_ZOOM_MIN :: 0.05
DIAGRAM_ZOOM_MAX :: 16.0

clamp_zoom :: proc(z, lo, hi: f64) -> (f64, bool) {
	if !finite(z) {
		return lo, false
	}
	return clamp(z, lo, hi), true
}
