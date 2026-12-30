#+build darwin
#+test
package emaki_source_editor

import "core:math"
import "core:testing"
import ed "../rich_editor"
import typography "../typography"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

Fixture :: struct {
	panel: ed.Panel,
	source: Source,
	metrics: window.Metrics,
}

AREA :: gpu.Rect{10, 20, 240, 100}
LOGICAL :: [2]f64{280, 140}

long_body :: proc(dst: []u8) -> string {
	for i in 0 ..< len(dst) {dst[i] = 'M'}
	return string(dst)
}

fixture_open :: proc(t: ^testing.T, f: ^Fixture, body: string, wrap := false, scale := 1.0) -> bool {
	family, status := typography.named_font("Helvetica")
	if !testing.expect_value(t, status, typography.Status.Ok) {return false}
	style := ed.Style{
		font = {family = family, size = 16, weight = 400, line_height = 20},
		font_key = 1,
		wrap = wrap,
		cursor = .Bar,
		foreground = {0.8, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0, 0, 0, 1},
	}
	if !testing.expect_value(t, ed.init_source(&f.panel, body, style), ed.Error.None) {return false}
	config := Config{
		line_numbers = true,
		family = "Helvetica",
		size = 14,
		foreground = {0, 0, 0.8, 1},
		strip = 20,
	}
	f.metrics = {width = LOGICAL.x, height = LOGICAL.y, scale = scale,
	             pixel_w = int(LOGICAL.x * scale), pixel_h = int(LOGICAL.y * scale), revision = 1}
	if !testing.expect_value(t, init(&f.source, &f.panel, config), ed.Error.None) ||
	   !fixture_sample(t, f) || !fixture_sample(t, f) {
		fixture_close(t, f)
		return false
	}
	return true
}

fixture_sample :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	vp := viewport(&f.source, AREA, f.metrics, true)
	r := ed.configure(&f.panel, vp, f.panel.style)
	return testing.expect_value(t, r.err, ed.Error.None) &&
	       testing.expect_value(t, ed.layout(&f.panel), ed.Error.None)
}

fixture_close :: proc(t: ^testing.T, f: ^Fixture) {
	close_paint(&f.source)
	testing.expect_value(t, ed.destroy(&f.panel), ed.Error.None)
}

@(test)
caret_past_the_edge_scrolls :: proc(t: ^testing.T) {
	f: Fixture
	buf: [256]u8
	if !fixture_open(t, &f, long_body(buf[:])) {return}
	defer fixture_close(t, &f)
	end := uint(len(buf))
	_, initial := ed.bounds_for_range(&f.panel, {end, end})
	testing.expect(t, !initial, "the end starts beyond the clip")
	testing.expect_value(t, ed.dispatch(&f.panel, {kind = .Key, key = "end"}).err, ed.Error.None)
	if !fixture_sample(t, &f) {return}
	box, found := ed.bounds_for_range(&f.panel, {end, end})
	clip := frame(&f.source).text
	testing.expect(t, found && f64(box.x) >= clip.x && f64(box.x + box.w) <= clip.x + clip.width,
	               "End reveals the IME rectangle")
	testing.expect(t, frame(&f.source).scroll_x > 0)
	testing.expect_value(t, ed.dispatch(&f.panel, {kind = .Key, key = "home"}).err, ed.Error.None)
	if !fixture_sample(t, &f) {return}
	testing.expect_value(t, frame(&f.source).scroll_x, 0.0)
}

