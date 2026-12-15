#+test
package emaki_highlight

// Independent differential, boundary, allocation and integration tests.
//
// These tests do not reuse the helpers or expectations of highlight_test.odin.
// Every expectation here is derived from an uncached from-row-zero fold
// (x_ref_make) or from a structural property, never from hand-computed token
// offsets, so a wrong implementation cannot be masked by a matching wrong
// constant.

import "core:mem"
import "core:strings"
import "core:testing"
import document "../document"

// ---------------------------------------------------------------------------
// Helpers (file private, x_ prefixed)

@(private = "file")
x_begin_track :: proc(tr: ^mem.Tracking_Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(tr, context.allocator)
	return mem.tracking_allocator(tr)
}

@(private = "file")
x_end_track :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator, loc := #caller_location) {
	testing.expectf(t, len(tr.allocation_map) == 0, "%d leaked allocations", len(tr.allocation_map), loc = loc)
	testing.expectf(t, len(tr.bad_free_array) == 0, "%d bad frees", len(tr.bad_free_array), loc = loc)
	mem.tracking_allocator_destroy(tr)
}

// Fails exactly the fail_at-th (1-based) allocating call; later calls succeed.
@(private = "file")
X_Fail :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int,
	failed:  bool,
}

@(private = "file")
x_fail_proc :: proc(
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
	f := (^X_Fail)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
X_Ref :: struct {
	rows:   [dynamic][dynamic]Line_Token,
	states: [dynamic]Tokenizer_State, // states[i] enters row i; states[N] is final
}

@(private = "file")
x_ref_make :: proc(t: ^testing.T, doc: ^document.Document, lang: Language_Id) -> X_Ref {
	r: X_Ref
	append(&r.states, start_state(lang))
	for i in 0 ..< document.document_line_count(doc) {
		toks, next, err := tokenize_line(lang, document.document_line_text(doc, i), r.states[i])
		testing.expect_value(t, err, Error.None)
		append(&r.rows, toks)
		append(&r.states, next)
	}
	return r
}

@(private = "file")
x_ref_destroy :: proc(r: ^X_Ref) {
	for &row in r.rows {
		tokens_destroy(&row)
	}
	for &s in r.states {
		state_destroy(&s)
	}
	delete(r.rows)
	delete(r.states)
	r^ = {}
}

// Checks the batch shape (sentinel, monotone offsets) and equality with the
// reference rows, including absolute byte mapping.
@(private = "file")
x_batch_matches :: proc(
	t: ^testing.T,
	b: ^Batch,
	r: ^X_Ref,
	doc: ^document.Document,
	loc := #caller_location,
) -> bool {
	ok := true
	if len(b.offsets) == 0 || b.offsets[0] != 0 || b.offsets[len(b.offsets) - 1] != uint(len(b.tokens)) {
		testing.expect(t, false, "bad batch sentinel", loc = loc)
		return false
	}
	rows := uint(len(b.offsets)) - 1
	for i in 0 ..< rows {
		if b.offsets[i] > b.offsets[i + 1] {
			testing.expect(t, false, "offsets not monotone", loc = loc)
			return false
		}
		got := batch_line(b, i)
		want := r.rows[b.first + i][:]
		if len(got) != len(want) {
			ok = false
			continue
		}
		for k in 0 ..< len(got) {
			if got[k] != want[k] {
				ok = false
			}
			from, to := token_absolute(doc, b.first + i, got[k])
			ls := document.document_line_range(doc, b.first + i)
			if from != ls.from + got[k].from || to != ls.from + got[k].to {
				ok = false
			}
		}
	}
	testing.expectf(t, ok, "batch rows [%d,+%d) differ from full tokenization", b.first, rows, loc = loc)
	return ok
}

// Live table and cursor must equal the independent fold; stale is candidates only.
@(private = "file")
x_tables_sound :: proc(
	t: ^testing.T,
	h: ^Highlighter,
	doc: ^document.Document,
	r: ^X_Ref,
	loc := #caller_location,
) {
	n := document.document_line_count(doc)
	k := h.options.checkpoint_every
	count := highlighter_checkpoint_count(h)
	testing.expect(t, count > 0, "zero slot missing", loc = loc)
	prev: uint
	for i in 0 ..< count {
		line, state, _ := highlighter_checkpoint_at(h, i)
		testing.expectf(t, i == 0 || line > prev, "live table not strictly sorted at %d", i, loc = loc)
		prev = line
		testing.expectf(t, line % k == 0, "unaligned live checkpoint %d", line, loc = loc)
		testing.expectf(t, line <= n, "live checkpoint %d beyond N=%d", line, n, loc = loc)
		if line <= n {
			testing.expectf(t, state_equal(state, r.states[line]), "live checkpoint %d inexact", line, loc = loc)
		}
	}
	line0, _, _ := highlighter_checkpoint_at(h, 0)
	testing.expect_value(t, line0, uint(0), loc = loc)
	sc := highlighter_stale_count(h)
	prev = 0
	for i in 0 ..< sc {
		line, _, _ := highlighter_stale_at(h, i)
		testing.expectf(t, i == 0 || line > prev, "stale table not strictly sorted", loc = loc)
		prev = line
	}
	// A bookmark, when present, is exact for the current document and no
	// further than the exact cursor (edits drop it).
	if ml, ms, mok := highlighter_bookmark(h); mok {
		testing.expectf(t, ml <= n, "bookmark %d beyond N=%d", ml, n, loc = loc)
		if ml <= n {
			testing.expectf(t, state_equal(ms, r.states[ml]), "bookmark %d inexact", ml, loc = loc)
		}
		cl0, _ := highlighter_cursor(h)
		testing.expectf(t, ml <= cl0, "bookmark %d ahead of cursor %d", ml, cl0, loc = loc)
	}
	cl, cs := highlighter_cursor(h)
	testing.expectf(t, cl <= n, "cursor %d beyond N=%d", cl, n, loc = loc)
	if cl <= n {
		testing.expectf(t, state_equal(cs, r.states[cl]), "cursor %d inexact", cl, loc = loc)
	}
}

// Request [from,to) and catch up between approximate answers.
@(private = "file")
x_converge :: proc(
	t: ^testing.T,
	h: ^Highlighter,
	doc: ^document.Document,
	from, to: uint,
	allocator := context.allocator,
	fault: ^X_Fail = nil,
	loc := #caller_location,
) -> (
	b: Batch,
	ok: bool,
) {
	limit := int(document.document_line_count(doc)) + 40
	for _ in 0 ..< limit {
		armed := fault != nil && !fault.failed
		nb, err := tokens_for_lines(h, doc, from, to, allocator)
		if err == .Out_Of_Memory && armed && fault.failed {
			testing.expect(t, nb.tokens == nil && nb.offsets == nil)
			continue
		}
		if err != .None {
			testing.expect_value(t, err, Error.None, loc = loc)
			return {}, false
		}
		if !nb.approximate {
			return nb, true
		}
		batch_destroy(&nb)
		armed = fault != nil && !fault.failed
		_, cerr := catch_up(h, doc)
		if cerr == .Out_Of_Memory && armed && fault.failed {
			continue
		}
		if cerr != .None {
			testing.expect_value(t, cerr, Error.None, loc = loc)
			return {}, false
		}
	}
	testing.expect(t, false, "request did not converge", loc = loc)
	return {}, false
}

@(private = "file")
x_row_start :: proc(doc: ^document.Document, row: uint) -> uint {
	if row >= document.document_line_count(doc) {
		return document.document_len(doc)
	}
	return document.document_line_range(doc, row).from
}

@(private = "file")
x_apply :: proc(
	t: ^testing.T,
	h: ^Highlighter,
	doc: ^document.Document,
	from, to: uint,
	insert: string,
	loc := #caller_location,
) -> bool {
	edit := document.edit_make(from, to, insert)
	info := edit_prepare(doc, edit)
	applied, err := document.document_apply_edit(doc, edit)
	testing.expect_value(t, err, document.Error.None, loc = loc)
	testing.expect(t, applied, "edit rejected", loc = loc)
	if !applied {
		return false
	}
	testing.expect_value(t, invalidate_after_edit(h, doc, info), Error.None, loc = loc)
	return true
}

@(private = "file")
X_POOL := [?]string {
	"let a = 1;", "/* c", "*/", "/*", "\"s\"", "{", "}", "[", "]", "\"k\": 1,", "```", "# h", "> q",
	"x(y)", "é😀", "", "a \\", "'q'", "`t${x}`", "// z", "#[m]", "true", "-1.5e3", "\"u", "é x",
	"fn f() -> Vec<u8> {", "\"\\u00e9\\\"\": [null, -0, 01, 1.]", "  \t", "\x00 nul",
}

@(private = "file")
x_make_text :: proc(rows: int, seed: int, eol: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< rows {
		if i > 0 {
			strings.write_string(&sb, eol)
		}
		strings.write_string(&sb, X_POOL[(i * 7 + seed * 5 + 3) % len(X_POOL)])
	}
	return strings.to_string(sb)
}

@(private = "file")
x_repeat :: proc(unit: string, count: uint) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< count {
		strings.write_string(&sb, unit)
	}
	return strings.to_string(sb)
}

