#+build darwin
#+test
package rich_layout

// Independent unit tests for Gekko caret-boundary lattice extraction:
// - Independent gt.line_init + independent UTF-8 scalar walk oracle
// - Pre-text validation limits, exact bounds, competing errors, post-replacement MAX_TEXT_BYTES
// - Malformed boundary slice rejection & synthetic scalar edges
// - Bounded-lifetime allocation/resize fault sweeps with CF ledger balance
// - Probe accounting on cold, warm, width-change, empty and error paths

import "core:math"
import "core:testing"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import c "../rich_commands"
import r "../rich"
import gt "../../vendor/gekko/text"

// Independent oracle: replaces the seven hard controls with U+200B, runs the
// old uniform gt.line_init, and walks the original UTF-8 scalars independently
// to pair every stop's UTF-16 offset with its original byte offset.
Oracle_Pair :: struct {
	unit: uint,
	byte: uint,
}

oracle_lattice :: proc(
	tt: ^testing.T,
	text: string,
	family: string,
	size: f32,
	allocator := context.allocator,
) -> (
	pairs: []Oracle_Pair,
	ok: bool,
) {
	if len(text) == 0 {
		out := make([]Oracle_Pair, 1, allocator)
		out[0] = {0, 0}
		return out, true
	}
	// Independently map every scalar UTF-16 prefix to its original byte prefix
	// and construct the control-replaced native string.
	unit_to_orig := make(map[int]uint, 32, allocator)
	defer delete(unit_to_orig)
	replaced := make([dynamic]u8, 0, len(text), allocator)
	defer delete(replaced)

	orig_b := 0
	u16 := 0
	for orig_b < len(text) {
		unit_to_orig[u16] = uint(orig_b)
		ch, sz := utf8.decode_rune_in_string(text[orig_b:])
		switch ch {
		case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029:
			append(&replaced, 0xE2, 0x80, 0x8B)
		case:
			for k in 0 ..< sz {
				append(&replaced, text[orig_b + k])
			}
		}
		u16 += 2 if ch >= 0x10000 else 1
		orig_b += sz
	}
	unit_to_orig[u16] = uint(len(text))

	line: gt.Line
	err := gt.line_init(&line, string(replaced[:]), family, f64(size), allocator)
	if !testing.expect_value(tt, err, gt.Error.None) {
		return nil, false
	}
	defer gt.line_destroy(&line)

	stops := gt.line_stops(&line)
	out := make([]Oracle_Pair, len(stops), allocator)
	for stop, i in stops {
		orig, found := unit_to_orig[stop.utf16_offset]
		if !testing.expectf(tt, found, "oracle stop unit %d not on scalar edge", stop.utf16_offset) {
			delete(out, allocator)
			return nil, false
		}
		out[i] = Oracle_Pair{unit = uint(stop.utf16_offset), byte = orig}
	}
	return out, true
}

