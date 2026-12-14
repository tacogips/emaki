// Total-fit solver: per-line fitting and the dynamic program over breaks.
//
// Port of crates/emaki-core/src/justify/solve.rs at Emaki
// 6937479572a8e8fa83aecd514469fa73a44d409d. Adapted from Anomaly's Rune
// (https://github.com/anomalyco/rune, MIT, Copyright Anomaly), rune-justify,
// via Emaki emaki-core::justify. Floating point operation order follows the
// Rust source exactly (left associative, no fused multiply-add).
package justify

import "base:runtime"

@(private)
CUBE_ROOT_2 :: 1.2599210498948732

@(private)
sign_of :: #force_inline proc "contextless" (v: f64) -> f64 {
	if v > 0 {
		return 1
	}
	if v < 0 {
		return -1
	}
	return 0
}

@(private)
overflow_cost :: proc "contextless" (residual: f64, mode: Mode) -> f64 {
	switch mode {
	case .Balanced:
		return 1e6 + residual * residual * 1e4
	case .Strict:
		return 1e4 + residual * residual * 100.0
	}
	return 0
}

@(private)
positive_infinity :: #force_inline proc "contextless" () -> f64 {
	return transmute(f64)u64(0x7FF0000000000000)
}

@(private)
valid_options_tags :: proc "contextless" (o: Options) -> bool {
	return o.mode <= .Strict && o.ending <= .Fit && o.lines.kind <= .Ragged
}

// Validates in the Rust order. Invalid_Input covers structural misuse that
// the Rust type system excludes (unfinished gap, invalid enum tags).
@(private)
validate :: proc(p: ^Paragraph, measure: []f64, o: Options) -> Status {
	if p.pending_gap || !valid_options_tags(o) {
		return .Invalid_Input
	}
	if len(measure) == 0 {
		return .Measure
	}
	for w in measure {
		if !is_finite(w) || w <= 0 {
			return .Measure
		}
	}
	if o.lines.kind == .Exactly && o.lines.count == 0 {
		return .Line_Count
	}
	numeric := [11]f64 {
		o.stretch,
		o.shrink,
		o.tracking,
		o.compression_penalty,
		o.emergency_stretch,
		o.hanging,
		o.opening,
		o.protrusion,
		o.adjacent_penalty,
		o.last_line,
		o.widow_penalty,
	}
	for v in numeric {
		if !is_finite(v) || v < 0 {
			return .Policy
		}
	}
	fractions := [5]f64{o.shrink, o.last_line, o.hanging, o.opening, o.protrusion}
	for v in fractions {
		if v > 1 {
			return .Policy
		}
	}
	if p.n > 0 && !(p.space > 0 && is_finite(p.space)) {
		return .Space
	}
	return .Ok
}

// Scores the line of words start..<end set to `width` into `out`.
@(private)
fit :: proc(p: ^Paragraph, start, end: int, width: f64, o: Options, emergency: bool, out: ^Line) {
	gaps := opportunities(p, start, end)
	chars := characters(p, start, end)
	nat := natural(p, start, end)
	last := end == p.n
	end_prot: f64 = 0
	if p.has_protrusions {
		end_prot = p.storage[end - 1][COL_END_PROT]
	}
	hanging := rust_max(p.storage[end - 1][COL_END_HANG] * o.hanging, end_prot * o.protrusion)
	opening: f64
	if p.has_protrusions {
		opening = p.storage[start][COL_START_PROT] * o.protrusion
	} else {
		opening = p.storage[start][COL_START_HANG] * o.opening
	}
	target := (width + hanging) + opening
	delta: f64
	if last && nat <= target {
		delta = 0
	} else {
		delta = target - nat
	}
	factor := o.stretch if delta >= 0 else o.shrink
	space_budget := (gaps * p.space) * factor
	track_budget := chars * o.tracking
	capacity := space_budget + track_budget
	ratio: f64 = 0
	if capacity != 0 {
		ratio = rust_min(abs(delta) / capacity, 1)
	}
	s := sign_of(delta)
	word_spacing: f64 = 0
	if gaps > 0 {
		word_spacing = ((s * ratio) * space_budget) / gaps
	}
	tracking := (s * ratio) * o.tracking
	residual := delta - ((s * ratio) * capacity)
	strain: f64
	if emergency && delta > 0 {
		strain = 100.0 * cube(delta / rust_max(p.space, capacity + rust_min(width * o.emergency_stretch, gaps * p.space)))
	} else if o.mode == .Balanced {
		strain = 100.0 * cube(ratio + abs(residual) / rust_max(rust_max(capacity, gaps * p.space), p.space))
	} else {
		strain = cube(ratio) * 100.0
	}
	missing := rust_max(o.last_line * width - nat, 0)
	ending: f64 = 0
	if last && start > 0 {
		switch o.ending {
		case .Fit:
			scaled := 100.0 * cube(missing / rust_max(p.space, ((gaps * p.space) * o.stretch) + track_budget))
			ending = (o.widow_penalty / 300.0) * rust_min(scaled, 10000.0)
		case .Soft:
			frac := missing / width
			ending = o.widow_penalty * (frac * frac)
		}
	}
	unbounded: f64
	if capacity != 0 {
		unbounded = delta / capacity
	} else if delta == 0 {
		unbounded = 0
	} else {
		unbounded = s * positive_infinity()
	}
	fitness: u8 = 3
	if unbounded < -0.5 {
		fitness = 0
	} else if unbounded <= 0.5 {
		fitness = 1
	} else if unbounded <= 1.0 {
		fitness = 2
	}
	out^ = Line {
		start        = start,
		end          = end,
		width        = width,
		natural      = nat,
		word_spacing = word_spacing,
		tracking     = tracking,
		hanging      = hanging,
		opening      = opening,
		residual     = residual,
		relaxed      = false,
		cost         = 0,
		last         = last,
		fitness      = fitness,
	}
	finish(out, p, o)
	remaining := out.residual
	failure: f64 = 0
	if abs(remaining) > 0.01 {
		mode := o.mode if remaining < 0 else Mode.Strict
		failure = overflow_cost(remaining, mode)
	}
	multiplier := o.compression_penalty if delta < 0 else 1.0
	out.cost = ((1.0 + strain * multiplier) + failure) + ending
	if o.mode == .Balanced &&
	   o.emergency_stretch > 0 &&
	   !emergency &&
	   (delta > capacity * CUBE_ROOT_2 + 0.01 || abs(remaining) > 0.01) {
		out.cost = positive_infinity()
	}
}

