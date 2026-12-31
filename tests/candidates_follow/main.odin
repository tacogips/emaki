#+build darwin
package main

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "emaki:composer"
import "emaki:document"
import ed "emaki:editor"
import rc "emaki:rich_commands"
import re "emaki:rich_editor"
import strip "emaki:strip"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"

Probe :: struct {
	// lifetime: run_window owns the workspace and app through the last probe callback.
	ws: ^host.Workspace,
	app: ^sw.App,
	scale: int,
	pane, stage: int,
	calls, baseline: int,
	last_frame_count: int,
	presented_before: u64,
	before_resize: [2]ime.Rect,
	first, before: NS.Rect,
	delta: f64,
	failed, finished, move_ready: bool,
	quiet_moves: int,
}

p: Probe
fake_context: ^NS.Object

expect :: proc(ok: bool, message: string, loc := #caller_location) -> bool {
	if !ok {
		p.failed = true
		fmt.eprintfln("CANDIDATES_FOLLOW_FAIL scale=%d pane=%d stage=%d %v %s", p.scale, p.pane, p.stage, loc, message)
	}
	return ok
}

input_context :: proc "c" (_: rawptr, _: NS.SEL) -> ^NS.Object {return fake_context}
invalidate :: proc "c" (_: rawptr, _: NS.SEL) {p.calls += 1}
discard :: proc "c" (_: rawptr, _: NS.SEL) {}
backing_scale :: proc "c" (self: rawptr, sel: NS.SEL) -> NS.Float {
	if self == scale_window {return NS.Float(p.scale)}
	prior := (proc "c" (rawptr, NS.SEL) -> NS.Float)(original_scale)
	return prior(self, sel)
}

install :: proc(cls: NS.Class) -> bool {
	return host.install_text_client(cls) &&
		bool(ObjC.class_addMethod(cls, intrinsics.objc_find_selector("inputContext"), auto_cast input_context, "@@:"))
}

setup_context :: proc() -> bool {
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiCandidatesFollowContext", 0)
	if cls == nil {return false}
	if !bool(ObjC.class_addMethod(cls, intrinsics.objc_find_selector("invalidateCharacterCoordinates"), auto_cast invalidate, "v@:")) ||
	   !bool(ObjC.class_addMethod(cls, intrinsics.objc_find_selector("discardMarkedText"), auto_cast discard, "v@:")) {
		ObjC.objc_disposeClassPair(cls)
		return false
	}
	ObjC.objc_registerClassPair(cls)
	fake_context = intrinsics.objc_send(^NS.Object, intrinsics.objc_send(^NS.Object, (^NS.Object)(cls), "alloc"), "init")
	return fake_context != nil
}

// The fixture's override applies only to its hidden window. Keep the native
// instance class intact so AppKit can remove its observers during teardown.
scale_method: ObjC.Method
original_scale: ObjC.IMP
scale_window: rawptr // lifetime: Gekko owns the window through close; used only for identity.

set_scale :: proc() -> bool {
	scale_window = rawptr(p.app.native.window)
	scale_method = ObjC.class_getInstanceMethod(intrinsics.objc_find_class("NSWindow"), intrinsics.objc_find_selector("backingScaleFactor"))
	if scale_method == nil {return false}
	original_scale = ObjC.method_setImplementation(scale_method, auto_cast backing_scale)
	return original_scale != nil
}

view :: proc() -> ^NS.Object {return (^NS.Object)(p.app.native.view)}
box :: proc() -> ^host.Pane_Box {return p.ws.boxes[p.pane]}

native_string :: proc(value: string) -> ^NS.Object {
	s := NS.String.alloc()->initWithBytes(raw_data(value), NS.UInteger(len(value)), NS.UTF8StringEncoding)
	if s == nil {return nil}
	return (^NS.Object)(s)->autorelease()
}

authorized :: proc($sel: cstring, value: ^NS.Object = nil) {
	c := &p.ws.text_client
	c.test_view, c.test_payload, c.test_sel = view(), value, intrinsics.objc_find_selector(sel)
}

