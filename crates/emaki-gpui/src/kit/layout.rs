//! Display-free geometry following design-gpui-port.md §3.7.1.
//! Wrap mapping approach: gpui-base 0.11.0 input/editor/display_map.
use std::ops::Range;

use super::lasso_surface::LassoFrame;
use super::text_cache::TextShapeCache;
use emaki_core::lasso::{HitBox, LassoTarget, TargetKind};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct IRect {
    pub x: i32,
    pub y: i32,
    pub w: i32,
    pub h: i32,
}
impl IRect {
    pub fn intersect(self, other: Self) -> Self {
        let x = self.x.max(other.x);
        let y = self.y.max(other.y);
        let right = self
            .x
            .saturating_add(self.w)
            .min(other.x.saturating_add(other.w));
        let bottom = self
            .y
            .saturating_add(self.h)
            .min(other.y.saturating_add(other.h));
        Self {
            x,
            y,
            w: right.saturating_sub(x).max(0),
            h: bottom.saturating_sub(y).max(0),
        }
    }
    pub fn is_empty(self) -> bool {
        self.w <= 0 || self.h <= 0
    }
    pub fn to_hit_box(self) -> HitBox {
        HitBox {
            x0: self.x,
            y0: self.y,
            x1: self.x.saturating_add(self.w),
            y1: self.y.saturating_add(self.h),
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GeomRun {
    pub byte_range: Range<usize>,
    pub rect: IRect,
    pub composing: bool,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VisualRow {
    pub line: usize,
    pub wrap_index: u32,
    pub byte_range: Range<usize>,
    pub rect: IRect,
    pub runs: Vec<GeomRun>,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LayoutInputs {
    pub doc_version: u64,
    pub scroll_y: i32,
    pub viewport: IRect,
    pub wrap_width: i32,
    pub fold_version: u64,
    pub font_key: u64,
    pub ime_marked_range: Option<Range<usize>>,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LayoutSnapshot {
    pub revision: u64,
    pub inputs: LayoutInputs,
    pub text_origin_x: i32,
    pub rows: Vec<VisualRow>,
    pub media: Vec<(u64, IRect)>,
}

/// Shaped, surface-local geometry for IME queries, kept separate from lasso runs.
#[derive(Debug, Clone)]
pub(crate) struct ImeGlyph {
    pub bytes: Range<usize>,
    pub x0: i32,
    pub x1: i32,
}

#[derive(Debug, Clone)]
pub(crate) struct ImeRow {
    pub rect: IRect,
    pub stops: Vec<(usize, i32)>,
    pub glyphs: Vec<ImeGlyph>,
}

pub fn split_runs(text: &str, byte_offset: usize, run_boundaries: &[usize]) -> Vec<Range<usize>> {
    let mut result = Vec::new();
    let mut start = None;
    for (i, c) in text.char_indices() {
        let absolute = byte_offset + i;
        if (c.is_whitespace() || run_boundaries.contains(&absolute))
            && let Some(s) = start.take()
        {
            result.push(s..absolute);
        }
        if !c.is_whitespace() && start.is_none() {
            start = Some(absolute);
        }
    }
    if let Some(s) = start {
        result.push(s..byte_offset + text.len());
    }
    result
}
pub fn clip_rows(rows: Vec<VisualRow>, viewport: IRect) -> Vec<VisualRow> {
    rows.into_iter()
        .filter_map(|mut row| {
            row.rect = row.rect.intersect(viewport);
            if row.rect.is_empty() {
                return None;
            }
            row.runs = row
                .runs
                .into_iter()
                .filter_map(|mut run| {
                    run.rect = run.rect.intersect(viewport);
                    (!run.rect.is_empty()).then_some(run)
                })
                .collect();
            Some(row)
        })
        .collect()
}
pub fn snapshot_to_targets(
    snap: &LayoutSnapshot,
    block_of: impl Fn(usize) -> (u64, usize),
) -> Vec<LassoTarget> {
    let mut targets = Vec::new();
    for row in &snap.rows {
        let (block_id, start) = block_of(row.line);
        for run in &row.runs {
            if !run.composing {
                targets.push(LassoTarget {
                    hit_box: run.rect.to_hit_box(),
                    kind: TargetKind::TextSpan {
                        block_id,
                        from: run.byte_range.start.saturating_sub(start),
                        to: run.byte_range.end.saturating_sub(start),
                    },
                });
            }
        }
    }
    targets.extend(snap.media.iter().map(|(id, rect)| LassoTarget {
        hit_box: rect.to_hit_box(),
        kind: TargetKind::MediaElement { id: *id },
    }));
    targets
}
#[derive(Debug, Default)]
pub struct SurfaceState {
    snapshot: Option<LayoutSnapshot>,
    valid: bool,
    next_revision: u64,
    ime_rows: Vec<ImeRow>,
    text_cache: TextShapeCache,
}
impl SurfaceState {
    pub fn invalidate(&mut self) {
        self.valid = false;
    }

    /// Takes ownership of the per-surface text shaping cache for a prepaint pass.
    pub(crate) fn take_text_cache(&mut self) -> TextShapeCache {
        std::mem::take(&mut self.text_cache)
    }

    /// Restores the per-surface text shaping cache after a prepaint pass.
    pub(crate) fn restore_text_cache(&mut self, cache: TextShapeCache) {
        self.text_cache = cache;
    }
    pub fn publish(
        &mut self,
        inputs: LayoutInputs,
        text_origin_x: i32,
        rows: Vec<VisualRow>,
        media: Vec<(u64, IRect)>,
    ) -> u64 {
        self.ime_rows.clear();
        self.next_revision = self.next_revision.saturating_add(1);
        let revision = self.next_revision;
        self.snapshot = Some(LayoutSnapshot {
            revision,
            inputs,
            text_origin_x,
            rows,
            media,
        });
        self.valid = true;
        revision
    }
    pub fn frame(
        &self,
        live: &LayoutInputs,
        block_of: impl Fn(usize) -> (u64, usize),
    ) -> Option<LassoFrame> {
        let snap = self.snapshot.as_ref()?;
        (self.valid && snap.inputs == *live).then(|| LassoFrame {
            revision: snap.revision,
            targets: snapshot_to_targets(snap, block_of),
        })
    }
    pub fn is_current(&self, revision: u64, live: &LayoutInputs) -> bool {
        self.valid
            && self
                .snapshot
                .as_ref()
                .is_some_and(|s| s.revision == revision && s.inputs == *live)
    }
    pub fn snapshot(&self) -> Option<&LayoutSnapshot> {
        self.snapshot.as_ref()
    }

    /// Install geometry only for the snapshot just published in the same update.
    pub(crate) fn set_ime_rows(&mut self, revision: u64, rows: Vec<ImeRow>) {
        if self.valid
            && self
                .snapshot
                .as_ref()
                .is_some_and(|s| s.revision == revision)
        {
            self.ime_rows = rows;
        }
    }

    pub(crate) fn ime_bounds(&self, live: &LayoutInputs, range: Range<usize>) -> Option<IRect> {
        let snapshot = self.snapshot.as_ref()?;
        if !self.is_current(snapshot.revision, live) || range.end < range.start {
            return None;
        }
        let viewport = live.viewport;
        for row in &self.ime_rows {
            let visible = row.rect.intersect(viewport);
            if visible.is_empty() {
                continue;
            }
            let (left, right) = if range.is_empty() {
                let Some((_, x)) = row.stops.iter().find(|(byte, _)| *byte == range.start) else {
                    continue;
                };
                (*x, *x)
            } else {
                let mut glyphs = row
                    .glyphs
                    .iter()
                    .filter(|g| g.bytes.start < range.end && range.start < g.bytes.end);
                let Some(first) = glyphs.next() else { continue };
                glyphs.fold(
                    (first.x0.min(first.x1), first.x0.max(first.x1)),
                    |(left, right), glyph| {
                        (
                            left.min(glyph.x0).min(glyph.x1),
                            right.max(glyph.x0).max(glyph.x1),
                        )
                    },
                )
            };
            let viewport_right = viewport.x.saturating_add(viewport.w);
            if right < viewport.x || left > viewport_right {
                continue;
            }
            let x = left.max(viewport.x);
            let right = right.min(viewport_right);
            return Some(IRect {
                x,
                y: visible.y,
                w: right.saturating_sub(x),
                h: visible.h,
            });
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use emaki_core::lasso::{SurfacePt, select};

    fn rect(x: i32, y: i32, w: i32, h: i32) -> IRect {
        IRect { x, y, w, h }
    }
    fn polygon(x: i32, y: i32, w: i32, h: i32) -> Vec<SurfacePt> {
        vec![
            SurfacePt { x, y },
            SurfacePt { x: x + w, y },
            SurfacePt { x: x + w, y: y + h },
            SurfacePt { x, y: y + h },
        ]
    }
    fn inputs() -> LayoutInputs {
        LayoutInputs {
            doc_version: 1,
            scroll_y: 0,
            viewport: rect(40, 0, 100, 30),
            wrap_width: 100,
            fold_version: 0,
            font_key: 0,
            ime_marked_range: None,
        }
    }

    #[test]
    fn ime_geometry_clips_and_tracks_wrapped_rows() {
        let live = inputs();
        let mut surface = SurfaceState::default();
        let revision = surface.publish(live.clone(), 40, vec![], vec![]);
        surface.set_ime_rows(
            revision,
            vec![
                ImeRow {
                    rect: rect(40, -5, 100, 10),
                    stops: vec![(0, 45)],
                    glyphs: vec![
                        ImeGlyph {
                            bytes: 0..1,
                            x0: 45,
                            x1: 50,
                        },
                        ImeGlyph {
                            bytes: 1..2,
                            x0: 50,
                            x1: 55,
                        },
                    ],
                },
                ImeRow {
                    rect: rect(40, 5, 100, 10),
                    stops: vec![(2, 47)],
                    glyphs: vec![
                        ImeGlyph {
                            bytes: 1..2,
                            x0: 40,
                            x1: 47,
                        },
                        ImeGlyph {
                            bytes: 2..6,
                            x0: 47,
                            x1: 60,
                        },
                    ],
                },
            ],
        );
        assert_eq!(surface.ime_bounds(&live, 1..2), Some(rect(50, 0, 5, 5)));
        assert_eq!(surface.ime_bounds(&live, 2..6), Some(rect(47, 5, 13, 10)));
        assert_eq!(surface.ime_bounds(&live, 2..2), Some(rect(47, 5, 0, 10)));
        let mut changed = live.clone();
        changed.scroll_y = 1;
        assert!(surface.ime_bounds(&changed, 2..2).is_none());
        surface.invalidate();
        assert!(surface.ime_bounds(&live, 2..2).is_none());
    }
    #[test]
    fn wrapped_geometry_clipping_and_freshness() {
        // The first sentence ends before row two, so select's documented
        // sentence expansion leaves exactly the row-two word.
        let text = "猫😀\t。犬。";
        assert_eq!(split_runs(text, 0, &[]), vec![0..7, 8..17]);
        assert_eq!(
            split_runs(text, 0, &[3, 11]),
            vec![0..3, 3..7, 8..11, 11..17]
        );
        let rows = vec![
            VisualRow {
                line: 0,
                wrap_index: 0,
                byte_range: 0..11,
                rect: rect(40, -5, 100, 10),
                runs: vec![
                    GeomRun {
                        byte_range: 0..7,
                        rect: rect(40, -5, 20, 10),
                        composing: false,
                    },
                    GeomRun {
                        byte_range: 8..11,
                        rect: rect(150, -5, 10, 10),
                        composing: false,
                    },
                ],
            },
            VisualRow {
                line: 0,
                wrap_index: 1,
                byte_range: 11..17,
                rect: rect(40, 5, 100, 10),
                runs: vec![GeomRun {
                    byte_range: 11..17,
                    rect: rect(40, 5, 10, 10),
                    composing: false,
                }],
            },
        ];
        let clipped = clip_rows(rows, inputs().viewport);
        assert_eq!(clipped[0].runs.len(), 1);
        assert_eq!(clipped[0].runs[0].rect, rect(40, 0, 20, 5));
        let mut surface = SurfaceState::default();
        let live = inputs();
        let old = surface.publish(live.clone(), 40, clipped.clone(), vec![]);
        let frame = surface.frame(&live, |_| (1, 0)).expect("published");
        let hit =
            select(&polygon(41, 6, 5, 5), &frame.targets, |_| Some(text.into())).expect("text");
        assert_eq!(
            frame.targets[1].kind,
            TargetKind::TextSpan {
                block_id: 1,
                from: 11,
                to: 17
            }
        );
        assert_eq!(hit.text_ranges, vec![(1, 11..17)]);
        assert_eq!(hit.expanded_text, "犬。");
        assert!(
            select(&polygon(1, 1, 10, 10), &frame.targets, |_| Some(
                text.into()
            ))
            .expect("empty")
            .text_ranges
            .is_empty()
        );
        let mut composing = clipped;
        composing[1].runs[0].composing = true;
        let new = surface.publish(live.clone(), 40, composing, vec![]);
        assert_ne!(old, new);
        assert!(!surface.is_current(old, &live));
        assert_eq!(
            surface.frame(&live, |_| (1, 0)).expect("new").targets.len(),
            1
        );
        assert_eq!(surface.frame(&live, |_| (1, 0)).expect("new").revision, new);
        let mut changed = live.clone();
        changed.doc_version += 1;
        assert!(surface.frame(&changed, |_| (1, 0)).is_none());
        surface.invalidate();
        assert!(surface.frame(&live, |_| (1, 0)).is_none());
        let revised = surface.publish(
            changed.clone(),
            40,
            vec![VisualRow {
                line: 0,
                wrap_index: 0,
                byte_range: 2..3,
                rect: rect(40, 0, 10, 10),
                runs: vec![GeomRun {
                    byte_range: 2..3,
                    rect: rect(40, 0, 10, 10),
                    composing: false,
                }],
            }],
            vec![],
        );
        assert!(surface.is_current(revised, &changed));
        assert_eq!(
            surface
                .frame(&changed, |_| (1, 0))
                .expect("revised")
                .targets[0]
                .kind,
            TargetKind::TextSpan {
                block_id: 1,
                from: 2,
                to: 3
            }
        );
    }
}
