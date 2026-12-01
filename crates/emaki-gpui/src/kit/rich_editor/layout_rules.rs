//! Display-free validation and segmentation of rich paragraph anchors.
use std::ops::Range;

pub(super) fn valid_anchor(text: &str, para: Range<usize>, anchor: usize) -> Option<Range<usize>> {
    let end = anchor.checked_add('\u{fffc}'.len_utf8())?;
    (anchor >= para.start && end <= para.end && text.get(anchor..end) == Some("\u{fffc}"))
        .then_some(anchor..end)
}

#[derive(Debug, PartialEq, Eq)]
pub(super) enum Segment {
    Text(Range<usize>),
    Block {
        element_id: u64,
        marker: Range<usize>,
    },
}

pub(super) fn segment_paragraph(
    text: &str,
    para: Range<usize>,
    elements: &[(u64, usize)],
) -> Vec<Segment> {
    let mut markers = Vec::new();
    for &(id, anchor) in elements {
        if let Some(marker) = valid_anchor(text, para.clone(), anchor)
            && !markers
                .iter()
                .any(|(_, existing): &(u64, Range<usize>)| existing.start == anchor)
        {
            markers.push((id, marker));
        }
    }
    markers.sort_by_key(|(_, marker)| marker.start);
    let mut segments = Vec::new();
    let mut start = para.start;
    for (element_id, marker) in markers {
        if start < marker.start {
            segments.push(Segment::Text(start..marker.start));
        }
        start = marker.end;
        segments.push(Segment::Block { element_id, marker });
    }
    if start < para.end {
        segments.push(Segment::Text(start..para.end));
    }
    segments
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn segmentation_orders_markers_and_preserves_coverage() {
        let text = "A\u{fffc}B\u{fffc}C";
        assert_eq!(
            segment_paragraph(text, 0..text.len(), &[(2, 5), (1, 1)]),
            vec![
                Segment::Text(0..1),
                Segment::Block {
                    element_id: 1,
                    marker: 1..4
                },
                Segment::Text(4..5),
                Segment::Block {
                    element_id: 2,
                    marker: 5..8
                },
                Segment::Text(8..9),
            ]
        );
        let adjacent = "\u{fffc}\u{fffc}";
        assert_eq!(
            segment_paragraph(adjacent, 0..adjacent.len(), &[(1, 0), (2, 3), (3, 0)]),
            vec![
                Segment::Block {
                    element_id: 1,
                    marker: 0..3
                },
                Segment::Block {
                    element_id: 2,
                    marker: 3..6
                },
            ]
        );
    }

    #[test]
    fn invalid_anchors_remain_text() {
        let text = "A😀Z";
        for anchor in [0, 1, 2, usize::MAX] {
            assert_eq!(
                segment_paragraph(text, 0..text.len(), &[(1, anchor)]),
                vec![Segment::Text(0..text.len())]
            );
        }
    }
}
