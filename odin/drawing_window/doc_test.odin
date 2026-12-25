#+test
#+build darwin
package emaki_drawing_window

// Document owner tests: the demo, the writable fixture, deep ownership, lossless admission,
// load refusals and the independent verification of proposed output (with negative
// controls). Runs under the tracking allocator of the test runner with
// ODIN_TEST_FAIL_ON_BAD_MEMORY, so leaks and double frees fail.

import "base:runtime"
import "core:strings"
import "core:testing"
import d "../drawing"
import g "../drawing_input"
import c "../rich_codec"

// A fresh owned copy: doc_open_bytes takes ownership of what it is given.
owned :: proc(s: string) -> []u8 {
	b := make([]u8, len(s))
	copy(b, s)
	return b
}

@(test)
test_demo_document :: proc(t: ^testing.T) {
	doc: Doc
	testing.expect_value(t, doc_open_demo(&doc, true, context.allocator), Load_Error.None)
	defer doc_destroy(&doc)
	cv := &doc.live[0]
	testing.expect_value(t, cv.id, u64(1))
	testing.expect_value(t, cv.title, DEMO_TITLE)
	testing.expect(t, cv.camera == d.camera_default(), "identity camera")
	shapes := d.shapes(cv)
	testing.expect_value(t, len(shapes), 1)
	line, ok := shapes[0].kind.(d.Line)
	testing.expect(t, ok && line.a == d.Pt{16, 16} && line.b == d.Pt{96, 16})
	testing.expect_value(t, shapes[0].id, u64(1))
	testing.expect_value(t, shapes[0].stroke, d.Rgba{0, 0, 1, 1})
	testing.expect_value(t, shapes[0].stroke_width, f32(2.5))
	u, r := d.history_depths(cv)
	testing.expect(t, u == 0 && r == 0)
	testing.expect_value(t, cv.tool, d.Draw_Tool.Pen)
	testing.expect_value(t, cv.stroke_width, f32(2.5))
	testing.expect(t, doc.ctrl_ready && doc.ctrl.doc == cv && doc.ctrl.editable)
	testing.expect(t, !doc_dirty(&doc))
}

@(test)
test_fixture_is_canonical_and_writable :: proc(t: ^testing.T) {
	doc: Doc
	e := doc_open_bytes(&doc, owned(SMOKE_FIXTURE), true, context.allocator)
	testing.expect_value(t, e, Load_Error.None)
	defer doc_destroy(&doc)
	testing.expect_value(t, c.json(&doc.canon), SMOKE_FIXTURE)
	testing.expect_value(t, len(doc.live), 2)
	testing.expect_value(t, doc.live[1].title, "Keep")
	testing.expect(t, !doc_dirty(&doc))
}

@(test)
test_edit_dirty_undo_clean_and_other_canvases_preserved :: proc(t: ^testing.T) {
	doc: Doc
	testing.expect_value(t, doc_open_bytes(&doc, owned(SMOKE_FIXTURE), true, context.allocator), Load_Error.None)
	defer doc_destroy(&doc)
	ctrl := &doc.ctrl
	testing.expect_value(t, g.dispatch(ctrl, g.Set_Bounds{{true, g.Bounds{{0, 0}, {400, 300}}}}).err, d.Error.None)
	testing.expect_value(t, g.dispatch(ctrl, g.Set_Tool{.Rect}).err, d.Error.None)
	testing.expect_value(t, g.dispatch(ctrl, g.Down{.Left, {40, 48}}).err, d.Error.None)
	token := g.state(ctrl).left
	res := g.dispatch(ctrl, g.Up{.Left, token, {160, 112}})
	testing.expect(t, .Changed in res.events)
	testing.expect(t, doc_dirty(&doc))
	out: c.Encoded
	defer c.encoded_destroy(&out)
	testing.expect(t, doc_encode_current(&doc, &out))
	s := c.json(&out)
	testing.expect(t, strings.has_suffix(s, `{"camera":{"panX":2,"panY":-4,"zoom":1.5},"id":2,"shapes":[],"title":"Keep"}]}`), "the second canvas is preserved byte for byte")
	testing.expect(t, strings.has_prefix(s, `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"drawing-window-smoke-v1","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[{"fill":`))
	// The decoded envelope (the original view) is untouched by live edits.
	orig: c.Encoded
	defer c.encoded_destroy(&orig)
	testing.expect_value(t, c.encode(&orig, c.view(&doc.env)).code, c.Error.None)
	testing.expect_value(t, c.json(&orig), SMOKE_FIXTURE)
	testing.expect(t, verify_proposed(json_bytes(&out), doc_view(&doc), context.allocator), "the proposed bytes verify")
	// Undo back to the saved content is clean again; selection, tool and history are transient.
	testing.expect(t, .Changed in g.dispatch(ctrl, g.Toolbar{.Undo}).events)
	testing.expect(t, !doc_dirty(&doc))
	_ = g.dispatch(ctrl, g.Toolbar{.Redo})
	testing.expect(t, doc_dirty(&doc))
	_ = g.dispatch(ctrl, g.Toolbar{.Undo})
	_ = g.dispatch(ctrl, g.Set_Tool{.Select})
	_ = g.dispatch(ctrl, g.Set_Color{.Red})
	testing.expect(t, !doc_dirty(&doc), "tool and color are not persistent")
	// A camera change alone is dirty.
	_ = g.dispatch(ctrl, g.Toolbar{.Zoom_In})
	testing.expect(t, doc_dirty(&doc))
	_ = g.dispatch(ctrl, g.Toolbar{.Zoom_Out})
	testing.expect(t, !doc_dirty(&doc))
}

