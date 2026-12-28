#+build darwin
package rich_editor

import "core:math"
import "core:strings"
import gm "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"
import window "../../vendor/gekko/window"
import document "../document"
import rc "../rich_commands"
import rl "../rich_layout"
import rp "../rich_paint"

Reading_Action :: enum u8 {Released, Copied, Copy_Refused, Key}
Reading_Selection :: struct {
	text: string,
	from, to: uint, // UTF-8 bytes
	units: rc.UTF16_Range,
	bounds: rl.Rect, // first visible fragment in window points
	visible: bool,
}

Reading_Options :: struct {
	user: rawptr,
	handler: Reading_Handler,
	media: rp.Media_Provider,
	size: [2]f64,
	start_y: f32,
	edge: proc(user: rawptr, p: ^Panel, push: Reading_Push) -> (turned: bool, err: Error),
	select: bool,
	action: proc(user: rawptr, p: ^Panel, action: Reading_Action, key: string, sel: Reading_Selection) -> Error,
	clipboard: Clipboard,
	insets: proc(user: rawptr, size: [2]f64) -> Reading_Insets,
	chrome: Window_Chrome,
	pane_scroll: proc(user: rawptr, event: window.Scroll) -> (owned: bool, result: Result),
	paint: proc(rawptr, ^Panel, ^rp.Painter, ^gm.Command, ^gm.Pass, [2]f64, rp.Media_Provider) -> Layer_Result,
	backend: ^window.Backend,
}

Reading_Exit :: struct {ok, safe: bool, err: Error, scroll_y: f32}

@(private)
Reading_Run :: struct {
	// lifetime: the caller owns the option contexts until safe return; quarantine keeps them pinned.
	o: Reading_Options,
	start: f32,
	spent, placed, turned, entered: bool,
}

// Option contexts and the panel must survive the run. If safe is false, keep
// those owners alive along with any resources still borrowed by the window.
run_reader_with :: proc(p: ^Panel, title: string, o: Reading_Options) -> Reading_Exit {
	start := f32(reading_dimension(f64(o.start_y)))
	if p == nil || !p.ready || o.handler == nil || !reading_chrome_valid(o.chrome) {
		return {safe = true, err = .Invalid, scroll_y = start}
	}
	size := o.size
	if size == {} {size = {820,720}}
	if reading_dimension(size.x) == 0 || reading_dimension(size.y) == 0 {
		return {safe = true, err = .Invalid, scroll_y = start}
	}
	run, alloc_err := new(Reading_Run, p.allocator)
	if alloc_err != nil || run == nil {return {safe = true, err = .Allocation, scroll_y = start}}
	run^ = {o = o, start = start}
	quarantined := false
	result, err := run_window_impl(p, {title = title, width = size.x, height = size.y, activate = o.backend == nil, backend = o.backend},
		{user = run, viewport = reading_options_viewport, media = o.media}, reading_options_key, nil, quarantine = &quarantined, chrome = o.chrome, run = run)
	safe := !quarantined && result.failure != .Gpu && result.failure != .Drain_Timeout
	offset := p.scroll_y if run.placed else start
	if safe {
		if run.entered {p.dragging = false}
		free(run, p.allocator)
	}
	return {err == .None && window.result_ok(result), safe, err, offset}
}

@(private)
reading_options_key :: proc(user: rawptr, p: ^Panel, key: Reading_Key) -> Error {
	o := &(^Reading_Run)(user).o
	return o.handler(o.user, p, key)
}

@(private)
reading_chrome_valid :: proc(c: Window_Chrome) -> bool {
	return c == {} || (c.user != nil && c.open != nil && c.encode != nil && c.retired != nil &&
		c.pointer != nil && c.key != nil && c.service != nil && c.pending != nil && c.close != nil)
}

@(private)
reading_options_viewport :: proc(user: rawptr, metrics: window.Metrics, _: bool) -> Viewport {
	run := (^Reading_Run)(user)
	size := [2]f64{metrics.width, metrics.height}
	insets := run.o.insets(run.o.user, size) if run.o.insets != nil else Reading_Insets{}
	body := reading_areas(size, insets).body
	view := reading_viewport(nil, {width = body.width, height = body.height}, false)
	view.bounds.x += body.x
	view.bounds.y += body.y
	view.clip = view.bounds
	view.metrics = metrics
	return view
}

// Borrowed text is valid until the panel changes or is destroyed.
reading_selection :: proc(p: ^Panel) -> (Reading_Selection, bool) {
	if p == nil || !p.ready {return {}, false}
	s := rc.selection(&p.cmds)
	from, to := min(s.anchor, s.head), max(s.anchor, s.head)
	if from == to {return {}, false}
	text := rc.text(&p.cmds)
	units := rc.UTF16_Range{rc.byte_to_utf16(text, from), rc.byte_to_utf16(text, to)}
	bounds, visible := bounds_for_range(p, units)
	return {text[from:to], from, to, units, bounds, visible}, true
}

