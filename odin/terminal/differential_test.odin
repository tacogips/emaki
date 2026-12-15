#+test
package emaki_terminal

// Differential tests. Each compares the real implementation with a small, naive
// oracle written independently from the production code and from design.md alone:
// a byte-string edit model, a history model and a per-byte SGR pen model. Inputs
// come from fixed seeds so a failure is reproducible from the seed and step.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"

// ---------------------------------------------------------------------------
// Edit oracle (invariant 1)

FRAGMENTS := [?]string{"a", "b c", "é", "日本", "😀", "é", " ", "x", "👨‍👩‍👧"}
FORBIDDEN := [?]string{"a\nb", "\r", "\x00", "\xff", "a\xc3", "\xed\xa0\x80", "line1\nline2"}

Edit_Model :: struct {
	text:   string, // temp-allocated, replaced on every applied edit
	p:      uint,
	anchor: uint,
	head:   uint,
}

model_replace :: proc(m: ^Edit_Model, f, to: uint, ins: string) {
	joined, _ := strings.concatenate({m.text[:f], ins, m.text[to:]}, context.temp_allocator)
	m.text = joined
	m.anchor = f + uint(len(ins))
	m.head = m.anchor
}

model_lo :: proc(m: ^Edit_Model) -> uint {
	return min(m.anchor, m.head)
}

model_hi :: proc(m: ^Edit_Model) -> uint {
	return max(m.anchor, m.head)
}

model_insert :: proc(m: ^Edit_Model, ins: string) -> bool {
	if len(ins) == 0 || !ref_valid_input(ins) {
		return false
	}
	model_replace(m, max(model_lo(m), m.p), max(model_hi(m), m.p), ins)
	return true
}

model_backspace :: proc(m: ^Edit_Model) -> bool {
	f, to: uint
	if m.anchor == m.head {
		if m.head <= m.p {
			return false
		}
		pos := m.head - 1
		for pos > 0 && is_cont(m.text[pos]) {
			pos -= 1
		}
		f = max(pos, m.p)
		to = m.head
	} else {
		f = max(model_lo(m), m.p)
		to = max(model_hi(m), m.p)
	}
	if f >= to {
		return false
	}
	model_replace(m, f, to, "")
	return true
}

model_cut :: proc(m: ^Edit_Model) -> bool {
	f, to := model_lo(m), model_hi(m)
	if f >= to || f < m.p {
		return false
	}
	model_replace(m, f, to, "")
	return true
}

model_paste :: proc(m: ^Edit_Model, ins: string) -> bool {
	if len(ins) == 0 || !ref_valid_input(ins) {
		return false
	}
	f, to := model_lo(m), model_hi(m)
	if f < m.p {
		return false
	}
	model_replace(m, f, to, ins)
	return true
}

model_select :: proc(m: ^Edit_Model, x, y: uint) {
	m.anchor = ref_floor(m.text, x)
	m.head = ref_floor(m.text, y)
}

model_raw :: proc(m: ^Edit_Model, f, to: uint, ins: string) -> bool {
	n := uint(len(m.text))
	if f > to || f < m.p || to > n {
		return false
	}
	if ref_floor(m.text, f) != f || ref_floor(m.text, to) != to {
		return false
	}
	if !ref_valid_input(ins) {
		return false
	}
	model_replace(m, f, to, ins)
	return true
}

// An offset that is mostly inside the document and sometimes absurd.
rand_offset :: proc(r: ^Rng, n: uint) -> uint {
	switch rng_below(r, 12) {
	case 0:
		return max(uint)
	case 1:
		return max(uint) - 1
	case 2:
		return n + 1
	}
	return uint(rng_below(r, u64(n) + 3))
}