// ---------------------------------------------------------------------------
// Property: lexer output shape in every mode (independent of exact offsets)

@(private = "file")
x_tag_allowed :: proc(lang: Language_Id, tag: string) -> bool {
	switch lang {
	case .PlainText:
		return false
	case .Json:
		return tag == "json-punct" || tag == "json-key" || tag == "json-string" || tag == "json-bool" ||
			tag == "json-null" || tag == "json-number" || tag == "json-invalid"
	case .Rust:
		return tag == "comment" || tag == "string" || tag == "number" || tag == "keyword" || tag == "type" ||
			tag == "function" || tag == "variable" || tag == "meta" || tag == "punctuation" || tag == "operator"
	case .TypeScript:
		return tag == "comment" || tag == "string" || tag == "number" || tag == "keyword" || tag == "type" ||
			tag == "function" || tag == "variable" || tag == "punctuation"
	case .Markdown:
		return tag == "meta" || tag == "string" || tag == "heading" || tag == "comment"
	}
	return false
}

@(private = "file")
x_state_canonical :: proc(lang: Language_Id, s: Tokenizer_State) -> bool {
	switch s.kind {
	case .Plain:
		return lang == .PlainText && len(s.stack) == 0 && !s.expect_key && s.depth == 0 && !s.in_fence
	case .Json:
		return lang == .Json && s.depth == 0 && !s.in_fence
	case .BlockComment:
		return (lang == .Rust || lang == .TypeScript) && len(s.stack) == 0 && !s.expect_key && !s.in_fence
	case .MarkdownFence:
		return lang == .Markdown && len(s.stack) == 0 && !s.expect_key && s.depth == 0
	}
	return false
}