@(test)
test_ownership_live_canvases_do_not_alias_the_envelope :: proc(t: ^testing.T) {
	src := `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"t","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":7,"shapes":[{"fill":null,"id":1,"kind":{"kind":"freehand","points":[{"x":1,"y":2},{"x":3,"y":4}]},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":2},{"fill":null,"id":2,"kind":{"h":10,"kind":"text","label":"日本語","origin":{"x":5,"y":6},"w":20},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1}],"title":"作図"}]}`
	doc: Doc
	testing.expect_value(t, doc_open_bytes(&doc, owned(src), false, context.allocator), Load_Error.None)
	defer doc_destroy(&doc)
	view := c.view(&doc.env)
	testing.expect_value(t, len(view.canvases), 1)
	a, b := &view.canvases[0], &doc.live[0]
	testing.expect(t, raw_data(a.title) != raw_data(b.title), "titles are deep copies")
	sa, sb := d.shapes(a), d.shapes(b)
	testing.expect_value(t, len(sb), 2)
	testing.expect(t, raw_data(sa) != raw_data(sb), "shape arrays are separate")
	fa, _ := sa[0].kind.(d.Freehand)
	fb, ok := sb[0].kind.(d.Freehand)
	testing.expect(t, ok && raw_data(fa.points) != raw_data(fb.points), "nested freehand points are deep copies")
	ta, _ := sa[1].kind.(d.Text)
	tb, tok := sb[1].kind.(d.Text)
	testing.expect(t, tok && raw_data(ta.label) != raw_data(tb.label) && tb.label == "日本語", "Unicode labels are deep copies")
	testing.expect(t, canvas_persistent_equal(a, b))
	// Clone check: the live canvases re-encode like the original.
	testing.expect(t, !doc_dirty(&doc))
}

@(test)
test_lossless_gate :: proc(t: ^testing.T) {
	// Whitespace outside strings is the only difference: still lossless.
	spaced, _ := strings.replace_all(SMOKE_FIXTURE, `,"spans"`, ", \n  \"spans\"", context.temp_allocator)
	spaced, _ = strings.replace_all(spaced, `"id":1,`, `"id": 1,`, context.temp_allocator)
	doc: Doc
	testing.expect_value(t, doc_open_bytes(&doc, owned(spaced), true, context.allocator), Load_Error.None)
	doc_destroy(&doc)
	// Each rewrite below would change bytes on Save: refused for writing, fine read-only.
	variants := [?]string {
		strings.concatenate({`{"extra":1,`, SMOKE_FIXTURE[1:]}, context.temp_allocator), // unknown field
		strings.concatenate({`{"format":"emaki-doc-v1","format":"emaki-doc-v1",`, SMOKE_FIXTURE[len(`{"format":"emaki-doc-v1",`):]}, context.temp_allocator), // duplicate key
		strings.concatenate({SMOKE_FIXTURE[:len(SMOKE_FIXTURE) - len(`"title":"Keep"}]}`)], `"title":"Keep"}] ,"zz":0}`}, context.temp_allocator),
	}
	numeric, _ := strings.replace_all(SMOKE_FIXTURE, `"zoom":1}`, `"zoom":1.0}`, context.temp_allocator)
	exponent, _ := strings.replace_all(SMOKE_FIXTURE, `"zoom":1}`, `"zoom":1e0}`, context.temp_allocator)
	spellings := [2]string{numeric, exponent}
	for v in variants {
		var_doc: Doc
		e := doc_open_bytes(&var_doc, owned(v), true, context.allocator)
		testing.expect(t, e != .None, "a lossy writable open must be refused")
		if e == .None {
			doc_destroy(&var_doc)
		}
	}
	for v in spellings {
		var_doc: Doc
		e := doc_open_bytes(&var_doc, owned(v), true, context.allocator)
		testing.expect_value(t, e, Load_Error.Lossy)
		var_ro: Doc
		e = doc_open_bytes(&var_ro, owned(v), false, context.allocator)
		testing.expect_value(t, e, Load_Error.None)
		doc_destroy(&var_ro)
	}
}

@(test)
test_load_refusals :: proc(t: ^testing.T) {
	cases := [?]string {
		``,
		`not json`,
		`{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`,
		`{"format":"emaki-doc-v2","docFormat":"rich","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`,
	}
	for s in cases {
		doc: Doc
		e := doc_open_bytes(&doc, owned(s), false, context.allocator)
		testing.expect(t, e != .None, "must refuse")
		testing.expect(t, !doc.ctrl_ready && len(doc.live) == 0, "a failed load keeps no owners")
	}
	zoom, _ := strings.replace_all(SMOKE_FIXTURE, `"zoom":1}`, `"zoom":100000}`, context.temp_allocator)
	doc: Doc
	e := doc_open_bytes(&doc, owned(zoom), false, context.allocator)
	testing.expect(t, e == .Unsupported_Camera || e == .Invalid, "an unsupported first camera is refused")
}

