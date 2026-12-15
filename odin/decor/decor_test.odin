#+test
package decor

import "core:mem"
import "core:slice"
import "core:testing"
import "../document"

// ---------------------------------------------------------------------------
// Rust fixtures and mapping

@(test)
test_rust_fixture_delete_collapses :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)

	testing.expect_value(t, store_set_marks(&s, "test", []Mark{mk(2, 5, RED)}, 10), Error.None)
	testing.expect_value(t, store_map_through_edit(&s, Edit{1, 6, ""}), Error.None)
	testing.expect_value(t, store_mark_count(&s), uint(0))
	testing.expect(t, store_has_marks_owner(&s, "test"), "owner key stays when mapping drops everything")
	testing.expect_value(t, s.revision, u64(2))
}

// "a猫🙂\n" has bytes a=[0,1) 猫=[1,4) 🙂=[4,8) LF=[8,9).
MULTI :: "a猫🙂\nb"

@(test)
test_mapping_multibyte_through_real_document :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	Case :: struct {
		edit:      Edit,
		want_from: uint,
		want_to:   uint,
		text:      string,
	}
	cases := [?]Case {
		{Edit{1, 1, "🙂"}, 5, 8, "a🙂猫🙂\nb"}, // insertion at the start: After moves the start
		{Edit{4, 4, "🙂"}, 1, 4, "a猫🙂🙂\nb"}, // insertion at the end: Before keeps the end
		{Edit{1, 4, "é"}, 1, 3, "aé🙂\nb"}, // replacement endpoints map to f and f+k
	}
	for c in cases {
		doc := doc_new(t, MULTI, a)
		defer document.document_destroy(&doc)
		s := store_new(t, a)
		defer store_destroy(&s)
		testing.expect_value(t, store_set_marks(&s, "o", []Mark{mk(1, 4, RED)}, document.document_len(&doc)), Error.None)
		applied, derr := document.document_apply_edit(&doc, c.edit)
		testing.expect(t, applied && derr == .None, "edit accepted")
		testing.expect_value(t, store_map_through_edit(&s, c.edit), Error.None)
		testing.expect_value(t, document.document_text(&doc), c.text)
		expect_marks(t, &s, "o", []Mark{mk(c.want_from, c.want_to, RED)})
	}
}

@(test)
test_rejected_split_scalar_edit_is_not_mapped :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, MULTI, a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_marks(&s, "o", []Mark{mk(1, 4, RED)}, 9)
	rev := s.revision

	// Byte 2 is inside the 3-byte scalar: the document rejects, the caller does not map.
	applied, _ := document.document_apply_edit(&doc, Edit{2, 3, "x"})
	testing.expect(t, !applied, "split-scalar edit rejected")
	testing.expect_value(t, s.revision, rev)
	expect_marks(t, &s, "o", []Mark{mk(1, 4, RED)})
}

@(test)
test_interior_anchors_and_reversed_endpoints :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)

	// Edit [2,6) -> "z": interior start maps After to 3, interior end maps Before to 2.
	_ = store_set_marks(&s, "plain", []Mark{mk(3, 5, RED)}, 10)
	_ = store_set_marks(&s, "wide", []Mark{Mark{3, 5, Mark_Style{min_width = f32(4)}}}, 10)
	testing.expect_value(t, store_map_through_edit(&s, Edit{2, 6, "z"}), Error.None)
	expect_marks(t, &s, "plain", []Mark{})
	// Reversed mapped endpoints with a present width emit [a, max(a,b)).
	expect_marks(t, &s, "wide", []Mark{Mark{3, 3, Mark_Style{min_width = f32(4)}}})

	// Pure insertion at 5 over [5,5): start After, end Before -> reversed, dropped without width.
	s2 := store_new(t, a)
	defer store_destroy(&s2)
	_ = store_set_marks(&s2, "o", []Mark{mk(5, 5), mk(2, 5), mk(5, 8)}, 10)
	testing.expect_value(t, store_map_through_edit(&s2, Edit{5, 5, "xy"}), Error.None)
	expect_marks(t, &s2, "o", []Mark{mk(2, 5), mk(7, 10)})
}

@(test)
test_empty_edit_and_unordered_edit :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_marks(&s, "o", []Mark{mk(2, 5, RED)}, 10)
	rev := s.revision
	// Empty edit: bumps the revision (a table has a key) and keeps the mark.
	testing.expect_value(t, store_map_through_edit(&s, Edit{3, 3, ""}), Error.None)
	expect_marks(t, &s, "o", []Mark{mk(2, 5, RED)})
	testing.expect_value(t, s.revision, rev + 1)
	// Unordered edit: error, nothing changes.
	testing.expect_value(t, store_map_through_edit(&s, Edit{5, 3, ""}), Error.Invalid_Edit)
	testing.expect_value(t, s.revision, rev + 1)
}

