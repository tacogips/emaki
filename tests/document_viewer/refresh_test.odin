#+build darwin
#+test
package viewer_test

// Hidden check of live source replacement in the running read-only viewer. The run is
// unattended: the window is created but never ordered, shown, made key or activated.
// Synthetic events go to the exact native view from Gekko's unattended service, one
// phase per completed frame. Rows are read by selecting the visible row under the top
// edge and copying it to a local sink, never the system clipboard. Expected row numbers
// come from the fixed text, not from the viewer.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import native "../../odin/document_host/native"
import win "../../vendor/gekko/window"

REFRESH_BASE :: 3

Refresh_Probe :: struct {
	turns, phase: int,
	mark: u32,
	ctl: ^native.Viewer_Source,
	alloc: runtime.Allocator,
	last: string, // owned clone of the latest copy
	copies: int,
	missed_copies, inexact_copies: int, // row reads that did not yield one whole fixed row
	sink_tried: bool,
	sink_outcome: native.Replace_Outcome,
	scrolled, resized, resized_early: bool,
	row0, row1, row2, row3, row4, row5: int, // logical line numbers read from rendered rows
	letter0, letter1, letter2, letter3, letter5: u8,
	staged_row: int, // row read after commit, before any draw of the new source
	staged_letter: u8,
	committed, stale, duplicate, copied, malformed, corrected, maxv, missing: native.Replace_Outcome,
	committed_version, stale_version, malformed_version, corrected_version, max_version: u64,
	close_outcome: native.Replace_Outcome,
	final_version: u64,
	buffer_a, buffer_b: [dynamic]u8,
	exhausted, stopped, not_inert: bool,
	calls_after_stop: int,
}

refresh_capture :: proc(user: rawptr, text: string) -> bool {
	p := (^Refresh_Probe)(user)
	p.copies += 1
	delete(p.last, p.alloc)
	p.last = strings.clone(text, p.alloc)
	if !p.sink_tried {
		// A sink callback is guarded: it can never replace the source.
		p.sink_tried = true
		p.sink_outcome, _ = native.replace_source(p.ctl, {version = 99, source = {text = "x", language = .Markdown}})
	}
	return true
}

// Lines "<letter>NN 東京 word". Lines below head are long and wrap.
refresh_doc :: proc(letter: u8, lines, head: int) -> [dynamic]u8 {
	b := make([dynamic]u8, 0, 16384)
	filler, _ := strings.repeat("wrap ", 90, context.temp_allocator)
	for i in 0 ..< lines {
		if i < head {
			append(&b, ..transmute([]u8)fmt.tprintf("%c%02d %s\n", letter, i, filler))
		} else {
			append(&b, ..transmute([]u8)fmt.tprintf("%c%02d 東京 word\n", letter, i))
		}
	}
	return b
}

refresh_row :: proc(p: ^Refresh_Probe, view: ^NS.Object, num: NS.Integer) -> (letter: u8, line: int) {
	y, right := anchor_top_y(view), anchor_right_x(view)
	// A failed copy must never leave an earlier row to be read again.
	delete(p.last, p.alloc)
	p.last = ""
	before := p.copies
	mouse(view, num, .LeftMouseDown, 1, y, {}, 1)
	mouse(view, num, .LeftMouseDragged, right, y, {}, 1)
	mouse(view, num, .LeftMouseUp, right, y, {}, 1)
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	if p.copies != before + 1 {p.missed_copies += 1;return 0, -1}
	t := p.last
	if len(t) < 3 || t[1] < '0' || t[1] > '9' || t[2] < '0' || t[2] > '9' {p.inexact_copies += 1;return 0, -1}
	letter, line = t[0], int(t[1] - '0') * 10 + int(t[2] - '0')
	// Every row read here is unwrapped, so the copy is exactly its fixed text.
	if t != fmt.tprintf("%c%02d 東京 word", letter, line) {p.inexact_copies += 1;return 0, -1}
	return
}

poison :: proc(b: ^[dynamic]u8) {
	for &c in b^ {c = 'Z'}
}

