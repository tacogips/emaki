// Core tests for package typography. The four cases ported from
// crates/emaki-core/src/typography.rs (Emaki 6937479572a8e8fa83aecd514469fa73a44d409d)
// come first, then values, float, family, direction, collapse, invalid UTF-8,
// allocation-injection and progress tests. The differential Rust oracle lives
// in tests/typography_oracle and is owned by the coordinator.
//
// Adapted from Anomaly's Rune (https://github.com/anomalyco/rune, MIT,
// Copyright Anomaly), rune-text and rune-core::tok, via Emaki
// emaki-core::typography at 6937479572a8e8fa83aecd514469fa73a44d409d.
#+test
package typography

import "base:runtime"
import "core:math"
import "core:testing"

// ---------------------------------------------------------------------------
// Helpers.

bits_of :: proc(f: f32) -> u32 {
	return transmute(u32)f
}

from_bits :: proc(b: u32) -> f32 {
	return transmute(f32)b
}

// Same bits, or both NaN.
same_f32 :: proc(a, b: f32) -> bool {
	if a != a && b != b {
		return true
	}
	return bits_of(a) == bits_of(b)
}

// Concatenates parts into `buf` (must be large enough).
cat :: proc(buf: []u8, parts: ..string) -> string {
	n := 0
	for p in parts {
		copy(buf[n:], p)
		n += len(p)
	}
	return string(buf[:n])
}

expect_names :: proc(t: ^testing.T, raw: string, want: []string, loc := #caller_location) {
	list, st := parse_font_family_list(raw)
	defer destroy_family_list(&list)
	testing.expect_value(t, st, Status.Ok, loc)
	testing.expect_value(t, len(list.names), len(want), loc)
	if len(list.names) == len(want) {
		for w, k in want {
			testing.expect_value(t, list.names[k], w, loc)
		}
	}
}

// Counting allocator that can refuse the n-th allocation or all allocations.
Inject :: struct {
	backing:  runtime.Allocator,
	calls:    int,
	fail_at:  int,
	fail_all: bool,
	live:     int,
	frees:    int,
}

inject_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	s := (^Inject)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		s.calls += 1
		if s.fail_all || s.calls == s.fail_at {
			return nil, .Out_Of_Memory
		}
		b, err := s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			s.live += 1
		}
		return b, err
	case .Free:
		s.frees += 1
		s.live -= 1
		return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Free_All, .Resize, .Resize_Non_Zeroed, .Query_Info:
		return nil, .Mode_Not_Implemented
	case .Query_Features:
		set := (^runtime.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Alloc_Non_Zeroed, .Free, .Query_Features}
		}
		return nil, nil
	}
	return nil, nil
}

inject_make :: proc(s: ^Inject) -> runtime.Allocator {
	s.backing = context.allocator
	return runtime.Allocator{procedure = inject_proc, data = s}
}

// ---------------------------------------------------------------------------
// Original Rust tests.

@(test)
parses_css_font_family_lists_with_quotes_and_dedup :: proc(t: ^testing.T) {
	expect_names(t, ` "SF Pro Text", 'Hiragino Sans', sf pro text, Menlo `, {"SF Pro Text", "Hiragino Sans", "Menlo"})
	expect_names(t, " , \t , \"\" ", {})
	expect_names(t, "Inter, \"Noto Sans JP\", sans-serif", {"Inter", "Noto Sans JP", "sans-serif"})
}

@(test)
typography_scale_scales_cleanly_and_resolves_line_heights :: proc(t: ^testing.T) {
	base := default_scale()
	testing.expect_value(t, resolved_line_height(base.body), f32(18.5))
	testing.expect_value(t, resolved_line_height(text_style(10, 400)), f32(13.5))
	large := scaled_scale(base, 1.12)
	testing.expect(t, math.abs(large.body.size - 14.0) < 1e-4, "scaled body size")
	testing.expect(t, math.abs(resolved_line_height(large.body) - 18.5 * 1.12) < 1e-4, "scaled body height")
}

@(test)
whitespace_collapsing_borrows_when_canonical_and_preserves_nbsp :: proc(t: ^testing.T) {
	already := "Hello world"
	r, st := collapse_whitespace(already)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, !r.owned, "borrowed")
	testing.expect(t, raw_data(r.text) == raw_data(already) && len(r.text) == len(already), "same pointer and length")
	testing.expect_value(t, r.allocator, runtime.Allocator{})

	n, st2 := collapse_whitespace("  Hello\t\n　world  ")
	defer destroy_collapsed_text(&n)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, n.text, "Hello world")
	testing.expect(t, n.owned, "changed text is owned")

	nb, st3 := collapse_whitespace("100 km\nper\thour")
	defer destroy_collapsed_text(&nb)
	testing.expect_value(t, st3, Status.Ok)
	testing.expect_value(t, nb.text, "100 km per hour")

	comb, st4 := collapse_whitespace(" ́a")
	testing.expect_value(t, st4, Status.Ok)
	testing.expect_value(t, comb.text, " ́a")
	testing.expect(t, !comb.owned, "leading space before a mark is canonical")
	ok, st5 := is_whitespace_collapsed(" ́a")
	testing.expect(t, ok && st5 == .Ok, "predicate")
}

