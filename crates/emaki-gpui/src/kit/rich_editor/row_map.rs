//! Byte-to-pixel mapping and Knuth-Plass total-fit planning for justified visual rows.

use std::ops::Range;

use emaki_core::justify::{
    Options as JustifyOptions, Paragraph as JustifyParagraph, is_hanging_punctuation,
    solve as solve_justify,
};
use emaki_core::typography::TextDirection;

#[derive(Clone)]
pub(super) struct RowXMap {
    stops: Vec<(usize, f32)>,
}

/// One visual row planned by [`plan_total_fit_rows`].
#[derive(Debug, Clone, PartialEq)]
pub(super) struct TotalFitRow {
    pub byte_range: Range<usize>,
    /// Per-gap word spacing delta in pixels (positive stretches, negative tightens).
    pub word_spacing: f32,
}

/// Computes total-fit (Knuth-Plass) line breaks and per-row word spacing for a
/// single expanded display paragraph from its cumulative `(byte, x)` stops.
///
/// Returns `None` when the paragraph is ineligible (fewer than 2 words, RTL, or
/// non-positive width/space), so callers can fall back to greedy wrapping.
pub(super) fn plan_total_fit_rows(
    text: &str,
    stops: &[(usize, f32)],
    wrap_width: f32,
) -> Option<Vec<TotalFitRow>> {
    if !wrap_width.is_finite()
        || wrap_width <= 1.0
        || text.is_empty()
        || stops.len() < 2
        || TextDirection::of(text) == Some(TextDirection::Rtl)
    {
        return None;
    }

    let x_at = |byte: usize| -> f32 {
        let idx = stops.partition_point(|&(b, _)| b < byte);
        stops
            .get(idx)
            .filter(|&&(b, _)| b == byte)
            .or_else(|| stops.get(idx.saturating_sub(1)))
            .map_or(0.0, |&(_, x)| x)
    };

    // Partition `text` into contiguous non-whitespace word byte ranges.
    let mut words: Vec<Range<usize>> = Vec::new();
    let mut word_start: Option<usize> = None;
    for (idx, ch) in text.char_indices() {
        if ch.is_whitespace() {
            if let Some(start) = word_start.take() {
                words.push(start..idx);
            }
        } else if word_start.is_none() {
            word_start = Some(idx);
        }
    }
    if let Some(start) = word_start {
        words.push(start..text.len());
    }
    if words.len() < 2 {
        return None;
    }

    // Measure natural space from the first inter-word gap.
    let first_gap = f64::from((x_at(words[1].start) - x_at(words[0].end)).max(0.0));
    if !(first_gap > 0.0 && first_gap.is_finite()) {
        return None;
    }

    let mut para = JustifyParagraph::new(first_gap);
    for (i, range) in words.iter().enumerate() {
        if i > 0 {
            let prev_end = words[i - 1].end;
            let gap_w = f64::from((x_at(range.start) - x_at(prev_end)).max(0.0));
            para.push_gap(gap_w, 1);
        }
        let word_str = &text[range.clone()];
        let w = f64::from((x_at(range.end) - x_at(range.start)).max(0.0));
        let chars = if word_str.is_ascii() {
            word_str.len()
        } else {
            word_str.chars().count()
        };
        para.push_word(w, chars as f64, 0);
        let trimmed = word_str.trim_end_matches(is_hanging_punctuation);
        if trimmed.len() < word_str.len() {
            let punct_start = range.start + trimmed.len();
            let hang = f64::from((x_at(range.end) - x_at(punct_start)).max(0.0)).min(w);
            para.set_end_hang(i, hang);
        }
    }

    let layout = solve_justify(
        &para,
        &[f64::from(wrap_width)],
        &JustifyOptions::word_spacing_only(),
    )
    .ok()?;
    if layout.lines.is_empty() {
        return None;
    }

    let mut rows = Vec::with_capacity(layout.lines.len());
    let mut row_start = 0usize;
    for (idx, line) in layout.lines.iter().enumerate() {
        let is_last = idx + 1 == layout.lines.len();
        let row_end = if is_last {
            text.len()
        } else {
            words[line.end].start
        };
        rows.push(TotalFitRow {
            byte_range: row_start..row_end,
            word_spacing: if line.last {
                0.0
            } else {
                line.word_spacing as f32
            },
        });
        row_start = row_end;
    }
    Some(rows)
}