refresh_drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Refresh_Probe)(user)
	NS.scoped_autoreleasepool()
	if p.stopped {p.calls_after_stop += 1;return}
	p.turns += 1
	if p.turns > TURN_BUDGET {
		p.exhausted, p.stopped = true, true
		win.request_close(w)
		return
	}
	snap := win.gpu_snapshot(w)
	if snap.failed != 0 {p.stopped = true;win.request_close(w);return}
	if snap.finished == 0 || (p.phase > 0 && snap.finished <= p.mark) {return}
	st := win.unattended_window_state(w)
	if st.visible || st.key || st.main || !win.unattended_process_inert() {p.not_inert = true}
	view := (^NS.Object)(win.native_view(w))
	wn, _ := win.native_window_number(w)
	n := NS.Integer(wn)
	if view == nil {p.stopped = true;win.request_close(w);return}
	p.mark = snap.finished
	switch p.phase {
	case 0: // the viewer takes its own host focus, never the native one
		mouse(view, n, .LeftMouseDown, 10, anchor_top_y(view), {}, 1)
		mouse(view, n, .LeftMouseUp, 10, anchor_top_y(view), {}, 1)
	case 1:
		_, p.scrolled = win.send_synthetic_scroll(w, -300, 0)
	case 2:
		p.letter0, p.row0 = refresh_row(p, view, n)
	case 3: // versions 3, then stale 2, duplicate 3, a copied control and a bad provider
		p.buffer_b = refresh_doc('B', 100, 8)
		p.committed, p.committed_version = native.replace_source(p.ctl, {version = REFRESH_BASE, source = {text = string(p.buffer_b[:]), language = .Markdown}})
		poison(&p.buffer_b)
		// The committed candidate is already restored. The draw path reapplies the
		// correction, so only a read before the first draw or resize can show that.
		p.staged_letter, p.staged_row = refresh_row(p, view, n)
		p.stale, p.stale_version = native.replace_source(p.ctl, {version = 2, source = {text = "stale", language = .Markdown}})
		p.duplicate, _ = native.replace_source(p.ctl, {version = REFRESH_BASE, source = {text = "dup", language = .Markdown}})
		dup_ctl := p.ctl^
		p.copied, _ = native.replace_source(&dup_ctl, {version = 50, source = {text = "copy", language = .Markdown}})
		p.missing, _ = native.replace_source(p.ctl, {version = 51, source = {text = "x", language = .Markdown}, previews = {{from = 0, to = 1, width = 10, height = 10}}})
		// A resize before the first draw of the new source keeps the original row.
		p.resized_early = win.resize_content_by(w, 0, -20)
	case 4:
		p.letter1, p.row1 = refresh_row(p, view, n)
	case 5:
		p.resized = win.resize_content_by(w, -80, 0)
	case 6:
		p.letter2, p.row2 = refresh_row(p, view, n)
	case 7: // malformed 4 keeps the previous content and the version, corrected 4 commits
		bad := "ab\xff\n" // invalid UTF-8 is refused by the Host
		p.malformed, p.malformed_version = native.replace_source(p.ctl, {version = 4, source = {text = bad, language = .Markdown}})
		p.buffer_a = refresh_doc('C', 2, 0)
		p.corrected, p.corrected_version = native.replace_source(p.ctl, {version = 4, source = {text = string(p.buffer_a[:]), language = .Markdown}})
		poison(&p.buffer_a)
	case 8:
		p.letter5, p.row5 = refresh_row(p, view, n)
	case 9: // a long document after the short one
		delete(p.buffer_b)
		p.buffer_b = refresh_doc('D', 100, 0)
		p.maxv, p.max_version = native.replace_source(p.ctl, {version = 5, source = {text = string(p.buffer_b[:]), language = .Markdown}})
	case 10:
		p.letter3, p.row3 = refresh_row(p, view, n)
	case 11: // the maximum version commits and the run closes during its correction
		delete(p.buffer_b)
		p.buffer_b = refresh_doc('E', 100, 0)
		p.close_outcome, p.final_version = native.replace_source(p.ctl, {version = max(u64), source = {text = string(p.buffer_b[:]), language = .Markdown}})
		p.stopped = true
		win.request_close(w)
	}
	p.phase += 1
	if !p.stopped {win.request_display(w)}
}