@(test)
hit_after_sideways_scroll :: proc(t: ^testing.T) {
	f: Fixture
	buf: [256]u8
	if !fixture_open(t, &f, long_body(buf[:])) {return}
	defer fixture_close(t, &f)
	for offset in ([2]f64{0, 137}) {
		if !testing.expect_value(t, scroll_by(&f.source, offset).err, ed.Error.None) ||
		   !fixture_sample(t, &f) {return}
		// The expected origin comes from the clip and requested offset.
		// It is independent of the production bounds used by hit testing.
		fr := frame(&f.source)
		v, ok := ed.view(&f.panel)
		if !testing.expect(t, ok && len(v.rows) == 1) {return}
		hit := false
		for pos in v.rows[0].positions {
			if pos.secondary || f64(pos.x) < offset + 40 {continue}
			x := fr.text.x + f64(pos.x) - offset
			y := fr.text.y + 8
			r := ed.dispatch(&f.panel, {kind = .Down, x = x, y = y})
			testing.expect(t, r.handled && r.err == .None)
			testing.expectf(t, ed.state(&f.panel).content.selection.head == pos.offset,
			                "pointer selects the drawn stop at offset %v", offset)
			_ = ed.dispatch(&f.panel, {kind = .Up, x = x, y = y})
			hit = true
			break
		}
		testing.expect(t, hit, "a measurable stop must be present")
	}
}

Copy_Log :: struct {
	want: string,
	count: int,
	exact: bool,
}

copy_write :: proc(user: rawptr, body: string) -> bool {
	log := (^Copy_Log)(user)
	log.count += 1
	log.exact = body == log.want
	return true
}

@(test)
numbers_stay_out_of_copy :: proc(t: ^testing.T) {
	f: Fixture
	body := "first\n世界\nlast\n"
	if !fixture_open(t, &f, body) {return}
	defer fixture_close(t, &f)
	testing.expect_value(t, ed.dispatch(&f.panel, {kind = .Key, key = "a", mods = {.Command}}).err, ed.Error.None)
	prev := ed.state(&f.panel).content.selection
	g := frame(&f.source).gutter
	r := ed.dispatch(&f.panel, {kind = .Down, x = g.x + g.width / 2, y = g.y + 5})
	testing.expect(t, !r.handled && !r.request_focus)
	testing.expect_value(t, ed.state(&f.panel).content.selection, prev)
	// lifetime: clipboard borrows log only through this synchronous dispatch.
	log := Copy_Log{want = body}
	r = ed.dispatch(&f.panel, {kind = .Key, key = "c", mods = {.Command}},
	                ed.Clipboard{user = &log, write = copy_write})
	testing.expect_value(t, r.err, ed.Error.None)
	testing.expect(t, log.count == 1 && log.exact)
}

@(test)
wrap_switch_keeps_place :: proc(t: ^testing.T) {
	f: Fixture
	buf: [80 * 64]u8
	_ = long_body(buf[:])
	for i in 1 ..= 80 {buf[i * 64 - 1] = '\n'}
	if !fixture_open(t, &f, string(buf[:])) {return}
	defer fixture_close(t, &f)
	testing.expect(t, ed.dispatch(&f.panel, {kind = .Insert, text = "X"}).changed)
	if !fixture_sample(t, &f) {return}
	if !testing.expect_value(t, ed.scroll_to_line(&f.panel, 39), ed.Error.None) ||
	   !testing.expect_value(t, ed.layout(&f.panel), ed.Error.None) {return}
	v, ok := ed.view(&f.panel)
	if !testing.expect(t, ok) {return}
	top := first_visible_row(v.rows)
	testing.expect(t, top < len(v.rows) && v.rows[top].visual.line == 39)
	before := ed.state(&f.panel)
	for wrap in ([2]bool{true, false}) {
		r := set_wrap(&f.source, wrap)
		if !testing.expect_value(t, r.err, ed.Error.None) {return}
		testing.expect(t, r.redraw && r.input_changed)
		v, ok = ed.view(&f.panel)
		if !testing.expect(t, ok) {return}
		top = first_visible_row(v.rows)
		testing.expect(t, top < len(v.rows) && v.rows[top].visual.line == 39)
		testing.expect_value(t, v.inputs.wrap, wrap)
		testing.expect_value(t, frame(&f.source).scroll_x, 0.0)
		after := ed.state(&f.panel)
		testing.expect_value(t, after.content.text, before.content.text)
		testing.expect_value(t, after.content.revision, before.content.revision)
		testing.expect_value(t, after.content.selection, before.content.selection)
		testing.expect_value(t, after.history, before.history)
	}
	testing.expect_value(t, ed.dispatch(&f.panel, {kind = .Mark, text = "候"}).err, ed.Error.None)
	if !testing.expect(t, ed.marked_range(&f.panel).present) {return}
	testing.expect_value(t, set_wrap(&f.source, true).err, ed.Error.Busy)
	testing.expect(t, !f.panel.style.wrap && ed.marked_range(&f.panel).present)
}

