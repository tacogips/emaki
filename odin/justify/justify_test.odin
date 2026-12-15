// Core tests for package justify. The six cases ported from
// crates/emaki-core/src/justify/tests.rs (Emaki 6937479572a8e8fa83aecd514469fa73a44d409d)
// come first; validation, measurement, ownership, allocation-failure and
// checked-limit tests follow. The differential Rust oracle lives in
// tests/justify_oracle and is owned by the coordinator.
#+test
package justify

import "base:runtime"
import "core:mem"
import "core:testing"
import "core:unicode/utf8"


nan_value :: proc() -> f64 {
	return transmute(f64)u64(0x7FF8000000000000)
}

mono_measure :: proc(text: string, data: rawptr) -> f64 {
	return f64(utf8.rune_count_in_string(text)) * 10
}

zero_measure :: proc(text: string, data: rawptr) -> f64 {
	return 0
}

Recorder :: struct {
	calls: [dynamic]string,
}

record_measure :: proc(text: string, data: rawptr) -> f64 {
	r := (^Recorder)(data)
	append(&r.calls, text)
	return f64(utf8.rune_count_in_string(text)) * 10
}

make_par :: proc(t: ^testing.T, text: string) -> Paragraph {
	p: Paragraph
	st := from_text(&p, text, mono_measure, nil, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	return p
}

// ---------------------------------------------------------------------------
// Failing allocator: delegates to a backing allocator and fails one ordinal
// of the allocating calls (Alloc, Resize and their non-zeroed variants).

Fail_Data :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	count:   int,
	failed:  bool,
}

