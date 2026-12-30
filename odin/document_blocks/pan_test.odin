#+build darwin
#+test
package document_blocks

import "core:testing"
import d "../drawing"
import rich "../rich"
import native "../document_host/native"

@(private)
pan_fixture :: proc(t: ^testing.T, x: ^Fix, doc: ^[1]d.Canvas_Doc) -> (ok: bool) {
	if !open_dirs(t, x, "pan") || !red_canvas(t, &doc[0], 5) {return false}
	doc[0].camera = {10, 20, 2}
	return fix_open(t, x, {items = {element(1, rich.Canvas{canvas_id = 5, title = "Sketch"}, 180, 120)}, canvases = doc[:]})
}

@(test)
pan_moves_the_copy_only :: proc(t: ^testing.T) {
	x, err := new(Fix)
	if !testing.expect(t, err == nil) {return}
	defer free(x)
	doc: [1]d.Canvas_Doc
	defer d.canvas_destroy(&doc[0])
	if !pan_fixture(t, x, &doc) {return}
	defer fix_close(t, x)
	_, ok := settled(t, x)
	if !ok {return}
	before := transmute([size_of(d.Canvas_Doc)]u8)doc[0]
	_, y, _, _ := slot_of(t, x, 1)
	testing.expect(t, native.surface_pan(&x.s, .Begin, 30, f64(y + 64)))
	testing.expect(t, native.surface_pan(&x.s, .Move, 60, f64(y + 54)))
	testing.expect(t, native.surface_pan(&x.s, .End, 60, f64(y + 54)))
	copy_doc := canvas_for(&x.b, 5, "Sketch")
	testing.expect_value(t, copy_doc.camera, d.Canvas_Camera{-5, 25, 2})
	testing.expect_value(t, transmute([size_of(d.Canvas_Doc)]u8)doc[0], before)
}

@(test)
bar_does_not_pan :: proc(t: ^testing.T) {
	x, err := new(Fix)
	if !testing.expect(t, err == nil) {return}
	defer free(x)
	doc: [1]d.Canvas_Doc
	defer d.canvas_destroy(&doc[0])
	if !pan_fixture(t, x, &doc) {return}
	defer fix_close(t, x)
	_, ok := settled(t, x)
	if !ok {return}
	_, y, _, _ := slot_of(t, x, 1)
	testing.expect(t, !native.surface_pan(&x.s, .Begin, 30, f64(y + 12)))
	testing.expect(t, !native.surface_pinch(&x.s, 30, f64(y + 12), 0.5))
}

@(test)
replace_drops_the_pan :: proc(t: ^testing.T) {
	x, err := new(Fix)
	if !testing.expect(t, err == nil) {return}
	defer free(x)
	doc: [1]d.Canvas_Doc
	defer d.canvas_destroy(&doc[0])
	if !pan_fixture(t, x, &doc) {return}
	defer fix_close(t, x)
	_, ok := settled(t, x)
	if !ok {return}
	_, y, _, _ := slot_of(t, x, 1)
	if !testing.expect(t, native.surface_pan(&x.s, .Begin, 30, f64(y + 64))) {return}
	// Rebind the source while the same drawing ID is still present.
	items := [1]rich.Rich_Element{element(1, rich.Canvas{canvas_id = 5, title = "Sketch"}, 180, 120)}
	if !bind(t, x, items[:], "replacement") {return}
	_, ok = settled(t, x)
	if !ok {return}
	testing.expect(t, !native.surface_pan(&x.s, .Move, 60, f64(y + 54)))
	testing.expect_value(t, canvas_for(&x.b, 5, "Sketch").camera, doc[0].camera)
}
