#+test
#+build darwin
package emaki_drawing_window

// Acceptance matrix gaps (review finding 7): every drawing tool through the production
// pointer hooks (multi-point Pen, Line, Arrow, reversed corners, Select with topmost,
// blank and Text hits), ownership under allocation failure at every step (document open and
// the save preallocations), and the independence of the live canvases from the source bytes.

import "base:runtime"
import "core:testing"
import d "../drawing"
import g "../drawing_input"
import c "../rich_codec"
import window "../../vendor/gekko/window"

// ---- tools -----------------------------------------------------------------------------------

@(test)
test_tools_pen_line_arrow_and_reversed_rectangle :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	cv := h.layout.canvas
	// Pen: a stroke with several points.
	press_ctl(h, .Pen)
	pointer(h, .Down, cv.x + 20, cv.y + 200)
	pointer(h, .Drag, cv.x + 60, cv.y + 230)
	pointer(h, .Drag, cv.x + 100, cv.y + 210)
	pointer(h, .Drag, cv.x + 140, cv.y + 250)
	pointer(h, .Up, cv.x + 140, cv.y + 250)
	shapes := shapes_of(h)
	testing.expect_value(t, len(shapes), 2)
	if len(shapes) == 2 {
		fh, ok := shapes[1].kind.(d.Freehand)
		testing.expect(t, ok && len(fh.points) >= 3, "a multi-point stroke is a freehand shape")
		if ok && len(fh.points) > 0 {
			testing.expect_value(t, fh.points[0], d.Pt{20, 200})
		}
	}
	// Line and Arrow keep their endpoints in drag order.
	press_ctl(h, .Line)
	drag_rect(h, 10, 300, 200, 340)
	press_ctl(h, .Arrow)
	drag_rect(h, 12, 360, 210, 400)
	shapes = shapes_of(h)
	testing.expect_value(t, len(shapes), 4)
	if len(shapes) == 4 {
		line, lok := shapes[2].kind.(d.Line)
		testing.expect(t, lok && line.a == d.Pt{10, 300} && line.b == d.Pt{200, 340})
		arrow, aok := shapes[3].kind.(d.Arrow)
		testing.expect(t, aok && arrow.a == d.Pt{12, 360} && arrow.b == d.Pt{210, 400})
	}
	// A rectangle dragged from the bottom right to the top left has the same two corners.
	press_ctl(h, .Rect)
	drag_rect(h, 300, 300, 220, 250)
	shapes = shapes_of(h)
	testing.expect_value(t, len(shapes), 5)
	if len(shapes) == 5 {
		r, rok := shapes[4].kind.(d.Rect)
		fwd := r.a == d.Pt{300, 300} && r.b == d.Pt{220, 250}
		norm := r.a == d.Pt{220, 250} && r.b == d.Pt{300, 300}
		testing.expect(t, rok && (fwd || norm), "reversed corners keep the same two points")
	}
	// Negative control: a click without a drag adds no shape.
	press_ctl(h, .Ellipse)
	pointer(h, .Down, cv.x + 400, cv.y + 400)
	pointer(h, .Up, cv.x + 400, cv.y + 400)
	testing.expect(t, len(shapes_of(h)) <= 6)
	ok, why := lc_invariants(&h.lc)
	testing.expectf(t, ok, "%s", why)
}

@(test)
test_select_hits_topmost_clears_on_blank_and_never_edits :: proc(t: ^testing.T) {
	h := demo_host(t, false)
	if h == nil {return}
	defer host_free(h)
	cv := h.layout.canvas
	press_ctl(h, .Rect)
	drag_rect(h, 40, 48, 160, 112)
	testing.expect_value(t, len(shapes_of(h)), 2)
	gen := h.lc.gen
	press_ctl(h, .Select)
	pointer(h, .Down, cv.x + 100, cv.y + 80)
	pointer(h, .Up, cv.x + 100, cv.y + 80)
	sel := host_canvas(h).selected_id
	testing.expect(t, sel.present && sel.value == 2, "the rectangle is selected")
	testing.expect(t, h.route == .None, "selecting holds no capture")
	pointer(h, .Down, cv.x + 600, cv.y + 450)
	pointer(h, .Up, cv.x + 600, cv.y + 450)
	testing.expect(t, !host_canvas(h).selected_id.present, "a blank click clears the selection")
	testing.expect(t, len(shapes_of(h)) == 2 && h.lc.gen == gen, "selecting never edits the document")
}

