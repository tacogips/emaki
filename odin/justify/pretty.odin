// Orphan-avoiding pretty line breaking (CSS text-wrap: pretty).
//
// Port of crates/emaki-core/src/justify/pretty.rs at Emaki
// 6937479572a8e8fa83aecd514469fa73a44d409d. Adapted from Anomaly's Rune
// (https://github.com/anomalyco/rune, MIT, Copyright Anomaly),
// rune-text/src/layout/pretty.rs (CSS text-wrap: pretty, inspired by
// Chromium's ScoreLineBreaker), via Emaki emaki-core::justify.
//
// Keeps the exact greedy line count so paragraph height never changes, while
// re-balancing the final lines when the last line is one short word.
package justify

import "base:runtime"

// Returns ragged half-open word ranges. Release a nonempty success with
// delete(ranges, allocator). Errors return nil ranges.
pretty_breaks :: proc(
	p: ^Paragraph,
	max_width: f64,
	o: Pretty_Options,
	allocator: runtime.Allocator,
) -> (
	ranges: []Break,
	status: Status,
) {
	if p.pending_gap {
		return nil, .Invalid_Input
	}
	n := p.n
	if n == 0 {
		return nil, .Ok
	}
	if !is_finite(max_width) || max_width <= 0 {
		out: []Break
		out, status = alloc_slice(Break, n, allocator)
		if status != .Ok {
			return nil, status
		}
		for i in 0 ..< n {
			out[i] = Break{i, i + 1}
		}
		return out, .Ok
	}

	// 1. Greedy first-fit pass: count, then fill the exact-length result.
	line_count := 0
	for start := 0; start < n; {
		end := start + 1
		for end < n && natural(p, start, end + 1) <= max_width {
			end += 1
		}
		line_count += 1
		start = end
	}
	greedy, st := alloc_slice(Break, line_count, allocator)
	if st != .Ok {
		return nil, st
	}
	{
		at := 0
		for start := 0; start < n; {
			end := start + 1
			for end < n && natural(p, start, end + 1) <= max_width {
				end += 1
			}
			greedy[at] = Break{start, end}
			at += 1
			start = end
		}
	}

	// Only rebalance multi-line paragraphs whose last line is one short word.
	if line_count < 2 || o.max_tail_lines < 2 {
		return greedy, .Ok
	}
	last := greedy[line_count - 1]
	last_words := last.end - last.start
	last_width := natural(p, last.start, last.end)
	if last_words > 1 || last_width >= max_width * o.short_last_fraction {
		return greedy, .Ok
	}

	// 2. Rebalance the last `tail_lines` lines with an exact fixed line count.
	tail_lines := line_count
	if o.max_tail_lines < u64(line_count) {
		tail_lines = int(o.max_tail_lines)
	}
	prefix_lines := line_count - tail_lines
	tail_word_start := greedy[prefix_lines].start
	tail_words := n - tail_word_start
	if tail_words <= tail_lines {
		return greedy, .Ok
	}

	stride, stride_ok := checked_add(tail_words, 1)
	tail_rows, rows_ok := checked_add(tail_lines, 1)
	if !stride_ok || !rows_ok {
		delete(greedy, allocator)
		return nil, .Overflow
	}
	cells, cells_ok := checked_mul(tail_rows, stride)
	if !cells_ok {
		delete(greedy, allocator)
		return nil, .Overflow
	}
	dp: []f64
	dp, st = alloc_slice(f64, cells, allocator)
	if st != .Ok {
		delete(greedy, allocator)
		return nil, st
	}
	defer delete(dp, allocator)
	prev: []int
	prev, st = alloc_slice(int, cells, allocator)
	if st != .Ok {
		delete(greedy, allocator)
		return nil, st
	}
	defer delete(prev, allocator)

	inf := positive_infinity()
	for i in 0 ..< cells {
		dp[i] = inf
	}
	dp[0] = 0

	for line in 0 ..< tail_lines {
		is_last_line := line + 1 == tail_lines
		row := line * stride
		next_row := (line + 1) * stride
		for s in line ..< tail_words {
			base_cost := dp[row + s]
			if !is_finite(base_cost) {
				continue
			}
			abs_s := tail_word_start + s
			min_e := tail_words if is_last_line else s + 1
			max_e := tail_words if is_last_line else tail_words - (tail_lines - 1 - line)
			for e in min_e ..= max_e {
				abs_e := tail_word_start + e
				w := natural(p, abs_s, abs_e)
				if w > max_width && e > s + 1 {
					break
				}
				slack := rust_max(max_width - w, 0)
				line_cost := slack * slack
				if is_last_line {
					line_cost *= o.last_line_multiplier
					if e - s == 1 && w < max_width * o.short_last_fraction {
						line_cost += o.orphan_penalty
					}
				} else if abs_e == n - 1 {
					line_cost += o.orphan_penalty
				}
				if w > max_width {
					over := w - max_width
					line_cost += 1e12 + over * over
				}
				total := base_cost + line_cost
				if total < dp[next_row + e] {
					dp[next_row + e] = total
					prev[next_row + e] = s
				}
			}
		}
	}

	if !is_finite(dp[tail_lines * stride + tail_words]) {
		return greedy, .Ok
	}

	cur := tail_words
	for line := tail_lines; line >= 1; line -= 1 {
		s := prev[line * stride + cur]
		greedy[prefix_lines + line - 1] = Break{tail_word_start + s, tail_word_start + cur}
		cur = s
	}
	return greedy, .Ok
}
