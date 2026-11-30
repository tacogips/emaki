//! Shape font-size fragments independently: GPUI accepts one size per line.
use std::ops::Range;

use super::{font_rules::effective_font_size, text_rows::ExpandedTabs};
use emaki_core::rich::RichSpan;

use gpui::{Pixels, ShapedLine, SharedString, TextRun, Window, px};

/// A size span in the expanded string's UTF-8 byte coordinates, in store order.
#[derive(Debug, PartialEq)]
pub(super) struct SizeRange {
    pub range: Range<usize>,
    pub size: f32,
}

/// Convert validated source spans to exact expanded-display coordinates.
pub(super) fn size_ranges_for_segment(
    source: &str,
    segment: Range<usize>,
    expanded: &ExpandedTabs,
    spans: &[RichSpan],
    base: f32,
) -> Vec<SizeRange> {
    spans
        .iter()
        .filter_map(|span| {
            let size = span.font_size?;
            if span.from >= span.to {
                return None;
            }
            let start = span.from.max(segment.start);
            let end = span.to.min(segment.end);
            if start >= end || source.get(start..end).is_none() {
                return None;
            }
            let start = expanded.display_exact(start.checked_sub(segment.start)?)?;
            let end = expanded.display_exact(end.checked_sub(segment.start)?)?;
            Some(SizeRange {
                range: start..end,
                size: effective_font_size(Some(size), base),
            })
        })
        .collect()
}

/// Greedy visual rows, with trailing whitespace hanging outside the fit width.
/// `break_after` contains the start byte of each whitespace character.
pub(super) fn wrap_breaks(stops: &[(usize, f32)], break_after: &[usize], width: f32) -> Vec<usize> {
    if stops.is_empty() {
        return vec![0];
    }
    let mut breaks = vec![stops[0].0];
    let mut start = 0;
    while start + 1 < stops.len() {
        let mut index = start;
        let mut last_break = None;
        while index + 1 < stops.len() {
            let whitespace = break_after.contains(&stops[index].0);
            if !whitespace && stops[index + 1].1 - stops[start].1 > width {
                break;
            }
            if whitespace {
                last_break = Some(index + 1);
            }
            index += 1;
        }
        let end = if index + 1 == stops.len() {
            index
        } else if let Some(last) = last_break {
            last
        } else {
            index.max(start + 1)
        };
        breaks.push(stops[end].0);
        start = end;
    }
    breaks
}

/// Largest line box needed by any size fragment overlapping this row.
pub(super) fn row_height(
    row: Range<usize>,
    fragments: &[(Range<usize>, f32)],
    base_size: f32,
    base_line_height: f32,
) -> f32 {
    fragments
        .iter()
        .filter(|(range, _)| range.start < row.end && row.start < range.end)
        .fold(base_line_height, |height, (_, size)| {
            height.max(size * base_line_height / base_size)
        })
}

/// A styled, shaped fragment. The caller assigns rows, baselines, and paint x.
pub(super) struct SizedFragment {
    pub range: Range<usize>,
    pub font_size: Pixels,
    pub line: ShapedLine,
}

/// Split at size changes and shape each fragment. Returns `None` if text, size
/// boundaries, or style-run coverage are inconsistent; it never rewrites spans.
pub(super) fn shape_sized_runs(
    window: &Window,
    text: &str,
    runs: &[TextRun],
    sizes: &[SizeRange],
    base_size: f32,
) -> Option<Vec<SizedFragment>> {
    let fragments = size_fragments(text, sizes, base_size)?;
    let mut result = Vec::with_capacity(fragments.len());
    for (range, size) in fragments {
        let source = text.get(range.clone())?;
        let fragment_runs = clipped_runs(runs, range.clone())?;
        let font_size = px(size);
        let line = window.text_system().shape_line(
            SharedString::from(source.to_owned()),
            font_size,
            &fragment_runs,
            None,
        );
        result.push(SizedFragment {
            range,
            font_size,
            line,
        });
    }
    Some(result)
}

fn size_fragments(text: &str, sizes: &[SizeRange], base: f32) -> Option<Vec<(Range<usize>, f32)>> {
    let mut boundaries = vec![0, text.len()];
    for span in sizes {
        if span.range.start > span.range.end || text.get(span.range.clone()).is_none() {
            return None;
        }
        boundaries.extend([span.range.start, span.range.end]);
    }
    boundaries.sort_unstable();
    boundaries.dedup();
    let mut result = Vec::new();
    for pair in boundaries.windows(2) {
        if pair[0] == pair[1] {
            continue;
        }
        let size = sizes
            .iter()
            .rev()
            .find(|span| span.range.start <= pair[0] && pair[0] < span.range.end)
            .map_or(base, |span| span.size.clamp(1.0, 400.0));
        result.push((pair[0]..pair[1], size));
    }
    Some(result)
}