@(test)
test_x_token_shape_and_state_canonical_in_all_modes :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := x_begin_track(&tr)
	for lang in Language_Id {
		state := start_state(lang)
		testing.expect(t, x_state_canonical(lang, state))
		for step in 0 ..< 400 {
			text := X_POOL[(step * 11 + int(lang) * 3) % len(X_POOL)]
			toks, next, err := tokenize_line(lang, text, state, a)
			testing.expect_value(t, err, Error.None)
			if lang == .PlainText {
				testing.expect_value(t, len(toks), 0)
			}
			prev_to: uint
			for tk, i in toks {
				testing.expectf(t, x_tag_allowed(lang, tk.tag), "lang %v tag %q", lang, tk.tag)
				testing.expect(t, tk.from <= tk.to && tk.to <= uint(len(text)))
				testing.expectf(t, i == 0 || tk.from >= prev_to, "overlap/misorder in %q", text)
				// Scalar-boundary endpoints.
				testing.expect(t, tk.from == uint(len(text)) || (text[tk.from] & 0xC0) != 0x80)
				testing.expect(t, tk.to == uint(len(text)) || (text[tk.to] & 0xC0) != 0x80)
				// Zero width is the Markdown fenced empty row only.
				if tk.from == tk.to {
					testing.expect(t, lang == .Markdown && len(text) == 0 && state.in_fence)
				}
				prev_to = tk.to
			}
			testing.expect(t, x_state_canonical(lang, next))
			// The input state is a read-only borrow: lexing twice agrees.
			toks2, next2, err2 := tokenize_line(lang, text, state, a)
			testing.expect_value(t, err2, Error.None)
			testing.expect(t, state_equal(next, next2))
			testing.expect_value(t, len(toks), len(toks2))
			for i in 0 ..< min(len(toks), len(toks2)) {
				testing.expect(t, toks[i] == toks2[i])
			}
			tokens_destroy(&toks)
			tokens_destroy(&toks2)
			state_destroy(&next2)
			state_destroy(&state)
			state = next
		}
		state_destroy(&state)
	}
	x_end_track(t, &tr)
}

@(test)
test_x_invalid_utf8_rejected_by_every_mode_without_leak :: proc(t: ^testing.T) {
	bad := [?]string{"\xff", "a\xc3", "\xc0\x80", "\xed\xa0\x80", "ok \xf0\x9f\x98"}
	tr: mem.Tracking_Allocator
	a := x_begin_track(&tr)
	for lang in Language_Id {
		for text in bad {
			state := start_state(lang)
			toks, next, err := tokenize_line(lang, text, state, a)
			testing.expect_value(t, err, Error.Invalid_Utf8)
			testing.expect(t, toks == nil)
			testing.expect_value(t, next.kind, State_Kind.Plain)
			testing.expect(t, next.stack == nil)
		}
	}
	x_end_track(t, &tr)
}

// ---------------------------------------------------------------------------
// Differential: incremental == full across the stale-safety edit matrix

@(test)
test_x_edit_matrix_matches_reference :: proc(t: ^testing.T) {
	K :: uint(4)
	openers := [Language_Id]string {
		.PlainText  = "x",
		.Json       = "[",
		.Rust       = "/*",
		.Markdown   = "```",
		.TypeScript = "/*",
	}
	deltas := [?]int{0, 1, -1, 4, -4, 8, -8, 1000} // 1000: delete through EOF
	rows_at := [?]uint{3, 4, 5, 12} // K-1, K, K+1 and a later boundary row
	for lang in Language_Id {
		for eol in ([]string{"\n", "\r\n"}) {
			for pos in rows_at {
				for delta in deltas {
					for payload_kind in 0 ..< 2 {
						tr: mem.Tracking_Allocator
						a := x_begin_track(&tr)
						doc: document.Document
						testing.expect_value(t, document.document_init(&doc, x_make_text(40, int(pos), eol), a), document.Error.None)
						h: Highlighter
						testing.expect_value(t, highlighter_init(&h, lang, Options{K, 3, 64}, a), Error.None)

						// Warm the whole document so many boundaries are live.
						n0 := document.document_line_count(&doc)
						warm, wok := x_converge(t, &h, &doc, n0 - 3, n0, a)
						if wok {
							batch_destroy(&warm)
						}

						payload := openers[lang] if payload_kind == 1 else "x"
						from := x_row_start(&doc, pos)
						to := from
						text := ""
						switch {
						case delta == 0:
							to = document.document_line_range(&doc, pos).to
							text = payload
						case delta == 1000:
							to = document.document_len(&doc)
						case delta > 0:
							text = x_repeat(strings.concatenate({payload, eol}, context.temp_allocator), uint(delta))
						case:
							to = x_row_start(&doc, pos + uint(-delta))
						}
						if x_apply(t, &h, &doc, from, to, text) {
							r := x_ref_make(t, &doc, lang)
							x_tables_sound(t, &h, &doc, &r)
							n := document.document_line_count(&doc)
							ranges := [?][2]uint{{0, min(n, 5)}, {min(pos, n), min(pos + 3, n)}, {n - min(n, 5), n}}
							for rg in ranges {
								b, ok := x_converge(t, &h, &doc, rg[0], rg[1], a)
								if ok {
									x_batch_matches(t, &b, &r, &doc)
									batch_destroy(&b)
								}
								x_tables_sound(t, &h, &doc, &r)
							}
							x_ref_destroy(&r)
						}
						highlighter_destroy(&h)
						document.document_destroy(&doc)
						x_end_track(t, &tr)
					}
				}
			}
		}
	}
}

