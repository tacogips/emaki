#+test
package decor

// Independent differential, boundary, allocation and integration tests. They do
// not call document.edit_map_pos or any other helper of the code under test for
// their expectations: the oracle below restates the design.md rules directly
// over plain arrays and a plain string.

import "core:mem"
import "core:strings"
import "core:testing"
import "../document"
import hl "../highlight"

// ---------------------------------------------------------------------------
// Reference model

Model :: struct {
	names: [3]string, // ascending by bytes
	marks: [3][dynamic]Mark,
	has_m: [3]bool,
	fmts:  [3][dynamic]Line_Format,
	has_f: [3]bool,
	rev:   u64,
	text:  string,
}

model_make :: proc(text: string) -> Model {
	m: Model
	m.names = {"a", "m", "z"}
	for i in 0 ..< 3 {
		m.marks[i] = make([dynamic]Mark, 0, 8, context.temp_allocator)
		m.fmts[i] = make([dynamic]Line_Format, 0, 8, context.temp_allocator)
	}
	m.text = text
	return m
}

// model_map restates the mapping rule of design.md for the edit [f,t) -> k bytes.
model_map :: proc(f, t, k, p: uint, after: bool) -> uint {
	if p < f {
		return p
	}
	if p > t {
		return p - (t - f) + k
	}
	if f < t {
		if p == f {
			return f
		}
		if p == t {
			return f + k
		}
	}
	return f + k if after else f
}

model_any_key :: proc(m: ^Model) -> bool {
	for i in 0 ..< 3 {
		if m.has_m[i] || m.has_f[i] {
			return true
		}
	}
	return false
}

model_map_edit :: proc(m: ^Model, f, t: uint, ins: string) {
	if model_any_key(m) {
		m.rev += 1
	}
	k := uint(len(ins))
	for i in 0 ..< 3 {
		w := 0
		for mm in m.marks[i] {
			a := model_map(f, t, k, mm.from, true)
			b := model_map(f, t, k, mm.to, false)
			_, wide := mm.style.min_width.?
			if a >= b && !wide {
				continue
			}
			m.marks[i][w] = Mark{a, max(a, b), mm.style}
			w += 1
		}
		resize(&m.marks[i], w)
		w = 0
		for fm in m.fmts[i] {
			if fm.pos > f && fm.pos < t {
				continue
			}
			m.fmts[i][w] = Line_Format{model_map(f, t, k, fm.pos, false), fm.style}
			w += 1
		}
		resize(&m.fmts[i], w)
	}
	m.text = strings.concatenate({m.text[:f], ins, m.text[t:]}, context.temp_allocator)
}

// model_line counts the LF bytes strictly before the clamped offset.
model_line :: proc(text: string, pos: uint) -> uint {
	end := min(pos, uint(len(text)))
	n: uint
	for i in 0 ..< int(end) {
		if text[i] == '\n' {
			n += 1
		}
	}
	return n
}

model_all_marks :: proc(m: ^Model) -> []Mark {
	out := make([dynamic]Mark, 0, 16, context.temp_allocator)
	for i in 0 ..< 3 {
		for mm in m.marks[i] {
			append(&out, mm)
		}
	}
	return out[:]
}

tag_color :: proc(tag: int) -> Rgba {
	return Rgba{f32(tag), 0, 0, 1}
}

// char_boundaries lists every offset that is a scalar boundary of text.
char_boundaries :: proc(text: string) -> []uint {
	out := make([dynamic]uint, 0, len(text) + 1, context.temp_allocator)
	for i in 0 ..= len(text) {
		if i == len(text) || (text[i] & 0xC0) != 0x80 {
			append(&out, uint(i))
		}
	}
	return out[:]
}