@(test)
test_line_anchor_drop_and_survivor_bias :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "ab\ncd\nef\n", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_line_formats(&s, "o", []Line_Format{lf(1, RED), lf(3, GREEN), lf(6, BLUE), lf(9)}, 9)
	// Replace [1,6) with "Q": anchor 1 stays, 3 is strictly inside (dropped), 6 -> f+k = 2, 9 -> 5.
	testing.expect_value(t, store_map_through_edit(&s, Edit{1, 6, "Q"}), Error.None)
	_, f0, _ := store_line_format_at(&s, 0)
	_, f1, _ := store_line_format_at(&s, 1)
	_, f2, _ := store_line_format_at(&s, 2)
	testing.expect_value(t, store_line_format_count(&s), uint(3))
	testing.expect_value(t, f0.pos, uint(1))
	testing.expect_value(t, f1.pos, uint(2))
	testing.expect_value(t, f2.pos, uint(5))
	testing.expect(t, f1.style.color == Maybe(Rgba)(BLUE), "survivor keeps its style")
}

// ---------------------------------------------------------------------------
// Order, filtering, revision

@(test)
test_set_filter_order_and_revision :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)
	testing.expect_value(t, s.revision, u64(0))
	testing.expect_value(t, store_owner_count_marks(&s), 0)

	// Stable filter by from <= to <= doc_len; duplicates and zero-length marks stay.
	in_marks := []Mark{mk(6, 9, RED), mk(5, 2), mk(0, 11), mk(4, 4), mk(6, 9, RED), mk(0, 10)}
	testing.expect_value(t, store_set_marks(&s, "z", in_marks, 10), Error.None)
	expect_marks(t, &s, "z", []Mark{mk(6, 9, RED), mk(4, 4), mk(6, 9, RED), mk(0, 10)})
	testing.expect_value(t, s.revision, u64(1))
	// Identical set still increments.
	testing.expect_value(t, store_set_marks(&s, "z", in_marks, 10), Error.None)
	testing.expect_value(t, s.revision, u64(2))
	// An all-filtered set keeps the (empty) key.
	testing.expect_value(t, store_set_marks(&s, "a", []Mark{mk(9, 1)}, 10), Error.None)
	testing.expect(t, store_has_marks_owner(&s, "a"), "empty owner kept")
	testing.expect_value(t, s.revision, u64(3))

	// Insert z first then a: iteration is owner bytes ascending, then list index.
	_ = store_set_marks(&s, "a", []Mark{mk(8, 9, BLUE), mk(1, 7)}, 10)
	_ = store_set_marks(&s, "ab", []Mark{mk(3, 4)}, 10)
	got := all_marks_ordered(&s)
	want := []Mark{mk(8, 9, BLUE), mk(1, 7), mk(3, 4), mk(6, 9, RED), mk(4, 4), mk(6, 9, RED), mk(0, 10)}
	testing.expect(t, slice.equal(got, want), "all marks: a, ab, z; original list order inside an owner")

	// Clear: absent is a no-op, present increments once, other family is independent.
	rev := s.revision
	testing.expect_value(t, store_clear_marks(&s, "nope"), Error.None)
	testing.expect_value(t, s.revision, rev)
	testing.expect_value(t, store_clear_line_formats(&s, "a"), Error.None)
	testing.expect_value(t, s.revision, rev)
	_ = store_set_line_formats(&s, "a", []Line_Format{lf(1)}, 10)
	testing.expect_value(t, store_clear_marks(&s, "a"), Error.None)
	testing.expect(t, store_has_formats_owner(&s, "a"), "clearing marks leaves the same-key formats")
	testing.expect_value(t, s.revision, rev + 2)
}

