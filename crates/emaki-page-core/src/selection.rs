use crate::{ImageRegion, NormPt, NormRect, TextLayer};
use emaki_core::lasso::{SurfacePt, expand_block_hit, overlaps};
use std::ops::Range;
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SelectionCtx {
    pub source_rev: u64,
    pub abs_page: u32,
    pub embed_id: Option<u64>,
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SelectionExtracted {
    pub source_rev: u64,
    pub abs_page: u32,
    pub embed_id: Option<u64>,
    pub raw_ranges: Vec<(u32, Range<usize>)>,
    pub expanded: Vec<(u32, Range<usize>)>,
    pub expanded_text: String,
    pub sentence_rects: Vec<NormRect>,
    pub image_regions: Vec<ImageRegion>,
    pub crop_rect: Option<NormRect>,
}
pub fn select_lasso(
    layer: Option<&TextLayer>,
    regions: &[ImageRegion],
    poly: &[NormPt],
    ctx: SelectionCtx,
) -> Option<SelectionExtracted> {
    if poly.len() < 3 {
        return None;
    }
    let area: i64 = poly
        .iter()
        .zip(poly.iter().cycle().skip(1))
        .take(poly.len())
        .map(|(a, b)| i64::from(a.x) * i64::from(b.y) - i64::from(a.y) * i64::from(b.x))
        .sum();
    if area == 0 {
        return None;
    }
    let pts: Vec<SurfacePt> = poly.iter().copied().map(Into::into).collect();
    let mut raw_ranges = Vec::new();
    let mut expanded = Vec::new();
    let mut texts = Vec::new();
    let mut sentence_rects = Vec::new();
    if let Some(layer) = layer {
        for block in &layer.blocks {
            let mut spans: Vec<Range<usize>> = Vec::new();
            for word in &block.words {
                if overlaps(&pts, &word.rect.into()) {
                    raw_ranges.push((block.id, word.range.clone()));
                    let (s, e) = expand_block_hit(&block.text, word.range.start, word.range.end);
                    let s = s + block.text[s..e].len() - block.text[s..e].trim_start().len();
                    spans.push(s..e);
                }
            }
            spans.sort_by_key(|r| r.start);
            let mut merged: Vec<Range<usize>> = Vec::new();
            for r in spans {
                if let Some(last) = merged.last_mut()
                    && r.start <= last.end
                {
                    last.end = last.end.max(r.end);
                    continue;
                }
                merged.push(r);
            }
            for r in merged {
                texts.push(block.text[r.clone()].to_owned());
                sentence_rects.extend(
                    block
                        .words
                        .iter()
                        .filter(|w| w.range.start < r.end && r.start < w.range.end)
                        .map(|w| w.rect),
                );
                expanded.push((block.id, r));
            }
        }
    }
    let image_regions: Vec<_> = regions
        .iter()
        .filter(|r| overlaps(&pts, &r.rect.into()))
        .cloned()
        .collect();
    let crop_rect = if image_regions.is_empty() {
        NormRect::bbox(poly).filter(|r| r.is_pos_area())
    } else {
        None
    };
    Some(SelectionExtracted {
        source_rev: ctx.source_rev,
        abs_page: ctx.abs_page,
        embed_id: ctx.embed_id,
        raw_ranges,
        expanded,
        expanded_text: texts.join("\n"),
        sentence_rects,
        image_regions,
        crop_rect,
    })
}
#[cfg(test)]
mod tests {
    use super::*;
    use crate::{TextBlock, WordBox};
    fn rect(x: u16) -> NormRect {
        NormRect {
            x0: x,
            y0: 10,
            x1: x + 10,
            y1: 20,
        }
    }
    fn polygon(x0: u16, x1: u16) -> Vec<NormPt> {
        vec![
            NormPt { x: x0, y: 9 },
            NormPt { x: x1, y: 9 },
            NormPt { x: x1, y: 21 },
            NormPt { x: x0, y: 21 },
        ]
    }
    #[test]
    fn selection_spans_and_images() {
        let layer = TextLayer {
            blocks: vec![
                TextBlock {
                    id: 0,
                    text: "Alpha one. Beta two.".into(),
                    words: vec![
                        WordBox {
                            range: 0..5,
                            rect: rect(10),
                        },
                        WordBox {
                            range: 6..10,
                            rect: rect(30),
                        },
                        WordBox {
                            range: 11..15,
                            rect: rect(50),
                        },
                        WordBox {
                            range: 16..20,
                            rect: rect(70),
                        },
                    ],
                },
                TextBlock {
                    id: 1,
                    text: "Gamma three.".into(),
                    words: vec![
                        WordBox {
                            range: 0..5,
                            rect: rect(100),
                        },
                        WordBox {
                            range: 6..12,
                            rect: rect(120),
                        },
                    ],
                },
            ],
        };
        let ctx = SelectionCtx {
            source_rev: 1,
            abs_page: 0,
            embed_id: None,
        };
        let s = select_lasso(Some(&layer), &[], &polygon(71, 79), ctx).unwrap();
        assert_eq!(s.expanded_text, "Beta two.");
        assert_eq!(s.expanded.len(), 1);
        let s = select_lasso(Some(&layer), &[], &polygon(51, 129), ctx).unwrap();
        assert_eq!(s.expanded.len(), 2);
        assert!(s.expanded_text.contains('\n'));
        let image = ImageRegion {
            id: 1,
            rect: rect(70),
        };
        assert!(
            select_lasso(None, &[image], &polygon(71, 79), ctx)
                .unwrap()
                .crop_rect
                .is_none()
        );
        assert!(
            select_lasso(None, &[], &polygon(71, 79), ctx)
                .unwrap()
                .crop_rect
                .is_some()
        );
        assert!(
            select_lasso(
                None,
                &[],
                &[
                    NormPt { x: 0, y: 0 },
                    NormPt { x: 1, y: 1 },
                    NormPt { x: 2, y: 2 }
                ],
                ctx
            )
            .is_none()
        );
    }
    #[test]
    fn cjk_sentence() {
        let text = "猫です。犬です。";
        let start = text.find('犬').unwrap();
        let layer = TextLayer {
            blocks: vec![TextBlock {
                id: 0,
                text: text.into(),
                words: vec![WordBox {
                    range: start..start + '犬'.len_utf8(),
                    rect: rect(10),
                }],
            }],
        };
        let s = select_lasso(
            Some(&layer),
            &[],
            &polygon(11, 19),
            SelectionCtx {
                source_rev: 0,
                abs_page: 0,
                embed_id: None,
            },
        )
        .unwrap();
        assert_eq!(s.expanded_text, "犬です。");
    }
}
