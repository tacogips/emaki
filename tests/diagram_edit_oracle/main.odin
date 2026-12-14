package main

import "core:fmt"
import dg "../../odin/diagram"
import e "../../odin/diagram_edit"

apply :: proc(s: ^e.Session, ops: ..e.Reducer_Op) -> int {
	r: e.Batch_Result
	e.apply_batch(s, ops, &r, context.allocator)
	defer e.batch_result_destroy(&r)
	if r.ok {return -1}
	assert(r.failure == .Reducer)
	#partial switch r.error.code {
	case .Ambiguous_Id: fmt.print("AmbiguousId ")
	case .Not_Found: fmt.print("NotFound ")
	case .Duplicate_Id: fmt.print("DuplicateId ")
	case .Invalid_Value: fmt.print("InvalidValue ")
	case: fmt.printf("unexpected_%v ", r.error.code)
	}
	idx, ok := r.error.op_index.?
	return idx if ok else -2
}

step :: proc(s: ^e.Session, code: u32, x: f64) -> int {
	switch code {
	case 0:
		return apply(s,
			e.Add_Element{id = "abcdef-one", ref_name = "a", shape = "rect", x = x, y = 2},
			e.Add_Element{id = "abcdef-two", ref_name = "b", shape = "rect", x = 30, y = 40},
			e.Add_Connector{id = "edge", from = e.Attached_Ep{el = "a", port = "p"}, to = e.Attached_Ep{el = "b", port = "p"}},
		)
	case 1:
		return apply(s, e.Move_Elements{ids = []string{"abcdef-o", "abcdef-one"}, dx = x, dy = 2})
	case 2:
		return apply(s, e.Update_Element{id = "abcdef-t", x = x, flip_x = true})
	case 3:
		return apply(s, e.Update_Connector{id = "edge", label_pos = 0.25, to = e.Free_Ep{pt = {5, 6}}})
	case 4:
		return apply(s, e.Upsert_Style{id = "style", style = {fill = "red"}})
	case 5:
		return apply(s, e.Set_Scene_Meta{scene = "main", name = "日本語"})
	case 6:
		return apply(s, e.Update_Element{id = "abcdef-one", y = x}, e.Move_Elements{ids = []string{"abcdef"}, dx = 1})
	case 7:
		return apply(s, e.Delete_Elements{ids = []string{"abcdef-two"}, mode = .Detach})
	case 8: e.undo(s)
	case 9: e.redo(s)
	case 10: return apply(s, e.Delete_Style{id = "style"})
	case 11: return apply(s, e.Delete_Connectors{ids = []string{"edge"}})
	case 12: return apply(s, e.Delete_Elements{ids = []string{"abcdef-one"}, mode = .Cascade})
	case 13: return apply(s, e.Add_Element{id = "abcdef-two", shape = "rect", x = x, y = 2})
	case 14: return apply(s, e.Add_Element{id = "abcdef-one", shape = "rect", x = x, y = 2})
	case: return apply(s)
	}
	return -1
}

main :: proc() {
	ports := []dg.Port_Def{{id = "p", x = dg.coord_lit(10), y = dg.coord_lit(20)}}
	shapes := []dg.Shape_Def{{id = "rect", default_size = {100, 50}, ports = ports}}
	catalog := dg.Shape_Catalog{shapes = shapes}
	for seed in 0 ..< 64 {
		scenes: [1]e.Scene
		doc := e.doc_new_value("doc", "Title", &scenes)
		s: e.Session
		assert(e.session_init(&s, &doc, &catalog, context.allocator) == .Ok)
		defer e.session_destroy(&s)
		rng := u32(seed)
		for i in 0 ..< 48 {
			rng = rng * 1664525 + 1013904223
			code := u32(i) if i < 9 else (rng >> 16) % 16
			failed := step(&s, code, f64(int((rng >> 8) % 301) - 150))
			d := e.snapshot(&s).doc
			h := e.history_info(&s, false)
			fmt.printf("%d %d %v %v %s %d %d", code, failed, h.can_undo, h.can_redo, d.scenes[0].name, len(d.styles), len(d.elements))
			for el in d.elements {
				fmt.printf(" %s %d %d %v", el.id, transmute(u64)el.x, transmute(u64)el.y, el.flip_x)
			}
			for c in d.connectors {
				pos, ok := c.label_pos.?
				if !ok {pos = -1}
				fmt.printf(" %s %d", c.id, transmute(u64)pos)
				for ep in ([2]e.Endpoint{c.from, c.to}) {
					switch v in ep {
					case e.Attached_Ep: fmt.printf(" %s/%s", v.el, v.port)
					case e.Free_Ep: fmt.printf(" %d:%d", transmute(u64)v.pt[0], transmute(u64)v.pt[1])
					case nil: panic("missing endpoint")
					}
				}
			}
			fmt.println()
		}
	}
}