@(test)
boundary_lattice_matches_independent_line_init_oracle :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()
	{
		nf: Native_Fonts
		ns: Native_Segment
		spec := test_options().font
		if !testing.expect_value(tt, native_fonts_init(&nf, spec, context.allocator), Error.None) {
			return
		}
		defer native_fonts_destroy(&nf)
		native_segment_init(&ns, context.allocator)
		defer native_segment_destroy(&ns)

		cases := [?]string{
			"",
			"abc",
			"日本語の文章、テストです。「括弧」も含みます。",
			"e\u0301x",
			"a\u0300\u0301\u0302b か\u3099",
			"a😀b 𝒳𝒴𝒵",
			"👍🏽 🇯🇵🇺🇸 👩‍💻 👨‍👩‍👧‍👦",
			"abc שלום مرحبا def",
			"אa 123 שלום 456",
			"\x00a\x00😀\x00",
			"\n",
			"\v",
			"\f",
			"\r",
			"\u0085",
			"\u2028",
			"\u2029",
			"a\n😀\u0085界",
			"\u2028\r\u000b\u000c\u2029",
			"\r\n\u2028\u2029\u0085\v\f",
			"tab\tseparated\tcolumns",
			"styled bold italic 日本語 😀 שלום\nnext",
		}

		for text, idx in cases {
			runs := []Text_Run{{len = uint(len(text))}}
			if len(text) == 0 {
				runs = nil
			}
			expected, ok := oracle_lattice(tt, text, nf.family, nf.base_size)
			if !ok {
				return
			}
			defer delete(expected)

			before := ns.probe
			err := native_segment_begin(&ns, &nf, text, runs, nil)
			testing.expectf(tt, err == .None, "case %d failed: %v", idx, err)
			if err != .None {
				continue
			}
			testing.expect_value(tt, ns.probe.line_init, before.line_init)
			if len(text) == 0 {
				testing.expect_value(tt, ns.probe.caret_boundaries, before.caret_boundaries)
				testing.expect_value(tt, ns.probe.boundaries_freed, before.boundaries_freed)
			} else {
				testing.expect_value(tt, ns.probe.caret_boundaries - before.caret_boundaries, u64(1))
				testing.expect_value(tt, ns.probe.boundaries_freed - before.boundaries_freed, u64(1))
			}

			testing.expect_value(tt, len(ns.lattice_units), len(expected))
			testing.expect_value(tt, len(ns.lattice_bytes), len(expected))
			if len(ns.lattice_units) == len(expected) && len(ns.lattice_bytes) == len(expected) {
				for k in 0 ..< len(expected) {
					testing.expectf(
						tt,
						ns.lattice_units[k] == expected[k].unit && ns.lattice_bytes[k] == expected[k].byte,
						"case %d stop %d: want (%d, %d) got (%d, %d)",
						idx,
						k,
						expected[k].unit,
						expected[k].byte,
						ns.lattice_units[k],
						ns.lattice_bytes[k],
					)
				}
			}
		}

		// Styled runs + size fragments over a segment containing hard controls.
		mixed := "a\n😀\u0085界x"
		runs := []Text_Run{
			{len = 2, style = Style{weight = 700}},
			{len = 4, style = Style{weight = 400, italic = true}},
			{len = uint(len(mixed)) - 6, style = Style{weight = 400}},
		}
		frags := []Size_Range{
			{bytes = {0, 6}, size = 14},
			{bytes = {6, uint(len(mixed))}, size = 22},
		}
		expected, ok := oracle_lattice(tt, mixed, nf.family, nf.base_size)
		if ok {
			defer delete(expected)
			testing.expect_value(tt, native_segment_begin(&ns, &nf, mixed, runs, frags), Error.None)
			testing.expect_value(tt, len(ns.lattice_units), len(expected))
			for k in 0 ..< min(len(expected), len(ns.lattice_units)) {
				testing.expect_value(tt, ns.lattice_units[k], expected[k].unit)
				testing.expect_value(tt, ns.lattice_bytes[k], expected[k].byte)
			}
		}
	}
	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expect_value(tt, acq, rel)
}