@(test)
first_strong_direction_handles_ltr_rtl_cjk_and_isolates :: proc(t: ^testing.T) {
	expect_dir :: proc(t: ^testing.T, s: string, want: Text_Direction, want_found: bool, loc := #caller_location) {
		d, found, st := direction_of(s)
		testing.expect_value(t, st, Status.Ok, loc)
		testing.expect_value(t, found, want_found, loc)
		testing.expect_value(t, d, want, loc)
		d2, found2, st2 := first_strong_direction(s)
		testing.expect_value(t, st2, Status.Ok, loc)
		testing.expect_value(t, found2, want_found, loc)
		testing.expect_value(t, d2, want, loc)
	}
	expect_dir(t, "Hello", .Ltr, true)
	expect_dir(t, "日本語", .Ltr, true)
	expect_dir(t, "مرحبا", .Rtl, true)
	expect_dir(t, "שלום", .Rtl, true)
	expect_dir(t, "12345", .Ltr, false)
	expect_dir(t, "⁦abc⁩ مرحبا", .Rtl, true)
}

// ---------------------------------------------------------------------------
// Values and roles.

@(test)
default_scale_table_and_zero_defaults :: proc(t: ^testing.T) {
	s := default_scale()
	Row :: struct {
		got:    Text_Style_Spec,
		size:   f32,
		weight: f32,
		height: f32,
		kind:   Font_Kind,
	}
	rows := [?]Row {
		{s.caption, 11, 400, 15, .System},
		{s.xs, 11.5, 400, 16, .System},
		{s.sm, 12, 400, 17, .System},
		{s.body, 12.5, 400, 18.5, .System},
		{s.label, 12, 500, 16, .System},
		{s.section, 11.5, 600, 16, .System},
		{s.title, 14, 600, 20, .System},
		{s.heading_1, 22, 700, 28, .System},
		{s.heading_2, 18, 600, 24, .System},
		{s.heading_3, 15, 600, 21, .System},
		{s.mono_body, 12.5, 400, 18.5, .Mono},
		{s.mono_caption, 11.5, 500, 16, .Mono},
	}
	for row in rows {
		testing.expect_value(t, bits_of(row.got.size), bits_of(row.size))
		testing.expect_value(t, bits_of(row.got.weight), bits_of(row.weight))
		testing.expect_value(t, bits_of(row.got.line_height), bits_of(row.height))
		testing.expect_value(t, bits_of(row.got.tracking), u32(0))
		testing.expect_value(t, row.got.italic, false)
		testing.expect_value(t, row.got.family.kind, row.kind)
		testing.expect_value(t, row.got.family.name, "")
	}
	zero: Text_Style_Spec
	testing.expect_value(t, zero.family.kind, Font_Kind.System)
	st := text_style(10, 400)
	testing.expect_value(t, bits_of(st.line_height), u32(0))
	testing.expect_value(t, bits_of(st.tracking), u32(0))
	testing.expect_value(t, st.italic, false)
}

@(test)
builders_replace_only_their_field_and_do_not_mutate :: proc(t: ^testing.T) {
	base := text_style(10, 450)
	named, nst := named_font("Inter, sans-serif")
	testing.expect_value(t, nst, Status.Ok)
	a := with_family(base, named)
	testing.expect_value(t, base.family.kind, Font_Kind.System)
	testing.expect_value(t, a.family.name, "Inter, sans-serif")
	b := mono(a)
	testing.expect_value(t, b.family, Font_Slot{kind = .Mono})
	c := serif(b)
	testing.expect_value(t, c.family, Font_Slot{kind = .Serif})
	d := italic(c)
	testing.expect(t, d.italic && !c.italic, "italic only on result")
	e := with_line_height(d, 17)
	f := with_tracking(e, 0.5)
	testing.expect_value(t, f.size, f32(10))
	testing.expect_value(t, f.weight, f32(450))
	testing.expect_value(t, f.line_height, f32(17))
	testing.expect_value(t, f.tracking, f32(0.5))
	testing.expect_value(t, f.family, Font_Slot{kind = .Serif})
	testing.expect(t, f.italic, "italic kept")
	testing.expect_value(t, e.tracking, f32(0))
	// Named equality is by content, not pointer.
	buf: [32]u8
	other, _ := named_font(cat(buf[:], "Inter, sans-", "serif"))
	testing.expect(t, other == named, "named equality by content")
}