expect_matches_model :: proc(t: ^testing.T, s: ^Decor_Store, m: ^Model, step: int, loc := #caller_location) {
	testing.expectf(t, s.revision == m.rev, "step %d: revision %d, model %d", step, s.revision, m.rev, loc = loc)
	for i in 0 ..< 3 {
		got, found := store_owner_marks(s, m.names[i])
		testing.expectf(t, found == m.has_m[i], "step %d owner %q: marks presence %v, model %v", step, m.names[i], found, m.has_m[i], loc = loc)
		if found && len(got) == len(m.marks[i]) {
			for j in 0 ..< len(got) {
				testing.expectf(t, got[j] == m.marks[i][j], "step %d owner %q mark %d: %v vs %v", step, m.names[i], j, got[j], m.marks[i][j], loc = loc)
			}
		} else if found {
			testing.expectf(t, false, "step %d owner %q: %d marks, model %d", step, m.names[i], len(got), len(m.marks[i]), loc = loc)
		}
		gf, ffound := store_owner_formats(s, m.names[i])
		testing.expectf(t, ffound == m.has_f[i], "step %d owner %q: formats presence", step, m.names[i], loc = loc)
		if ffound && len(gf) == len(m.fmts[i]) {
			for j in 0 ..< len(gf) {
				testing.expectf(t, gf[j].pos == m.fmts[i][j].pos && gf[j].style.color == m.fmts[i][j].style.color, "step %d owner %q format %d", step, m.names[i], j, loc = loc)
			}
		} else if ffound {
			testing.expectf(t, false, "step %d owner %q: %d formats, model %d", step, m.names[i], len(gf), len(m.fmts[i]), loc = loc)
		}
	}
}

// ---------------------------------------------------------------------------
// Differential: random operations against the model, with real document edits