@(test)
pre_text_limits_and_competing_errors_match_line_init :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()
	{
		nf: Native_Fonts
		ns: Native_Segment
		if !testing.expect_value(tt, native_fonts_init(&nf, test_options().font, context.allocator), Error.None) {
			return
		}
		defer native_fonts_destroy(&nf)
		native_segment_init(&ns, context.allocator)
		defer native_segment_destroy(&ns)

		text := "ab"
		runs := []Text_Run{{len = 2}}

		// Exact font size limit succeeds; one representable step over fails with Invalid_Data.
		nf.base_size = f32(gt.MAX_FONT_SIZE)
		testing.expect_value(tt, native_segment_begin(&ns, &nf, text, runs, nil), Error.None)
		testing.expect_value(tt, ns.probe.line_init, u64(0))

		for bad_size in ([?]f32{f32(gt.MAX_FONT_SIZE) + 1.0, 0.0, -1.0, math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
			before := ns.probe.caret_boundaries
			nf.base_size = bad_size
			testing.expect_value(tt, native_segment_begin(&ns, &nf, text, runs, nil), Error.Invalid_Data)
			testing.expect_value(tt, ns.probe.caret_boundaries, before)
		}

		// Family byte limit: exact 1024 succeeds, 1025 returns Overflow.
		nf.base_size = 16
		saved_family := nf.family
		defer nf.family = saved_family

		exact_fam := make([]u8, gt.MAX_FAMILY_BYTES)
		defer delete(exact_fam)
		for &b in exact_fam {
			b = 'A'
		}
		nf.family = string(exact_fam)
		testing.expect_value(tt, native_segment_begin(&ns, &nf, text, runs, nil), Error.None)

		over_fam := make([]u8, gt.MAX_FAMILY_BYTES + 1)
		defer delete(over_fam)
		for &b in over_fam {
			b = 'A'
		}
		before := ns.probe.caret_boundaries
		nf.family = string(over_fam)
		testing.expect_value(tt, native_segment_begin(&ns, &nf, text, runs, nil), Error.Overflow)
		testing.expect_value(tt, ns.probe.caret_boundaries, before)

		// Invalid UTF-8 family returns Invalid_Utf8 before caret_boundaries.
		nf.family = "\xff\xfe"
		testing.expect_value(tt, native_segment_begin(&ns, &nf, text, runs, nil), Error.Invalid_Utf8)
		testing.expect_value(tt, ns.probe.caret_boundaries, before)

		// Competing errors: size beats family length, family length beats family UTF-8.
		over_bad_utf8 := make([]u8, gt.MAX_FAMILY_BYTES + 1)
		defer delete(over_bad_utf8)
		for &b in over_bad_utf8 {
			b = 0xFF
		}
		nf.base_size = f32(gt.MAX_FONT_SIZE) + 1.0
		nf.family = string(over_bad_utf8)
		testing.expect_value(tt, native_segment_begin(&ns, &nf, text, runs, nil), Error.Invalid_Data)

		nf.base_size = 16
		testing.expect_value(tt, native_segment_begin(&ns, &nf, text, runs, nil), Error.Overflow)

		// Empty fast path bypasses pre-text checks and caret_boundaries (unchanged from 91708e1).
		nf.base_size = f32(gt.MAX_FONT_SIZE) + 1.0
		nf.family = string(over_bad_utf8)
		testing.expect_value(tt, native_segment_begin(&ns, &nf, "", nil, nil), Error.None)
		testing.expect_value(tt, ns.probe.caret_boundaries, before)
		testing.expect_value(tt, len(ns.lattice_units), 1)
		testing.expect_value(tt, ns.lattice_units[0], uint(0))
		testing.expect_value(tt, ns.lattice_bytes[0], uint(0))
	}
	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expect_value(tt, acq, rel)
}

@(test)
post_replacement_max_text_bytes_overflow_is_rejected :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()
	{
		nf: Native_Fonts
		ns: Native_Segment
		if !testing.expect_value(tt, native_fonts_init(&nf, test_options().font, context.allocator), Error.None) {
			return
		}
		defer native_fonts_destroy(&nf)
		native_segment_init(&ns, context.allocator)
		defer native_segment_destroy(&ns)

		// Original byte length == MAX_TEXT_BYTES - 1 (<= MAX_TEXT_BYTES), but the
		// single LF expands from 1 byte to 3 bytes (U+200B), making native_text
		// length == MAX_TEXT_BYTES + 1 -> Overflow.
		buf := make([]u8, gt.MAX_TEXT_BYTES - 1)
		defer delete(buf)
		for i := 0; i + 4 <= len(buf) - 1; i += 4 {
			buf[i] = 0xF0
			buf[i + 1] = 0x90
			buf[i + 2] = 0x90
			buf[i + 3] = 0x80
		}
		for i := ((len(buf) - 1) / 4) * 4; i < len(buf) - 1; i += 1 {
			buf[i] = 'a'
		}
		buf[len(buf) - 1] = '\n'
		text := string(buf)
		runs := []Text_Run{{len = uint(len(text))}}
		before_calls := ns.probe.caret_boundaries
		before_freed := ns.probe.boundaries_freed
		err := native_segment_begin(&ns, &nf, text, runs, nil)
		testing.expect_value(tt, err, Error.Overflow)
		testing.expect_value(tt, ns.probe.line_init, u64(0))
		testing.expect_value(tt, ns.probe.caret_boundaries - before_calls, u64(1))
		testing.expect_value(tt, ns.probe.boundaries_freed, before_freed)
	}
	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expect_value(tt, acq, rel)
}