@(test)
test_map_noop_and_overflow_rollback :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)
	testing.expect_value(t, store_map_through_edit(&s, Edit{0, 0, "x"}), Error.None)
	testing.expect_value(t, s.revision, u64(0))

	// Empty list still counts as a key.
	_ = store_set_marks(&s, "o", nil, 5)
	testing.expect_value(t, store_map_through_edit(&s, Edit{0, 0, "x"}), Error.None)
	testing.expect_value(t, s.revision, u64(2))

	// Revision at maximum: every required increment is rejected before mutation.
	s.revision = max(u64)
	testing.expect_value(t, store_set_marks(&s, "o", []Mark{mk(0, 1)}, 5), Error.Overflow)
	testing.expect_value(t, store_set_line_formats(&s, "o", nil, 5), Error.Overflow)
	testing.expect_value(t, store_clear_marks(&s, "o"), Error.Overflow)
	testing.expect_value(t, store_map_through_edit(&s, Edit{0, 0, "x"}), Error.Overflow)
	testing.expect(t, store_has_marks_owner(&s, "o"), "owner survives rejected clear")
	testing.expect_value(t, store_clear_marks(&s, "missing"), Error.None) // no increment needed

	// Offset overflow in a stale entry rolls the whole map back.
	s.revision = 0
	big := max(uint) - 1
	clear(&s.marks[0].marks)
	append(&s.marks[0].marks, mk(1, 2, RED), Mark{big, big, Mark_Style{min_width = f32(1)}})
	testing.expect_value(t, store_map_through_edit(&s, Edit{0, 0, "xyz"}), Error.Overflow)
	expect_marks(t, &s, "o", []Mark{mk(1, 2, RED), Mark{big, big, Mark_Style{min_width = f32(1)}}})
	testing.expect_value(t, s.revision, u64(0))
}

// ---------------------------------------------------------------------------
// Resolution

@(test)
test_resolve_formats_lines_order_and_eof :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "ab\ncd\n", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_line_formats(&s, "b", []Line_Format{lf(3, BLUE), lf(0, BLUE)}, 6)
	_ = store_set_line_formats(&s, "a", []Line_Format{lf(6, RED), lf(2, RED), lf(2, GREEN), lf(7)}, 6)

	r, err := store_resolve_line_formats(&s, &doc, a)
	testing.expect_value(t, err, Error.None)
	defer resolved_destroy(&r)
	// a: pos 6 (trailing empty line 2), pos 2 (the LF belongs to line 0) twice, then b: 3 -> 1, 0 -> 0.
	lines := [?]uint{2, 0, 0, 1, 0}
	testing.expect_value(t, len(r.rows), len(lines))
	for i in 0 ..< min(len(r.rows), len(lines)) {
		testing.expect_value(t, r.rows[i].line, lines[i])
	}
	testing.expect(t, r.rows[1].style.color == Maybe(Rgba)(RED) && r.rows[2].style.color == Maybe(Rgba)(GREEN), "duplicates keep list order")
}

@(test)
test_resolve_stale_offsets_and_crlf :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_line_formats(&s, "o", []Line_Format{lf(2), lf(3), lf(8)}, 9)

	// Shrink the document without mapping: raw offsets stay, resolution clamps to EOF.
	short := doc_new(t, "a", a)
	defer document.document_destroy(&short)
	r1, e1 := store_resolve_line_formats(&s, &short, a)
	testing.expect_value(t, e1, Error.None)
	defer resolved_destroy(&r1)
	for row in r1.rows {
		testing.expect_value(t, row.line, uint(0))
	}
	_, f, _ := store_line_format_at(&s, 2)
	testing.expect_value(t, f.pos, uint(8)) // raw entry preserved

	// CRLF: the CR stays in line 0, the LF at byte 2 belongs to line 0, byte 3 starts line 1.
	crlf := doc_new(t, "a\r\nb", a)
	defer document.document_destroy(&crlf)
	r2, e2 := store_resolve_line_formats(&s, &crlf, a)
	testing.expect_value(t, e2, Error.None)
	defer resolved_destroy(&r2)
	testing.expect_value(t, r2.rows[0].line, uint(0))
	testing.expect_value(t, r2.rows[1].line, uint(1))
	testing.expect_value(t, r2.rows[2].line, uint(1)) // clamped to EOF (4)
}

@(test)
test_resolved_markers_survive_clear_and_source_mutation :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "x\ny", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)

	src := []u8{'h', 'e', 'l', 'l', 'o'}
	f := Line_Format{0, Line_Format_Style{gutter_marker = Gutter_Marker{string(src), RED}}}
	f2 := Line_Format{2, Line_Format_Style{gutter_marker = Gutter_Marker{"", BLUE}}}
	testing.expect_value(t, store_set_line_formats(&s, "o", []Line_Format{f, f2}, 3), Error.None)
	src[0] = 'J' // the store copied the bytes
	r, err := store_resolve_line_formats(&s, &doc, a)
	testing.expect_value(t, err, Error.None)
	defer resolved_destroy(&r)
	_ = store_clear_line_formats(&s, "o")
	gm0, ok0 := r.rows[0].style.gutter_marker.?
	gm1, ok1 := r.rows[1].style.gutter_marker.?
	testing.expect(t, ok0 && gm0.text == "hello", "marker independent of source and store")
	testing.expect(t, ok1 && gm1.text == "" && gm1.color == BLUE, "explicit empty marker differs from absence")
}