// A second edit arrives before the first has converged: candidates must never
// chain unverified (design step 3).
@(test)
test_x_second_edit_before_convergence :: proc(t: ^testing.T) {
	for lang in Language_Id {
		doc: document.Document
		testing.expect_value(t, document.document_init(&doc, x_make_text(60, 2, "\n")), document.Error.None)
		h: Highlighter
		testing.expect_value(t, highlighter_init(&h, lang, Options{4, 2, 32}), Error.None)
		n0 := document.document_line_count(&doc)
		warm, wok := x_converge(t, &h, &doc, n0 - 2, n0)
		if wok {
			batch_destroy(&warm)
		}
		edits := [?]struct {
			row:    uint,
			count:  uint, // rows removed
			insert: string,
		}{{10, 0, "/*\n/*\n"}, {2, 1, "[\n{\n"}, {30, 4, ""}, {1, 0, "```\n"}, {0, 2, "*/\n*/\n*/\n"}}
		for e in edits {
			from := x_row_start(&doc, e.row)
			to := x_row_start(&doc, e.row + e.count)
			if !x_apply(t, &h, &doc, from, to, e.insert) {
				break
			}
			// One bounded, probably approximate look, then the next edit.
			n := document.document_line_count(&doc)
			peek, perr := tokens_for_lines(&h, &doc, n - min(n, 2), n)
			testing.expect_value(t, perr, Error.None)
			batch_destroy(&peek)
			_, cerr := catch_up(&h, &doc)
			testing.expect_value(t, cerr, Error.None)
		}
		r := x_ref_make(t, &doc, lang)
		x_tables_sound(t, &h, &doc, &r)
		n := document.document_line_count(&doc)
		for start := uint(0); start < n; start += 7 {
			b, ok := x_converge(t, &h, &doc, start, min(n, start + 7))
			if ok {
				x_batch_matches(t, &b, &r, &doc)
				batch_destroy(&b)
			}
		}
		// Backward scroll after reaching the end.
		b, ok := x_converge(t, &h, &doc, 0, min(n, 3))
		if ok {
			x_batch_matches(t, &b, &r, &doc)
			batch_destroy(&b)
		}
		x_tables_sound(t, &h, &doc, &r)
		x_ref_destroy(&r)
		highlighter_destroy(&h)
		document.document_destroy(&doc)
	}
}

// CRLF split and join, combining marks and emoji across rows: every language.
@(test)
test_x_crlf_split_join_and_unicode_edits :: proc(t: ^testing.T) {
	text := "/* a\r\n*/ é😀 \"x\"\r\n{\"k\":\r\n[1]}\r\n```\r\né\r\n"
	for lang in Language_Id {
		doc: document.Document
		testing.expect_value(t, document.document_init(&doc, text), document.Error.None)
		h: Highlighter
		testing.expect_value(t, highlighter_init(&h, lang, Options{2, 2, 16}), Error.None)
		n0 := document.document_line_count(&doc)
		w, wok := x_converge(t, &h, &doc, 0, n0)
		if wok {
			batch_destroy(&w)
		}
		for step in 0 ..< 4 {
			// Split: insert between CR and LF of row 0, then join by deleting LF.
			cr_end := document.document_line_range(&doc, 0).to
			if step % 2 == 0 {
				x_apply(t, &h, &doc, cr_end, cr_end, "Z")
			} else {
				x_apply(t, &h, &doc, cr_end, cr_end + 1, "")
			}
			r := x_ref_make(t, &doc, lang)
			n := document.document_line_count(&doc)
			b, ok := x_converge(t, &h, &doc, 0, n)
			if ok {
				x_batch_matches(t, &b, &r, &doc)
				batch_destroy(&b)
			}
			x_tables_sound(t, &h, &doc, &r)
			x_ref_destroy(&r)
		}
		highlighter_destroy(&h)
		document.document_destroy(&doc)
	}
}

// ---------------------------------------------------------------------------
// Boundary and integration

