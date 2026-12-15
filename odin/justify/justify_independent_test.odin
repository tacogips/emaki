// Independent differential, boundary, allocation and integration tests for
// package justify. They complement justify_test.odin and share its helpers
// (make_par, mono_measure, fail_proc, leak_check, check_partition, ...).
//
// Oracles used here are written from design.md, not from the Odin port:
//   * brute force over every partition of the words (exact for a DP whose
//     pruning is disabled, because rounded addition is monotone),
//   * a one-dimensional reference DP for tie order and candidate counts,
//   * an exhaustive reference for the pretty tail re-balance,
//   * hand-derived `fit` values.
// The cross-language oracle against pinned Rust lives in
// tests/justify_oracle and is owned by the coordinator.
//
// Adapted from Anomaly's Rune (https://github.com/anomalyco/rune, MIT,
// Copyright Anomaly), rune-justify and rune-text/src/layout/pretty.rs, via
// Emaki emaki-core::justify at 6937479572a8e8fa83aecd514469fa73a44d409d.
#+test
package justify

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:testing"

// ---------------------------------------------------------------------------
// Deterministic samples. Seeds are recorded in tests.md.

Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.state = r.state * 6364136223846793005 + 1442695040888963407
	return r.state >> 33
}

rng_below :: proc(r: ^Rng, bound: int) -> int {
	return int(rng_next(r) % u64(bound))
}

// ASCII words of 1..8 letters, sometimes with an opening quote or a trailing
// hanging mark. `widths[i]` is the mono_measure width (10 per scalar).
Sample :: struct {
	text:   [dynamic]u8,
	widths: [dynamic]f64,
}

sample_make :: proc(r: ^Rng, words: int) -> Sample {
	s: Sample
	letters := "abcdefghij"
	for i in 0 ..< words {
		if i > 0 {
			append(&s.text, ' ')
		}
		length := 1 + rng_below(r, 8)
		count := length
		if rng_below(r, 8) == 0 {
			append(&s.text, '"')
			count += 1
		}
		for k in 0 ..< length {
			append(&s.text, letters[(k + i) % len(letters)])
		}
		switch rng_below(r, 6) {
		case 0:
			append(&s.text, '.')
			count += 1
		case 1:
			append(&s.text, ',')
			count += 1
		}
		append(&s.widths, f64(count) * 10)
	}
	return s
}

sample_destroy :: proc(s: ^Sample) {
	delete(s.text)
	delete(s.widths)
}

