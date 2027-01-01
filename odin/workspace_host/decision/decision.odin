package emaki_workspace_decision

// Portable decision core: an exact Odin rendering of workspace.qnt (and the
// Workspace.lean ledger/lookup definitions). No platform, file or device
// state lives here. Production (workspace_host) and replay both call apply;
// neither copies expected state into it.

import controls "../../controls"
import "core:math"
import ui "../../../vendor/gekko/ui"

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

// Half-open overlap; the zero rectangle when it is empty.
rect_intersect :: proc(a, b: Rect) -> Rect {
	r, _ := ui.area_intersect(a, b)
	return r
}

// pane_bands splits a placement into chrome, optional Vim status and body.
// chrome height c = min(24,h); status b = min(25,h-c) for Code with Vim.
pane_bands :: proc(bounds: Rect, vim_status: bool) -> (chrome, status, body: Rect) {
	c := min(controls.COMPACT_ROW_H, bounds.h)
	if !(c > 0) {
		c = 0
	}
	chrome = Rect{bounds.x, bounds.y, bounds.w, c}
	b: f64
	if vim_status {
		b = min(controls.VIM_STATUS_H, bounds.h - c)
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