// Finishes a candidate before scoring: spaces open to complete a line, or
// close only within the shrink limit.
@(private)
finish :: proc(line: ^Line, p: ^Paragraph, o: Options) {
	gaps := opportunities(p, line.start, line.end)
	if o.mode == .Strict || gaps == 0 || line.residual == 0 {
		return
	}
	spacing := rust_max(-p.space * o.shrink, line.word_spacing + line.residual / gaps)
	adjustment := spacing - line.word_spacing
	line.relaxed = abs(adjustment) > 1e-9
	line.residual -= adjustment * gaps
	if abs(line.residual) < 1e-9 {
		line.residual = 0
	}
	line.word_spacing = spacing
}

@(private)
Shape :: struct {
	widths:      []f64,
	fitnesses:   int,
	lines:       int,
	states:      int,
	origin:      int,
	open:        int,
	finals_from: int,
	finals:      int,
	widest:      f64,
}

// Dimensions of the slot grid; false on arithmetic overflow.
@(private)
make_shape :: proc(widths: []f64, o: Options, target: int) -> (s: Shape, ok: bool) {
	fitnesses := 4 if o.adjacent_penalty != 0 else 1
	lines := len(widths)
	if target > 0 {
		lines = target + 1
	}
	states: int
	states, ok = checked_mul(fitnesses, lines)
	if !ok {
		return
	}
	s.widths = widths
	s.fitnesses = fitnesses
	s.lines = lines
	s.states = states
	s.origin = 1 if fitnesses == 4 else 0
	s.open = target if target > 0 else lines
	s.finals_from = target * fitnesses
	s.finals = fitnesses if target > 0 else states
	widest: f64 = 0
	for w in widths {
		widest = rust_max(widest, w)
	}
	s.widest = widest
	return
}

@(private)
shape_width :: #force_inline proc(s: ^Shape, l: int) -> f64 {
	return s.widths[min(l, len(s.widths) - 1)]
}

@(private)
shape_next :: #force_inline proc(s: ^Shape, l: int) -> int {
	return min(l + 1, s.lines - 1)
}

// Target line count: 0 means unconstrained.
@(private)
target_lines :: proc(p: ^Paragraph, widths: []f64, o: Options) -> int {
	n := p.n
	switch o.lines.kind {
	case .None:
		return 0
	case .Exactly:
		if o.lines.count <= u64(n) {
			return int(o.lines.count)
		}
		return 0
	case .Ragged:
		lines := 0
		start := 0
		for start < n {
			end := start + 1
			for end < n && natural(p, start, end + 1) <= widths[min(lines, len(widths) - 1)] {
				end += 1
			}
			lines += 1
			start = end
		}
		return lines
	}
	return 0
}

@(private)
any_finite :: proc(costs: []f64, from, count: int) -> bool {
	inf := positive_infinity()
	for c in costs[from:from + count] {
		if c != inf {
			return true
		}
	}
	return false
}

@(private)
cheapest :: proc(costs: []f64, from, count: int) -> int {
	best := from
	for i in from + 1 ..< from + count {
		if costs[i] < costs[best] {
			best = i
		}
	}
	return best
}

