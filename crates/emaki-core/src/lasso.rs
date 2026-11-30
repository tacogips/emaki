//! Lasso hit testing and sentence expansion, based on Emaki.Lasso and Emaki.PageView.
use std::ops::Range;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SurfacePt {
    pub x: i32,
    pub y: i32,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HitBox {
    pub x0: i32,
    pub y0: i32,
    pub x1: i32,
    pub y1: i32,
}
impl HitBox {
    pub fn contains_pt(&self, p: SurfacePt) -> bool {
        self.x0 <= p.x && p.x <= self.x1 && self.y0 <= p.y && p.y <= self.y1
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TargetKind {
    TextSpan {
        block_id: u64,
        from: usize,
        to: usize,
    },
    MediaElement {
        id: u64,
    },
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LassoTarget {
    pub hit_box: HitBox,
    pub kind: TargetKind,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SelectionExtracted {
    pub text_ranges: Vec<(u64, Range<usize>)>,
    pub expanded_text: String,
    pub media_elements: Vec<u64>,
    pub crop_box: Option<HitBox>,
}

pub fn is_valid_polygon(poly: &[SurfacePt]) -> bool {
    poly.len() >= 3
}
// i128 intermediates are needed for exact products over the entire i32 coordinate domain.
fn cross(a: SurfacePt, b: SurfacePt, c: SurfacePt) -> i128 {
    (i128::from(b.x) - i128::from(a.x)) * (i128::from(c.y) - i128::from(a.y))
        - (i128::from(b.y) - i128::from(a.y)) * (i128::from(c.x) - i128::from(a.x))
}
fn on_segment(a: SurfacePt, b: SurfacePt, p: SurfacePt) -> bool {
    cross(a, b, p) == 0
        && a.x.min(b.x) <= p.x
        && p.x <= a.x.max(b.x)
        && a.y.min(b.y) <= p.y
        && p.y <= a.y.max(b.y)
}
fn intersects(a: SurfacePt, b: SurfacePt, c: SurfacePt, d: SurfacePt) -> bool {
    let (ab_c, ab_d, cd_a, cd_b) = (
        cross(a, b, c),
        cross(a, b, d),
        cross(c, d, a),
        cross(c, d, b),
    );
    (ab_c.signum() != ab_d.signum()
        && cd_a.signum() != cd_b.signum()
        && ab_c != 0
        && ab_d != 0
        && cd_a != 0
        && cd_b != 0)
        || on_segment(a, b, c)
        || on_segment(a, b, d)
        || on_segment(c, d, a)
        || on_segment(c, d, b)
}
fn inside(poly: &[SurfacePt], p: SurfacePt) -> bool {
    let mut result = false;
    for (a, b) in poly
        .iter()
        .copied()
        .zip(poly.iter().copied().cycle().skip(1))
        .take(poly.len())
    {
        if on_segment(a, b, p) {
            return true;
        }
        if (a.y > p.y) != (b.y > p.y) {
            let side = cross(a, b, p);
            if (b.y > a.y && side > 0) || (b.y < a.y && side < 0) {
                result = !result;
            }
        }
    }
    result
}
pub fn overlaps(poly: &[SurfacePt], b: &HitBox) -> bool {
    if !is_valid_polygon(poly) {
        return false;
    }
    let corners = [
        SurfacePt { x: b.x0, y: b.y0 },
        SurfacePt { x: b.x1, y: b.y0 },
        SurfacePt { x: b.x1, y: b.y1 },
        SurfacePt { x: b.x0, y: b.y1 },
    ];
    let center = SurfacePt {
        x: ((i64::from(b.x0) + i64::from(b.x1)) / 2) as i32,
        y: ((i64::from(b.y0) + i64::from(b.y1)) / 2) as i32,
    };
    corners
        .iter()
        .copied()
        .chain(std::iter::once(center))
        .any(|p| inside(poly, p))
        || poly.iter().copied().any(|p| b.contains_pt(p))
        || poly
            .iter()
            .copied()
            .zip(poly.iter().copied().cycle().skip(1))
            .take(poly.len())
            .any(|(a, c)| {
                corners
                    .iter()
                    .copied()
                    .zip(corners.iter().copied().cycle().skip(1))
                    .take(4)
                    .any(|(d, e)| intersects(a, c, d, e))
            })
}
pub fn filter_hits_with(
    poly: &[SurfacePt],
    targets: &[LassoTarget],
    overlaps: impl Fn(&[SurfacePt], &HitBox) -> bool,
) -> Vec<LassoTarget> {
    if !is_valid_polygon(poly) {
        return vec![];
    }
    targets
        .iter()
        .filter(|t| overlaps(poly, &t.hit_box))
        .cloned()
        .collect()
}
pub fn filter_hits(poly: &[SurfacePt], targets: &[LassoTarget]) -> Vec<LassoTarget> {
    filter_hits_with(poly, targets, overlaps)
}
pub fn extract_media_ids(hits: &[LassoTarget]) -> Vec<u64> {
    hits.iter()
        .filter_map(|t| match t.kind {
            TargetKind::MediaElement { id } => Some(id),
            _ => None,
        })
        .collect()
}
fn terminator(c: char) -> bool {
    matches!(c, '.' | '!' | '?' | '。' | '！' | '？' | '\n')
}
pub fn expand_to_sentence(text: &str, from: usize, to: usize) -> (usize, usize) {
    let mut boundaries: Vec<usize> = text.char_indices().map(|(i, _)| i).collect();
    boundaries.push(text.len());
    let chars: Vec<char> = text.chars().collect();
    let index = |byte: usize| boundaries.partition_point(|&b| b <= byte).saturating_sub(1);
    let f = index(from);
    let t = index(to).max(f);
    let mut start = f;
    while start > 0 && !terminator(chars[start - 1]) {
        start -= 1;
    }
    let mut end = if f < t { t - 1 } else { t };
    while end < chars.len() {
        let c = chars[end];
        end += 1;
        if terminator(c) {
            break;
        }
    }
    (boundaries[start], boundaries[end.max(t)])
}
pub fn expand_block_hit(block_text: &str, from: usize, to: usize) -> (usize, usize) {
    expand_to_sentence(block_text, from, to)
}
pub fn select(
    poly: &[SurfacePt],
    targets: &[LassoTarget],
    mut block_text: impl FnMut(u64) -> Option<String>,
) -> Option<SelectionExtracted> {
    let hits = filter_hits(poly, targets);
    let mut blocks: Vec<(u64, usize, usize)> = Vec::new();
    let mut crop: Option<HitBox> = None;
    for hit in &hits {
        let b = hit.hit_box;
        crop = Some(match crop {
            None => b,
            Some(c) => HitBox {
                x0: c.x0.min(b.x0),
                y0: c.y0.min(b.y0),
                x1: c.x1.max(b.x1),
                y1: c.y1.max(b.y1),
            },
        });
        if let TargetKind::TextSpan { block_id, from, to } = hit.kind {
            if let Some(item) = blocks.iter_mut().find(|item| item.0 == block_id) {
                item.1 = item.1.min(from);
                item.2 = item.2.max(to);
            } else {
                blocks.push((block_id, from, to));
            }
        }
    }
    let mut ranges = Vec::new();
    let mut texts = Vec::new();
    for (id, from, to) in blocks {
        let text = block_text(id)?;
        let (start, end) = expand_block_hit(&text, from, to);
        texts.push(text[start..end].to_owned());
        ranges.push((id, start..end));
    }
    Some(SelectionExtracted {
        text_ranges: ranges,
        expanded_text: texts.join("\n"),
        media_elements: extract_media_ids(&hits),
        crop_box: crop,
    })
}
#[cfg(test)]
mod tests {
    use super::*;
    fn pt(x: i32, y: i32) -> SurfacePt {
        SurfacePt { x, y }
    }
    fn bx(x0: i32, y0: i32, x1: i32, y1: i32) -> HitBox {
        HitBox { x0, y0, x1, y1 }
    }
    #[test]
    fn lasso_overlap_cases() {
        assert!(overlaps(
            &[pt(1, 1), pt(2, 1), pt(1, 2)],
            &bx(0, 0, 100, 100)
        ));
        assert!(overlaps(
            &[pt(0, 0), pt(30, 0), pt(30, 30), pt(0, 30)],
            &bx(10, 10, 20, 20)
        ));
        assert!(overlaps(
            &[pt(-10, -9), pt(-9, -10), pt(30, 29), pt(29, 30)],
            &bx(0, 0, 20, 20)
        ));
        assert!(!overlaps(
            &[pt(30, 30), pt(40, 30), pt(40, 40)],
            &bx(0, 0, 20, 20)
        ));
        assert!(overlaps(
            &[
                pt(i32::MIN, i32::MIN),
                pt(i32::MAX, i32::MIN),
                pt(i32::MAX, i32::MAX)
            ],
            &bx(0, 0, 1, 1)
        ));
    }
    #[test]
    fn lasso_sentence_utf8() {
        assert_eq!(expand_to_sentence("One. Two.", 0, 4), (0, 4));
        assert_eq!(expand_to_sentence("One. Two.", 6, 7), (4, 9));
        let s = "今日は。晴れ！😀?";
        assert_eq!(
            &s[expand_to_sentence(s, 12, 15).0..expand_to_sentence(s, 12, 15).1],
            "晴れ！"
        );
        assert_eq!(
            &s[expand_to_sentence(s, 21, 25).0..expand_to_sentence(s, 21, 25).1],
            "😀?"
        );
    }
    #[test]
    fn lasso_selection_missing_and_empty() {
        let poly = [pt(0, 0), pt(10, 0), pt(10, 10), pt(0, 10)];
        let hits = vec![
            LassoTarget {
                hit_box: bx(1, 1, 2, 2),
                kind: TargetKind::TextSpan {
                    block_id: 1,
                    from: 0,
                    to: 1,
                },
            },
            LassoTarget {
                hit_box: bx(2, 2, 3, 3),
                kind: TargetKind::TextSpan {
                    block_id: 2,
                    from: 0,
                    to: 1,
                },
            },
        ];
        assert_eq!(
            select(&poly, &hits, |id| (id == 1).then(|| "Hi.".to_owned())),
            None
        );
        assert_eq!(
            select(&poly[..2], &hits, |_| None),
            Some(SelectionExtracted {
                text_ranges: vec![],
                expanded_text: String::new(),
                media_elements: vec![],
                crop_box: None
            })
        );
    }
}