@(test)
test_differential_random_ops_against_model :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	for seed in 1 ..= u64(6) {
		rng := seed * 0x9E3779B97F4A7C15
		init_text := "a猫🙂\nbé\nlast line\n"
		doc := doc_new(t, init_text, a)
		s := store_new(t, a)
		m := model_make(init_text)
		inserts := [?]string{"", "x", "é", "猫", "🙂", "ab\n", "\n", "\n\n"}
		idx: Decor_Index
		index_init(&idx, a)
		scratch := make([dynamic]uint, 0, 4, a)

		for step in 0 ..< 120 {
			n := document.document_len(&doc)
			oi := int(rng_next(&rng) % 3)
			switch rng_next(&rng) % 6 {
			case 0, 1:
				// set marks: valid, past-EOF and reversed inputs mixed
				cnt := int(rng_next(&rng) % 6)
				list := make([dynamic]Mark, 0, 8, context.temp_allocator)
				for _ in 0 ..< cnt {
					from := uint(rng_next(&rng) % u64(n + 3))
					to := from + uint(rng_next(&rng) % 6)
					if rng_next(&rng) % 8 == 0 && from > 0 {
						to = from - 1
					}
					style := Mark_Style{color = tag_color(int(rng_next(&rng) % 50))}
					if rng_next(&rng) % 4 == 0 {
						style.min_width = f32(1.5)
					}
					append(&list, Mark{from, to, style})
				}
				testing.expect_value(t, store_set_marks(&s, m.names[oi], list[:], n), Error.None)
				clear(&m.marks[oi])
				for mm in list {
					if mm.from <= mm.to && mm.to <= n {
						append(&m.marks[oi], mm)
					}
				}
				m.has_m[oi] = true
				m.rev += 1
			case 2:
				cnt := int(rng_next(&rng) % 4)
				list := make([dynamic]Line_Format, 0, 8, context.temp_allocator)
				for _ in 0 ..< cnt {
					append(&list, lf(uint(rng_next(&rng) % u64(n + 3)), tag_color(int(rng_next(&rng) % 50))))
				}
				testing.expect_value(t, store_set_line_formats(&s, m.names[oi], list[:], n), Error.None)
				clear(&m.fmts[oi])
				for f in list {
					if f.pos <= n {
						append(&m.fmts[oi], f)
					}
				}
				m.has_f[oi] = true
				m.rev += 1
			case 3:
				if rng_next(&rng) % 2 == 0 {
					testing.expect_value(t, store_clear_marks(&s, m.names[oi]), Error.None)
					if m.has_m[oi] {
						m.rev += 1
					}
					m.has_m[oi] = false
					clear(&m.marks[oi])
				} else {
					testing.expect_value(t, store_clear_line_formats(&s, m.names[oi]), Error.None)
					if m.has_f[oi] {
						m.rev += 1
					}
					m.has_f[oi] = false
					clear(&m.fmts[oi])
				}
			case:
				bounds := char_boundaries(document.document_text(&doc))
				x := bounds[rng_next(&rng) % u64(len(bounds))]
				y := bounds[rng_next(&rng) % u64(len(bounds))]
				if x > y {
					x, y = y, x
				}
				ins := inserts[rng_next(&rng) % u64(len(inserts))]
				edit := document.Edit{x, y, ins}
				applied, derr := document.document_apply_edit(&doc, edit)
				testing.expectf(t, applied && derr == .None, "step %d: boundary edit [%d,%d) %q rejected", step, x, y, ins)
				if applied {
					testing.expect_value(t, store_map_through_edit(&s, edit), Error.None)
					model_map_edit(&m, x, y, ins)
				}
			}
			testing.expectf(t, document.document_text(&doc) == m.text, "step %d: document text diverged", step)
			expect_matches_model(t, &s, &m, step)

			// Mapped, valid marks stay within the document (conditional guarantee).
			for mm in model_all_marks(&m) {
				testing.expectf(t, mm.to <= document.document_len(&doc), "step %d: mark %v beyond document", step, mm)
			}

			// Traversal order equals the model concatenation, original index within an owner.
			want := model_all_marks(&m)
			got := all_marks_ordered(&s)
			testing.expectf(t, len(got) == len(want), "step %d: traversal count", step)
			if len(got) == len(want) {
				for j in 0 ..< len(got) {
					testing.expectf(t, got[j] == want[j], "step %d: ordinal %d", step, j)
				}
			}

			// Indexed queries against a naive filter of the model list.
			gen := u64(step)
			testing.expect_value(t, index_prepare(&idx, &s, &doc, gen), Error.None)
			dl := document.document_len(&doc)
			for _ in 0 ..< 4 {
				lo := uint(rng_next(&rng) % u64(dl + 3))
				hi := uint(rng_next(&rng) % u64(dl + 3))
				testing.expect_value(t, index_query_spans(&idx, &s, &doc, gen, lo, hi, &scratch), Error.None)
				l, h := min(lo, dl), min(hi, dl)
				k := 0
				for wm, ord in want {
					if l < h && wm.from < wm.to && wm.from < h && wm.to > l {
						testing.expectf(t, k < len(scratch) && scratch[k] == uint(ord), "step %d [%d,%d): missing ordinal %d", step, lo, hi, ord)
						k += 1
					}
				}
				testing.expectf(t, k == len(scratch), "step %d [%d,%d): %d hits, want %d", step, lo, hi, len(scratch), k)
			}

			// Resolution: owner order, then list order; lines from a plain LF count.
			res, rerr := store_resolve_line_formats(&s, &doc, a)
			testing.expect_value(t, rerr, Error.None)
			k := 0
			for i in 0 ..< 3 {
				for f in m.fmts[i] {
					if k < len(res.rows) {
						testing.expectf(t, res.rows[k].line == model_line(m.text, f.pos), "step %d: format line %d vs %d", step, res.rows[k].line, model_line(m.text, f.pos))
						testing.expect(t, res.rows[k].style.color == f.style.color, "format style order")
					}
					k += 1
				}
			}
			testing.expectf(t, k == len(res.rows), "step %d: %d resolved rows, want %d", step, len(res.rows), k)
			resolved_destroy(&res)
		}
		delete(scratch)
		index_destroy(&idx)
		store_destroy(&s)
		document.document_destroy(&doc)
	}
}

// ---------------------------------------------------------------------------
// Boundaries