@(test)
test_x_rejected_edit_leaves_highlighter_untouched :: proc(t: ^testing.T) {
	doc: document.Document
	testing.expect_value(t, document.document_init(&doc, "/* a\né\n*/\nx\nlet y = 1;\n"), document.Error.None)
	defer document.document_destroy(&doc)
	h: Highlighter
	testing.expect_value(t, highlighter_init(&h, .Rust, Options{2, 100, 16}), Error.None)
	defer highlighter_destroy(&h)
	b0, _ := x_converge(t, &h, &doc, 0, 5)
	batch_destroy(&b0)
	live := highlighter_checkpoint_count(&h)
	stale := highlighter_stale_count(&h)
	cl, _ := highlighter_cursor(&h)
	ct := highlighter_changed_through(&h)

	len_doc := document.document_len(&doc)
	bad := [?]document.Edit {
		document.edit_make(len_doc + 1, len_doc + 1, "q"), // out of range
		document.edit_make(7, 5, "q"), // unordered
		document.edit_make(0, 0, "\xff"), // invalid UTF-8 insertion
		document.edit_make(6, 6, "q"), // interior byte of the two-byte scalar at 5..7
	}
	for e in bad {
		applied, _ := document.document_apply_edit(&doc, e)
		if applied {
			testing.expectf(t, false, "edit %v unexpectedly applied", e)
			return
		}
		// The caller must not notify on rejection: nothing changed.
		testing.expect_value(t, highlighter_checkpoint_count(&h), live)
		testing.expect_value(t, highlighter_stale_count(&h), stale)
		l2, _ := highlighter_cursor(&h)
		testing.expect_value(t, l2, cl)
		testing.expect_value(t, highlighter_changed_through(&h), ct)
	}
	r := x_ref_make(t, &doc, .Rust)
	defer x_ref_destroy(&r)
	b, ok := x_converge(t, &h, &doc, 0, 5)
	if ok {
		x_batch_matches(t, &b, &r, &doc)
		batch_destroy(&b)
	}
}

@(test)
test_x_request_bounds_and_empty_document :: proc(t: ^testing.T) {
	texts := [?]string{"", "\n", "a", "a\n", "a\n\n\nb", "/*\n\r\n*/"}
	for text in texts {
		doc: document.Document
		testing.expect_value(t, document.document_init(&doc, text), document.Error.None)
		h: Highlighter
		testing.expect_value(t, highlighter_init(&h, .Rust, Options{2, 1, 8}), Error.None)
		n := document.document_line_count(&doc)
		reqs := [?][2]uint{{0, 0}, {0, n}, {n, n}, {n + 5, n + 9}, {3, 1}, {0, max(uint)}, {max(uint), max(uint)}, {1, 0}}
		for rq in reqs {
			b, err := tokens_for_lines(&h, &doc, rq[0], rq[1])
			testing.expect_value(t, err, Error.None)
			if err != .None {
				continue
			}
			from := min(rq[0], n)
			to := clamp(rq[1], from, n)
			testing.expect_value(t, b.first, from)
			testing.expect_value(t, uint(len(b.offsets)), to - from + 1)
			testing.expect_value(t, b.offsets[0], uint(0))
			testing.expect_value(t, len(batch_line(&b, to - from)), 0) // out of range view
			testing.expect_value(t, len(batch_line(&b, max(uint))), 0)
			batch_destroy(&b)
			testing.expect(t, b.offsets == nil && b.tokens == nil)
		}
		highlighter_destroy(&h)
		document.document_destroy(&doc)
	}
}

@(test)
test_x_reset_and_language_change_release_everything :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := x_begin_track(&tr)
	doc: document.Document
	testing.expect_value(t, document.document_init(&doc, x_make_text(80, 1, "\n"), a), document.Error.None)
	h: Highlighter
	testing.expect_value(t, highlighter_init(&h, .Json, Options{2, 5, 8}, a), Error.None)
	for round in 0 ..< 3 {
		for lang in Language_Id {
			set_language(&h, lang)
			testing.expect_value(t, highlighter_language(&h), lang)
			testing.expect_value(t, highlighter_checkpoint_count(&h), uint(1))
			testing.expect_value(t, highlighter_stale_count(&h), uint(0))
			testing.expect_value(t, highlighter_cache_len(&h), uint(0))
			testing.expect(t, !h.approximate)
			r := x_ref_make(t, &doc, lang)
			b, ok := x_converge(t, &h, &doc, 40, 60, a)
			if ok {
				x_batch_matches(t, &b, &r, &doc)
				batch_destroy(&b)
			}
			x_tables_sound(t, &h, &doc, &r)
			// An edit leaves stale candidates; reset must free them too.
			x_apply(t, &h, &doc, 0, 0, "/*\n")
			x_ref_destroy(&r)
			reset(&h)
			testing.expect_value(t, highlighter_stale_count(&h), uint(0))
		}
		_ = round
	}
	highlighter_destroy(&h)
	document.document_destroy(&doc)
	x_end_track(t, &tr)
}

