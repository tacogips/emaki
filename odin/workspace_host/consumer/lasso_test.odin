#+test
#+build darwin
package main

// The shipped Lasso button of the Code and Rich panes, driven through the
// workspace pointer and key routes on offscreen frames.

import "core:strings"
import "core:testing"
import "core:time"
import demo "./demo"
import pdf "emaki:pdf_source"
import NS "core:sys/darwin/Foundation"
import ed "emaki:editor"
import el "emaki:editable_lasso"
import hl "emaki:highlight"
import "emaki:lasso"
import re "emaki:rich_editor"
import host "emaki:workspace_host"
import "emaki:workspace_host/code_ime"
import sw "emaki:strip_window"
import ime "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"

LASSO_CODE :: 0
LASSO_DOCUMENT :: 1
LASSO_RICH :: 2
LASSO_SAMPLE :: "A\U0001F600é かな Z\nsecond row"

// A known span and the bytes a stroke across it must extract. Publications carry
// word runs, not grapheme clusters (docs/migration/emaki-layout-parity.md,
// "Projection and Duplicate Shaping Removal") and extraction widens a hit to its
// sentence (odin/lasso/design.md, expand_sentence), so each span is a sentence.
Lasso_Want :: struct {
	index:    int,
	id:       u64,
	from, to: uint,
	text:     string,
	feedback: string,
}

@(test)
lasso_button_at_1x :: proc(t: ^testing.T) {lasso_button_case(t, 1)}

@(test)
lasso_button_at_2x :: proc(t: ^testing.T) {lasso_button_case(t, 2)}

lasso_stage :: proc(t: ^testing.T, scale: int, vim: bool) -> (s: ^Stage, ok: bool) {
	specs, err := pane_inputs({vim = vim}, nil)
	if !testing.expect(t, err == .None) {return}
	specs[LASSO_CODE].code_text, specs[LASSO_CODE].language = LASSO_SAMPLE, hl.Language_Id.PlainText
	return stage_open(t, specs[:], scale)
}

lasso_pointer_at :: proc(s: ^Stage, phase: sw.Pointer_Phase, at: [2]f64, token: u64) {
	s.now += 100
	_ = host.route_pointer(&s.ws, {phase = phase, pos = at, token = token, click_count = 1, any_button = phase == .Move}, s.now)
}

button_center :: proc(t: ^testing.T, b: ^host.Pane_Box) -> [2]f64 {
	r := host.lasso_button(b)
	testing.expect(t, r.w > 0 && r.h > 0 && r.y >= b.chrome.y && r.y + r.h <= b.chrome.y + b.chrome.h)
	return {r.x + r.w / 2, r.y + r.h / 2}
}

click_button :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box, token: u64) {
	at := button_center(t, b)
	lasso_pointer_at(s, .Down, at, token)
	lasso_pointer_at(s, .Up, at, token)
	stage_refresh(t, s)
}

