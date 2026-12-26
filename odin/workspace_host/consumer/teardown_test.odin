#+test
#+build darwin
package main

import "base:runtime"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import pdf "emaki:pdf_source"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import demo "demo"
import gt "../../../vendor/gekko/gputest"
import win "../../../vendor/gekko/window"

@(private = "file")
Deny_App :: struct {
	backing: runtime.Allocator,
	fired:   int,
}

@(private = "file")
deny_app_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int,
	loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	d := (^Deny_App)(data)
	if (mode == .Alloc || mode == .Alloc_Non_Zeroed) && size == size_of(sw.App) {
		d.fired += 1
		return nil, .Out_Of_Memory
	}
	return d.backing.procedure(d.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// One settled frame of the focused Scans pane while the Reader and Catalog keep their own book
// open. The Reader journey's book_pixels needs its own pane layout, so it is not used here.
@(private = "file")
scans_frame :: proc(ws: ^host.Workspace, f: ^gt.Fixture, width, scale: int, start: u64) -> bool {
	if !ws.book.live || !ws.scans.live {return false}
	h := &ws.app.host
	now, seq := start, u32(0)
	m := win.Metrics{width = f64(width), height = 640, pixel_w = width * scale, pixel_h = 640 * scale, scale = f64(scale), revision = u64(scale)}
	sw.host_resize(h, sw.metrics_in(m), now)
	if host.focus_title(ws, "Scans", now) != .None {return false}
	px, captured := settled_capture(ws, f, m, &seq, &now)
	defer delete(px)
	if !captured || len(px) != m.pixel_w * m.pixel_h * 4 {return false}
	for b in ws.boxes[:ws.nboxes] {
		if b.kind != .Scans {continue}
		_, sampled := body_center(b, px, m)
		return b.focused && sampled && !ws.failed && !h.failed && h.lc.created == h.lc.released
	}
	return false
}

// Attaching opens the books; nothing is drawn. Only the refused App uses it: the body never runs.
@(private = "file")
attached_only :: proc(ws: ^host.Workspace, f: ^gt.Fixture, width, scale: int, now: u64) -> bool {
	return true
}

// Runs one case with the given failing steps. The frame and the body must succeed by themselves,
// so that a false result comes from the injected teardown failures alone.
@(private = "file")
teardown_case :: proc(t: ^testing.T, cfg: host.Config, specs: []host.Pane_Spec, body: Case_Body, fail: bit_set[Case_Resource],
	books: bit_set[Case_Resource], scale: int) {
	ws, ws_err := new(host.Workspace)
	if !testing.expect_value(t, ws_err, nil) {return}
	defer free(ws)
	if !testing.expect_value(t, host.init(ws, cfg, specs), host.Error.None) {return}
	probe := Case_Probe{fail = fail}
	// lifetime: the thread-local probe borrows this frame's `probe`; it is cleared below, before return.
	case_probe = &probe
	ok := offscreen_case(ws, 980, scale, body)
	case_probe = nil
	testing.expectf(t, probe.captured > 0 && probe.completed == 1,
		"fault %v at %dx: %d captures, %d completed bodies", fail, scale, probe.captured, probe.completed)
	testing.expectf(t, ok == (fail == {}), "fault %v at %dx: reported %v", fail, scale, ok)
	for r in Case_Resource {
		want := r == .Book || r == .Scans ? int(r in books) : 1
		testing.expectf(t, probe.acquired[r] == want && probe.released[r] == want,
			"fault %v: %v acquired %d released %d, want %d", fail, r, probe.acquired[r], probe.released[r], want)
		testing.expectf(t, probe.fired[r] == int(r in fail), "fault %v: %v fired %d times", fail, r, probe.fired[r])
	}
	testing.expectf(t, !ws.attached && ws.app == nil, "fault %v: the workspace stayed attached", fail)
	testing.expect_value(t, host.destroy(ws), host.Error.None)
}

@(test)
offscreen_teardown_reports_every_failure :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	doc, open_err, resource := demo.open()
	if !testing.expect(t, open_err == .None && resource == .None) {return}
	defer pdf.close(&doc)
	// The Scans pane has its own source: the two books never share one.
	pages, pages_err, pages_resource := demo.open()
	if !testing.expect(t, pages_err == .None && pages_resource == .None) {return}
	defer pdf.close(&pages)
	base, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	cfg := consumer_config("", "", &doc, pdf.page_source(pages))

	// The panes of the Reader journey: every teardown follows its successful captures.
	reading: [len(base) + 2]host.Pane_Spec
	copy(reading[:], base[:])
	reading[1].doc_text = demo.MARKDOWN
	reading[2].rich_text = demo.RICH
	reading[len(base)] = {kind = .Reader, title = "Reader", width = base[0].width}
	reading[len(base) + 1] = {kind = .Catalog, title = "Catalog", width = base[0].width}
	for fail in ([4]bit_set[Case_Resource]{{}, {.Host}, {.Book}, {.Fixture}}) {
		teardown_case(t, cfg, reading[:], case_journey, fail, {.Book}, 1)
	}
	teardown_case(t, cfg, reading[:], case_journey, {}, {.Book}, 2)

	// Both books open: a failure of the first close does not skip the second.
	both := [4]host.Pane_Spec {
		base[0],
		{kind = .Reader, title = "Reader", width = base[0].width},
		{kind = .Catalog, title = "Catalog", width = base[0].width},
		{kind = .Scans, title = "Scans", width = base[0].width},
	}
	for fail in ([4]bit_set[Case_Resource]{{}, {.Book}, {.Scans}, {.Book, .Scans}}) {
		teardown_case(t, cfg, both[:], scans_frame, fail, {.Book, .Scans}, 1)
	}

	// The App is refused: the fixture, the only acquisition, is released.
	ws, ws_err := new(host.Workspace)
	if !testing.expect_value(t, ws_err, nil) {return}
	defer free(ws)
	if !testing.expect_value(t, host.init(ws, cfg, both[:]), host.Error.None) {return}
	d := Deny_App{backing = context.allocator}
	probe: Case_Probe
	// lifetime: the thread-local probe borrows this frame's `probe`; it is cleared below, before return.
	case_probe = &probe
	{
		context.allocator = {deny_app_proc, &d}
		testing.expect(t, !offscreen_case(ws, 980, 1, attached_only))
	}
	case_probe = nil
	testing.expect_value(t, d.fired, 1)
	testing.expect_value(t, probe.released[.Fixture], 1)
	testing.expect_value(t, probe.acquired[.App], 0)
	testing.expect_value(t, host.destroy(ws), host.Error.None)
}