fail_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	d := (^Fail_Data)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		ordinal := d.count
		d.count += 1
		if ordinal == d.fail_at {
			d.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return d.backing.procedure(d.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

leak_check :: proc(t: ^testing.T, track: ^mem.Tracking_Allocator) {
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	mem.tracking_allocator_destroy(track)
}

layouts_equal :: proc(a, b: Layout) -> bool {
	if len(a.lines) != len(b.lines) || a.cost != b.cost || a.candidates != b.candidates {
		return false
	}
	for i in 0 ..< len(a.lines) {
		if a.lines[i] != b.lines[i] {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Original Rust tests.

@(test)
test_empty_paragraph_solves_to_empty_layout :: proc(t: ^testing.T) {
	p: Paragraph
	init(&p, 10, context.allocator)
	defer destroy(&p)
	layout, st := solve(&p, []f64{200}, default_options(), context.allocator)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(layout.lines), 0)
	testing.expect_value(t, layout.cost, 0.0)
	testing.expect_value(t, layout.candidates, u64(0))
}

@(test)
test_rejects_invalid_inputs :: proc(t: ^testing.T) {
	p := make_par(t, "hello world")
	defer destroy(&p)
	o := default_options()
	_, st := solve(&p, nil, o, context.allocator)
	testing.expect_value(t, st, Status.Measure)
	_, st = solve(&p, []f64{0}, o, context.allocator)
	testing.expect_value(t, st, Status.Measure)
	_, st = solve(&p, []f64{nan_value()}, o, context.allocator)
	testing.expect_value(t, st, Status.Measure)

	bad_lines := default_options()
	bad_lines.lines = {.Exactly, 0}
	_, st = solve(&p, []f64{100}, bad_lines, context.allocator)
	testing.expect_value(t, st, Status.Line_Count)

	bad_policy := default_options()
	bad_policy.shrink = 1.5
	_, st = solve(&p, []f64{100}, bad_policy, context.allocator)
	testing.expect_value(t, st, Status.Policy)

	bad_space: Paragraph
	testing.expect_value(t, from_text(&bad_space, "hello", zero_measure, nil, context.allocator), Status.Ok)
	defer destroy(&bad_space)
	_, st = solve(&bad_space, []f64{100}, default_options(), context.allocator)
	testing.expect_value(t, st, Status.Space)
}

@(test)
test_balances_paragraph_without_rivers_and_keeps_last_line_natural :: proc(t: ^testing.T) {
	text := "In olden times when wishing still helped one there lived a king whose daughters were all beautiful but the youngest was so beautiful that the sun itself was astonished."
	p := make_par(t, text)
	defer destroy(&p)
	opts := word_spacing_only()
	layout, st := solve(&p, []f64{320}, opts, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer delete(layout.lines)
	testing.expect(t, len(layout.lines) >= 4)
	testing.expect_value(t, layout.lines[0].start, 0)
	testing.expect_value(t, layout.lines[len(layout.lines) - 1].end, word_count(&p))
	for i in 1 ..< len(layout.lines) {
		testing.expect_value(t, layout.lines[i - 1].end, layout.lines[i].start)
	}
	last := layout.lines[len(layout.lines) - 1]
	testing.expect(t, last.last)
	testing.expect_value(t, last.word_spacing, 0.0)
	for line in layout.lines[:len(layout.lines) - 1] {
		testing.expect(t, !line.last)
		testing.expect(t, line.word_spacing >= -space(&p) * opts.shrink - 1e-6)
		// Drawn width reproduces the target minus the residual.
		drawn := set_width(line, &p)
		want := line.width + line.hanging + line.opening - line.residual
		testing.expect(t, abs(drawn - want) < 1e-6)
	}
}

@(test)
test_hanging_punctuation_extends_effective_measure :: proc(t: ^testing.T) {
	p := make_par(t, "alpha beta. gamma delta")
	defer destroy(&p)
	testing.expect(t, p.storage[1][COL_END_HANG] > 0)
	with_hang, st1 := solve(&p, []f64{105}, word_spacing_only(), context.allocator)
	testing.expect_value(t, st1, Status.Ok)
	defer delete(with_hang.lines)
	o := word_spacing_only()
	o.hanging = 0
	no_hang, st2 := solve(&p, []f64{105}, o, context.allocator)
	testing.expect_value(t, st2, Status.Ok)
	defer delete(no_hang.lines)
	// "alpha beta." is 110px natural; the hanging '.' (10px * 0.5) lets it fit 105px.
	testing.expect(t, with_hang.lines[0].hanging > 0)
	testing.expect_value(t, no_hang.lines[0].hanging, 0.0)
}

@(test)
test_pretty_breaks_avoids_lonely_short_orphan :: proc(t: ^testing.T) {
	p := make_par(t, "aaaaaa bbbbbb cccccc go")
	defer destroy(&p)
	breaks, st := pretty_breaks(&p, 210, default_pretty_options(), context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer delete(breaks)
	testing.expect_value(t, len(breaks), 2)
	last := breaks[len(breaks) - 1]
	testing.expect(t, last.end - last.start >= 2)
	testing.expect_value(t, breaks[0], Break{0, 1})
	testing.expect_value(t, breaks[1], Break{1, 4})
}

@(test)
test_pretty_breaks_leaves_balanced_paragraph_untouched :: proc(t: ^testing.T) {
	p := make_par(t, "hello world today")
	defer destroy(&p)
	breaks, st := pretty_breaks(&p, 120, default_pretty_options(), context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer delete(breaks)
	testing.expect_value(t, len(breaks), 2)
	testing.expect_value(t, breaks[0], Break{0, 2})
	testing.expect_value(t, breaks[1], Break{2, 3})
}

// ---------------------------------------------------------------------------
// Presets.

@(test)
test_option_presets :: proc(t: ^testing.T) {
	d := default_options()
	testing.expect_value(
		t,
		d,
		Options{0.6, 0.25, .Balanced, 0.3, 2, 0.15, 1, 0.3, 1, 100, 0.33, .Fit, 300, {.None, 0}},
	)
	w := word_spacing_only()
	expected := d
	expected.tracking = 0
	expected.hanging = 0.5
	expected.opening = 0
	expected.protrusion = 0
	expected.ending = .Soft
	testing.expect_value(t, w, expected)
	pd := default_pretty_options()
	testing.expect_value(t, pd, Pretty_Options{4, 10000, 4, 1.0 / 3.0})
}

// ---------------------------------------------------------------------------
// Validation.

set_numeric :: proc(o: ^Options, i: int, v: f64) {
	switch i {
	case 0:
		o.stretch = v
	case 1:
		o.shrink = v
	case 2:
		o.tracking = v
	case 3:
		o.compression_penalty = v
	case 4:
		o.emergency_stretch = v
	case 5:
		o.hanging = v
	case 6:
		o.opening = v
	case 7:
		o.protrusion = v
	case 8:
		o.adjacent_penalty = v
	case 9:
		o.last_line = v
	case 10:
		o.widow_penalty = v
	}
}

@(test)
test_policy_matrix :: proc(t: ^testing.T) {
	p := make_par(t, "hello world")
	defer destroy(&p)
	inf := positive_infinity()
	over_one := [?]int{1, 5, 6, 7, 9} // shrink, hanging, opening, protrusion, last_line
	for i in 0 ..< 11 {
		for v in ([?]f64{-1, nan_value(), inf, -inf}) {
			o := default_options()
			set_numeric(&o, i, v)
			_, st := solve(&p, []f64{200}, o, context.allocator)
			testing.expect_value(t, st, Status.Policy)
		}
		limited := false
		for j in over_one {
			limited ||= i == j
		}
		o := default_options()
		set_numeric(&o, i, 1.5)
		layout, st := solve(&p, []f64{200}, o, context.allocator)
		testing.expect_value(t, st, Status.Policy if limited else Status.Ok)
		delete(layout.lines)

		// Signed zero is accepted.
		o = default_options()
		set_numeric(&o, i, transmute(f64)u64(0x8000000000000000))
		layout, st = solve(&p, []f64{200}, o, context.allocator)
		testing.expect_value(t, st, Status.Ok)
		delete(layout.lines)
	}
}

@(test)
test_validation_precedence :: proc(t: ^testing.T) {
	p: Paragraph
	init(&p, 0, context.allocator)
	defer destroy(&p)
	// Empty paragraph with an invalid space is accepted.
	_, st := solve(&p, []f64{10}, default_options(), context.allocator)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, push_word(&p, 10, 1, 0), Status.Ok)

	o := default_options()
	o.lines = {.Exactly, 0}
	o.stretch = -1
	_, st = solve(&p, []f64{0}, o, context.allocator)
	testing.expect_value(t, st, Status.Measure)
	_, st = solve(&p, []f64{10, nan_value()}, o, context.allocator)
	testing.expect_value(t, st, Status.Measure)
	_, st = solve(&p, []f64{10, positive_infinity()}, o, context.allocator)
	testing.expect_value(t, st, Status.Measure)
	_, st = solve(&p, []f64{10}, o, context.allocator)
	testing.expect_value(t, st, Status.Line_Count)
	o.lines = {.None, 0}
	_, st = solve(&p, []f64{10}, o, context.allocator)
	testing.expect_value(t, st, Status.Policy)
	o.stretch = 0.6
	_, st = solve(&p, []f64{10}, o, context.allocator)
	testing.expect_value(t, st, Status.Space)
	set_space(&p, 10)
	layout, st2 := solve(&p, []f64{10}, o, context.allocator)
	testing.expect_value(t, st2, Status.Ok)
	delete(layout.lines)

	// Count is ignored outside Exactly; huge Exactly falls back to unconstrained.
	o.lines = {.Ragged, 0}
	layout, st2 = solve(&p, []f64{10}, o, context.allocator)
	testing.expect_value(t, st2, Status.Ok)
	delete(layout.lines)
	o.lines = {.Exactly, max(u64)}
	layout, st2 = solve(&p, []f64{10}, o, context.allocator)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, len(layout.lines), 1)
	delete(layout.lines)
}

// ---------------------------------------------------------------------------
// Measurement and builder protocol.

@(test)
test_measure_callback_order :: proc(t: ^testing.T) {
	r: Recorder
	defer delete(r.calls)
	p: Paragraph
	st := from_text(&p, "'x'. yy", record_measure, &r, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer destroy(&p)
	want := [?]string{" ", "'x'.", "'.", "'", "yy"}
	testing.expect_value(t, len(r.calls), len(want))
	for i in 0 ..< min(len(r.calls), len(want)) {
		testing.expect_value(t, r.calls[i], want[i])
	}
	testing.expect_value(t, word_count(&p), 2)
	// Hangs are capped by the word width.
	testing.expect_value(t, p.storage[0][COL_END_HANG], 20.0)
	testing.expect_value(t, p.storage[0][COL_START_HANG], 10.0)
	testing.expect_value(t, p.storage[1][COL_END_HANG], 0.0)
}

@(test)
test_empty_text_measures_space_first :: proc(t: ^testing.T) {
	r: Recorder
	defer delete(r.calls)
	p: Paragraph
	testing.expect_value(t, from_text(&p, "  \t\n ", record_measure, &r, context.allocator), Status.Ok)
	defer destroy(&p)
	testing.expect_value(t, len(r.calls), 1)
	testing.expect_value(t, space(&p), 10.0)
	testing.expect(t, is_empty(&p))
}

@(test)
test_whitespace_and_scalars :: proc(t: ^testing.T) {
	// Tab, LF, FF, CR and space split; VT and NBSP do not.
	p := make_par(t, "a\tb\nc\x0cd\re  f\x0bg h i")
	defer destroy(&p)
	testing.expect_value(t, word_count(&p), 7)
	// Combining scalars count individually; CJK counts as one each.
	q := make_par(t, "é 日本語、")
	defer destroy(&q)
	testing.expect_value(t, word_count(&q), 2)
	testing.expect_value(t, characters(&q, 0, 1), 2.0)
	testing.expect_value(t, characters(&q, 1, 2), 4.0)
	testing.expect_value(t, characters(&q, 0, 2), 7.0)
	// Trailing 、 hangs.
	testing.expect_value(t, q.storage[1][COL_END_HANG], 10.0)
	// All hanging members and opening members are recognized.
	for c in ([?]rune{'.', ',', ';', ':', '!', '?', '…', '’', '”', '\'', '"', '、', '。'}) {
		testing.expect(t, is_hanging_punctuation(c))
	}
	for c in ([?]rune{'“', '‘', '"', '\'', '«', '‹', '「', '『'}) {
		testing.expect(t, is_opening_quote(c))
	}
	testing.expect(t, !is_hanging_punctuation('a'))
	testing.expect(t, !is_opening_quote('.'))
}

@(test)
test_invalid_utf8_and_nil_callback :: proc(t: ^testing.T) {
	r: Recorder
	defer delete(r.calls)
	p: Paragraph
	testing.expect_value(t, from_text(&p, "ok \xff", record_measure, &r, context.allocator), Status.Invalid_Input)
	testing.expect_value(t, len(r.calls), 0)
	testing.expect_value(t, from_text(&p, "ok", nil, nil, context.allocator), Status.Invalid_Input)
	testing.expect_value(t, word_count(&p), 0)
}

@(test)
test_builder_protocol :: proc(t: ^testing.T) {
	p: Paragraph
	init(&p, 10, context.allocator)
	defer destroy(&p)
	testing.expect_value(t, push_gap(&p, 10, 1), Status.Invalid_Input) // leading gap
	testing.expect_value(t, push_word(&p, 20, 2, 0), Status.Ok)
	testing.expect_value(t, push_word(&p, 20, 2, 0), Status.Invalid_Input) // missing gap
	testing.expect_value(t, push_gap(&p, 10, 2), Status.Ok)
	testing.expect_value(t, push_gap(&p, 10, 2), Status.Invalid_Input) // doubled gap
	testing.expect_value(t, set_protrusions(&p, []f64{0}, []f64{0}), Status.Invalid_Input) // unfinished
	_, st := solve(&p, []f64{100}, default_options(), context.allocator)
	testing.expect_value(t, st, Status.Invalid_Input)
	_, st = pretty_breaks(&p, 100, default_pretty_options(), context.allocator)
	testing.expect_value(t, st, Status.Invalid_Input)
	testing.expect(t, p.pending_gap)
	testing.expect_value(t, push_word(&p, 30, 3, 1), Status.Ok)
	testing.expect_value(t, word_count(&p), 2)

	testing.expect_value(t, set_start_hang(&p, 2, 1), Status.Invalid_Input)
	testing.expect_value(t, set_start_hang(&p, -1, 1), Status.Invalid_Input)
	testing.expect_value(t, set_end_hang(&p, 2, 1), Status.Invalid_Input)
	testing.expect_value(t, set_end_hang(&p, 1, 4), Status.Ok)
	testing.expect_value(t, set_start_hang(&p, 0, 3), Status.Ok)

	testing.expect_value(t, set_protrusions(&p, []f64{1}, []f64{1, 2}), Status.Invalid_Input)
	testing.expect_value(t, set_protrusions(&p, []f64{1, 2}, []f64{1}), Status.Invalid_Input)
	testing.expect(t, !p.has_protrusions)
	testing.expect_value(t, set_protrusions(&p, []f64{1, 2}, []f64{3, 4}), Status.Ok)
	testing.expect_value(t, push_gap(&p, 10, 1), Status.Invalid_Input)
	testing.expect_value(t, push_word(&p, 10, 1, 0), Status.Invalid_Input)
	testing.expect_value(t, word_count(&p), 2)
	testing.expect_value(t, p.storage[1][COL_END_PROT], 4.0)

	// Optical margin options use the supplied arrays.
	o := default_options()
	layout, st2 := solve(&p, []f64{200}, o, context.allocator)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, len(layout.lines), 1)
	testing.expect_value(t, layout.lines[0].hanging, 4.0)
	testing.expect_value(t, layout.lines[0].opening, 1.0)
	delete(layout.lines)
}

@(test)
test_prefix_formulas :: proc(t: ^testing.T) {
	p: Paragraph
	init(&p, 10, context.allocator)
	defer destroy(&p)
	// words 20, 30, 40; gaps 10 (1 opportunity), 12 (0), inner spaces 1, 0, 2
	testing.expect_value(t, push_word(&p, 20, 3, 1), Status.Ok)
	testing.expect_value(t, push_gap(&p, 10, 1), Status.Ok)
	testing.expect_value(t, push_word(&p, 30, 4, 0), Status.Ok)
	testing.expect_value(t, push_gap(&p, 12, 0), Status.Ok)
	testing.expect_value(t, push_word(&p, 40, 5, 2), Status.Ok)
	testing.expect_value(t, natural(&p, 0, 3), 20.0 + 10 + 30 + 12 + 40)
	testing.expect_value(t, natural(&p, 1, 3), 30.0 + 12 + 40)
	testing.expect_value(t, natural(&p, 2, 3), 40.0)
	testing.expect_value(t, natural(&p, 0, 1), 20.0)
	testing.expect_value(t, opportunities(&p, 0, 3), 1.0 + 0 + 3)
	testing.expect_value(t, opportunities(&p, 0, 2), 1.0 + 1)
	testing.expect_value(t, opportunities(&p, 1, 3), 0.0 + 2)
	testing.expect_value(t, characters(&p, 0, 3), 12.0 + 2)
	testing.expect_value(t, characters(&p, 2, 3), 5.0)
	// Changing the space leaves measured gaps unchanged.
	set_space(&p, 99)
	testing.expect_value(t, space(&p), 99.0)
	testing.expect_value(t, natural(&p, 0, 3), 112.0)
	line := Line {
		start        = 0,
		end          = 3,
		natural      = 112,
		word_spacing = 0.5,
		tracking     = 0.25,
	}
	testing.expect_value(t, set_width(line, &p), (112.0 + 0.5 * 4.0) + 0.25 * 14.0)
}

@(test)
test_rust_min_max_semantics :: proc(t: ^testing.T) {
	neg_zero := transmute(f64)u64(0x8000000000000000)
	nan := nan_value()
	testing.expect_value(t, rust_min(nan, 3), 3.0)
	testing.expect_value(t, rust_max(3, nan), 3.0)
	testing.expect(t, rust_min(nan, nan) != rust_min(nan, nan))
	testing.expect_value(t, transmute(u64)rust_min(0, neg_zero), u64(0x8000000000000000))
	testing.expect_value(t, transmute(u64)rust_min(neg_zero, 0), u64(0x8000000000000000))
	testing.expect_value(t, transmute(u64)rust_max(0, neg_zero), u64(0))
	testing.expect_value(t, transmute(u64)rust_max(neg_zero, 0), u64(0))
	testing.expect_value(t, rust_min(1, 2), 1.0)
	testing.expect_value(t, rust_max(1, 2), 2.0)
}

// ---------------------------------------------------------------------------
// Solve structure.

@(test)
test_line_count_targets :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cccc dddd eeee ffff gggg")
	defer destroy(&p)
	o := word_spacing_only()
	// Greedy at 100px: two words per line, four lines.
	o.lines = {.Ragged, 0}
	ragged, st := solve(&p, []f64{100}, o, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer delete(ragged.lines)
	testing.expect_value(t, len(ragged.lines), 4)
	for k in 1 ..= 7 {
		o.lines = {.Exactly, u64(k)}
		layout, st2 := solve(&p, []f64{100}, o, context.allocator)
		testing.expect_value(t, st2, Status.Ok)
		// Targets of three or fewer lines need overfull lines, whose pruning
		// can leave no finite final slot (Rust falls back to the first slot),
		// so only the partition is checked there.
		if k >= 4 {
			testing.expect_value(t, len(layout.lines), k)
		}
		check_partition(t, layout.lines, 7)
		delete(layout.lines)
	}
	// More lines than words: unconstrained search.
	o.lines = {.Exactly, 8}
	layout, st3 := solve(&p, []f64{100}, o, context.allocator)
	testing.expect_value(t, st3, Status.Ok)
	check_partition(t, layout.lines, 7)
	delete(layout.lines)
}

check_partition :: proc(t: ^testing.T, lines: []Line, n: int) {
	testing.expect(t, len(lines) > 0)
	if len(lines) == 0 {
		return
	}
	testing.expect_value(t, lines[0].start, 0)
	testing.expect_value(t, lines[len(lines) - 1].end, n)
	for line, i in lines {
		testing.expect(t, line.start < line.end)
		testing.expect_value(t, line.last, i == len(lines) - 1)
		if i > 0 {
			testing.expect_value(t, lines[i - 1].end, line.start)
		}
	}
}

@(test)
test_presets_and_modes_partition :: proc(t: ^testing.T) {
	text := "In olden times when wishing still helped one there lived a king whose daughters were all beautiful but the youngest was so beautiful"
	p := make_par(t, text)
	defer destroy(&p)
	n := word_count(&p)
	widths := [?][]f64{{320}, {200, 260, 320}, {140}}
	for preset in 0 ..< 2 {
		for mode in Mode {
			for ending in Ending {
				for adjacent in ([?]f64{0, 100}) {
					for w in widths {
						o := default_options() if preset == 0 else word_spacing_only()
						o.mode = mode
						o.ending = ending
						o.adjacent_penalty = adjacent
						first, st := solve(&p, w, o, context.allocator)
						testing.expect_value(t, st, Status.Ok)
						check_partition(t, first.lines, n)
						second, st2 := solve(&p, w, o, context.allocator)
						testing.expect_value(t, st2, Status.Ok)
						testing.expect(t, layouts_equal(first, second))
						testing.expect(t, first.candidates > 0)
						delete(first.lines)
						delete(second.lines)
					}
				}
			}
		}
	}
}

@(test)
test_overwide_singletons_and_results_outlive_paragraph :: proc(t: ^testing.T) {
	p := make_par(t, "supercalifragilistic is long")
	o := word_spacing_only()
	layout, st := solve(&p, []f64{100}, o, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	destroy(&p)
	destroy(&p) // safe twice
	check_partition(t, layout.lines, 3)
	testing.expect_value(t, layout.lines[0].end, 1)
	testing.expect(t, layout.lines[0].residual < -0.01)
	delete(layout.lines)
}

@(test)
test_pretty_variants :: proc(t: ^testing.T) {
	p := make_par(t, "aaaaaa bbbbbb cccccc go")
	defer destroy(&p)
	po := default_pretty_options()
	for width in ([?]f64{0, -5, nan_value(), positive_infinity()}) {
		breaks, st := pretty_breaks(&p, width, po, context.allocator)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, len(breaks), 4)
		for b, i in breaks {
			testing.expect_value(t, b, Break{i, i + 1})
		}
		delete(breaks)
	}
	for tail in ([?]u64{0, 1}) {
		o := po
		o.max_tail_lines = tail
		breaks, st := pretty_breaks(&p, 210, o, context.allocator)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, len(breaks), 2)
		testing.expect_value(t, breaks[0], Break{0, 3})
		testing.expect_value(t, breaks[1], Break{3, 4})
		delete(breaks)
	}
	o := po
	o.max_tail_lines = max(u64)
	breaks, st := pretty_breaks(&p, 210, o, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(breaks), 2)
	testing.expect_value(t, breaks[0], Break{0, 1})
	delete(breaks)

	single := make_par(t, "hello world")
	defer destroy(&single)
	breaks, st = pretty_breaks(&single, 500, po, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(breaks), 1)
	testing.expect_value(t, breaks[0], Break{0, 2})
	delete(breaks)

	// m == t keeps greedy.
	tight := make_par(t, "aaaaaa bbbbbb cc")
	defer destroy(&tight)
	breaks, st = pretty_breaks(&tight, 70, po, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(breaks), 3)
	for b, i in breaks {
		testing.expect_value(t, b, Break{i, i + 1})
	}
	delete(breaks)

	empty: Paragraph
	init(&empty, 10, context.allocator)
	defer destroy(&empty)
	breaks, st = pretty_breaks(&empty, 100, po, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, breaks == nil)
}

// ---------------------------------------------------------------------------
// Checked limits (no giant allocations).

@(test)
test_checked_helpers :: proc(t: ^testing.T) {
	r, ok := checked_mul(max(int), 1)
	testing.expect(t, ok)
	testing.expect_value(t, r, max(int))
	_, ok = checked_mul(max(int) / 2 + 1, 2)
	testing.expect(t, !ok)
	r, ok = checked_mul(max(int) / 2, 2)
	testing.expect(t, ok)
	testing.expect_value(t, r, max(int) - 1)
	_, ok = checked_mul(-1, 2)
	testing.expect(t, !ok)
	r, ok = checked_mul(0, max(int))
	testing.expect(t, ok)
	testing.expect_value(t, r, 0)
	r, ok = checked_add(max(int) - 1, 1)
	testing.expect(t, ok)
	testing.expect_value(t, r, max(int))
	_, ok = checked_add(max(int), 1)
	testing.expect(t, !ok)
	_, ok = checked_add(1, -1)
	testing.expect(t, !ok)

	c, cok := checked_inc(max(u64) - 1)
	testing.expect(t, cok)
	testing.expect_value(t, c, max(u64))
	_, cok = checked_inc(max(u64))
	testing.expect(t, !cok)

	rows, gok := next_capacity(0, 1, ROW_SIZE)
	testing.expect(t, gok)
	testing.expect_value(t, rows, 4)
	rows, gok = next_capacity(4, 5, ROW_SIZE)
	testing.expect_value(t, rows, 8)
	max_rows := max(int) / ROW_SIZE
	rows, gok = next_capacity(max_rows, max_rows, ROW_SIZE)
	testing.expect(t, gok)
	testing.expect_value(t, rows, max_rows)
	rows, gok = next_capacity(max_rows / 2 + 1, max_rows, ROW_SIZE)
	testing.expect(t, gok)
	testing.expect_value(t, rows, max_rows)
	_, gok = next_capacity(0, max_rows + 1, ROW_SIZE)
	testing.expect(t, !gok)

	// Byte count one past max(int) overflows before the allocator is asked.
	huge, st := alloc_slice([9]f64, max_rows + 1, context.allocator)
	testing.expect_value(t, st, Status.Overflow)
	testing.expect(t, huge == nil)
	empty, st2 := alloc_slice(f64, 0, context.allocator)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect(t, empty == nil)
}

// ---------------------------------------------------------------------------
// Allocation failure sweeps. Each ordinal fails once; success ends the sweep.

@(test)
test_from_text_allocation_failures :: proc(t: ^testing.T) {
	done := false
	for k in 0 ..< 16 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		good := mem.tracking_allocator(&track)
		fd := Fail_Data {
			backing = good,
			fail_at = k,
		}
		bad := runtime.Allocator {
			procedure = fail_proc,
			data      = &fd,
		}

		p: Paragraph
		testing.expect_value(t, from_text(&p, "old text", mono_measure, nil, good), Status.Ok)
		old_ptr := raw_data(p.storage)
		old_nat := natural(&p, 0, 2)
		st := from_text(&p, "one two three four five six", mono_measure, nil, bad)
		if st == .Ok {
			done = true
			testing.expect_value(t, word_count(&p), 6)
			testing.expect(t, raw_data(p.storage) != old_ptr)
		} else {
			testing.expect_value(t, st, Status.Allocation_Failed)
			testing.expect_value(t, word_count(&p), 2)
			testing.expect(t, raw_data(p.storage) == old_ptr)
			testing.expect_value(t, natural(&p, 0, 2), old_nat)
			// Retry succeeds once the injected failure has passed.
			testing.expect_value(t, from_text(&p, "one two", mono_measure, nil, bad), Status.Ok)
		}
		destroy(&p)
		destroy(&p)
		leak_check(t, &track)
		if done {
			break
		}
	}
	testing.expect(t, done)
}

@(test)
test_push_word_growth_failures :: proc(t: ^testing.T) {
	// Growth allocations happen at words 1, 5 and 9 (capacities 4, 8, 16).
	for k in 0 ..< 5 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		good := mem.tracking_allocator(&track)
		fd := Fail_Data {
			backing = good,
			fail_at = k,
		}
		bad := runtime.Allocator {
			procedure = fail_proc,
			data      = &fd,
		}
		p: Paragraph
		init(&p, 10, bad)
		for i in 0 ..< 9 {
			if i > 0 {
				testing.expect_value(t, push_gap(&p, 10, 1), Status.Ok)
			}
			before_n := p.n
			before_ptr := raw_data(p.storage)
			st := push_word(&p, 20, 2, 0)
			if st != .Ok {
				testing.expect_value(t, st, Status.Allocation_Failed)
				testing.expect_value(t, p.n, before_n)
				testing.expect(t, raw_data(p.storage) == before_ptr)
				testing.expect_value(t, p.pending_gap, i > 0)
				testing.expect_value(t, push_word(&p, 20, 2, 0), Status.Ok)
			}
		}
		testing.expect_value(t, word_count(&p), 9)
		testing.expect_value(t, natural(&p, 0, 9), 260.0)
		testing.expect_value(t, fd.failed, k < 3)
		destroy(&p)
		leak_check(t, &track)
	}
}

@(test)
test_solve_allocation_failures :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cccc dddd eeee")
	defer destroy(&p)
	o := word_spacing_only()
	reference, rst := solve(&p, []f64{100}, o, context.allocator)
	testing.expect_value(t, rst, Status.Ok)
	defer delete(reference.lines)
	done := false
	for k in 0 ..< 8 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fd := Fail_Data {
			backing = mem.tracking_allocator(&track),
			fail_at = k,
		}
		bad := runtime.Allocator {
			procedure = fail_proc,
			data      = &fd,
		}
		layout, st := solve(&p, []f64{100}, o, bad)
		if st == .Ok {
			done = true
			testing.expect(t, layouts_equal(layout, reference))
			delete(layout.lines, bad)
		} else {
			testing.expect_value(t, st, Status.Allocation_Failed)
			testing.expect(t, layout.lines == nil)
			testing.expect_value(t, layout.candidates, u64(0))
		}
		leak_check(t, &track)
		if done {
			testing.expect_value(t, k, 4) // costs, previous, reachable, lines
			break
		}
	}
	testing.expect(t, done)
}

@(test)
test_pretty_allocation_failures :: proc(t: ^testing.T) {
	p := make_par(t, "aaaaaa bbbbbb cccccc go")
	defer destroy(&p)
	done := false
	for k in 0 ..< 8 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fd := Fail_Data {
			backing = mem.tracking_allocator(&track),
			fail_at = k,
		}
		bad := runtime.Allocator {
			procedure = fail_proc,
			data      = &fd,
		}
		breaks, st := pretty_breaks(&p, 210, default_pretty_options(), bad)
		if st == .Ok {
			done = true
			testing.expect_value(t, len(breaks), 2)
			testing.expect_value(t, breaks[0], Break{0, 1})
			testing.expect_value(t, breaks[1], Break{1, 4})
			delete(breaks, bad)
		} else {
			testing.expect_value(t, st, Status.Allocation_Failed)
			testing.expect(t, breaks == nil)
		}
		leak_check(t, &track)
		if done {
			testing.expect_value(t, k, 3) // result, costs, predecessors
			break
		}
	}
	testing.expect(t, done)
}