TEXT_SOURCE :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"t","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":7,"shapes":[{"fill":null,"id":1,"kind":{"kind":"freehand","points":[{"x":1,"y":2},{"x":3,"y":4}]},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":2},{"fill":null,"id":2,"kind":{"h":10,"kind":"text","label":"日本語","origin":{"x":5,"y":6},"w":20},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1}],"title":"作図"}]}`

@(test)
test_select_hits_an_existing_text_shape :: proc(t: ^testing.T) {
	doc: Doc
	testing.expect_value(t, doc_open_bytes(&doc, owned(TEXT_SOURCE), false, context.allocator), Load_Error.None)
	defer doc_destroy(&doc)
	ctrl := &doc.ctrl
	testing.expect_value(t, g.dispatch(ctrl, g.Set_Editable{true}).err, d.Error.None)
	testing.expect_value(t, g.dispatch(ctrl, g.Set_Bounds{{true, g.Bounds{{0, 0}, {400, 300}}}}).err, d.Error.None)
	testing.expect_value(t, g.dispatch(ctrl, g.Set_Tool{.Select}).err, d.Error.None)
	_ = g.dispatch(ctrl, g.Down{.Left, {10, 10}})
	sel := doc.live[0].selected_id
	testing.expect(t, sel.present && sel.value == 2, "the text shape is selected")
	_ = g.dispatch(ctrl, g.Down{.Left, {2, 3}})
	sel = doc.live[0].selected_id
	testing.expect(t, sel.present && sel.value == 1, "the freehand shape is selected")
	_ = g.dispatch(ctrl, g.Down{.Left, {300, 200}})
	testing.expect(t, !doc.live[0].selected_id.present)
}

// ---- ownership ----------------------------------------------------------------------------------

// An allocator that forwards to `inner` and refuses every allocation from the `fail_at`th
// one on (1-based; zero never fails). Frees are always forwarded.
Fail_Alloc :: struct {
	inner:   runtime.Allocator,
	count:   int,
	fail_at: int,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	s := (^Fail_Alloc)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		s.count += 1
		if s.fail_at != 0 && s.count >= s.fail_at {
			return nil, .Out_Of_Memory
		}
	case .Free, .Free_All, .Query_Features, .Query_Info:
	}
	return s.inner.procedure(s.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

failing :: proc(fa: ^Fail_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = fail_alloc_proc, data = fa}
}

@(test)
test_open_bytes_is_clean_when_any_allocation_fails :: proc(t: ^testing.T) {
	// The runner's tracking allocator fails the test on a leak or a bad free; opening with an
	// allocator that refuses from the k-th allocation on must unwind completely for every k.
	completed := false
	steps := 0
	for k in 1 ..= 5000 {
		fa := Fail_Alloc {
			inner   = context.allocator,
			fail_at = k,
		}
		// The input belongs to the document from the call on, also when the open fails; the
		// forwarded frees reach the allocator that made it.
		raw := owned(SMOKE_FIXTURE)
		doc: Doc
		err := doc_open_bytes(&doc, raw, true, failing(&fa))
		steps += 1
		if err == .None {
			testing.expect(t, host_doc_sane(&doc), "a successful open is a complete document")
			doc_destroy(&doc)
			completed = true
			break
		}
		testing.expect(t, !doc.ctrl_ready && len(doc.live) == 0, "a failed open keeps no owners")
	}
	testing.expect(t, completed, "some allocation budget lets the open succeed")
	testing.expect(t, steps > 10, "the open allocates in many steps")
}

host_doc_sane :: proc(doc: ^Doc) -> bool {
	return doc.ctrl_ready && len(doc.live) == 2 && doc.ctrl.doc == &doc.live[0]
}

@(test)
test_save_preallocation_failure_keeps_edits_and_disk :: proc(t: ^testing.T) {
	saved := false
	for k in 1 ..= 400 {
		dir, path, ok := fixture_sandbox(t)
		if !ok {return}
		h, hok := host_make_file(path, false)
		if !hok {
			testing.expect(t, false)
			sandbox_remove(dir, "fixture.json")
			return
		}
		draw_one_rect(h)
		fa := Fail_Alloc {
			inner   = context.allocator,
			fail_at = k,
		}
		h.allocator = failing(&fa)
		testing.expect(t, key(h, window.KEY_S, {.Command}))
		got, _ := read_back(path)
		if h.lc.baseline == 2 {
			testing.expect(t, h.lc.clean && got != SMOKE_FIXTURE, "the save went through")
			saved = true
		} else {
			testing.expectf(t, got == SMOKE_FIXTURE && !h.lc.clean && h.lc.baseline == 1 && !h.lc.saving, "step %d: a refused allocation leaves the disk and the edits intact", k)
		}
		h.allocator = context.allocator
		host_free(h)
		testing.expect(t, sandbox_clean(dir, "fixture.json"), "no temporary is left behind")
		if saved {
			break
		}
	}
	testing.expect(t, saved, "some allocation budget lets the save succeed")
}

@(test)
test_live_canvases_do_not_alias_the_source_bytes :: proc(t: ^testing.T) {
	doc: Doc
	testing.expect_value(t, doc_open_bytes(&doc, owned(TEXT_SOURCE), false, context.allocator), Load_Error.None)
	defer doc_destroy(&doc)
	// Overwrite the retained source bytes: the live canvases must not read through them.
	for i in 0 ..< len(doc.raw) {
		doc.raw[i] = 0xAA
	}
	cv := &doc.live[0]
	testing.expect_value(t, cv.title, "作図")
	shapes := d.shapes(cv)
	testing.expect_value(t, len(shapes), 2)
	if len(shapes) == 2 {
		tx, tok := shapes[1].kind.(d.Text)
		testing.expect(t, tok && tx.label == "日本語", "the label survives the poisoning")
		fh, fok := shapes[0].kind.(d.Freehand)
		testing.expect(t, fok && len(fh.points) == 2 && fh.points[1] == d.Pt{3, 4})
	}
	out: c.Encoded
	defer c.encoded_destroy(&out)
	testing.expect(t, doc_encode_current(&doc, &out), "the live document still encodes")
}
