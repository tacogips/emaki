//! Revision-gated lasso extraction deadline.
//! The overlay painting approach references gpui-pre/examples/painting.rs.
use emaki_core::lasso::SelectionExtracted;

use super::lasso_surface::LassoFrame;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CancelReason {
    StaleLayout,
    InvalidPolygon,
    Escape,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LassoEvent {
    SelectionExtracted(SelectionExtracted),
    Cancelled(CancelReason),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Step {
    Emit(SelectionExtracted),
    Pending,
    Cancel(CancelReason),
    Idle,
}

/// Tracks retries; callers attempt extraction from each returned frame and
/// complete it with `on_extracted` or `on_block_text_missing`.
#[derive(Debug, Default)]
pub struct ExtractionMachine {
    active: bool,
    pending: bool,
    frames: u8,
    pub start_revision: Option<u64>,
}

impl ExtractionMachine {
    pub fn on_stroke_start(&mut self, start_revision: Option<u64>) -> Step {
        let replaced = self.pending;
        self.active = true;
        self.pending = false;
        self.frames = 0;
        self.start_revision = start_revision;
        if replaced {
            Step::Cancel(CancelReason::StaleLayout)
        } else {
            Step::Idle
        }
    }

    pub fn on_release(&mut self, _frame: Option<LassoFrame>) -> Step {
        if !self.active {
            return Step::Idle;
        }
        self.pending = true;
        Step::Pending
    }

    pub fn on_frame_tick(&mut self, frame: Option<LassoFrame>) -> Step {
        if !self.pending {
            return Step::Idle;
        }
        self.frames = self.frames.saturating_add(1);
        if frame.is_none() && self.frames >= 2 {
            self.cancel(CancelReason::StaleLayout)
        } else {
            Step::Pending
        }
    }

    pub fn on_surface_published(&mut self, _frame: Option<LassoFrame>) -> Step {
        if self.pending {
            Step::Pending
        } else {
            Step::Idle
        }
    }

    pub fn on_block_text_missing(&mut self) -> Step {
        if !self.pending {
            return Step::Idle;
        }
        if self.frames >= 2 {
            self.cancel(CancelReason::StaleLayout)
        } else {
            Step::Pending
        }
    }

    /// Resolve one frame, reading every touched block against its revision.
    pub fn extract(
        &mut self,
        polygon: &[emaki_core::lasso::SurfacePt],
        frame: &LassoFrame,
        mut block_text: impl FnMut(u64, u64) -> Option<String>,
    ) -> Step {
        if !self.pending {
            return Step::Idle;
        }
        match emaki_core::lasso::select(polygon, &frame.targets, |id| {
            block_text(id, frame.revision)
        }) {
            Some(selection) => self.on_extracted(selection),
            None => self.on_block_text_missing(),
        }
    }

    pub fn on_extracted(&mut self, selection: SelectionExtracted) -> Step {
        if !self.pending {
            return Step::Idle;
        }
        self.active = false;
        self.pending = false;
        Step::Emit(selection)
    }

    pub fn cancel(&mut self, reason: CancelReason) -> Step {
        if !self.active {
            return Step::Idle;
        }
        self.active = false;
        self.pending = false;
        Step::Cancel(reason)
    }
}

/// Generic entity that draws over a surface implementing `LassoSurface`.
pub struct LassoOverlay<S: super::lasso_surface::LassoSurface + 'static> {
    surface: gpui::Entity<S>,
    machine: ExtractionMachine,
    points: Vec<emaki_core::lasso::SurfacePt>,
    bounds: Option<gpui::Bounds<gpui::Pixels>>,
    focus: gpui::FocusHandle,
    drawing: bool,
    subscription: Option<gpui::Subscription>,
    generation: u64,
}

impl<S: super::lasso_surface::LassoSurface + 'static> gpui::EventEmitter<LassoEvent>
    for LassoOverlay<S>
{
}

impl<S: super::lasso_surface::LassoSurface + 'static> LassoOverlay<S> {
    pub fn new(surface: gpui::Entity<S>, cx: &mut gpui::Context<Self>) -> Self {
        Self {
            surface,
            machine: ExtractionMachine::default(),
            points: Vec::new(),
            bounds: None,
            focus: cx.focus_handle(),
            drawing: false,
            subscription: None,
            generation: 0,
        }
    }

    fn local(&self, point: gpui::Point<gpui::Pixels>) -> Option<emaki_core::lasso::SurfacePt> {
        let bounds = self.bounds?;
        let x: f32 = (point.x - bounds.left()).into();
        let y: f32 = (point.y - bounds.top()).into();
        Some(emaki_core::lasso::SurfacePt {
            x: x.round() as i32,
            y: y.round() as i32,
        })
    }

    fn finish(&mut self, step: Step, cx: &mut gpui::Context<Self>) {
        match step {
            Step::Emit(value) => {
                self.subscription = None;
                self.points.clear();
                cx.emit(LassoEvent::SelectionExtracted(value));
            }
            Step::Cancel(reason) => {
                self.subscription = None;
                self.points.clear();
                cx.emit(LassoEvent::Cancelled(reason));
            }
            Step::Pending | Step::Idle => {}
        }
        cx.notify();
    }

    fn extract(&mut self, frame: Option<LassoFrame>, cx: &mut gpui::Context<Self>) {
        if let Some(frame) = frame {
            let surface = &self.surface;
            let step = self.machine.extract(&self.points, &frame, |id, revision| {
                surface.read(cx).block_text(id, revision, cx)
            });
            self.finish(step, cx);
        }
    }

    fn schedule(&self, window: &mut gpui::Window, cx: &mut gpui::Context<Self>) {
        let generation = self.generation;
        cx.on_next_frame(window, move |this, window, cx| {
            if this.generation != generation || !this.machine.pending {
                return;
            }
            let frame = this.surface.read(cx).lasso_frame(cx);
            let step = this.machine.on_frame_tick(frame.clone());
            if matches!(step, Step::Pending) {
                this.extract(frame, cx);
            } else {
                this.finish(step, cx);
            }
            if this.machine.pending {
                this.schedule(window, cx);
            }
        });
    }

    fn down(
        &mut self,
        event: &gpui::MouseDownEvent,
        window: &mut gpui::Window,
        cx: &mut gpui::Context<Self>,
    ) {
        let Some(point) = self.local(event.position) else {
            return;
        };
        window.focus(&self.focus, cx);
        self.generation = self.generation.wrapping_add(1);
        let revision = self
            .surface
            .read(cx)
            .lasso_frame(cx)
            .map(|frame| frame.revision);
        let step = self.machine.on_stroke_start(revision);
        self.finish(step, cx);
        self.subscription = None;
        self.points = vec![point];
        self.drawing = true;
        cx.notify();
    }

    fn moved(
        &mut self,
        event: &gpui::MouseMoveEvent,
        _: &mut gpui::Window,
        cx: &mut gpui::Context<Self>,
    ) {
        if self.drawing
            && let Some(point) = self.local(event.position)
        {
            self.points.push(point);
            cx.notify();
        }
    }

    fn up(
        &mut self,
        event: &gpui::MouseUpEvent,
        window: &mut gpui::Window,
        cx: &mut gpui::Context<Self>,
    ) {
        if !self.drawing {
            return;
        }
        self.drawing = false;
        if let Some(point) = self.local(event.position) {
            self.points.push(point);
        }
        if !emaki_core::lasso::is_valid_polygon(&self.points) {
            let step = self.machine.cancel(CancelReason::InvalidPolygon);
            self.finish(step, cx);
            return;
        }
        let frame = self.surface.read(cx).lasso_frame(cx);
        self.machine.on_release(frame.clone());
        self.extract(frame, cx);
        if self.machine.pending {
            let surface = self.surface.clone();
            self.subscription = Some(cx.observe_in(&surface, window, |this, _, _, cx| {
                let frame = this.surface.read(cx).lasso_frame(cx);
                if matches!(
                    this.machine.on_surface_published(frame.clone()),
                    Step::Pending
                ) {
                    this.extract(frame, cx);
                }
            }));
            self.schedule(window, cx);
        }
    }
}

