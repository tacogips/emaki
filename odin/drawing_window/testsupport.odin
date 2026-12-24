#+build darwin
package emaki_drawing_window

// Construction helpers for headless hosts, shared by the package tests and the replay
// driver. A headless host runs the production hooks, lifecycle and document owners with no
// AppKit window and no Metal resources.

import window "../../vendor/gekko/window"

HEADLESS_METRICS :: window.Metrics {
	width    = 1100,
	height   = 720,
	scale    = 1,
	pixel_w  = 1100,
	pixel_h  = 720,
	revision = 1,
}

// A fresh Host with no owners. The caller opens a document and later calls host_free.
host_make :: proc(kind: Kind, read_only: bool) -> ^Host {
	h := new(Host)
	h.ctx = context
	h.allocator = context.allocator
	h.kind = kind
	h.headless = true
	h.quiet = true
	h.read_only = read_only
	h.fs.dirfd = -1
	return h
}

// A headless demo host with valid metrics delivered through the resize hook.
host_make_demo :: proc(read_only: bool) -> (h: ^Host, ok: bool) {
	h = host_make(.Demo, read_only)
	if !host_open_demo(h) {
		host_free(h)
		return nil, false
	}
	host_resize(nil, h, HEADLESS_METRICS)
	return h, true
}

// A headless file host over an existing path with valid metrics.
host_make_file :: proc(path: string, read_only: bool) -> (h: ^Host, ok: bool) {
	h = host_make(.File, read_only)
	if !host_open_path(h, path) {
		host_free(h)
		return nil, false
	}
	host_resize(nil, h, HEADLESS_METRICS)
	return h, true
}

host_free :: proc(h: ^Host) {
	host_destroy(h)
	free(h, h.allocator)
}

// One synthetic primary pointer event at logical window coordinates, through the production
// pointer hook.
pointer :: proc(h: ^Host, kind: window.Pointer_Kind, x, y: f64) {
	host_pointer(nil, h, window.Pointer{kind = kind, x = x, y = y})
}

press_ctl :: proc(h: ^Host, ctl: Ctl) {
	x, y := cell_center(h.layout.cells[ctl])
	pointer(h, .Down, x, y)
	pointer(h, .Up, x, y)
}

// A key through the production key hook.
key :: proc(h: ^Host, code: u16, mods: window.Modifiers = {}, kind: window.Key_Kind = .Down) -> bool {
	return host_key(nil, h, window.Key{kind = kind, key_code = code, modifiers = mods})
}

// The replay's stroke: Down and Drag, then Up (commit) or the Escape key (cancelled).
drag_rect_events :: proc(h: ^Host, cancelled: bool) {
	ax, ay := h.layout.canvas.x + 40, h.layout.canvas.y + 48
	bx, by := h.layout.canvas.x + 160, h.layout.canvas.y + 112
	pointer(h, .Down, ax, ay)
	pointer(h, .Drag, bx, by)
	if cancelled {
		_ = key(h, window.KEY_ESCAPE)
	} else {
		pointer(h, .Up, bx, by)
	}
}

// Drags a rectangle with the current tool between two canvas-local points.
drag_rect :: proc(h: ^Host, x0, y0, x1, y1: f64) {
	ax, ay := h.layout.canvas.x + x0, h.layout.canvas.y + y0
	bx, by := h.layout.canvas.x + x1, h.layout.canvas.y + y1
	pointer(h, .Down, ax, ay)
	pointer(h, .Drag, bx, by)
	pointer(h, .Up, bx, by)
}