/// Maps byte offsets on a single row using an explicit per-gap `word_spacing`
/// delta (positive to stretch, negative to tighten, clamped so gaps stay >= 1px).
pub(super) fn justify_row_with_spacing(
    natural_stops: &[(usize, f32)],
    gap_bytes: &[usize],
    word_spacing: f32,
) -> RowXMap {
    if gap_bytes.is_empty() || word_spacing.abs() < 1e-4 {
        return RowXMap {
            stops: natural_stops.to_vec(),
        };
    }
    let stops = natural_stops
        .iter()
        .map(|&(byte, x)| {
            let passed_gaps = gap_bytes.partition_point(|&gap| gap < byte);
            let shifted = (x + passed_gaps as f32 * word_spacing).max(0.0);
            (byte, shifted)
        })
        .collect();
    RowXMap { stops }
}

/// Allocate integer-pixel slack to whitespace gaps from left to right.
pub(super) fn justify_row(
    natural_stops: &[(usize, f32)],
    gap_bytes: &[usize],
    natural_width: f32,
    wrap_width: f32,
    justify: bool,
) -> RowXMap {
    let slack = if justify && !gap_bytes.is_empty() {
        (wrap_width - natural_width).max(0.0).floor() as usize
    } else {
        0
    };
    let gaps = gap_bytes.len();
    let stops = natural_stops
        .iter()
        .map(|&(byte, x)| {
            let extra = if gaps == 0 {
                0
            } else {
                gap_bytes
                    .iter()
                    .enumerate()
                    .filter(|(_, gap)| **gap < byte)
                    .map(|(index, _)| slack / gaps + usize::from(index < slack % gaps))
                    .sum::<usize>()
            };
            (byte, x + extra as f32)
        })
        .collect();
    RowXMap { stops }
}

impl RowXMap {
    pub(super) fn x_for_byte(&self, byte: usize) -> f32 {
        self.stops
            .iter()
            .rev()
            .find(|(candidate, _)| *candidate <= byte)
            .or_else(|| self.stops.first())
            .map_or(0.0, |(_, x)| *x)
    }

    pub(super) fn byte_for_x(&self, x: f32) -> usize {
        self.stops
            .iter()
            .min_by(|a, b| (a.1 - x).abs().total_cmp(&(b.1 - x).abs()))
            .map_or(0, |(byte, _)| *byte)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn one_gap_shifts_second_word_and_inverse_hit() {
        let stops = [
            (0, 0.0),
            (1, 10.0),
            (2, 20.0),
            (3, 30.0),
            (4, 40.0),
            (5, 50.0),
        ];
        let map = justify_row(&stops, &[1], 50.0, 70.0, true);
        assert_eq!(map.x_for_byte(2), 40.0);
        assert_eq!(map.byte_for_x(map.x_for_byte(2) + 1.0), 2);
        assert_eq!(map.x_for_byte(5), 70.0);
    }

    #[test]
    fn final_and_gapless_rows_are_identity() {
        let stops = [(0, 0.0), (1, 10.0), (2, 20.0)];
        for map in [
            justify_row(&stops, &[1], 20.0, 40.0, false),
            justify_row(&stops, &[], 20.0, 40.0, true),
            justify_row(&stops, &[1], 20.0, 10.0, true),
        ] {
            for (byte, x) in stops {
                assert_eq!(map.x_for_byte(byte), x);
                assert_eq!(map.byte_for_x(x), byte);
            }
        }
    }

    #[test]
    fn remainder_goes_to_leftmost_gaps() {
        let stops = [(0, 0.0), (1, 10.0), (2, 20.0), (3, 30.0), (4, 40.0)];
        let map = justify_row(&stops, &[0, 1, 2], 40.0, 47.0, true);
        assert_eq!(map.x_for_byte(1), 13.0);
        assert_eq!(map.x_for_byte(2), 25.0);
        assert_eq!(map.x_for_byte(3), 37.0);
        assert_eq!(map.x_for_byte(4), 47.0);
    }

    #[test]
    fn total_fit_plans_contiguous_rows_and_supports_negative_spacing() {
        let text = "alpha beta gamma delta epsilon zeta";
        let stops: Vec<_> = (0..=text.len()).map(|i| (i, i as f32 * 10.0)).collect();
        let rows = plan_total_fit_rows(text, &stops, 140.0).expect("planned");
        assert!(rows.len() >= 2);
        assert_eq!(rows.first().unwrap().byte_range.start, 0);
        assert_eq!(rows.last().unwrap().byte_range.end, text.len());
        assert_eq!(rows.last().unwrap().word_spacing, 0.0);
        for pair in rows.windows(2) {
            assert_eq!(pair[0].byte_range.end, pair[1].byte_range.start);
        }

        let tightened = justify_row_with_spacing(&stops[..11], &[5], -2.0);
        assert_eq!(tightened.x_for_byte(5), 50.0);
        assert_eq!(tightened.x_for_byte(6), 58.0);
    }
}
