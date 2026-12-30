// jsonl_test.odin: behaviour tests for parse_doc_jsonl / serialize_doc_jsonl. Expected bytes are
// derived from the Rust oracle's rules (jsonl.rs, model.rs, serde_json 1.0.157) and reviewed by
// hand; oracle_cases_test.odin carries the table the Rust harness under the Raven output directory regenerates.
#+test
package emaki_diagram_io

import edit "../diagram_edit"
import "core:mem"
import "core:fmt"
import "core:testing"

DOC :: `{"k":"doc","v":1,"id":"d","title":"T","libraries":[]}`
EL_A :: `{"k":"el","id":"a","shape":"rect","x":1,"y":2,"w":3,"h":4,"z":"a"}`

// Runtime concatenation (Odin only concatenates constants with `+`). Uses the temp allocator;
// tests that call it end with `free_all(context.temp_allocator)`.
cat :: proc(parts: ..string) -> string {
	b := buf_make(context.temp_allocator)
	for part in parts {
		buf_str(&b, part)
	}
	return buf_view(&b)
}

fbits :: proc(f: f64) -> u64 {
	return transmute(u64)f
}

ibits :: proc(i: i64) -> u64 {
	return u64(i)
}

// Parse then serialize; both results must succeed. The caller destroys `out`.
canon :: proc(t: ^testing.T, text: string, out: ^Serialize_Result) -> bool {
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	defer parse_result_destroy(&pr)
	if !pr.ok {
		testing.expectf(t, false, "parse failed: %v line %v: %v", pr.err.status, pr.err.line, pr.err.message)
		return false
	}
	serialize_doc_jsonl(&pr.doc.doc, out, context.allocator)
	if !out.ok {
		testing.expectf(t, false, "serialize failed: %v: %v", out.err.status, out.err.message)
		return false
	}
	return true
}

// Expects a parse failure with the given status, line and (when non-empty) message.
expect_parse_error :: proc(t: ^testing.T, text: string, status: Status, line: int, message: string, loc := #caller_location) {
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	defer parse_result_destroy(&pr)
	testing.expect(t, !pr.ok, "parse must fail", loc = loc)
	testing.expect_value(t, pr.err.status, status, loc)
	testing.expect_value(t, pr.err.line, line, loc)
	if len(message) > 0 {testing.expect_value(t, pr.err.message, message, loc)}
	testing.expect(t, pr.doc.region.head == nil, "no document on failure", loc = loc)
}

@(test)
rust_round_trip_is_stable_and_preserves_extensions :: proc(t: ^testing.T) {
	input := `{"k":"doc","v":1,"id":"d","title":"Test","libraries":[],"future":{"a":1}}` + "\n" + `{"k":"el","id":"a","shape":"rect","x":-0.0,"y":12.50,"w":10,"h":20,"z":"a","future":{"nested":[1,2]}}` + "\n" + `{"k":"future","data":{"x":1}}` + "\n"
	want :=
		`{"k":"doc","v":1,"id":"d","title":"Test","libraries":[],"future":{"a":1}}` + "\n" +
		`{"k":"scene","id":"main","name":"Main"}` + "\n" +
		`{"k":"el","id":"a","shape":"rect","x":0,"y":12.5,"w":10,"h":20,"z":"a","future":{"nested":[1,2]}}` + "\n" +
		`{"k":"future","data":{"x":1}}` + "\n"
	first: Serialize_Result
	if !canon(t, input, &first) {return}
	defer serialize_result_destroy(&first)
	testing.expect_value(t, first.text, want)
	second: Serialize_Result
	if !canon(t, first.text, &second) {return}
	defer serialize_result_destroy(&second)
	testing.expect_value(t, second.text, first.text)
}

@(test)
endpoint_rejects_mixed_and_preserves_extra :: proc(t: ^testing.T) {
	mixed := DOC + "\n" + `{"k":"conn","id":"c","from":{"pt":[1,2],"el":"a","port":"p"},"to":{"pt":[0,0]},"z":"a"}`
	expect_parse_error(t, mixed, .Schema, 2, "free endpoint cannot contain attachment fields")
	null_attach := DOC + "\n" + `{"k":"conn","id":"c","from":{"pt":[1,2],"pos":null},"to":{"pt":[0,0]},"z":"a"}`
	expect_parse_error(t, null_attach, .Schema, 2, "free endpoint cannot contain attachment fields")
	no_port := DOC + "\n" + `{"k":"conn","id":"c","from":{"el":"a"},"to":{"pt":[0,0]},"z":"a"}`
	expect_parse_error(t, no_port, .Schema, 2, "missing field `port`")
	bad_pt := DOC + "\n" + `{"k":"conn","id":"c","from":{"pt":[1]},"to":{"pt":[0,0]},"z":"a"}`
	expect_parse_error(t, bad_pt, .Schema, 2, "invalid length 1, expected an array of length 2")

	ok_text := DOC + "\n" + `{"k":"conn","id":"c","from":{"el":"a","port":"p","pos":0.5,"future":{"x":2}},"to":{"pt":[1,2],"more":[true,null]},"z":"a"}` + "\n"
	out: Serialize_Result
	if !canon(t, ok_text, &out) {return}
	defer serialize_result_destroy(&out)
	want :=
		DOC + "\n" +
		`{"k":"scene","id":"main","name":"Main"}` + "\n" +
		`{"k":"conn","id":"c","from":{"el":"a","future":{"x":2},"port":"p","pos":0.5},"to":{"more":[true,null],"pt":[1,2]},"routing":"straight","axis":"auto","heads":{},"z":"a"}` + "\n"
	testing.expect_value(t, out.text, want)
}