@(test)
test_differential_edit_model :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	for seed in 1 ..= 6 {
		r := Rng{u64(seed) * 7919}
		s: Session
		new_session(t, &s, a, "/diff/edit")
		defer session_destroy(&s)

		base, _ := strings.clone(session_text(&s), context.temp_allocator)
		m := Edit_Model{text = base, p = uint(len(base)), anchor = uint(len(base)), head = uint(len(base))}

		for step in 0 ..< 500 {
			op := rng_below(&r, 8)
			frag := FRAGMENTS[rng_below(&r, len(FRAGMENTS))]
			rev := session_revision(&s)
			applied_model := false
			status: Edit_Status
			err: Error
			switch op {
			case 0:
				applied_model = model_insert(&m, frag)
				status, err = session_insert_text(&s, frag)
			case 1:
				applied_model = model_backspace(&m)
				status, err = session_backspace(&s)
			case 2:
				n := uint(len(m.text))
				x, y := rand_offset(&r, n), rand_offset(&r, n)
				model_select(&m, x, y)
				session_select(&s, x, y)
				status = .Rejected_Range // a selection is not an edit
			case 3:
				applied_model = model_paste(&m, frag)
				status, err = session_paste(&s, frag)
			case 4:
				applied_model = model_cut(&m)
				status, err = session_cut(&s)
			case 5:
				bad := FORBIDDEN[rng_below(&r, len(FORBIDDEN))]
				status, err = session_insert_text(&s, bad)
				pst, perr := session_paste(&s, bad)
				testing.expect(t, pst != .Applied && perr == .None, "forbidden paste must be rejected")
			case 6, 7:
				n := uint(len(m.text))
				f, to := rand_offset(&r, n), rand_offset(&r, n)
				// bias toward valid ranges so applied edits actually happen
				if op == 7 {
					f = m.p + uint(rng_below(&r, u64(n - m.p + 1)))
					to = f + uint(rng_below(&r, u64(n - f + 1)))
				}
				applied_model = model_raw(&m, f, to, frag)
				status, err = session_replace(&s, f, to, frag)
			}

			if op == 2 {
				// selections never change the document or the revision
				testing.expect_value(t, session_revision(&s), rev)
			} else {
				testing.expectf(t, (status == .Applied) == applied_model, "seed %d step %d op %d: status %v, model applied %v", seed, step, op, status, applied_model)
				testing.expectf(t, err == .None, "seed %d step %d op %d: error %v", seed, step, op, err)
				want_rev := rev + 1 if applied_model else rev
				testing.expectf(t, session_revision(&s) == want_rev, "seed %d step %d op %d: revision %d, want %d", seed, step, op, session_revision(&s), want_rev)
			}

			sel := session_selection(&s)
			ok := session_text(&s) == m.text && session_prompt_start(&s) == m.p
			ok = ok && sel.anchor == m.anchor && sel.head == m.head
			testing.expectf(t, ok, "seed %d step %d op %d: implementation diverged from the model", seed, step, op)
			if !ok {
				break
			}
			// D[0:P] is never rewritten by any edit
			testing.expect(t, strings.has_prefix(session_text(&s), base), "protected prefix changed")
			check_invariants(t, &s)
		}
		session_destroy(&s)
	}
}

// ---------------------------------------------------------------------------
// History oracle (invariant 2)

History_Model :: struct {
	hist:     [dynamic]string,
	browsing: bool,
	index:    int,
	draft:    string,
	tail:     string,
}

@(test)
test_differential_history_model :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	words := [?]string{"w1", " w2 ", "ls -la", "é日", "w1", "  ", "echo  two  spaces"}
	for seed in 1 ..= 6 {
		r := Rng{u64(seed) * 104729}
		s: Session
		new_session(t, &s, a, "/diff/hist")
		defer session_destroy(&s)
		m := History_Model {
			hist = make([dynamic]string, 0, 0, context.temp_allocator),
		}

		for step in 0 ..< 300 {
			op := rng_below(&r, 6)
			switch op {
			case 0: // type a word at the caret (detaches a recalled line)
				w := words[rng_below(&r, len(words))]
				type_text(t, &s, w)
				m.tail, _ = strings.concatenate({m.tail, w}, context.temp_allocator)
				m.browsing = false
				m.draft = ""
			case 1: // erase the whole tail
				session_select(&s, session_prompt_start(&s), session_len(&s))
				st, _ := session_backspace(&s)
				if m.tail != "" {
					testing.expect_value(t, st, Edit_Status.Applied)
					m.tail = ""
					m.browsing = false
					m.draft = ""
				}
			case 2, 3: // Up
				_, _ = session_history_step(&s, -1)
				if len(m.hist) > 0 {
					if !m.browsing {
						m.draft = m.tail
						m.browsing = true
						m.index = len(m.hist) - 1
					} else if m.index > 0 {
						m.index -= 1
					}
					m.tail = m.hist[m.index]
				}
			case 4: // Down
				_, _ = session_history_step(&s, 1)
				if m.browsing {
					if m.index + 1 < len(m.hist) {
						m.index += 1
						m.tail = m.hist[m.index]
					} else {
						m.tail = m.draft
						m.browsing = false
						m.draft = ""
					}
				}
			case 5: // explicit submit, then complete
				trimmed := strings.trim_space(m.tail)
				req, ss, err := session_submit(&s, session_last_delivery(&s) + 1)
				testing.expect_value(t, err, Error.None)
				if trimmed == "" {
					testing.expect_value(t, ss, Submit_Status.Empty)
				} else {
					testing.expect_value(t, ss, Submit_Status.Dispatched)
					append(&m.hist, trimmed)
					complete_with(t, &s, &req, "ok\n")
				}
				m.tail = ""
				m.browsing = false
				m.draft = ""
			}

			got_browsing, got_index := session_history_browse(&s)
			ok := session_input(&s) == m.tail
			ok = ok && got_browsing == m.browsing && session_history_len(&s) == uint(len(m.hist))
			if m.browsing {
				ok = ok && got_index == uint(m.index) && session_draft(&s) == m.draft
			}
			for i in 0 ..< len(m.hist) {
				entry, _ := session_history_at(&s, uint(i))
				ok = ok && entry == m.hist[i]
			}
			testing.expectf(t, ok, "seed %d step %d op %d: history diverged from the model", seed, step, op)
			if !ok {
				break
			}
			check_invariants(t, &s)
		}
		session_destroy(&s)
	}
}

