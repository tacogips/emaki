//! GPUI diagram canvas.

pub mod input;
pub mod render;
pub mod watcher;

use crate::kit::widgets;
use emaki_diagram_core::{
    command::{CommandError, CommandResponse, DiagramCommand, DiagramSession},
    model::DiagramDoc,
};
use gpui::{
    App, Bounds, Context, EventEmitter, FocusHandle, Focusable, MouseButton, Pixels, Point, Render,
    Window, canvas, div, prelude::*, px,
};
use input::{DiagramTool, GestureController};
use std::{path::PathBuf, time::Duration};
use watcher::LibraryWatcher;

#[derive(Debug, Clone)]
pub enum DiagramCanvasEvent {
    Changed,
    LibrariesReloaded { count: usize },
    LibraryError(String),
}

pub struct DiagramCanvasPart {
    session: DiagramSession,
    controller: GestureController,
    watcher: LibraryWatcher,
    editable: bool,
    focus: FocusHandle,
    bounds: Option<Bounds<Pixels>>,
    status_warning: Option<String>,
    _watch_task: Option<gpui::Task<()>>,
}
impl EventEmitter<DiagramCanvasEvent> for DiagramCanvasPart {}
impl Focusable for DiagramCanvasPart {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}
impl DiagramCanvasPart {
    pub fn new(doc: DiagramDoc, editable: bool, cx: &mut Context<Self>) -> Self {
        Self::with_library_paths(doc, Vec::new(), editable, cx)
    }
    pub fn with_library_paths(
        doc: DiagramDoc,
        paths: Vec<PathBuf>,
        editable: bool,
        cx: &mut Context<Self>,
    ) -> Self {
        let mut watcher = LibraryWatcher::new(true, paths);
        let (catalog, errors) = watcher.load_initial();
        let task = cx.spawn(async move |this, cx| {
            loop {
                cx.background_executor()
                    .timer(Duration::from_millis(watcher::DEFAULT_POLL_INTERVAL_MS))
                    .await;
                if this
                    .update(cx, |view, cx| {
                        let result = view.watcher.poll_changes();
                        if result.changed {
                            let _ = view.apply_reload(result, cx);
                        }
                    })
                    .is_err()
                {
                    break;
                }
            }
        });
        Self {
            session: DiagramSession::new(doc, catalog),
            controller: GestureController::default(),
            watcher,
            editable,
            focus: cx.focus_handle(),
            bounds: None,
            status_warning: (!errors.is_empty()).then(|| errors.join("; ")),
            _watch_task: Some(task),
        }
    }
    pub fn session(&self) -> &DiagramSession {
        &self.session
    }
    pub fn execute_command(
        &mut self,
        cmd: DiagramCommand,
        cx: &mut Context<Self>,
    ) -> Result<CommandResponse, CommandError> {
        let changed = matches!(
            &cmd,
            DiagramCommand::ApplyOps { .. } | DiagramCommand::Undo | DiagramCommand::Redo
        );
        let response = self.session.execute(cmd)?;
        if changed {
            cx.emit(DiagramCanvasEvent::Changed);
        }
        cx.notify();
        Ok(response)
    }
    pub fn execute_json(
        &mut self,
        json: &str,
        cx: &mut Context<Self>,
    ) -> Result<String, CommandError> {
        let out = self.session.execute_json(json)?;
        cx.emit(DiagramCanvasEvent::Changed);
        cx.notify();
        Ok(out)
    }
    fn apply_reload(
        &mut self,
        result: watcher::ReloadOutcome,
        cx: &mut Context<Self>,
    ) -> Result<usize, Vec<String>> {
        if let Some(catalog) = result.catalog {
            let count = catalog.len();
            let warnings = self.session.replace_catalog(catalog);
            self.status_warning = (!warnings.is_empty()).then(|| warnings.join("; "));
            cx.emit(DiagramCanvasEvent::LibrariesReloaded { count });
            cx.notify();
            Ok(count)
        } else {
            self.status_warning = Some(result.errors.join("; "));
            cx.emit(DiagramCanvasEvent::LibraryError(result.errors.join("; ")));
            cx.notify();
            Err(result.errors)
        }
    }
    pub fn reload_libraries(&mut self, cx: &mut Context<Self>) -> Result<usize, Vec<String>> {
        let result = self.watcher.force_reload();
        self.apply_reload(result, cx)
    }
    pub fn set_editable(&mut self, editable: bool) {
        self.editable = editable;
        if !editable {
            self.controller.drag = None;
            self.controller.editing_label = None;
        }
    }
    pub fn set_tool(&mut self, tool: DiagramTool, cx: &mut Context<Self>) {
        self.controller.tool = tool;
        self.controller.drag = None;
        cx.notify();
    }
    fn local(&self, p: Point<Pixels>) -> Option<(f64, f64)> {
        let b = self.bounds?;
        Some((
            f64::from(f32::from(p.x - b.left())),
            f64::from(f32::from(p.y - b.top())),
        ))
    }
    fn dispatch(&mut self, cmd: Option<DiagramCommand>, cx: &mut Context<Self>) {
        if let Some(cmd) = cmd
            && let Err(e) = self.execute_command(cmd, cx)
        {
            self.status_warning = Some(e.message);
            cx.notify();
        }
    }
}
impl Render for DiagramCanvasPart {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let mut bar =
            widgets::toolbar()
                .child(widgets::button("select", "Select").on_click(
                    cx.listener(|this, _, _, cx| this.set_tool(DiagramTool::Select, cx)),
                ));
        if self.editable {
            for shape in self.session.catalog().list(None, None) {
                let id = shape.id.clone();
                let name = shape.name.clone();
                let button_id = format!("shape-{id}");
                bar = bar.child(widgets::button(button_id, name).on_click(cx.listener(
                    move |this, _, _, cx| this.set_tool(DiagramTool::Insert(id.clone()), cx),
                )));
            }
            for (id, label, tool) in [
                ("straight", "Straight", DiagramTool::ConnectStraight),
                ("orthogonal", "Orthogonal", DiagramTool::ConnectOrthogonal),
            ] {
                bar =
                    bar.child(widgets::button(id, label).on_click(
                        cx.listener(move |this, _, _, cx| this.set_tool(tool.clone(), cx)),
                    ));
            }
            for (id, label, horizontal) in [("flip-h", "Flip H", true), ("flip-v", "Flip V", false)]
            {
                bar = bar.child(widgets::button(id, label).on_click(cx.listener(
                    move |this, _, _, cx| {
                        let cmd = this.controller.flip_selected(&this.session, horizontal);
                        this.dispatch(cmd, cx);
                    },
                )));
            }
            bar = bar
                .child(widgets::button("undo", "Undo").on_click(
                    cx.listener(|this, _, _, cx| this.dispatch(Some(DiagramCommand::Undo), cx)),
                ))
                .child(widgets::button("redo", "Redo").on_click(
                    cx.listener(|this, _, _, cx| this.dispatch(Some(DiagramCommand::Redo), cx)),
                ));
        }
        for (id, label, factor) in [("zoom-out", "−", 0.8), ("zoom-in", "+", 1.25)] {
            bar = bar.child(widgets::button(id, label).on_click(cx.listener(
                move |this, _, _, cx| {
                    let (w, h) = this.bounds.map_or((0.0, 0.0), |b| {
                        (
                            f64::from(f32::from(b.size.width)),
                            f64::from(f32::from(b.size.height)),
                        )
                    });
                    this.dispatch(
                        Some(DiagramCommand::ZoomAt {
                            screen_x: w / 2.0,
                            screen_y: h / 2.0,
                            zoom: this.session.camera().zoom_f64() * factor,
                        }),
                        cx,
                    );
                },
            )));
        }
        bar = bar.child(
            widgets::button("fit", "Fit").on_click(cx.listener(|this, _, _, cx| {
                if let Some(b) = this.bounds {
                    this.dispatch(
                        Some(DiagramCommand::FitToContent {
                            viewport_w: f64::from(f32::from(b.size.width)),
                            viewport_h: f64::from(f32::from(b.size.height)),
                            margin: Some(24.0),
                        }),
                        cx,
                    );
                }
            })),
        );
        if let Some(warning) = &self.status_warning {
            bar = bar.child(div().child(warning.clone()));
        }
        let entity = cx.entity();
        let paint_entity = entity.clone();
        div()
            .size_full()
            .flex()
            .flex_col()
            .track_focus(&self.focus)
            .child(bar)
            .child(
                div()
                    .w_full()
                    .flex_1()
                    .on_mouse_down(
                        MouseButton::Left,
                        cx.listener(|this, e: &gpui::MouseDownEvent, w, cx| {
                            w.focus(&this.focus, cx);
                            if let Some(p) = this.local(e.position) {
                                if this.editable && e.click_count >= 2 {
                                    this.controller.begin_label_edit(&this.session, p);
                                } else {
                                    this.controller.pointer_down(
                                        &this.session,
                                        p,
                                        e.modifiers.shift,
                                        false,
                                    );
                                }
                                cx.stop_propagation();
                                cx.notify();
                            }
                        }),
                    )
                    .on_mouse_down(
                        MouseButton::Middle,
                        cx.listener(|this, e: &gpui::MouseDownEvent, _, cx| {
                            if let Some(p) = this.local(e.position) {
                                this.controller.pointer_down(&this.session, p, false, true);
                                cx.stop_propagation();
                                cx.notify();
                            }
                        }),
                    )
                    .on_mouse_move(cx.listener(|this, e: &gpui::MouseMoveEvent, _, cx| {
                        if this.controller.drag.is_some()
                            && let Some(p) = this.local(e.position)
                        {
                            let cmd =
                                this.controller
                                    .pointer_move(&this.session, p, e.modifiers.shift);
                            this.dispatch(cmd, cx);
                            cx.stop_propagation();
                            cx.notify();
                        }
                    }))
                    .on_mouse_up(
                        MouseButton::Left,
                        cx.listener(|this, e: &gpui::MouseUpEvent, _, cx| {
                            if let Some(p) = this.local(e.position) {
                                let cmd = this.controller.pointer_move(
                                    &this.session,
                                    p,
                                    e.modifiers.shift,
                                );
                                this.dispatch(cmd, cx);
                            }
                            let cmd = this.controller.pointer_up(&this.session, this.editable);
                            this.dispatch(cmd, cx);
                            cx.stop_propagation();
                            cx.notify();
                        }),
                    )
                    .on_mouse_up(
                        MouseButton::Middle,
                        cx.listener(|this, _, _, cx| {
                            let cmd = this.controller.pointer_up(&this.session, this.editable);
                            this.dispatch(cmd, cx);
                            cx.stop_propagation();
                            cx.notify();
                        }),
                    )
                    .on_mouse_up_out(
                        MouseButton::Left,
                        cx.listener(|this, _, _, cx| {
                            this.controller.drag = None;
                            cx.stop_propagation();
                            cx.notify();
                        }),
                    )
                    .on_mouse_up_out(
                        MouseButton::Middle,
                        cx.listener(|this, _, _, cx| {
                            this.controller.drag = None;
                            cx.stop_propagation();
                            cx.notify();
                        }),
                    )
                    .on_scroll(cx.listener(|this, e: &gpui::ScrollEvent, _, cx| {
                        if let Some(p) = this.local(e.position) {
                            let d = e.delta.pixel_delta(px(40.0));
                            let cmd = this.controller.wheel(
                                &this.session,
                                p,
                                -f64::from(f32::from(d.x)),
                                -f64::from(f32::from(d.y)),
                                e.modifiers.platform || e.modifiers.control,
                            );
                            this.dispatch(Some(cmd), cx);
                            cx.stop_propagation();
                        }
                    }))
                    .on_pinch(cx.listener(|this, e: &gpui::PinchEvent, _, cx| {
                        if let Some(p) = this.local(e.position) {
                            let cmd =
                                this.controller
                                    .pinch(&this.session, p, f64::from(e.delta).ln_1p());
                            this.dispatch(Some(cmd), cx);
                            cx.stop_propagation();
                        }
                    }))
                    .on_key_down(cx.listener(|this, e: &gpui::KeyDownEvent, _, cx| {
                        let key = e.keystroke.key.as_str();
                        let command =
                            e.keystroke.modifiers.platform || e.keystroke.modifiers.control;
                        if this.controller.editing_label.is_some() {
                            match key {
                                "enter" => {
                                    let cmd = this.controller.commit_label_edit(&this.session);
                                    this.dispatch(cmd, cx);
                                }
                                "escape" => this.controller.editing_label = None,
                                "backspace" => {
                                    if let Some((_, text)) = &mut this.controller.editing_label {
                                        text.pop();
                                    }
                                }
                                _ if !command => {
                                    if let (Some((_, text)), Some(character)) =
                                        (&mut this.controller.editing_label, &e.keystroke.key_char)
                                    {
                                        text.push_str(character);
                                    }
                                }
                                _ => return,
                            }
                            cx.stop_propagation();
                            cx.notify();
                            return;
                        }
                        match key {
                            "space" => this.controller.space_held = true,
                            "escape" => {
                                this.controller.drag = None;
                                this.controller.editing_label = None;
                            }
                            "backspace" | "delete" if this.editable => {
                                let cmd = this.controller.delete_selected(&this.session);
                                this.dispatch(cmd, cx);
                            }
                            "z" if command && this.editable => {
                                this.dispatch(
                                    Some(if e.keystroke.modifiers.shift {
                                        DiagramCommand::Redo
                                    } else {
                                        DiagramCommand::Undo
                                    }),
                                    cx,
                                );
                            }
                            "a" if command => {
                                this.controller.selected = this
                                    .session
                                    .doc()
                                    .elements
                                    .iter()
                                    .filter(|e| !e.hidden)
                                    .map(|e| e.id.clone())
                                    .collect();
                            }
                            _ => return,
                        };
                        cx.stop_propagation();
                        cx.notify();
                    }))
                    .on_key_up(cx.listener(|this, e: &gpui::KeyUpEvent, _, cx| {
                        if e.keystroke.key == "space" {
                            this.controller.space_held = false;
                            cx.stop_propagation();
                        }
                    }))
                    .child(
                        canvas(
                            move |bounds, _, cx| {
                                entity.update(cx, |this, _| this.bounds = Some(bounds));
                            },
                            move |bounds, _, window, cx| {
                                paint_entity.update(cx, |this, cx| {
                                    let overlay = this.controller.to_overlay_state(&this.session);
                                    render::paint_diagram(
                                        bounds,
                                        this.session.doc(),
                                        this.session.doc().default_scene_id(),
                                        this.session.catalog(),
                                        this.session.spatial(),
                                        this.session.camera(),
                                        &overlay,
                                        window,
                                        cx,
                                    );
                                });
                            },
                        )
                        .size_full(),
                    ),
            )
    }
}