fn clipped_runs(runs: &[TextRun], range: Range<usize>) -> Option<Vec<TextRun>> {
    let mut start = 0usize;
    let mut result = Vec::new();
    for run in runs {
        let end = start.checked_add(run.len)?;
        let from = start.max(range.start);
        let to = end.min(range.end);
        if from < to {
            let mut piece = run.clone();
            piece.len = to - from;
            result.push(piece);
        }
        start = end;
    }
    (start >= range.end).then_some(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn span(from: usize, to: usize, size: f32) -> RichSpan {
        RichSpan {
            from,
            to,
            inclusive: false,
            bold: None,
            italic: None,
            underline: None,
            strike: None,
            font_size: Some(size),
            color: None,
            highlight: None,
        }
    }

    #[test]
    fn conversion_checks_source_boundaries_before_expansion() {
        let text = "A猫B";
        let expanded = ExpandedTabs::new(text);
        let sizes = size_ranges_for_segment(
            text,
            0..text.len(),
            &expanded,
            &[span(0, 1, 24.0), span(2, 4, 800.0)],
            16.0,
        );
        assert_eq!(
            sizes,
            vec![SizeRange {
                range: 0..1,
                size: 24.0
            }]
        );
        assert_eq!(
            size_fragments(text, &sizes, 16.0),
            Some(vec![(0..1, 24.0), (1..5, 16.0)])
        );
        assert_eq!(row_height(0..5, &[(0..1, 24.0)], 16.0, 20.0), 30.0);
        let mut store = emaki_core::rich::RichStore::new();
        store.add_span(span(0, 1, 24.0), text.len());
        store.add_span(span(1, 4, 400.0), text.len());
        let live = super::super::commands::RichCommands::new(text, store);
        let saved = live
            .to_json()
            .replace("\"from\":1,", "\"from\":2,")
            .replace("\"fontSize\":400,", "\"fontSize\":800,");
        assert!(saved.contains("\"from\":2,"));
        assert!(saved.contains("\"fontSize\":800,"));
        let mut loaded =
            super::super::commands::RichCommands::new("", emaki_core::rich::RichStore::new());
        loaded.load_json(&saved).unwrap();
        assert_eq!(
            size_ranges_for_segment(text, 0..text.len(), &expanded, loaded.store.spans(), 16.0),
            sizes
        );
        assert_eq!(loaded.to_json(), saved);

        assert!(size_ranges_for_segment(text, 0..text.len(), &expanded, &[], 16.0).is_empty());
        let tab = ExpandedTabs::new("\tX");
        assert_eq!(
            size_ranges_for_segment("\tX", 0..2, &tab, &[span(1, 2, 20.0)], 16.0),
            vec![SizeRange {
                range: 4..5,
                size: 20.0
            }]
        );
    }

    #[test]
    fn conversion_clamps_without_mutating_persistence() {
        use super::super::commands::RichCommands;
        use emaki_core::rich::RichStore;
        // Build through the public persistence writer so its exact schema remains authoritative.
        let mut store = RichStore::new();
        for entry in [span(0, 1, 0.0), span(1, 2, 800.0), span(2, 3, 14.5)] {
            store.add_span(entry, 3);
        }
        let live = RichCommands::new("ABC", store);
        let saved = live
            .to_json()
            .replace("\"fontSize\":1,", "\"fontSize\":0,")
            .replace("\"fontSize\":400,", "\"fontSize\":800,");
        assert!(saved.contains("\"fontSize\":0,"));
        assert!(saved.contains("\"fontSize\":800,"));
        let mut loaded = RichCommands::new("", RichStore::new());
        loaded.load_json(&saved).unwrap();
        let expanded = ExpandedTabs::new("ABC");
        let a = size_ranges_for_segment(
            "ABC",
            0..3,
            &expanded,
            &[span(0, 1, 0.0), span(1, 2, 800.0), span(2, 3, 14.5)],
            16.0,
        );
        let b = size_ranges_for_segment("ABC", 0..3, &expanded, loaded.store.spans(), 16.0);
        assert_eq!(a, b);
        assert_eq!(
            a.iter().map(|range| range.size).collect::<Vec<_>>(),
            vec![1.0, 400.0, 14.5]
        );
        assert_eq!(loaded.to_json(), saved);
    }

    #[test]
    fn wrapping_hangs_spaces_and_row_heights_sum() {
        let stops: Vec<_> = (0..=8).map(|i| (i, i as f32 * 10.0)).collect();
        assert_eq!(wrap_breaks(&stops, &[2, 5], 35.0), vec![0, 3, 6, 8]);
        assert_eq!(wrap_breaks(&stops, &[2, 5], 55.0), vec![0, 6, 8]);
        let word: Vec<_> = (0..=10).map(|i| (i, i as f32 * 10.0)).collect();
        assert_eq!(wrap_breaks(&word, &[], 35.0), vec![0, 3, 6, 9, 10]);
        let fragments = [(3..6, 32.0)];
        assert_eq!(row_height(0..3, &fragments, 16.0, 20.0), 20.0);
        assert_eq!(row_height(3..6, &fragments, 16.0, 20.0), 40.0);
        assert_eq!(
            row_height(0..3, &fragments, 16.0, 20.0) + row_height(3..6, &fragments, 16.0, 20.0),
            60.0
        );
        let mut stack = super::super::stack_rules::ParagraphStack::new(0.0);
        stack.push_text(
            row_height(0..3, &fragments, 16.0, 20.0) + row_height(3..6, &fragments, 16.0, 20.0),
        );
        assert_eq!(stack.height(), 60.0);
    }

    #[test]
    fn sizes_split_utf8_and_overlap_in_store_order() {
        let text = "a猫z";
        let spans = [
            SizeRange {
                range: 1..4,
                size: 800.0,
            },
            SizeRange {
                range: 4..5,
                size: 0.0,
            },
        ];
        assert_eq!(
            size_fragments(text, &spans, 16.0),
            Some(vec![(0..1, 16.0), (1..4, 400.0), (4..5, 1.0)])
        );
        assert!(
            size_fragments(
                text,
                &[SizeRange {
                    range: 2..4,
                    size: 12.0
                }],
                16.0
            )
            .is_none()
        );
    }

    #[test]
    fn clipping_preserves_styles_and_byte_coverage() {
        let a = TextRun {
            len: 4,
            ..TextRun::default()
        };
        let b = TextRun {
            len: 3,
            ..TextRun::default()
        };
        let result = clipped_runs(&[a, b], 2..6).unwrap();
        assert_eq!(result.iter().map(|r| r.len).collect::<Vec<_>>(), [2, 2]);
        assert!(clipped_runs(&result, 0..5).is_none());
    }
}
