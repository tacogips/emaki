//! Incremental paragraph row stacking, independent of GPUI.
use crate::kit::layout::IRect;

pub(super) struct ParagraphStack {
    origin_y: f32,
    height: f32,
}

impl ParagraphStack {
    pub(super) fn new(origin_y: f32) -> Self {
        Self {
            origin_y,
            height: 0.0,
        }
    }

    pub(super) fn y(&self) -> f32 {
        self.origin_y + self.height
    }

    pub(super) fn height(&self) -> f32 {
        self.height
    }

    pub(super) fn push_text(&mut self, height: f32) {
        self.height += height;
    }

    pub(super) fn push_block(&mut self, x: i32, width: i32, height: f32) -> IRect {
        let rect = IRect {
            x,
            y: self.y().floor() as i32,
            w: width,
            h: height.ceil().max(1.0) as i32,
        };
        self.height += rect.h as f32;
        rect
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::kit::rich_editor::layout_rules::{Segment, segment_paragraph};

    #[test]
    fn mid_paragraph_block_is_stacked_and_published_at_its_row() {
        let text = "A\u{fffc}B";
        let segments = segment_paragraph(text, 0..text.len(), &[(7, 1)]);
        let mut stack = ParagraphStack::new(5.0);
        let mut text_rows = Vec::new();
        let mut media = Vec::new();
        for segment in segments {
            match segment {
                Segment::Text(range) => {
                    text_rows.push((range, stack.y()));
                    stack.push_text(12.0);
                }
                Segment::Block { element_id, marker } => {
                    let rect = stack.push_block(10, 80, 19.0);
                    assert_eq!(marker, 1..4);
                    media.push((element_id, rect));
                }
            }
        }
        assert_eq!(text_rows, vec![(0..1, 5.0), (4..5, 36.0)]);
        assert_eq!(
            media,
            vec![(
                7,
                IRect {
                    x: 10,
                    y: 17,
                    w: 80,
                    h: 19
                }
            )]
        );
        assert!(text_rows[0].1 < media[0].1.y as f32);
        assert!((media[0].1.y as f32) < text_rows[1].1);
        assert_eq!(stack.height(), 43.0);
    }
}