@(test)
test_boundary_revision_at_maximum :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)
	empty := store_new(t, a)
	defer store_destroy(&empty)

	_ = store_set_marks(&s, "o", []Mark{mk(1, 3, RED)}, 10)
	_ = store_set_line_formats(&s, "o", []Line_Format{lf(2, RED)}, 10)
	s.revision = max(u64)
	empty.revision = max(u64)

	testing.expect_value(t, store_set_marks(&s, "o", []Mark{mk(5, 6)}, 10), Error.Overflow)
	testing.expect_value(t, store_set_marks(&s, "new", []Mark{}, 10), Error.Overflow)
	testing.expect_value(t, store_set_line_formats(&s, "o", []Line_Format{}, 10), Error.Overflow)
	testing.expect_value(t, store_clear_marks(&s, "o"), Error.Overflow)
	testing.expect_value(t, store_clear_line_formats(&s, "o"), Error.Overflow)
	testing.expect_value(t, store_map_through_edit(&s, Edit{0, 0, "x"}), Error.Overflow)
	testing.expect_value(t, s.revision, max(u64))
	testing.expect(t, !store_has_marks_owner(&s, "new"), "failed set creates no owner")
	expect_marks(t, &s, "o", []Mark{mk(1, 3, RED)})
	fs, _ := store_owner_formats(&s, "o")
	testing.expect(t, len(fs) == 1 && fs[0].pos == 2, "formats untouched")

	// Operations that need no increment are fine at the maximum.
	testing.expect_value(t, store_clear_marks(&s, "absent"), Error.None)
	testing.expect_value(t, store_clear_line_formats(&s, "absent"), Error.None)
	testing.expect_value(t, store_map_through_edit(&empty, Edit{0, 0, "x"}), Error.None)
	testing.expect_value(t, empty.revision, max(u64))

	// One below the maximum succeeds exactly once.
	s.revision = max(u64) - 1
	testing.expect_value(t, store_set_marks(&s, "o", []Mark{mk(0, 1)}, 10), Error.None)
	testing.expect_value(t, s.revision, max(u64))
	testing.expect_value(t, store_set_marks(&s, "o", []Mark{mk(0, 2)}, 10), Error.Overflow)
	expect_marks(t, &s, "o", []Mark{mk(0, 1)})
}

@(test)
test_boundary_offset_overflow_leaves_every_owner_unchanged :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)
	big := max(uint)

	_ = store_set_marks(&s, "a", []Mark{mk(1, 2, RED)}, 10)
	_ = store_set_marks(&s, "z", []Mark{mk(big - 2, big - 1, RED)}, big) // stale-looking, near the top
	_ = store_set_line_formats(&s, "a", []Line_Format{lf(big - 1, BLUE)}, big)
	rev := s.revision

	// Shifting positions near the top by 6 bytes overflows; nothing may move.
	testing.expect_value(t, store_map_through_edit(&s, Edit{0, 0, "abcdef"}), Error.Overflow)
	testing.expect_value(t, s.revision, rev)
	expect_marks(t, &s, "a", []Mark{mk(1, 2, RED)})
	expect_marks(t, &s, "z", []Mark{mk(big - 2, big - 1, RED)})
	_, f, _ := store_line_format_at(&s, 0)
	testing.expect_value(t, f.pos, big - 1)

	// A shrinking edit near zero is arithmetic-safe even with stale high offsets.
	testing.expect_value(t, store_map_through_edit(&s, Edit{0, 1, ""}), Error.None)
	testing.expect_value(t, s.revision, rev + 1)
	expect_marks(t, &s, "a", []Mark{mk(0, 1, RED)})
	expect_marks(t, &s, "z", []Mark{mk(big - 3, big - 2, RED)})
}

@(test)
test_boundary_document_length_filters :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)

	input := []Mark{mk(5, 5), mk(0, 0), mk(5, 6), mk(6, 6), mk(6, 7), mk(4, 3), mk(0, 5)}
	testing.expect_value(t, store_set_marks(&s, "o", input, 5), Error.None)
	// Zero-length marks at EOF and at 0 survive; past-EOF and reversed ones do not.
	expect_marks(t, &s, "o", []Mark{mk(5, 5), mk(0, 0), mk(0, 5)})

	fs := []Line_Format{lf(5), lf(6), lf(0), lf(max(uint))}
	testing.expect_value(t, store_set_line_formats(&s, "o", fs, 5), Error.None)
	got, _ := store_owner_formats(&s, "o")
	testing.expect(t, len(got) == 2 && got[0].pos == 5 && got[1].pos == 0, "pos <= doc_len kept, order stable")

	// doc_len 0: only zero positions survive.
	testing.expect_value(t, store_set_marks(&s, "o", input, 0), Error.None)
	expect_marks(t, &s, "o", []Mark{mk(0, 0)})
}