@(test)
family_for_role_projects_each_role :: proc(t: ^testing.T) {
	s := default_scale()
	slots := [12]Font_Slot {
		{kind = .Sans},
		{kind = .Serif},
		{kind = .Mono},
		{kind = .Named, name = "A"},
		{kind = .Named, name = "B"},
		{kind = .Named, name = ""},
		{kind = .Sans},
		{kind = .Serif},
		{kind = .Mono},
		{kind = .Named, name = "C"},
		{kind = .Named, name = "D"},
		{kind = .System},
	}
	s.caption.family = slots[0]
	s.xs.family = slots[1]
	s.sm.family = slots[2]
	s.body.family = slots[3]
	s.label.family = slots[4]
	s.section.family = slots[5]
	s.title.family = slots[6]
	s.heading_1.family = slots[7]
	s.heading_2.family = slots[8]
	s.heading_3.family = slots[9]
	s.mono_body.family = slots[10]
	s.mono_caption.family = slots[11]
	for role in Role {
		testing.expect_value(t, family_for_role(s, role), slots[int(role)])
	}
}

@(test)
family_list_for_slot_selection :: proc(t: ^testing.T) {
	raw, present, st := family_list_for_slot(Font_Slot{})
	testing.expect(t, raw == "" && !present && st == .Ok, "system")
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Sans})
	testing.expect(t, raw == "sans-serif" && present && st == .Ok, "sans default")
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Serif})
	testing.expect(t, raw == "serif" && present && st == .Ok, "serif default")
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Mono})
	testing.expect(t, raw == "monospace" && present && st == .Ok, "mono default")

	sans_o := "Inter, system-ui"
	empty := ""
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Sans}, &sans_o, &empty, &empty)
	testing.expect(t, raw == sans_o && present && st == .Ok, "sans override")
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Serif}, &sans_o, &empty, &empty)
	testing.expect(t, raw == "" && present && st == .Ok, "explicit empty override is present")
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Named, name = "'A', b"})
	testing.expect(t, raw == "'A', b" && present && st == .Ok, "named verbatim")
	// Unselected invalid overrides are never examined.
	bad := "\xff"
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Mono}, &bad, &bad, nil)
	testing.expect(t, raw == "monospace" && present && st == .Ok, "unselected invalid override ignored")
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Sans}, &bad)
	testing.expect(t, raw == "" && !present && st == .Invalid_UTF8, "selected invalid override")
	raw, present, st = family_list_for_slot(Font_Slot{kind = .Named, name = "a\xc0"})
	testing.expect(t, raw == "" && !present && st == .Invalid_UTF8, "invalid named")
}

// ---------------------------------------------------------------------------
// Float behavior.

@(test)
scaling_clamps_and_preserves_binary32_semantics :: proc(t: ^testing.T) {
	inf := from_bits(0x7F800000)
	ninf := from_bits(0xFF800000)
	nan := from_bits(0x7FC00000)
	below_half := from_bits(bits_of(0.5) - 1)
	above_half := from_bits(bits_of(0.5) + 1)
	below_four := from_bits(bits_of(4) - 1)
	above_four := from_bits(bits_of(4) + 1)
	neg_zero := from_bits(0x80000000)
	tiny := from_bits(1)
	max_f := from_bits(0x7F7FFFFF)

	style := text_style(10, 400)
	style = with_line_height(style, 7)
	style = with_tracking(style, 3)

	Case :: struct {
		factor: f32,
		used:   f32,
	}
	cases := [?]Case {
		{below_half, 0.5},
		{0.5, 0.5},
		{above_half, above_half},
		{below_four, below_four},
		{4, 4},
		{above_four, 4},
		{0, 0.5},
		{neg_zero, 0.5},
		{-3, 0.5},
		{tiny, 0.5},
		{max_f, 4},
		{inf, 1},
		{ninf, 1},
		{nan, 1},
		{1.12, 1.12},
	}
	for c in cases {
		got := scaled_style(style, c.factor)
		testing.expect(t, same_f32(got.size, 10 * c.used), "size")
		testing.expect(t, same_f32(got.line_height, 7 * c.used), "height")
		testing.expect(t, same_f32(got.tracking, 3 * c.used), "tracking")
		testing.expect_value(t, got.weight, f32(400))
	}

	// Fields scale independently; non-positive or NaN heights become +0.
	for h in ([?]f32{0, neg_zero, -1, nan, ninf}) {
		got := scaled_style(with_line_height(style, h), 2)
		testing.expect_value(t, bits_of(got.line_height), u32(0))
	}
	// Overflow, underflow, infinities and NaN fields follow binary32.
	huge := scaled_style(text_style(max_f, 400), 4)
	testing.expect_value(t, bits_of(huge.size), u32(0x7F800000))
	under := scaled_style(with_tracking(text_style(tiny, 400), tiny), 0.5)
	testing.expect_value(t, bits_of(under.size), u32(0))
	testing.expect_value(t, bits_of(under.tracking), u32(0))
	nan_size := scaled_style(text_style(nan, 400), 2)
	testing.expect(t, nan_size.size != nan_size.size, "NaN size stays NaN")
	neg_tracking := scaled_style(with_tracking(text_style(1, 400), neg_zero), 2)
	testing.expect_value(t, bits_of(neg_tracking.tracking), u32(0x80000000))

	// Resolution before and after scaling.
	testing.expect_value(t, bits_of(resolved_line_height(text_style(10, 400))), bits_of(10 * from_bits(0x3FACCCCD)))
	testing.expect_value(t, resolved_line_height(with_line_height(text_style(10, 400), neg_zero)), f32(13.5))
	testing.expect(t, resolved_line_height(text_style(nan, 400)) != resolved_line_height(text_style(nan, 400)), "NaN size")
	scaled := scaled_style(text_style(10, 400), 2)
	testing.expect_value(t, resolved_line_height(scaled), f32(27))
}

