//! Display-free ownership and geometry of block marker carets.
use std::ops::Range;

use crate::kit::layout::{IRect, ImeGlyph, ImeRow};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum CaretOwner {
    MarkerStart(usize),
    MarkerEnd(usize),
    Text,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Edge {
    Start,
    End,
}

/// Indices refer to the sorted valid marker ranges of the paragraph.
pub(super) fn caret_owner(head: usize, markers: &[Range<usize>]) -> CaretOwner {
    if let Some(index) = markers.iter().position(|marker| marker.start == head) {
        CaretOwner::MarkerStart(index)
    } else if let Some(index) = markers.iter().position(|marker| marker.end == head) {
        CaretOwner::MarkerEnd(index)
    } else {
        CaretOwner::Text
    }
}

pub(super) fn marker_caret_rect(rect: IRect, edge: Edge, stroke_w: f32) -> (f32, f32, f32, f32) {
    let x = match edge {
        Edge::Start => rect.x as f32,
        Edge::End => (rect.x + rect.w) as f32 - stroke_w,
    };
    (x, rect.y as f32, stroke_w, rect.h as f32)
}

/// Marker glyphs cover the whole block; empty-range stops follow caret ownership.
pub(super) fn marker_ime_row(
    rect: IRect,
    marker_index: usize,
    markers: &[Range<usize>],
    stroke_w: f32,
) -> ImeRow {
    let marker = &markers[marker_index];
    let mut stops = vec![(marker.start, rect.x)];
    if caret_owner(marker.end, markers) == CaretOwner::MarkerEnd(marker_index) {
        let (x, _, _, _) = marker_caret_rect(rect, Edge::End, stroke_w);
        stops.push((marker.end, x as i32));
    }
    ImeRow {
        rect,
        stops,
        glyphs: vec![ImeGlyph {
            bytes: marker.clone(),
            x0: rect.x,
            x1: rect.x + rect.w,
        }],
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::kit::input::{bytes_range_to_utf16, utf16_range_to_bytes};
    use crate::kit::layout::{LayoutInputs, SurfaceState};

    fn block() -> IRect {
        IRect {
            x: 0,
            y: 20,
            w: 300,
            h: 100,
        }
    }

    #[test]
    fn isolated_marker_owns_both_inward_edges() {
        let marker = 1..4;
        let markers = std::slice::from_ref(&marker);
        assert_eq!(caret_owner(1, markers), CaretOwner::MarkerStart(0));
        assert_eq!(caret_owner(4, markers), CaretOwner::MarkerEnd(0));
        assert_eq!(caret_owner(0, markers), CaretOwner::Text);
        assert_eq!(
            marker_caret_rect(block(), Edge::Start, 2.0),
            (0.0, 20.0, 2.0, 100.0)
        );
        assert_eq!(
            marker_caret_rect(block(), Edge::End, 2.0),
            (298.0, 20.0, 2.0, 100.0)
        );
    }

    #[test]
    fn adjacent_start_wins_and_stops_follow_ownership() {
        let markers = [1..4, 4..7];
        assert_eq!(caret_owner(4, &markers), CaretOwner::MarkerStart(1));
        assert_eq!(caret_owner(7, &markers), CaretOwner::MarkerEnd(1));
        let first = marker_ime_row(block(), 0, &markers, 2.0);
        let second = marker_ime_row(block(), 1, &markers, 2.0);
        assert_eq!(first.stops, [(1, 0)]);
        assert_eq!(second.stops, [(4, 0), (7, 298)]);
    }

    #[test]
    fn utf16_marker_range_resolves_to_clipped_block() {
        let text = "😀😀\u{fffc}B";
        let viewport = IRect {
            x: 0,
            y: 0,
            w: 250,
            h: 80,
        };
        let live = LayoutInputs {
            doc_version: 1,
            scroll_y: 0,
            viewport,
            wrap_width: 250,
            fold_version: 0,
            font_key: 0,
            ime_marked_range: None,
        };
        let mut surface = SurfaceState::default();
        let revision = surface.publish(live.clone(), 0, vec![], vec![]);
        surface.set_ime_rows(
            revision,
            vec![marker_ime_row(
                block(),
                0,
                std::slice::from_ref(&(8..11)),
                2.0,
            )],
        );
        assert_eq!(bytes_range_to_utf16(text, 8..11), 4..5);
        assert_eq!(
            surface.ime_bounds(&live, utf16_range_to_bytes(text, 4..5)),
            Some(IRect {
                x: 0,
                y: 20,
                w: 250,
                h: 60
            })
        );
    }
}
