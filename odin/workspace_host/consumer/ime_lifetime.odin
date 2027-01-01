#+build darwin
package main

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "core:fmt"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import re "emaki:rich_editor"
import ime "../../../vendor/gekko/ime"
import win "../../../vendor/gekko/window"

// Only the smoke class intercepts interpretation. Its inherited keyDown:
// still runs the actual session pin and the workspace dispatch bracket.
smoke_install :: proc(cls: NS.Class) -> bool {
	return host.install_text_client(cls) && install_navigation_probe(cls) && bool(ObjC.class_addMethod(cls,
		ObjC.sel_registerName("interpretKeyEvents:"), auto_cast smoke_interpret, "v@:@"))
}

smoke_frame :: proc(ws: ^host.Workspace, frame: win.Frame) -> win.Frame {
	s := (^Smoke)(ws.cfg.user)
	f := frame
	p := &s.pixels
	if (p.phase == 1 || p.phase == 2) && !p.seen && frame.metrics != p.previous {
		p.seen = true
		b := ws.boxes[2]
		view := (^NS.Object)(ws.app.native.view)
		p.rejected = frame.metrics == p.expected && ws.metrics == p.expected &&
		             !ws.published && b.panel.vp.metrics == p.previous &&
		             !host.current_body(b,p.at) && refuses_queries(view)
	}
	if s.successor.revision != 0 && frame.metrics == s.original {
		if !s.stale_sent {
			s.stale_sent = true
		} else {
			if !s.stale_rejected {
				s.stale_rejected = !ws.published && ws.metrics == s.successor &&
				                   ws.boxes[2].panel.vp.metrics == s.original &&
				                   !host.current_body(ws.boxes[2],p.at) &&
				                   refuses_queries((^NS.Object)(ws.app.native.view))
				p.completions = u64(ws.app.host.cnt.completions)
			}
			f.metrics = s.successor
		}
	}
	return f
}

refuses_queries :: proc(view: ^NS.Object) -> bool {
	w := win.bound_window(view)
	if w == nil {return false}
	app := (^sw.App)(w.user)
	ws := (^host.Workspace)(app.cfg.user)
	layouts, generation, published := app.host.cnt.layout_calls,ws.published_generation,ws.published
	when host.QUERY_FIXTURE {host.query_calls = {}}
	if !missing_queries(view) {return false}
	when host.QUERY_FIXTURE {
		if host.query_calls != ([3]int{}) {return false}
	}
	return layouts == app.host.cnt.layout_calls && generation == ws.published_generation && published == ws.published
}

stopped_queries :: proc(ws: ^host.Workspace) -> bool {
	view := (^NS.Object)(ws.app.native.view)
	return ws.app.win.stopped && win.bound_window(view) == ws.app.win && refuses_queries(view)
}

missing_queries :: proc(view: ^NS.Object) -> bool {
	nf := host.missing_range()
	// While bound, Gekko repeats the last range answers for a denied query.
	if ime.bound_session(rawptr(view)) == nil &&
	   (intrinsics.objc_send(bool,view,"hasMarkedText") ||
	    intrinsics.objc_send(NS._NSRange,view,"selectedRange") != nf ||
	    intrinsics.objc_send(NS._NSRange,view,"markedRange") != nf) {return false}
	r, actual := NS._NSRange{0,1}, NS._NSRange{}
	sub := intrinsics.objc_send(^NS.Object,view,"attributedSubstringForProposedRange:actualRange:",r,&actual)
	if sub != nil || actual != nf {return false}
	if intrinsics.objc_send(^NS.Object,view,"attributedSubstringForProposedRange:actualRange:",r,(^NS._NSRange)(nil)) != nil {return false}
	actual = {}
	rect := intrinsics.objc_send(NS.Rect,view,"firstRectForCharacterRange:actualRange:",r,&actual)
	if (rect != NS.Rect{}) || actual != nf {return false}
	if intrinsics.objc_send(NS.Rect,view,"firstRectForCharacterRange:actualRange:",r,(^NS._NSRange)(nil)) != rect {return false}
	return intrinsics.objc_send(NS.UInteger,view,"characterIndexForPoint:",NS.Point{}) == nf.location
}

