//! Shared display-free row geometry for painting, selection, IME and lasso.
use std::ops::Range;

use super::row_map::RowXMap;
use super::text_rows::{ExpandedTabs, caret_in_row, display_range_for_row};
use crate::kit::layout::{GeomRun, IRect, ImeGlyph, ImeRow, split_runs};

pub(super) struct RowInput<'a> {
    pub source: &'a str,
    pub expanded: &'a ExpandedTabs,
    pub display_range: Range<usize>,
    pub gaps: &'a [usize],
    pub fragment_edges: &'a [usize],
    pub line_start: usize,
    pub origin_x: f32,
    pub row_y: f32,
    pub row_height: f32,
    pub row_width: f32,
    pub last_row: bool,
    pub selection: &'a Range<usize>,
    pub caret: Option<usize>,
    pub composition: Option<&'a Range<usize>>,
    pub boundaries: &'a [usize],
    /// Bytes whose empty-range IME positions belong to an embedded marker.
    pub marker_edges: &'a [usize],
}

pub(super) struct RowGeometry {
    xmap: RowXMap,
    /// Piece start display byte and x relative to the row origin.
    pub piece_xs: Vec<(usize, f32)>,
    pub runs: Vec<GeomRun>,
    pub ime: ImeRow,
    /// Selection x coordinates relative to the row origin.
    pub selection: Option<(f32, f32)>,
    pub caret_x: Option<f32>,
}

impl RowGeometry {
    pub(super) fn x_for_byte(&self, byte: usize) -> f32 {
        self.xmap.x_for_byte(byte)
    }
}

pub(super) fn build_row_geometry(input: &RowInput<'_>, xmap: &RowXMap) -> RowGeometry {
    let range = &input.display_range;
    let local = input.expanded.source(range.start)..input.expanded.source(range.end);
    let local_text = input.source.get(local.clone()).unwrap_or("");
    let x = |byte| xmap.x_for_byte(byte);
    let origin = input.origin_x as i32;
    let rect = IRect {
        x: origin,
        y: input.row_y.floor() as i32,
        w: input.row_width as i32,
        h: (input.row_height.floor() as i32).max(1),
    };
    let mut starts = vec![range.start];
    for &gap in input.gaps {
        if let Some(ch) = input
            .expanded
            .text
            .get(gap..)
            .and_then(|s| s.chars().next())
        {
            let end = gap + ch.len_utf8();
            if end < range.end {
                starts.push(end);
            }
        }
    }
    starts.extend(
        input
            .fragment_edges
            .iter()
            .copied()
            .filter(|byte| range.start < *byte && *byte < range.end),
    );
    starts.sort_unstable();
    starts.dedup();
    let piece_xs = starts.into_iter().map(|byte| (byte, x(byte))).collect();
    let runs = split_runs(local_text, input.line_start + local.start, input.boundaries)
        .into_iter()
        .map(|bytes| {
            let x0 = x(input.expanded.display(bytes.start - input.line_start));
            let x1 = x(input.expanded.display(bytes.end - input.line_start));
            GeomRun {
                composing: input
                    .composition
                    .is_some_and(|c| c.start < bytes.end && bytes.start < c.end),
                byte_range: bytes,
                rect: IRect {
                    x: origin + x0.floor() as i32,
                    y: rect.y,
                    w: ((x1 - x0).floor() as i32).max(1),
                    h: rect.h,
                },
            }
        })
        .collect();
    let mut stops = Vec::new();
    let mut glyphs = Vec::new();
    for pair in input.expanded.boundaries.windows(2) {
        let (source_start, display_start) = pair[0];
        let (source_end, display_end) = pair[1];
        let byte = input.line_start + source_start;
        if display_start >= range.start
            && display_start < range.end
            && !input.marker_edges.contains(&byte)
        {
            stops.push((byte, origin + x(display_start).floor() as i32));
        }
        let start = display_start.max(range.start);
        let end = display_end.min(range.end);
        if start < end {
            glyphs.push(ImeGlyph {
                bytes: byte..input.line_start + source_end,
                x0: origin + x(start).floor() as i32,
                x1: origin + x(end).floor() as i32,
            });
        }
    }
    if input.last_row {
        let byte = input.line_start + input.source.len();
        if !input.marker_edges.contains(&byte) {
            stops.push((byte, origin + x(range.end).floor() as i32));
        }
    }
    let selection = display_range_for_row(input.expanded, input.line_start, input.selection, range)
        .map(|r| (x(r.start), x(r.end)));
    let caret_x = input
        .caret
        .and_then(|caret| {
            caret_in_row(
                input.expanded,
                input.line_start,
                caret,
                range,
                input.last_row,
            )
        })
        .map(x);
    RowGeometry {
        xmap: xmap.clone(),
        piece_xs,
        runs,
        ime: ImeRow {
            rect,
            stops,
            glyphs,
        },
        selection,
        caret_x,
    }
}

