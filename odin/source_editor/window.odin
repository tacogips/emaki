#+build darwin
package emaki_source_editor

import ed "../rich_editor"
import gpu "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"
import window "../../vendor/gekko/window"

Strip :: struct {
	user:    rawptr, // lifetime: caller owns the context through close or quarantine
	open:    proc(user: rawptr, r: ^gpu.Renderer) -> bool,
	draw:    proc(user: rawptr, cmd: ^gpu.Command, target: ^gpu.Target, rect: gpu.Rect, logical: [2]f64) -> bool,
	pointer: proc(user: rawptr, event: ed.Event) -> ed.Result,
	service: proc(user: rawptr) -> ed.Result,
	pending: proc(user: rawptr) -> bool,
	close:   proc(user: rawptr),
}

Controls :: struct {
	source: ^Source, // lifetime: caller keeps the Source stable through window closure or quarantine
	strip:  Strip,
	client: ed.Client, // lifetime: caller owns the client context through closure or quarantine
}

// The caller owns c through shutdown, including when the window is quarantined.
chrome :: proc(c: ^Controls) -> ed.Window_Chrome {
	return {
		user = c,
		open = chrome_open,
		encode = chrome_encode,
		retired = chrome_retired,
		pointer = chrome_pointer,
		key = chrome_key,
		service = chrome_service,
		pending = chrome_pending,
		close = chrome_close,
	}
}

// Standalone source window. A nil client viewport gives the controls the whole window.
// On return, a nonzero p.adapters means the caller must retain the Source, panel and
// callback contexts until the quarantined adapter has released them.
run :: proc(s: ^Source, config: window.Config, client: ed.Client, strip := Strip{}) -> (window.Result, ed.Error) {
	if !alive(s) || client.driver != (ed.Unattended_Driver{}) {
		return window.Result{failure = .Bad_Config}, .Invalid
	}
	if s.panel.adapters != 0 || s.renderer != nil {
		return window.Result{failure = .Bad_Config}, .Busy
	}
	s.controls = {source = s, strip = strip, client = client}
	c := &s.controls
	adapter := ed.Client{user = c, viewport = run_viewport, notify = run_notify, media = client.media}
	r, err := ed.run_chrome_window(s.panel, config, adapter, chrome(c))
	if s.panel.adapters == 0 {c^ = {}}
	return r, err
}

@(private)
run_viewport :: proc(user: rawptr, metrics: window.Metrics, active: bool) -> ed.Viewport {
	c := (^Controls)(user)
	area := gpu.Rect{0, 0, metrics.width, metrics.height}
	focused := active
	if c.client.viewport != nil {
		vp := c.client.viewport(c.client.user, metrics, active)
		area, _ = ui.area_intersect(vp.bounds, vp.clip)
		focused = vp.focused
	}
	return viewport(c.source, area, metrics, focused)
}

@(private)
run_notify :: proc(user: rawptr, result: ed.Result) {
	c := (^Controls)(user)
	if c.client.notify != nil {c.client.notify(c.client.user, result)}
}

@(private)
chrome_open :: proc(user: rawptr, p: ^ed.Panel, w: ^window.Window, r: ^gpu.Renderer) -> bool {
	c := (^Controls)(user)
	if !alive(c.source) || c.source.panel != p || !open_paint(c.source, r) {return false}
	c.source.press = .None
	c.source.strip_open = true // the host closes a partial open
	return c.strip.open == nil || c.strip.open(c.strip.user, r)
}

@(private)
chrome_encode :: proc(user: rawptr, cmd: ^gpu.Command, pass: ^gpu.Pass, pixels: [2]int, logical: [2]f64) -> bool {
	c := (^Controls)(user)
	target := gpu.color_target(pass)
	if !paint_gutter(c.source, cmd, target, logical) {return false}
	bar := c.source.last.strip
	return c.strip.draw == nil || bar.width <= 0 || bar.height <= 0 ||
		c.strip.draw(c.strip.user, cmd, target, bar, logical)
}

@(private)
chrome_retired :: proc(user: rawptr) {} // no per-frame ownership

@(private)
chrome_pointer :: proc(user: rawptr, event: ed.Event) -> (bool, ed.Result) {
	c := (^Controls)(user)
	s := c.source
	if !press_route(&s.press, event.kind, contains(s.last.strip, event.x, event.y)) {return false, {}}
	result := ed.Result{handled = true}
	if c.strip.pointer != nil {result = c.strip.pointer(c.strip.user, event)}
	result.handled = true
	return true, result
}

@(private)
chrome_key :: proc(user: rawptr, key: string, mods: window.Modifiers, repeat: bool) -> (bool, ed.Result) {
	return false, {}
}

@(private)
chrome_service :: proc(user: rawptr) -> ed.Result {
	c := (^Controls)(user)
	return c.strip.service(c.strip.user) if c.strip.service != nil else ed.Result{}
}

@(private)
chrome_pending :: proc(user: rawptr) -> bool {
	c := (^Controls)(user)
	return c.strip.pending != nil && c.strip.pending(c.strip.user)
}

@(private)
chrome_close :: proc(user: rawptr) {
	c := (^Controls)(user)
	s := c.source
	if s == nil || !s.strip_open {return}
	s.strip_open = false
	if c.strip.close != nil {c.strip.close(c.strip.user)}
	s.press = .None
	close_paint(s)
}
