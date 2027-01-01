#+build darwin
package emaki_source_editor

import "core:math"
import ed "../rich_editor"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

Config :: struct {
	line_numbers: bool,
	family: string, // lifetime: caller owns the bytes while this configuration is installed
	size: f64,
	background, foreground: [4]f32,
	strip: f64, // whole points
}

@(private)
Measures :: struct {
	known: bool,
	key: u64,
	lines: int,
	width: f64,
}

@(private)
Caret_Stamp :: struct {
	head: uint,
	revision: u64,
	length: int,
}

@(private)
Digit :: struct {
	sprite: gt.Sprite,
	metrics: gt.Metrics,
}

Source :: struct {
	panel: ^ed.Panel, // lifetime: caller owns the stable panel throughout the Source's use
	config: Config,
	digit_width: f64,
	measures: Measures,
	caret: Caret_Stamp,
	seen_caret: bool,
	area: gpu.Rect,
	last: Frame,
	sampled: bool,
	press: Press_Owner,
	renderer: ^gpu.Renderer, // lifetime: layer or window owns it until after close_paint
	painter: gt.Painter,
	digits: [10]Digit,
	digit_scale: [2]f64,
	digits_current: bool,
	controls: Controls, // stable storage for the window callbacks, including on quarantine
	strip_open: bool,
}

@(private)
DIGITS :: "0123456789"

@(private)
finite :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

@(private)
config_ok :: proc(c: Config) -> bool {
	if !finite(c.size) || c.size <= 0 || c.size > gt.MAX_FONT_SIZE ||
	   !finite(c.strip) || c.strip < 0 || math.floor(c.strip) != c.strip {
		return false
	}
	for component in c.background {
		if !finite(f64(component)) || component < 0 || component > 1 {return false}
	}
	for component in c.foreground {
		if !finite(f64(component)) || component < 0 || component > 1 {return false}
	}
	return true
}

// Initialize a zero Source for a ready panel whose built-in gutter is disabled.
init :: proc(s: ^Source, p: ^ed.Panel, config: Config) -> ed.Error {
	if s == nil || s.panel != nil || p == nil || !p.ready || p.style.gutter.enabled {return .Invalid}
	if e := set_config(s, config); e != .None {return e}
	s.panel = p
	return .None
}

set_config :: proc(s: ^Source, config: Config) -> ed.Error {
	if s == nil || !config_ok(config) {return .Invalid}
	font_changed := s.config.family != config.family || s.config.size != config.size
	width := s.digit_width
	if config.line_numbers && (width == 0 || font_changed) {
		font: gt.Font
		defer gt.font_destroy(&font)
		if e := gt.font_init(&font, config.family, config.size); e != .None {return text_error(e)}
		width = 0
		digits := DIGITS
		for i in 0 ..< len(digits) {
			m, e := gt.font_measure(&font, digits[i:i+1])
			if e != .None {return text_error(e)}
			width = max(width, m.advance)
		}
	} else if font_changed {
		width = 0
	}
	if font_changed || config.foreground != s.config.foreground {s.digits_current = false}
	s.digit_width, s.config = width, config
	return .None
}

@(private)
text_error :: proc(e: gt.Error) -> ed.Error {
	#partial switch e {
	case .Allocation: return .Allocation
	case .Native, .Metal: return .Native
	case: return .Invalid
	}
}

@(private)
alive :: proc(s: ^Source) -> bool {
	return s != nil && s.panel != nil && s.panel.ready
}

@(private)
measure :: proc(s: ^Source, v: rl.View) {
	if s.measures.known && s.measures.key == v.inputs.content_key {return}
	m := Measures{known = true, key = v.inputs.content_key, lines = rl.line_count(v)}
	if !v.inputs.wrap {
		for row in v.rows {
			if !row.block.present && len(row.positions) > 0 {
				m.width = max(m.width, f64(row.positions[len(row.positions)-1].x))
			}
		}
	}
	s.measures = m
}

@(private)
caret_x :: proc(v: rl.View, head: uint) -> (f64, bool) {
	lo, hi := 0, len(v.rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if v.rows[mid].visual.bytes.to < head {lo = mid + 1} else {hi = mid}
	}
	x: f64
	found := false
	for i in lo ..< len(v.rows) {
		row := v.rows[i]
		b := row.visual.bytes
		if b.from > head {break}
		for pos in row.positions {
			if pos.offset == head && !pos.secondary {
				x, found = f64(pos.x), true
				if head < b.to || b.from == b.to {return x, true}
				break
			}
		}
	}
	return x, found
}

@(private)
place_source :: proc(s: ^Source, area: gpu.Rect, offset, scale: f64, wrap: bool) -> Frame {
	gutter := f64(0)
	if s.config.line_numbers {gutter = gutter_width(s.measures.lines, s.digit_width)}
	return place(area, s.config.strip, gutter, s.measures.width, offset, scale, wrap)
}