impl<S: super::lasso_surface::LassoSurface + 'static> gpui::Render for LassoOverlay<S> {
    fn render(
        &mut self,
        _: &mut gpui::Window,
        cx: &mut gpui::Context<Self>,
    ) -> impl gpui::IntoElement {
        use gpui::{prelude::*, *};
        let entity = cx.entity();
        let points = self.points.clone();
        let hits = self
            .surface
            .read(cx)
            .lasso_frame(cx)
            .map(|frame| emaki_core::lasso::filter_hits(&points, &frame.targets))
            .unwrap_or_default();
        div()
            .size_full()
            .track_focus(&self.focus)
            .on_mouse_down(MouseButton::Left, cx.listener(Self::down))
            .on_mouse_move(cx.listener(Self::moved))
            .on_mouse_up(MouseButton::Left, cx.listener(Self::up))
            .on_mouse_up_out(MouseButton::Left, cx.listener(Self::up))
            .on_key_down(cx.listener(|this, event: &KeyDownEvent, _, cx| {
                if event.keystroke.key == "escape" {
                    this.drawing = false;
                    this.generation = this.generation.wrapping_add(1);
                    let step = this.machine.cancel(CancelReason::Escape);
                    this.finish(step, cx);
                }
            }))
            .child(
                canvas(
                    move |bounds, _, cx| {
                        entity.update(cx, |this, _| this.bounds = Some(bounds));
                    },
                    move |bounds, _, window, _| {
                        for hit in &hits {
                            let b = hit.hit_box;
                            window.paint_quad(fill(
                                Bounds::from_corners(
                                    point(
                                        bounds.left() + px(b.x0 as f32),
                                        bounds.top() + px(b.y0 as f32),
                                    ),
                                    point(
                                        bounds.left() + px(b.x1 as f32),
                                        bounds.top() + px(b.y1 as f32),
                                    ),
                                ),
                                hsla(0.58, 0.8, 0.5, 0.25),
                            ));
                        }
                        if let Some(first) = points.first() {
                            let mut path = PathBuilder::stroke(px(2.0));
                            path.move_to(point(
                                bounds.left() + px(first.x as f32),
                                bounds.top() + px(first.y as f32),
                            ));
                            for p in points.iter().skip(1) {
                                path.line_to(point(
                                    bounds.left() + px(p.x as f32),
                                    bounds.top() + px(p.y as f32),
                                ));
                            }
                            if let Ok(path) = path.build() {
                                window.paint_path(path, hsla(0.58, 0.8, 0.5, 0.9));
                            }
                        }
                    },
                )
                .size_full(),
            )
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn polygon() -> Vec<emaki_core::lasso::SurfacePt> {
        use emaki_core::lasso::SurfacePt;
        vec![
            SurfacePt { x: 0, y: 0 },
            SurfacePt { x: 10, y: 0 },
            SurfacePt { x: 10, y: 10 },
            SurfacePt { x: 0, y: 10 },
        ]
    }
    fn frame(revision: u64, from: usize) -> LassoFrame {
        use emaki_core::lasso::{HitBox, LassoTarget, TargetKind};
        LassoFrame {
            revision,
            targets: vec![LassoTarget {
                hit_box: HitBox {
                    x0: 1,
                    y0: 1,
                    x1: 2,
                    y1: 2,
                },
                kind: TargetKind::TextSpan {
                    block_id: 4,
                    from,
                    to: from + 1,
                },
            }],
        }
    }
    fn attempt(m: &mut ExtractionMachine, f: &LassoFrame) -> Step {
        m.extract(&polygon(), f, |id, rev| {
            (id == 4 && rev == f.revision).then(|| "One. Two.".to_owned())
        })
    }
    #[test]
    fn release_with_frame_emits() {
        let mut m = ExtractionMachine::default();
        m.on_stroke_start(Some(1));
        let f = frame(1, 0);
        m.on_release(Some(f.clone()));
        let Step::Emit(value) = attempt(&mut m, &f) else {
            panic!("expected selection")
        };
        assert_eq!(value.text_ranges, vec![(4, 0..4)]);
        assert_eq!(m.on_frame_tick(Some(f)), Step::Idle);
    }
    #[test]
    fn pending_publish_uses_new_revision() {
        let mut m = ExtractionMachine::default();
        m.on_stroke_start(Some(1));
        assert_eq!(m.on_release(None), Step::Pending);
        let f = frame(2, 6);
        assert_eq!(m.on_surface_published(Some(f.clone())), Step::Pending);
        let Step::Emit(value) = attempt(&mut m, &f) else {
            panic!("expected selection")
        };
        assert_eq!(value.text_ranges, vec![(4, 4..9)]);
    }
    #[test]
    fn first_tick_can_emit() {
        let mut m = ExtractionMachine::default();
        m.on_stroke_start(None);
        m.on_release(None);
        let f = frame(3, 0);
        assert_eq!(m.on_frame_tick(Some(f.clone())), Step::Pending);
        assert!(matches!(attempt(&mut m, &f), Step::Emit(_)));
    }
    #[test]
    fn missing_text_retries_with_one_revision() {
        let mut m = ExtractionMachine::default();
        m.on_stroke_start(Some(1));
        let old = frame(1, 0);
        m.on_release(Some(old.clone()));
        assert_eq!(
            m.extract(&polygon(), &old, |_, revision| {
                assert_eq!(revision, 1);
                None
            }),
            Step::Pending
        );
        let fresh = frame(2, 6);
        m.on_surface_published(Some(fresh.clone()));
        let step = m.extract(&polygon(), &fresh, |_, revision| {
            assert_eq!(revision, 2);
            Some("One. Two.".into())
        });
        let Step::Emit(value) = step else {
            panic!("expected selection")
        };
        assert_eq!(value.text_ranges, vec![(4, 4..9)]);
    }
    #[test]
    fn second_tick_missing_text_cancels_once() {
        let mut m = ExtractionMachine::default();
        m.on_stroke_start(None);
        m.on_release(None);
        assert_eq!(m.on_frame_tick(None), Step::Pending);
        let f = frame(4, 0);
        assert_eq!(m.on_frame_tick(Some(f.clone())), Step::Pending);
        assert_eq!(
            m.extract(&polygon(), &f, |_, _| None),
            Step::Cancel(CancelReason::StaleLayout)
        );
        assert_eq!(m.on_surface_published(Some(f)), Step::Idle);
    }

    #[test]
    fn deadline_counts_only_frame_ticks_and_cancels_once() {
        let mut machine = ExtractionMachine::default();
        machine.on_stroke_start(None);
        assert_eq!(machine.on_release(None), Step::Pending);
        assert_eq!(machine.on_surface_published(None), Step::Pending);
        assert_eq!(machine.on_surface_published(None), Step::Pending);
        assert_eq!(machine.on_frame_tick(None), Step::Pending);
        assert_eq!(
            machine.on_frame_tick(None),
            Step::Cancel(CancelReason::StaleLayout)
        );
        assert_eq!(machine.on_frame_tick(None), Step::Idle);
        assert_eq!(machine.on_surface_published(None), Step::Idle);
    }

    #[test]
    fn replacement_cancels_pending_stroke() {
        let mut machine = ExtractionMachine::default();
        machine.on_stroke_start(Some(1));
        machine.on_release(None);
        assert_eq!(
            machine.on_stroke_start(Some(2)),
            Step::Cancel(CancelReason::StaleLayout)
        );
        assert_eq!(machine.start_revision, Some(2));
        assert_eq!(machine.on_frame_tick(None), Step::Idle);
    }
}
