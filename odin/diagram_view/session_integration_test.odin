#+build darwin
#+test
package emaki_diagram_view

import "core:testing"
import "core:strings"
import catalog "../diagram_catalog"
import edit "../diagram_edit"
import codec "../diagram_io"
import svg "../diagram_svg"

// Hit the same document through both exporters and the actual Metal encoder.
// Releasing the original parse immediately exercises revision ownership.
@(test)
session_move_history_and_reopen :: proc(t: ^testing.T) {
	a := context.allocator
	lib: catalog.Load_Result
	if !testing.expect(t, catalog.load_builtin(&lib, a)) {return}
	defer catalog.load_result_destroy(&lib)
	text :: `{"k":"doc","v":1,"id":"d","title":"図形","libraries":["flowchart"]}` + "\n" +
		`{"k":"el","id":"box","shape":"flowchart/rect","x":4,"y":8,"w":24,"h":24,"z":"a","style":{"fill":"#ff0000"},"extra":{"語":"検索"}}`
	p: codec.Parse_Result
	codec.parse_doc_jsonl(text, &p, a)
	defer codec.parse_result_destroy(&p)
	if !testing.expect(t, p.ok) {return}
	s: edit.Session
	if !testing.expect_value(t, edit.session_init(&s, &p.doc.doc, catalog.view(&lib.catalog), a), edit.Status.Ok) {return}
	defer edit.session_destroy(&s)
	codec.parse_result_destroy(&p)

	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	moved: codec.Serialize_Result
	defer codec.serialize_result_destroy(&moved)
	for step in 0 ..< 5 {
		switch step {
		case 1:
			res: edit.Batch_Result
			edit.apply_batch(&s, []edit.Reducer_Op{edit.Move_Elements{ids = []string{"box"}, dx = 48}}, &res, a)
			defer edit.batch_result_destroy(&res)
			if !testing.expect(t, res.ok) {return}
		case 2: testing.expect(t, edit.undo(&s).changed)
		case 3: testing.expect(t, edit.redo(&s).changed)
		case 4:
			codec.parse_doc_jsonl(moved.text, &p, a)
			if !testing.expect(t, p.ok) {return}
			edit.session_destroy(&s)
			if !testing.expect_value(t, edit.session_init(&s, &p.doc.doc, catalog.view(&lib.catalog), a), edit.Status.Ok) {return}
		}
		snap := edit.snapshot(&s)
		right := step == 1 || step >= 3
		el := snap.doc.elements[0]
		testing.expect_value(t, el.x, f64(52 if right else 4))
		style, has := el.style.?
		if !testing.expect(t, has) {return}
		side := Sidecar_Input{elements = []Style_Entry{{id = el.id, fields = {fill = style.fill}}}}
		// Host revision advances across session replacement, even if generation resets.
		in_ := fixture_input(snap.geo, snap.catalog, &side, 10000, 2, u64(step + 1))
		img, ok := render_input(t, &r, &in_)
		if !ok {return}
		for x, i in ([2]int{38, 134}) {
			j := 4 * (45 * img.w + x)
			red := img.px[j] == 255 && img.px[j + 1] == 0 && img.px[j + 2] == 0
			testing.expectf(t, red == ((i == 1) == right), "step %d x %d rgba %v", step, x, img.px[j:j+4])
		}
		exported, st := svg.export_svg(snap, {}, a)
		defer svg.svg_destroy(&exported)
		if !testing.expect_value(t, st, svg.Status.Ok) {return}
		testing.expect(t, strings.contains(string(exported.bytes), "#ff0000"))
		saved: codec.Serialize_Result
		codec.serialize_doc_jsonl(snap.doc, &saved, a)
		defer codec.serialize_result_destroy(&saved)
		if !testing.expect(t, saved.ok && strings.contains(saved.text, "検索")) {return}
		if step == 1 {
			moved, saved = saved, {}
		} else if right {
			testing.expect_value(t, saved.text, moved.text)
		}
	}
}
