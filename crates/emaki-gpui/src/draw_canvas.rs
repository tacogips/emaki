//! Nodetto-style interactive vector drawing canvas widget for GPUI (`emaki_core::CanvasDoc`).

use emaki_core::{CanvasDoc, DrawTool, Pt, Rgba, ShapeKind};
use gpui::{
    canvas, div, fill, point, prelude::*, px, size, Bounds, Context, MouseButton, MouseDownEvent,
    MouseMoveEvent, MouseUpEvent, PathBuilder, Pixels, Point, Window,
};
use gpui_component::button::{Button, ButtonVariants as _};
use gpui_component::Sizable as _;

use crate::color::to_hsla;

/// Interactive Nodetto-style drawing canvas embedded inside Emaki.
pub struct DrawCanvasView {
    doc: CanvasDoc,
    last_bounds: Option<Bounds<Pixels>>,
    dragging_start: Option<Pt>,
    dragging_current: Option<Pt>,
    active_freehand: Vec<Pt>,
}

impl DrawCanvasView {
    pub fn new(id: u64, title: impl Into<String>) -> Self {
        let mut doc = CanvasDoc::new(id, title);
        // Seed with a clean sample diagram so the canvas is immediately illustrative
        doc.add_shape(
            ShapeKind::Rect {
                a: Pt::new(28.0, 28.0),
                b: Pt::new(168.0, 96.0),
            },
            Some(Rgba::new(0.21, 0.34, 0.48, 0.25)),
        );
        doc.add_shape(
            ShapeKind::Arrow {
                a: Pt::new(168.0, 62.0),
                b: Pt::new(250.0, 62.0),
            },
            None,
        );
        doc.add_shape(
            ShapeKind::Ellipse {
                a: Pt::new(254.0, 24.0),
                b: Pt::new(374.0, 100.0),
            },
            Some(Rgba::new(0.64, 0.74, 0.55, 0.22)),
        );
        Self {
            doc,
            last_bounds: None,
            dragging_start: None,
            dragging_current: None,
            active_freehand: Vec::new(),
        }
    }

    pub fn doc(&self) -> &CanvasDoc {
        &self.doc
    }

    fn to_world(&self, pos: Point<Pixels>) -> Pt {
        let Some(bounds) = self.last_bounds else {
            return Pt::default();
        };
        let sx: f32 = (pos.x - bounds.left()).into();
        let sy: f32 = (pos.y - bounds.top()).into();
        self.doc.camera.screen_to_world(Pt::new(sx, sy))
    }

    fn on_mouse_down(
        &mut self,
        event: &MouseDownEvent,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let world = self.to_world(event.position);
        match self.doc.tool {
            DrawTool::Select => {
                self.doc.selected_id = self.doc.hit_test(world);
            }
            DrawTool::Pen => {
                self.active_freehand.clear();
                self.active_freehand.push(world);
                self.dragging_start = Some(world);
                self.dragging_current = Some(world);
            }
            DrawTool::Rect | DrawTool::Ellipse | DrawTool::Line | DrawTool::Arrow => {
                self.dragging_start = Some(world);
                self.dragging_current = Some(world);
            }
        }
        cx.notify();
    }

    fn on_mouse_move(
        &mut self,
        event: &MouseMoveEvent,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if self.dragging_start.is_none() {
            return;
        }
        let world = self.to_world(event.position);
        if self.doc.tool == DrawTool::Pen {
            self.active_freehand.push(world);
        }
        self.dragging_current = Some(world);
        cx.notify();
    }