@(test)
post_replacement_max_text_bytes_exact_boundary_limit :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()
	{
		nf: Native_Fonts
		ns: Native_Segment
		if !testing.expect_value(tt, native_fonts_init(&nf, test_options().font, context.allocator), Error.None) {
			return
		}
		defer native_fonts_destroy(&nf)
		native_segment_init(&ns, context.allocator)
		defer native_segment_destroy(&ns)

		// Original byte length == MAX_TEXT_BYTES - 2; one LF expands by +2 bytes
		// to U+200B so post-replacement native_text length == exactly MAX_TEXT_BYTES.
		buf := make([]u8, gt.MAX_TEXT_BYTES - 2)
		defer delete(buf)
		limit := len(buf) - 2
		for i := 0; i < limit; i += 4 {
			buf[i], buf[i + 1], buf[i + 2], buf[i + 3] = 0xf0, 0x90, 0x90, 0x80
		}
		buf[limit], buf[limit + 1] = 'a', '\n'
		text := string(buf)
		runs := []Text_Run{{len = uint(len(text))}}
		before_calls := ns.probe.caret_boundaries
		before_freed := ns.probe.boundaries_freed
		// The inclusive byte limit is Gekko's boundary contract. CoreText can
		// independently reject multi-million-character attributed strings.
		prepared: string
		err := native_segment_boundaries(&ns, &nf, text, runs, nil, &prepared)
		testing.expect_value(tt, err, Error.None)
		testing.expect_value(tt, len(prepared), gt.MAX_TEXT_BYTES)
		testing.expect_value(tt, ns.probe.typesetter_create, u64(0))
		testing.expect_value(tt, ns.probe.line_init, u64(0))
		testing.expect_value(tt, ns.probe.caret_boundaries - before_calls, u64(1))
		testing.expect_value(tt, ns.probe.boundaries_freed - before_freed, u64(1))
		testing.expect_value(tt, len(ns.text_bytes), gt.MAX_TEXT_BYTES)
		testing.expect_value(tt, ns.total16, limit / 2 + 2)
		if !testing.expect(tt, len(ns.lattice_bytes) > 2 && len(ns.lattice_units) == len(ns.lattice_bytes)) {
			return
		}
		testing.expect_value(tt, ns.lattice_units[1], uint(2))
		testing.expect_value(tt, ns.lattice_bytes[1], uint(4))
		testing.expect_value(tt, ns.lattice_bytes[0], uint(0))
		testing.expect_value(tt, ns.lattice_bytes[len(ns.lattice_bytes) - 1], uint(len(text)))
		testing.expect_value(tt, ns.lattice_units[len(ns.lattice_units) - 1], uint(ns.total16))
	}
	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expect_value(tt, acq, rel)
}

@(test)
fill_lattice_rejects_malformed_slices_and_accepts_synthetic_scalar_edges :: proc(tt: ^testing.T) {
	ns: Native_Segment
	native_segment_init(&ns, context.allocator)
	defer native_segment_destroy(&ns)

	// "a😀b": bytes [0, 1, 5, 6], units [0, 1, 3, 4], total16 = 4.
	_, ok := build_prefix(&ns, "a😀b")
	testing.expect(tt, ok)
	ns.total16 = int(ns.scalar_units[len(ns.scalar_units) - 1])

	bad_cases := [?][]int{
		{},
		{1, 4},
		{0, 3},
		{-1, 0, 4},
		{0, -1, 4},
		{0, 1, 1, 4},
		{0, 3, 1, 4},
		{0, 1, 2, 3, 4}, // surrogate midpoint 2
		{0, 1, 4, 5},    // past end
	}
	for bad, idx in bad_cases {
		clear(&ns.lattice_units)
		clear(&ns.lattice_bytes)
		err := fill_lattice(&ns, bad)
		testing.expectf(tt, err == .Native, "bad case %d: expected Native got %v", idx, err)
	}

	// Synthetic scalar edge omitted by Gekko: "e\u0301x" has units [0, 1, 2, 3]
	// and bytes [0, 1, 3, 4]. Unit 1 is a valid scalar edge inside the grapheme.
	_, ok = build_prefix(&ns, "e\u0301x")
	testing.expect(tt, ok)
	ns.total16 = int(ns.scalar_units[len(ns.scalar_units) - 1])
	clear(&ns.lattice_units)
	clear(&ns.lattice_bytes)
	testing.expect_value(tt, fill_lattice(&ns, []int{0, 1, 2, 3}), Error.None)
	testing.expect(tt, same(ns.lattice_units[:], []uint{0, 1, 2, 3}))
	testing.expect(tt, same(ns.lattice_bytes[:], []uint{0, 1, 3, 4}))
}

