//! Combined lasso snapshot. Text and IME remain owned by the text surface.
use crate::kit::{
    lasso_surface::LassoFrame,
    layout::{IRect, LayoutInputs, SurfaceState},
};

/// Publish after text prepaint, using the same media rectangles used by render.
#[derive(Default)]
pub(super) struct CombinedSnapshot {
    surface: SurfaceState,
    text_revision: Option<u64>,
}

impl CombinedSnapshot {
    pub(super) fn publish(&mut self, text: &SurfaceState, media: &[(u64, IRect)]) {
        let Some(snapshot) = text.snapshot() else {
            self.surface.invalidate();
            self.text_revision = None;
            return;
        };
        if !text.is_current(snapshot.revision, &snapshot.inputs) {
            self.surface.invalidate();
            self.text_revision = None;
            return;
        }
        let clipped = media
            .iter()
            .filter_map(|(id, rect)| {
                let rect = rect.intersect(snapshot.inputs.viewport);
                (!rect.is_empty()).then_some((*id, rect))
            })
            .collect();
        self.surface.publish(
            snapshot.inputs.clone(),
            snapshot.text_origin_x,
            snapshot.rows.clone(),
            clipped,
        );
        self.text_revision = Some(snapshot.revision);
    }

    fn source_is_current(&self, text: &SurfaceState, live: &LayoutInputs) -> bool {
        self.text_revision
            .is_some_and(|revision| text.is_current(revision, live))
    }

    pub(super) fn frame(
        &self,
        text: &SurfaceState,
        live: &LayoutInputs,
        block_of: impl Fn(usize) -> (u64, usize),
    ) -> Option<LassoFrame> {
        self.source_is_current(text, live)
            .then(|| self.surface.frame(live, block_of))
            .flatten()
    }

    pub(super) fn is_current(
        &self,
        text: &SurfaceState,
        live: &LayoutInputs,
        revision: u64,
    ) -> bool {
        self.source_is_current(text, live) && self.surface.is_current(revision, live)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::kit::layout::{GeomRun, ImeRow, VisualRow};
    use emaki_core::lasso::TargetKind;

    fn rect(x: i32, y: i32, w: i32, h: i32) -> IRect {
        IRect { x, y, w, h }
    }

    fn inputs() -> LayoutInputs {
        LayoutInputs {
            doc_version: 1,
            scroll_y: 0,
            viewport: rect(0, 0, 100, 100),
            wrap_width: 100,
            fold_version: 0,
            font_key: 0,
            ime_marked_range: None,
        }
    }

    #[test]
    fn combined_snapshot_clips_media_and_rejects_stale_text() {
        let live = inputs();
        let mut text = SurfaceState::default();
        let first = text.publish(
            live.clone(),
            0,
            vec![VisualRow {
                line: 0,
                wrap_index: 0,
                byte_range: 0..1,
                rect: rect(0, 0, 10, 10),
                runs: vec![GeomRun {
                    byte_range: 0..1,
                    rect: rect(0, 0, 10, 10),
                    composing: false,
                }],
            }],
            vec![],
        );
        text.set_ime_rows(
            first,
            vec![ImeRow {
                rect: rect(0, 0, 10, 10),
                stops: vec![(0, 4)],
                glyphs: vec![],
            }],
        );
        let mut combined = CombinedSnapshot::default();
        combined.publish(&text, &[(7, rect(90, 90, 20, 20)), (8, rect(200, 0, 5, 5))]);
        let frame = combined
            .frame(&text, &live, |_| (3, 0))
            .expect("current frame");
        assert_eq!(frame.targets.len(), 2);
        assert_eq!(frame.targets[1].kind, TargetKind::MediaElement { id: 7 });
        assert_eq!(frame.targets[1].hit_box.x1, 100);
        assert_eq!(frame.targets[1].hit_box.y1, 100);
        assert_eq!(text.ime_bounds(&live, 0..0), Some(rect(4, 0, 0, 10)));
        assert!(combined.is_current(&text, &live, frame.revision));
        text.publish(live.clone(), 0, vec![], vec![]);
        assert!(combined.frame(&text, &live, |_| (0, 0)).is_none());
        assert!(!combined.is_current(&text, &live, frame.revision));
        combined.publish(&text, &[(9, rect(1, 1, 2, 2))]);
        let refreshed = combined
            .frame(&text, &live, |_| (0, 0))
            .expect("republished");
        assert_ne!(refreshed.revision, frame.revision);
        assert_eq!(
            refreshed.targets[0].kind,
            TargetKind::MediaElement { id: 9 }
        );
        text.invalidate();
        assert!(combined.frame(&text, &live, |_| (0, 0)).is_none());
        combined.publish(&text, &[]);
        assert!(!combined.is_current(&text, &live, refreshed.revision));
    }
}