// ---------------------------------------------------------------------------
// Families.

@(test)
family_parser_quote_and_edge_rules :: proc(t: ^testing.T) {
	expect_names(t, "\"a,b\", c", {"a,b", "c"})
	expect_names(t, "\"it's\", x", {"it's", "x"})
	expect_names(t, "a\"b\"c", {"abc"})
	expect_names(t, "\"abc, d", {"abc, d"})
	expect_names(t, "a'b, c", {"ab, c"})
	expect_names(t, "a\\b", {"a\\b"})
	expect_names(t, "\"'x'\"", {"x"})
	expect_names(t, "\"''x''\"", {"x"})
	expect_names(t, " Menlo , 　Inter", {"Menlo", "Inter"})
	expect_names(t, "\x01\x02, \x7f, Menlo", {"Menlo"})
	expect_names(t, "\x01a, \u0085", {"\x01a"})
	expect_names(t, "", {})
	expect_names(t, "\"\"", {})
	expect_names(t, ",,,", {})
	// Trim, unquote, trim: spaces inside quotes at the edge are removed.
	expect_names(t, "\" Menlo \"", {"Menlo"})
}

@(test)
family_parser_dedup_uses_rust_lowercase :: proc(t: ^testing.T) {
	expect_names(t, "Éa, éa, ÉA", {"Éa"})
	expect_names(t, "İ, i̇", {"İ"})
	expect_names(t, "ΟΣ, ος, οσ", {"ΟΣ", "οσ"})
	expect_names(t, "ß, ss", {"ß", "ss"})
	expect_names(t, "é, é", {"é", "é"})
	expect_names(t, "Menlo, MENLO, menlo", {"Menlo"})
}

@(test)
family_list_owns_its_storage :: proc(t: ^testing.T) {
	buf: [16]u8
	src := cat(buf[:], "Menlo, Inter")
	list, st := parse_font_family_list(src)
	testing.expect_value(t, st, Status.Ok)
	for k in 0 ..< len(buf) {
		buf[k] = 'x'
	}
	testing.expect_value(t, len(list.names), 2)
	testing.expect_value(t, list.names[0], "Menlo")
	testing.expect_value(t, list.names[1], "Inter")
	destroy_family_list(&list)
	testing.expect(t, list.names == nil, "record zeroed")
	destroy_family_list(&list)
	destroy_family_list(nil)
}

// ---------------------------------------------------------------------------
// Direction.