@(test)
bounded_lifetime_fault_sweep_on_segment_and_cached_planner :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()

	// Part 1: direct segment-level sweep with hard controls, styled runs and fragments.
	{
		raw := "a\n😀\u0085界b"
		runs := []Text_Run{
			{len = 2, style = Style{weight = 700}},
			{len = 4, style = Style{weight = 400, italic = true}},
			{len = uint(len(raw)) - 6, style = Style{weight = 400}},
		}
		frags := []Size_Range{
			{bytes = {0, 6}, size = 14},
			{bytes = {6, uint(len(raw))}, size = 20},
		}
		succeeded := false
		for fail_at in 1 ..= 400 {
			tally: Tally
			alloc := tally_init(&tally)
			nf: Native_Fonts
			ns: Native_Segment
			if native_fonts_init(&nf, test_options().font, alloc) != .None {
				tally_destroy(&tally)
				testing.expect(tt, false, "unarmed native_fonts_init failed")
				return
			}
			native_segment_init(&ns, alloc)

			tally.calls = 0
			tally.fail_at = fail_at
			err := native_segment_begin(&ns, &nf, raw, runs, frags)
			tally.fail_at = 0

			testing.expect_value(tt, ns.probe.line_init, u64(0))
			if err == .None {
				testing.expect_value(tt, ns.probe.caret_boundaries, ns.probe.boundaries_freed)
				succeeded = true
			} else {
				testing.expect_value(tt, err, Error.Out_Of_Memory)
				// Retry on the same segment must succeed cleanly.
				testing.expect_value(tt, native_segment_begin(&ns, &nf, raw, runs, frags), Error.None)
			}
			native_segment_destroy(&ns)
			native_fonts_destroy(&nf)
			testing.expect_value(tt, tally.live_bytes, 0)
			tally_destroy(&tally)
			if succeeded {
				break
			}
		}
		testing.expect(tt, succeeded, "segment fault sweep must reach success")
	}

	// Part 2: cached planner sweep with prior plan preservation and retry parity.
	{
		prior_text := "prior stable plan"
		target_text := "alpha\tbeta 日本語 😀 שלום wrapped long line"
		spans := []r.Rich_Span{{from = 0, to = 5, bold = {true, true}}}
		opts := test_options(110)

		oracle_w: Workspace
		oracle_p: Plan
		testing.expect_value(tt, workspace_init(&oracle_w, context.allocator), Error.None)
		defer workspace_destroy(&oracle_w)
		defer plan_destroy(&oracle_p)
		testing.expect_value(tt, build(&oracle_p, &oracle_w, Content{text = target_text, spans = spans}, opts), Error.None)

		succeeded := false
		for fail_at in 1 ..= 600 {
			scratch, store: Tally
			sa := tally_init(&scratch)
			ca := tally_init(&store)
			w: Workspace
			p: Plan
			ed: c.Rich_Commands
			testing.expect_value(tt, workspace_init_with_cache(&w, sa, ca, 16 << 20), Error.None)
			testing.expect_value(tt, c.init(&ed, prior_text), c.Error.None)
			testing.expect_value(tt, build_commands(&p, &w, &ed, opts), Error.None)
			prior_rows_ptr := raw_data(view(&p).rows)
			prior_text_ptr := raw_data(view(&p).text)

			c.destroy(&ed)
			testing.expect_value(tt, c.init(&ed, target_text), c.Error.None)
			ed_copy := make([]u8, len(target_text))
			copy(ed_copy, target_text)

			scratch.calls = 0
			scratch.fail_at = fail_at
			err := build_with(&p, &w, Content{text = string(ed_copy), spans = spans}, opts, &w.cache)
			scratch.fail_at = 0

			// Input stability.
			testing.expect_value(tt, string(ed_copy), target_text)
			testing.expect_value(tt, w.seg.probe.line_init, u64(0))
			if err == .None {
				testing.expect(tt, views_equal(tt, view(&p), view(&oracle_p), "sweep success"))
				succeeded = true
			} else {
				testing.expect_value(tt, err, Error.Out_Of_Memory)
				// Prior plan untouched, including borrowed addresses.
				testing.expect_value(tt, view(&p).text, prior_text)
				testing.expect_value(tt, raw_data(view(&p).rows), prior_rows_ptr)
				testing.expect_value(tt, raw_data(view(&p).text), prior_text_ptr)
				// Retry succeeds and matches oracle.
				testing.expect_value(tt, build_with(&p, &w, Content{text = string(ed_copy), spans = spans}, opts, &w.cache), Error.None)
				testing.expect(tt, views_equal(tt, view(&p), view(&oracle_p), "sweep retry"))
			}

			delete(ed_copy)
			c.destroy(&ed)
			plan_destroy(&p)
			workspace_destroy(&w)
			testing.expect_value(tt, scratch.live_bytes, 0)
			testing.expect_value(tt, store.live_bytes, 0)
			tally_destroy(&scratch)
			tally_destroy(&store)
			if succeeded {
				break
			}
		}
		testing.expect(tt, succeeded, "planner fault sweep must reach success")
	}

	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expect_value(tt, acq, rel)
}