// ---------------------------------------------------------------------------
// Ownership: aliasing, clone, destroy, OOM

@(test)
test_alias_safe_replace_and_clone :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)

	_ = store_set_marks(&s, "owner", []Mark{mk(1, 3, RED), mk(5, 7)}, 10)
	// Replace using borrowed views of the entry being replaced: key and list.
	view := marks_of(&s, "owner")
	key, _, _ := store_mark_at(&s, 0)
	testing.expect_value(t, store_set_marks(&s, key, view, 10), Error.None)
	expect_marks(t, &s, "owner", []Mark{mk(1, 3, RED), mk(5, 7)})
	// A substring of the key is a different owner and must not corrupt it.
	key2, _, _ := store_mark_at(&s, 0)
	testing.expect_value(t, store_set_marks(&s, key2[1:4], marks_of(&s, "owner")[:1], 10), Error.None)
	expect_marks(t, &s, "wne", []Mark{mk(1, 3, RED)})
	expect_marks(t, &s, "owner", []Mark{mk(1, 3, RED), mk(5, 7)})

	// Marker strings aliasing the stored blob.
	_ = store_set_line_formats(&s, "f", []Line_Format{Line_Format{0, Line_Format_Style{gutter_marker = Gutter_Marker{"marker", RED}}}}, 5)
	_, stored, _ := store_line_format_at(&s, 0)
	gm := stored.style.gutter_marker.?
	sub := Line_Format{1, Line_Format_Style{gutter_marker = Gutter_Marker{gm.text[2:5], BLUE}}}
	testing.expect_value(t, store_set_line_formats(&s, "f", []Line_Format{sub}, 5), Error.None)
	_, after, _ := store_line_format_at(&s, 0)
	testing.expect_value(t, after.style.gutter_marker.?.text, "rke")

	// Clone, then destroy the original: the clone is independent.
	c: Decor_Store
	testing.expect_value(t, store_clone(&c, &s, a), Error.None)
	defer store_destroy(&c)
	want_rev := s.revision
	store_destroy(&s)
	store_destroy(&s) // safe on a zeroed owner
	testing.expect_value(t, c.revision, want_rev)
	expect_marks(t, &c, "owner", []Mark{mk(1, 3, RED), mk(5, 7)})
	_, cf, _ := store_line_format_at(&c, 0)
	testing.expect_value(t, cf.style.gutter_marker.?.text, "rke")
	testing.expect(t, c.uid != 0, "clone has its own identity")
}

