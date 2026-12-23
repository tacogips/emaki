#+test
package typeset

// Staged by check.py into a copy of the package together with grammar_path_test.odin, which
// defines GRAMMAR_TRACE_LIST (one ITF path per line), GRAMMAR_STATES and GRAMMAR_FULL. Replays
// the recorded inputs of grammar.qnt through the production doc_step and group_step and compares
// every state. The expected values are never copied into the implementation state. Not part of
// the plain package tests.

import "core:encoding/json"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

Grammar_Replay :: struct {
	scan:   Scan,
	cursor: int,
	group:  Group,
	tok:    int,
	dead:   bool,
}

grammar_int :: proc(v: json.Value) -> (int, bool) {
	#partial switch x in v {
	case json.Integer:
		return int(x), true
	case json.Float:
		return int(x), f64(int(x)) == x
	case json.Object:
		text, ok := x["#bigint"].(json.String)
		if !ok {
			return 0, false
		}
		return strconv.parse_int(text, 10)
	}
	return 0, false
}

// The closed scan inputs of grammar.qnt and the exact bytes each one stands for. Quint strings
// have no escape sequences, so the model names those inputs with sym_ symbols.
Grammar_Input :: struct {
	name:  string,
	bytes: string,
}

@(rodata)
GRAMMAR_INPUTS := [?]Grammar_Input {
	{"a", "a"},
	{" ", " "},
	{"sym_lf", "\x0a"},
	{"sym_crlf", "\x0d\x0a"},
	{"sym_cr", "\x0d"},
	{"/*", "/*"},
	{"*/", "*/"},
	{"//", "//"},
	{"http://", "http://"},
	{"https://", "https://"},
	{"sym_double_quote", "\x22"},
	{"'", "'"},
	{"--", "--"},
	{"---", "---"},
	{"-", "-"},
	{"#", "#"},
	{"sym_escaped_quote", "\x5c\x22"},
	{"sym_escaped_slash", "\x5c\x2f"},
	{"*", "*"},
	{"_", "_"},
	{"$x$", "$x$"},
}

// Applies the inputs of one state. Returns false for an undecodable or unknown operation or input.
grammar_apply :: proc(
	r: ^Grammar_Replay,
	state: json.Object,
	index: int,
	seen: ^[13]int,
	inputs: ^[len(GRAMMAR_INPUTS)]int,
) -> bool {
	op := state["gop"].(json.String) or_return
	lex := state["glex"].(json.String) or_return
	ind := state["gind"].(json.Boolean) or_return
	class := grammar_int(state["gcls"]) or_return
	num := grammar_int(state["gnum"]) or_return
	switch op {
	case "init", "reset":
		if (op == "init") != (index == 0) {
			return false
		}
		r^ = {}
	case "base":
		r.scan.base = num
		r.tok = 0
	case "scan":
		if r.dead {
			return false
		}
		input := -1
		for candidate, k in GRAMMAR_INPUTS {
			if candidate.name == lex {
				input = k
				break
			}
		}
		if input < 0 {
			return false
		}
		inputs[input] += 1
		bytes := GRAMMAR_INPUTS[input].bytes
		for j := 0; j < len(bytes); {
			next, lx, n := doc_step(r.scan, bytes, j)
			r.tok = int(lx)
			seen[int(lx)] += 1
			if lx == .Reject {
				r.dead = true
				break
			}
			if n <= 0 {
				return false
			}
			r.scan = next
			r.cursor += n
			j += n
		}
	case "line":
		if class < 0 || class > int(Line_Class.Bare) || num < 0 || r.dead {
			return false
		}
		next, ordinal, ok := group_step(r.group, Line_Class(class), bool(ind), u64(num))
		if ok {
			r.group = next
			r.tok = int(ordinal)
		} else {
			r.dead = true
			r.tok = 0
		}
	case:
		return false
	}
	return true
}

// Compares one recorded state with the implementation and reports the first differing field.
grammar_compare :: proc(t: ^testing.T, r: ^Grammar_Replay, g: json.Object, path: string, index: int) -> bool {
	Field :: struct {
		name:   string,
		actual: int,
	}
	fields := [?]Field {
		{"ctx", int(r.scan.ctx)},
		{"cursor", r.cursor},
		{"depth", r.scan.depth},
		{"base", r.scan.base},
		{"kind", int(r.group.kind)},
		{"ord", int(r.group.last)},
		{"tok", r.tok},
	}
	for f in fields {
		expected, ok := grammar_int(g[f.name])
		if !ok || expected != f.actual {
			testing.expectf(t, false, "grammar mismatch %s step %d field %s: expected %d actual %d", path, index, f.name, expected, f.actual)
			return false
		}
	}
	blank, bok := g["blank"].(json.Boolean)
	dead, dok := g["dead"].(json.Boolean)
	if !bok || !dok || bool(blank) != r.group.blank || bool(dead) != r.dead {
		testing.expectf(t, false, "grammar mismatch %s step %d field blank or dead", path, index)
		return false
	}
	return true
}

@(test)
typeset_grammar_replay :: proc(t: ^testing.T) {
	list, lerr := os.read_entire_file_from_path(GRAMMAR_TRACE_LIST, context.allocator)
	if !testing.expect(t, lerr == nil, "the trace list is readable") {
		return
	}
	defer delete(list)
	names := string(list)
	states_seen := 0
	seen: [13]int
	inputs: [len(GRAMMAR_INPUTS)]int
	for path in strings.split_lines_iterator(&names) {
		if len(path) == 0 {
			continue
		}
		data, err := os.read_entire_file_from_path(path, context.allocator)
		if !testing.expectf(t, err == nil, "%s is readable", path) {
			continue
		}
		defer delete(data)
		root, jerr := json.parse(data, json.Specification.JSON, true, context.temp_allocator)
		top, tok := root.(json.Object)
		if !testing.expectf(t, jerr == .None && tok, "%s is JSON", path) {
			continue
		}
		states, sok := top["states"].(json.Array)
		if !testing.expectf(t, sok && len(states) > 0, "%s has states", path) {
			continue
		}
		r: Grammar_Replay
		for value, index in states {
			state, ok := value.(json.Object)
			g: json.Object
			gok: bool
			if ok {
				g, gok = state["g"].(json.Object)
			}
			if !gok || !grammar_apply(&r, state, index, &seen, &inputs) {
				testing.expectf(t, false, "grammar mismatch %s step %d cannot be applied", path, index)
				break
			}
			if !grammar_compare(t, &r, g, path, index) {
				break
			}
			states_seen += 1
		}
		free_all(context.temp_allocator)
	}
	if GRAMMAR_FULL {
		testing.expect_value(t, states_seen, GRAMMAR_STATES)
		for count, lexeme in seen {
			testing.expectf(t, count > 0, "lexeme %v was never replayed", Lexeme(lexeme))
		}
		for count, k in inputs {
			testing.expectf(t, count > 0, "input %s was never replayed", GRAMMAR_INPUTS[k].name)
		}
	}
}