@(test)
test_x_batch_is_independent_of_highlighter_and_document :: proc(t: ^testing.T) {
	// (Observer procedures return BORROWED Tokenizer_State views; only batches
	// are independent owners, which is what this test checks.)
	// A batch must stay valid and unchanged after the document is edited,
	// the highlighter reset and then destroyed (no borrowed data retained).
	tr: mem.Tracking_Allocator
	a := x_begin_track(&tr)
	doc: document.Document
	testing.expect_value(t, document.document_init(&doc, "let a = \"x\"; // c\n/* y */ b", a), document.Error.None)
	h: Highlighter
	testing.expect_value(t, highlighter_init(&h, .Rust, DEFAULT_OPTIONS, a), Error.None)
	b, err := tokens_for_lines(&h, &doc, 0, 2, a)
	testing.expect_value(t, err, Error.None)
	r := x_ref_make(t, &doc, .Rust)
	x_apply(t, &h, &doc, 0, document.document_len(&doc), "")
	reset(&h)
	highlighter_destroy(&h)
	document.document_destroy(&doc)
	// The original document bytes are gone; the independent reference was
	// computed before and shares no storage with the batch.
	for i in 0 ..< uint(2) {
		got := batch_line(&b, i)
		want := r.rows[i][:]
		testing.expect_value(t, len(got), len(want))
		for k in 0 ..< min(len(got), len(want)) {
			testing.expect(t, got[k] == want[k])
		}
	}
	batch_destroy(&b)
	x_ref_destroy(&r)
	x_end_track(t, &tr)
}

// ---------------------------------------------------------------------------
// Allocation: invalidation never allocates; failures never corrupt later work

// Rows with nesting that keeps JSON stacks non-empty across checkpoints, so every
// clone, move and bookmark capture of an owned stack runs under injection.
@(private = "file")
X_JSON_POOL := [?]string {
	"{", "[", "\"k\": [", "{\"a\": {", "1,", "\"s\",", "]", "}", "\"u", "null, true", "[[", "{\"x\":", "[{\"y\": [",
}

@(private = "file")
x_json_text :: proc(rows: int) -> string {
	sb := strings.builder_make(context.temp_allocator)
	for i in 0 ..< rows {
		if i > 0 {
			strings.write_string(&sb, "\n")
		}
		strings.write_string(&sb, X_JSON_POOL[(i * 5 + 2) % len(X_JSON_POOL)])
	}
	return strings.to_string(sb)
}

// For every n, the n-th allocation of the highlighter fails once. Invalidation
// never allocates, committed tables stay exact, and the request converges after
// retrying only the injected failure (including during convergence and bookmark
// capture). The sweep ends at the first n whose failure never fires.
@(private = "file")
x_oom_sweep :: proc(t: ^testing.T, lang: Language_Id, text, ins: string) {
	completed := false
	for n in 1 ..= 30000 {
		tr: mem.Tracking_Allocator
		backing := x_begin_track(&tr)
		f := X_Fail {
			backing = backing,
			fail_at = n,
		}
		a := mem.Allocator {
			procedure = x_fail_proc,
			data      = &f,
		}
		doc: document.Document
		// The document uses the tracked allocator directly so only the
		// highlighter sees injected failures.
		testing.expect_value(t, document.document_init(&doc, text, backing), document.Error.None)
		h: Highlighter
		if highlighter_init(&h, lang, Options{4, 3, 5}, a) == .None {
			for _ in 0 ..< 3 {
				// Warm, edit, request, repeat; any step may hit the failure.
				nn := document.document_line_count(&doc)
				wb, werr := tokens_for_lines(&h, &doc, nn - 2, nn, a)
				if werr != .None {
					testing.expect_value(t, werr, Error.Out_Of_Memory)
					testing.expect(t, wb.offsets == nil && wb.tokens == nil)
				} else {
					batch_destroy(&wb)
				}
				_, cerr := catch_up(&h, &doc)
				if cerr != .None {
					testing.expect_value(t, cerr, Error.Out_Of_Memory)
				}
				edit := document.edit_make(x_row_start(&doc, 5), x_row_start(&doc, 6), ins)
				info := edit_prepare(&doc, edit)
				applied, aerr := document.document_apply_edit(&doc, edit)
				testing.expect_value(t, aerr, document.Error.None)
				testing.expect(t, applied)
				if !applied {
					break
				}
				calls_before := f.calls
				testing.expect_value(t, invalidate_after_edit(&h, &doc, info), Error.None)
				testing.expectf(t, f.calls == calls_before, "invalidation allocated (%d calls)", f.calls - calls_before)
				r := x_ref_make(t, &doc, lang)
				// Whatever failed, committed state is still exact.
				x_tables_sound(t, &h, &doc, &r)
				x_ref_destroy(&r)
			}
			// The first failure can land during convergence. Retry only the injected failure.
			r := x_ref_make(t, &doc, lang)
			nn := document.document_line_count(&doc)
			b, ok := x_converge(t, &h, &doc, nn - min(nn, 6), nn, a, fault = &f)
			if ok {
				x_batch_matches(t, &b, &r, &doc)
				batch_destroy(&b)
			}
			x_tables_sound(t, &h, &doc, &r)
			x_ref_destroy(&r)
			highlighter_destroy(&h)
		}
		document.document_destroy(&doc)
		x_end_track(t, &tr)
		if !f.failed {
			completed = true
			break
		}
	}
	testing.expect(t, completed, "sweep bound too small to cover every allocation")
}

@(test)
test_x_invalidate_does_not_allocate_and_failures_recover :: proc(t: ^testing.T) {
	x_oom_sweep(t, .Rust, x_make_text(48, 3, "\n"), "/*\n/*\n")
}

