#+test
#+build darwin
package main

// The Lasso button chrome on the first frame of a composition and in a pane
// that the strip has panned partly off the window.

import "core:testing"
import NS "core:sys/darwin/Foundation"
import re "emaki:rich_editor"
import strip "emaki:strip"
import host "emaki:workspace_host"
import "emaki:workspace_host/code_ime"
import ime "../../../vendor/gekko/ime"

// A background pixel in the left padding of the button.
button_ground :: proc(px: []u8, width: int, b: ^host.Pane_Box) -> [4]u8 {
	r := host.lasso_button(b)
	i := (int(r.y + r.h / 2) * width + int(r.x) + 2) * 4
	if i < 0 || i + 4 > len(px) {return {}}
	return {px[i], px[i+1], px[i+2], px[i+3]}
}

@(test)
lasso_chrome_yields_in_the_first_composition_frame :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := lasso_stage(t, 1, false)
	if !ok {return}
	defer stage_close(t, s)

	for index in ([2]int{LASSO_CODE, LASSO_RICH}) {
		b := stage_focus(t, s, index)
		idle := stage_frame(t, s)
		defer delete(idle)
		click_button(t, s, b, u64(index) + 1)
		armed := stage_frame(t, s)
		defer delete(armed)
		if !testing.expect(t, len(idle) > 0 && len(armed) == len(idle)) {return}
		off, on := button_ground(idle, s.m.pixel_w, b), button_ground(armed, s.m.pixel_w, b)
		testing.expect(t, b.lasso.on && off != on, "the armed button is not distinct")

		// Start the mark beside the routes that disarm on their own.
		if b.kind == .Code {
			testing.expect(t, code_ime.init(&b.ime, &b.eng, b, {}, b.allocator) == .None)
			code_ime.publish(&b.ime)
			testing.expect_value(t, code_ime.mark(&b.ime, code_ime.capture(&b.ime), "かな", ime.MISSING, {0, 0}), code_ime.Refusal.None)
		} else {
			testing.expect(t, re.dispatch(&b.panel, re.Event{kind = .Mark, text = "かな"}).err == .None)
		}
		testing.expect(t, b.lasso.on, "disarmed before any draw")

		drawn := s.seq
		first := stage_frame(t, s)
		defer delete(first)
		testing.expect_value(t, s.seq, drawn + 1)
		if !testing.expect(t, len(first) == len(idle)) {return}
		testing.expect_value(t, button_ground(first, s.m.pixel_w, b), off)
		testing.expect(t, !b.lasso.on && !b.lasso.control)
		composing := host.code_composing(b) if b.kind == .Code else b.panel.comp.active
		testing.expect(t, composing, "the preedit ended")
	}
}

// Where the button sits in a fully visible Code pane, and where the next pane
// starts. The chrome pixels are taken with Code unfocused.
Chrome_Probe :: struct {
	chrome_x, document_x: f64,
	left, width:          f64, // the button, relative to the pane
	pixels:               []u8,
}

chrome_probe :: proc(t: ^testing.T) -> (p: Chrome_Probe, ok: bool) {
	s := lasso_stage(t, 1, false) or_return
	defer stage_close(t, s)
	code := stage_focus(t, s, LASSO_CODE)
	document := stage_focus(t, s, LASSO_DOCUMENT)
	frame := host.lasso_button_frame(code)
	p = {
		chrome_x = code.chrome.x,
		document_x = document.chrome.x,
		left = frame.x - code.chrome.x,
		width = frame.w,
		pixels = stage_frame(t, s),
	}
	return p, len(p.pixels) > 0
}

// A Document pane wide enough that focusing it pans `cut` pixels of the Code
// pane past the left edge of the window.
cropped_stage :: proc(t: ^testing.T, p: Chrome_Probe, cut: int) -> (s: ^Stage, ok: bool) {
	specs, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs[LASSO_CODE].code_text, specs[LASSO_CODE].language = LASSO_SAMPLE, .PlainText
	specs[LASSO_DOCUMENT].width = strip.fixed_width(u64(STAGE_WIDTH + cut - int(p.document_x)))
	return stage_open(t, specs[:], 1)
}

@(test)
lasso_chrome_crops_with_a_panned_pane :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p, probed := chrome_probe(t)
	if !probed {return}
	defer delete(p.pixels)

	// The crop runs through the middle of the button.
	s, ok := cropped_stage(t, p, int(p.left + p.width / 2))
	if !ok {return}
	defer stage_close(t, s)
	code := stage_focus(t, s, LASSO_CODE)
	_ = stage_focus(t, s, LASSO_DOCUMENT)
	visible := host.lasso_button(code)
	frame := host.lasso_button_frame(code)
	if !testing.expect(t, visible.w > 0 && visible.w < frame.w && visible.x > frame.x, "the crop misses the button") {return}

	// The visible chrome is the full chrome shifted, not laid out again.
	px := stage_frame(t, s)
	defer delete(px)
	shift := int(p.chrome_x - code.chrome.x)
	right := int(code.chrome.x + code.chrome.w) - 2
	differing := 0
	for y in int(code.chrome.y) + 2 ..< int(code.chrome.y + code.chrome.h) - 2 {
		for x in 0 ..< right {
			here, there := (y * s.m.pixel_w + x) * 4, (y * s.m.pixel_w + x + shift) * 4
			if string(px[here:here+4]) != string(p.pixels[there:there+4]) {differing += 1}
		}
	}
	testing.expect_value(t, differing, 0)

	// A press beside the visible part, or a release there, arms nothing.
	y := visible.y + visible.h / 2
	inside := [2]f64{visible.x + visible.w / 2, y}
	outside := [2]f64{visible.x + visible.w + 2, y}
	lasso_pointer_at(s, .Down, outside, 1)
	lasso_pointer_at(s, .Up, outside, 1)
	testing.expect(t, !code.lasso.on && !code.lasso.pressed)
	// A press reveals its pane and the strip rejects further presses until the
	// next frame, so crop the pane again before each one.
	_ = stage_focus(t, s, LASSO_DOCUMENT)
	testing.expect_value(t, host.lasso_button(code), visible)
	lasso_pointer_at(s, .Down, inside, 2)
	lasso_pointer_at(s, .Up, outside, 2)
	testing.expect(t, !code.lasso.on && !code.lasso.pressed)
	_ = stage_focus(t, s, LASSO_DOCUMENT)
	testing.expect_value(t, host.lasso_button(code), visible)
	lasso_pointer_at(s, .Down, inside, 3)
	lasso_pointer_at(s, .Up, inside, 3)
	testing.expect(t, code.lasso.on && code.lasso.control)
}

@(test)
lasso_chrome_offers_nothing_when_panned_out :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p, probed := chrome_probe(t)
	if !probed {return}
	defer delete(p.pixels)

	s, ok := cropped_stage(t, p, int(p.left + p.width) + 24)
	if !ok {return}
	defer stage_close(t, s)
	code := stage_focus(t, s, LASSO_CODE)
	_ = stage_focus(t, s, LASSO_DOCUMENT)
	testing.expect(t, host.lasso_button(code).w == 0 && code.placement.visible)
	at := [2]f64{1, code.chrome.y + code.chrome.h / 2}
	lasso_pointer_at(s, .Down, at, 1)
	lasso_pointer_at(s, .Up, at, 1)
	testing.expect(t, !code.lasso.on && !code.lasso.pressed)
}