@(test)
direction_rules :: proc(t: ^testing.T) {
	expect_dir :: proc(t: ^testing.T, s: string, want: Text_Direction, want_found: bool, loc := #caller_location) {
		d, found, st := first_strong_direction(s)
		testing.expect_value(t, st, Status.Ok, loc)
		testing.expect_value(t, found, want_found, loc)
		testing.expect_value(t, d, want, loc)
	}
	testing.expect(t, is_rtl(.Rtl) && !is_rtl(.Ltr) && !is_rtl(.Auto), "is_rtl")
	// Interval endpoints and neighbors.
	expect_dir(t, "֏", .Ltr, false) // Armenian dram sign
	expect_dir(t, "֐", .Rtl, true)
	expect_dir(t, "ࣿ", .Rtl, true)
	expect_dir(t, "ऀ", .Ltr, true) // Devanagari OM? U+0900 is a combining mark, alphabetic
	expect_dir(t, "﬜", .Ltr, false)
	expect_dir(t, "יִ", .Rtl, true)
	expect_dir(t, "﷿", .Rtl, true)
	expect_dir(t, "ﹰ", .Rtl, true)
	expect_dir(t, "\uFEFF", .Rtl, true) // BOM counts
	expect_dir(t, "\U00010800", .Rtl, true)
	expect_dir(t, "\U00010FFF", .Rtl, true)
	expect_dir(t, "\U0001E800", .Rtl, true)
	expect_dir(t, "\U0001EFFF", .Rtl, true)
	expect_dir(t, "١", .Rtl, true) // Arabic-Indic digit
	expect_dir(t, "ְ", .Rtl, true) // Hebrew point
	expect_dir(t, "\U0001F600", .Ltr, false) // emoji
	expect_dir(t, "Ⅰ", .Ltr, true) // Nl is Alphabetic (non-letter category)
	expect_dir(t, "1 2 -", .Ltr, false)
	// Isolates.
	expect_dir(t, "⁦א⁩a", .Ltr, true)
	expect_dir(t, "⁧a⁩א", .Rtl, true)
	expect_dir(t, "⁨a⁩א", .Rtl, true)
	expect_dir(t, "⁦⁧a⁩א⁩א", .Rtl, true)
	expect_dir(t, "⁦⁧a⁩א", .Ltr, false)
	expect_dir(t, "⁦a", .Ltr, false) // unclosed
	expect_dir(t, "⁩⁩a", .Ltr, true) // excess PDI
	// Paragraph separators.
	expect_dir(t, "\nא", .Ltr, false)
	expect_dir(t, "\rא", .Ltr, false)
	expect_dir(t, "\u0085א", .Ltr, false)
	expect_dir(t, " א", .Ltr, false)
	expect_dir(t, " א", .Rtl, true) // LS does not end the paragraph
	expect_dir(t, "a\nא", .Ltr, true) // strong before break
	expect_dir(t, "⁦\n⁩א", .Rtl, true) // breaks inside isolates are ignored
	expect_dir(t, "⁦ ⁩\nא", .Ltr, false)
}

// ---------------------------------------------------------------------------
// Collapse properties.

expect_collapse :: proc(t: ^testing.T, in_text, want: string, loc := #caller_location) {
	r, st := collapse_whitespace(in_text)
	defer destroy_collapsed_text(&r)
	testing.expect_value(t, st, Status.Ok, loc)
	testing.expect_value(t, r.text, want, loc)
	testing.expect(t, len(r.text) <= len(in_text), "never longer", loc = loc)
	canon, st2 := is_whitespace_collapsed(in_text)
	testing.expect_value(t, st2, Status.Ok, loc)
	testing.expect_value(t, canon, in_text == want, loc)
	testing.expect_value(t, r.owned, !canon, loc)
	if canon {
		testing.expect(t, raw_data(r.text) == raw_data(in_text) || len(in_text) == 0, "pointer identity", loc = loc)
	}
	// The result is canonical and collapse is idempotent.
	again, st3 := is_whitespace_collapsed(r.text)
	testing.expect(t, again && st3 == .Ok, "result canonical", loc = loc)
	// The owned entry point consumes its input on replacement.
	buf := make([]u8, len(in_text))
	copy(buf, in_text)
	cp := string(buf)
	owned_st := collapse_whitespace_owned(&cp, context.allocator)
	defer delete(cp)
	testing.expect_value(t, owned_st, Status.Ok, loc)
	testing.expect_value(t, cp, want, loc)
}

@(test)
collapse_ranges_and_marks :: proc(t: ^testing.T) {
	expect_collapse(t, "", "")
	expect_collapse(t, " \t\n\r\u000B\u000C\u0085  ", "")
	expect_collapse(t, "a\r\nb", "a b")
	expect_collapse(t, "a\u000Bb\u000Cc", "a b c")
	expect_collapse(t, "a\u0085b", "a b")
	expect_collapse(t, "a b c", "a b c")
	expect_collapse(t, "a  b", "a b")
	expect_collapse(t, "a b", "a b")
	expect_collapse(t, "a  b", "a  b")
	expect_collapse(t, "a b", "a b")
	expect_collapse(t, "a b", "a b")
	expect_collapse(t, "a‍b", "a‍b")
	expect_collapse(t, "a\x00b", "a\x00b")
	expect_collapse(t, "a\x00 \x00b", "a\x00 \x00b")
	expect_collapse(t, "a b c d e f g　h", "a b c d e f g h")
	expect_collapse(t, "῿a​b", "῿a​b") // neighbors are not whitespace
	expect_collapse(t, "a  b", "a b")
	// Leading marks.
	expect_collapse(t, " ́", " ́")
	expect_collapse(t, " \t́", "́")
	expect_collapse(t, "\t ́", " ́")
	expect_collapse(t, "  ́", " ́")
	expect_collapse(t, "  ́", "́")
	expect_collapse(t, "　́", " ́")
	expect_collapse(t, "  ́a", " ́a")
	expect_collapse(t, " ́ a", " ́ a")
	marks := [?]string{"̀", "ͯ", "᪰", "᫿", "᷀", "᷿", "⃐", "⃿", "︠", "︯"}
	for m in marks {
		buf: [16]u8
		expect_collapse(t, cat(buf[:], " ", m, "x"), cat(buf[8:], " ", m, "x"))
	}
	for m in ([?]string{"˿", "Ͱ", "᪯", "ᬀ", "ᶿ", "Ḁ", "⃏", "℀", "︟", "︰"}) {
		buf: [16]u8
		expect_collapse(t, cat(buf[:], " ", m), cat(buf[8:], m))
	}
}

