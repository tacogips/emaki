use crate::{NormRect, PageSource, TextLayer};
use std::ops::Range;
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TextMatch {
    pub page: u32,
    pub block_id: u32,
    pub range: Range<usize>,
    pub rects: Vec<NormRect>,
}
pub fn find_text_in_layer(page: u32, layer: &TextLayer, query: &str) -> Vec<TextMatch> {
    if query.is_empty() {
        return vec![];
    }
    let mut out = Vec::new();
    for block in &layer.blocks {
        for (start, _) in block.text.match_indices(query) {
            let range = start..start + query.len();
            let rects = block
                .words
                .iter()
                .filter(|w| w.range.start < range.end && range.start < w.range.end)
                .map(|w| w.rect)
                .collect();
            out.push(TextMatch {
                page,
                block_id: block.id,
                range,
                rects,
            });
        }
    }
    out
}
pub fn find_text(source: &dyn PageSource, query: &str) -> Vec<TextMatch> {
    if query.is_empty() {
        return vec![];
    }
    (0..source.page_count())
        .filter_map(|p| {
            source
                .text_layer(p)
                .map(|l| find_text_in_layer(p, &l, query))
        })
        .flatten()
        .collect()
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::{TextBlock, WordBox};
    #[test]
    fn repeated_utf8_matches() {
        let rect = NormRect {
            x0: 1,
            y0: 1,
            x1: 2,
            y1: 2,
        };
        let layer = TextLayer {
            blocks: vec![TextBlock {
                id: 1,
                text: "猫 😀 猫".into(),
                words: vec![
                    WordBox { range: 0..3, rect },
                    WordBox { range: 9..12, rect },
                ],
            }],
        };
        let m = find_text_in_layer(0, &layer, "猫");
        assert_eq!(m.len(), 2);
        assert_eq!(m[0].range, 0..3);
        assert_eq!(m[1].range, 9..12);
        assert_eq!(m[1].rects, vec![rect]);
        assert!(find_text_in_layer(0, &layer, "").is_empty());
    }
}
#[cfg(test)]
mod source_tests {
    use super::*;
    use crate::{CancelToken, ImageRegion, PageMeta, RenderError, RgbaBitmap};
    use std::sync::Arc;
    struct Empty;
    impl PageSource for Empty {
        fn source_id(&self) -> u64 {
            0
        }
        fn page_count(&self) -> u32 {
            1
        }
        fn page_meta(&self, _: u32) -> Option<PageMeta> {
            None
        }
        fn text_layer(&self, _: u32) -> Option<Arc<TextLayer>> {
            None
        }
        fn image_regions(&self, _: u32) -> Arc<[ImageRegion]> {
            Arc::from([])
        }
        fn render(
            &self,
            _: u32,
            _: u32,
            _: u32,
            _: &CancelToken,
        ) -> Result<RgbaBitmap, RenderError> {
            Err(RenderError::PageOutOfRange)
        }
    }
    #[test]
    fn no_text_layer() {
        assert!(find_text(&Empty, "word").is_empty());
    }
}