// Same sweep with heap-owning JSON stacks: clones in ensure_cursor, record_checkpoint,
// advance and tokens_for_lines, stale transfers in invalidation (zero allocations)
// and the bookmark capture/install/clear all run under injected failures.
@(test)
test_x_json_stack_ownership_under_failures_and_invalidation :: proc(t: ^testing.T) {
	x_oom_sweep(t, .Json, x_json_text(48), "[{\n[\n")
}

@(test)
test_x_invalid_config_and_idempotent_destroy :: proc(t: ^testing.T) {
	bad := [?]Options{{0, 10, 1}, {4, 0, 1}, {0, 0, 0}, {max(uint), 1, 1}}
	for o in bad {
		h: Highlighter
		testing.expect_value(t, highlighter_init(&h, .Rust, o), Error.Invalid_Config)
		// A failed init leaves a destroyable, zero highlighter.
		highlighter_destroy(&h)
	}
	// Zero capacity is valid (cache bypass).
	h: Highlighter
	testing.expect_value(t, highlighter_init(&h, .Rust, Options{1, 1, 0}), Error.None)
	highlighter_destroy(&h)
	highlighter_destroy(&h) // idempotent
}

// ---------------------------------------------------------------------------
// Drain then re-request with B < K: the requested-row bookmark

// Exact far row first (furthest = far), then back to `from`: the request is
// approximate. Drains catch_up until the bookmark exists. Returns whether it does.
@(private = "file")
x_hold_bookmark :: proc(
	t: ^testing.T,
	h: ^Highlighter,
	doc: ^document.Document,
	far, from: uint,
	a: mem.Allocator,
	loc := #caller_location,
) -> bool {
	b0, ok0 := x_converge(t, h, doc, far, far + 1, a, loc = loc)
	if !ok0 {
		return false
	}
	batch_destroy(&b0)
	ab, aerr := tokens_for_lines(h, doc, from, from + 1, a)
	if !testing.expect_value(t, aerr, Error.None, loc = loc) {
		return false
	}
	approximate := ab.approximate
	batch_destroy(&ab)
	testing.expect(t, approximate, "backward request must start approximate", loc = loc)
	for _ in 0 ..< 400 {
		if _, _, have := highlighter_bookmark(h); have {
			return true
		}
		pending, cerr := catch_up(h, doc)
		if !testing.expect_value(t, cerr, Error.None, loc = loc) {
			return false
		}
		if !pending {
			break
		}
	}
	_, _, have := highlighter_bookmark(h)
	testing.expect(t, have, "bookmark missing after the cursor crossed the requested row", loc = loc)
	return have
}

@(test)
test_x_drain_then_rerequest_with_budget_below_stride :: proc(t: ^testing.T) {
	Cfg :: struct {
		k, b: uint,
	}
	// Includes B = 1, 1 < B < K (8/5 is the reviewed livelock) and a stride that is not a power of two.
	cfgs := [?]Cfg{{8, 5}, {8, 3}, {8, 2}, {8, 1}, {16, 5}, {4, 2}, {5, 3}}
	for cfg in cfgs {
		for lang in Language_Id {
			tr: mem.Tracking_Allocator
			a := x_begin_track(&tr)
			doc: document.Document
			testing.expect_value(t, document.document_init(&doc, x_make_text(260, int(lang) + 1, "\n"), a), document.Error.None)
			h: Highlighter
			testing.expect_value(t, highlighter_init(&h, lang, Options{cfg.k, cfg.b, 64}, a), Error.None)
			r := x_ref_make(t, &doc, lang)
			// The last row of a stride block: more than B rows past its checkpoint.
			from := 10 * cfg.k + cfg.k - 1
			far := from + 1
			if x_hold_bookmark(t, &h, &doc, far, from, a) {
				// Draining already happened up to the bookmark; finish it.
				target := h.furthest
				for _ in 0 ..< 400 {
					before := h.cursor
					work_before := h.lines_tokenized + h.cache_hits
					pending, cerr := catch_up(&h, &doc)
					testing.expect_value(t, cerr, Error.None)
					testing.expectf(
						t,
						h.cursor >= min(before + cfg.b, target),
						"K=%d B=%d lang %v fell short (%d -> %d, target %d)",
						cfg.k,
						cfg.b,
						lang,
						before,
						h.cursor,
						target,
					)
					testing.expectf(
						t,
						h.lines_tokenized + h.cache_hits - work_before <= u64(cfg.b),
						"K=%d B=%d lang %v made extra tokenizer steps",
						cfg.k,
						cfg.b,
						lang,
					)
					x_tables_sound(t, &h, &doc, &r)
					if !pending {
						break
					}
				}
				testing.expect_value(t, h.cursor, target)
				ml, _, mok := highlighter_bookmark(&h)
				testing.expect(t, mok && ml == from, "bookmark must survive the drain")
				work_before := h.lines_tokenized + h.cache_hits
				eb, eerr := tokens_for_lines(&h, &doc, from, from + 1, a)
				testing.expect_value(t, eerr, Error.None)
				testing.expectf(t, !eb.approximate, "K=%d B=%d lang %v still approximate after drain", cfg.k, cfg.b, lang)
				// Only the visible row: the bookmark costs no advance step.
				testing.expect_value(t, h.lines_tokenized + h.cache_hits - work_before, u64(1))
				x_batch_matches(t, &eb, &r, &doc)
				batch_destroy(&eb)
				_, _, still := highlighter_bookmark(&h)
				testing.expect(t, !still, "a request consumes the bookmark")
				x_tables_sound(t, &h, &doc, &r)
			}
			x_ref_destroy(&r)
			highlighter_destroy(&h)
			document.document_destroy(&doc)
			x_end_track(t, &tr)
		}
	}
}