@(test)
probes_track_boundary_calls_and_styled_lines_separately :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)

	ed: c.Rich_Commands
	testing.expect_value(tt, c.init(&ed, "alpha beta gamma delta epsilon zeta 日本語 😀 שלום"), c.Error.None)
	defer c.destroy(&ed)

	// Cold wrapped build: boundary called once, released once, zero line_init,
	// styled full and wrapped range lines created.
	testing.expect_value(tt, build_commands(&p, &w, &ed, test_options(110)), Error.None)
	testing.expect_value(tt, w.seg.probe.line_init, u64(0))
	testing.expect_value(tt, w.seg.probe.caret_boundaries, u64(1))
	testing.expect_value(tt, w.seg.probe.boundaries_freed, u64(1))
	testing.expect(tt, w.seg.probe.typesetter_create == 1)
	testing.expect(tt, w.seg.probe.line_full == 1)
	testing.expect(tt, w.seg.probe.line_range > 0)

	// Warm hit: zero shaping or boundary work (temporary CF retains/releases balance).
	before_warm := w.seg.probe
	testing.expect_value(tt, build_commands(&p, &w, &ed, test_options(110)), Error.None)
	testing.expect_value(tt, w.seg.probe.line_init, before_warm.line_init)
	testing.expect_value(tt, w.seg.probe.caret_boundaries, before_warm.caret_boundaries)
	testing.expect_value(tt, w.seg.probe.boundaries_freed, before_warm.boundaries_freed)
	testing.expect_value(tt, w.seg.probe.typesetter_create, before_warm.typesetter_create)
	testing.expect_value(tt, w.seg.probe.line_full, before_warm.line_full)
	testing.expect_value(tt, w.seg.probe.line_range, before_warm.line_range)
	testing.expect_value(tt, w.seg.probe.suggest, before_warm.suggest)
	testing.expect_value(tt, w.seg.probe.cf_retains - before_warm.cf_retains, w.seg.probe.cf_releases - before_warm.cf_releases)

	// Width change (shape hit, layout miss): zero boundary work, new range lines.
	before_resize := w.seg.probe
	testing.expect_value(tt, build_commands(&p, &w, &ed, test_options(80)), Error.None)
	testing.expect_value(tt, w.seg.probe.line_init, u64(0))
	testing.expect_value(tt, w.seg.probe.caret_boundaries, before_resize.caret_boundaries)
	testing.expect_value(tt, w.seg.probe.boundaries_freed, before_resize.boundaries_freed)
	testing.expect_value(tt, w.seg.probe.typesetter_create, before_resize.typesetter_create)
	testing.expect(tt, w.seg.probe.line_range > before_resize.line_range)

	// After clear: re-measures boundary once.
	testing.expect_value(tt, workspace_cache_clear(&w), Error.None)
	before_clear := w.seg.probe
	testing.expect_value(tt, build_commands(&p, &w, &ed, test_options(80)), Error.None)
	testing.expect_value(tt, w.seg.probe.line_init, u64(0))
	testing.expect_value(tt, w.seg.probe.caret_boundaries - before_clear.caret_boundaries, u64(1))
	testing.expect_value(tt, w.seg.probe.boundaries_freed - before_clear.boundaries_freed, u64(1))
}