// The corners of a stroke inside the published boxes of the wanted bytes, inset
// so that neighbouring clusters stay outside.
stroke_corners :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box, want: Lasso_Want) -> (c: [4][2]f64, ok: bool) {
	f, _, live := host.lasso_frame(&s.ws, {s.ws.dec_keys[b.spec_index], b.lasso.att.lifetime})
	if !testing.expect(t, live, "no published lasso frame") {return}
	lo, hi := [2]i32{max(i32), max(i32)}, [2]i32{min(i32), min(i32)}
	for target in f.targets {
		if target.kind != .Text || target.id != want.id || target.from < want.from || target.to > want.to {continue}
		lo = {min(lo.x, target.box.x0), min(lo.y, target.box.y0)}
		hi = {max(hi.x, target.box.x1), max(hi.y, target.box.y1)}
	}
	if !testing.expect(t, lo.x < hi.x && lo.y < hi.y, "the wanted bytes have no targets") {return}
	x0, x1 := b.body.x + f64(lo.x) + 2, b.body.x + f64(hi.x) - 2
	y0, y1 := b.body.y + f64(lo.y) + f64(hi.y - lo.y) * 0.3, b.body.y + f64(lo.y) + f64(hi.y - lo.y) * 0.7
	return {{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}, true
}

drag :: proc(s: ^Stage, c: [4][2]f64, token: u64) {
	lasso_pointer_at(s, .Down, c[0], token)
	for i in 1 ..< len(c) {lasso_pointer_at(s, .Move, c[i], token)}
	lasso_pointer_at(s, .Up, c[3], token)
}

// An unfinished stroke paints its edge and shades the hit text. Escape ends it
// before any extraction.
open_stroke_painted :: proc(t: ^testing.T, s: ^Stage, c: [4][2]f64, token: u64) {
	idle := stage_frame(t, s)
	defer delete(idle)
	lasso_pointer_at(s, .Down, c[0], token)
	for i in 1 ..< len(c) {lasso_pointer_at(s, .Move, c[i], token)}
	open := stage_frame(t, s)
	defer delete(open)
	if len(idle) == 0 || len(idle) != len(open) {return}
	// The middle of the upper edge, and a point inside the first enclosed word run.
	// The exact centre can fall in the unshaded space between two runs.
	for at in ([2][2]f64{(c[0] + c[1]) / 2, c[0] + (c[2] - c[0]) / 4}) {
		x, y := int(at.x * s.m.scale), int(at.y * s.m.scale)
		i := (y * s.m.pixel_w + x) * 4
		testing.expectf(t, string(idle[i:i+4]) != string(open[i:i+4]), "no stroke ink at %v", at)
	}
	s.now += 100
	testing.expect(t, sw.host_key(&s.app.host, {code = window.KEY_ESCAPE}, s.now))
	lasso_pointer_at(s, .Up, c[3], token)
}

expect_result :: proc(t: ^testing.T, b: ^host.Pane_Box, want: Lasso_Want) {
	r := b.lasso.result
	testing.expect(t, r.present)
	testing.expect_value(t, r.text, want.text)
	testing.expect_value(t, r.media, 0)
	if testing.expect_value(t, len(r.ranges), 1) {
		testing.expect_value(t, r.ranges[0], lasso.Text_Range{want.id, want.from, want.to})
	}
	buffer: [host.LASSO_FEEDBACK_BYTES]u8
	testing.expect_value(t, host.lasso_feedback(b, buffer[:]), want.feedback)
}

lasso_button_case :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	s, ok := lasso_stage(t, scale, false)
	if !ok {return}
	defer stage_close(t, s)
	token := u64(0)
	next :: proc(token: ^u64) -> u64 {token^ += 1; return token^}

	// Document panes offer the button for their read only route and refuse an
	// editable attachment (docs/migration/emaki-stream-pane.md, D1).
	document := stage_focus(t, s, LASSO_DOCUMENT)
	testing.expect(t, host.lasso_button(document).w > 0)
	_, refused := host.attach_lasso(&s.ws, s.ws.dec_keys[LASSO_DOCUMENT], {})
	testing.expect_value(t, refused, host.Error.Invalid)

	wants := [2]Lasso_Want{
		{LASSO_CODE, 0, 0, 16, "A\U0001F600é かな Z", "Lasso: A\U0001F600é かな Z"},
		{LASSO_RICH, 2, 0, 18, "観察したこと", "Lasso: 観察したこと"},
	}
	for want in wants {
		b := stage_focus(t, s, want.index)
		testing.expect(t, !b.lasso.up)
		center := button_center(t, b)
		inside := [2]f64{b.body.x + b.body.w / 2, b.body.y + b.body.h / 2}

		// A release outside the button arms nothing.
		at := next(&token)
		lasso_pointer_at(s, .Down, center, at)
		lasso_pointer_at(s, .Up, inside, at)
		testing.expect(t, !b.lasso.up && !b.lasso.pressed)

		click_button(t, s, b, next(&token))
		testing.expect(t, b.lasso.up && b.lasso.on && b.lasso.control)
		content := ed.engine_text(&b.eng) if b.kind == .Code else re.state(&b.panel).content.text
		selection: [2]uint
		if b.kind == .Code {
			sel := ed.engine_selection(&b.eng)
			selection = {sel.anchor, sel.head}
		}
		corners, found := stroke_corners(t, s, b, want)
		if !found {continue}
		open_stroke_painted(t, s, corners, next(&token))
		drag(s, corners, next(&token))
		stage_refresh(t, s)
		expect_result(t, b, want)
		if b.kind == .Code {
			sel := ed.engine_selection(&b.eng)
			testing.expect(t, selection == ([2]uint{sel.anchor, sel.head}))
		}
		testing.expect_value(t, ed.engine_text(&b.eng) if b.kind == .Code else re.state(&b.panel).content.text, content)

		// Escape cancels a stroke and keeps the earlier result.
		at = next(&token)
		lasso_pointer_at(s, .Down, corners[0], at)
		lasso_pointer_at(s, .Move, corners[1], at)
		testing.expect(t, el.phase(&b.lasso.att) != .Idle)
		s.now += 100
		testing.expect(t, sw.host_key(&s.app.host, {code = window.KEY_ESCAPE}, s.now))
		testing.expect(t, el.phase(&b.lasso.att) == .Idle)
		lasso_pointer_at(s, .Up, corners[3], at)
		stage_refresh(t, s)
		expect_result(t, b, want)

		// So does losing the pane focus.
		at = next(&token)
		lasso_pointer_at(s, .Down, corners[0], at)
		lasso_pointer_at(s, .Move, corners[1], at)
		other := stage_focus(t, s, LASSO_DOCUMENT)
		testing.expect(t, other.focused && el.phase(&b.lasso.att) == .Idle)
		lasso_pointer_at(s, .Up, inside, at)
		b = stage_focus(t, s, want.index)
		expect_result(t, b, want)

		// Toggling off discards the result and restores ordinary selection.
		click_button(t, s, b, next(&token))
		testing.expect(t, b.lasso.up && !b.lasso.on && !b.lasso.control && !b.lasso.result.present)
		at = next(&token)
		lasso_pointer_at(s, .Down, corners[0], at)
		lasso_pointer_at(s, .Move, corners[1], at)
		lasso_pointer_at(s, .Up, corners[1], at)
		stage_refresh(t, s)
		testing.expect(t, !b.lasso.result.present)
		if b.kind == .Code {
			sel := ed.engine_selection(&b.eng)
			testing.expect(t, sel.anchor != sel.head)
		}
	}
}