#[cfg(test)]
mod tests {
    use super::super::row_map::justify_row;
    use super::*;

    #[test]
    fn geometry_consumers_share_justification_map() {
        let source = "ab cd";
        let expanded = ExpandedTabs::new(source);
        let stops: Vec<_> = (0..=5).map(|i| (i, i as f32 * 10.0)).collect();
        for (justify, expected) in [(true, 50.0), (false, 30.0)] {
            let map = justify_row(&stops, &[2], 50.0, 70.0, justify);
            let input = RowInput {
                source,
                expanded: &expanded,
                display_range: 0..5,
                gaps: &[2],
                fragment_edges: &[],
                line_start: 0,
                origin_x: 0.0,
                row_y: 0.0,
                row_height: 20.0,
                row_width: 70.0,
                last_row: true,
                selection: &(3..5),
                caret: Some(3),
                composition: None,
                boundaries: &[],
                marker_edges: &[],
            };
            let geometry = build_row_geometry(&input, &map);
            assert_eq!(geometry.piece_xs[1], (3, expected));
            assert_eq!(geometry.runs[1].rect.x, expected as i32);
            assert_eq!(geometry.ime.glyphs[3].x0, expected as i32);
            assert_eq!(geometry.selection.unwrap().0, expected);
            assert_eq!(geometry.caret_x, Some(expected));
            assert_eq!(map.byte_for_x(expected + 1.0), 3);
        }
        let map = justify_row(&stops, &[], 50.0, 70.0, true);
        let input = RowInput {
            source,
            expanded: &expanded,
            display_range: 0..5,
            gaps: &[],
            fragment_edges: &[],
            line_start: 0,
            origin_x: 0.0,
            row_y: 0.0,
            row_height: 20.0,
            row_width: 70.0,
            last_row: true,
            selection: &(3..5),
            caret: None,
            composition: None,
            boundaries: &[],
            marker_edges: &[0, 5],
        };
        let geometry = build_row_geometry(&input, &map);
        assert_eq!(geometry.selection.unwrap().0, 30.0);
        assert!(
            geometry
                .ime
                .stops
                .iter()
                .all(|(byte, _)| *byte != 0 && *byte != 5)
        );
    }
    #[test]
    fn marker_owned_text_endpoints_do_not_produce_carets() {
        use super::super::caret_rules::{CaretOwner, caret_owner};
        let marker = 1..4;
        let markers = std::slice::from_ref(&marker);
        for (source, start, head) in [("A", 0, 1), ("B", 4, 4)] {
            let expanded = ExpandedTabs::new(source);
            let map = justify_row(&[(0, 0.0), (1, 10.0)], &[], 10.0, 100.0, false);
            let selection = head..head;
            let edges = [1, 4];
            let input = RowInput {
                source,
                expanded: &expanded,
                display_range: 0..1,
                gaps: &[],
                fragment_edges: &[],
                line_start: start,
                origin_x: 0.0,
                row_y: 0.0,
                row_height: 20.0,
                row_width: 100.0,
                last_row: true,
                selection: &selection,
                caret: (caret_owner(head, markers) == CaretOwner::Text).then_some(head),
                composition: None,
                boundaries: &[],
                marker_edges: &edges,
            };
            let geometry = build_row_geometry(&input, &map);
            assert_eq!(geometry.caret_x, None);
            assert!(!geometry.ime.stops.iter().any(|(byte, _)| *byte == head));
        }
    }
}