@(test)
test_oom_sweep_set_replace_clone_resolve :: proc(t: ^testing.T) {
	for step in 0 ..< 5 {
		for n in 1 ..< 200 {
			tr: mem.Tracking_Allocator
			base := begin_track(&tr)
			fa: Fail_Alloc
			a := fail_alloc_make(&fa, base)
			doc := doc_new(t, "ab\ncd", base)

			s: Decor_Store
			_ = store_init(&s, a)
			_ = store_set_marks(&s, "keep", []Mark{mk(0, 2, RED)}, 5)
			_ = store_set_line_formats(&s, "keep", []Line_Format{Line_Format{1, Line_Format_Style{gutter_marker = Gutter_Marker{"m", RED}}}}, 5)
			rev := s.revision
			old_view := marks_of(&s, "keep")

			arm(&fa, n)
			err: Error
			out: Decor_Store
			res: Resolved_Lines
			switch step {
			case 0:
				err = store_set_marks(&s, "new-owner", []Mark{mk(0, 1), mk(1, 2)}, 5)
			case 1:
				err = store_set_marks(&s, "keep", []Mark{mk(1, 3)}, 5)
			case 2:
				err = store_set_line_formats(&s, "keep", []Line_Format{lf(0), lf(3)}, 5)
			case 3:
				err = store_clone(&out, &s, a)
			case 4:
				res, err = store_resolve_line_formats(&s, &doc, a)
			}
			failed := fa.failed
			arm(&fa, 0)
			if failed {
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect_value(t, s.revision, rev)
				testing.expect(t, raw_data(marks_of(&s, "keep")) == raw_data(old_view), "old borrow still valid")
				expect_marks(t, &s, "keep", []Mark{mk(0, 2, RED)})
				testing.expect(t, !out.ready, "failed clone leaves destination zeroed")
				testing.expect_value(t, len(res.rows), 0)
			} else {
				testing.expect_value(t, err, Error.None)
			}
			store_destroy(&out)
			resolved_destroy(&res)
			store_destroy(&s)
			document.document_destroy(&doc)
			end_track(t, &tr)
			if !failed {
				break
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Precedence

@(test)
test_precedence_all_presence_masks :: proc(t: ^testing.T) {
	base := Rgba{0.5, 0.5, 0.5, 1}
	vals := [5]Rgba{{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 0, 1}, {0, 1, 1, 1}}
	// Rich: syntax, block, inline, line, mark = bits 0..4 (increasing priority).
	for mask in 0 ..< 32 {
		slots: [5]Maybe(Rgba)
		want := base
		for i in 0 ..< 5 {
			if mask & (1 << uint(i)) != 0 {
				slots[i] = vals[i]
				want = vals[i]
			}
		}
		got := resolve_rich_color(base, slots[0], slots[1], slots[2], slots[3], slots[4])
		testing.expectf(t, got == want, "rich mask %d: got %v want %v", mask, got, want)
	}
	// Plain: syntax, line, mark = bits 0..2.
	for mask in 0 ..< 8 {
		slots: [3]Maybe(Rgba)
		want := base
		for i in 0 ..< 3 {
			if mask & (1 << uint(i)) != 0 {
				slots[i] = vals[i]
				want = vals[i]
			}
		}
		got := resolve_plain_color(base, slots[0], slots[1], slots[2])
		testing.expectf(t, got == want, "plain mask %d: got %v want %v", mask, got, want)
	}
	// Weight: line, mark. An explicit normal mark beats a bold line.
	bold := Font_Weight.Bold
	normal := Font_Weight.Normal
	testing.expect_value(t, resolve_plain_font_weight(bold, nil, nil), Font_Weight.Bold)
	testing.expect_value(t, resolve_plain_font_weight(normal, bold, nil), Font_Weight.Bold)
	testing.expect_value(t, resolve_plain_font_weight(bold, nil, normal), Font_Weight.Normal)
	testing.expect_value(t, resolve_plain_font_weight(bold, bold, normal), Font_Weight.Normal)
	testing.expect_value(t, resolve_plain_font_weight(normal, nil, bold), Font_Weight.Bold)
	// Transparent beats opaque: presence is independent of the value.
	clear_c := Rgba{0, 0, 0, 0}
	testing.expect_value(t, resolve_plain_color(base, RED, RED, clear_c), clear_c)
}

@(test)
test_combine_opacity :: proc(t: ^testing.T) {
	testing.expect_value(t, combine_opacity(-1, 2), f32(0))
	testing.expect_value(t, combine_opacity(2, 0.5), f32(0.5))
	testing.expect_value(t, combine_opacity(0.5, 0.5), f32(0.25))
	testing.expect_value(t, combine_opacity(0.3, 1), f32(0.3))
	// Not the same as scaling an existing alpha.
	testing.expect_value(t, rgba_mul_alpha(Rgba{1, 1, 1, 0.5}, 0.5)[3], f32(0.25))
	testing.expect_value(t, rgba_mul_alpha(Rgba{1, 1, 1, 0.5}, 4)[3], f32(1))
}

// ---------------------------------------------------------------------------
// Index

@(test)
test_index_matches_full_ordered_filter :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "0123456789abcdef0123456789abcdef", a) // 32 bytes
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)

	rng: u64 = 0x9E3779B97F4A7C15
	names := [?]string{"z", "a", "m", "ab"}
	for name in names {
		list := make([dynamic]Mark, 0, 12, context.temp_allocator)
		for _ in 0 ..< 12 {
			f := uint(rng_next(&rng) % 34)
			l := uint(rng_next(&rng) % 12)
			style := Mark_Style{}
			if rng_next(&rng) % 3 == 0 {
				style.min_width = f32(2)
			}
			append(&list, Mark{f, f + l, style}) // some exceed the doc and are filtered
		}
		_ = store_set_marks(&s, name, list[:], 40) // doc_len 40: marks past EOF stay (stale)
	}
	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	testing.expect_value(t, index_prepare(&idx, &s, &doc, 1), Error.None)
	all := all_marks_ordered(&s)
	scratch := make([dynamic]uint, 0, 4, a)
	defer delete(scratch)
	pts := make([dynamic]uint, 0, 4, a)
	defer delete(pts)
	n := uint(32)

	for _ in 0 ..< 400 {
		lo := uint(rng_next(&rng) % 40)
		hi := uint(rng_next(&rng) % 40)
		testing.expect_value(t, index_query_spans(&idx, &s, &doc, 1, lo, hi, &scratch), Error.None)
		want := make([dynamic]uint, 0, 8, context.temp_allocator)
		l, h := min(lo, n), min(hi, n)
		for m, i in all {
			if l < h && m.from < m.to && m.from < h && m.to > l {
				append(&want, uint(i))
			}
		}
		testing.expectf(t, slice.equal(scratch[:], want[:]), "window [%d,%d): got %v want %v", lo, hi, scratch[:], want[:])

		testing.expect_value(t, index_query_points(&idx, &s, &doc, 1, lo, hi, true, &pts), Error.None)
		pwant := make([dynamic]uint, 0, 8, context.temp_allocator)
		for m, i in all {
			_, wide := m.style.min_width.?
			if m.from != m.to || !wide {
				continue
			}
			in_window := l < h && m.from >= l && m.from < h
			at_eof := m.from == n && lo <= n && hi >= n
			if in_window || at_eof {
				append(&pwant, uint(i))
			}
		}
		testing.expectf(t, slice.equal(pts[:], pwant[:]), "points [%d,%d): got %v want %v", lo, hi, pts[:], pwant[:])
	}

	// Ordinal lookup returns the original entries in canonical order.
	for m, i in all {
		_, got, err := index_mark_at(&idx, &s, &doc, 1, uint(i))
		testing.expect_value(t, err, Error.None)
		testing.expect(t, got == m, "index_mark_at matches traversal")
	}
	_, _, oerr := index_mark_at(&idx, &s, &doc, 1, uint(len(all)))
	testing.expect_value(t, oerr, Error.Invalid_Argument)
}

@(test)
test_index_touching_nested_ties_and_stale_range :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "0123456789", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	// ordinals: a0=[0,4) a1=[4,8) (touching) a2=[0,10) (long, nested over all) a3=[2,3) a4=[2,3) dup
	_ = store_set_marks(&s, "a", []Mark{mk(0, 4), mk(4, 8), mk(0, 10), mk(2, 3), mk(2, 3)}, 10)
	_ = store_set_marks(&s, "b", []Mark{mk(12, 20), mk(8, 14)}, 20) // stale-looking tails past EOF (len 10)
	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	_ = index_prepare(&idx, &s, &doc, 7)
	out := make([dynamic]uint, 0, 8, a)
	defer delete(out)

	q :: proc(t: ^testing.T, idx: ^Decor_Index, s: ^Decor_Store, doc: ^document.Document, out: ^[dynamic]uint, lo, hi: uint, want: []uint, loc := #caller_location) {
		err := index_query_spans(idx, s, doc, 7, lo, hi, out)
		testing.expect_value(t, err, Error.None, loc = loc)
		testing.expectf(t, slice.equal(out^[:], want), "[%d,%d): got %v want %v", lo, hi, out^[:], want, loc = loc)
	}
	q(t, &idx, &s, &doc, &out, 4, 5, []uint{1, 2}) // a0 ends at 4: touching edge excluded
	q(t, &idx, &s, &doc, &out, 3, 4, []uint{0, 2}) // a1 starts at 4: touching edge excluded
	q(t, &idx, &s, &doc, &out, 2, 3, []uint{0, 2, 3, 4}) // duplicates both reported, nested long span too
	q(t, &idx, &s, &doc, &out, 9, 100, []uint{2, 6}) // clipped to [9,10): long span and b's [8,14)
	q(t, &idx, &s, &doc, &out, 5, 5, []uint{}) // empty window
	q(t, &idx, &s, &doc, &out, 10, 12, []uint{}) // window past EOF clips to empty; stale marks unreported
	q(t, &idx, &s, &doc, &out, 6, 3, []uint{}) // reversed window
}

