use crate::NormRect;
use std::{
    ops::Range,
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
};
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PageSourceKind {
    Pdf,
    ScannedImage { has_ocr: bool },
}
impl PageSourceKind {
    pub fn supports_text_selection(self) -> bool {
        matches!(self, Self::Pdf | Self::ScannedImage { has_ocr: true })
    }
}
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PageMeta {
    pub width: f32,
    pub height: f32,
    pub kind: PageSourceKind,
}
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct TextLayer {
    pub blocks: Vec<TextBlock>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TextBlock {
    pub id: u32,
    pub text: String,
    pub words: Vec<WordBox>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WordBox {
    pub range: Range<usize>,
    pub rect: NormRect,
}
impl TextLayer {
    pub fn validate(&mut self) {
        for b in &mut self.blocks {
            let mut last = 0;
            b.words.retain(|w| {
                let r = &w.range;
                let valid = r.start < r.end
                    && r.end <= b.text.len()
                    && r.start >= last
                    && b.text.is_char_boundary(r.start)
                    && b.text.is_char_boundary(r.end);
                if valid {
                    last = r.start;
                }
                valid
            });
        }
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ImageRegion {
    pub id: u32,
    pub rect: NormRect,
}
#[derive(Clone, Debug, PartialEq)]
pub struct PageHighlight {
    pub id: u64,
    pub page: u32,
    pub rects: Vec<NormRect>,
    pub color: emaki_core::palette::Rgba,
}
#[derive(Clone, Debug, Default)]
pub struct CancelToken(Arc<AtomicBool>);
impl CancelToken {
    pub fn cancel(&self) {
        self.0.store(true, Ordering::Relaxed);
    }
    pub fn is_cancelled(&self) -> bool {
        self.0.load(Ordering::Relaxed)
    }
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RgbaBitmap {
    pub width: u32,
    pub height: u32,
    pub pixels: Vec<u8>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum RenderError {
    Cancelled,
    PageOutOfRange,
    Backend(String),
}
pub trait PageSource: Send + Sync {
    fn source_id(&self) -> u64;
    fn page_count(&self) -> u32;
    fn page_meta(&self, page: u32) -> Option<PageMeta>;
    fn text_layer(&self, page: u32) -> Option<Arc<TextLayer>>;
    fn image_regions(&self, page: u32) -> Arc<[ImageRegion]>;
    fn render(
        &self,
        page: u32,
        width_px: u32,
        height_px: u32,
        cancel: &CancelToken,
    ) -> Result<RgbaBitmap, RenderError>;
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn validate_byte_ranges() {
        let rect = NormRect {
            x0: 0,
            y0: 0,
            x1: 1,
            y1: 1,
        };
        let mut layer = TextLayer {
            blocks: vec![TextBlock {
                id: 0,
                text: "猫😀".into(),
                words: vec![
                    WordBox { range: 0..3, rect },
                    WordBox { range: 1..3, rect },
                    WordBox { range: 3..7, rect },
                    WordBox { range: 7..7, rect },
                    WordBox { range: 3..8, rect },
                ],
            }],
        };
        layer.validate();
        assert_eq!(
            layer.blocks[0]
                .words
                .iter()
                .map(|w| w.range.clone())
                .collect::<Vec<_>>(),
            vec![0..3, 3..7]
        );
    }
}
