#+build darwin
package emaki_diagram_input

import "core:mem"
import edit "../diagram_edit"

// Clone the document with the open label as Return would store it. The caller owns
// the copy (edit.doc_destroy). This leaves the live document, draft and history alone.
work_doc :: proc(c: ^Controller, s: ^edit.Session, out: ^edit.Owned_Doc, allocator: mem.Allocator) -> Status {
	snapshot := edit.snapshot(s)
	if snapshot.doc == nil do return .Not_Bound
	if !edit.doc_clone(out, snapshot.doc, allocator) do return .Allocation
	if !c.draft.active do return .Ok
	if c.draft.key != current_key(c, Live{snap = snapshot}) || c.draft.serial != c.serial do return .Ok
	result := copy_draft(&c.draft, out)
	if result != .Ok do edit.doc_destroy(out)
	return result
}

@(private)
copy_draft :: proc(draft: ^Draft, out: ^edit.Owned_Doc) -> Status {
	doc := &out.doc
	allocator := edit.region_allocator(&out.region)
	text := string(draft.text[:])
	if draft.is_connector {
		i := find_doc_connector(doc, draft.id)
		if i < 0 do return .Ok
		connector := &doc.connectors[i]
		previous, _ := connector.label.?
		if previous == text do return .Ok
		value, ok := own_str(allocator, text)
		if !ok do return .Allocation
		connector.label = value
		return .Ok
	}

	i := find_doc_element(doc, draft.id)
	if i < 0 || doc.elements[i].locked do return .Ok
	element := &doc.elements[i]
	previous := ""
	for label in element.labels {
		if label.key == draft.slot {
			previous = label.value
			break
		}
	}
	if previous == text do return .Ok
	slot, slot_ok := own_str(allocator, draft.slot)
	if !slot_ok do return .Allocation
	value, text_ok := own_str(allocator, text)
	if !text_ok do return .Allocation
	labels, status := with_label(allocator, element.labels, slot, value)
	if status == .Ok do element.labels = labels
	return status
}