// A forward checkpoint jump must not skip the requested row before the bookmark
// exists, yet jumps still happen afterwards.
@(test)
test_x_jump_never_skips_the_bookmark_row :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := x_begin_track(&tr)
	doc: document.Document
	testing.expect_value(t, document.document_init(&doc, x_make_text(200, 2, "\n"), a), document.Error.None)
	h: Highlighter
	testing.expect_value(t, highlighter_init(&h, .Rust, Options{8, 2, 64}, a), Error.None)
	r := x_ref_make(t, &doc, .Rust)
	// Checkpoints 8..96 are live; 86 is 6 rows past checkpoint 80 (B = 2).
	b0, ok0 := x_converge(t, &h, &doc, 100, 101, a)
	if ok0 {
		batch_destroy(&b0)
	}
	ab, aerr := tokens_for_lines(&h, &doc, 86, 87, a)
	testing.expect_value(t, aerr, Error.None)
	testing.expect(t, ab.approximate)
	batch_destroy(&ab)
	jumped := false
	for _ in 0 ..< 200 {
		before := h.cursor
		pending, cerr := catch_up(&h, &doc)
		testing.expect_value(t, cerr, Error.None)
		_, _, have := highlighter_bookmark(&h)
		testing.expectf(t, h.cursor <= 86 || have, "cursor %d passed row 86 without a bookmark", h.cursor)
		testing.expect(t, h.cursor >= min(before + 2, 100))
		if h.cursor > before + 2 {
			jumped = true
		}
		x_tables_sound(t, &h, &doc, &r)
		if !pending {
			break
		}
	}
	testing.expect(t, jumped, "forward jumps must still occur once the bookmark exists")
	work_before := h.lines_tokenized + h.cache_hits
	eb, eerr := tokens_for_lines(&h, &doc, 86, 87, a)
	testing.expect_value(t, eerr, Error.None)
	testing.expect(t, !eb.approximate)
	testing.expect_value(t, h.lines_tokenized + h.cache_hits - work_before, u64(1))
	x_batch_matches(t, &eb, &r, &doc)
	batch_destroy(&eb)
	x_ref_destroy(&r)
	highlighter_destroy(&h)
	document.document_destroy(&doc)
	x_end_track(t, &tr)
}

// The bookmark is an independent owner (JSON stack) and is cleared by an edit,
// reset, a request for another row and destroy; a matching request uses it.
@(test)
test_x_bookmark_ownership_and_clearing :: proc(t: ^testing.T) {
	for variant in 0 ..< 5 {
		tr: mem.Tracking_Allocator
		a := x_begin_track(&tr)
		doc: document.Document
		testing.expect_value(t, document.document_init(&doc, x_json_text(200), a), document.Error.None)
		h: Highlighter
		testing.expect_value(t, highlighter_init(&h, .Json, Options{8, 2, 16}, a), Error.None)
		if x_hold_bookmark(t, &h, &doc, 101, 87, a) {
			ml, ms, _ := highlighter_bookmark(&h)
			testing.expect_value(t, ml, uint(87))
			if len(ms.stack) > 0 {
				// Not an alias of the cursor's storage.
				testing.expect(t, raw_data(ms.stack) != raw_data(h.cursor_state.stack))
			}
			switch variant {
			case 0: // edit
				x_apply(t, &h, &doc, 0, 0, "[\n")
				_, _, have := highlighter_bookmark(&h)
				testing.expect(t, !have, "an edit must drop the bookmark")
			case 1: // request for another row
				ob, oerr := tokens_for_lines(&h, &doc, 88, 89, a)
				testing.expect_value(t, oerr, Error.None)
				batch_destroy(&ob)
				_, _, have := highlighter_bookmark(&h)
				testing.expect(t, !have, "another request must drop the bookmark")
			case 2: // reset
				reset(&h)
				_, _, have := highlighter_bookmark(&h)
				testing.expect(t, !have, "reset must drop the bookmark")
			case 3: // destroy while held: the tracker checks the free
			case 4: // matching request
				r := x_ref_make(t, &doc, .Json)
				mb, merr := tokens_for_lines(&h, &doc, 87, 90, a)
				testing.expect_value(t, merr, Error.None)
				testing.expect(t, !mb.approximate)
				x_batch_matches(t, &mb, &r, &doc)
				batch_destroy(&mb)
				x_tables_sound(t, &h, &doc, &r)
				x_ref_destroy(&r)
				_, _, have := highlighter_bookmark(&h)
				testing.expect(t, !have, "a request consumes the bookmark")
			}
		}
		highlighter_destroy(&h)
		document.document_destroy(&doc)
		x_end_track(t, &tr)
	}
}