@(test)
manual_scroll_is_kept :: proc(t: ^testing.T) {
	f: Fixture
	buf: [256]u8
	if !fixture_open(t, &f, long_body(buf[:])) {return}
	defer fixture_close(t, &f)
	r := scroll_by(&f.source, 80)
	testing.expect(t, r.err == .None && r.redraw && r.input_changed)
	for _ in 0 ..< 3 {
		if !fixture_sample(t, &f) {return}
		testing.expect_value(t, frame(&f.source).scroll_x, 80.0)
	}
	testing.expect(t, ed.dispatch(&f.panel, {kind = .Insert, text = "X"}).changed)
	if !fixture_sample(t, &f) {return}
	testing.expect_value(t, frame(&f.source).scroll_x, 0.0)
}

@(test)
wheel_axis :: proc(t: ^testing.T) {
	f: Fixture
	buf: [256]u8
	if !fixture_open(t, &f, long_body(buf[:])) {return}
	defer fixture_close(t, &f)
	g := frame(&f.source).gutter
	e := window.Scroll{x = g.x + 1, y = g.y + 1, dx = -30, dy = 5, precise = true}
	owned, r := scroll(&f.source, e)
	testing.expect(t, owned && r.err == .None && r.redraw && r.input_changed)
	testing.expect_value(t, frame(&f.source).scroll_x, 30.0)
	e.dx, e.dy = 5, -30
	owned, _ = scroll(&f.source, e)
	testing.expect(t, !owned)
	e.dx = math.nan_f64()
	owned, r = scroll(&f.source, e)
	testing.expect(t, owned && r.err == .Invalid)
	testing.expect_value(t, frame(&f.source).scroll_x, 30.0)
	e.dx, e.dy, e.precise = -2, 0, false
	owned, r = scroll(&f.source, e)
	testing.expect(t, owned && r.err == .None)
	testing.expect_value(t, frame(&f.source).scroll_x, 58.0)
	if !testing.expect_value(t, set_wrap(&f.source, true).err, ed.Error.None) {return}
	owned, _ = scroll(&f.source, e)
	testing.expect(t, !owned)
}

@(test)
strip_chrome_delivers_a_whole_press :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_open(t, &f, "body") {return}
	defer fixture_close(t, &f)
	count := 0
	record :: proc(user: rawptr, event: ed.Event) -> ed.Result {
		(^int)(user)^ += 1
		return {redraw = true}
	}
	// lifetime: the stack fixture and counter outlive all synchronous callback calls.
	c := Controls{source = &f.source, strip = {user = &count, pointer = record}}
	bar := chrome(&c)
	strip, text := frame(&f.source).strip, frame(&f.source).text
	owned, r := bar.pointer(bar.user, {kind = .Down, x = strip.x + 1, y = strip.y + 1})
	testing.expect(t, owned && r.handled && r.redraw)
	owned, _ = bar.pointer(bar.user, {kind = .Drag, x = text.x + 1, y = text.y + 1})
	testing.expect(t, owned)
	owned, _ = bar.pointer(bar.user, {kind = .Up, x = text.x + 1, y = text.y + 1})
	testing.expect(t, owned)
	owned, _ = bar.pointer(bar.user, {kind = .Down, x = text.x + 1, y = text.y + 1})
	testing.expect(t, !owned)
	owned, _ = bar.pointer(bar.user, {kind = .Up, x = strip.x + 1, y = strip.y + 1})
	testing.expect(t, !owned)
	testing.expect_value(t, count, 3)
}