candidate :: proc() -> NS.Rect {
	mark := intrinsics.objc_send(NS._NSRange, view(), "markedRange")
	actual: NS._NSRange
	result := intrinsics.objc_send(NS.Rect, view(), "firstRectForCharacterRange:actualRange:", NS._NSRange{mark.location, 0}, &actual)
	expect(uint(mark.location) != ime.NOT_FOUND && actual == (NS._NSRange{mark.location, 0}) && result.size.height > 0, "marked range has a native rectangle")
	return result
}

wheel :: proc(dy: i32, history := false) -> f64 {
	b := box()
	body := b.body
	y := body.y + body.h * 0.65
	if history {y = body.y + body.h * 0.25}
	at := [2]f64{body.x + min(80, body.w / 2), y}
	e, ok := win.send_synthetic_scroll(p.app.win, dy, 0, &at)
	expect(ok && e.precise, "synthetic wheel reached the native scroll hook")
	return e.dy
}

present :: proc() {
	sw.host_damage(&p.app.host)
	win.request_display(p.app.win)
}

prepare :: proc() {
	b := box()
	#partial switch b.kind {
	case .Code:
		ed.engine_set_selection(&b.eng, document.selection_cursor(15))
	case .Rich:
		re.dispatch(&b.panel, {kind = .Select, target = {present = true, value = rc.UTF16_Range{15, 15}}})
		expect(re.bridge_sync(&b.bridge) == .None, "Rich selection updates its client")
	case .Stream:
		lines, alloc_err := strings.repeat("row e\n", 80, context.allocator)
		if !expect(alloc_err == nil, "allocate the draft seed") {return}
		defer delete(lines)
		key := p.ws.dec_keys[p.pane]
		id, start_err := host.stream_start(p.ws, key)
		if !expect(start_err == .None, "start a local history entry") {return}
		written, write_err := host.stream_append(p.ws, key, id, lines)
		expect(written && write_err == .None, "seed scrollable history")
		finished, finish_err := host.stream_finish(p.ws, key, id)
		expect(finished && finish_err == .None, "finish the local history entry")
		value := native_string(lines)
		if !expect(value != nil, "allocate draft") {return}
		authorized("insertText:replacementRange:", value)
		intrinsics.objc_send(nil, view(), "insertText:replacementRange:", value, host.missing_range())
		composer.controller_set_selection(&b.stream.controller, document.selection_cursor(15))
	case:
		expect(false, "unexpected view")
	}
	sw.host_damage(&p.app.host)
}

one_frame :: proc(ws: ^host.Workspace, f: win.Frame) -> win.Frame {
	expect(p.calls - p.last_frame_count <= 1, "at most one invalidation per presented frame")
	p.last_frame_count = p.calls
	return f
}

settled :: proc() -> bool {
	ws, h := p.ws, &p.app.host
	return ws.published && ws.published_metrics == ws.metrics && h.lc.ack >= h.lc.demand &&
		sw.lc_occupied(&h.lc) == 0 && h.hits_ok && !h.anim && !h.sched.has && !ws.ime_pending_detach &&
		ws.text_client.owner == box()
}

visible_screen :: proc() -> ime.Rect {
	b := box()
	clip := b.body_clip
	if b.kind == .Rich {
		r := b.panel.text_clip
		clip.x, clip.y, clip.w, clip.h = r.x, r.y, r.width, r.height
	} else if b.kind == .Stream {
		top := max(b.body.y + b.body.h / 2, clip.y)
		clip.h, clip.y = clip.y + clip.h - top, top
	}
	r, ok := ime.view_to_screen(view(), {clip.x, clip.y, clip.w, clip.h})
	expect(ok, "visible pane converts to screen coordinates")
	return r
}

inside :: proc(r: NS.Rect) -> bool {
	clip := visible_screen()
	x, y := f64(r.origin.x), f64(r.origin.y)
	return x >= clip.x && y >= clip.y && x + f64(r.size.width) <= clip.x + clip.w &&
		y + f64(r.size.height) <= clip.y + clip.h
}

