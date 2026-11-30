//! Canvas part; painting approach references gpui-pre/examples/painting.rs.
use crate::{color::to_hsla, kit::widgets};
use emaki_core::{CanvasDoc, DrawTool, Pt, Rgba, ShapeKind};
use gpui::{
    App, Bounds, Context, EventEmitter, FocusHandle, Focusable, MouseButton, MouseDownEvent,
    MouseMoveEvent, MouseUpEvent, PathBuilder, Pixels, Point, Window, canvas, div, fill, point,
    prelude::*, px, size,
};

#[derive(Debug, Clone, Copy)]
pub enum DrawCanvasEvent {
    Changed,
}

#[derive(Clone, Copy)]
enum CanvasAction {
    Edit,
    Pan,
    Zoom,
}

fn accepts_action(editable: bool, action: CanvasAction) -> bool {
    editable || !matches!(action, CanvasAction::Edit)
}

pub fn gesture_to_shape(tool: DrawTool, start: Pt, end: Pt, path: &[Pt]) -> Option<ShapeKind> {
    match tool {
        DrawTool::Pen if path.len() >= 2 => Some(ShapeKind::Freehand(path.to_vec())),
        DrawTool::Rect if start.x != end.x && start.y != end.y => {
            Some(ShapeKind::Rect { a: start, b: end })
        }
        DrawTool::Ellipse if start.x != end.x && start.y != end.y => {
            Some(ShapeKind::Ellipse { a: start, b: end })
        }
        DrawTool::Line => Some(ShapeKind::Line { a: start, b: end }),
        DrawTool::Arrow => Some(ShapeKind::Arrow { a: start, b: end }),
        _ => None,
    }
}