// ---------------------------------------------------------------------------
// SGR oracle: a per-byte pen model driven by the token list, not by parsing

Ref_Pen :: struct {
	fg:    int, // -1 default, otherwise 1..6 for SGR 31..36
	bold:  bool,
	under: bool,
	inv:   bool,
}

REF_DEFAULT :: Ref_Pen{fg = -1}

ref_apply :: proc(p: Ref_Pen, code: int) -> Ref_Pen {
	q := p
	switch code {
	case 0:
		q = REF_DEFAULT
	case 1:
		q.bold = true
	case 22:
		q.bold = false
	case 4:
		q.under = true
	case 24:
		q.under = false
	case 7:
		q.inv = true
	case 27:
		q.inv = false
	case 39:
		q.fg = -1
	case 31 ..= 36:
		q.fg = code - 30
	}
	return q
}

ref_of_pen :: proc(p: Pen) -> (ref: Ref_Pen, ok: bool) {
	ref = REF_DEFAULT
	if p.bg != (Color{}) {
		return ref, false
	}
	switch p.fg.kind {
	case .Default:
	case .Indexed:
		ref.fg = int(p.fg.index)
	case .Rgb:
		return ref, false
	}
	ref.bold = .Bold in p.attrs
	ref.under = .Underline in p.attrs
	ref.inv = .Inverse in p.attrs
	rest := p.attrs - {.Bold, .Underline, .Inverse}
	return ref, rest == {}
}

@(test)
test_differential_sgr_pen_model :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	pieces := [?]string{"a", "bc", "é", "日", "😀", "x y", "\t", "\n"}
	codes := [?]int{0, 1, 22, 31, 32, 33, 34, 35, 36, 39, 4, 24, 7, 27}

	for seed in 1 ..= 40 {
		r := Rng{u64(seed) * 31337}
		input := make([dynamic]u8, 0, 0, context.temp_allocator)
		want_out := make([dynamic]u8, 0, 0, context.temp_allocator)
		want_pen := make([dynamic]Ref_Pen, 0, 0, context.temp_allocator)
		pen := REF_DEFAULT

		for _ in 0 ..< 40 {
			switch rng_below(&r, 6) {
			case 0, 1, 2:
				piece := pieces[rng_below(&r, len(pieces))]
				append(&input, ..transmute([]u8)piece)
				for i in 0 ..< len(piece) {
					append(&want_out, piece[i])
					append(&want_pen, pen)
				}
			case 3:
				code := codes[rng_below(&r, len(codes))]
				seq := fmt.tprintf("\x1b[%dm", code)
				append(&input, ..transmute([]u8)seq)
				pen = ref_apply(pen, code)
			case 4:
				append(&input, "\x1b[m")
				pen = REF_DEFAULT
			case 5: // several codes in one sequence, applied left to right
				c1 := codes[rng_below(&r, len(codes))]
				c2 := codes[rng_below(&r, len(codes))]
				seq := fmt.tprintf("\x1b[%d;%dm", c1, c2)
				append(&input, ..transmute([]u8)seq)
				pen = ref_apply(ref_apply(pen, c1), c2)
			}
		}

		for chunk in ([?]int{1, 3, 1 << 20}) {
			d: Decoder
			decoder_init(&d, 1 << 20, 4096, a)
			feed_chunks(&d, Pen{}, string(input[:]), chunk)

			testing.expectf(t, string(d.out[:]) == string(want_out[:]), "seed %d chunk %d: clean text differs", seed, chunk)
			got := make([]Ref_Pen, len(d.out), context.temp_allocator)
			for i in 0 ..< len(got) {
				got[i] = REF_DEFAULT
			}
			last := uint(0)
			for run, idx in d.runs {
				testing.expect(t, run.from < run.to && run.from >= last && run.to <= uint(len(d.out)), "run is nonempty, ordered and inside the output")
				ref, ok := ref_of_pen(run.pen)
				testing.expectf(t, ok, "seed %d: run %d carries an attribute the model never sets", seed, idx)
				testing.expect(t, run.pen != (Pen{}), "default-pen runs are never emitted")
				if idx > 0 && d.runs[idx - 1].to == run.from {
					testing.expect(t, d.runs[idx - 1].pen != run.pen, "adjacent equal runs must coalesce")
				}
				for i in run.from ..< run.to {
					got[i] = ref
				}
				last = run.to
			}
			same := len(got) == len(want_pen)
			if same {
				for i in 0 ..< len(got) {
					if got[i] != want_pen[i] {
						same = false
						testing.expectf(t, false, "seed %d chunk %d: pen differs at clean byte %d", seed, chunk, i)
						break
					}
				}
			}
			testing.expect(t, same, "per-byte pens differ from the model")
			decoder_destroy(&d)
		}
	}
}