@(test)
collapse_owned_entry_point :: proc(t: ^testing.T) {
	inj: Inject
	al := inject_make(&inj)

	make_owned :: proc(s: string, al: runtime.Allocator) -> string {
		if len(s) == 0 {
			return ""
		}
		b := make([]u8, len(s), al)
		copy(b, s)
		return string(b)
	}

	// Changed: replaced, old freed exactly once, new freed by the caller.
	s := make_owned("  a \t b  ", al)
	inj.calls = 0
	inj.frees = 0
	st := collapse_whitespace_owned(&s, al)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, s, "a b")
	testing.expect_value(t, inj.calls, 1)
	testing.expect_value(t, inj.frees, 1)
	testing.expect_value(t, inj.live, 1)
	_ = delete(s, al)
	testing.expect_value(t, inj.live, 0)

	// Canonical: pointer identical, no allocator traffic.
	s = make_owned("a b", al)
	before := raw_data(s)
	inj.calls = 0
	inj.frees = 0
	st = collapse_whitespace_owned(&s, al)
	testing.expect(t, st == .Ok && raw_data(s) == before && s == "a b", "canonical unchanged")
	testing.expect(t, inj.calls == 0 && inj.frees == 0, "no allocate/free")
	_ = delete(s, al)

	// All whitespace becomes the empty string with the old storage freed.
	s = make_owned(" \t ", al)
	inj.calls = 0
	st = collapse_whitespace_owned(&s, al)
	testing.expect(t, st == .Ok && len(s) == 0, "empty result")
	testing.expect_value(t, inj.calls, 0)
	testing.expect_value(t, inj.live, 0)

	// Allocation failure leaves the owner intact; retry succeeds.
	s = make_owned("x \t y", al)
	before = raw_data(s)
	inj.calls = 0
	inj.fail_at = 1
	st = collapse_whitespace_owned(&s, al)
	testing.expect_value(t, st, Status.Allocation_Failed)
	testing.expect(t, raw_data(s) == before && s == "x \t y", "unchanged on failure")
	inj.fail_at = 0
	st = collapse_whitespace_owned(&s, al)
	testing.expect(t, st == .Ok && s == "x y", "retry")
	_ = delete(s, al)
	testing.expect_value(t, inj.live, 0)
}

@(test)
collapse_exhaustive_short_alphabet :: proc(t: ^testing.T) {
	alphabet := [?]string{"", "a", " ", "\t", " ", "́", " ", "　", "م", "\x00"}
	buf: [64]u8
	for a in alphabet {
		for b in alphabet {
			for c in alphabet {
				for d in alphabet {
					s := cat(buf[:], a, b, c, d)
					r, st := collapse_whitespace(s)
					testing.expect_value(t, st, Status.Ok)
					canon, _ := is_whitespace_collapsed(s)
					testing.expect(t, len(r.text) <= len(s), "bound")
					testing.expect_value(t, canon, r.text == s)
					testing.expect_value(t, canon, !r.owned)
					again, st2 := collapse_whitespace(r.text)
					testing.expect(t, st2 == .Ok && !again.owned, "idempotent")
					testing.expect(t, raw_data(again.text) == raw_data(r.text) && len(again.text) == len(r.text), "borrowed same")
					destroy_collapsed_text(&r)
					testing.expect_value(t, r, Collapsed_Text{})
					destroy_collapsed_text(&r)
				}
			}
		}
	}
}

// A zero allocator cannot allocate: every allocating path reports
// Allocation_Failed instead of returning empty success, while canonical and
// empty inputs never consult the allocator.
@(test)
zero_allocator_is_an_allocation_failure :: proc(t: ^testing.T) {
	zero := runtime.Allocator{}
	r, st := collapse_whitespace("a  b", zero)
	testing.expect(t, st == .Allocation_Failed && r == Collapsed_Text{}, "collapse")
	s := "a  b"
	st = collapse_whitespace_owned(&s, zero)
	testing.expect(t, st == .Allocation_Failed && s == "a  b", "owned")
	list, st2 := parse_font_family_list("Inter, Mono", zero)
	testing.expect(t, st2 == .Allocation_Failed && list.names == nil, "parse")
	r, st = collapse_whitespace("a b", zero)
	testing.expect(t, st == .Ok && !r.owned && r.text == "a b", "canonical borrows")
	list, st2 = parse_font_family_list("", zero)
	testing.expect(t, st2 == .Ok && len(list.names) == 0, "empty list")
}