pub struct DrawCanvasPart {
    doc: CanvasDoc,
    editable: bool,
    focus: FocusHandle,
    bounds: Option<Bounds<Pixels>>,
    start: Option<Pt>,
    current: Option<Pt>,
    path: Vec<Pt>,
    pan: Option<Point<Pixels>>,
}
impl EventEmitter<DrawCanvasEvent> for DrawCanvasPart {}
impl Focusable for DrawCanvasPart {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}
impl DrawCanvasPart {
    pub fn new(doc: CanvasDoc, editable: bool, cx: &mut Context<Self>) -> Self {
        Self {
            doc,
            editable,
            focus: cx.focus_handle(),
            bounds: None,
            start: None,
            current: None,
            path: Vec::new(),
            pan: None,
        }
    }
    pub fn doc(&self) -> &CanvasDoc {
        &self.doc
    }
    pub fn set_editable(&mut self, editable: bool) {
        self.editable = editable;
        if !editable {
            self.start = None;
            self.current = None;
            self.path.clear();
        }
    }
    fn world(&self, position: Point<Pixels>) -> Option<Pt> {
        let b = self.bounds?;
        Some(self.doc.camera.screen_to_world(Pt::new(
            (position.x - b.left()).into(),
            (position.y - b.top()).into(),
        )))
    }
    fn down(&mut self, e: &MouseDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        window.focus(&self.focus, cx);
        if !accepts_action(self.editable, CanvasAction::Edit) {
            return;
        }
        let Some(p) = self.world(e.position) else {
            return;
        };
        if self.doc.tool == DrawTool::Select {
            self.doc.selected_id = self.doc.hit_test(p);
        } else {
            self.start = Some(p);
            self.current = Some(p);
            self.path = vec![p];
        }
        cx.notify();
    }
    fn moved(&mut self, e: &MouseMoveEvent, _: &mut Window, cx: &mut Context<Self>) {
        if let Some(previous) = self.pan {
            let dx: f32 = (e.position.x - previous.x).into();
            let dy: f32 = (e.position.y - previous.y).into();
            self.doc.camera.pan_x -= dx / self.doc.camera.zoom;
            self.doc.camera.pan_y -= dy / self.doc.camera.zoom;
            self.pan = Some(e.position);
            cx.notify();
            return;
        }
        if self.start.is_none() {
            return;
        }
        if let Some(p) = self.world(e.position) {
            self.current = Some(p);
            if self.doc.tool == DrawTool::Pen {
                self.path.push(p);
            }
            cx.notify();
        }
    }
    fn up(&mut self, e: &MouseUpEvent, _: &mut Window, cx: &mut Context<Self>) {
        let Some(start) = self.start.take() else {
            return;
        };
        let end = self.world(e.position).or(self.current).unwrap_or(start);
        if self.doc.tool == DrawTool::Pen && self.path.last().copied() != Some(end) {
            self.path.push(end);
        }
        if accepts_action(self.editable, CanvasAction::Edit)
            && let Some(shape) = gesture_to_shape(self.doc.tool, start, end, &self.path)
        {
            let fill = matches!(shape, ShapeKind::Rect { .. } | ShapeKind::Ellipse { .. })
                .then(|| self.doc.active_color.with_alpha(0.18));
            self.doc.add_shape(shape, fill);
            cx.emit(DrawCanvasEvent::Changed);
        }
        self.current = None;
        self.path.clear();
        cx.notify();
    }
}
impl Render for DrawCanvasPart {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let entity = cx.entity().clone();
        let shapes = self.doc.shapes().to_vec();
        let camera = self.doc.camera;
        let selected = self.doc.selected_id;
        let tool = self.doc.tool;
        let color = self.doc.active_color;
        let width = self.doc.stroke_width;
        let preview = self
            .start
            .zip(self.current)
            .and_then(|(a, b)| gesture_to_shape(tool, a, b, &self.path));
        let mut bar = widgets::toolbar();
        if self.editable {
            for (id, label, choice) in [
                ("select", "Select", DrawTool::Select),
                ("pen", "Pen", DrawTool::Pen),
                ("rect", "Rect", DrawTool::Rect),
                ("ellipse", "Ellipse", DrawTool::Ellipse),
                ("line", "Line", DrawTool::Line),
                ("arrow", "Arrow", DrawTool::Arrow),
            ] {
                bar = bar.child(widgets::toggle_button(id, label, tool == choice).on_click(
                    cx.listener(move |this, _, _, cx| {
                        this.doc.tool = choice;
                        cx.notify();
                    }),
                ));
            }
            for (id, col) in [
                ("cyan", Rgba::from_u8(136, 192, 208, 255)),
                ("green", Rgba::from_u8(163, 190, 140, 255)),
                ("red", Rgba::from_u8(191, 97, 106, 255)),
            ] {
                bar = bar.child(widgets::button(id, "●").text_color(to_hsla(col)).on_click(
                    cx.listener(move |this, _, _, cx| {
                        this.doc.active_color = col;
                        cx.notify();
                    }),
                ));
            }
            for (id, label, delta) in [("thin", "Width -", -1.0_f32), ("thick", "Width +", 1.0_f32)]
            {
                bar = bar.child(widgets::button(id, label).on_click(cx.listener(
                    move |this, _, _, cx| {
                        this.doc.stroke_width = (this.doc.stroke_width + delta).clamp(1.0, 20.0);
                        cx.notify();
                    },
                )));
            }
            bar = bar
                .child(
                    widgets::button("undo", "Undo").on_click(cx.listener(|this, _, _, cx| {
                        if this.doc.undo() {
                            cx.emit(DrawCanvasEvent::Changed);
                        }
                        cx.notify();
                    })),
                )
                .child(
                    widgets::button("redo", "Redo").on_click(cx.listener(|this, _, _, cx| {
                        if this.doc.redo() {
                            cx.emit(DrawCanvasEvent::Changed);
                        }
                        cx.notify();
                    })),
                );
        }
        for (id, label, delta) in [("zoom-out", "−", -0.2_f32), ("zoom-in", "+", 0.2_f32)] {
            bar = bar.child(widgets::button(id, label).on_click(cx.listener(
                move |this, _, _, cx| {
                    if accepts_action(this.editable, CanvasAction::Zoom) {
                        this.doc.camera.set_zoom(this.doc.camera.zoom + delta);
                        cx.notify();
                    }
                },
            )));
        }
        div()
            .w_full()
            .flex()
            .flex_col()
            .track_focus(&self.focus)
            .child(bar)
            .child(
                div()
                    .w_full()
                    .h(px(240.0))
                    .on_mouse_down(MouseButton::Left, cx.listener(Self::down))
                    .on_mouse_down(
                        MouseButton::Middle,
                        cx.listener(|this, e: &MouseDownEvent, _, _| {
                            if accepts_action(this.editable, CanvasAction::Pan) {
                                this.pan = Some(e.position);
                            }
                        }),
                    )
                    .on_mouse_move(cx.listener(Self::moved))
                    .on_mouse_up(MouseButton::Left, cx.listener(Self::up))
                    .on_mouse_up(
                        MouseButton::Middle,
                        cx.listener(|this, _: &MouseUpEvent, _, _| {
                            this.pan = None;
                        }),
                    )
                    .child(
                        canvas(
                            move |bounds, _, cx| {
                                entity.update(cx, |this, _| this.bounds = Some(bounds));
                            },
                            move |bounds, _, window, _| {
                                let step = (24.0 * camera.zoom).max(8.0);
                                let w: f32 = bounds.size.width.into();
                                let h: f32 = bounds.size.height.into();
                                let mut x = (-camera.pan_x * camera.zoom).rem_euclid(step);
                                while x < w {
                                    let mut y = (-camera.pan_y * camera.zoom).rem_euclid(step);
                                    while y < h {
                                        window.paint_quad(fill(
                                            Bounds::new(
                                                point(bounds.left() + px(x), bounds.top() + px(y)),
                                                size(px(1.5), px(1.5)),
                                            ),
                                            to_hsla(Rgba::new(0.22, 0.27, 0.36, 0.45)),
                                        ));
                                        y += step;
                                    }
                                    x += step;
                                }
                                let to_px = |p: Pt| {
                                    let p = camera.world_to_screen(p);
                                    point(bounds.left() + px(p.x), bounds.top() + px(p.y))
                                };
                                for shape in &shapes {
                                    paint_shape(
                                        &shape.kind,
                                        shape.stroke,
                                        shape.fill,
                                        shape.stroke_width * camera.zoom,
                                        &to_px,
                                        window,
                                    );
                                    if selected == Some(shape.id)
                                        && let Some(b) = shape.kind.bbox()
                                    {
                                        paint_rect_outline(
                                            to_px(Pt::new(b.min_x - 4.0, b.min_y - 4.0)),
                                            to_px(Pt::new(b.max_x + 4.0, b.max_y + 4.0)),
                                            Rgba::from_u8(235, 203, 139, 255),
                                            1.5,
                                            window,
                                        );
                                    }
                                }
                                if let Some(shape) = &preview {
                                    paint_shape(
                                        shape,
                                        color.with_alpha(0.85),
                                        None,
                                        width * camera.zoom,
                                        &to_px,
                                        window,
                                    );
                                }
                            },
                        )
                        .size_full(),
                    ),
            )
    }
}
fn paint_shape(
    kind: &ShapeKind,
    stroke: Rgba,
    fill_col: Option<Rgba>,
    stroke_width: f32,
    to_px: &impl Fn(Pt) -> Point<Pixels>,
    window: &mut Window,
) {
    match kind {
        ShapeKind::Freehand(pts) => {
            if pts.len() < 2 {
                return;
            }
            let mut pb = PathBuilder::stroke(px(stroke_width.max(1.0)));
            pb.move_to(to_px(pts[0]));
            for &pt in &pts[1..] {
                pb.line_to(to_px(pt));
            }
            if let Ok(path) = pb.build() {
                window.paint_path(path, to_hsla(stroke));
            }
        }
        ShapeKind::Rect { a, b } => {
            let p0 = to_px(Pt::new(a.x.min(b.x), a.y.min(b.y)));
            let p1 = to_px(Pt::new(a.x.max(b.x), a.y.max(b.y)));
            if let Some(fc) = fill_col {
                window.paint_quad(fill(Bounds::from_corners(p0, p1), to_hsla(fc)));
            }
            paint_rect_outline(p0, p1, stroke, stroke_width, window);
        }
        ShapeKind::Ellipse { a, b } => {
            let cx = (a.x + b.x) * 0.5;
            let cy = (a.y + b.y) * 0.5;
            let rx = ((b.x - a.x).abs() * 0.5).max(1.0);
            let ry = ((b.y - a.y).abs() * 0.5).max(1.0);
            let steps = 28;
            let mut pb = PathBuilder::stroke(px(stroke_width.max(1.0)));
            for i in 0..=steps {
                let theta = (i as f32 / steps as f32) * std::f32::consts::TAU;
                let p = to_px(Pt::new(cx + rx * theta.cos(), cy + ry * theta.sin()));
                if i == 0 {
                    pb.move_to(p);
                } else {
                    pb.line_to(p);
                }
            }
            if let Ok(path) = pb.build() {
                window.paint_path(path, to_hsla(stroke));
            }
        }
        ShapeKind::Line { a, b } => {
            let mut pb = PathBuilder::stroke(px(stroke_width.max(1.0)));
            pb.move_to(to_px(*a));
            pb.line_to(to_px(*b));
            if let Ok(path) = pb.build() {
                window.paint_path(path, to_hsla(stroke));
            }
        }
        ShapeKind::Arrow { a, b } => {
            let pa = to_px(*a);
            let pb_pt = to_px(*b);
            let mut path_b = PathBuilder::stroke(px(stroke_width.max(1.0)));
            path_b.move_to(pa);
            path_b.line_to(pb_pt);
            let dx = b.x - a.x;
            let dy = b.y - a.y;
            let angle = dy.atan2(dx);
            let head_len = 10.0;
            let left = Pt::new(
                b.x - head_len * (angle - 0.45).cos(),
                b.y - head_len * (angle - 0.45).sin(),
            );
            let right = Pt::new(
                b.x - head_len * (angle + 0.45).cos(),
                b.y - head_len * (angle + 0.45).sin(),
            );
            path_b.move_to(pb_pt);
            path_b.line_to(to_px(left));
            path_b.move_to(pb_pt);
            path_b.line_to(to_px(right));
            if let Ok(path) = path_b.build() {
                window.paint_path(path, to_hsla(stroke));
            }
        }
        ShapeKind::Text { .. } => {}
    }
}