sample_paragraph :: proc(t: ^testing.T, s: ^Sample) -> Paragraph {
	p: Paragraph
	st := from_text(&p, string(s.text[:]), mono_measure, nil, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	return p
}

// ---------------------------------------------------------------------------
// Reference implementations.

// Cost of the partition whose lines start at `starts` (ascending, first 0),
// accumulated left to right exactly as the DP does, with emergency off.
partition_cost :: proc(p: ^Paragraph, measure: []f64, o: Options, starts: []int) -> f64 {
	acc: f64 = 0
	prev_class := 1
	line: Line
	for first, i in starts {
		last := p.n
		if i + 1 < len(starts) {
			last = starts[i + 1]
		}
		fit(p, first, last, measure[min(i, len(measure) - 1)], o, false, &line)
		extra: f64 = 0
		if first > 0 && abs(prev_class - int(line.fitness)) > 1 {
			extra = o.adjacent_penalty
		}
		acc = (acc + line.cost) + extra
		prev_class = int(line.fitness)
	}
	return acc
}

// Minimum partition cost over all 2^(n-1) partitions (n <= 12), restricted to
// exactly `exact_lines` lines when that is positive.
brute_force_min :: proc(p: ^Paragraph, measure: []f64, o: Options, exact_lines: int) -> f64 {
	n := p.n
	best := positive_infinity()
	starts: [16]int
	for mask in 0 ..< (int(1) << uint(n - 1)) {
		count := 1
		starts[0] = 0
		for bit in 0 ..< n - 1 {
			if mask & (int(1) << uint(bit)) != 0 {
				starts[count] = bit + 1
				count += 1
			}
		}
		if exact_lines > 0 && count != exact_lines {
			continue
		}
		cost := partition_cost(p, measure, o, starts[:count])
		if cost < best {
			best = cost
		}
	}
	return best
}

// One-dimensional DP for a single width, no fitness classes, no target:
// newest start first, strict <. Returns the ascending line ends.
ref_dp_ends :: proc(p: ^Paragraph, width: f64, o: Options) -> [dynamic]int {
	n := p.n
	best := make([]f64, n + 1)
	pred := make([]int, n + 1)
	defer delete(best)
	defer delete(pred)
	inf := positive_infinity()
	for i in 1 ..= n {
		best[i] = inf
	}
	line: Line
	for end in 1 ..= n {
		for start := end - 1; start >= 0; start -= 1 {
			if best[start] == inf {
				continue
			}
			fit(p, start, end, width, o, false, &line)
			cost := (best[start] + line.cost) + 0.0
			if cost < best[end] {
				best[end] = cost
				pred[end] = start
			}
		}
	}
	ends: [dynamic]int
	for at := n; at > 0; at = pred[at] {
		append(&ends, at)
	}
	slice.reverse(ends[:])
	return ends
}

ref_natural :: proc(widths: []f64, gap: f64, a, b: int) -> f64 {
	total: f64 = 0
	for i in a ..< b {
		total += widths[i]
	}
	return total + gap * f64(b - a - 1)
}

ref_greedy_height :: proc(widths: []f64, gap: f64, measure: []f64) -> int {
	n := len(widths)
	lines := 0
	start := 0
	for start < n {
		end := start + 1
		limit := measure[min(lines, len(measure) - 1)]
		for end < n && ref_natural(widths, gap, start, end + 1) <= limit {
			end += 1
		}
		lines += 1
		start = end
	}
	return lines
}

// Cost of one candidate tail partition (relative word offsets `starts`
// within a tail of `m` words beginning at absolute word `a`). Multi-word
// overwide lines are never evaluated by the solver, so they are infeasible.
ref_pretty_cost :: proc(
	widths: []f64,
	gap, max_width: f64,
	o: Pretty_Options,
	a, n, m: int,
	starts: []int,
) -> (
	f64,
	bool,
) {
	total: f64 = 0
	for s, l in starts {
		e := m
		if l + 1 < len(starts) {
			e = starts[l + 1]
		}
		w := ref_natural(widths, gap, a + s, a + e)
		if w > max_width && e - s > 1 {
			return 0, false
		}
		slack: f64 = 0
		if max_width - w > 0 {
			slack = max_width - w
		}
		cost := slack * slack
		if l + 1 == len(starts) {
			cost *= o.last_line_multiplier
			if e - s == 1 && w < max_width * o.short_last_fraction {
				cost += o.orphan_penalty
			}
		} else if a + e == n - 1 {
			cost += o.orphan_penalty
		}
		if w > max_width {
			over := w - max_width
			cost += 1e12 + over * over
		}
		total += cost
	}
	return total, true
}

// Greedy first fit, then an exhaustive search of the tail. Among equal costs
// the DP keeps the smallest start per (line, end), which for exactly
// representable (integer) costs is the reverse-lexicographically smallest
// start vector.
ref_pretty :: proc(widths: []f64, gap, max_width: f64, o: Pretty_Options) -> [dynamic]Break {
	n := len(widths)
	out: [dynamic]Break
	if n == 0 {
		return out
	}
	if max_width != max_width || max_width - max_width != 0 || max_width <= 0 {
		for i in 0 ..< n {
			append(&out, Break{i, i + 1})
		}
		return out
	}
	start := 0
	for start < n {
		end := start + 1
		for end < n && ref_natural(widths, gap, start, end + 1) <= max_width {
			end += 1
		}
		append(&out, Break{start, end})
		start = end
	}
	h := len(out)
	if h < 2 || o.max_tail_lines < 2 {
		return out
	}
	tail := out[h - 1]
	if tail.end - tail.start > 1 || ref_natural(widths, gap, tail.start, tail.end) >= max_width * o.short_last_fraction {
		return out
	}
	t := h
	if o.max_tail_lines < u64(h) {
		t = int(o.max_tail_lines)
	}
	a := out[h - t].start
	m := n - a
	if m <= t {
		return out
	}
	best_cost := positive_infinity()
	best_starts: [16]int
	found := false
	cur: [16]int
	for mask in 0 ..< (int(1) << uint(m - 1)) {
		count := 1
		cur[0] = 0
		for bit in 0 ..< m - 1 {
			if mask & (int(1) << uint(bit)) != 0 {
				cur[count] = bit + 1
				count += 1
			}
		}
		if count != t {
			continue
		}
		cost, feasible := ref_pretty_cost(widths, gap, max_width, o, a, n, m, cur[:count])
		if !feasible {
			continue
		}
		better := !found || cost < best_cost
		if !better && cost == best_cost {
			for l := t - 1; l >= 0; l -= 1 {
				if cur[l] != best_starts[l] {
					better = cur[l] < best_starts[l]
					break
				}
			}
		}
		if better {
			found = true
			best_cost = cost
			best_starts = cur
		}
	}
	if !found {
		return out
	}
	for l in 0 ..< t {
		e := m
		if l + 1 < t {
			e = best_starts[l + 1]
		}
		out[h - t + l] = Break{a + best_starts[l], a + e}
	}
	return out
}

differential_options :: proc(preset: int, mode: Mode, ending: Ending, adjacent: f64) -> Options {
	o := default_options() if preset == 0 else word_spacing_only()
	o.mode = mode
	o.ending = ending
	o.adjacent_penalty = adjacent
	o.emergency_stretch = 0 // pass zero is always finite: no emergency retry
	return o
}

starts_of :: proc(lines: []Line) -> []int {
	starts := make([]int, len(lines))
	for line, k in lines {
		starts[k] = line.start
	}
	return starts
}

make_failing :: proc(track: ^mem.Tracking_Allocator, fd: ^Fail_Data, at: int) -> runtime.Allocator {
	mem.tracking_allocator_init(track, context.allocator)
	fd^ = Fail_Data {
		backing = mem.tracking_allocator(track),
		fail_at = at,
	}
	return runtime.Allocator{procedure = fail_proc, data = fd}
}

// ---------------------------------------------------------------------------
// Solve differential. tracking = 11 makes every word violate the monotone
// bound (a word is 10 per scalar), which disables the early exit, so the DP
// must equal the exhaustive minimum bit for bit.

@(test)
test_solve_matches_brute_force_when_pruning_is_disabled :: proc(t: ^testing.T) {
	rng := Rng{state = 20261215}
	measures := [?][]f64{{140}, {100, 180, 260}, {60}}
	for _ in 0 ..< 20 {
		sample := sample_make(&rng, 1 + rng_below(&rng, 9))
		defer sample_destroy(&sample)
		p := sample_paragraph(t, &sample)
		defer destroy(&p)
		n := word_count(&p)
		for preset in 0 ..< 2 {
			for mode in Mode {
				for ending in Ending {
					for adjacent in ([?]f64{0, 100}) {
						for measure in measures {
							o := differential_options(preset, mode, ending, adjacent)
							o.tracking = 11
							layout, st := solve(&p, measure, o, context.allocator)
							testing.expect_value(t, st, Status.Ok)
							if st != .Ok {
								continue
							}
							defer delete(layout.lines)
							check_partition(t, layout.lines, n)
							testing.expect_value(t, layout.cost, brute_force_min(&p, measure, o, 0))
							starts := starts_of(layout.lines)
							defer delete(starts)
							testing.expect_value(t, partition_cost(&p, measure, o, starts), layout.cost)
							if len(measure) == 1 {
								// Every prefix is reachable and every start is tried once.
								testing.expect_value(t, layout.candidates, u64(n * (n + 1) / 2))
							}
							if len(measure) == 1 && adjacent == 0 {
								ends := ref_dp_ends(&p, measure[0], o)
								defer delete(ends)
								testing.expect_value(t, len(ends), len(layout.lines))
								if len(ends) == len(layout.lines) {
									for line, k in layout.lines {
										testing.expect_value(t, line.end, ends[k])
									}
								}
							}
						}
					}
				}
			}
		}
	}
}

@(test)
test_exact_line_targets_match_brute_force :: proc(t: ^testing.T) {
	rng := Rng{state = 0xC0FFEE}
	for _ in 0 ..< 10 {
		sample := sample_make(&rng, 2 + rng_below(&rng, 7))
		defer sample_destroy(&sample)
		p := sample_paragraph(t, &sample)
		defer destroy(&p)
		n := word_count(&p)
		measure := []f64{140}
		for k in 1 ..= n {
			for preset in 0 ..< 2 {
				for mode in Mode {
					for adjacent in ([?]f64{0, 100}) {
						o := differential_options(preset, mode, .Fit, adjacent)
						o.tracking = 11
						o.lines = {.Exactly, u64(k)}
						layout, st := solve(&p, measure, o, context.allocator)
						testing.expect_value(t, st, Status.Ok)
						if st != .Ok {
							continue
						}
						defer delete(layout.lines)
						testing.expect_value(t, len(layout.lines), k)
						check_partition(t, layout.lines, n)
						testing.expect_value(t, layout.cost, brute_force_min(&p, measure, o, k))
					}
				}
			}
		}
	}
}

@(test)
test_ragged_target_matches_independent_greedy_height :: proc(t: ^testing.T) {
	rng := Rng{state = 0xBADC0DE}
	measures := [?][]f64{{100}, {80, 160, 240}, {200}, {70, 70, 400}}
	for _ in 0 ..< 12 {
		sample := sample_make(&rng, 1 + rng_below(&rng, 9))
		defer sample_destroy(&sample)
		p := sample_paragraph(t, &sample)
		defer destroy(&p)
		n := word_count(&p)
		for measure in measures {
			for mode in Mode {
				o := differential_options(1, mode, .Soft, 0)
				o.tracking = 11
				o.lines = {.Ragged, 0}
				layout, st := solve(&p, measure, o, context.allocator)
				testing.expect_value(t, st, Status.Ok)
				if st != .Ok {
					continue
				}
				defer delete(layout.lines)
				want := ref_greedy_height(sample.widths[:], 10, measure)
				testing.expect_value(t, len(layout.lines), want)
				check_partition(t, layout.lines, n)
				testing.expect_value(t, layout.cost, brute_force_min(&p, measure, o, want))
			}
		}
	}
}

// With the early exit enabled the DP may only skip hopeless starts: its
// result is a real partition, never cheaper than the exhaustive minimum, and
// its reported cost is the exact left-to-right sum of that partition.
@(test)
test_solve_with_pruning_is_consistent :: proc(t: ^testing.T) {
	rng := Rng{state = 0x5EED5}
	for _ in 0 ..< 20 {
		sample := sample_make(&rng, 1 + rng_below(&rng, 10))
		defer sample_destroy(&sample)
		p := sample_paragraph(t, &sample)
		defer destroy(&p)
		n := word_count(&p)
		measure := []f64{120 + f64(rng_below(&rng, 15)) * 10}
		for preset in 0 ..< 2 {
			for mode in Mode {
				for adjacent in ([?]f64{0, 100}) {
					o := differential_options(preset, mode, .Fit, adjacent)
					layout, st := solve(&p, measure, o, context.allocator)
					testing.expect_value(t, st, Status.Ok)
					if st != .Ok {
						continue
					}
					defer delete(layout.lines)
					check_partition(t, layout.lines, n)
					testing.expect(t, layout.cost >= brute_force_min(&p, measure, o, 0))
					starts := starts_of(layout.lines)
					defer delete(starts)
					testing.expect_value(t, partition_cost(&p, measure, o, starts), layout.cost)
					testing.expect(t, layout.candidates >= u64(n))
					testing.expect(t, layout.candidates <= u64(n * (n + 1) / 2))
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Pretty differential.

@(test)
test_pretty_matches_independent_reference :: proc(t: ^testing.T) {
	rng := Rng{state = 0xFEEDFACE}
	tails := [?]u64{0, 1, 2, 3, 4, 100, max(u64)}
	multipliers := [?]f64{0, 1, 4}
	fractions := [?]f64{0, 1.0 / 3.0, 0.5, 1}
	orphans := [?]f64{0, 37, 10000}
	for _ in 0 ..< 50 {
		sample := sample_make(&rng, 1 + rng_below(&rng, 12))
		defer sample_destroy(&sample)
		p := sample_paragraph(t, &sample)
		defer destroy(&p)
		for _ in 0 ..< 12 {
			max_width := f64(40 + rng_below(&rng, 261))
			po := Pretty_Options {
				max_tail_lines       = tails[rng_below(&rng, len(tails))],
				orphan_penalty       = orphans[rng_below(&rng, len(orphans))],
				last_line_multiplier = multipliers[rng_below(&rng, len(multipliers))],
				short_last_fraction  = fractions[rng_below(&rng, len(fractions))],
			}
			got, st := pretty_breaks(&p, max_width, po, context.allocator)
			testing.expect_value(t, st, Status.Ok)
			defer delete(got)
			want := ref_pretty(sample.widths[:], 10, max_width, po)
			defer delete(want)
			testing.expect_value(t, len(got), len(want))
			if len(got) == len(want) {
				for b, k in got {
					testing.expect_value(t, b, want[k])
				}
			}
		}
	}
}

@(test)
test_pretty_nonfinite_scores_keep_greedy :: proc(t: ^testing.T) {
	p := make_par(t, "aaaaaa bbbbbb cccccc go")
	defer destroy(&p)
	// Every re-balanced total is NaN or +inf, so no terminal cell turns finite.
	for multiplier in ([?]f64{nan_value(), positive_infinity()}) {
		po := default_pretty_options()
		po.last_line_multiplier = multiplier
		breaks, st := pretty_breaks(&p, 210, po, context.allocator)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, len(breaks), 2)
		if len(breaks) == 2 {
			testing.expect_value(t, breaks[0], Break{0, 3})
			testing.expect_value(t, breaks[1], Break{3, 4})
		}
		delete(breaks)
	}
}

@(test)
test_pretty_threshold_and_options_keep_greedy :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cc")
	defer destroy(&p)
	// Width 40: greedy is [0,1) [1,2) [2,3); last width 20 == 40 * 0.5.
	po := default_pretty_options()
	po.short_last_fraction = 0.5
	breaks, st := pretty_breaks(&p, 40, po, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(breaks), 3)
	for b, i in breaks {
		testing.expect_value(t, b, Break{i, i + 1})
	}
	delete(breaks)

	// A zero fraction never counts a last line as short.
	q := make_par(t, "aaaaaa bbbbbb cccccc go")
	defer destroy(&q)
	po.short_last_fraction = 0
	breaks, st = pretty_breaks(&q, 210, po, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(breaks), 2)
	if len(breaks) == 2 {
		testing.expect_value(t, breaks[0], Break{0, 3})
		testing.expect_value(t, breaks[1], Break{3, 4})
	}
	delete(breaks)
}

// ---------------------------------------------------------------------------
// Hand-derived per-line fitting. "aaaa bbbb cccc" at ten pixels per scalar:
// words 40, gap 10, so natural(0,2) = 90 with one opportunity. Preset
// word_spacing_only: stretch 0.6, shrink 0.25, space 10.

@(test)
test_fit_fitness_classes_at_thresholds :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cccc")
	defer destroy(&p)
	o := word_spacing_only()
	line: Line
	Case :: struct {
		start, end: int,
		width:      f64,
		fitness:    u8,
	}
	// Two words: capacity 6 stretching, 2.5 shrinking. One word: no capacity.
	cases := [?]Case {
		{0, 2, 88.7, 0}, // -0.52 < -0.5
		{0, 2, 88.75, 1}, // exactly -0.5 is not below -0.5
		{0, 2, 93, 1}, // exactly 0.5
		{0, 2, 93.0001, 2},
		{0, 2, 96, 2}, // exactly 1
		{0, 2, 96.5, 3},
		{0, 1, 40, 1}, // zero capacity, zero delta
		{0, 1, 50, 3}, // zero capacity, positive delta: +infinity
		{0, 1, 30, 0}, // zero capacity, negative delta: -infinity
	}
	for c in cases {
		fit(&p, c.start, c.end, c.width, o, false, &line)
		testing.expect_value(t, line.fitness, c.fitness)
	}
}

@(test)
test_fit_pins_costs_and_finishing :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cccc")
	defer destroy(&p)
	o := word_spacing_only()
	line: Line

	// Exact fit at ratio 0.5: spacing 3, strain 100 * 0.125, cost 1 + 12.5.
	fit(&p, 0, 2, 93, o, false, &line)
	testing.expect_value(t, line.natural, 90.0)
	testing.expect_value(t, line.word_spacing, 3.0)
	testing.expect_value(t, line.residual, 0.0)
	testing.expect_value(t, line.relaxed, false)
	testing.expect_value(t, line.cost, 13.5)
	testing.expect_value(t, line.last, false)

	// Beyond the stretch limit: finishing relaxes the spacing to 10 and
	// snaps the residual to zero, but ordinary Balanced search rejects it.
	fit(&p, 0, 2, 100, o, false, &line)
	testing.expect_value(t, line.word_spacing, 10.0)
	testing.expect_value(t, line.residual, 0.0)
	testing.expect_value(t, line.relaxed, true)
	testing.expect_value(t, line.cost, positive_infinity())
	// The emergency pass prices it: 100 * (10 / max(10, 6 + min(15, 10)))^3.
	fit(&p, 0, 2, 100, o, true, &line)
	testing.expect_value(t, line.cost, 25.4140625)

	// Shrinking past the limit at width 85 leaves residual -2.5.
	fit(&p, 0, 2, 85, o, false, &line)
	testing.expect_value(t, line.word_spacing, -2.5)
	testing.expect_value(t, line.residual, -2.5)
	testing.expect_value(t, line.relaxed, false)
	testing.expect_value(t, line.cost, positive_infinity())
	fit(&p, 0, 2, 85, o, true, &line)
	testing.expect_value(t, line.cost, 1062891.625) // ((1 + 195.3125*2) + 1e6 + 6.25e4)
	strict := o
	strict.mode = .Strict
	fit(&p, 0, 2, 85, strict, false, &line)
	testing.expect_value(t, line.residual, -2.5)
	testing.expect_value(t, line.relaxed, false)
	testing.expect_value(t, line.cost, 10826.0) // ((1 + 100*2) + 1e4 + 6.25*100)

	// A paragraph-wide last line that starts at zero pays no ending.
	fit(&p, 0, 3, 400, o, false, &line)
	testing.expect_value(t, line.last, true)
	testing.expect_value(t, line.word_spacing, 0.0)
	testing.expect_value(t, line.cost, 1.0)
}

@(test)
test_fit_last_line_ending_after_first_line :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cccc")
	defer destroy(&p)
	line: Line
	// Soft: 300 * ((0.33*200 - 40)/200)^2 on top of cost 1.
	fit(&p, 2, 3, 200, word_spacing_only(), false, &line)
	testing.expect_value(t, line.last, true)
	testing.expect_value(t, line.word_spacing, 0.0)
	testing.expect(t, abs(line.cost - 6.07) < 1e-9)
	// Fit: (300/300) * 100 * ((0.33*200 - 40)/10)^3 on top of cost 1.
	fit(&p, 2, 3, 200, default_options(), false, &line)
	testing.expect(t, abs(line.cost - 1758.6) < 1e-6)
}

@(test)
test_emergency_retry_after_ordinary_pass_fails :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cccc")
	defer destroy(&p)
	o := word_spacing_only()
	o.lines = {.Exactly, 1}
	layout, st := solve(&p, []f64{100}, o, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer delete(layout.lines)
	testing.expect_value(t, len(layout.lines), 1)
	if len(layout.lines) == 1 {
		testing.expect_value(t, layout.lines[0].start, 0)
		testing.expect_value(t, layout.lines[0].end, 3)
		testing.expect_value(t, layout.lines[0].last, true)
		testing.expect_value(t, layout.lines[0].residual, -35.0)
	}
	// Three fitted candidates in each of the two passes; the second pass only
	// refits from prefix zero because other prefixes sit in the wrong row.
	testing.expect_value(t, layout.candidates, u64(6))
	// ((1 + 100*2.75^3*2) + (1e6 + 35^2 * 1e4)) + 0
	testing.expect_value(t, layout.cost, 13254160.375)
}

// ---------------------------------------------------------------------------
// Boundaries.

@(test)
test_single_word_layout_is_exact :: proc(t: ^testing.T) {
	p := make_par(t, "hello")
	defer destroy(&p)
	layout, st := solve(&p, []f64{100}, default_options(), context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer delete(layout.lines)
	testing.expect_value(t, layout.candidates, u64(1))
	testing.expect_value(t, layout.cost, 1.0)
	testing.expect_value(t, len(layout.lines), 1)
	if len(layout.lines) == 1 {
		want := Line {
			start    = 0,
			end      = 1,
			width    = 100,
			natural  = 50,
			cost     = 1,
			last     = true,
			fitness  = 1,
		}
		testing.expect_value(t, layout.lines[0], want)
	}
}

@(test)
test_exact_target_equal_to_word_count_gives_singletons :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cccc dddd")
	defer destroy(&p)
	o := word_spacing_only()
	o.lines = {.Exactly, 4}
	layout, st := solve(&p, []f64{1000}, o, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer delete(layout.lines)
	testing.expect_value(t, len(layout.lines), 4)
	for line, i in layout.lines {
		testing.expect_value(t, line.start, i)
		testing.expect_value(t, line.end, i + 1)
	}

	// A target above the word count is the unconstrained search.
	o.lines = {.Exactly, 99}
	oversized, st2 := solve(&p, []f64{1000}, o, context.allocator)
	testing.expect_value(t, st2, Status.Ok)
	defer delete(oversized.lines)
	o.lines = {.None, 0}
	unconstrained, st3 := solve(&p, []f64{1000}, o, context.allocator)
	testing.expect_value(t, st3, Status.Ok)
	defer delete(unconstrained.lines)
	testing.expect(t, layouts_equal(oversized, unconstrained))
}

@(test)
test_errors_return_zero_layouts_and_keep_the_paragraph :: proc(t: ^testing.T) {
	p := make_par(t, "hello world")
	defer destroy(&p)
	before := natural(&p, 0, 2)

	bad_tag := u8(9)
	bad_mode := default_options()
	bad_mode.mode = transmute(Mode)bad_tag
	bad_ending := default_options()
	bad_ending.ending = transmute(Ending)bad_tag
	bad_kind := default_options()
	bad_kind.lines.kind = transmute(Line_Count_Kind)bad_tag
	zero_lines := default_options()
	zero_lines.lines = {.Exactly, 0}
	bad_policy := default_options()
	bad_policy.widow_penalty = -1

	Case :: struct {
		measure: []f64,
		options: Options,
		status:  Status,
	}
	cases := [?]Case {
		{[]f64{100}, bad_mode, .Invalid_Input},
		{[]f64{100}, bad_ending, .Invalid_Input},
		{[]f64{100}, bad_kind, .Invalid_Input},
		{nil, default_options(), .Measure},
		{[]f64{100, -1}, default_options(), .Measure},
		{[]f64{100}, zero_lines, .Line_Count},
		{[]f64{100}, bad_policy, .Policy},
	}
	for c in cases {
		layout, st := solve(&p, c.measure, c.options, context.allocator)
		testing.expect_value(t, st, c.status)
		testing.expect(t, layout.lines == nil)
		testing.expect_value(t, layout.cost, 0.0)
		testing.expect_value(t, layout.candidates, u64(0))
	}
	testing.expect_value(t, natural(&p, 0, 2), before)

	// An unfinished gap is rejected before any width is looked at.
	q: Paragraph
	init(&q, 10, context.allocator)
	defer destroy(&q)
	testing.expect_value(t, push_word(&q, 20, 2, 0), Status.Ok)
	testing.expect_value(t, push_gap(&q, 10, 1), Status.Ok)
	layout, st := solve(&q, nil, default_options(), context.allocator)
	testing.expect_value(t, st, Status.Invalid_Input)
	testing.expect(t, layout.lines == nil)
	testing.expect(t, q.pending_gap)
	testing.expect_value(t, word_count(&q), 1)
}

@(test)
test_builder_and_setter_limits :: proc(t: ^testing.T) {
	// No allocator procedure: growth cannot run, nothing changes.
	p: Paragraph
	init(&p, 10, runtime.Allocator{})
	testing.expect_value(t, push_word(&p, 1, 1, 0), Status.Invalid_Input)
	testing.expect_value(t, word_count(&p), 0)
	testing.expect(t, p.storage == nil)
	destroy(&p)

	// The word counter refuses to pass max(int).
	q: Paragraph
	init(&q, 10, context.allocator)
	q.n = max(int)
	q.pending_gap = true
	testing.expect_value(t, push_word(&q, 1, 1, 0), Status.Overflow)
	testing.expect_value(t, q.n, max(int))
	testing.expect(t, q.pending_gap)
	q.n = 0
	q.pending_gap = false
	destroy(&q)

	// Growth past max(int) bytes overflows before any allocation or write.
	dummy: [9]f64
	max_rows := max(int) / ROW_SIZE
	r: Paragraph
	init(&r, 10, context.allocator)
	r.storage = ([^][9]f64)(&dummy)[:max_rows]
	r.n = max_rows
	r.pending_gap = true
	testing.expect_value(t, push_word(&r, 1, 1, 0), Status.Overflow)
	testing.expect_value(t, r.n, max_rows)
	testing.expect(t, r.pending_gap)
	r.storage = nil
	r.n = 0
	r.pending_gap = false
	destroy(&r)

	// Setter indices: valid only inside 0 <= i < n.
	e: Paragraph
	init(&e, 10, context.allocator)
	defer destroy(&e)
	testing.expect_value(t, set_start_hang(&e, 0, 1), Status.Invalid_Input)
	testing.expect_value(t, set_end_hang(&e, 0, 1), Status.Invalid_Input)
	testing.expect_value(t, push_word(&e, 20, 2, 0), Status.Ok)
	testing.expect_value(t, set_start_hang(&e, 0, 1), Status.Ok)
	testing.expect_value(t, set_end_hang(&e, 0, 1), Status.Ok)
	testing.expect_value(t, set_start_hang(&e, 1, 1), Status.Invalid_Input)
	testing.expect_value(t, set_end_hang(&e, max(int), 1), Status.Invalid_Input)
	testing.expect_value(t, set_end_hang(&e, min(int), 1), Status.Invalid_Input)

	// An empty paragraph accepts empty optical arrays, then closes to appends.
	z: Paragraph
	init(&z, 10, context.allocator)
	defer destroy(&z)
	testing.expect_value(t, set_protrusions(&z, nil, nil), Status.Ok)
	testing.expect_value(t, push_word(&z, 10, 1, 0), Status.Invalid_Input)
	testing.expect_value(t, word_count(&z), 0)
}

// ---------------------------------------------------------------------------
// Integration through the callback data pointer and optical margins.

Font :: struct {
	narrow, wide, gap: f64,
}

font_measure :: proc(text: string, data: rawptr) -> f64 {
	font := (^Font)(data)
	total: f64 = 0
	for r in text {
		switch r {
		case ' ':
			total += font.gap
		case 'i', 'l', 't', '.', ',':
			total += font.narrow
		case:
			total += font.wide
		}
	}
	return total
}

PANGRAM := [?]string {
	"The", "quick,", "brown", "fox", "jumps", "over", "the", "lazy", "dog.",
	"Pack", "my", "box", "with", "five", "dozen", "liquor", "jugs.",
}

@(test)
test_integration_proportional_font_layout_and_pretty :: proc(t: ^testing.T) {
	font := Font{4, 9, 5}
	text: [dynamic]u8
	defer delete(text)
	widths: [dynamic]f64
	defer delete(widths)
	for word, i in PANGRAM {
		if i > 0 {
			append(&text, ' ')
		}
		append_string(&text, word)
		append(&widths, font_measure(word, &font))
	}
	p: Paragraph
	testing.expect_value(t, from_text(&p, string(text[:]), font_measure, &font, context.allocator), Status.Ok)
	defer destroy(&p)
	n := len(PANGRAM)
	testing.expect_value(t, word_count(&p), n)
	testing.expect_value(t, space(&p), 5.0)

	// Natural widths agree with an independent sum at every span.
	for a in 0 ..< n {
		for b in a + 1 ..= n {
			testing.expect_value(t, natural(&p, a, b), ref_natural(widths[:], 5, a, b))
		}
	}

	o := default_options()
	for target in ([?]f64{120, 200, 240, 400}) {
		layout, st := solve(&p, []f64{target}, o, context.allocator)
		testing.expect_value(t, st, Status.Ok)
		if st != .Ok {
			continue
		}
		defer delete(layout.lines)
		check_partition(t, layout.lines, n)
		for line in layout.lines {
			testing.expect_value(t, line.natural, ref_natural(widths[:], 5, line.start, line.end))
			testing.expect_value(t, line.width, target)
			// Hang of a trailing "," or "." is one narrow glyph, scaled by o.hanging.
			last_word := PANGRAM[line.end - 1]
			hang: f64 = 0
			if last_word[len(last_word) - 1] == '.' || last_word[len(last_word) - 1] == ',' {
				hang = 4
			}
			testing.expect_value(t, line.hanging, hang * o.hanging)
			testing.expect_value(t, line.opening, 0.0)
			if !line.last {
				drawn := set_width(line, &p)
				want := line.width + line.hanging + line.opening - line.residual
				testing.expect(t, abs(drawn - want) < 1e-6)
			}
		}

		breaks, pst := pretty_breaks(&p, target, default_pretty_options(), context.allocator)
		testing.expect_value(t, pst, Status.Ok)
		defer delete(breaks)
		want := ref_pretty(widths[:], 5, target, default_pretty_options())
		defer delete(want)
		testing.expect_value(t, len(breaks), len(want))
		if len(breaks) == len(want) {
			for b, k in breaks {
				testing.expect_value(t, b, want[k])
			}
		}
	}
}

@(test)
test_integration_protrusions_replace_hang_and_opening :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb. cccc dddd eeee ffff gggg")
	defer destroy(&p)
	n := word_count(&p)
	start_prot := make([]f64, n)
	end_prot := make([]f64, n)
	defer delete(start_prot)
	defer delete(end_prot)
	for i in 0 ..< n {
		start_prot[i] = 2
		end_prot[i] = 3
	}
	testing.expect_value(t, set_protrusions(&p, start_prot, end_prot), Status.Ok)
	// The arrays are copied: later edits to the inputs change nothing.
	start_prot[0] = 99
	end_prot[0] = 99

	o := default_options()
	layout, st := solve(&p, []f64{100}, o, context.allocator)
	testing.expect_value(t, st, Status.Ok)
	defer delete(layout.lines)
	check_partition(t, layout.lines, n)
	for line in layout.lines {
		// "bbbb." hangs 10 * o.hanging, a plain word 0, so the protrusion 3 wins
		// only when it is larger; the opening always uses the start protrusion.
		own: f64 = 0
		if line.end - 1 == 1 {
			own = 10
		}
		want_hang := max(own * o.hanging, 3 * o.protrusion)
		testing.expect_value(t, line.hanging, want_hang)
		testing.expect_value(t, line.opening, 2 * o.protrusion)
	}
}

// ---------------------------------------------------------------------------
// Allocation failures across configurations.

@(test)
test_solve_allocation_failures_across_configurations :: proc(t: ^testing.T) {
	p := make_par(t, "aaaa bbbb cccc dddd eeee")
	defer destroy(&p)
	before := natural(&p, 0, 5)
	configs: [4]Options
	configs[0] = word_spacing_only()
	configs[1] = word_spacing_only()
	configs[1].lines = {.Exactly, 3}
	configs[2] = word_spacing_only()
	configs[2].lines = {.Ragged, 0}
	configs[3] = default_options()
	configs[3].adjacent_penalty = 100
	for o in configs {
		reference, rst := solve(&p, []f64{100}, o, context.allocator)
		testing.expect_value(t, rst, Status.Ok)
		defer delete(reference.lines)
		// Costs, predecessors, reachable list, result: four allocations.
		for k in 0 ..= 4 {
			track: mem.Tracking_Allocator
			fd: Fail_Data
			bad := make_failing(&track, &fd, k)
			layout, st := solve(&p, []f64{100}, o, bad)
			if k < 4 {
				testing.expect_value(t, st, Status.Allocation_Failed)
				testing.expect(t, layout.lines == nil)
				testing.expect_value(t, layout.cost, 0.0)
				testing.expect_value(t, layout.candidates, u64(0))
				testing.expect(t, fd.failed)
				// The paragraph is untouched and a retry matches the reference.
				retry, rst2 := solve(&p, []f64{100}, o, context.allocator)
				testing.expect_value(t, rst2, Status.Ok)
				testing.expect(t, layouts_equal(retry, reference))
				delete(retry.lines)
			} else {
				testing.expect_value(t, st, Status.Ok)
				testing.expect(t, !fd.failed)
				testing.expect(t, layouts_equal(layout, reference))
				delete(layout.lines, bad)
			}
			leak_check(t, &track)
		}
		testing.expect_value(t, natural(&p, 0, 5), before)
	}
}

Pretty_Alloc_Case :: struct {
	text:        string,
	width:       f64,
	allocations: int,
}

@(test)
test_pretty_allocation_failures_by_path :: proc(t: ^testing.T) {
	cases := [?]Pretty_Alloc_Case {
		{"hello world today", 120, 1}, // greedy kept
		{"aaaaaa bbbbbb cccccc go", 0, 1}, // one range per word
		{"aaaaaa bbbbbb cccccc go", 1000, 1}, // one line
		{"aaaaaa bbbbbb cccccc go", 210, 3}, // greedy, costs, predecessors
	}
	for c in cases {
		p := make_par(t, c.text)
		defer destroy(&p)
		reference, rst := pretty_breaks(&p, c.width, default_pretty_options(), context.allocator)
		testing.expect_value(t, rst, Status.Ok)
		defer delete(reference)
		for k in 0 ..= c.allocations {
			track: mem.Tracking_Allocator
			fd: Fail_Data
			bad := make_failing(&track, &fd, k)
			breaks, st := pretty_breaks(&p, c.width, default_pretty_options(), bad)
			if k < c.allocations {
				testing.expect_value(t, st, Status.Allocation_Failed)
				testing.expect(t, breaks == nil)
				testing.expect(t, fd.failed)
			} else {
				testing.expect_value(t, st, Status.Ok)
				testing.expect(t, !fd.failed)
				testing.expect(t, slice.equal(breaks, reference))
				delete(breaks, bad)
			}
			leak_check(t, &track)
		}
	}
}

@(test)
test_from_text_failure_keeps_pending_state_and_success_resets_it :: proc(t: ^testing.T) {
	p: Paragraph
	init(&p, 10, context.allocator)
	defer destroy(&p)
	testing.expect_value(t, push_word(&p, 20, 2, 0), Status.Ok)
	testing.expect_value(t, push_gap(&p, 10, 1), Status.Ok)

	track: mem.Tracking_Allocator
	fd: Fail_Data
	bad := make_failing(&track, &fd, 0)
	testing.expect_value(t, from_text(&p, "one two", mono_measure, nil, bad), Status.Allocation_Failed)
	testing.expect(t, p.pending_gap)
	testing.expect_value(t, word_count(&p), 1)
	testing.expect_value(t, natural(&p, 0, 1), 20.0)
	leak_check(t, &track)

	// Empty text needs no allocation even from a failing allocator.
	track2: mem.Tracking_Allocator
	fd2: Fail_Data
	bad2 := make_failing(&track2, &fd2, 0)
	testing.expect_value(t, from_text(&p, " \t ", mono_measure, nil, bad2), Status.Ok)
	testing.expect_value(t, fd2.count, 0)
	testing.expect(t, p.storage == nil)
	testing.expect(t, !p.pending_gap)
	testing.expect(t, is_empty(&p))
	leak_check(t, &track2)

	// A replaced owner forgets earlier protrusions.
	q: Paragraph
	init(&q, 10, context.allocator)
	defer destroy(&q)
	testing.expect_value(t, push_word(&q, 20, 2, 0), Status.Ok)
	testing.expect_value(t, set_protrusions(&q, []f64{1}, []f64{1}), Status.Ok)
	testing.expect(t, q.has_protrusions)
	testing.expect_value(t, from_text(&q, "x y", mono_measure, nil, context.allocator), Status.Ok)
	testing.expect(t, !q.has_protrusions)
	testing.expect_value(t, push_word(&q, 10, 1, 0), Status.Invalid_Input) // missing gap, not protrusions
	testing.expect_value(t, push_gap(&q, 10, 1), Status.Ok)
	testing.expect_value(t, push_word(&q, 10, 1, 0), Status.Ok)
	testing.expect_value(t, word_count(&q), 3)
}

@(test)
test_independent_allocators_and_owned_results :: proc(t: ^testing.T) {
	para_track, result_track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&para_track, context.allocator)
	mem.tracking_allocator_init(&result_track, context.allocator)
	para_alloc := mem.tracking_allocator(&para_track)
	result_alloc := mem.tracking_allocator(&result_track)

	p: Paragraph
	testing.expect_value(t, from_text(&p, "aaaa bbbb cccc dddd eeee", mono_measure, nil, para_alloc), Status.Ok)
	layout, st := solve(&p, []f64{100}, word_spacing_only(), result_alloc)
	testing.expect_value(t, st, Status.Ok)
	breaks, bst := pretty_breaks(&p, 100, default_pretty_options(), result_alloc)
	testing.expect_value(t, bst, Status.Ok)
	// Each allocator saw only its own live blocks.
	testing.expect_value(t, len(para_track.allocation_map), 1)
	testing.expect_value(t, len(result_track.allocation_map), 2)

	destroy(&p)
	testing.expect_value(t, len(para_track.allocation_map), 0)
	// Results are independent of the destroyed paragraph.
	check_partition(t, layout.lines, 5)
	testing.expect(t, len(breaks) > 0)
	delete(layout.lines, result_alloc)
	delete(breaks, result_alloc)
	leak_check(t, &para_track)
	leak_check(t, &result_track)
}