// ---------------------------------------------------------------------------
// Invalid UTF-8.

@(test)
invalid_utf8_is_rejected_by_every_raw_api :: proc(t: ^testing.T) {
	bad := [?]string {
		"\xff",
		"\x80",
		"\xbf",
		"\xc0\xaf",
		"\xc1\xbf",
		"\xc2",
		"\xe0\x80\x80",
		"\xe0\x9f\xbf",
		"\xe2\x82",
		"\xed\xa0\x80",
		"\xed\xbf\xbf",
		"\xf0\x80\x80\x80",
		"\xf0\x9f\x98",
		"\xf4\x90\x80\x80",
		"\xf5\x80\x80\x80",
		"\xf8\x88\x80\x80\x80",
	}
	// Contrast: replacement character and NUL are valid.
	{
		d, found, st := direction_of("�\x00a")
		testing.expect(t, st == .Ok && found && d == .Ltr, "U+FFFD is valid")
		ok, st2 := is_whitespace_collapsed("�\x00")
		testing.expect(t, ok && st2 == .Ok, "valid")
	}
	inj: Inject
	al := inject_make(&inj)
	buf: [64]u8
	for b in bad {
		for variant in 0 ..< 5 {
			s: string
			switch variant {
			case 0:
				s = cat(buf[:], b)
			case 1:
				s = cat(buf[:], "a", b)
			case 2:
				s = cat(buf[:], b, "a")
			case 3:
				s = cat(buf[:], "א ", b, " tail")
			case:
				// Malformed bytes after a paragraph break are still rejected:
				// the whole string is validated before any answer.
				s = cat(buf[:], "a\n", b)
			}
			d, found, st := first_strong_direction(s)
			testing.expect(t, st == .Invalid_UTF8 && !found && d == .Ltr, "direction")
			d, found, st = direction_of(s)
			testing.expect(t, st == .Invalid_UTF8 && !found && d == .Ltr, "direction_of")
			coll, st2 := is_whitespace_collapsed(s)
			testing.expect(t, st2 == .Invalid_UTF8 && !coll, "predicate")
			r, st3 := collapse_whitespace(s, al)
			testing.expect(t, st3 == .Invalid_UTF8 && r == Collapsed_Text{}, "collapse")
			list, st4 := parse_font_family_list(s, al)
			testing.expect(t, st4 == .Invalid_UTF8 && list.names == nil, "parse")
			slot, st5 := named_font(s)
			testing.expect(t, st5 == .Invalid_UTF8 && slot == Font_Slot{}, "named_font")
			// Owned entry point leaves the input untouched.
			owned := s
			before := raw_data(owned)
			st6 := collapse_whitespace_owned(&owned, al)
			testing.expect(t, st6 == .Invalid_UTF8 && raw_data(owned) == before && owned == s, "owned")
		}
	}
	testing.expect_value(t, inj.calls, 0)
}

// ---------------------------------------------------------------------------
// Allocation injection.

@(test)
parser_survives_every_allocation_failure :: proc(t: ^testing.T) {
	input := " \"Aé\", 'b'  , aÉ, c,  ,é, d, e, f, g, h, ΟΣ, ος"
	inj: Inject
	al := inject_make(&inj)
	list, st := parse_font_family_list(input, al)
	testing.expect_value(t, st, Status.Ok)
	total := inj.calls
	testing.expect(t, total > 3, "several allocations")
	destroy_family_list(&list)
	testing.expect_value(t, inj.live, 0)
	destroy_family_list(&list)
	testing.expect_value(t, inj.live, 0)

	for k in 1 ..= total {
		inj2: Inject
		al2 := inject_make(&inj2)
		inj2.fail_at = k
		l2, st2 := parse_font_family_list(input, al2)
		testing.expect_value(t, st2, Status.Allocation_Failed)
		testing.expect(t, l2.names == nil, "no partial result")
		testing.expect_value(t, inj2.live, 0)
	}
	// Empty input needs no allocation.
	inj3: Inject
	inj3.fail_all = true
	al3 := inject_make(&inj3)
	l3, st3 := parse_font_family_list("", al3)
	testing.expect(t, st3 == .Ok && len(l3.names) == 0, "empty")
	testing.expect_value(t, inj3.calls, 0)
	destroy_family_list(&l3)
}