@(test)
lines_and_error_precedence :: proc(t: ^testing.T) {
	missing := Status.Record
	expect_parse_error(t, "", missing, 0, "missing document record")
	expect_parse_error(t, "\n \t\n\u3000\n", missing, 0, "missing document record")
	bad_el :: `{"k":"el","id":"a"}`
	expect_parse_error(t, DOC + "\n" + bad_el + "\n", .Schema, 2, "missing field `shape`")
	// scanning errors beat an earlier queued schema error
	expect_parse_error(t, DOC + "\n" + bad_el + "\n" + DOC, .Record, 3, "duplicate document record")
	expect_parse_error(t, DOC + "\n" + bad_el + "\n{", .Syntax, 3, "EOF while parsing an object at line 1 column 1")
	expect_parse_error(t, DOC + "\n" + bad_el + "\n[1]", .Record, 3, "record must be an object")
	expect_parse_error(t, DOC + "\n" + bad_el + "\n" + `{"a":1}`, .Record, 3, "missing or invalid record kind")
	expect_parse_error(t, DOC + "\n" + `{"k":5}`, .Record, 2, "missing or invalid record kind")
	// a header-less text fails at EOF even when every record is fine
	expect_parse_error(t, EL_A, missing, 0, "missing document record")
	// Unicode-whitespace-only lines are skipped but still counted
	expect_parse_error(t, DOC + "\n\u3000\n\u00a0 \n" + bad_el, .Schema, 4, "missing field `shape`")
	expect_parse_error(t, DOC + "\n" + `{"k":"doc"}` + "\n", .Record, 2, "duplicate document record")

	pr: Parse_Result
	// late header, CRLF, lone CR at the end, no final LF
	parse_doc_jsonl(EL_A + "\r\n" + DOC + "\r\n\r\n" + `{"k":"zz"}` + "\r", &pr, context.allocator)
	testing.expect(t, pr.ok, "late header with CRLF parses")
	testing.expect_value(t, len(pr.doc.doc.elements), 1)
	testing.expect_value(t, len(pr.doc.doc.unknown_records), 1)
	parse_result_destroy(&pr)

	// the final LF adds no phantom line
	parse_doc_jsonl(DOC + "\n", &pr, context.allocator)
	testing.expect(t, pr.ok, "single header")
	parse_result_destroy(&pr)

	testing.expect_value(t, pr.err.line, 0)
	// zero result destroy is safe
	parse_result_destroy(&pr)
}

@(test)
syntax_error_texts :: proc(t: ^testing.T) {
	expect_parse_error(t, "\xef\xbb\xbf" + DOC, .Syntax, 1, "expected value at line 1 column 1")
	expect_parse_error(t, DOC + " x", .Syntax, 1, "trailing characters at line 1 column 55")
	expect_parse_error(t, `{"k":"doc"} x`, .Syntax, 1, "trailing characters at line 1 column 13")
	expect_parse_error(t, `{"k":"doc",}`, .Syntax, 1, "trailing comma at line 1 column 12")
	expect_parse_error(t, `{"k" "doc"}`, .Syntax, 1, "expected `:` at line 1 column 6")
	expect_parse_error(t, `{k:1}`, .Syntax, 1, "key must be a string at line 1 column 2")
	expect_parse_error(t, `{"k":"doc"`, .Syntax, 1, "EOF while parsing an object at line 1 column 10")
	expect_parse_error(t, `{"k":nul}`, .Syntax, 1, "expected ident at line 1 column 9")
	expect_parse_error(t, `{"k":01}`, .Syntax, 1, "invalid number at line 1 column 7")
	// exponent without digits: EOF vs. a non-digit byte (serde_json peek_error positions)
	expect_parse_error(t, `{"k":1e`, .Syntax, 1, "EOF while parsing a value at line 1 column 7")
	expect_parse_error(t, `{"k":0e-`, .Syntax, 1, "EOF while parsing a value at line 1 column 8")
	expect_parse_error(t, `{"k":1e}`, .Syntax, 1, "invalid number at line 1 column 8")
	expect_parse_error(t, `{"k":1e+}`, .Syntax, 1, "invalid number at line 1 column 9")
	expect_parse_error(t, `{"k":0e-}`, .Syntax, 1, "invalid number at line 1 column 9")
	expect_parse_error(t, `// c`, .Syntax, 1, "expected value at line 1 column 1")
	expect_parse_error(t, `{"k":1e999}`, .Syntax, 1, "number out of range at line 1 column 10")
	expect_parse_error(t, `{"k":"a\qb"}`, .Syntax, 1, "invalid escape at line 1 column 9")
	expect_parse_error(t, "{\"k\":\"a\x01\"}", .Syntax, 1, "control character (\\u0000-\\u001F) found while parsing a string at line 1 column 8")
	expect_parse_error(t, `[`, .Syntax, 1, "EOF while parsing a list at line 1 column 1")
}

@(test)
duplicate_keys_last_wins :: proc(t: ^testing.T) {
	pr: Parse_Result
	defer parse_result_destroy(&pr)
	parse_doc_jsonl(`{"k":"doc","v":1,"v":2,"id":"x","\u0069d":"y","title":5,"title":"T"}`, &pr, context.allocator)
	testing.expect(t, pr.ok, "overwritten wrong type is superseded")
	testing.expect_value(t, pr.doc.doc.v, u32(2))
	testing.expect_value(t, pr.doc.doc.id, "y")
	testing.expect_value(t, pr.doc.doc.title, "T")
	parse_result_destroy(&pr)

	// the last occurrence of `k` decides the kind
	parse_doc_jsonl(`{"k":"zzz","k":"doc","v":1,"id":"d","title":"T"}`, &pr, context.allocator)
	testing.expect(t, pr.ok, "repeated k")
	parse_result_destroy(&pr)

	expect_parse_error(t, `{"k":"doc","v":1,"id":"d","title":"T","title":5}`, .Schema, 1, "invalid type: integer `5`, expected a string")
	// a malformed overwritten value is still a syntax error
	expect_parse_error(t, `{"k":"doc","v":1,"v":tru,"id":"d","title":"T"}`, .Syntax, 1, "")

	out: Serialize_Result
	if !canon(t, DOC + "\n" + `{"k":"zz","a":{"b":1,"b":2,"c":[{"d":1,"d":null}]}}`, &out) {return}
	defer serialize_result_destroy(&out)
	testing.expect(t, contains(out.text, `{"k":"zz","a":{"b":2,"c":[{"d":null}]}}`), "nested duplicates keep the last value")
}

contains :: proc(hay, needle: string) -> bool {
	if len(needle) == 0 {return true}
	if len(needle) > len(hay) {return false}
	for i in 0 ..= len(hay) - len(needle) {
		if hay[i:i + len(needle)] == needle {return true}
	}
	return false
}