// Computes the optimal line breaks at `measure` (one width, or one per line
// with the last repeating). Results own `layout.lines`: release a nonempty
// success with delete(layout.lines, allocator). Errors return a zero layout.
solve :: proc(
	p: ^Paragraph,
	measure: []f64,
	o: Options,
	allocator: runtime.Allocator,
) -> (
	layout: Layout,
	status: Status,
) {
	if status = validate(p, measure, o); status != .Ok {
		return
	}
	n := p.n
	if n == 0 {
		return
	}
	s, shape_ok := make_shape(measure, o, target_lines(p, measure, o))
	if !shape_ok {
		return {}, .Overflow
	}
	rows, rows_ok := checked_add(n, 1)
	if !rows_ok {
		return {}, .Overflow
	}
	cells, cells_ok := checked_mul(rows, s.states)
	if !cells_ok {
		return {}, .Overflow
	}

	costs, st := alloc_slice(f64, cells, allocator)
	if st != .Ok {
		return {}, st
	}
	defer delete(costs, allocator)
	previous: []int
	previous, st = alloc_slice(int, cells, allocator)
	if st != .Ok {
		return {}, st
	}
	defer delete(previous, allocator)
	reachable: []int
	reachable, st = alloc_slice(int, rows, allocator)
	if st != .Ok {
		return {}, st
	}
	defer delete(reachable, allocator)

	inf := positive_infinity()
	for i in 0 ..< len(costs) {
		costs[i] = inf
	}

	candidates: u64 = 0
	scratch: Line
	emergency := false

	max_opening: f64 = 0
	if p.has_protrusions {
		for i in 0 ..< n {
			max_opening = rust_max(max_opening, p.storage[i][COL_START_PROT] * o.protrusion)
		}
	} else {
		for i in 0 ..< n {
			max_opening = rust_max(max_opening, p.storage[i][COL_START_HANG] * o.opening)
		}
	}

	monotone := true
	for i in 0 ..< n {
		width := prefix_w(p, i + 1) - prefix_w(p, i)
		spaces := prefix_i(p, i + 1) - prefix_i(p, i)
		chars := prefix_c(p, i + 1) - prefix_c(p, i)
		if !(width - ((spaces * p.space) * o.shrink) >= chars * o.tracking) {
			monotone = false
			break
		}
	}
	if monotone {
		for i in 1 ..< n {
			width := p.storage[i][COL_G] - p.storage[i - 1][COL_G]
			spaces := p.storage[i][COL_O] - p.storage[i - 1][COL_O]
			if !(width - ((spaces * p.space) * o.shrink) >= 1.0 * o.tracking) {
				monotone = false
				break
			}
		}
	}
	balanced_first := o.mode == .Balanced && o.emergency_stretch > 0

	for pass in 0 ..< 2 {
		emergency = pass == 1
		if pass > 0 {
			for i in 0 ..< len(costs) {
				costs[i] = inf
			}
		}
		costs[s.origin] = 0
		count := 1
		reachable[0] = 0
		for end in 1 ..= n {
			for index := count - 1; index >= 0; index -= 1 {
				start := reachable[index]
				fitted := false
				for l in 0 ..< s.open {
					base := start * s.states + l * s.fitnesses
					if !any_finite(costs, base, s.fitnesses) {
						continue
					}
					fit(p, start, end, shape_width(&s, l), o, emergency, &scratch)
					fitted = true
					inc, inc_ok := checked_inc(candidates)
					if !inc_ok {
						return {}, .Overflow
					}
					candidates = inc
					dest := end * s.states + shape_next(&s, l) * s.fitnesses
					if s.fitnesses == 4 {
						dest += int(scratch.fitness)
					}
					for fitness in 0 ..< s.fitnesses {
						source := base + fitness
						jump := start > 0 && abs(fitness - int(scratch.fitness)) > 1
						extra := o.adjacent_penalty if jump else 0.0
						cost := (costs[source] + scratch.cost) + extra
						if cost < costs[dest] {
							costs[dest] = cost
							previous[dest] = source
						}
					}
				}
				if !fitted {
					continue
				}
				bound := ((scratch.residual + (s.widest - scratch.width)) + max_opening) - scratch.opening
				tight: f64 = 0
				l := min(1, s.lines - 1)
				for l < s.lines && l <= end {
					tight = rust_max(tight, costs[end * s.states + l * s.fitnesses])
					l += 1
				}
				if monotone &&
				   bound < -0.01 &&
				   ((!emergency && balanced_first) || 1.0 + overflow_cost(bound, o.mode) >= tight) {
					break
				}
			}
			if any_finite(costs, end * s.states, s.states) {
				reachable[count] = end
				count += 1
			}
		}
		if any_finite(costs, n * s.states + s.finals_from, s.finals) {
			break
		}
	}

	terminal := cheapest(costs, n * s.states + s.finals_from, s.finals)
	breaks := 0
	slot := terminal
	for slot >= s.states {
		breaks += 1
		slot = previous[slot]
	}
	lines: []Line
	lines, st = alloc_slice(Line, breaks, allocator)
	if st != .Ok {
		return {}, st
	}
	slot = terminal
	at := breaks
	for slot >= s.states {
		source := previous[slot]
		start, end := source / s.states, slot / s.states
		line: Line
		fit(p, start, end, shape_width(&s, source % s.states / s.fitnesses), o, emergency, &line)
		if start > 0 && abs(source % s.fitnesses - int(line.fitness)) > 1 {
			line.cost += o.adjacent_penalty
		}
		at -= 1
		lines[at] = line
		slot = source
	}
	return Layout{lines = lines, cost = costs[terminal], candidates = candidates}, .Ok
}