@(test)
collapse_survives_every_allocation_failure :: proc(t: ^testing.T) {
	input := "  a\t b  "
	inj: Inject
	al := inject_make(&inj)
	r, st := collapse_whitespace(input, al)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, inj.calls, 1)
	testing.expect_value(t, r.text, "a b")
	destroy_collapsed_text(&r)
	testing.expect_value(t, inj.live, 0)

	inj2: Inject
	al2 := inject_make(&inj2)
	inj2.fail_at = 1
	r2, st2 := collapse_whitespace(input, al2)
	testing.expect(t, st2 == .Allocation_Failed && r2 == Collapsed_Text{}, "refused")
	testing.expect_value(t, inj2.live, 0)

	// Whitespace-only text is owned, empty and allocation free.
	inj3: Inject
	inj3.fail_all = true
	al3 := inject_make(&inj3)
	r3, st3 := collapse_whitespace(" \t ", al3)
	testing.expect(t, st3 == .Ok && r3.owned && len(r3.text) == 0, "owned empty")
	testing.expect_value(t, inj3.calls, 0)
	destroy_collapsed_text(&r3)

	// Canonical ASCII and Unicode never consult a rejecting allocator.
	for s in ([?]string{"Hello world", "café au lait", " ́a", "あ い", ""}) {
		inj4: Inject
		inj4.fail_all = true
		al4 := inject_make(&inj4)
		r4, st4 := collapse_whitespace(s, al4)
		testing.expect(t, st4 == .Ok && !r4.owned && r4.text == s, "canonical borrowed")
		testing.expect_value(t, inj4.calls, 0)
		destroy_collapsed_text(&r4)
	}
}

@(test)
growth_guard_near_max_int :: proc(t: ^testing.T) {
	c, ok := grow_capacity(0)
	testing.expect(t, ok && c == 4, "initial")
	c, ok = grow_capacity(4)
	testing.expect(t, ok && c == 8, "doubling")
	limit := max(int) / size_of(string)
	_, ok = grow_capacity(limit)
	testing.expect(t, !ok, "at limit")
	c, ok = grow_capacity(limit - 1)
	testing.expect(t, ok && c == limit, "clamped")
	_, ok = grow_capacity(-1)
	testing.expect(t, !ok, "negative")
}

// ---------------------------------------------------------------------------
// Progress and deterministic differential-style sweeps.

@(test)
deterministic_sweep_properties :: proc(t: ^testing.T) {
	alphabet := [?]string {
		"a",
		"b",
		" ",
		"\t",
		"\n",
		" ",
		"́",
		"　",
		"א",
		"م",
		"⁦",
		"⁧",
		"⁨",
		"⁩",
		" ",
		"\"",
		"'",
		",",
		"İ",
		"Σ",
	}
	state: u64 = 0x9E3779B97F4A7C15
	buf: [256]u8
	for _ in 0 ..< 3000 {
		n := 0
		count := 0
		state = state * 6364136223846793005 + 1442695040888963407
		count = int(state >> 59) + 1
		for _ in 0 ..< count {
			state = state * 6364136223846793005 + 1442695040888963407
			piece := alphabet[int((state >> 33) % u64(len(alphabet)))]
			copy(buf[n:], piece)
			n += len(piece)
		}
		s := string(buf[:n])
		r, st := collapse_whitespace(s)
		testing.expect_value(t, st, Status.Ok)
		testing.expect(t, len(r.text) <= len(s), "bound")
		again, _ := is_whitespace_collapsed(r.text)
		testing.expect(t, again, "canonical")
		destroy_collapsed_text(&r)
		_, _, dst := first_strong_direction(s)
		testing.expect_value(t, dst, Status.Ok)
		list, pst := parse_font_family_list(s)
		testing.expect_value(t, pst, Status.Ok)
		for name, k in list.names {
			testing.expect(t, len(name) > 0, "nonempty names")
			for other in list.names[k + 1:] {
				testing.expect(t, name != other, "distinct spellings")
			}
		}
		destroy_family_list(&list)
	}
}

@(test)
nested_isolates_hide_their_contents :: proc(t: ^testing.T) {
	buf: [512]u8
	for depth in 1 ..= 60 {
		n := 0
		for _ in 0 ..< depth {
			copy(buf[n:], "⁦")
			n += 3
		}
		copy(buf[n:], "א\n")
		n += 3
		for _ in 0 ..< depth {
			copy(buf[n:], "⁩")
			n += 3
		}
		copy(buf[n:], "a")
		n += 1
		d, found, st := first_strong_direction(string(buf[:n]))
		testing.expect(t, st == .Ok && found && d == .Ltr, "balanced isolates hidden")
		// One closer short with the trailing 'a' kept: the last isolate is
		// still open, so everything including 'a' stays hidden.
		buf[n - 4] = 'a'
		d, found, st = first_strong_direction(string(buf[:n - 3]))
		testing.expect(t, st == .Ok && !found && d == .Ltr, "unclosed isolate hides the rest")
	}
}
