//! Orphan-avoiding pretty line breaking (CSS `text-wrap: pretty`, inspired by
//! Chromium's `ScoreLineBreaker` and Rune's `rune-text/src/layout/pretty.rs`).
//!
//! Keeps the exact line count of greedy wrapping so paragraph height never
//! changes, while pulling a lone short last word down with a preceding word
//! when doing so lowers the squared-rag + orphan penalty across the final lines.

use super::Paragraph;

/// Policy for [`pretty_breaks`].
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PrettyOptions {
    /// Maximum number of trailing lines to re-balance (Chromium uses 4).
    pub max_tail_lines: usize,
    /// Penalty for breaking directly before the final word of the paragraph.
    pub orphan_penalty: f64,
    /// Multiplier applied to the last line's rag score.
    pub last_line_multiplier: f64,
    /// Fraction of the measure below which a single-word last line triggers re-balancing.
    pub short_last_fraction: f64,
}

impl Default for PrettyOptions {
    fn default() -> Self {
        Self {
            max_tail_lines: 4,
            orphan_penalty: 10_000.0,
            last_line_multiplier: 4.0,
            short_last_fraction: 1.0 / 3.0,
        }
    }
}

/// Computes ragged word-index ranges `(start, end)` for `p` at `max_width`,
/// keeping the exact greedy line count while avoiding a lonely short last word.
#[must_use]
pub fn pretty_breaks(
    p: &Paragraph,
    max_width: f64,
    options: &PrettyOptions,
) -> Vec<(usize, usize)> {
    let n = p.len();
    if n == 0 {
        return Vec::new();
    }
    if !max_width.is_finite() || max_width <= 0.0 {
        return (0..n).map(|i| (i, i + 1)).collect();
    }

    // 1. Greedy first-fit pass.
    let mut greedy = Vec::new();
    let mut start = 0;
    while start < n {
        let mut end = start + 1;
        while end < n && p.natural(start, end + 1) <= max_width {
            end += 1;
        }
        greedy.push((start, end));
        start = end;
    }

    // Only rebalance multi-line paragraphs whose last line is a single short word.
    let line_count = greedy.len();
    if line_count < 2 || options.max_tail_lines < 2 {
        return greedy;
    }
    let (last_start, last_end) = greedy[line_count - 1];
    let last_words = last_end - last_start;
    let last_width = p.natural(last_start, last_end);
    if last_words > 1 || last_width >= max_width * options.short_last_fraction {
        return greedy;
    }

    // 2. Rebalance the last `tail_lines` lines with exact fixed line count.
    let tail_lines = line_count.min(options.max_tail_lines);
    let prefix_lines = line_count - tail_lines;
    let tail_word_start = greedy[prefix_lines].0;
    let word_count = n - tail_word_start;
    if word_count <= tail_lines {
        return greedy;
    }

    let stride = word_count + 1;
    let mut dp = vec![f64::INFINITY; (tail_lines + 1) * stride];
    let mut prev = vec![0usize; (tail_lines + 1) * stride];
    dp[0] = 0.0;

    for line in 0..tail_lines {
        let is_last_line = line + 1 == tail_lines;
        let row = line * stride;
        let next_row = (line + 1) * stride;
        for s in line..word_count {
            let base_cost = dp[row + s];
            if !base_cost.is_finite() {
                continue;
            }
            let abs_s = tail_word_start + s;
            let min_e = if is_last_line { word_count } else { s + 1 };
            let max_e = if is_last_line {
                word_count
            } else {
                word_count - (tail_lines - 1 - line)
            };
            for e in min_e..=max_e {
                let abs_e = tail_word_start + e;
                let w = p.natural(abs_s, abs_e);
                if w > max_width && e > s + 1 {
                    break;
                }
                let slack = (max_width - w).max(0.0);
                let mut line_cost = slack * slack;
                if is_last_line {
                    line_cost *= options.last_line_multiplier;
                    if e - s == 1 && w < max_width * options.short_last_fraction {
                        line_cost += options.orphan_penalty;
                    }
                } else if abs_e == n - 1 {
                    line_cost += options.orphan_penalty;
                }
                if w > max_width {
                    let over = w - max_width;
                    line_cost += 1e12 + over * over;
                }
                let total = base_cost + line_cost;
                if total < dp[next_row + e] {
                    dp[next_row + e] = total;
                    prev[next_row + e] = s;
                }
            }
        }
    }

    if !dp[tail_lines * stride + word_count].is_finite() {
        return greedy;
    }

    let mut tail = Vec::with_capacity(tail_lines);
    let mut cur = word_count;
    for line in (1..=tail_lines).rev() {
        let s = prev[line * stride + cur];
        tail.push((tail_word_start + s, tail_word_start + cur));
        cur = s;
    }
    tail.reverse();

    let mut result = Vec::with_capacity(line_count);
    result.extend_from_slice(&greedy[..prefix_lines]);
    result.extend(tail);
    result
}
