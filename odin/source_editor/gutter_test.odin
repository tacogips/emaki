#+build darwin
#+test
package emaki_source_editor

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:testing"
import ed "../rich_editor"
import rp "../rich_paint"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"

render :: proc(t: ^testing.T, f: ^Fixture, device: ^gt.Fixture, painter: ^rp.Painter) -> ([]byte, bool) {
	gpu.scoped_pool()
	capture: rf.Frame
	if !testing.expect_value(t, rf.begin(&capture, device, {f.metrics.pixel_w, f.metrics.pixel_h}), gt.Status.Ok) {
		return nil, false
	}
	defer rf.release(&capture)
	handle, _, err := ed.encode_frame(&f.panel, painter, capture.cmd, capture.pass, LOGICAL, {})
	if !testing.expect_value(t, err, ed.Error.None) {return nil, false}
	submitted := false
	defer if !submitted {testing.expect_value(t, rp.abort(painter, handle), rp.Error.None)}
	if !testing.expect(t, paint_gutter(&f.source, capture.cmd, capture.target, LOGICAL), "encode gutter") {
		return nil, false
	}
	token, submit_error := rp.submit(painter, handle)
	if !testing.expect_value(t, submit_error, rp.Error.None) {return nil, false}
	submitted = true
	status := rf.finish(&capture, true)
	done := rp.complete(painter, token)
	if !testing.expect_value(t, status, gt.Status.Ok) ||
	   !testing.expect_value(t, done, rp.Error.None) {return nil, false}
	bytes, read := rf.take_rgba(&capture.work)
	if !testing.expect_value(t, read, gt.Status.Ok) {return nil, false}
	return bytes, true
}

@(test)
gutter_pixels :: proc(t: ^testing.T) {
	device: gt.Fixture
	if !testing.expect_value(t, gt.init(&device), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&device), gt.Status.Ok)
	r := gt.renderer(&device)
	tp: text.Painter
	if !testing.expect_value(t, text.painter_init(&tp, r), text.Error.None) {return}
	defer text.painter_destroy(&tp)
	panel_painter: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&panel_painter, r, &tp, context.allocator), rp.Error.None) {return}
	defer testing.expect_value(t, rp.painter_destroy(&panel_painter), rp.Error.None)

	rows: [3 * 80]u8
	_ = long_body(rows[:])
	rows[79], rows[159] = '\n', '\n'
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_open(t, &f, string(rows[:]), scale = scale) {return}
		defer fixture_close(t, &f)
		if !testing.expect(t, open_paint(&f.source, r)) {return}
		base, ok := render(t, &f, &device, &panel_painter)
		if !ok {return}
		defer delete(base)
		if !testing.expect_value(t, scroll_by(&f.source, 200).err, ed.Error.None) || !fixture_sample(t, &f) {return}
		testing.expect_value(t, frame(&f.source).scroll_x, 200.0)
		scrolled, scrolled_ok := render(t, &f, &device, &panel_painter)
		if !scrolled_ok {return}
		defer delete(scrolled)
		g := frame(&f.source).gutter
		same, no_text := true, true
		ink: [3]int
		for y in int(g.y * scale) ..< int((g.y + g.height) * scale) {
			line := (y - int(g.y * scale)) / int(20 * scale)
			for x in int(g.x * scale) ..< int((g.x + g.width) * scale) {
				i := 4 * (y * f.metrics.pixel_w + x)
				a, b := base[i:i+4], scrolled[i:i+4]
				same &&= slice.equal(a, b)
				no_text &&= int(b[0]) - int(b[2]) <= 25
				if line < len(ink) && int(a[2]) - int(a[0]) > 25 {ink[line] += 1}
			}
		}
		for count in ink {testing.expect(t, count > 0, "each of lines 1 through 3 has blue ink")}
		testing.expect(t, no_text && same, "horizontal scroll preserves gutter pixels without text ink")
	}
}

Allocation_Fault :: struct {
	backing: runtime.Allocator,
	calls, refuse: int,
}

fault_allocator :: proc(
	user: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	f := (^Allocation_Fault)(user)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.refuse {return nil, .Out_Of_Memory}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old, old_size, loc)
}

open_with_fault :: proc(s: ^Source, r: ^gpu.Renderer, fault: ^Allocation_Fault) -> bool {
	// lifetime: the test owns fault until the painter is closed.
	context.allocator = {fault_allocator, fault}
	return open_paint(s, r)
}

@(test)
failed_allocation :: proc(t: ^testing.T) {
	device: gt.Fixture
	if !testing.expect_value(t, gt.init(&device), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&device), gt.Status.Ok)
	f: Fixture
	if !fixture_open(t, &f, "body") {return}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fault := Allocation_Fault{backing = mem.tracking_allocator(&track)}
	defer fixture_close(t, &f)
	r := gt.renderer(&device)
	if !testing.expect(t, open_with_fault(&f.source, r, &fault)) {return}
	total := fault.calls
	close_paint(&f.source)
	if !testing.expect(t, total > 0) {return}
	testing.expect_value(t, len(track.allocation_map), 0)
	for ordinal in 1 ..= total {
		fault.calls, fault.refuse = 0, ordinal
		opened := open_with_fault(&f.source, r, &fault)
		testing.expectf(t, !opened && fault.calls >= ordinal, "refusal at allocation %d", ordinal)
		testing.expect(t, f.source.renderer == nil && !f.source.painter.ready && !f.source.digits_current)
		for d in f.source.digits {testing.expect(t, !d.sprite.ready)}
		close_paint(&f.source)
		testing.expect_value(t, len(track.allocation_map), 0)
	}
	testing.expect(t, open_paint(&f.source, r), "a clean retry opens")
}
