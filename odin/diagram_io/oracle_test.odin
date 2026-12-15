// oracle_test.odin: differential cases against the Rust baseline.
//
// ORACLE_CASES (oracle_cases_test.odin) is a table of inputs with the Rust results. The checked-in
// table was derived by hand from the Rust sources. To compare with the real oracle, regenerate it
// from the unchanged baseline (see implementation.md) over the same corpus, replace the file and
// run this test again: any failure is then a genuine disagreement.
#+test
package emaki_diagram_io

import "core:testing"

Oracle_Case :: struct {
	name:      string,
	input:     string,
	ok:        bool,
	output:    string, // canonical bytes of the first save (ok cases)
	reload_ok: bool, // a second pass over `output` reproduces it
	line:      int, // error cases
	has_field: bool,
	field:     string,
	message:   string,
}

@(test)
oracle_cases_match_rust :: proc(t: ^testing.T) {
	for c in ORACLE_CASES {
		pr: Parse_Result
		parse_doc_jsonl(c.input, &pr, context.allocator)
		if c.ok {
			testing.expectf(t, pr.ok, "%v: must parse, got line %v: %v", c.name, pr.err.line, pr.err.message)
			if pr.ok {
				out: Serialize_Result
				serialize_doc_jsonl(&pr.doc.doc, &out, context.allocator)
				testing.expectf(t, out.ok, "%v: must serialize", c.name)
				testing.expectf(t, out.text == c.output, "%v: bytes differ\n got: %v\nwant: %v", c.name, out.text, c.output)
				if out.ok && c.reload_ok {
					second: Serialize_Result
					again: Parse_Result
					parse_doc_jsonl(out.text, &again, context.allocator)
					testing.expectf(t, again.ok, "%v: reload", c.name)
					if again.ok {
						serialize_doc_jsonl(&again.doc.doc, &second, context.allocator)
						testing.expectf(t, second.text == out.text, "%v: second pass differs", c.name)
					}
					serialize_result_destroy(&second)
					parse_result_destroy(&again)
				}
				serialize_result_destroy(&out)
			}
		} else {
			testing.expectf(t, !pr.ok, "%v: must be rejected", c.name)
			if !pr.ok {
				testing.expectf(t, pr.err.line == c.line, "%v: line %v, want %v", c.name, pr.err.line, c.line)
				testing.expectf(t, pr.err.has_field == c.has_field, "%v: field presence", c.name)
				testing.expectf(t, pr.err.field == c.field, "%v: field %v, want %v", c.name, pr.err.field, c.field)
				testing.expectf(t, pr.err.message == c.message, "%v: message %v, want %v", c.name, pr.err.message, c.message)
			}
		}
		parse_result_destroy(&pr)
	}
}