@(test)
test_verify_proposed_negative_controls :: proc(t: ^testing.T) {
	doc: Doc
	testing.expect_value(t, doc_open_bytes(&doc, owned(SMOKE_FIXTURE), true, context.allocator), Load_Error.None)
	defer doc_destroy(&doc)
	good := owned(SMOKE_FIXTURE)
	defer delete(good)
	testing.expect(t, verify_proposed(good, doc_view(&doc), context.allocator))
	// Same-size changed title: decodable, stable, but not the intended document.
	tampered := owned(SMOKE_FIXTURE)
	defer delete(tampered)
	idx := strings.index(string(tampered), `"Edit"`)
	testing.expect(t, idx > 0)
	tampered[idx + 4] = 'x'
	testing.expect(t, !verify_proposed(tampered, doc_view(&doc), context.allocator))
	// Truncated and unreadable output.
	testing.expect(t, !verify_proposed(good[:len(good) - 5], doc_view(&doc), context.allocator))
	testing.expect(t, !verify_proposed(nil, doc_view(&doc), context.allocator))
	// A lossy float: the same value in another spelling is unstable under re-encoding.
	spelled, _ := strings.replace_all(SMOKE_FIXTURE, `"zoom":1.5}`, `"zoom":1.50}`, context.temp_allocator)
	testing.expect(t, !verify_proposed(transmute([]u8)spelled, doc_view(&doc), context.allocator))
}

@(test)
test_strip_json_ws_tracks_strings_and_escapes :: proc(t: ^testing.T) {
	out, ok := strip_json_ws(`{ "a b" : "x \" y" , "c" :[ 1 , 2 ] }`, context.allocator)
	testing.expect(t, ok)
	defer delete(out)
	testing.expect_value(t, string(out[:]), `{"a b":"x \" y","c":[1,2]}`)
	out2, _ := strip_json_ws(`"\\" "a"`, context.allocator)
	defer delete(out2)
	testing.expect_value(t, string(out2[:]), `"\\""a"`)
}

// Holds each allocation's size: a release must name its address and every byte.
Strip_Watch :: struct {
	backing: runtime.Allocator,
	live:    map[rawptr]int,
	bad:     int,
	refuse:  bool,
}

strip_watch_proc :: proc(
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
	w := (^Strip_Watch)(data)
	if w.refuse && (mode == .Alloc || mode == .Alloc_Non_Zeroed) {
		return nil, .Out_Of_Memory
	}
	if mode == .Free && old_memory != nil {
		held, known := w.live[old_memory]
		if !known || held != old_size {
			w.bad += 1
		}
		delete_key(&w.live, old_memory)
	}
	out, err := w.backing.procedure(w.backing.data, mode, size, alignment, old_memory, old_size, loc)
	if err == nil && (mode == .Alloc || mode == .Alloc_Non_Zeroed) && raw_data(out) != nil {
		w.live[raw_data(out)] = size
	}
	return out, err
}

// The buffer is sized for the source; stripped whitespace must not shorten its release.
@(test)
test_stripped_source_is_released_whole :: proc(t: ^testing.T) {
	w := Strip_Watch {
		backing = context.allocator,
		live    = make(map[rawptr]int),
	}
	defer delete(w.live)
	watched := runtime.Allocator{procedure = strip_watch_proc, data = &w}
	Case :: struct {
		source, compact: string,
		lossless:        bool,
	}
	cases := []Case {
		{`{"a":1}`, `{"a":1}`, true},
		{"{ \"a\" :\n\t1 }\r\n", `{"a":1}`, true},
		{" \t\r\n  ", ``, true},
		{`{ "a b" : "x \" y " }`, `{"a b":"x \" y "}`, true},
		// Another spelling of the same value stays unequal.
		{`{"a" : "\u0041"}`, `{"a":"A"}`, false},
		{`{"a":1.50}`, `{"a":1.5}`, false},
	}
	for c, i in cases {
		raw := transmute([]u8)c.source
		same := source_is_lossless(raw, transmute([]u8)c.compact, watched)
		testing.expectf(t, same == c.lossless, "case %d: lossless %v", i, same)
		testing.expectf(t, w.bad == 0 && len(w.live) == 0, "case %d: bad %d live %d", i, w.bad, len(w.live))
		clear(&w.live)
		w.bad = 0
	}
	w.refuse = true
	out, ok := strip_json_ws(`{"a":1}`, watched)
	testing.expect(t, !ok && len(out) == 0 && len(w.live) == 0, "a refused buffer yields nothing")
	testing.expect(t, !source_is_lossless(transmute([]u8)cases[0].source, nil, watched), "a refusal is never lossless")
}