reading_clear_selection :: proc(p: ^Panel) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 || p.comp.active {return .Busy}
	s := rc.selection(&p.cmds)
	if s.anchor != s.head {
		if err := reading_set_selection(p, {s.head, s.head}); err != .None {return err}
	}
	p.dragging = false
	return .None
}

@(private)
reading_set_selection :: proc(p: ^Panel, s: document.Selection) -> Error {
	if s == rc.selection(&p.cmds) {return .None}
	if !generation_ok(p) {return .Overflow}
	rc.set_selection(&p.cmds, s)
	p.has_pref = false
	p.reveal = false
	bump(p, preserve = true)
	return .None
}

@(private)
reading_hooks :: proc(hooks: ^window.Hooks) {
	hooks.key = reading_window_key
	hooks.pointer = reading_window_pointer
	hooks.scroll = reading_window_scroll
	hooks.focus = reading_window_focus
}

@(private)
reading_place :: proc(h: ^Host) -> Error {
	run := h.reading
	if run.spent || !h.have_metrics || !h.panel.vp_valid {return .None}
	if err := layout(h.panel); err != .None {return err}
	if err := scroll_to_offset(h.panel, run.start); err != .None {return err}
	run.spent, run.placed = true, true
	return .None
}

@(private)
reading_input :: proc(h: ^Host) -> bool {
	if h.failed || h.busy || h.frames.closing {return false}
	h.busy = true
	resample(h)
	err := h.configure_err
	if err == .None {err = reading_place(h)}
	if err != .None {
		fail(h, err)
		h.busy = false
		return false
	}
	return true
}

@(private)
reading_before_hook :: proc(h: ^Host) {
	// A hook can replace the content even if the window has no layout yet.
	h.reading.spent = true
	h.panel.dragging = false
	h.in_handler = true
}

@(private)
reading_after_hook :: proc(h: ^Host, err: Error) {
	h.in_handler = false
	if err != .None {fail(h, err)}
}

@(private)
reading_finish_input :: proc(h: ^Host, w: ^window.Window) {
	h.busy = false
	if !h.failed && w != nil && (h.panel.dirty || h.chrome.encode != nil) {window.request_display(w)}
	timer_ensure(h)
}

@(private)
reading_window_key :: proc(w: ^window.Window, user: rawptr, e: window.Key) -> bool {
	h := (^Host)(user)
	if !h.active || e.kind != .Down || !reading_input(h) {return false}
	defer reading_finish_input(h, w)
	defer free_all(context.temp_allocator)
	return reading_route_key(h, e, event_characters(rawptr(e.event)))
}

@(private)
reading_route_key :: proc(h: ^Host, e: window.Key, chars: string) -> bool {
	run := h.reading
	if h.chrome.key != nil {
		name := chrome_key_name(e.key_code, chars)
		if name != "" {
			reading_before_hook(h)
			owned, result := h.chrome.key(h.chrome.user, name, e.modifiers, e.is_repeat)
			reading_after_hook(h, result.err)
			if owned || result.err != .None {
				return true
			}
		}
	}
	if key, mapped := reading_key(e); mapped {
		reading_before_hook(h)
		reading_after_hook(h, invoke_reading_key(h, key))
		return true
	}
	if !run.o.select {return false}
	sel, selected := reading_selection(h.panel)
	if !selected {return false}
	if e.key_code == 8 && e.modifiers & {.Command,.Control,.Option,.Shift} == {.Command} {
		reading_before_hook(h)
		clip := run.o.clipboard
		if clip.write == nil {clip = production_clipboard(h)}
		written := clip.write(clip.user, sel.text)
		// Reacquire the selection if the application clipboard changed the panel.
		selection, _ := reading_selection(h.panel)
		reading_after_hook(h, reading_action(h, .Copied if written else .Copy_Refused, "", selection))
		return true
	}
	if run.o.action == nil || e.is_repeat || e.modifiers & {.Command,.Control,.Option} != {} || chars == "" {
		return false
	}
	reading_before_hook(h)
	name := strings.to_lower(chars, context.temp_allocator)
	reading_after_hook(h, reading_action(h, .Key, name, sel))
	return true
}

@(private)
reading_action :: proc(h: ^Host, action: Reading_Action, key: string, sel: Reading_Selection) -> Error {
	o := &h.reading.o
	return o.action(o.user, h.panel, action, key, sel) if o.action != nil else .None
}

@(private)
reading_window_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	h := (^Host)(user)
	ev := Event{x = e.x, y = e.y, mods = e.modifiers}
	#partial switch e.kind {
	case .Down: ev.kind = .Down
	case .Drag: ev.kind = .Drag
	case .Up: ev.kind = .Up
	case: return
	}
	if !reading_input(h) {return}
	defer reading_finish_input(h, w)
	if err := reading_route_pointer(h, ev); err != .None {fail(h, err)}
}

