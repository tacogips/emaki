// boundary_test.odin: independent boundary, ownership and allocation checks. Expectations come
// from design.md (acceptance matrix), not from the implementation. Messages are not asserted
// where design.md does not fix them; rejection is asserted by status or by !ok.
#+test
package emaki_diagram_io

import "core:mem"
import "core:testing"

@(private = "file")
fails :: proc(t: ^testing.T, text: string, loc := #caller_location) -> Parse_Result {
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	testing.expect(t, !pr.ok, "parse must fail", loc = loc)
	testing.expect(t, pr.doc.region.head == nil, "no document on failure", loc = loc)
	return pr
}

@(test)
boundary_empty_and_bom_and_junk :: proc(t: ^testing.T) {
	pr := fails(t, "")
	testing.expect_value(t, pr.err.status, Status.Record)
	testing.expect_value(t, pr.err.line, 0)
	parse_result_destroy(&pr)

	pr = fails(t, "\n  \n\n")
	testing.expect_value(t, pr.err.line, 0)
	parse_result_destroy(&pr)

	pr = fails(t, "\xef\xbb\xbf" + DOC)
	testing.expect_value(t, pr.err.status, Status.Syntax)
	testing.expect_value(t, pr.err.line, 1)
	parse_result_destroy(&pr)

	pr = fails(t, DOC + " x")
	testing.expect_value(t, pr.err.status, Status.Syntax)
	parse_result_destroy(&pr)

	pr = fails(t, "// c\n" + DOC)
	testing.expect_value(t, pr.err.status, Status.Syntax)
	testing.expect_value(t, pr.err.line, 1)
	parse_result_destroy(&pr)

	pr = fails(t, "[1]")
	testing.expect_value(t, pr.err.status, Status.Record)
	testing.expect_value(t, pr.err.line, 1)
	parse_result_destroy(&pr)
}

@(test)
boundary_invalid_utf8_rejected :: proc(t: ^testing.T) {
	pr := fails(t, "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"\xff\"}")
	parse_result_destroy(&pr)
	pr = fails(t, "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"\xed\xa0\x80\"}") // encoded surrogate
	parse_result_destroy(&pr)
}

@(test)
boundary_surrogate_escapes :: proc(t: ^testing.T) {
	bad := [?]string{`"\ud83d"`, `"\ude00"`, `"\ude00\ud83d"`, `"\ud83dx"`, `"\ud83dA"`, `"\u12"`, `"\q"`}
	for s in bad {
		text := cat(`{"k":"doc","v":1,"id":"d","title":`, s, `}`)
		pr := fails(t, text)
		parse_result_destroy(&pr)
	}
	free_all(context.temp_allocator)

	// A valid pair is stored as one supplementary scalar and written back as raw UTF-8.
	out: Serialize_Result
	if canon(t, `{"k":"doc","v":1,"id":"d","title":"😀é\/"}`, &out) {
		testing.expect(t, contains(out.text, "\"title\":\"\U0001F600é/\""), out.text)
	}
	serialize_result_destroy(&out)
}

@(test)
boundary_crlf_equals_lf :: proc(t: ^testing.T) {
	lf, crlf: Serialize_Result
	defer serialize_result_destroy(&lf)
	defer serialize_result_destroy(&crlf)
	a := cat(DOC, "\n", EL_A, "\n")
	b := cat(DOC, "\r\n", EL_A, "\r\n")
	if canon(t, a, &lf) && canon(t, b, &crlf) {
		testing.expect_value(t, crlf.text, lf.text)
	}
	free_all(context.temp_allocator)
}

@(test)
boundary_control_chars_and_raw_newline :: proc(t: ^testing.T) {
	pr := fails(t, "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"a\tb\"}")
	parse_result_destroy(&pr)

	out: Serialize_Result
	defer serialize_result_destroy(&out)
	if canon(t, `{"k":"doc","v":1,"id":"d","title":"\u0000\u001f\n\r\t\"\\"}`, &out) {
		testing.expect(t, contains(out.text, `"title":"\u0000\u001f\n\r\t\"\\"`), out.text)
		testing.expect_value(t, out.text[len(out.text) - 1], u8('\n'))
	}
}

@(test)
boundary_result_destroy_idempotent_and_input_not_retained :: proc(t: ^testing.T) {
	buf := make([]byte, len(DOC) + 1 + len(EL_A))
	defer delete(buf)
	copy(buf, DOC)
	buf[len(DOC)] = '\n'
	copy(buf[len(DOC) + 1:], EL_A)

	pr: Parse_Result
	parse_doc_jsonl(string(buf), &pr, context.allocator)
	for i in 0 ..< len(buf) {buf[i] = 'Z'} // input is borrowed only during the call
	if testing.expect(t, pr.ok, "parse ok") {
		out: Serialize_Result
		serialize_doc_jsonl(&pr.doc.doc, &out, context.allocator)
		testing.expect(t, out.ok, "serialize ok")
		testing.expect(t, contains(out.text, `"id":"a"`), out.text)
		testing.expect(t, contains(out.text, `"title":"T"`), out.text)
		serialize_result_destroy(&out)
		serialize_result_destroy(&out) // zeroed: safe twice
	}
	parse_result_destroy(&pr)
	parse_result_destroy(&pr)
}

@(test)
boundary_no_leaks_on_success_and_failure :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)

	good := cat(DOC, "\n", EL_A, "\n", `{"k":"x","a":[1,{"b":null}]}`, "\n")
	bad := cat(DOC, "\n", EL_A, "\n", `{"k":"el"`)
	for text in ([2]string{good, bad}) {
		pr: Parse_Result
		parse_doc_jsonl(text, &pr, a)
		if pr.ok {
			out: Serialize_Result
			serialize_doc_jsonl(&pr.doc.doc, &out, a)
			serialize_result_destroy(&out)
		}
		parse_result_destroy(&pr)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	free_all(context.temp_allocator)
}