tick :: proc(ws: ^host.Workspace, app: ^sw.App, now: u64) -> bool {
	p.ws, p.app = ws, app
	if ws.failed || app.host.failed || p.failed || now > 60000 {
		expect(!ws.failed && !app.host.failed && now <= 60000, "workspace remained live until the fixture finished")
		win.request_close(app.win)
		return false
	}
	if !app.host.active {
		host.workspace_focus(app.win, app, true)
		return true
	}
	if scale_method == nil {
		expect(set_scale(), "install the backing scale on the hidden window")
		expect(win.resize_content_by(app.win, 1, 0), "force a fresh metric sample")
		return true
	}
	if !settled() {return true}
	NS.scoped_autoreleasepool()
	switch p.stage {
	case 0:
		p.baseline = p.calls
		expect(ws.metrics.scale == f64(p.scale) && ws.metrics.pixel_w == int(ws.metrics.width) * p.scale &&
		       ws.metrics.pixel_h == int(ws.metrics.height) * p.scale, "the frame uses the requested backing pixels")
		wheel(-5)
		present()
	case 1:
		expect(p.calls == p.baseline, "unmarked scroll stayed silent")
		wheel(5000)
		prepare()
	case 2:
		value := native_string("かな")
		if !expect(value != nil, "allocate marked text") {return true}
		authorized("setMarkedText:selectedRange:replacementRange:", value)
		intrinsics.objc_send(nil, view(), "setMarkedText:selectedRange:replacementRange:", value, NS._NSRange{2, 0}, host.missing_range())
		// Stream reveals the selected row on delivery. Start the journey at
		// the same reachable top that the return wheel will use.
		if box().kind == .Stream {wheel(5000)}
		p.baseline = p.calls
		present()
	case 3:
		expect(p.calls == p.baseline + 1, "the first marked frame invalidated once")
		p.first = candidate()
		expect(inside(p.first), "the first caret is inside the pane")
		p.baseline = p.calls
		present()
	case 4:
		expect(p.calls == p.baseline && candidate() == p.first, "unchanged frame stayed silent")
		p.delta = -wheel(-5)
		present()
	case 5:
		r := candidate()
		expect(p.calls == p.baseline + 1, "scroll frame invalidated once")
		expect(r.origin.x == p.first.origin.x && f64(r.origin.y - p.first.origin.y) == p.delta, "wheel moved the reported caret by its exact point delta")
		p.baseline, p.before = p.calls, r
		p.delta = -wheel(-3) - wheel(-4)
		present()
	case 6:
		r := candidate()
		expect(p.calls == p.baseline + 1 && f64(r.origin.y-p.before.origin.y) == p.delta, "two wheel events in one frame were coalesced")
		p.baseline, p.before = p.calls, r
		wheel(-4)
		wheel(4)
		present()
	case 7:
		expect(p.calls == p.baseline && candidate() == p.before, "scrolling back before presentation stayed silent")
		clip := visible_screen()
		hidden := clip.y + clip.h - f64(p.before.origin.y) - f64(p.before.size.height)/2
		wheel(-i32(hidden))
		present()
	case 8:
		r := candidate()
		expect(p.calls == p.baseline + 1 && inside(r) && r.size.height > 0 && r.size.height < p.first.size.height, "partly hidden row reports its visible height")
		p.baseline = p.calls
		wheel(-500)
		present()
	case 9:
		r := candidate()
		expect(p.calls == p.baseline + 1 && inside(r) && r.size.height == 1 && r.origin.x == p.first.origin.x,
			fmt.tprintf("hidden row reports its column on the nearest edge: %v -> %v in %v, count %d -> %d", p.first, r, visible_screen(), p.baseline, p.calls))
		p.baseline, p.before = p.calls, r
		wheel(-5)
		present()
	case 10:
		expect(p.calls == p.baseline && candidate() == p.before, "further scrolling offscreen keeps the same edge")
		wheel(5000)
		present()
	case 11:
		expect(p.calls == p.baseline + 1 && candidate() == p.first, "scroll back restores the original answer")
		p.baseline = p.calls
		if box().kind == .Stream {
			a := &box().stream.adapter
			y := a.history_layout.index.scroll_y
			wheel(5, true)
			expect(a.history_layout.index.scroll_y < y, "the Stream history actually scrolled")
		}
		present()
	case 12:
		expect(p.calls == p.baseline && candidate() == p.first, "no draft movement from a history wheel")
		// Wait for a quiet service turn after the last explicit frame request.
		// This isolates the move from any redraw already queued by the wheel.
		submitted := u64(win.gpu_snapshot(app.win).submitted)
		if !p.move_ready || submitted != p.presented_before {
			p.move_ready = true
			p.presented_before = submitted
			return true
		}
		p.move_ready = false
		p.before = candidate()
		obj := (^NS.Object)(app.native.window)
		frame := intrinsics.objc_send(NS.Rect, obj, "frame")
		intrinsics.objc_send(nil, obj, "setFrameOrigin:", NS.Point{frame.origin.x + 30, frame.origin.y + 20})
	case 13:
		r := candidate()
		submitted := u64(win.gpu_snapshot(app.win).submitted)
		expect(p.calls == p.baseline + 1 && r.origin.x == p.before.origin.x + 30 && r.origin.y == p.before.origin.y + 20,
			"the window move invalidated once with its exact translation")
		// The forced 1x backing factor can queue a display during the move.
		// Verify the no-frame path whenever AppKit leaves the window idle.
		if submitted == p.presented_before {p.quiet_moves += 1}
		p.presented_before = submitted
		p.baseline, p.last_frame_count = p.calls, p.calls
		p.before_resize = ws.follow.seen
		expect(win.resize_content_by(app.win, 40, 32), "resize the hidden window")
		present()
	case 14:
		r := candidate()
		expect(inside(r), "resized caret stays inside")
		anchor := p.ws.follow.seen[0]
		expect(anchor == (ime.Rect{f64(r.origin.x), f64(r.origin.y), f64(r.size.width), f64(r.size.height)}), "the resized frame matches the fresh native query")
		frames := u64(win.gpu_snapshot(app.win).submitted) - p.presented_before
		notifications := p.calls - p.baseline
		changed := ws.follow.seen != p.before_resize
		expect(frames > 0 && notifications >= (1 if changed else 0) && u64(notifications) <= frames,
			"resize follows the new anchors within its committed frames")
		if frames == 1 {
			expect(notifications == (1 if changed else 0), "a single resized frame follows only changed anchors")
		}
	case 15:
		p.baseline, p.before = p.calls, candidate()
		if p.pane == 0 {
			b := box()
			at := [2]f64{b.body.x + min(80, b.body.w / 2), b.body.y + b.body.h / 2}
			// Gekko's synthetic event helper has no terminal phase. The strip
			// wheel hook accepts a completed burst with the column left focused.
			snap := app.host.ctl.cfg.wheel_snap
			app.host.ctl.cfg.wheel_snap = .Free
			slid := sw.host_wheel(&app.host, {pos=at, dx=-18, precise=true, ended=true}, now)
			app.host.ctl.cfg.wheel_snap = snap
			expect(slid, "horizontal wheel moved the strip")
			present()
		}
	case 16:
		r := candidate()
		anchor := ws.follow.seen[0]
		if p.pane == 0 {expect(p.calls > p.baseline, "the slide moved the marked caret")}
		expect(inside(r) && anchor == (ime.Rect{f64(r.origin.x), f64(r.origin.y), f64(r.size.width), f64(r.size.height)}),
			"the strip slide publishes its last native caret")
		p.baseline, p.before = p.calls, r
		if box().kind != .Stream {
			line := native_string("\n")
			if !expect(line != nil, "allocate the edit above the mark") {return true}
			authorized("insertText:replacementRange:", line)
			intrinsics.objc_send(nil, view(), "insertText:replacementRange:", line, NS._NSRange{0, 0})
			present()
		}
	case 17:
		if box().kind != .Stream {
			if intrinsics.objc_send(bool, view(), "hasMarkedText") {
				r := candidate()
				expect(p.calls == p.baseline + 1 && r.origin.x == p.before.origin.x &&
					r.origin.y == p.before.origin.y - p.before.size.height, "one inserted line moves an ongoing mark by one row")
			} else {
				expect(p.calls == p.baseline && !ws.follow.valid, "an edit that ends the mark stayed silent")
			}
		}
		authorized("unmarkText")
		intrinsics.objc_send(nil, view(), "unmarkText")
		p.baseline = p.calls
		wheel(-5)
		present()
	case 18:
		expect(p.calls == p.baseline && !p.ws.follow.valid, "unmarked frame after the scroll stayed silent")
		if box().kind != .Code {
			p.stage = 21
			present()
		} else {
			e := &box().eng
			ed.engine_set_selection(e, document.selection_cursor(uint(len(ed.engine_text(e)) - 9)))
			wheel(-5000)
			present()
		}
	case 19:
		value := native_string("かな")
		if !expect(value != nil, "allocate the mark near the bottom") {return true}
		authorized("setMarkedText:selectedRange:replacementRange:", value)
		intrinsics.objc_send(nil, view(), "setMarkedText:selectedRange:replacementRange:", value, NS._NSRange{2, 0}, host.missing_range())
		present()
	case 20:
		p.before, p.baseline = candidate(), p.calls
		expect(inside(p.before) && p.before.size.height > 1, "the second Code mark starts visible")
		wheel(5000)
		present()
	case 21:
		r := candidate()
		clip := visible_screen()
		expect(p.calls == p.baseline + 1 && r.origin.x == p.before.origin.x &&
			f64(r.origin.y) == clip.y && r.size.height == 1, "Code reports its gutter-adjusted column on the bottom edge")
		authorized("unmarkText")
		intrinsics.objc_send(nil, view(), "unmarkText")
		present()
	case 22:
		p.pane += 1
		p.stage = -1
		if p.pane == 3 {
			if p.scale == 2 {expect(p.quiet_moves > 0, "the service followed a move without a frame")}
			p.finished = true
			win.request_close(app.win)
			return false
		}
		expect(host.focus(ws, ws.dec_keys[p.pane], now) == .None, "switch to the next view")
	}
	p.stage += 1
	return true
}