// Sample before the caller configures the panel. The caller owns area clipping.
viewport :: proc(s: ^Source, area: gpu.Rect, metrics: window.Metrics, focused: bool) -> ed.Viewport {
	if !alive(s) || !window.metrics_valid(metrics) {return {}}
	if !finite(area.x) || !finite(area.y) || !finite(area.width) || !finite(area.height) {
		return ed.Viewport{bounds = area, clip = area, metrics = metrics, focused = focused}
	}
	p := s.panel
	v, current := ed.view(p)
	if !current && p.vp_valid && ed.layout(p) == .None {v, current = ed.view(p)}
	content := ed.state(p).content
	if current {
		measure(s, v)
	} else if !s.measures.known {
		lines := 1
		for b in transmute([]u8)content.text {
			if b == '\n' {lines += 1}
		}
		s.measures.lines = lines
	}
	next := place_source(s, area, s.last.scroll_x, metrics.scale, p.style.wrap)
	stamp := Caret_Stamp{content.selection.head, content.revision, len(content.text)}
	if current && (!s.seen_caret || stamp != s.caret) {
		if !p.style.wrap && next.text.width > 0 {
			if x, found := caret_x(v, stamp.head); found {
				offset := reveal_x(x, next.text.width, next.scroll_x, MARGIN)
				next = place_source(s, area, offset, metrics.scale, false)
			}
		}
		s.caret, s.seen_caret = stamp, true
	}
	s.area, s.last, s.sampled = area, next, true
	return {bounds = next.bounds, clip = next.text, metrics = metrics, focused = focused}
}

frame :: proc(s: ^Source) -> Frame {
	return s.last if s != nil else Frame{}
}

scroll_by :: proc(s: ^Source, dx: f64) -> ed.Result {
	if !alive(s) {return {err = .Closed}}
	if !finite(dx) {return {err = .Invalid}}
	p := s.panel
	if !s.sampled || !window.metrics_valid(p.vp.metrics) {return {err = .Invalid}}
	next := place_source(s, s.area, s.last.scroll_x + dx, p.vp.metrics.scale, p.style.wrap)
	vp := p.vp
	vp.bounds, vp.clip = next.bounds, next.text
	r := ed.configure(p, vp, p.style)
	if r.err == .None {
		s.last = next
		// Explicit navigation wins even when a caret update and a wheel arrive together.
		c := ed.state(p).content
		s.caret, s.seen_caret = Caret_Stamp{c.selection.head, c.revision, len(c.text)}, true
	}
	return r
}

scroll :: proc(s: ^Source, e: window.Scroll) -> (owned: bool, result: ed.Result) {
	if !alive(s) || s.panel.style.wrap ||
	   !(contains(s.last.gutter, e.x, e.y) || contains(s.last.text, e.x, e.y)) {
		return false, {}
	}
	if !finite(e.dx) || !finite(e.dy) {return true, {err = .Invalid}}
	if abs(e.dx) <= abs(e.dy) {return false, {}}
	return true, scroll_by(s, -e.dx * (1 if e.precise else s.config.size))
}

@(private)
first_visible_row :: proc(view: rl.View) -> int {
	lo, hi := 0, len(view.rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if rl.row_top(view, mid) + view.rows[mid].height <= 0 {lo = mid + 1} else {hi = mid}
	}
	return lo
}

set_wrap :: proc(s: ^Source, wrap: bool) -> ed.Result {
	if !alive(s) {return {err = .Closed}}
	p := s.panel
	if p.busy != 0 || ed.marked_range(p).present {return {err = .Busy}}
	if p.style.wrap == wrap {return {handled = true}}
	if !s.sampled {return {err = .Invalid}}
	if err := ed.layout(p); err != .None {return {err = err}}
	v, ok := ed.view(p)
	if !ok {return {err = .Stale}}
	top_row := first_visible_row(v)
	top := v.rows[top_row].visual.line if top_row < len(v.rows) else 0
	old_vp, old_style, old_scroll := p.vp, p.style, ed.state(p).scroll_y
	old_measures := s.measures
	style := old_style
	style.wrap = wrap
	next := place_source(s, s.area, 0, old_vp.metrics.scale, wrap)
	vp := old_vp
	vp.bounds, vp.clip = next.bounds, next.text
	r := ed.configure(p, vp, style)
	if r.err != .None {return r}
	err := ed.layout(p)
	if err == .None {
		new_view, present := ed.view(p)
		if present {
			measure(s, new_view)
			next = place_source(s, s.area, 0, vp.metrics.scale, wrap)
			if next.bounds != vp.bounds || next.text != vp.clip {
				vp.bounds, vp.clip = next.bounds, next.text
				err = ed.configure(p, vp, style).err
				if err == .None {err = ed.layout(p)}
			}
		} else {
			err = .Stale
		}
	}
	if err == .None {err = ed.scroll_to_line(p, top)}
	if err == .None {err = ed.layout(p)}
	if err != .None {
		s.measures = old_measures
		r.err = err
		// Restore the prior style and geometry even when another allocation is refused.
		if ed.configure(p, old_vp, old_style).err == .None && ed.layout(p) == .None &&
		   ed.scroll_to_offset(p, old_scroll) == .None {
			_ = ed.layout(p)
		}
		return r
	}
	s.last = next
	c := ed.state(p).content
	s.caret, s.seen_caret = Caret_Stamp{c.selection.head, c.revision, len(c.text)}, true
	return r
}