@(test)
test_index_staleness_and_failed_rebuild :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "ab\ncd", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	_ = store_set_marks(&s, "o", []Mark{mk(0, 3)}, 5)
	_ = store_set_line_formats(&s, "o", []Line_Format{lf(3)}, 5)
	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	out := make([dynamic]uint, 0, 4, a)
	defer delete(out)
	fh := make([dynamic]Format_Hit, 0, 4, a)
	defer delete(fh)
	testing.expect_value(t, index_prepare(&idx, &s, &doc, 1), Error.None)
	testing.expect_value(t, index_query_spans(&idx, &s, &doc, 1, 0, 5, &out), Error.None)
	hit, found, ferr := index_line_format(&idx, &s, &doc, 1, 1)
	testing.expect(t, found && ferr == .None && hit.ordinal == 0 && hit.line == 1, "format on line 1")

	// Wrong generation, then a same-length newline move with a bumped generation.
	testing.expect_value(t, index_query_spans(&idx, &s, &doc, 2, 0, 5, &out), Error.Stale)
	moved := doc_new(t, "abc\nd", a)
	defer document.document_destroy(&moved)
	testing.expect_value(t, index_query_spans(&idx, &s, &moved, 1, 0, 5, &out), Error.Stale) // other document
	_ = index_prepare(&idx, &s, &moved, 2)
	_, _, e2 := index_line_format(&idx, &s, &moved, 2, 1)
	testing.expect_value(t, e2, Error.None)
	_, found2, _ := index_line_format(&idx, &s, &moved, 2, 1)
	testing.expect(t, !found2, "pos 3 is now on line 0: the stale line bucket is gone")

	// Store mutation makes the old key stale; a failed rebuild keeps it stale.
	_ = store_set_marks(&s, "o", []Mark{mk(1, 2)}, 5)
	testing.expect_value(t, index_query_spans(&idx, &s, &moved, 2, 0, 5, &out), Error.Stale)
	fa: Fail_Alloc
	fidx: Decor_Index
	fa_alloc := fail_alloc_make(&fa, a)
	index_init(&fidx, fa_alloc)
	defer index_destroy(&fidx)
	arm(&fa, 1)
	testing.expect_value(t, index_prepare(&fidx, &s, &moved, 2), Error.Out_Of_Memory)
	testing.expect_value(t, index_query_spans(&fidx, &s, &moved, 2, 0, 5, &out), Error.Stale)
	arm(&fa, 0)
	testing.expect_value(t, index_prepare(&fidx, &s, &moved, 2), Error.None)
	testing.expect_value(t, index_query_spans(&fidx, &s, &moved, 2, 0, 5, &out), Error.None)

	// Destroying the store and creating another at the same address does not revive handles.
	store_destroy(&s)
	s = store_new(t, a)
	defer store_destroy(&s)
	testing.expect_value(t, index_query_spans(&idx, &s, &moved, 2, 0, 5, &out), Error.Stale)
}

