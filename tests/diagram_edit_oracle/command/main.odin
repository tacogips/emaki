package main

import "core:fmt"
import "core:os"
import "core:strings"
import cat "../../../odin/diagram_catalog"
import dc "../../../odin/diagram_command"
import edit "../../../odin/diagram_edit"

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	lr: cat.Load_Result
	ok := cat.load_jsonl(nil, lines[0], &lr, context.allocator)
	assert(ok)
	defer cat.load_result_destroy(&lr)
	doc: edit.Owned_Doc
	ok = edit.doc_new(&doc, "doc", "Example", context.allocator)
	assert(ok)
	defer edit.doc_destroy(&doc)
	s: dc.Session
	st := dc.session_init(&s, &doc.doc, &lr.catalog, context.allocator)
	assert(st == .Ok)
	defer dc.session_destroy(&s)
	for request in lines[1:] {
		reply: dc.Json_Result
		dc.execute_json(&s, request, &reply, context.allocator)
		defer dc.json_result_destroy(&reply)
		if reply.status == .Ok {
			fmt.println(string(reply.bytes))
		} else {
			assert(reply.status == .Command_Error)
			wire: dc.Wire
			dc.encode_error(reply.error, &wire, context.allocator)
			defer dc.wire_destroy(&wire)
			assert(wire.status == .Ok)
			fmt.println(string(wire.bytes))
		}
	}
}
