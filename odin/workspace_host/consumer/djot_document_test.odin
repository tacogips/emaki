#+test
#+build darwin
package main

// A Djot Document pane through the workspace frame and reload_document.

import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import doc_host "emaki:document_host"
import native_doc "emaki:document_host/native"
import host "emaki:workspace_host"

DJOT_PANE :: 1

// BGRA pixels of the pane body whose color is within one step of `want`.
djot_count :: proc(s: ^Stage, b: ^host.Pane_Box, px: []u8, want: [4]f32) -> int {
	n := 0
	k := s.m.scale
	for y in int(b.body_clip.y * k) ..< int((b.body_clip.y + b.body_clip.h) * k) {
		for x in int(b.body_clip.x * k) ..< int((b.body_clip.x + b.body_clip.w) * k) {
			o := 4 * (y * s.m.pixel_w + x)
			same := true
			for c in 0 ..< 3 {same &&= abs(int(px[o + 2 - c]) - int(want[c] * 255 + 0.5)) <= 1}
			if same {n += 1}
		}
	}
	return n
}

djot_pane_case :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	specs, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs[DJOT_PANE].doc_text = "# 見出し\n\nx^2^ {=mark=}"
	specs[DJOT_PANE].doc_format = .Djot
	s, ok := stage_open(t, specs[:], scale)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, DJOT_PANE)
	body, _ := doc_host.text(&b.doc_host)
	testing.expect_value(t, body, "見出し\n\nx2 mark")
	first := stage_frame(t, s)
	defer delete(first)
	mark := [4]f32{1, 0.90, 0.45, 1}
	testing.expect(t, djot_count(s, b, first, mark) > 150 * scale * scale, "no highlight")
	testing.expect(t, djot_count(s, b, first, host.DOC_HEADING) > 10 * scale * scale, "no heading color")
	next := strings.clone("| a | b |\n|--:|---|\n| ccc | d |\n\n[^n]: 注^1^")
	outcome, version := host.reload_document(&s.ws, s.ws.dec_keys[DJOT_PANE], {version = 1, source = {text = next}})
	for &c in transmute([]u8)next {c = 'Z'}
	delete(next)
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Committed)
	testing.expect_value(t, version, 1)
	body, _ = doc_host.text(&b.doc_host)
	testing.expect_value(t, body, "a  |  b\nccc  |  d\n\n[n] 注1")
	second := stage_frame(t, s)
	defer delete(second)
	testing.expect_value(t, djot_count(s, b, second, mark), 0)
	// Bounds are whole points: 23.99 and 24 differ by one.
	_, _, x1, _, _, aok := native_doc.surface_bounds16(&b.doc_surface, {0, 1})
	_, _, c1, _, _, cok := native_doc.surface_bounds16(&b.doc_surface, {8, 3})
	testing.expect(t, aok && cok && abs(x1 - c1) <= 1 && x1 > 20, "right column after reload")
	outcome, version = host.reload_document(&s.ws, s.ws.dec_keys[DJOT_PANE], {version = 2, source = {text = "ab\xff"}})
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Invalid_Source)
	testing.expect_value(t, version, 1)
	kept := stage_frame(t, s)
	defer delete(kept)
	testing.expect(t, string(kept) == string(second), "a refused reload changed the frame")
}

@(test)
djot_pane_at_1x :: proc(t: ^testing.T) {djot_pane_case(t, 1)}
@(test)
djot_pane_at_2x :: proc(t: ^testing.T) {djot_pane_case(t, 2)}