@(private)
reading_route_pointer :: proc(h: ^Host, ev: Event) -> Error {
	p := h.panel
	if !p.dragging || ev.kind == .Down {
		p.dragging = false
		if h.chrome.pointer != nil {
			reading_before_hook(h)
			owned, result := h.chrome.pointer(h.chrome.user, ev)
			reading_after_hook(h, .None)
			if owned || result.err != .None {
				return result.err
			}
		}
	}
	if !h.reading.o.select {return .None}
	if ev.kind == .Up {
		if p.dragging {
			p.dragging = false
			sel := rc.selection(&p.cmds)
			if h.reading.o.action != nil && sel.anchor != sel.head {
				// The final drag invalidates the plan before its next draw.
				if err := layout(p); err != .None {return err}
				if selection, ok := reading_selection(p); ok {
					reading_before_hook(h)
					reading_after_hook(h, reading_action(h, .Released, "", selection))
				}
			}
		}
		return .None
	}
	if !p.vp_valid || !finite64(ev.x) || !finite64(ev.y) {return .None}
	x, y := ev.x, ev.y
	if ev.kind == .Drag {
		if !p.dragging {return .None}
		c := p.text_clip
		x = reading_drag_axis(x, c.x, c.width)
		y = reading_drag_axis(y, c.y, c.height)
	} else if !inside_text_clip(p, x, y) {
		return .None
	}
	if err := layout(p); err != .None {return err}
	pos, hit := hit_byte(p, x, y)
	if !hit {return .None}
	anchor := rc.selection(&p.cmds).anchor if p.dragging || .Shift in ev.mods else pos
	if err := reading_set_selection(p, {anchor, pos}); err != .None {return err}
	p.dragging = true
	return .None
}

// hit_byte narrows to f32, so stay below the exclusive high bound at that precision.
@(private)
reading_drag_axis :: proc(value, low, extent: f64) -> f64 {
	high := f64(math.nextafter(f32(low+extent), math.inf_f32(-1)))
	return clamp(value, low, max(low, high))
}

@(private)
reading_window_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	h := (^Host)(user)
	if !reading_input(h) {return}
	defer reading_finish_input(h, w)
	if err := reading_route_scroll(h, e); err != .None {fail(h, err)}
}

@(private)
reading_route_scroll :: proc(h: ^Host, e: window.Scroll) -> Error {
	run := h.reading
	reading_gesture(&run.turned, e)
	if run.o.pane_scroll != nil {
		h.in_handler = true
		owned, result := run.o.pane_scroll(run.o.user, e)
		h.in_handler = false
		if owned || result.err != .None {
			run.spent = true
			h.panel.dragging = false
			return result.err
		}
	}
	p := h.panel
	if !p.vp_valid || !ui.area_contains(p.vp.bounds, e.x, e.y) {return .None}
	if !finite64(e.dy) {return .Invalid}
	if err := layout(p); err != .None {return err}
	delta := e.dy if e.precise else e.dy*line_height(p)
	target, push, over, err := reading_scroll_target(f64(p.scroll_y), delta, f64(max_scroll(p, rl.view(&p.plan))), e)
	if err != .None {return err}
	p.reveal = false
	if err = scroll_to_offset(p, target); err != .None {return err}
	if over && run.o.edge != nil && !run.turned {
		reading_before_hook(h)
		run.turned, err = run.o.edge(run.o.user, p, push)
		reading_after_hook(h, err)
	}
	return .None
}

@(private)
reading_window_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	h := (^Host)(user)
	if !active {h.panel.dragging = false}
	host_focus(w, user, active)
	if !h.failed && w != nil {window.request_display(w)}
}

@(private)
reading_chrome_service :: proc(h: ^Host) -> Result {
	h.busy, h.in_handler = true, true
	result := h.chrome.service(h.chrome.user)
	reading_after_hook(h, result.err)
	h.busy = false
	return result
}

@(private)
reading_encode :: proc(h: ^Host, f: window.Frame, logical: [2]f64) -> Layer_Result {
	if err := reading_place(h); err != .None {return {err = err}}
	p := h.panel
	o := &h.reading.o
	encoded: Layer_Result
	if o.paint != nil {
		h.in_handler = true
		encoded = o.paint(o.user, p, &h.painter, f.command_buffer, f.pass, logical, o.media)
		h.in_handler = false
		if encoded.park {
			encoded.park = false
			encoded.err = .Paint
		}
		if encoded.err != .None && !encoded.debt && encoded.frame != {} {
			abort_slot(h, encoded.frame)
		}
	} else {
		encoded.frame, encoded.generation, encoded.err = encode_frame(p, &h.painter, f.command_buffer, f.pass, logical, o.media)
	}
	if !encoded.debt && encoded.err == .None && h.chrome.encode != nil {
		h.in_handler = true
		drawn := h.chrome.encode(h.chrome.user, f.command_buffer, f.pass, {f.metrics.pixel_w, f.metrics.pixel_h}, logical)
		h.in_handler = false
		if !drawn {
			abort_slot(h, encoded.frame)
			return {err = .Paint}
		}
	}
	return encoded
}