verdict :: proc(ws: ^host.Workspace, app: ^sw.App, r: win.Result) -> bool {
	expect(ws.text_client.owner == nil && !ws.ime_registered, "the text client detached")
	expect(r.gpu.submitted == r.gpu.finished && r.gpu.failed == 0, "all hidden draws retired")
	return !p.failed
}

main :: proc() {
	if len(os.args) != 2 || os.args[1] != "1" && os.args[1] != "2" {os.exit(2)}
	p.scale = 1 if os.args[1] == "1" else 2
	NS.scoped_autoreleasepool()
	if !setup_context() {os.exit(1)}
	defer fake_context->release()
	defer {
		if original_scale != nil {ObjC.method_setImplementation(scale_method, original_scale)}
		scale_window = nil
	}
	lines, alloc_err := strings.repeat("row e\n", 80, context.allocator)
	if alloc_err != nil {os.exit(1)}
	defer delete(lines)
	specs := [?]host.Pane_Spec{
		{kind=.Code, title="Code", width=strip.proportion(2, 5), code_text=lines},
		{kind=.Rich, title="Rich", width=strip.proportion(2, 5), rich_text=lines},
		{kind=.Stream, title="Stream", width=strip.proportion(2, 5)},
	}
	ws: host.Workspace
	if host.init(&ws, {requested_title="Code"}, specs[:]) != .None {os.exit(1)}
	report, ok := host.run_window(&ws, {title="Emaki candidates follow", width=1200, height=480, smoke=true,
		smoke_installer=install, smoke_frame=one_frame, tick=tick, verdict=verdict,
		inert_required={.Init, .Service, .Draw, .Close}})
	clean := host.destroy(&ws)
	if !ok || p.failed || !p.finished || clean != .None || report.released != len(specs) || report.failed != 0 {
		fmt.eprintfln("CANDIDATES_FOLLOW scale=%d pane=%d stage=%d calls=%d report=%v clean=%v finished=%v",
			p.scale, p.pane, p.stage, p.calls, report, clean, p.finished)
		os.exit(1)
	}
	fmt.printfln("CANDIDATES_FOLLOW_OK %d move_without_frame=%d", p.scale, p.quiet_moves)
}