@(test)
gekko_error_mapping_covers_all_classes :: proc(tt: ^testing.T) {
	testing.expect_value(tt, gekko_error(.None), Error.None)
	testing.expect_value(tt, gekko_error(.Invalid_UTF8), Error.Invalid_Utf8)
	testing.expect_value(tt, gekko_error(.Allocation), Error.Out_Of_Memory)
	testing.expect_value(tt, gekko_error(.Too_Large), Error.Overflow)
	testing.expect_value(tt, gekko_error(.Bad_Size), Error.Invalid_Data)
	testing.expect_value(tt, gekko_error(.Bad_Input), Error.Invalid_Data)
	testing.expect_value(tt, gekko_error(.Hard_Break), Error.Invalid_Data)
	testing.expect_value(tt, gekko_error(.Inconsistent_Ranges), Error.Native)
	testing.expect_value(tt, gekko_error(.Native), Error.Native)
}

@(test)
store_allocator_fault_sweep_bypasses_cleanly_without_leaks :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	ledger_before := cf_ledger_snapshot()
	{
		target_text := "alpha\tbeta 日本語 😀 שלום wrapped line for store fault sweep"
		spans := []r.Rich_Span{{from = 0, to = 5, bold = {true, true}}}
		opts := test_options(110)

		oracle_w: Workspace
		oracle_p: Plan
		testing.expect_value(tt, workspace_init(&oracle_w, context.allocator), Error.None)
		defer workspace_destroy(&oracle_w)
		defer plan_destroy(&oracle_p)
		testing.expect_value(tt, build(&oracle_p, &oracle_w, Content{text = target_text, spans = spans}, opts), Error.None)

		reached_cached := false
		for fail_at in 1 ..= 200 {
			scratch, store: Tally
			sa := tally_init(&scratch)
			ca := tally_init(&store)
			w: Workspace
			p: Plan
			testing.expect_value(tt, workspace_init_with_cache(&w, sa, ca, 16 << 20), Error.None)

			store.calls = 0
			store.fail_at = fail_at
			err := build_with(&p, &w, Content{text = target_text, spans = spans}, opts, &w.cache)
			store.fail_at = 0

			testing.expect_value(tt, w.seg.probe.line_init, u64(0))
			testing.expect_value(tt, w.seg.probe.caret_boundaries, w.seg.probe.boundaries_freed)
			// Cache-only capture/admission failure may bypass and still publish a valid plan.
			if err == .None {
				testing.expect(tt, views_equal(tt, view(&p), view(&oracle_p), "store sweep"))
				if workspace_cache_stats(&w).visible > 0 && store.calls < fail_at {
					reached_cached = true
				}
			} else {
				testing.expect_value(tt, err, Error.Out_Of_Memory)
			}

			// Unarmed retry must succeed and match oracle.
			testing.expect_value(tt, build_with(&p, &w, Content{text = target_text, spans = spans}, opts, &w.cache), Error.None)
			testing.expect(tt, views_equal(tt, view(&p), view(&oracle_p), "store sweep retry"))

			plan_destroy(&p)
			workspace_destroy(&w)
			testing.expect_value(tt, scratch.live_bytes, 0)
			testing.expect_value(tt, store.live_bytes, 0)
			tally_destroy(&scratch)
			tally_destroy(&store)
			if reached_cached {
				break
			}
		}
		testing.expect(tt, reached_cached, "store fault sweep must reach full cached admission")
	}
	acq, rel := cf_ledger_balance(ledger_before, cf_ledger_snapshot())
	testing.expect_value(tt, acq, rel)
}