@(test)
refresh_keeps_logical_row_across_live_replacement :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	a := refresh_doc('A', 80, 0)
	defer delete(a)
	ctl: native.Viewer_Source
	p := Refresh_Probe{ctl = &ctl, alloc = context.allocator}
	defer {
		delete(p.last, p.alloc)
		delete(p.buffer_a)
		delete(p.buffer_b)
	}
	r := native.run_viewer_refreshable(&ctl, {version = 1, source = {text = string(a[:]), language = .Markdown}},
		{title = TITLE, width = 640, height = 420, unattended = true}, {&p, refresh_capture}, driver = {&p, refresh_drive})
	testing.expect(t, r.ok && r.safe)
	testing.expect(t, !p.exhausted && !p.not_inert)
	testing.expect_value(t, p.phase, 12)
	testing.expect_value(t, p.calls_after_stop, 0)
	testing.expect_value(t, r.window.gpu.failed, u32(0))
	testing.expect(t, p.scrolled && p.resized && p.resized_early)
	// The copy sink is guarded work.
	testing.expect_value(t, p.sink_outcome, native.Replace_Outcome.Blocked)
	// Every row read produced one new copy of one whole row.
	testing.expect_value(t, p.missed_copies, 0)
	testing.expect_value(t, p.inexact_copies, 0)
	// Rendered rows: the original logical line stays on top across a replacement
	// whose earlier lines wrap and across a width resize, and the text is the new source.
	testing.expect_value(t, p.letter0, u8('A'))
	testing.expect(t, p.row0 > 0 && p.row0 < 80)
	testing.expect_value(t, p.committed, native.Replace_Outcome.Committed)
	testing.expect_value(t, p.committed_version, u64(REFRESH_BASE))
	testing.expect_value(t, p.staged_letter, u8('B'))
	testing.expect_value(t, p.staged_row, p.row0)
	testing.expect_value(t, p.letter1, u8('B'))
	testing.expect_value(t, p.row1, p.row0)
	testing.expect_value(t, p.letter2, u8('B'))
	testing.expect_value(t, p.row2, p.row0)
	// Ordering and control failures never consume a version or touch the content.
	testing.expect_value(t, p.stale, native.Replace_Outcome.Stale)
	testing.expect_value(t, p.stale_version, u64(REFRESH_BASE))
	testing.expect_value(t, p.duplicate, native.Replace_Outcome.Duplicate)
	testing.expect_value(t, p.copied, native.Replace_Outcome.Bad_Control)
	testing.expect_value(t, p.missing, native.Replace_Outcome.Missing_Provider)
	testing.expect_value(t, p.malformed, native.Replace_Outcome.Invalid_Source)
	testing.expect_value(t, p.malformed_version, u64(REFRESH_BASE))
	testing.expect_value(t, p.corrected, native.Replace_Outcome.Committed)
	testing.expect_value(t, p.corrected_version, u64(4))
	// A short document shows its first line.
	testing.expect_value(t, p.letter5, u8('C'))
	testing.expect_value(t, p.row5, 0)
	testing.expect_value(t, p.maxv, native.Replace_Outcome.Committed)
	testing.expect_value(t, p.max_version, u64(5))
	// The maximum version commits during the last correction and the run still closes.
	testing.expect_value(t, p.close_outcome, native.Replace_Outcome.Committed)
	testing.expect_value(t, p.final_version, max(u64))
	// The short document was at its bottom, so the long replacement follows the bottom.
	testing.expect_value(t, p.letter3, u8('D'))
	testing.expect(t, p.row3 > p.row0)
	// The control expires with the run, and is never reusable.
	out, _ := native.replace_source(&ctl, {version = 1, source = {text = "x", language = .Markdown}})
	testing.expect_value(t, out, native.Replace_Outcome.Bad_Control)
	again := native.run_viewer_refreshable(&ctl, {version = 1, source = {text = "x", language = .Markdown}},
		{title = TITLE, width = 640, height = 420, unattended = true})
	testing.expect(t, !again.ok && again.safe && again.window.failure == .Bad_Config)
	nilctl := native.run_viewer_refreshable(nil, {version = 1}, {title = TITLE, width = 640, height = 420, unattended = true})
	testing.expect(t, !nilctl.ok && nilctl.safe && nilctl.window.failure == .Bad_Config)
	out, _ = native.replace_source(nil, {})
	testing.expect_value(t, out, native.Replace_Outcome.Bad_Control)
}