@(test)
test_index_oom_sweep_keeps_old_index :: proc(t: ^testing.T) {
	for n in 1 ..< 40 {
		tr: mem.Tracking_Allocator
		base := begin_track(&tr)
		doc := doc_new(t, "abcdef", base)
		s := store_new(t, base)
		_ = store_set_marks(&s, "o", []Mark{mk(0, 3), mk(2, 5), mk_width(1, 1, 3)}, 6)
		_ = store_set_line_formats(&s, "o", []Line_Format{lf(0), lf(4)}, 6)
		fa: Fail_Alloc
		a := fail_alloc_make(&fa, base)
		idx: Decor_Index
		index_init(&idx, a)
		out := make([dynamic]uint, 0, 8, base)

		arm(&fa, n)
		err := index_prepare(&idx, &s, &doc, 1)
		failed := fa.failed
		arm(&fa, 0)
		if failed {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, !idx.valid, "failed build is not valid")
			testing.expect_value(t, index_query_spans(&idx, &s, &doc, 1, 0, 6, &out), Error.Stale)
			testing.expect_value(t, index_prepare(&idx, &s, &doc, 1), Error.None)
		}
		testing.expect_value(t, index_query_spans(&idx, &s, &doc, 1, 0, 6, &out), Error.None)
		testing.expect_value(t, len(out), 2)

		// Rebuilding for a new key while the old one is valid: a failure keeps the old arrays.
		_ = store_set_marks(&s, "o", []Mark{mk(1, 2)}, 6)
		arm(&fa, 1)
		rerr := index_prepare(&idx, &s, &doc, 1)
		testing.expect_value(t, rerr, Error.Out_Of_Memory)
		testing.expect_value(t, index_query_spans(&idx, &s, &doc, 1, 0, 6, &out), Error.Stale)
		arm(&fa, 0)

		delete(out)
		index_destroy(&idx)
		store_destroy(&s)
		document.document_destroy(&doc)
		end_track(t, &tr)
		if !failed {
			break
		}
	}
}

