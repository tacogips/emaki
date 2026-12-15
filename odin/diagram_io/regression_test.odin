// regression_test.odin: minimized regressions for review round 2 (see review.md findings 1-3).
#+test
package emaki_diagram_io

import dg "../diagram"
import edit "../diagram_edit"
import "core:mem"
import "core:testing"

// Finding 1: members_make used to swallow allocation failure, so a document whose only large scratch
// allocations were the member pre-sizes (element with `adj` and an empty style, connector with empty
// heads) could report ok despite an injected fault. The fault is sticky, so every run that hit it
// must fail with Out_Of_Memory, carry an owned diagnostic and leave nothing behind.
@(test)
serialize_member_presize_fault_sweep :: proc(t: ^testing.T) {
	d: edit.Owned_Doc
	testing.expect(t, edit.doc_new(&d, "d", "T", context.allocator), "doc")
	defer edit.doc_destroy(&d)
	hdr_extra := `{"pad":"0123456789012345678901234567890123456789"}`
	d.doc.extra = []edit.Extra_Entry{{"h", edit.Opaque{bytes = transmute([]byte)hdr_extra}}}
	defer {d.doc.extra = nil}
	adj := []dg.Adj_Entry{{"a", 1}, {"b", 2}, {"c", 3}}
	els := []edit.Element{{id = "e", shape = "rect", z = "a", adj = adj, style = edit.Visual_Style{}}}
	conns := []edit.Connector{{id = "c", z = "a", from = edit.Free_Ep{pt = {1, 2}}, to = edit.Free_Ep{pt = {3, 4}}}}
	d.doc.elements = els
	d.doc.connectors = conns
	defer {
		d.doc.elements = nil
		d.doc.connectors = nil
	}

	reference: Serialize_Result
	serialize_doc_jsonl(&d.doc, &reference, context.allocator)
	defer serialize_result_destroy(&reference)
	testing.expect(t, reference.ok, "reference save")

	clean := false
	for n in 1 ..< 20000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		out: Serialize_Result
		serialize_doc_jsonl(&d.doc, &out, fault_allocator(&fault))
		if out.ok {
			testing.expect(t, !fault.hit, "an injected fault must never be swallowed")
			testing.expect_value(t, out.text, reference.text)
			clean = !fault.hit
		} else {
			testing.expect(t, fault.hit, "only an injected fault fails a valid save")
			testing.expect_value(t, out.err.status, Status.Out_Of_Memory)
			testing.expect(t, len(out.err.message) > 0, "owned diagnostic present")
			testing.expect_value(t, len(out.text), 0)
		}
		serialize_result_destroy(&out)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if clean {break}
	}
	testing.expect(t, clean, "the sweep reached a fault-free run")
}
