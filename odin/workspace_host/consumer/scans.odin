#+build darwin
package main

// The scans user journey of the workspace consumer: an explicit `--images DIR` opens one
// ordered page source through emaki:scan_reader, reports its failures and warnings on
// stderr, and shows it as the reader-only Scans pane.

import "core:fmt"
import "core:time"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import pdf "emaki:pdf_source"
import scans "emaki:scan_reader"
import gt "../../../vendor/gekko/gputest"
import win "../../../vendor/gekko/window"

Warning_Count :: struct {
	count: int,
}

warning_sink :: proc(user: rawptr, w: scans.Warning) {
	(^Warning_Count)(user).count += 1
	fmt.eprintfln("emaki: warning: %s: %s (%v)", w.path, w.reason, w.kind)
}

// Open the directory. Failures are reported with the offending path or sorted index and
// leave no source. Warnings never fail the open.
open_scans :: proc(dir: string) -> (src: scans.Source, ok: bool) {
	counter := new(Warning_Count)
	defer free(counter)
	opened, err := scans.open(dir, {user = counter, emit = warning_sink})
	defer scans.error_destroy(&err)
	if err.status == .None {return opened, true}
	#partial switch err.status {
	case .Empty:
		fmt.eprintfln("emaki: no page images found in %s", dir)
	case .Image:
		fmt.eprintfln("emaki: cannot open page images: %s: page %d: %v", err.path, err.index, err.image)
	case:
		fmt.eprintfln("emaki: cannot open page images: %s: %v", dir, err.status)
	}
	return {}, false
}

scans_offscreen :: proc(specs: []host.Pane_Spec, title: string, doc: ^pdf.Source, src: scans.Source) -> bool {
	for scale in 1..=2 {
		ws: host.Workspace
		if host.init(&ws, consumer_config(title, "", doc, scans.source(src)), specs) != .None {return false}
		ok := offscreen_case(&ws, 980, scale)
		if host.destroy(&ws) != .None || !ok {return false}
	}
	return true
}

// Capture until the frame is settled and the reader has no work outstanding.
settled_capture :: proc(ws: ^host.Workspace, f: ^gt.Fixture, m: win.Metrics, seq: ^u32, now: ^u64) -> (pixels: []u8, ok: bool) {
	h := &ws.app.host
	for _ in 0 ..< 100 {
		now^ += 100
		seq^ += 1
		px, captured := capture(ws, f, m, seq^, now^)
		if !captured {return nil, false}
		if px != nil && !host.book_busy(&ws.scans) {return px, true}
		delete(px)
		for _ in 0 ..< 2000 {
			if !host.book_busy(&ws.scans) {break}
			host.book_service(ws)
			time.sleep(time.Millisecond)
		}
		sw.host_damage(h)
	}
	return nil, false
}

// Average of the central 8x8 block of the Scans body. Pixels are BGRA.
body_center :: proc(b: ^host.Pane_Box, px: []u8, m: win.Metrics) -> (rgb: [3]int, ok: bool) {
	r := b.body_clip
	scale := int(m.scale)
	cx, cy := int(r.x + r.w / 2) * scale, int(r.y + r.h / 2) * scale
	if cx < 4 || cy < 4 || cx + 4 > m.pixel_w || cy + 4 > m.pixel_h {return}
	for y in cy - 4 ..< cy + 4 {
		for x in cx - 4 ..< cx + 4 {
			i := (y * m.pixel_w + x) * 4
			if px[i + 3] != 255 {return}
			rgb += {int(px[i + 2]), int(px[i + 1]), int(px[i])}
		}
	}
	return rgb / 64, true
}

// Drive the real host keys on the focused Scans pane. Each observation prints the page
// index and the displayed color so that the caller can compare it with independently
// generated fixtures. Bounds are checked here against the reader's own count.
scans_pixels :: proc(ws: ^host.Workspace, f: ^gt.Fixture, m: win.Metrics) -> (end_now: u64, end_seq: u32, ok: bool) {
	h := &ws.app.host
	now, seq := u64(1), u32(0)
	if host.focus_title(ws, "Scans", now) != .None {return}
	r := &ws.scans.pages.reader
	count := int(r.count)
	if count == 0 || r.cur != 0 {return}
	var_box: ^host.Pane_Box
	for b in ws.boxes[:ws.nboxes] {
		if b.kind == .Scans {var_box = b}
	}
	if var_box == nil {return}
	// Down to the end, one more Down at the endpoint, then Up to the start and one more.
	Step :: struct {
		code:     u16,
		expected: int,
	}
	steps := make([dynamic]Step, 0, 2 * count + 2)
	defer delete(steps)
	append(&steps, Step{0, 0})
	for i in 1 ..< count {append(&steps, Step{125, i})}
	append(&steps, Step{125, count - 1})
	for i := count - 2; i >= 0; i -= 1 {append(&steps, Step{126, i})}
	append(&steps, Step{126, 0})
	for step, n in steps {
		if step.code != 0 {
			if !sw.host_key(h, {code = step.code}, now) {return}
		}
		if int(r.cur) != step.expected {
			fmt.eprintfln("SCANS_FAIL step=%d expected=%d actual=%d", n, step.expected, r.cur)
			return
		}
		sw.host_damage(h)
		px, captured := settled_capture(ws, f, m, &seq, &now)
		defer delete(px)
		if !captured || ws.failed || h.failed || len(px) != m.pixel_w * m.pixel_h * 4 {return}
		rgb, sampled := body_center(var_box, px, m)
		if !sampled {return}
		fmt.printfln("SCANS_PAGE scale=%d step=%d index=%d count=%d rgb=%d,%d,%d", int(m.scale), n, r.cur, count, rgb.x, rgb.y, rgb.z)
	}
	return now, seq, h.lc.created == h.lc.released
}