@(test)
numbers_are_exact_and_spelled_like_serde :: proc(t: ^testing.T) {
	input :=
		`{"k":"doc","v":1,"id":"d","title":"T","libraries":[],"a":9007199254740993,"b":-0,"c":1.50,"d":1E2,"e":1e-7,"f":18446744073709551616,"g":0.1,"h":-5,"i":2.5e0,"j":-9223372036854775808,"k2":18446744073709551615,"l":1e-999}` +
		"\n"
	want :=
		`{"k":"doc","v":1,"id":"d","title":"T","libraries":[],"a":9007199254740993,"b":-0.0,"c":1.5,"d":100.0,"e":1e-7,"f":1.8446744073709552e+19,"g":0.1,"h":-5,"i":2.5,"j":-9223372036854775808,"k2":18446744073709551615,"l":0.0}` +
		"\n" +
		`{"k":"scene","id":"main","name":"Main"}` +
		"\n"
	out: Serialize_Result
	if !canon(t, input, &out) {return}
	defer serialize_result_destroy(&out)
	testing.expect_value(t, out.text, want)
	again: Serialize_Result
	if !canon(t, out.text, &again) {return}
	defer serialize_result_destroy(&again)
	testing.expect_value(t, again.text, out.text)

	expect_parse_error(t, `{"k":"doc","v":4294967296,"id":"d","title":"T"}`, .Schema, 1, "invalid value: integer `4294967296`, expected u32")
	expect_parse_error(t, `{"k":"doc","v":-1,"id":"d","title":"T"}`, .Schema, 1, "invalid value: integer `-1`, expected u32")
	expect_parse_error(t, `{"k":"doc","v":1.0,"id":"d","title":"T"}`, .Schema, 1, "invalid type: floating point `1.0`, expected u32")
	expect_parse_error(t, `{"k":"doc","v":-0.0,"id":"d","title":"T"}`, .Schema, 1, "invalid type: floating point `-0.0`, expected u32")
	expect_parse_error(t, `{"k":"doc","v":1e-7,"id":"d","title":"T"}`, .Schema, 1, "invalid type: floating point `1e-7`, expected u32")
	expect_parse_error(t, `{"k":"doc","v":1.5e20,"id":"d","title":"T"}`, .Schema, 1, "invalid type: floating point `1.5e+20`, expected u32")
	expect_parse_error(t, `{"k":"doc","v":-9223372036854775809,"id":"d","title":"T"}`, .Schema, 1, "invalid type: floating point `-9.223372036854776e+18`, expected u32")
	pr: Parse_Result
	defer parse_result_destroy(&pr)
	parse_doc_jsonl(`{"k":"doc","v":4294967295,"id":"d","title":"T"}`, &pr, context.allocator)
	testing.expect(t, pr.ok, "u32 maximum")
	testing.expect_value(t, pr.doc.doc.v, max(u32))
}

@(test)
quantization_rules :: proc(t: ^testing.T) {
	// x/y/w/h at 1/100, opacity at 1/10000, pos at 1/10000; ties away from zero; -0 becomes 0
	el :: `{"k":"el","id":"a","shape":"r","x":0.005,"y":-0.005,"w":1.234,"h":4,"rot":-0.001,"z":"a","style":{"opacity":0.00005,"fill":"red"},"labelBounds":[0.126,1,2,3.456]}`
	out: Serialize_Result
	if !canon(t, DOC + "\n" + el + "\n", &out) {return}
	defer serialize_result_destroy(&out)
	want :=
		DOC + "\n" +
		`{"k":"scene","id":"main","name":"Main"}` + "\n" +
		`{"k":"el","id":"a","shape":"r","x":0.01,"y":-0.01,"w":1.23,"h":4,"z":"a","style":{"fill":"red","opacity":0.0001},"labelBounds":[0.13,1,2,3.46]}` + "\n"
	testing.expect_value(t, out.text, want)
}