@(test)
test_boundary_owner_order_is_byte_order :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)

	owners := [?]string{"z", "é", "ab", "a\x00", "a", "B", ""}
	want := [?]string{"", "B", "a", "a\x00", "ab", "z", "é"}
	for o, i in owners {
		testing.expect_value(t, store_set_marks(&s, o, []Mark{mk(uint(i), uint(i) + 1)}, 100), Error.None)
	}
	it := store_marks_iter(&s)
	i := 0
	for {
		owner, _, ok := mark_iter_next(&it)
		if !ok {
			break
		}
		testing.expectf(t, i < len(want) && owner == want[i], "position %d: owner %q", i, owner)
		i += 1
	}
	testing.expect_value(t, i, len(want))
	// The empty owner is a real, distinct key.
	testing.expect(t, store_has_marks_owner(&s, ""), "empty owner present")
	testing.expect_value(t, store_clear_marks(&s, ""), Error.None)
	testing.expect(t, !store_has_marks_owner(&s, ""), "empty owner cleared")
	testing.expect(t, store_has_marks_owner(&s, "a"), "prefix owner untouched")
}

@(test)
test_boundary_conflicting_owners_and_duplicates_all_apply :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)
	// Same range, different owners and a duplicate inside one owner.
	_ = store_set_marks(&s, "z", []Mark{mk(1, 4, RED)}, 10)
	_ = store_set_marks(&s, "a", []Mark{mk(1, 4, BLUE), mk(1, 4, BLUE)}, 10)
	all := all_marks_ordered(&s)
	testing.expect_value(t, len(all), 3)
	testing.expect(t, all[0].style.color == Maybe(Rgba)(BLUE) && all[1].style.color == Maybe(Rgba)(BLUE), "owner a first, duplicates kept")
	testing.expect(t, all[2].style.color == Maybe(Rgba)(RED), "owner z last: its color wins when applied in order")

	// Applying in traversal order, later present fields win (rich/plain mark priority).
	c := Rgba{0, 0, 0, 1}
	for m in all {
		c = resolve_plain_color(c, nil, nil, m.style.color)
	}
	testing.expect(t, c == RED, "last owner wins")

	// Clearing one owner leaves the other independent.
	testing.expect_value(t, store_clear_marks(&s, "z"), Error.None)
	testing.expect_value(t, store_mark_count(&s), uint(2))
}

// ---------------------------------------------------------------------------
// Allocation

@(test)
test_alloc_clear_map_and_reads_never_allocate :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, base)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_marks(&s, "a", []Mark{mk(0, 4, RED), mk(2, 6, BLUE)}, 10)
	_ = store_set_marks(&s, "b", []Mark{mk(1, 2, RED)}, 10)
	_ = store_set_line_formats(&s, "a", []Line_Format{lf(3, RED)}, 10)

	arm(&fa, 1) // any allocating call fails
	testing.expect_value(t, store_map_through_edit(&s, Edit{1, 3, "é"}), Error.None)
	it := store_marks_iter(&s)
	n := 0
	for {
		_, _, ok := mark_iter_next(&it)
		if !ok {
			break
		}
		n += 1
	}
	testing.expect(t, n >= 1, "iterated")
	_, _, ok := store_mark_at(&s, 0)
	testing.expect(t, ok, "ordinal access")
	_, _ = store_owner_marks(&s, "a")
	testing.expect_value(t, store_clear_marks(&s, "b"), Error.None)
	testing.expect_value(t, store_clear_line_formats(&s, "a"), Error.None)
	testing.expect_value(t, store_clear_marks(&s, "missing"), Error.None)
	testing.expectf(t, fa.calls == 0 && !fa.failed, "%d allocating calls in map/clear/read paths", fa.calls)
}

@(test)
test_alloc_replace_formats_aliasing_own_storage_sweep :: proc(t: ^testing.T) {
	for n in 1 ..< 40 {
		tr: mem.Tracking_Allocator
		base := begin_track(&tr)
		fa: Fail_Alloc
		a := fail_alloc_make(&fa, base)
		s: Decor_Store
		_ = store_init(&s, a)
		fmts := []Line_Format {
			Line_Format{pos = 1, style = Line_Format_Style{gutter_marker = Gutter_Marker{"mark-one", RED}}},
			Line_Format{pos = 2, style = Line_Format_Style{gutter_marker = Gutter_Marker{"", BLUE}}},
		}
		_ = store_set_line_formats(&s, "own", fmts, 10)
		rev := s.revision

		// Replace using the entry's own key and its own borrowed formats as input.
		borrowed, _ := store_owner_formats(&s, "own")
		key := string(s.formats[0].key)
		arm(&fa, n)
		err := store_set_line_formats(&s, key, borrowed, 10)
		failed := fa.failed
		arm(&fa, 0)
		got, _ := store_owner_formats(&s, "own")
		if failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect_value(t, s.revision, rev)
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, s.revision, rev + 1)
		}
		// Either way the content is the original, with intact marker text.
		testing.expect_value(t, len(got), 2)
		if len(got) == 2 {
			m0, has0 := got[0].style.gutter_marker.?
			m1, has1 := got[1].style.gutter_marker.?
			testing.expect(t, has0 && m0.text == "mark-one" && m0.color == RED, "first marker intact")
			testing.expect(t, has1 && m1.text == "" && m1.color == BLUE, "explicit empty marker is present")
		}
		store_destroy(&s)
		end_track(t, &tr)
		if !failed {
			break
		}
	}
}