fn paint_rect_outline(
    p0: Point<Pixels>,
    p1: Point<Pixels>,
    color: Rgba,
    stroke_width: f32,
    window: &mut Window,
) {
    let mut pb = PathBuilder::stroke(px(stroke_width.max(1.0)));
    pb.move_to(p0);
    pb.line_to(point(p1.x, p0.y));
    pb.line_to(p1);
    pb.line_to(point(p0.x, p1.y));
    pb.close();
    if let Ok(path) = pb.build() {
        window.paint_path(path, to_hsla(color));
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rectangle_bounds_normalize_both_drag_directions() {
        let a = Pt::new(0.0, 0.0);
        let b = Pt::new(10.0, 5.0);
        for (start, end) in [(a, b), (b, a)] {
            let shape = gesture_to_shape(DrawTool::Rect, start, end, &[]).unwrap();
            assert_eq!(shape, ShapeKind::Rect { a: start, b: end });
            assert_eq!(
                shape.bbox(),
                Some(emaki_core::canvas::BBox::from_corners(a, b))
            );
        }
    }

    #[test]
    fn zero_size_rect_and_ellipse_are_rejected() {
        let a = Pt::new(0.0, 0.0);
        assert!(gesture_to_shape(DrawTool::Rect, a, a, &[]).is_none());
        assert!(gesture_to_shape(DrawTool::Ellipse, a, a, &[]).is_none());
    }

    #[test]
    fn pen_requires_two_points() {
        let a = Pt::new(0.0, 0.0);
        let b = Pt::new(10.0, 5.0);
        assert!(gesture_to_shape(DrawTool::Pen, a, b, &[]).is_none());
        assert!(gesture_to_shape(DrawTool::Pen, a, b, &[a]).is_none());
    }

    #[test]
    fn pen_preserves_points_in_order() {
        let points = [Pt::new(0.0, 0.0), Pt::new(4.0, 3.0), Pt::new(10.0, 5.0)];
        assert_eq!(
            gesture_to_shape(DrawTool::Pen, points[0], points[2], &points),
            Some(ShapeKind::Freehand(points.to_vec()))
        );
    }

    #[test]
    fn line_and_arrow_preserve_endpoints() {
        let a = Pt::new(0.0, 0.0);
        let b = Pt::new(10.0, 5.0);
        assert_eq!(
            gesture_to_shape(DrawTool::Line, a, b, &[]),
            Some(ShapeKind::Line { a, b })
        );
        assert_eq!(
            gesture_to_shape(DrawTool::Arrow, a, b, &[]),
            Some(ShapeKind::Arrow { a, b })
        );
    }

    #[test]
    fn select_creates_no_shape() {
        assert_eq!(
            gesture_to_shape(DrawTool::Select, Pt::new(0.0, 0.0), Pt::new(10.0, 5.0), &[]),
            None
        );
    }

    #[test]
    fn one_gesture_is_one_undo_and_redo() {
        let a = Pt::new(0.0, 0.0);
        let b = Pt::new(10.0, 5.0);
        let shape = gesture_to_shape(DrawTool::Rect, a, b, &[]).unwrap();
        let mut doc = CanvasDoc::new(1, "test");
        let before = doc.shapes().len();
        doc.add_shape(shape, None);
        assert_eq!(doc.shapes().len(), before + 1);
        assert!(doc.undo());
        assert_eq!(doc.shapes().len(), before);
        assert!(!doc.undo());
        assert!(doc.redo());
        assert_eq!(doc.shapes().len(), before + 1);
    }

    #[test]
    fn read_only_rejects_edits_but_accepts_pan_and_zoom() {
        assert!(!accepts_action(false, CanvasAction::Edit));
        assert!(accepts_action(true, CanvasAction::Edit));
        assert!(accepts_action(false, CanvasAction::Pan));
        assert!(accepts_action(false, CanvasAction::Zoom));
    }

    #[test]
    fn camera_round_trip_with_pan_and_zoom() {
        let camera = emaki_core::canvas::CanvasCamera {
            pan_x: 3.0,
            pan_y: -5.0,
            zoom: 2.0,
        };
        let screen = Pt::new(12.5, -8.0);
        let round_trip = camera.world_to_screen(camera.screen_to_world(screen));
        assert!((round_trip.x - screen.x).abs() < 1e-6);
        assert!((round_trip.y - screen.y).abs() < 1e-6);
    }
}