@(test)
string_escapes_round_trip :: proc(t: ^testing.T) {
	text := `{"k":"doc","v":1,"id":"a\u00e9\ud83d\ude00\n\u0001\/\"\\","title":"\u0000\b\f\r\t\u001f\u007f é😀","libraries":["x\ty"],"q\"k":1}`
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	testing.expect(t, pr.ok, "escapes parse")
	testing.expect_value(t, pr.doc.doc.id, "aé😀\n\x01/\"\\")
	testing.expect_value(t, pr.doc.doc.title, "\x00\x08\x0c\r\t\x1f\x7f é😀")
	out: Serialize_Result
	serialize_doc_jsonl(&pr.doc.doc, &out, context.allocator)
	parse_result_destroy(&pr)
	defer serialize_result_destroy(&out)
	testing.expect(t, out.ok, "serializes")
	want :=
		`{"k":"doc","v":1,"id":"aé😀\n\u0001/\"\\","title":"\u0000\b\f\r\t\u001f` + "\x7f" + ` é😀","libraries":["x\ty"],"q\"k":1}` + "\n" +
		`{"k":"scene","id":"main","name":"Main"}` + "\n"
	testing.expect_value(t, out.text, want)

	// supplementary extremes decode to one scalar
	parse_doc_jsonl(`{"k":"doc","v":1,"id":"\ud800\udc00\udbff\udfff","title":"t"}`, &pr, context.allocator)
	testing.expect(t, pr.ok, "surrogate pairs")
	testing.expect_value(t, pr.doc.doc.id, "\U00010000\U0010FFFF")
	parse_result_destroy(&pr)

	ID_PREFIX :: `{"k":"doc","v":1,"id":`
	ID_SUFFIX :: `,"title":"t"}`
	{
		// valid sibling through the identical formatting path
		good := fmt.tprintf("%s%s%s", ID_PREFIX, `"aé\n"`, ID_SUFFIX)
		testing.expect_value(t, good, `{"k":"doc","v":1,"id":"aé\n","title":"t"}`)
		parse_doc_jsonl(good, &pr, context.allocator)
		testing.expect(t, pr.ok, "valid sibling parses")
		testing.expect_value(t, pr.doc.doc.id, "aé\n")
		parse_result_destroy(&pr)
	}
	for bad in([]string{`"\ud800"`, `"\udc00"`, `"\ud800\u0041"`, `"\udc00\ud800"`, `"\u12"`, `"\u12g4"`, `"\x"`, `"abc`, "\"a\tb\"", `"\ud800\`}) {
		// JSON braces never appear in a format string (Odin fmt parses `{`): prefix, the id
		// string under test and suffix are all %s arguments.
		bad_line := fmt.tprintf("%s%s%s", ID_PREFIX, bad, ID_SUFFIX)
		// exact bytes carry the designated id string, never a format error marker
		testing.expect_value(t, bad_line, cat(ID_PREFIX, bad, ID_SUFFIX))
		testing.expect_value(t, len(bad_line), len(ID_PREFIX) + len(bad) + len(ID_SUFFIX))
		expect_parse_error(t, bad_line, .Syntax, 1, "")
	}
	free_all(context.temp_allocator)
	// the same escapes in keys
	expect_parse_error(t, `{"k":"doc","v":1,"id":"d","title":"t","\ud800":1}`, .Syntax, 1, "")
}

@(test)
defaults_order_and_scene_fill :: proc(t: ^testing.T) {
	text :=
		DOC + "\n" +
		`{"k":"scene","id":"s2","name":"Two","order":"b"}` + "\n" +
		`{"k":"scene","id":"s1","name":"One","order":"a"}` + "\n" +
		`{"k":"el","id":"e2","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"b"}` + "\n" +
		`{"k":"el","id":"e1","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"a","s":"s2"}` + "\n" +
		`{"k":"conn","id":"c","from":{"pt":[0,0]},"to":{"el":"e1","port":"p","pos":0.12345},"z":"a"}` + "\n"
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	testing.expect(t, pr.ok, "parses")
	// parse order is stream order; the missing scene is the first scene's ID
	testing.expect_value(t, pr.doc.doc.scenes[0].id, "s2")
	testing.expect_value(t, pr.doc.doc.elements[0].id, "e2")
	scene, has := pr.doc.doc.elements[0].scene.?
	testing.expect(t, has && scene == "s2", "scene filled from the first scene")
	out: Serialize_Result
	serialize_doc_jsonl(&pr.doc.doc, &out, context.allocator)
	parse_result_destroy(&pr)
	defer serialize_result_destroy(&out)
	want :=
		DOC + "\n" +
		`{"k":"scene","id":"s1","name":"One","order":"a"}` + "\n" +
		`{"k":"scene","id":"s2","name":"Two","order":"b"}` + "\n" +
		`{"k":"el","id":"e1","s":"s2","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"a"}` + "\n" +
		`{"k":"el","id":"e2","s":"s2","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"b"}` + "\n" +
		`{"k":"conn","id":"c","s":"s2","from":{"pt":[0,0]},"to":{"el":"e1","port":"p","pos":0.1235},"routing":"straight","axis":"auto","heads":{},"z":"a"}` + "\n"
	testing.expect_value(t, out.text, want)
}

@(test)
enum_and_head_forms :: proc(t: ^testing.T) {
	conn := proc(extra: string) -> string {
		return fmt.tprintf("%s\n%s%s}", DOC, `{"k":"conn","id":"c","from":{"pt":[0,0]},"to":{"pt":[1,1]},"z":"a",`, extra)
	}
	expect_parse_error(t, conn(`"routing":"diag"`), .Schema, 2, "unknown variant `diag`, expected one of `straight`, `orthogonal`, `manual`")
	expect_parse_error(t, conn(`"routing":3`), .Schema, 2, "invalid type: integer `3`, expected string or map")
	expect_parse_error(t, conn(`"routing":null`), .Schema, 2, "invalid type: null, expected string or map")
	expect_parse_error(t, conn(`"heads":{"start":"x"}`), .Schema, 2, "unknown variant `x`, expected one of `none`, `arrow`, `triangle`, `dot`, `open`, `diamond`, `diamond-open`, `circle`, `bar`, `crow-foot`")
	expect_parse_error(t, conn(`"heads":3`), .Schema, 2, "invalid type: integer `3`, expected struct Arrowheads")
	expect_parse_error(t, conn(`"heads":[null,"bar",1]`), .Schema, 2, "invalid length 3, expected fewer elements in array")

	text := conn(`"routing":{"manual":null},"axis":"vertical","heads":["diamond-open",null],"waypoints":[[1,2],[3.5,4]],"avoid":false,"bend":0.33333,"labelOffset":[1,2],"label":"","labelPos":0,"class":"c1"`)
	out: Serialize_Result
	if !canon(t, text, &out) {return}
	defer serialize_result_destroy(&out)
	want :=
		DOC + "\n" +
		`{"k":"scene","id":"main","name":"Main"}` + "\n" +
		`{"k":"conn","id":"c","from":{"pt":[0,0]},"to":{"pt":[1,1]},"routing":"manual","axis":"vertical","bend":0.3333,"avoid":false,"waypoints":[[1,2],[3.5,4]],"heads":{"start":"diamond-open"},"label":"","labelPos":0,"labelOffset":[1,2],"z":"a","class":"c1"}` + "\n"
	testing.expect_value(t, out.text, want)

	// scene routing accepts the sequence form too
	scene := DOC + "\n" + `{"k":"scene","id":"s","name":"S","routing":["orthogonal",true],"kind":"k","extra":[1]}` + "\n"
	out2: Serialize_Result
	if !canon(t, scene, &out2) {return}
	defer serialize_result_destroy(&out2)
	testing.expect(t, contains(out2.text, `{"k":"scene","id":"s","name":"S","kind":"k","routing":{"avoid":true,"routing":"orthogonal"},"extra":[1]}`), "sequence form")
}

@(test)
unknown_records_survive_and_sort :: proc(t: ^testing.T) {
	text :=
		`{"k":"doc","v":1,"id":"d","title":"T","unknown_records":[{"kind":"mid","data":{"q":1}},["arr",{"w":2}]],"unknownRecords":[1],"snake_case":true}` + "\n" +
		`{"k":"zeta","b":1}` + "\n" +
		`{"k":"alpha","z":1}` + "\n" +
		`{"k":"alpha","a":2}` + "\n" +
		`{"k":""}` + "\n" +
		`{"k":"zzz","style":{}}` + "\n" +
		`{"k":"alpha","a":2}` + "\n"
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	testing.expect(t, pr.ok, "parses")
	testing.expect_value(t, len(pr.doc.doc.unknown_records), 8)
	testing.expect_value(t, pr.doc.doc.unknown_records[0].kind, "mid")
	testing.expect_value(t, pr.doc.doc.unknown_records[1].kind, "arr")
	testing.expect_value(t, pr.doc.doc.unknown_records[2].kind, "zeta")
	out: Serialize_Result
	serialize_doc_jsonl(&pr.doc.doc, &out, context.allocator)
	parse_result_destroy(&pr)
	defer serialize_result_destroy(&out)
	want :=
		`{"k":"doc","v":1,"id":"d","title":"T","libraries":[],"snake_case":true}` + "\n" +
		`{"k":"scene","id":"main","name":"Main"}` + "\n" +
		`{"k":""}` + "\n" +
		`{"k":"alpha","a":2}` + "\n" +
		`{"k":"alpha","a":2}` + "\n" +
		`{"k":"alpha","z":1}` + "\n" +
		`{"k":"arr","w":2}` + "\n" +
		`{"k":"mid","q":1}` + "\n" +
		`{"k":"zeta","b":1}` + "\n" +
		`{"k":"zzz"}` + "\n"
	testing.expect_value(t, out.text, want)
}

deep_text :: proc(containers: int) -> []byte {
	prefix := `{"k":"doc","v":1,"id":"d","title":"T","deep":`
	n := containers - 1 // the record object is the first container
	buf := make([]byte, len(prefix) + 2 * n + 1)
	copy(buf, transmute([]byte)string(prefix))
	for i in 0 ..< n {
		buf[len(prefix) + i] = '['
		buf[len(prefix) + n + i] = ']'
	}
	buf[len(buf) - 1] = '}'
	return buf
}

@(test)
recursion_limit_matches_serde :: proc(t: ^testing.T) {
	ok_text := deep_text(127)
	defer delete(ok_text)
	out: Serialize_Result
	if canon(t, string(ok_text), &out) {
		// the opaque block round-trips at the deepest accepted nesting
		testing.expect(t, contains(out.text, `"deep":[[[[`), "deep value kept")
		again: Serialize_Result
		if canon(t, out.text, &again) {
			testing.expect_value(t, again.text, out.text)
			serialize_result_destroy(&again)
		}
		serialize_result_destroy(&out)
	}
	bad_text := deep_text(128)
	defer delete(bad_text)
	pr: Parse_Result
	parse_doc_jsonl(string(bad_text), &pr, context.allocator)
	testing.expect(t, !pr.ok, "128 containers are rejected")
	testing.expect_value(t, pr.err.status, Status.Depth)
	testing.expect_value(t, pr.err.line, 1)
	testing.expect(t, contains(pr.err.message, "recursion limit exceeded at line 1 column "), "message")
	parse_result_destroy(&pr)
}

@(test)
invalid_utf8_input_is_rejected :: proc(t: ^testing.T) {
	bytes := []byte{'{', '"', 'k', '"', ':', '"', 0xFF, '"', '}'}
	expect_parse_error(t, string(bytes), .Invalid_Input, 1, "input is not valid UTF-8")
	both := []byte{'\n', 0xC3, '\n'}
	expect_parse_error(t, string(both), .Invalid_Input, 2, "input is not valid UTF-8")
}

@(test)
style_extends_and_visual_fields :: proc(t: ^testing.T) {
	text :=
		DOC + "\n" +
		`{"k":"style","id":"b","style":{"fill":"red","strokeDashArray":[2,3.5],"dash":"dotted","fontWeight":700,"opacity":0.5,"weird_key":{"z":[1]},"strokeWidth":2}}` + "\n" +
		`{"k":"style","id":"a","extends":"b","style":{},"extra_field":null}` + "\n"
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	testing.expect(t, pr.ok, "parses")
	out: Serialize_Result
	serialize_doc_jsonl(&pr.doc.doc, &out, context.allocator)
	parse_result_destroy(&pr)
	defer serialize_result_destroy(&out)
	// sorted by id; the empty class style vanishes on save (and then fails to reload, as in Rust)
	want :=
		DOC + "\n" +
		`{"k":"style","id":"a","extends":"b","extra_field":null}` + "\n" +
		`{"k":"style","id":"b","style":{"dash":"dotted","fill":"red","fontWeight":700,"opacity":0.5,"strokeDashArray":[2.0,3.5],"strokeWidth":2.0,"weird_key":{"z":[1]}}}` + "\n" +
		`{"k":"scene","id":"main","name":"Main"}` + "\n"
	testing.expect_value(t, out.text, want)
	expect_parse_error(t, out.text, .Schema, 2, "missing field `style`")
}

@(test)
serialize_rejects_unwritable_documents :: proc(t: ^testing.T) {
	d: edit.Owned_Doc
	testing.expect(t, edit.doc_new(&d, "d", "T", context.allocator), "doc")
	defer edit.doc_destroy(&d)

	bad_values := [?]string{"", "{", "1 2", "[1,]", "\"a", "nul"}
	for bv in bad_values {
		d.doc.extra = []edit.Extra_Entry{{"x", edit.Opaque{bytes = transmute([]byte)bv}}}
		rejected: Serialize_Result
		serialize_doc_jsonl(&d.doc, &rejected, context.allocator)
		testing.expect(t, !rejected.ok, "invalid opaque block is rejected")
		testing.expect_value(t, rejected.err.status, Status.Invalid_Input)
		testing.expect_value(t, len(rejected.text), 0)
		serialize_result_destroy(&rejected)
	}
	d.doc.extra = nil

	// invalid UTF-8 inside an overwritten duplicate key must still be rejected
	dup_bad := "{\"a\":\"\xff\",\"a\":\"ok\"}"
	d.doc.extra = []edit.Extra_Entry{{"x", edit.Opaque{bytes = transmute([]byte)dup_bad}}}
	dup_out: Serialize_Result
	serialize_doc_jsonl(&d.doc, &dup_out, context.allocator)
	testing.expect(t, !dup_out.ok, "non-UTF-8 opaque bytes are rejected")
	testing.expect_value(t, dup_out.err.status, Status.Invalid_Input)
	testing.expect_value(t, len(dup_out.text), 0)
	serialize_result_destroy(&dup_out)
	d.doc.extra = nil

	// invalid UTF-8 in a typed string
	raw := []byte{'a', 0xFF}
	saved := d.doc.title
	d.doc.title = string(raw)
	out: Serialize_Result
	serialize_doc_jsonl(&d.doc, &out, context.allocator)
	testing.expect(t, !out.ok, "bad UTF-8 string is rejected")
	testing.expect_value(t, out.err.status, Status.Invalid_Input)
	serialize_result_destroy(&out)
	d.doc.title = saved

	// a connector without endpoints
	conns := []edit.Connector{{id = "c", z = "a"}}
	d.doc.connectors = conns
	serialize_doc_jsonl(&d.doc, &out, context.allocator)
	testing.expect(t, !out.ok, "nil endpoint is rejected")
	testing.expect_value(t, out.err.status, Status.Invalid_Input)
	serialize_result_destroy(&out)
	d.doc.connectors = nil

	// valid opaque values with unusual spacing normalize to compact canonical text
	d.doc.extra = []edit.Extra_Entry{{"x", edit.Opaque{bytes = transmute([]byte)string(" { \"b\" : [ 1 , 2.50 ] , \"a\" : null } ")}}}
	serialize_doc_jsonl(&d.doc, &out, context.allocator)
	testing.expect(t, out.ok, "valid opaque value")
	testing.expect(t, contains(out.text, `"x":{"a":null,"b":[1,2.5]}`), "compact and sorted")
	serialize_result_destroy(&out)
	d.doc.extra = nil
}

@(test)
nonfinite_typed_floats_save_as_null :: proc(t: ^testing.T) {
	d: edit.Owned_Doc
	testing.expect(t, edit.doc_new(&d, "d", "T", context.allocator), "doc")
	defer edit.doc_destroy(&d)
	inf_bits := u64(0x7FF0000000000000)
	inf := transmute(f64)inf_bits
	els := []edit.Element{{id = "a", shape = "r", x = inf, y = 1, w = 2, h = 3, z = "a"}}
	d.doc.elements = els
	out: Serialize_Result
	serialize_doc_jsonl(&d.doc, &out, context.allocator)
	d.doc.elements = nil
	defer serialize_result_destroy(&out)
	testing.expect(t, out.ok, "serializes")
	testing.expect(t, contains(out.text, `{"k":"el","id":"a","shape":"r","x":null,"y":1,"w":2,"h":3,"z":"a"}`), "null for a non-finite coordinate")
}

@(test)
float_spelling_matches_ryu :: proc(t: ^testing.T) {
	tmp: [64]byte
	cases := [?]struct {
		bits: u64,
		text: string,
	}{
		{bits = 0, text = "0.0"},
		{bits = 1 << 63, text = "-0.0"},
		{bits = 0x3FF0000000000000, text = "1.0"},
		{bits = 0x4059000000000000, text = "100.0"},
		{bits = 0x3FB999999999999A, text = "0.1"},
		{bits = 0x4029000000000000, text = "12.5"},
		{bits = 0x3EB0C6F7A0B5ED8D, text = "1e-6"},
		{bits = 0x3EE4F8B588E368F1, text = "0.00001"},
		{bits = 0x4341C37937E08000, text = "1e+16"},
		{bits = 0x4330000000000000, text = "4503599627370496.0"},
		{bits = 0x7FEFFFFFFFFFFFFF, text = "1.7976931348623157e+308"},
		{bits = 1, text = "5e-324"},
		{bits = 0x43F0000000000000, text = "1.8446744073709552e+19"},
	}
	for c in cases {
		got := format_f64_into(tmp[:], transmute(f64)c.bits)
		testing.expect_value(t, got, c.text)
	}
}

@(test)
number_parser_matches_serde_json :: proc(t: ^testing.T) {
	arena: edit.Region
	edit.region_init(&arena, context.allocator)
	defer edit.region_free(&arena)
	a := edit.region_allocator(&arena)
	check :: proc(t: ^testing.T, a: mem.Allocator, text: string, kind: Kind, bits: u64, loc := #caller_location) {
		p := parser_make(text, a)
		v, ok := parse_document(&p)
		testing.expectf(t, ok, "%v must parse", text, loc = loc)
		if !ok {return}
		testing.expect_value(t, v.kind, kind, loc)
		testing.expect_value(t, v.bits, bits, loc)
	}
	check(t, a, "0", .UInt, 0)
	check(t, a, "18446744073709551615", .UInt, max(u64))
	check(t, a, "-9223372036854775808", .NegInt, ibits(min(i64)))
	check(t, a, "-1", .NegInt, ibits(-1))
	check(t, a, "-0", .Float, 1 << 63)
	check(t, a, "-0.0", .Float, 1 << 63)
	check(t, a, "1.5", .Float, fbits(1.5))
	check(t, a, "1e2", .Float, fbits(100))
	check(t, a, "1E+2", .Float, fbits(100))
	check(t, a, "25e-1", .Float, fbits(2.5))
	check(t, a, "0.5e1", .Float, fbits(5))
	check(t, a, "-9223372036854775809", .Float, fbits(-9223372036854775808.0))
	check(t, a, "1e-999", .Float, 0)
	check(t, a, "-1e-999", .Float, 1 << 63)
	check(t, a, "0e99999999999999999999", .Float, 0)
	for bad in ([]string{"1e999", "1e", "1.", "-", "01", "1e+", ".5", "+1", "--1", "1e99999999999999999999", "0x10", "NaN", "Infinity"}) {
		p := parser_make(bad, a)
		_, ok := parse_document(&p)
		testing.expectf(t, !ok, "%v must be rejected", bad)
	}
	// 1e999 is out of range, not infinity
	p := parser_make("1e999", a)
	_, ok := parse_document(&p)
	testing.expect(t, !ok && p.code == .Number_Out_Of_Range, "number out of range")
}

@(test)
checked_buffer_growth :: proc(t: ^testing.T) {
	b: Buf
	b.n = max(int) - 1
	testing.expect(t, !buf_reserve(&b, 2), "size overflow is refused")
	testing.expect_value(t, b.fail, Fail.Capacity)
	testing.expect(t, !buf_reserve(&b, 1), "failure is sticky")

	c := Buf {
		a = context.allocator,
	}
	testing.expect(t, !buf_reserve(&c, -1), "negative size refused")
	testing.expect_value(t, c.fail, Fail.Capacity)

	d := buf_make(context.allocator)
	for i in 0 ..< 1000 {buf_put(&d, byte('a' + i % 26))}
	testing.expect_value(t, d.n, 1000)
	testing.expect_value(t, d.fail, Fail.None)
	buf_free(&d)
}

@(test)
members_sort_is_stable_and_last_wins :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	ms := []Member{{"b", v_u64(1)}, {"a", v_u64(2)}, {"b", v_u64(3)}, {"c", v_u64(4)}, {"a", v_u64(5)}, {"b", v_u64(6)}}
	res, ok := members_canonical(context.temp_allocator, ms)
	testing.expect(t, ok, "sorted")
	testing.expect_value(t, len(res), 3)
	testing.expect_value(t, res[0].key, "a")
	testing.expect_value(t, res[0].val.bits, u64(5))
	testing.expect_value(t, res[1].key, "b")
	testing.expect_value(t, res[1].val.bits, u64(6))
	testing.expect_value(t, res[2].key, "c")
	testing.expect_value(t, res[2].val.bits, u64(4))
}

// ---------------------------------------------------------------------------------------
// Editing flow: parse, edit through the public diagram_edit API, save and reload every revision.
// ---------------------------------------------------------------------------------------

EDIT_TEXT :: `{"k":"doc","v":1,"id":"d","title":"T","libraries":[],"future":{"a":1}}` + "\n" + `{"k":"el","id":"a","shape":"rect","x":10,"y":20,"w":10,"h":10,"z":"a","ext":{"n":[1,2.5]},"style":{"fill":"red","vendor":{"v":[true]}}}` + "\n" + `{"k":"conn","id":"c","from":{"el":"a","port":"r","extra":{"u":18446744073709551615}},"to":{"pt":[100,0],"keep":null},"z":"b"}` + "\n" + `{"k":"future","data":{"x":1}}` + "\n"

save :: proc(t: ^testing.T, d: ^edit.Doc, out: ^Serialize_Result) -> bool {
	serialize_doc_jsonl(d, out, context.allocator)
	testing.expect(t, out.ok, "save")
	return out.ok
}

// Reload `text` and require it to serialize back to the same bytes.
expect_reload_stable :: proc(t: ^testing.T, text: string, loc := #caller_location) {
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	defer parse_result_destroy(&pr)
	testing.expect(t, pr.ok, "reload", loc = loc)
	if !pr.ok {return}
	out: Serialize_Result
	serialize_doc_jsonl(&pr.doc.doc, &out, context.allocator)
	defer serialize_result_destroy(&out)
	testing.expect_value(t, out.text, text, loc)
}

@(test)
edit_undo_redo_save_reload :: proc(t: ^testing.T) {
	// the input buffer is overwritten right after parsing: nothing may borrow from it
	buf := make([]byte, len(EDIT_TEXT))
	defer delete(buf)
	copy(buf, transmute([]byte)string(EDIT_TEXT))
	pr: Parse_Result
	parse_doc_jsonl(string(buf), &pr, context.allocator)
	testing.expect(t, pr.ok, "parse")
	if !pr.ok {return}
	for i in 0 ..< len(buf) {buf[i] = 'X'}

	s: edit.Session
	testing.expect_value(t, edit.session_init(&s, &pr.doc.doc, nil, context.allocator), edit.Status.Ok)
	defer edit.session_destroy(&s)
	parse_result_destroy(&pr) // the session owns an independent copy

	r0: Serialize_Result
	if !save(t, edit.snapshot(&s).doc, &r0) {return}
	defer serialize_result_destroy(&r0)
	testing.expect(t, contains(r0.text, `"x":10,"y":20`), "original coordinates")
	testing.expect(t, contains(r0.text, `{"k":"future","data":{"x":1}}`), "unknown record kept")
	testing.expect(t, contains(r0.text, `"from":{"el":"a","extra":{"u":18446744073709551615},"port":"r"}`), "attached endpoint extra kept")
	testing.expect(t, contains(r0.text, `"to":{"keep":null,"pt":[100,0]}`), "free endpoint extra kept")
	testing.expect(t, contains(r0.text, `"style":{"fill":"red","vendor":{"v":[true]}}`), "visual extra kept")
	expect_reload_stable(t, r0.text)

	ops := []edit.Reducer_Op{edit.Move_Elements{ids = []string{"a"}, dx = 2.5, dy = -0.25}}
	res: edit.Batch_Result
	edit.apply_batch(&s, ops, &res, context.allocator)
	testing.expect(t, res.ok, "move an existing element")
	edit.batch_result_destroy(&res)

	r1: Serialize_Result
	if !save(t, edit.snapshot(&s).doc, &r1) {return}
	defer serialize_result_destroy(&r1)
	testing.expect(t, contains(r1.text, `"x":12.5,"y":19.75`), "moved coordinates")
	testing.expect(t, contains(r1.text, `{"k":"future","data":{"x":1}}`), "unknown record survives the edit")
	testing.expect(t, r1.text != r0.text, "edit changes the bytes")
	expect_reload_stable(t, r1.text)

	reloaded: Parse_Result
	parse_doc_jsonl(r1.text, &reloaded, context.allocator)
	testing.expect(t, reloaded.ok && edit.doc_equal(&reloaded.doc.doc, edit.snapshot(&s).doc), "reload equals the edited document")
	parse_result_destroy(&reloaded)

	testing.expect(t, edit.undo(&s).changed, "undo")
	r2: Serialize_Result
	if !save(t, edit.snapshot(&s).doc, &r2) {return}
	defer serialize_result_destroy(&r2)
	testing.expect_value(t, r2.text, r0.text)

	testing.expect(t, edit.redo(&s).changed, "redo")
	r3: Serialize_Result
	if !save(t, edit.snapshot(&s).doc, &r3) {return}
	defer serialize_result_destroy(&r3)
	testing.expect_value(t, r3.text, r1.text)
}

@(test)
duplicate_ids_clone_but_session_rejects :: proc(t: ^testing.T) {
	text :=
		DOC + "\n" +
		`{"k":"el","id":"a","shape":"r","x":1,"y":2,"w":3,"h":4,"z":"a"}` + "\n" +
		`{"k":"conn","id":"a","from":{"pt":[0,0]},"to":{"pt":[1,1]},"z":"a"}` + "\n"
	pr: Parse_Result
	parse_doc_jsonl(text, &pr, context.allocator)
	defer parse_result_destroy(&pr)
	testing.expect(t, pr.ok, "repeated IDs are an editor concern, not a codec error")
	if !pr.ok {return}
	out: Serialize_Result
	serialize_doc_jsonl(&pr.doc.doc, &out, context.allocator)
	testing.expect(t, out.ok, "serializes")
	serialize_result_destroy(&out)
	s: edit.Session
	testing.expect_value(t, edit.session_init(&s, &pr.doc.doc, nil, context.allocator), edit.Status.Invalid_Input)
	edit.session_destroy(&s)
}

// ---------------------------------------------------------------------------------------
// Allocation fault injection (same scheme as diagram_edit/fault_test.odin)
// ---------------------------------------------------------------------------------------

Fault :: struct {
	backing: mem.Allocator,
	count:   int,
	fail_at: int, // > 0: the fail_at-th and every later allocation fails
	hit:     bool,
}

fault_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.fail_at > 0 && f.count >= f.fail_at {
			f.hit = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fault_allocator :: proc(f: ^Fault) -> mem.Allocator {
	return mem.Allocator{procedure = fault_proc, data = f}
}

@(test)
parse_allocation_fault_sweep :: proc(t: ^testing.T) {
	baseline := Fault{backing = context.allocator}
	uninterrupted: Parse_Result
	parse_doc_jsonl(EDIT_TEXT, &uninterrupted, fault_allocator(&baseline))
	testing.expect(t, uninterrupted.ok && baseline.count > 0)
	parse_result_destroy(&uninterrupted)
	failures := 0
	clean := false
	for n in 1 ..< 20000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		pr: Parse_Result
		parse_doc_jsonl(EDIT_TEXT, &pr, fault_allocator(&fault))
		if pr.ok {
			testing.expect(t, !fault.hit, "a clean parse implies no injected fault")
			testing.expect(t, len(pr.doc.doc.elements) == 1 && len(pr.doc.doc.connectors) == 1, "complete document")
			clean = !fault.hit
		} else {
			failures += 1
			testing.expect(t, fault.hit, "only an injected fault fails a valid parse")
			testing.expect_value(t, pr.err.status, Status.Out_Of_Memory)
			testing.expect(t, pr.doc.region.head == nil, "no partial document")
		}
		parse_result_destroy(&pr)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if clean {break}
	}
	testing.expect(t, clean, "the sweep reached a fault-free run")
	testing.expect_value(t, failures, baseline.count)
}

@(test)
parse_error_paths_fault_sweep :: proc(t: ^testing.T) {
	// diagnostics own memory too: failing their allocation keeps the status and line
	text := DOC + "\n" + `{"k":"el","id":"a","shape":5}` + "\n"
	clean := false
	for n in 1 ..< 2000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		pr: Parse_Result
		parse_doc_jsonl(text, &pr, fault_allocator(&fault))
		testing.expect(t, !pr.ok, "always an error")
		if fault.hit {
			testing.expect(t, pr.err.status == .Out_Of_Memory || pr.err.status == .Schema, "status")
			if pr.err.status == .Schema {testing.expect_value(t, pr.err.line, 2)}
		} else {
			testing.expect_value(t, pr.err.status, Status.Schema)
			testing.expect_value(t, pr.err.message, "invalid type: integer `5`, expected a string")
			clean = true
		}
		testing.expect(t, len(pr.err.message) > 0, "a message is always present")
		parse_result_destroy(&pr)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if clean {break}
	}
	testing.expect(t, clean, "the sweep reached a fault-free run")
}

@(test)
serialize_allocation_fault_sweep :: proc(t: ^testing.T) {
	pr: Parse_Result
	parse_doc_jsonl(EDIT_TEXT, &pr, context.allocator)
	defer parse_result_destroy(&pr)
	testing.expect(t, pr.ok, "source")
	if !pr.ok {return}
	snapshot: edit.Owned_Doc
	testing.expect(t, edit.doc_clone(&snapshot, &pr.doc.doc, context.allocator), "copy of the source")
	defer edit.doc_destroy(&snapshot)

	reference: Serialize_Result
	baseline := Fault{backing = context.allocator}
	serialize_doc_jsonl(&pr.doc.doc, &reference, fault_allocator(&baseline))
	defer serialize_result_destroy(&reference)
	testing.expect(t, reference.ok, "reference save")

	failures := 0
	clean := false
	for n in 1 ..< 20000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		out: Serialize_Result
		serialize_doc_jsonl(&pr.doc.doc, &out, fault_allocator(&fault))
		if out.ok {
			testing.expect(t, !fault.hit, "a clean save implies no injected fault")
			testing.expect_value(t, out.text, reference.text)
			clean = !fault.hit
		} else {
			failures += 1
			testing.expect_value(t, out.err.status, Status.Out_Of_Memory)
			testing.expect_value(t, len(out.text), 0)
			testing.expect_value(t, len(out.buf), 0)
		}
		testing.expect(t, edit.doc_equal(&pr.doc.doc, &snapshot.doc), "the source document is unchanged")
		serialize_result_destroy(&out)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if clean {break}
	}
	testing.expect(t, clean, "the sweep reached a fault-free run")
	testing.expect_value(t, failures, baseline.count)
}

@(test)
save_failure_paths_fault_sweep :: proc(t: ^testing.T) {
	d: edit.Owned_Doc
	testing.expect(t, edit.doc_new(&d, "d", "T", context.allocator), "doc")
	defer edit.doc_destroy(&d)
	bad := "{"
	d.doc.extra = []edit.Extra_Entry{{"x", edit.Opaque{bytes = transmute([]byte)bad}}}
	defer {d.doc.extra = nil}
	clean := false
	for n in 1 ..< 2000 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := Fault {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		out: Serialize_Result
		serialize_doc_jsonl(&d.doc, &out, fault_allocator(&fault))
		testing.expect(t, !out.ok, "always an error")
		testing.expect(t, out.err.status == .Invalid_Input || out.err.status == .Out_Of_Memory, "status")
		testing.expect(t, len(out.err.message) > 0, "a message is always present")
		if !fault.hit {
			testing.expect_value(t, out.err.status, Status.Invalid_Input)
			clean = true
		}
		serialize_result_destroy(&out)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if clean {break}
	}
	testing.expect(t, clean, "the sweep reached a fault-free run")
}
