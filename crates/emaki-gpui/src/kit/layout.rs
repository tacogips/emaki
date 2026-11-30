//! Display-free geometry following design-gpui-port.md §3.7.1.
//! Wrap mapping approach: gpui-base 0.11.0 input/editor/display_map.
use std::ops::Range;

use super::lasso_surface::LassoFrame;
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
}
impl SurfaceState {
    pub fn invalidate(&mut self) {
        self.valid = false;
    }
    pub fn publish(
        &mut self,
        inputs: LayoutInputs,
        text_origin_x: i32,
        rows: Vec<VisualRow>,
        media: Vec<(u64, IRect)>,
    ) -> u64 {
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
}