// ---------------------------------------------------------------------------
// UTF-8 lossy decoding: published vectors and byte-soup properties

@(test)
test_decoder_unicode_best_practice_vectors :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// Unicode 3.9 "U+FFFD substitution of maximal subparts"
	Vec :: struct {
		in_:  string,
		want: string,
	}
	vectors := [?]Vec {
		{"A\xC0\xAFA\xF4\x80\x80A", "A��A�A"},
		{"\xE1\x80\xE2\xF0\x91\x92\xF1\xBF\x41", "����A"},
		{"\xF0\x80\x80\x80", "����"},
		{"\xC2\x41\x42", "�AB"},
		{"\xED\xA0\x80", "���"},
		{"\xF4\x90\x80\x80", "����"},
		{"ok\xE3\x81", "ok�"},
		{"\xC2\x80\xC2\x9F", ""}, // C1 controls are ignored like their 7-bit forms
		{"\xC2\xA0", " "},
	}
	for v in vectors {
		for chunk in 1 ..= 4 {
			d: Decoder
			decoder_init(&d, 1 << 10, 16, a)
			feed_chunks(&d, Pen{}, v.in_, chunk)
			testing.expectf(t, string(d.out[:]) == v.want, "decode %q chunk %d: got %q want %q", v.in_, chunk, string(d.out[:]), v.want)
			decoder_destroy(&d)
		}
	}
}

@(test)
test_decoder_byte_soup_properties :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	for seed in 1 ..= 60 {
		r := Rng{u64(seed) * 6007}
		n := int(rng_below(&r, 200)) + 1
		soup := make([]u8, n, context.temp_allocator)
		for i in 0 ..< n {
			soup[i] = u8(rng_below(&r, 256))
		}

		whole: Decoder
		decoder_init(&whole, 1 << 20, 4096, a)
		feed_chunks(&whole, Pen{}, string(soup), 1 << 20)
		testing.expect(t, utf8.valid_string(string(whole.out[:])), "output is valid UTF-8")
		for c in whole.out {
			testing.expect(t, c == '\n' || c == '\t' || (c >= 0x20 && c != 0x7F) , "no control bytes survive")
		}
		testing.expect(t, !whole.failed, "no allocation failure")
		last := uint(0)
		for run in whole.runs {
			testing.expect(t, run.from < run.to && run.from >= last && run.to <= uint(len(whole.out)), "runs are ordered and inside the output")
			last = run.to
			// run endpoints never split a scalar
			testing.expect(t, ref_floor(string(whole.out[:]), run.from) == run.from, "run start on boundary")
			testing.expect(t, ref_floor(string(whole.out[:]), run.to) == run.to, "run end on boundary")
		}
		for chunk in ([?]int{1, 2, 3, 7, 13}) {
			d: Decoder
			decoder_init(&d, 1 << 20, 4096, a)
			feed_chunks(&d, Pen{}, string(soup), chunk)
			testing.expectf(t, string(d.out[:]) == string(whole.out[:]), "seed %d chunk %d: text depends on chunking", seed, chunk)
			testing.expectf(t, len(d.runs) == len(whole.runs), "seed %d chunk %d: runs depend on chunking", seed, chunk)
			for i in 0 ..< min(len(d.runs), len(whole.runs)) {
				testing.expect(t, d.runs[i] == whole.runs[i], "run differs across chunking")
			}
			decoder_destroy(&d)
		}
		decoder_destroy(&whole)
	}
}
