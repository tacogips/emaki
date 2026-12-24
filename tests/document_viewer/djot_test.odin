#+build darwin
#+test
package viewer_test

// Djot startup and replacement in the hidden viewer. See refresh_test.odin.

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import native "../../odin/document_host/native"
import win "../../vendor/gekko/window"

Djot_Probe :: struct {
	ctl: ^native.Viewer_Source,
	alloc: runtime.Allocator,
	mark: u32,
	turns, phase: int,
	copies: [3]string,
	n: int,
	good, bad, plain: native.Replace_Outcome,
	stopped, exhausted: bool,
}

djot_capture :: proc(user: rawptr, text: string) -> bool {
	p := (^Djot_Probe)(user)
	if p.n < len(p.copies) {p.copies[p.n] = strings.clone(text, p.alloc)}
	p.n += 1
	return true
}

djot_drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Djot_Probe)(user)
	NS.scoped_autoreleasepool()
	if p.stopped {return}
	p.turns += 1
	snap := win.gpu_snapshot(w)
	if p.turns > TURN_BUDGET || snap.failed != 0 {
		p.exhausted, p.stopped = true, true
		win.request_close(w)
		return
	}
	if snap.finished == 0 || (p.phase > 0 && snap.finished <= p.mark) {return}
	p.mark = snap.finished
	view := (^NS.Object)(win.native_view(w))
	wn, _ := win.native_window_number(w)
	mouse(view, NS.Integer(wn), .LeftMouseDown, 10, anchor_top_y(view), {}, 1)
	mouse(view, NS.Integer(wn), .LeftMouseUp, 10, anchor_top_y(view), {}, 1)
	intrinsics.objc_send(nil, view, "selectAll:", rawptr(nil))
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	switch p.phase {
	case 0:
		p.bad, _ = native.replace_source(p.ctl, {version = 2, typed = native.Djot_Source{text = "\xff"}})
		p.good, _ = native.replace_source(p.ctl, {version = 2, typed = native.Djot_Source{text = "| a |\n|--:|\n| bb |\n\n[^n]: 注^1^"}})
	case 1:
		p.plain, _ = native.replace_source(p.ctl, {version = 3, source = {text = "x^2^"}})
	case 2:
		p.stopped = true
		win.request_close(w)
	}
	p.phase += 1
	if !p.stopped {win.request_display(w)}
}

@(test)
djot_viewer_starts_and_replaces :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	ctl: native.Viewer_Source
	p := Djot_Probe{ctl = &ctl, alloc = context.allocator}
	defer for c in p.copies {delete(c)}
	r := native.run_viewer_refreshable(&ctl, {version = 1, typed = native.Djot_Source{text = "H~2~O {=日本=}[^n]"}},
		{title = TITLE, width = 640, height = 420, unattended = true}, {&p, djot_capture}, driver = {&p, djot_drive})
	testing.expect(t, r.ok && r.safe && !p.exhausted)
	testing.expect_value(t, p.bad, native.Replace_Outcome.Invalid_Source)
	testing.expect_value(t, p.good, native.Replace_Outcome.Committed)
	testing.expect_value(t, p.plain, native.Replace_Outcome.Committed)
	testing.expect_value(t, p.copies[0], "H2O 日本[n]")
	testing.expect_value(t, p.copies[1], "a\nbb\n\n[n] 注1")
	testing.expect_value(t, p.copies[2], "x^2^")
}
