package document_view

// Literal search marks and rich-span decorations. Both layers live in the
// engine's decoration store under their own owner key; this package keeps no
// second mark store.

import "../decor"
import "../editor"
import "../rich"

// search_marks finds non-overlapping literal, case-sensitive byte matches
// with a linear failure-table scan (the match length resets after each hit,
// as str::match_indices does). The query must be valid UTF-8, which makes
// byte hits scalar-aligned. The returned slice belongs to the caller.
@(private)
search_marks :: proc(body, q: string, allocator: Allocator) -> (marks: []decor.Mark, err: Error) {
	m := len(q)
	if m == 0 {
		return nil, .None
	}
	if uint(m) > LIMIT / uint(size_of(int)) {
		return nil, .Overflow
	}
	fail, ferr := make([]int, m, allocator)
	if ferr != nil {
		return nil, .Out_Of_Memory
	}
	defer delete(fail, allocator)
	k := 0
	for i in 1 ..< m {
		for k > 0 && q[i] != q[k] {
			k = fail[k - 1]
		}
		if q[i] == q[k] {
			k += 1
		}
		fail[i] = k
	}
	out := make([dynamic]decor.Mark, 0, 0, allocator)
	defer delete(out)
	k = 0
	style := decor.Mark_Style {
		background = decor.rgba_from_u8(255, 214, 64, 128),
	}
	for i in 0 ..< len(body) {
		for k > 0 && body[i] != q[k] {
			k = fail[k - 1]
		}
		if body[i] == q[k] {
			k += 1
		}
		if k == m {
			from := uint(i - m + 1)
			if _, aerr := append(&out, decor.Mark{from, from + uint(m), style}); aerr != nil {
				return nil, .Out_Of_Memory
			}
			k = 0
		}
	}
	if len(out) == 0 {
		return nil, .None
	}
	res, rerr := make([]decor.Mark, len(out), allocator)
	if rerr != nil {
		return nil, .Out_Of_Memory
	}
	copy(res, out[:])
	return res, .None
}

@(private)
rgba_finite :: proc(c: decor.Rgba) -> bool {
	return finite(c[0]) && finite(c[1]) && finite(c[2]) && finite(c[3])
}

// rich_marks maps the store's spans, in store order, to decor marks exactly
// as styles.rs does: color and highlight stay independently optional,
// present bold/italic map to explicit weights and styles (false is Normal),
// and only true underline and strike contribute, using the span color or
// the supplied foreground (palette text when absent). Elements and blocks
// are not read.
@(private)
rich_marks :: proc(store: ^rich.Rich_Store, body: string, fg: Maybe(decor.Rgba), allocator: Allocator) -> (marks: []decor.Mark, err: Error) {
	base := decor.rgba_from_u8(216, 222, 233, 255)
	if f, ok := fg.?; ok {
		if !rgba_finite(f) {
			return nil, .Invalid_Data
		}
		base = f
	}
	spans := rich.spans(store)
	if len(spans) == 0 {
		return nil, .None
	}
	if uint(len(spans)) > LIMIT / uint(size_of(decor.Mark)) {
		return nil, .Overflow
	}
	n := uint(len(body))
	for sp in spans {
		if !(sp.from < sp.to) || sp.to > n || !is_boundary(body, sp.from) || !is_boundary(body, sp.to) {
			return nil, .Invalid_Data
		}
		if sp.color.present && !rgba_finite(sp.color.value) {
			return nil, .Invalid_Data
		}
		if sp.highlight.present && !rgba_finite(sp.highlight.value) {
			return nil, .Invalid_Data
		}
	}
	out, merr := make([]decor.Mark, len(spans), allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	for sp, i in spans {
		ink := sp.color.value if sp.color.present else base
		st: decor.Mark_Style
		if sp.color.present {
			st.color = sp.color.value
		}
		if sp.highlight.present {
			st.background = sp.highlight.value
		}
		if sp.bold.present {
			st.weight = decor.Font_Weight.Bold if sp.bold.value else decor.Font_Weight.Normal
		}
		if sp.italic.present {
			st.font_style = decor.Font_Style.Italic if sp.italic.value else decor.Font_Style.Normal
		}
		if sp.underline.present && sp.underline.value {
			st.underline = decor.Underline {
				color     = ink,
				thickness = 1,
			}
		}
		if sp.strike.present && sp.strike.value {
			st.strike = ink
		}
		out[i] = decor.Mark{sp.from, sp.to, st}
	}
	return out, .None
}

// query returns the retained query (empty when none).
query :: proc(v: ^View) -> (string, bool) {
	s, e := bound(v)
	if e != .None {
		return "", false
	}
	return s.gen.query, true
}

// search replaces the query. Same query returns the cached count; a changed
// query (even with zero hits) advances the generation and retires geometry.
// Empty clears. The engine mark write is the final fallible operation.
search :: proc(v: ^View, q: string) -> (count: uint, err: Error) {
	s, gerr := bound(v)
	if gerr != .None {
		return 0, gerr
	}
	if !valid_utf8(q) {
		return 0, .Invalid_Utf8
	}
	g := s.gen
	if q == g.query {
		marks, _ := decor.store_owner_marks(editor.engine_decor(&g.engine), OWNER_SEARCH)
		return uint(len(marks)), .None
	}
	if !generation_room(s) {
		return 0, .Overflow
	}
	body := editor.engine_text(&g.engine)
	hits, herr := search_marks(body, q, s.allocator)
	if herr != .None {
		return 0, herr
	}
	qc, cerr := clone_string(q, s.allocator)
	if cerr != .None {
		if hits != nil {
			delete(hits, s.allocator)
		}
		return 0, cerr
	}
	merr: editor.Error
	if len(hits) > 0 {
		merr = editor.engine_set_marks(&g.engine, OWNER_SEARCH, hits)
	} else {
		merr = editor.engine_clear_marks(&g.engine, OWNER_SEARCH)
	}
	if merr != .None {
		if hits != nil {
			delete(hits, s.allocator)
		}
		if len(qc) > 0 {
			delete(qc, s.allocator)
		}
		return 0, from_editor(merr)
	}
	n := uint(len(hits))
	if hits != nil {
		delete(hits, s.allocator)
	}
	if len(g.query) > 0 {
		delete(g.query, s.allocator)
	}
	g.query = qc
	advance(s)
	return n, .None
}