@(test)
test_alloc_warm_palette_and_math_do_not_allocate :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	p: Palette
	testing.expect_value(t, palette_init(&p, a), Error.None)
	defer palette_destroy(&p)
	tags := [?]string{hl.TAG_KEYWORD, hl.TAG_STRING, hl.TAG_JSON_NULL, "unknown-tag", ""}
	before := tr.total_allocation_count
	acc := f32(0)
	for _ in 0 ..< 2000 {
		for tag in tags {
			c := palette_syntax_ink(&p, tag, p.text)
			acc += c[0] + relative_luminance(c) + contrast_ratio(c, p.background)
			acc += mix_oklab(c, p.selection, 0.5)[1]
		}
	}
	testing.expect(t, acc > 0, "values were computed")
	testing.expect_value(t, tr.total_allocation_count, before)
}

// ---------------------------------------------------------------------------
// Integration: highlight tags, palette overrides, precedence, document lines

@(test)
test_integration_highlight_tags_and_syntax_override_policy :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	p: Palette
	_ = palette_init(&p, a)
	defer palette_destroy(&p)

	tags := [?]string {
		hl.TAG_COMMENT, hl.TAG_STRING, hl.TAG_NUMBER, hl.TAG_KEYWORD, hl.TAG_TYPE, hl.TAG_FUNCTION,
		hl.TAG_VARIABLE, hl.TAG_META, hl.TAG_PUNCTUATION, hl.TAG_OPERATOR, hl.TAG_HEADING,
		hl.TAG_JSON_PUNCT, hl.TAG_JSON_KEY, hl.TAG_JSON_STRING, hl.TAG_JSON_BOOL,
		hl.TAG_JSON_NULL, hl.TAG_JSON_NUMBER, hl.TAG_JSON_INVALID,
	}
	base := Rgba{0.25, 0.5, 0.75, 1}
	for tag in tags {
		want, known := default_token_color(tag)
		testing.expectf(t, known, "tag %q has a baseline default", tag)
		testing.expect(t, palette_syntax_ink(&p, tag, base) == want, "palette agrees with the static default")
	}
	testing.expect(t, palette_syntax_ink(&p, "Keyword", base) == base, "tag lookup is case sensitive")
	testing.expect(t, palette_syntax_ink(&p, "", base) == base, "empty tag is unknown")

	// Metalview's white-background keyword is a caller override; no hidden policy change.
	px := Rgba{f32(0x71) / 255, f32(0x31) / 255, f32(0xA1) / 255, 1}
	testing.expect_value(t, palette_set_token(&p, hl.TAG_KEYWORD, px), Error.None)
	c, ok := palette_token_color(&p, hl.TAG_KEYWORD)
	testing.expect(t, ok && c == px, "override returns the metalview color")
	other, _ := default_token_color(hl.TAG_STRING)
	got, _ := palette_token_color(&p, hl.TAG_STRING)
	testing.expect(t, got == other, "other tags are independent of the override")
	testing.expect(t, palette_remove_token(&p, hl.TAG_KEYWORD), "explicit removal")
	testing.expect(t, palette_syntax_ink(&p, hl.TAG_KEYWORD, base) == base, "removed tag keeps the base ink")
	// The static defaults are unaffected by palette edits.
	kw, _ := default_token_color(hl.TAG_KEYWORD)
	testing.expect(t, approx(kw[0], 129.0 / 255.0, 1e-6), "static default stays #81A1C1")
}