@(test)
lasso_yields_to_composition :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := lasso_stage(t, 1, false)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, LASSO_CODE)
	click_button(t, s, b, 1)
	testing.expect(t, b.lasso.on && b.lasso.control)

	testing.expect(t, code_ime.init(&b.ime, &b.eng, b, {}, b.allocator) == .None)
	code_ime.publish(&b.ime)
	mark_code(t, b, "かな", {0, 0})
	stage_refresh(t, s)
	testing.expect(t, host.code_composing(b) && !b.lasso.on && !b.lasso.control)
	click_button(t, s, b, 2)
	testing.expect(t, host.code_composing(b) && !b.lasso.on, "the button armed during composition")

	before := b.ime.projection
	testing.expect_value(t, code_ime.insert(&b.ime, code_ime.capture(&b.ime), "仮名", ime.MISSING), code_ime.Refusal.None)
	_ = host.code_projected(b, before)
	stage_refresh(t, s)
	testing.expect(t, !b.lasso.on)
	click_button(t, s, b, 3)
	testing.expect(t, b.lasso.on && b.lasso.control)
}

@(test)
lasso_button_keeps_vim_and_waits_for_hop :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := lasso_stage(t, 1, true)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, LASSO_CODE)
	before, vim := ed.engine_vim_snapshot(&b.eng)
	testing.expect(t, vim && before.mode == .Normal)
	click_button(t, s, b, 1)
	after, _ := ed.engine_vim_snapshot(&b.eng)
	testing.expect(t, b.lasso.on && after.mode == before.mode)
	click_button(t, s, b, 2)
	testing.expect(t, !b.lasso.on)

	_ = host.code_hop_start(b)
	testing.expect(t, host.code_hop_active(b))
	click_button(t, s, b, 3)
	testing.expect(t, !b.lasso.on, "the button armed during Code Hop")
}

@(test)
lasso_yields_to_rich_composition :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := lasso_stage(t, 1, false)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, LASSO_RICH)
	click_button(t, s, b, 1)
	testing.expect(t, b.lasso.on && b.lasso.control)

	marked := re.dispatch(&b.panel, re.Event{kind = .Mark, text = "かな"})
	testing.expect(t, marked.err == .None)
	stage_refresh(t, s)
	testing.expect(t, b.panel.comp.active && !b.lasso.on && !b.lasso.control)

	// The refused click leaves the mark and the text alone.
	preedit := strings.clone(re.state(&b.panel).content.text, context.temp_allocator)
	click_button(t, s, b, 2)
	testing.expect(t, b.panel.comp.active && !b.lasso.on, "the button armed during composition")
	testing.expect_value(t, re.state(&b.panel).content.text, preedit)

	committed := re.dispatch(&b.panel, re.Event{kind = .Commit, text = "仮名"})
	testing.expect(t, committed.err == .None && !b.panel.comp.active)
	stage_refresh(t, s)
	testing.expect(t, !b.lasso.on)
	click_button(t, s, b, 3)
	testing.expect(t, b.lasso.on && b.lasso.control)
}

