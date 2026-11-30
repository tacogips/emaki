//! Shape font-size fragments independently: GPUI accepts one size per line.
use std::ops::Range;

use gpui::{Pixels, ShapedLine, SharedString, TextRun, Window, px};

/// A size span in the expanded string's UTF-8 byte coordinates, in store order.
pub(super) struct SizeRange {
    pub range: Range<usize>,
    pub size: f32,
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