@(test)
test_integration_syntax_line_marks_resolve_in_priority_order :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "ab\n猫🙂 x\nlast", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	p: Palette
	_ = palette_init(&p, a)
	defer palette_destroy(&p)

	// Line 1 starts at byte 3. A line-relative token [0,3) covers 猫.
	rng := document.document_line_range(&doc, 1)
	af, at, ok := line_token_range(rng.from, 0, 3)
	testing.expect(t, ok && af == 3 && at == 6, "line token to absolute bytes")
	_, _, bad := line_token_range(max(uint) - 1, 0, 3)
	testing.expect(t, !bad, "checked addition")

	n := document.document_len(&doc)
	_ = store_set_marks(&s, "sel", []Mark{mk(af, at, GREEN)}, n)
	_ = store_set_line_formats(&s, "line", []Line_Format{lf(rng.from, BLUE), lf(rng.from)}, n)

	res, err := store_resolve_line_formats(&s, &doc, a)
	testing.expect_value(t, err, Error.None)
	defer resolved_destroy(&res)
	testing.expect_value(t, len(res.rows), 2)
	testing.expect_value(t, res.rows[0].line, uint(1))
	testing.expect_value(t, res.rows[1].line, uint(1))

	// The caller applies the first whole format on the line; the second never fills in.
	first := res.rows[0].style
	syntax := palette_syntax_ink(&p, hl.TAG_STRING, p.text)
	c0 := resolve_plain_color(p.text, syntax, first.color, nil)
	testing.expect(t, c0 == BLUE, "line color over syntax")
	_, mark, _ := store_mark_at(&s, 0)
	c1 := resolve_plain_color(p.text, syntax, first.color, mark.style.color)
	testing.expect(t, c1 == GREEN, "mark over line over syntax")
	// Absence everywhere falls back to the required default.
	testing.expect(t, resolve_plain_color(p.text, nil, nil, nil) == p.text, "default last")

	// Rich chain: block text sits between syntax and inline.
	r := resolve_rich_color(p.text, syntax, RED, nil, nil, nil)
	testing.expect(t, r == RED, "block text over syntax")
	r = resolve_rich_color(p.text, syntax, RED, BLUE, nil, nil)
	testing.expect(t, r == BLUE, "inline over block text")
}

@(test)
test_integration_stale_range_after_reset_without_mapping :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "0123456789\nabc", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_marks(&s, "o", []Mark{mk(8, 12, RED), mk(2, 4, BLUE)}, document.document_len(&doc))
	_ = store_set_line_formats(&s, "o", []Line_Format{lf(13), lf(1)}, document.document_len(&doc))

	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	out := make([dynamic]uint, 0, 4, a)
	defer delete(out)
	_ = index_prepare(&idx, &s, &doc, 1)

	// Reset to a shorter document with the same store revision: the generation moves.
	short := doc_new(t, "01\nab", a)
	defer document.document_destroy(&short)
	testing.expect_value(t, index_query_spans(&idx, &s, &short, 1, 0, 5, &out), Error.Stale) // other document
	testing.expect_value(t, index_query_spans(&idx, &s, &doc, 2, 0, 14, &out), Error.Stale) // bumped generation
	testing.expect_value(t, index_prepare(&idx, &s, &short, 2), Error.None)
	// Marks stay raw (stale), the query clips to [0,5): only [2,4) is covered.
	testing.expect_value(t, index_query_spans(&idx, &s, &short, 2, 0, 100, &out), Error.None)
	testing.expect_value(t, len(out), 1)
	if len(out) == 1 {
		testing.expect_value(t, out[0], uint(1)) // ordinal of mk(2,4): list index 1
	}
	// Stored entries were not revalidated or modified.
	expect_marks(t, &s, "o", []Mark{mk(8, 12, RED), mk(2, 4, BLUE)})

	// Full resolution clamps the stale format at EOF onto the last line.
	res, err := store_resolve_line_formats(&s, &short, a)
	testing.expect_value(t, err, Error.None)
	defer resolved_destroy(&res)
	testing.expect_value(t, len(res.rows), 2)
	testing.expect_value(t, res.rows[0].line, uint(1)) // pos 13 clamps to EOF (line 1)
	testing.expect_value(t, res.rows[1].line, uint(0)) // pos 1
}