// Round-trip the marked glyph through AppKit screen coordinates on each
// publication. Neither query may depend on the optional actual-range output.
current_queries :: proc(view: ^NS.Object) -> bool {
	when host.QUERY_FIXTURE {host.query_calls = {}}
	if !intrinsics.objc_send(bool,view,"hasMarkedText") {return false}
	r := intrinsics.objc_send(NS._NSRange,view,"markedRange")
	if r.length != 1 || r.location == host.missing_range().location {return false}
	sel := intrinsics.objc_send(NS._NSRange,view,"selectedRange")
	if sel.location != r.location+1 || sel.length != 0 {return false}
	actual := host.missing_range()
	rect: NS.Rect
	for out in ([2]^NS._NSRange{&actual,nil}) {
		sub := intrinsics.objc_send(^NS.AttributedString,view,"attributedSubstringForProposedRange:actualRange:",r,out)
		if sub == nil || sub->string()->odinString() != "仮" || (out != nil && actual != r) {return false}
		actual = host.missing_range()
		got := intrinsics.objc_send(NS.Rect,view,"firstRectForCharacterRange:actualRange:",r,out)
		if got.size.height <= 0 {return false}
		if out != nil {
			if actual.location != r.location || actual.length > r.length {return false}
			rect = got
		} else if got != rect {return false}
	}
	point := rect.origin
	point.y += rect.size.height/2
	if intrinsics.objc_send(NS.UInteger,view,"characterIndexForPoint:",point) != r.location {return false}
	when host.QUERY_FIXTURE {
		if host.query_calls != ([3]int{8,2,1}) {return false}
	}
	return true
}

smoke_interpret :: proc "c" (self: rawptr,_: NS.SEL,events: rawptr) {
	w := win.bound_window(self)
	if w == nil || events == nil {return}
	context = w.ctx
	app := (^sw.App)(w.user)
	ws := (^host.Workspace)(app.cfg.user)
	s := (^Smoke)(ws.cfg.user)
	view := (^NS.Object)(self)
	session := ime.bound_session(self)
	// The Code pane interprets too. Commit the synthetic event characters
	// without consulting the input source of this machine.
	if b := ws.text_client.owner; b != nil && b.kind == .Code {
		event := intrinsics.objc_send(^NS.Object,(^NS.Object)(events),"firstObject")
		chars := intrinsics.objc_send(^NS.Object,event,"characters")
		c := &ws.text_client
		c.test_view,c.test_payload,c.test_sel = self,chars,intrinsics.objc_find_selector("insertText:replacementRange:")
		intrinsics.objc_send(nil,view,"insertText:replacementRange:",chars,host.missing_range())
		return
	}
	s.interpretations += 1
	if session == nil || session.pins == 0 || !ws.st.panes[2].ime_pinned ||
	   !current_queries(view) {return}
	if s.stage == 0 {
		host.workspace_focus(w,app,false)
	} else {
		if ws.metrics.revision == max(u64) {return}
		s.original, s.successor = ws.metrics,ws.metrics
		s.successor.revision += 1
		host.workspace_resize(w,app,s.successor)
	}
	same_binding := session.pins != 0 && ime.bound_session(self) == session
	if s.stage == 0 {
		s.refused = same_binding && !app.host.active && current_queries(view)
	} else {
		s.refused = same_binding && refuses_queries(view)
	}
}