// Escape belongs to an open stroke first. An idle armed overlay leaves it to Vim.
@(test)
lasso_escape_keeps_modal_editing :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := lasso_stage(t, 1, true)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, LASSO_CODE)
	testing.expect(t, host.code_modal(b, "i", false))
	entered, vim := ed.engine_vim_snapshot(&b.eng)
	testing.expect(t, vim && entered.mode == .Insert)
	stage_refresh(t, s)
	click_button(t, s, b, 1)
	testing.expect(t, b.lasso.on)

	from := [2]f64{b.body.x + b.body.w / 3, b.body.y + b.body.h / 3}
	to := [2]f64{b.body.x + b.body.w / 2, b.body.y + b.body.h / 2}
	lasso_pointer_at(s, .Down, from, 2)
	lasso_pointer_at(s, .Move, to, 2)
	testing.expect(t, el.phase(&b.lasso.att) != .Idle)
	s.now += 100
	testing.expect(t, sw.host_key(&s.app.host, {code = window.KEY_ESCAPE}, s.now))
	stroke, _ := ed.engine_vim_snapshot(&b.eng)
	testing.expect(t, el.phase(&b.lasso.att) == .Idle && stroke.mode == .Insert)
	lasso_pointer_at(s, .Up, to, 2)

	s.now += 100
	testing.expect(t, sw.host_key(&s.app.host, {code = window.KEY_ESCAPE}, s.now))
	idle, _ := ed.engine_vim_snapshot(&b.eng)
	testing.expect(t, idle.mode == .Normal && b.lasso.on)
}

// The button drives an attachment a consumer already made and keeps its sink.
@(test)
lasso_button_keeps_consumer_attachment :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := lasso_stage(t, 1, false)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, LASSO_CODE)
	emitted: int
	sink := el.Sink{&emitted, proc(user: rawptr, ev: ^lasso.Event) {
		if ev.kind == .Emitted {(^int)(user)^ += 1}
	}}
	handle, err := host.attach_lasso(&s.ws, s.ws.dec_keys[LASSO_CODE], sink)
	if !testing.expect_value(t, err, host.Error.None) {return}
	stage_refresh(t, s)

	click_button(t, s, b, 1)
	testing.expect(t, b.lasso.on && b.lasso.att.lifetime == handle.lifetime)
	corners, found := stroke_corners(t, s, b, {LASSO_CODE, 0, 0, 16, "", ""})
	if !found {return}
	drag(s, corners, 2)
	stage_refresh(t, s)
	testing.expect_value(t, emitted, 1)
	testing.expect(t, !b.lasso.result.present)
}

// The configuration every consumer path shares. A book title without its PDF is
// refused and offers no substitute pane.
@(test)
book_focus_without_a_document :: proc(t: ^testing.T) {
	base, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs: [len(base) + 2]host.Pane_Spec
	copy(specs[:], base[:])
	specs[len(base)] = {kind = .Reader, title = "Reader", width = base[0].width}
	specs[len(base)+1] = {kind = .Catalog, title = "Catalog", width = base[0].width}
	for title in ([2]string{"Reader", "Catalog"}) {
		testing.expect(t, book_requested(title))
		ws := new(host.Workspace)
		defer free(ws)
		testing.expect_value(t, host.init(ws, consumer_config(title, "", nil, {}), specs[:]), host.Error.Invalid)
		testing.expect(t, !book_offscreen(specs[:], title, nil))
	}
	testing.expect(t, !book_requested("Rich") && !book_requested("Scans") && !book_requested(""))
}

// The interactive window passes a live document through the same initializer.
@(test)
book_focus_with_a_document :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	doc, open_err, resource := demo.open()
	if !testing.expect(t, open_err == .None && resource == .None) {return}
	defer pdf.close(&doc)
	base, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs: [len(base) + 2]host.Pane_Spec
	copy(specs[:], base[:])
	specs[LASSO_RICH].rich_text = demo.RICH
	specs[len(base)] = {kind = .Reader, title = "Reader", width = base[0].width}
	specs[len(base)+1] = {kind = .Catalog, title = "Catalog", width = base[0].width}
	cfg := consumer_config("Catalog", "", &doc, {})
	testing.expect(t, cfg.book.table != nil && cfg.requested_title == "Catalog")
	s, ok := stage_open(t, specs[:], 1, cfg)
	if !ok {return}
	defer stage_close(t, s)
	for _ in 0 ..< STAGE_FRAMES {
		stage_refresh(t, s)
		if !host.book_busy(&s.ws.book) {break}
		for _ in 0 ..< 2000 {
			if !host.book_busy(&s.ws.book) {break}
			host.book_service(&s.ws)
			time.sleep(time.Millisecond)
		}
	}
	testing.expect(t, !host.book_busy(&s.ws.book) && !s.ws.failed)
	seen: [host.MAX_PANES]host.Observation
	focused: string
	for row in seen[:host.observe(&s.ws, seen[:])] {
		if row.effective_focus {focused = row.title}
	}
	testing.expect_value(t, focused, "Catalog")
}
