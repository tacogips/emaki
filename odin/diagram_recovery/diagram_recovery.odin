#+build darwin
package diagram_recovery

import "base:runtime"
import "core:strings"

import edit "../diagram_edit"
import input "../diagram_input"
import codec "../diagram_io"
import "../recovery"

Stamp :: struct {generation, draft, edits: u64}

stamp :: proc(c: ^input.Controller, s: ^edit.Session) -> Stamp {
	result := Stamp{generation = edit.generation(s)}
	if c.draft.active do result.draft, result.edits = c.draft.serial, c.draft.edits
	return result
}

snapshot :: proc(c: ^input.Controller, s: ^edit.Session, generation: u64, out: ^recovery.Snapshot, allocator: runtime.Allocator) -> recovery.Capture {
	doc, err := new(edit.Owned_Doc, allocator)
	if err != nil do return .Failed
	if input.work_doc(c, s, doc, allocator) != .Ok {
		free(doc, allocator)
		return .Failed
	}
	// lifetime: the snapshot owns doc and its region until release.
	out^ = {generation = generation, data = doc, encode = encode, release = release}
	return .Ready
}

@(private)
encode :: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool) {
	doc := (^edit.Owned_Doc)(data)
	result: codec.Serialize_Result
	codec.serialize_doc_jsonl(&doc.doc, &result, allocator)
	defer codec.serialize_result_destroy(&result)
	if !result.ok do return "", false
	body, err := strings.clone(result.text, allocator)
	return body, err == nil
}

@(private)
release :: proc(data: rawptr, allocator: runtime.Allocator) {
	doc := (^edit.Owned_Doc)(data)
	edit.doc_destroy(doc)
	free(doc, allocator)
}

restore :: proc(s: ^edit.Session, body: string, allocator: runtime.Allocator) -> bool {
	parsed: codec.Parse_Result
	defer codec.parse_result_destroy(&parsed)
	codec.parse_doc_jsonl(body, &parsed, allocator)
	if !parsed.ok do return false
	current := edit.snapshot(s)
	report: edit.Compat_Report
	if !edit.catalog_validate_doc(&parsed.doc.doc, current.catalog, allocator, &report) do return false
	return edit.replace_document(s, &parsed.doc.doc) == .Ok
}