probe_interpretation :: proc(ws: ^host.Workspace,s: ^Smoke) -> bool {
	NS.scoped_autoreleasepool()
	b := ws.boxes[2]
	view := (^NS.Object)(ws.app.native.view)
	c := &ws.text_client
	if c.owner != b || !ws.published {return false}
	if s.stage == 1 && s.pixels.phase != 3 {return pixel_step(ws,&s.pixels)}
	if s.stage == 2 {
		if !s.stale_rejected || ws.metrics != s.successor || b.panel.vp.metrics != s.successor ||
		   u64(ws.app.host.cnt.completions) <= s.pixels.completions ||
		   !host.current_body(b,s.pixels.at) || !current_queries(view) {return false}
		c.test_view,c.test_payload,c.test_sel = view,nil,intrinsics.objc_find_selector("cancelOperation:")
		intrinsics.objc_send(nil,view,"cancelOperation:",rawptr(nil))
		s.stage += 1
		fmt.eprintln("workspace IME held pinned text through key loss and rejected stale queries during resize")
		return !host.composing(ws) && re.state(&b.panel).content.text == ws.specs[2].rich_text
	}
	obj := test_string("仮")
	c.test_view,c.test_payload,c.test_sel = view,obj,intrinsics.objc_find_selector("setMarkedText:selectedRange:replacementRange:")
	intrinsics.objc_send(nil,view,"setMarkedText:selectedRange:replacementRange:",obj,NS._NSRange{1,0},host.missing_range())
	if !host.composing(ws) {return false}
	cs := test_string("\r")
	event := intrinsics.objc_send(^NS.Object,(^NS.Object)(intrinsics.objc_find_class("NSEvent")),
		"keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
		NS.UInteger(10),NS.Point{},NS.UInteger(0),f64(0),NS.Integer(ws.app.native.window->windowNumber()),
		rawptr(nil),cs,cs,bool(false),u16(36))
	if event == nil {return false}
	s.refused = false
	c.test_view,c.test_payload,c.test_sel = view,event,intrinsics.objc_find_selector("keyDown:")
	intrinsics.objc_send(nil,view,"keyDown:",event)
	if s.interpretations != s.stage+1 || !s.refused || b.bridge.session.pins != 0 || ws.st.panes[2].ime_pinned {return false}
	if s.stage == 0 {
		if c.owner != b || ime.bound_session(view) != &b.bridge.session ||
		   !host.composing(ws) || !current_queries(view) {return false}
		host.workspace_focus(ws.app.win,ws.app,true)
		c.test_view,c.test_payload,c.test_sel = view,nil,intrinsics.objc_find_selector("cancelOperation:")
		intrinsics.objc_send(nil,view,"cancelOperation:",rawptr(nil))
		if host.composing(ws) || re.state(&b.panel).content.text != ws.specs[2].rich_text {return false}
	}
	s.stage += 1
	return true
}

// Change just the acquired texture width, then restore automatic sizing.
// Observe invalidation before encoding and require recovery after completion.
Pixel_Probe :: struct {
	phase: int,
	at: [2]f64,
	previous, expected: win.Metrics,
	seen, rejected: bool,
	completions: u64,
}

pixel_step :: proc(ws: ^host.Workspace, p: ^Pixel_Probe) -> bool {
	b := ws.boxes[2]
	view := (^NS.Object)(ws.app.native.view)
	c := &ws.text_client
	count := u64(ws.app.host.cnt.completions)
	if p.phase == 0 {
		r := b.body_clip
		p.at = {r.x+30,r.y+16}
		obj := test_string("仮")
		c.test_view,c.test_payload,c.test_sel = view,obj,intrinsics.objc_find_selector("setMarkedText:selectedRange:replacementRange:")
		intrinsics.objc_send(nil,view,"setMarkedText:selectedRange:replacementRange:",obj,NS._NSRange{1,0},host.missing_range())
	} else {
		if !p.seen || count <= p.completions {return true}
		if !p.rejected || ws.metrics != p.expected {return false}
	}
	if !host.composing(ws) || !current_queries(view) ||
	   !host.current_body(b,p.at) || b.panel.vp.metrics != ws.metrics {return false}
	p.phase += 1
	if p.phase == 3 {
		c.test_view,c.test_payload,c.test_sel = view,nil,intrinsics.objc_find_selector("cancelOperation:")
		intrinsics.objc_send(nil,view,"cancelOperation:",rawptr(nil))
		if host.composing(ws) || re.state(&b.panel).content.text != ws.specs[2].rich_text {return false}
		fmt.eprintln("workspace IME and hits rejected stale drawable pixels and recovered on both frames")
		return true
	}
	p.previous,p.expected = ws.metrics,ws.metrics
	p.expected.pixel_w += -1 if p.phase == 1 else 1
	p.expected.revision += 1
	p.seen,p.rejected,p.completions = false,false,count
	return win.set_synthetic_drawable_size(ws.app.win,p.expected.pixel_w,p.expected.pixel_h,p.phase == 2)
}