@(test)
test_index_formats_first_and_multiline_order :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "a\nb\nc\n", a) // lines 0,1,2 and empty line 3
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_line_formats(&s, "z", []Line_Format{lf(4, RED), lf(0, RED)}, 6) // ords 3, 4 (after a/m)
	_ = store_set_line_formats(&s, "a", []Line_Format{lf(2, BLUE), lf(0, BLUE), lf(6, BLUE)}, 6) // ords 0,1,2
	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	_ = index_prepare(&idx, &s, &doc, 1)
	hits := make([dynamic]Format_Hit, 0, 2, a)
	defer delete(hits)

	testing.expect_value(t, index_query_formats(&idx, &s, &doc, 1, 0, 4, &hits), Error.None)
	// Canonical order a[0]=line1, a[1]=line0, a[2]=line3, z[0]=line2, z[1]=line0.
	ords := [?]uint{0, 1, 2, 3, 4}
	lines := [?]uint{1, 0, 3, 2, 0}
	testing.expect_value(t, len(hits), 5)
	for i in 0 ..< min(len(hits), 5) {
		testing.expect_value(t, hits[i].ordinal, ords[i])
		testing.expect_value(t, hits[i].line, lines[i])
	}
	// First whole format on line 0 is the lowest ordinal (a's), not z's.
	h0, found, err := index_line_format(&idx, &s, &doc, 1, 0)
	testing.expect(t, found && err == .None && h0.ordinal == 1, "first format on line 0")
	_, f, ferr := index_format_at(&idx, &s, &doc, 1, h0.ordinal)
	testing.expect(t, ferr == .None && f.style.color == Maybe(Rgba)(BLUE), "ordinal lookup returns the original format")
	testing.expect_value(t, index_query_formats(&idx, &s, &doc, 1, 1, 3, &hits), Error.None)
	testing.expect_value(t, len(hits), 2)
	testing.expect_value(t, hits[0].ordinal, uint(0))
	testing.expect_value(t, hits[1].ordinal, uint(3))
}

@(test)
test_index_scale_sparse_and_warm_reads_do_not_allocate :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	N :: 20000
	text := make([]u8, N * 10, context.temp_allocator)
	for i in 0 ..< len(text) {
		text[i] = 'x'
	}
	doc := doc_new(t, string(text), a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	marks := make([]Mark, N, context.temp_allocator)
	for i in 0 ..< N {
		marks[i] = mk(uint(i * 10), uint(i * 10 + 3), RED)
	}
	_ = store_set_marks(&s, "o", marks, uint(len(text)))
	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	testing.expect_value(t, index_prepare(&idx, &s, &doc, 1), Error.None)
	out := make([dynamic]uint, 0, 64, a)
	defer delete(out)
	rows := make([dynamic]Format_Hit, 0, 64, a)
	defer delete(rows)

	testing.expect_value(t, index_query_spans(&idx, &s, &doc, 1, 100_001, 100_005, &out), Error.None)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0], uint(10_000))
	testing.expectf(t, idx.visited < 200, "visited %d nodes of %d", idx.visited, N)

	// Warm reads: no allocation after the scratch has its capacity.
	before := tr.total_allocation_count
	for k in 0 ..< 1000 {
		lo := uint(k * 7 % (N * 10 - 30))
		_ = index_query_spans(&idx, &s, &doc, 1, lo, lo + 25, &out)
		_ = index_query_points(&idx, &s, &doc, 1, lo, lo + 25, true, &out)
		_ = index_query_formats(&idx, &s, &doc, 1, 0, 3, &rows)
		_ = index_prepare(&idx, &s, &doc, 1) // current: no rebuild
	}
	testing.expect_value(t, tr.total_allocation_count, before)
}

@(test)
test_row_boundaries_are_sorted_unique_and_clipped :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	doc := doc_new(t, "0123456789", a)
	defer document.document_destroy(&doc)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_marks(&s, "o", []Mark{mk(0, 6), mk(3, 8), mk(3, 6), mk(9, 10)}, 10)
	idx: Decor_Index
	index_init(&idx, a)
	defer index_destroy(&idx)
	_ = index_prepare(&idx, &s, &doc, 1)
	hits := make([dynamic]uint, 0, 4, a)
	defer delete(hits)
	b := make([dynamic]uint, 0, 4, a)
	defer delete(b)
	_ = index_query_spans(&idx, &s, &doc, 1, 2, 7, &hits)
	testing.expect_value(t, index_row_boundaries(&idx, &s, &doc, 1, hits[:], 2, 7, &b), Error.None)
	testing.expect(t, slice.equal(b[:], []uint{3, 6}), "boundaries strictly inside (2,7), unique and sorted")
}

@(test)
test_iterator_expires_on_mutation :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	s := store_new(t, a)
	defer store_destroy(&s)
	_ = store_set_marks(&s, "o", []Mark{mk(0, 1), mk(1, 2)}, 5)
	it := store_marks_iter(&s)
	_, _, ok := mark_iter_next(&it)
	testing.expect(t, ok, "first mark")
	_ = store_set_marks(&s, "p", []Mark{mk(0, 1)}, 5)
	_, _, ok2 := mark_iter_next(&it)
	testing.expect(t, !ok2, "borrow ended at the mutation")
}