    fn on_mouse_up(&mut self, _: &MouseUpEvent, _window: &mut Window, cx: &mut Context<Self>) {
        let Some(start) = self.dragging_start.take() else {
            return;
        };
        let end = self.dragging_current.take().unwrap_or(start);
        match self.doc.tool {
            DrawTool::Select => {}
            DrawTool::Pen => {
                let pts = std::mem::take(&mut self.active_freehand);
                if pts.len() >= 2 {
                    self.doc.add_shape(ShapeKind::Freehand(pts), None);
                }
            }
            DrawTool::Rect => {
                self.doc.add_shape(
                    ShapeKind::Rect { a: start, b: end },
                    Some(self.doc.active_color.with_alpha(0.18)),
                );
            }
            DrawTool::Ellipse => {
                self.doc.add_shape(
                    ShapeKind::Ellipse { a: start, b: end },
                    Some(self.doc.active_color.with_alpha(0.18)),
                );
            }
            DrawTool::Line => {
                self.doc
                    .add_shape(ShapeKind::Line { a: start, b: end }, None);
            }
            DrawTool::Arrow => {
                self.doc
                    .add_shape(ShapeKind::Arrow { a: start, b: end }, None);
            }
        }
        cx.notify();
    }
}

impl Render for DrawCanvasView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let entity = cx.entity().clone();
        let active_tool = self.doc.tool;
        let shapes = self.doc.shapes().to_vec();
        let camera = self.doc.camera;
        let selected_id = self.doc.selected_id;
        let preview_start = self.dragging_start;
        let preview_cur = self.dragging_current;
        let preview_pts = self.active_freehand.clone();
        let active_color = self.doc.active_color;
        let stroke_w = self.doc.stroke_width;
        let zoom_pct = (camera.zoom * 100.0).round() as u32;

        let tool_btn = |id: &'static str, label: &'static str, tool: DrawTool| {
            let btn = Button::new(id).label(label).xsmall();
            let btn = if active_tool == tool {
                btn.primary()
            } else {
                btn.ghost()
            };
            btn.on_click(cx.listener(move |this, _, _, cx| {
                this.doc.tool = tool;
                cx.notify();
            }))
        };

        let swatches: &[(&str, Rgba)] = &[
            ("c-cyan", Rgba::from_u8(136, 192, 208, 255)),
            ("c-green", Rgba::from_u8(163, 190, 140, 255)),
            ("c-amber", Rgba::from_u8(235, 203, 139, 255)),
            ("c-red", Rgba::from_u8(191, 97, 106, 255)),
            ("c-violet", Rgba::from_u8(180, 142, 173, 255)),
        ];

        div()
            .w_full()
            .rounded(px(8.0))
            .border_1()
            .border_color(to_hsla(Rgba::new(0.24, 0.30, 0.40, 1.0)))
            .bg(to_hsla(Rgba::new(0.06, 0.08, 0.11, 1.0)))
            .overflow_hidden()
            .flex()
            .flex_col()
            .child(
                // Nodetto-style drawing toolbar
                div()
                    .w_full()
                    .px(px(8.0))
                    .py(px(6.0))
                    .bg(to_hsla(Rgba::new(0.09, 0.11, 0.16, 1.0)))
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(4.0))
                            .child(tool_btn("t-select", "Select", DrawTool::Select))
                            .child(tool_btn("t-pen", "Pen", DrawTool::Pen))
                            .child(tool_btn("t-rect", "Rect", DrawTool::Rect))
                            .child(tool_btn("t-ellipse", "Ellipse", DrawTool::Ellipse))
                            .child(tool_btn("t-line", "Line", DrawTool::Line))
                            .child(tool_btn("t-arrow", "Arrow", DrawTool::Arrow)),
                    )
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(6.0))
                            .children(swatches.iter().map(|&(id, col)| {
                                div()
                                    .id(id)
                                    .size(px(16.0))
                                    .rounded_full()
                                    .bg(to_hsla(col))
                                    .cursor_pointer()
                                    .on_mouse_down(
                                        MouseButton::Left,
                                        cx.listener(move |this, _, _, cx| {
                                            this.doc.active_color = col;
                                            cx.notify();
                                        }),
                                    )
                            }))
                            .child(
                                Button::new("canvas-undo")
                                    .label("Undo")
                                    .xsmall()
                                    .ghost()
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.doc.undo();
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Button::new("canvas-redo")
                                    .label("Redo")
                                    .xsmall()
                                    .ghost()
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.doc.redo();
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Button::new("canvas-zoom-out")
                                    .label("-")
                                    .xsmall()
                                    .ghost()
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        let z = this.doc.camera.zoom - 0.2;
                                        this.doc.camera.set_zoom(z);
                                        cx.notify();
                                    })),
                            )
                            .child(
                                div()
                                    .text_size(px(11.0))
                                    .text_color(to_hsla(Rgba::from_u8(170, 180, 195, 255)))
                                    .child(format!("{zoom_pct}%")),
                            )
                            .child(
                                Button::new("canvas-zoom-in")
                                    .label("+")
                                    .xsmall()
                                    .ghost()
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        let z = this.doc.camera.zoom + 0.2;
                                        this.doc.camera.set_zoom(z);
                                        cx.notify();
                                    })),
                            )
                            .child(
                                Button::new("canvas-clear")
                                    .label("Clear")
                                    .xsmall()
                                    .ghost()
                                    .on_click(cx.listener(|this, _, _, cx| {
                                        this.doc.clear();
                                        cx.notify();
                                    })),
                            ),
                    ),
            )
            .child(
                div()
                    .w_full()
                    .h(px(240.0))
                    .on_mouse_down(MouseButton::Left, cx.listener(Self::on_mouse_down))
                    .on_mouse_move(cx.listener(Self::on_mouse_move))
                    .on_mouse_up(MouseButton::Left, cx.listener(Self::on_mouse_up))
                    .child(
                        canvas(
                            move |bounds, _, cx| {
                                entity.update(cx, |this, _| {
                                    this.last_bounds = Some(bounds);
                                });
                                bounds
                            },
                            move |bounds, _, window, _cx| {
                                // Subtle dot grid
                                let grid_col = to_hsla(Rgba::new(0.22, 0.27, 0.36, 0.45));
                                let step = (24.0 * camera.zoom).max(8.0);
                                let w: f32 = bounds.size.width.into();
                                let h: f32 = bounds.size.height.into();
                                let mut gx = step;
                                while gx < w {
                                    let mut gy = step;
                                    while gy < h {
                                        window.paint_quad(fill(
                                            Bounds::new(
                                                point(
                                                    bounds.left() + px(gx),
                                                    bounds.top() + px(gy),
                                                ),
                                                size(px(1.5), px(1.5)),
                                            ),
                                            grid_col,
                                        ));
                                        gy += step;
                                    }
                                    gx += step;
                                }

                                let to_px = |p: Pt| {
                                    let s = camera.world_to_screen(p);
                                    point(bounds.left() + px(s.x), bounds.top() + px(s.y))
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
                                    if selected_id == Some(shape.id) {
                                        if let Some(b) = shape.kind.bbox() {
                                            let p0 = to_px(Pt::new(b.min_x - 4.0, b.min_y - 4.0));
                                            let p1 = to_px(Pt::new(b.max_x + 4.0, b.max_y + 4.0));
                                            paint_rect_outline(
                                                p0,
                                                p1,
                                                Rgba::from_u8(235, 203, 139, 255),
                                                1.5,
                                                window,
                                            );
                                        }
                                    }
                                }

                                // Live drag preview
                                if let (Some(a), Some(b)) = (preview_start, preview_cur) {
                                    let preview_kind = match active_tool {
                                        DrawTool::Pen if preview_pts.len() >= 2 => {
                                            Some(ShapeKind::Freehand(preview_pts.clone()))
                                        }
                                        DrawTool::Rect => Some(ShapeKind::Rect { a, b }),
                                        DrawTool::Ellipse => Some(ShapeKind::Ellipse { a, b }),
                                        DrawTool::Line => Some(ShapeKind::Line { a, b }),
                                        DrawTool::Arrow => Some(ShapeKind::Arrow { a, b }),
                                        _ => None,
                                    };
                                    if let Some(kind) = preview_kind {
                                        paint_shape(
                                            &kind,
                                            active_color.with_alpha(0.85),
                                            None,
                                            stroke_w * camera.zoom,
                                            &to_px,
                                            window,
                                        );
                                    }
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
