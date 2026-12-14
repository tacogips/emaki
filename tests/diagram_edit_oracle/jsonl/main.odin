package main

import "core:fmt"
import "core:os"
import codec "../../../odin/diagram_io"

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	p: codec.Parse_Result
	codec.parse_doc_jsonl(string(data), &p, context.allocator)
	defer codec.parse_result_destroy(&p)
	if !p.ok {fmt.panicf("parse at %d: %s", p.err.line, p.err.message)}
	out: codec.Serialize_Result
	codec.serialize_doc_jsonl(&p.doc.doc, &out, context.allocator)
	defer codec.serialize_result_destroy(&out)
	if !out.ok {fmt.panicf("serialize: %s", out.err.message)}
	fmt.print(out.text)
}
