//! Headless diagram canvas gesture state.

use std::collections::{BTreeMap, BTreeSet};

use emaki_diagram_core::{
    command::{DiagramCommand, DiagramSession},
    eval,
    hit_test::{self, HitTarget},
    model::{ConnectorEndpoint, Element, RoutingKind},
    reducer::{DeleteMode, ReducerOp},
    spatial::WorldRect,
};

use super::render::{
    PreviewConnector, PreviewElement, RenderOverlayState, ResizeHandle, selection_handles_world,
};

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DiagramTool {
    Select,
    Insert(String),
    ConnectStraight,
    ConnectOrthogonal,
}

#[derive(Debug, Clone)]
pub enum DragKind {
    Resize {
        orig: Box<Element>,
        cur: Box<Element>,
        handle: ResizeHandle,
    },
    Rotate {
        orig: Box<Element>,
        cur_rot: f64,
        start_angle: f64,
    },
    Adjust {
        orig: Box<Element>,
        handle_idx: usize,
        cur_adj: BTreeMap<String, i64>,
    },
    InsertShape {
        shape_id: String,
        start: (f64, f64),
        cur: (f64, f64),
    },
    Connect {
        routing: RoutingKind,
        from: (f64, f64),
        source: Option<(String, String)>,
        cur: (f64, f64),
        target: Option<(String, String)>,
    },
    Pan {
        last_screen: (f64, f64),
    },
    Marquee {
        start_world: (f64, f64),
        cur_world: (f64, f64),
    },
    Move {
        start_world: (f64, f64),
        delta: (f64, f64),
        ids: Vec<String>,
    },
}

pub struct GestureController {
    pub tool: DiagramTool,
    pub selected: BTreeSet<String>,
    pub drag: Option<DragKind>,
    pub editing_label: Option<(String, String)>,
    pub space_held: bool,
}

impl Default for GestureController {
    fn default() -> Self {
        Self {
            tool: DiagramTool::Select,
            selected: BTreeSet::new(),
            drag: None,
            editing_label: None,
            space_held: false,
        }
    }
}

impl GestureController {
    pub fn pointer_down(
        &mut self,
        session: &DiagramSession,
        screen: (f64, f64),
        shift: bool,
        pan: bool,
    ) {
        self.drag = None;
        if pan || self.space_held {
            self.drag = Some(DragKind::Pan {
                last_screen: screen,
            });
            return;
        }
        let camera = session.camera();
        let world = camera.screen_to_world_f64(screen.0, screen.1);
        match &self.tool {
            DiagramTool::Insert(shape) => {
                self.drag = Some(DragKind::InsertShape {
                    shape_id: shape.clone(),
                    start: world,
                    cur: world,
                });
                return;
            }
            DiagramTool::ConnectStraight | DiagramTool::ConnectOrthogonal => {
                let source = nearest_port(session, world);
                let from = source.as_ref().map_or(world, |(_, _, p)| *p);
                self.drag = Some(DragKind::Connect {
                    routing: if self.tool == DiagramTool::ConnectStraight {
                        RoutingKind::Straight
                    } else {
                        RoutingKind::Orthogonal
                    },
                    from,
                    source: source.map(|(a, b, _)| (a, b)),
                    cur: world,
                    target: None,
                });
                return;
            }
            DiagramTool::Select => {}
        }
        if self.selected.len() == 1
            && let Some(el) = session
                .doc()
                .elements
                .iter()
                .find(|e| self.selected.contains(&e.id) && !e.locked)
        {
            let radius = 8.0 / camera.zoom_f64();
            if let Some(def) = session.catalog().get(&el.shape) {
                for handle in eval::evaluate_shape(def, el).handles {
                    if distance(world, (handle.world_x, handle.world_y)) <= radius {
                        self.drag = Some(DragKind::Adjust {
                            orig: Box::new(el.clone()),
                            handle_idx: handle.index,
                            cur_adj: el.adj.clone(),
                        });
                        return;
                    }
                }
            }
            let handles = selection_handles_world(el, camera.zoom_f64());
            if distance(world, handles.rotate) <= radius {
                let center = (el.x + el.w / 2.0, el.y + el.h / 2.0);
                self.drag = Some(DragKind::Rotate {
                    orig: Box::new(el.clone()),
                    cur_rot: el.rot,
                    start_angle: (world.1 - center.1).atan2(world.0 - center.0).to_degrees(),
                });
                return;
            }
            for (handle, point) in handles.resize {
                if distance(world, point) <= radius {
                    self.drag = Some(DragKind::Resize {
                        orig: Box::new(el.clone()),
                        cur: Box::new(el.clone()),
                        handle,
                    });
                    return;
                }
            }
        }
        let hit = hit_test::hit_test_point(
            session.doc(),
            session.catalog(),
            session.spatial(),
            session.doc().default_scene_id(),
            world.0,
            world.1,
            camera.zoom_f64(),
        );
        if let Some(target) = hit {
            let id = match target {
                HitTarget::Element(id) | HitTarget::Connector(id) => id,
            };
            if shift {
                if !self.selected.insert(id.clone()) {
                    self.selected.remove(&id);
                    return;
                }
            } else if !self.selected.contains(&id) {
                self.selected.clear();
                self.selected.insert(id);
            }
            let ids = session
                .doc()
                .elements
                .iter()
                .filter(|el| self.selected.contains(&el.id) && !el.locked)
                .map(|el| el.id.clone())
                .collect::<Vec<_>>();
            if !ids.is_empty() {
                self.drag = Some(DragKind::Move {
                    start_world: world,
                    delta: (0.0, 0.0),
                    ids,
                });
            }
        } else {
            if !shift {
                self.selected.clear();
            }
            self.drag = Some(DragKind::Marquee {
                start_world: world,
                cur_world: world,
            });
        }
    }

    pub fn pointer_move(
        &mut self,
        session: &DiagramSession,
        screen: (f64, f64),
        shift: bool,
    ) -> Option<DiagramCommand> {
        let camera = session.camera();
        let world = camera.screen_to_world_f64(screen.0, screen.1);
        match self.drag.as_mut()? {
            DragKind::InsertShape { cur, .. } => {
                *cur = world;
                None
            }
            DragKind::Connect { cur, target, .. } => {
                let port = nearest_port(session, world);
                *cur = port.as_ref().map_or(world, |(_, _, p)| *p);
                *target = port.map(|(a, b, _)| (a, b));
                None
            }
            DragKind::Adjust {
                orig,
                handle_idx,
                cur_adj,
            } => {
                if let Some(def) = session.catalog().get(&orig.shape) {
                    *cur_adj = eval::drag_adjust_handle(def, orig, *handle_idx, world.0, world.1);
                }
                None
            }
            DragKind::Rotate {
                orig,
                cur_rot,
                start_angle,
            } => {
                let c = (orig.x + orig.w / 2.0, orig.y + orig.h / 2.0);
                let angle = (world.1 - c.1).atan2(world.0 - c.0).to_degrees();
                *cur_rot = orig.rot + angle - *start_angle;
                if shift {
                    *cur_rot = (*cur_rot / 15.0).round() * 15.0;
                }
                None
            }
            DragKind::Resize { orig, cur, handle } => {
                resize_element(orig, cur, *handle, world, shift);
                None
            }
            DragKind::Pan { last_screen } => {
                let dx = screen.0 - last_screen.0;
                let dy = screen.1 - last_screen.1;
                *last_screen = screen;
                Some(DiagramCommand::SetCamera {
                    pan_x: camera.pan_x as f64 / 100.0 - dx / camera.zoom_f64(),
                    pan_y: camera.pan_y as f64 / 100.0 - dy / camera.zoom_f64(),
                    zoom: camera.zoom_f64(),
                })
            }
            DragKind::Marquee { cur_world, .. } => {
                *cur_world = world;
                None
            }
            DragKind::Move {
                start_world, delta, ..
            } => {
                *delta = (world.0 - start_world.0, world.1 - start_world.1);
                None
            }
        }
    }

    pub fn pointer_up(
        &mut self,
        session: &DiagramSession,
        editable: bool,
    ) -> Option<DiagramCommand> {
        match self.drag.take()? {
            DragKind::Resize { orig, cur, .. } if editable && orig != cur => {
                Some(apply(vec![update_element(&cur)]))
            }
            DragKind::Rotate {
                mut orig, cur_rot, ..
            } if editable && orig.rot != cur_rot => {
                orig.rot = cur_rot;
                Some(apply(vec![update_element(&orig)]))
            }
            DragKind::Adjust {
                mut orig, cur_adj, ..
            } if editable && orig.adj != cur_adj => {
                orig.adj = cur_adj;
                Some(apply(vec![update_element(&orig)]))
            }
            DragKind::InsertShape {
                shape_id,
                start,
                cur,
            } if editable => {
                let def = session.catalog().get(&shape_id)?;
                let w = (cur.0 - start.0).abs();
                let h = (cur.1 - start.1).abs();
                Some(apply(vec![ReducerOp::AddElement {
                    id: None,
                    ref_name: None,
                    scene: None,
                    shape: shape_id,
                    x: start.0.min(cur.0),
                    y: start.1.min(cur.1),
                    w: Some(if w < 1.0 { def.default_size[0] } else { w }),
                    h: Some(if h < 1.0 { def.default_size[1] } else { h }),
                    rot: None,
                    flip_x: None,
                    flip_y: None,
                    adj: None,
                    class: None,
                    style: None,
                    labels: None,
                    z: None,
                }]))
            }
            DragKind::Connect {
                routing,
                from,
                source,
                cur,
                target,
            } if editable => Some(apply(vec![ReducerOp::AddConnector {
                id: None,
                ref_name: None,
                scene: None,
                from: endpoint(source, from),
                to: endpoint(target, cur),
                routing: Some(routing),
                axis: None,
                bend: None,
                lane: None,
                avoid: None,
                waypoints: None,
                heads: None,
                label: None,
                label_pos: None,
                label_offset: None,
                class: None,
                style: None,
                z: None,
            }])),
            DragKind::Move { ids, delta, .. } if editable && delta != (0.0, 0.0) => {
                Some(DiagramCommand::ApplyOps {
                    ops: vec![ReducerOp::MoveElements {
                        ids,
                        dx: delta.0,
                        dy: delta.1,
                    }],
                })
            }
            DragKind::Marquee {
                start_world,
                cur_world,
            } => {
                let rect = WorldRect::from_xywh(
                    start_world.0.min(cur_world.0),
                    start_world.1.min(cur_world.1),
                    (cur_world.0 - start_world.0).abs(),
                    (cur_world.1 - start_world.1).abs(),
                );
                self.selected.extend(hit_test::marquee_select(
                    session.doc(),
                    session.spatial(),
                    session.doc().default_scene_id(),
                    rect,
                ));
                None
            }
            _ => None,
        }
    }

    pub fn wheel(
        &self,
        session: &DiagramSession,
        screen: (f64, f64),
        dx: f64,
        dy: f64,
        zoom: bool,
    ) -> DiagramCommand {
        let camera = session.camera();
        if zoom {
            DiagramCommand::ZoomAt {
                screen_x: screen.0,
                screen_y: screen.1,
                zoom: camera.zoom_f64() * (-dy * 0.01).exp(),
            }
        } else {
            DiagramCommand::SetCamera {
                pan_x: camera.pan_x as f64 / 100.0 + dx / camera.zoom_f64(),
                pan_y: camera.pan_y as f64 / 100.0 + dy / camera.zoom_f64(),
                zoom: camera.zoom_f64(),
            }
        }
    }

    pub fn pinch(
        &self,
        session: &DiagramSession,
        screen: (f64, f64),
        delta: f64,
    ) -> DiagramCommand {
        DiagramCommand::ZoomAt {
            screen_x: screen.0,
            screen_y: screen.1,
            zoom: session.camera().zoom_f64() * delta.exp(),
        }
    }

    pub fn flip_selected(
        &self,
        session: &DiagramSession,
        horizontal: bool,
    ) -> Option<DiagramCommand> {
        let ops = session
            .doc()
            .elements
            .iter()
            .filter(|e| self.selected.contains(&e.id) && !e.locked)
            .map(|e| {
                let mut e = e.clone();
                if horizontal {
                    e.flip_x = !e.flip_x;
                } else {
                    e.flip_y = !e.flip_y;
                }
                update_element(&e)
            })
            .collect::<Vec<_>>();
        (!ops.is_empty()).then(|| apply(ops))
    }
    pub fn delete_selected(&self, session: &DiagramSession) -> Option<DiagramCommand> {
        let elements = session
            .doc()
            .elements
            .iter()
            .filter(|e| self.selected.contains(&e.id) && !e.locked)
            .map(|e| e.id.clone())
            .collect::<Vec<_>>();
        let connectors = session
            .doc()
            .connectors
            .iter()
            .filter(|c| self.selected.contains(&c.id))
            .map(|c| c.id.clone())
            .collect::<Vec<_>>();
        let mut ops = Vec::new();
        if !connectors.is_empty() {
            ops.push(ReducerOp::DeleteConnectors { ids: connectors });
        }
        if !elements.is_empty() {
            ops.push(ReducerOp::DeleteElements {
                ids: elements,
                mode: DeleteMode::Cascade,
            });
        }
        (!ops.is_empty()).then(|| apply(ops))
    }
    pub fn begin_label_edit(&mut self, session: &DiagramSession, screen: (f64, f64)) {
        let world = session.camera().screen_to_world_f64(screen.0, screen.1);
        let target = hit_test::hit_test_point(
            session.doc(),
            session.catalog(),
            session.spatial(),
            session.doc().default_scene_id(),
            world.0,
            world.1,
            session.camera().zoom_f64(),
        );
        match target {
            Some(HitTarget::Element(id)) => {
                if let Some(el) = session
                    .doc()
                    .elements
                    .iter()
                    .find(|e| e.id == id && !e.locked)
                {
                    let slot = session
                        .catalog()
                        .get(&el.shape)
                        .and_then(|d| d.label_slots.first())
                        .map_or("main", |s| s.id.as_str());
                    self.editing_label =
                        Some((id, el.labels.get(slot).cloned().unwrap_or_default()));
                    self.drag = None;
                }
            }
            Some(HitTarget::Connector(id)) => {
                if let Some(conn) = session.doc().connectors.iter().find(|c| c.id == id) {
                    self.editing_label = Some((id, conn.label.clone().unwrap_or_default()));
                    self.drag = None;
                }
            }
            None => {}
        }
    }
    pub fn commit_label_edit(&mut self, session: &DiagramSession) -> Option<DiagramCommand> {
        let (id, text) = self.editing_label.take()?;
        if let Some(el) = session
            .doc()
            .elements
            .iter()
            .find(|e| e.id == id && !e.locked)
        {
            let mut el = el.clone();
            let slot = session
                .catalog()
                .get(&el.shape)
                .and_then(|d| d.label_slots.first())
                .map_or("main", |s| s.id.as_str());
            el.labels.insert(slot.into(), text);
            return Some(apply(vec![update_element(&el)]));
        }
        session
            .doc()
            .connectors
            .iter()
            .find(|c| c.id == id)
            .map(|_| {
                apply(vec![ReducerOp::UpdateConnector {
                    id,
                    from: None,
                    to: None,
                    routing: None,
                    axis: None,
                    bend: None,
                    lane: None,
                    avoid: None,
                    waypoints: None,
                    heads: None,
                    label: Some(text),
                    label_pos: None,
                    label_offset: None,
                    class: None,
                    style: None,
                    z: None,
                }])
            })
    }
    pub fn to_overlay_state(&self, session: &DiagramSession) -> RenderOverlayState {
        let marquee_world = match self.drag.as_ref() {
            Some(DragKind::Marquee {
                start_world,
                cur_world,
            }) => Some(WorldRect::from_xywh(
                start_world.0.min(cur_world.0),
                start_world.1.min(cur_world.1),
                (cur_world.0 - start_world.0).abs(),
                (cur_world.1 - start_world.1).abs(),
            )),
            _ => None,
        };
        let mut preview_elements = Vec::new();
        match &self.drag {
            Some(DragKind::InsertShape {
                shape_id,
                start,
                cur,
            }) => {
                if let Some(def) = session.catalog().get(shape_id) {
                    let w = (cur.0 - start.0).abs();
                    let h = (cur.1 - start.1).abs();
                    preview_elements.push(PreviewElement {
                        id: None,
                        element: Element {
                            id: String::new(),
                            scene: None,
                            shape: shape_id.clone(),
                            x: start.0.min(cur.0),
                            y: start.1.min(cur.1),
                            w: if w < 1.0 { def.default_size[0] } else { w },
                            h: if h < 1.0 { def.default_size[1] } else { h },
                            rot: 0.0,
                            flip_x: false,
                            flip_y: false,
                            z: String::new(),
                            adj: Default::default(),
                            class: None,
                            style: None,
                            labels: Default::default(),
                            hidden: false,
                            locked: false,
                            name: None,
                            label_bounds: None,
                            text_resize: None,
                            text_padding: None,
                            extra: Default::default(),
                        },
                    });
                }
            }
            Some(DragKind::Move { ids, delta, .. }) => {
                for el in &session.doc().elements {
                    if ids.contains(&el.id) {
                        let mut el = el.clone();
                        el.x += delta.0;
                        el.y += delta.1;
                        preview_elements.push(PreviewElement {
                            id: Some(el.id.clone()),
                            element: el,
                        });
                    }
                }
            }
            Some(DragKind::Resize { cur, .. }) => preview_elements.push(PreviewElement {
                id: Some(cur.id.clone()),
                element: (**cur).clone(),
            }),
            Some(DragKind::Rotate { orig, cur_rot, .. }) => {
                let mut el = (**orig).clone();
                el.rot = *cur_rot;
                preview_elements.push(PreviewElement {
                    id: Some(el.id.clone()),
                    element: el,
                });
            }
            Some(DragKind::Adjust { orig, cur_adj, .. }) => {
                let mut el = (**orig).clone();
                el.adj = cur_adj.clone();
                preview_elements.push(PreviewElement {
                    id: Some(el.id.clone()),
                    element: el,
                });
            }
            _ => {}
        }
        let (preview_connector, hovered_port) = match &self.drag {
            Some(DragKind::Connect {
                routing,
                from,
                cur,
                target,
                ..
            }) => (
                Some(PreviewConnector {
                    from: *from,
                    to: *cur,
                    routing: *routing,
                }),
                target.clone(),
            ),
            _ => (None, None),
        };
        RenderOverlayState {
            preview_elements,
            preview_connector,
            hovered_port,
            selected_ids: self.selected.clone(),
            marquee_world,
            editing_label: self.editing_label.clone(),
            ..Default::default()
        }
    }
}

fn distance(a: (f64, f64), b: (f64, f64)) -> f64 {
    (a.0 - b.0).hypot(a.1 - b.1)
}
fn nearest_port(session: &DiagramSession, p: (f64, f64)) -> Option<(String, String, (f64, f64))> {
    let mut best = None;
    let mut d = 12.0 / session.camera().zoom_f64();
    for el in session.doc().elements.iter().filter(|e| {
        !e.hidden
            && e.scene
                .as_deref()
                .unwrap_or(session.doc().default_scene_id())
                == session.doc().default_scene_id()
    }) {
        if let Some(def) = session.catalog().get(&el.shape) {
            for port in eval::evaluate_shape(def, el).ports {
                let point = (port.world_x, port.world_y);
                let candidate = distance(p, point);
                if candidate <= d {
                    d = candidate;
                    best = Some((el.id.clone(), port.id, point));
                }
            }
        }
    }
    best
}
fn endpoint(port: Option<(String, String)>, pt: (f64, f64)) -> ConnectorEndpoint {
    match port {
        Some((el, port)) => ConnectorEndpoint::Attached {
            el,
            port,
            pos: None,
            extra: Default::default(),
        },
        None => ConnectorEndpoint::Free {
            pt: [pt.0, pt.1],
            extra: Default::default(),
        },
    }
}
fn apply(ops: Vec<ReducerOp>) -> DiagramCommand {
    DiagramCommand::ApplyOps { ops }
}
fn update_element(e: &Element) -> ReducerOp {
    ReducerOp::UpdateElement {
        id: e.id.clone(),
        shape: None,
        x: Some(e.x),
        y: Some(e.y),
        w: Some(e.w),
        h: Some(e.h),
        rot: Some(e.rot),
        flip_x: Some(e.flip_x),
        flip_y: Some(e.flip_y),
        adj: Some(e.adj.clone()),
        class: None,
        style: None,
        labels: Some(e.labels.clone()),
        z: None,
        hidden: None,
        locked: None,
        name: None,
    }
}
fn resize_element(
    orig: &Element,
    cur: &mut Element,
    handle: ResizeHandle,
    world: (f64, f64),
    shift: bool,
) {
    let center = (orig.x + orig.w / 2.0, orig.y + orig.h / 2.0);
    let (sin, cos) = orig.rot.to_radians().sin_cos();
    let dx = world.0 - center.0;
    let dy = world.1 - center.1;
    let local = (dx * cos + dy * sin, -dx * sin + dy * cos);
    let (mut l, mut r, mut t, mut b) = (-orig.w / 2.0, orig.w / 2.0, -orig.h / 2.0, orig.h / 2.0);
    if matches!(
        handle,
        ResizeHandle::Nw | ResizeHandle::W | ResizeHandle::Sw
    ) {
        l = local.0.min(r - 1.0);
    }
    if matches!(
        handle,
        ResizeHandle::Ne | ResizeHandle::E | ResizeHandle::Se
    ) {
        r = local.0.max(l + 1.0);
    }
    if matches!(
        handle,
        ResizeHandle::Nw | ResizeHandle::N | ResizeHandle::Ne
    ) {
        t = local.1.min(b - 1.0);
    }
    if matches!(
        handle,
        ResizeHandle::Sw | ResizeHandle::S | ResizeHandle::Se
    ) {
        b = local.1.max(t + 1.0);
    }
    if shift {
        let ratio = orig.w / orig.h;
        let w = r - l;
        let h = b - t;
        if w / h > ratio {
            b = t + w / ratio;
        } else {
            r = l + h * ratio;
        }
    }
    let local_center = ((l + r) / 2.0, (t + b) / 2.0);
    let c = (
        center.0 + local_center.0 * cos - local_center.1 * sin,
        center.1 + local_center.0 * sin + local_center.1 * cos,
    );
    cur.w = r - l;
    cur.h = b - t;
    cur.x = c.0 - cur.w / 2.0;
    cur.y = c.1 - cur.h / 2.0;
}

#[cfg(test)]
mod tests {
    use super::*;
    use emaki_diagram_core::{model::DiagramDoc, shape::ShapeCatalog};

    #[test]
    fn diagram_canvas_input_camera_and_read_only_move() {
        let session = DiagramSession::new(DiagramDoc::new("doc", "Document"), ShapeCatalog::new());
        let mut input = GestureController::default();
        assert!(matches!(
            input.wheel(&session, (3.0, 4.0), 1.0, 2.0, false),
            DiagramCommand::SetCamera { .. }
        ));
        assert!(matches!(
            input.wheel(&session, (3.0, 4.0), 1.0, 2.0, true),
            DiagramCommand::ZoomAt {
                screen_x: 3.0,
                screen_y: 4.0,
                ..
            }
        ));
        assert!(matches!(
            input.pinch(&session, (3.0, 4.0), 0.1),
            DiagramCommand::ZoomAt { .. }
        ));
        input.drag = Some(DragKind::Move {
            start_world: (0.0, 0.0),
            delta: (4.0, 5.0),
            ids: vec!["element".into()],
        });
        assert!(input.pointer_up(&session, false).is_none());
        assert!(input.drag.is_none());
    }
    fn populated() -> DiagramSession {
        let mut catalog = ShapeCatalog::new();
        catalog
            .load_jsonl_str(super::super::watcher::BUNDLED_FLOWCHART_JSONL)
            .unwrap();
        let mut session = DiagramSession::new(DiagramDoc::new("doc", "Document"), catalog);
        session.execute_json(r#"{"cmd":"apply_ops","ops":[{"op":"add_element","id":"element-one","shape":"flowchart/rect","x":0,"y":0,"w":100,"h":100},{"op":"add_element","id":"element-two","shape":"flowchart/rect","x":200,"y":0,"w":100,"h":100}]}"#).unwrap();
        session
    }
    #[test]
    fn diagram_canvas_input_selection_move_and_undo() {
        let mut session = populated();
        let mut input = GestureController::default();
        input.pointer_down(&session, (50.0, 50.0), false, false);
        assert!(input.selected.contains("element-one"));
        input.pointer_move(&session, (70.0, 60.0), false);
        let cmd = input.pointer_up(&session, true).unwrap();
        session.execute(cmd).unwrap();
        assert_eq!(
            (session.doc().elements[0].x, session.doc().elements[0].y),
            (20.0, 10.0)
        );
        session.execute(DiagramCommand::Undo).unwrap();
        assert_eq!(session.doc().elements[0].x, 0.0);
        input.pointer_down(&session, (250.0, 50.0), true, false);
        assert_eq!(input.selected.len(), 2);
        input.pointer_down(&session, (250.0, 50.0), true, false);
        assert_eq!(input.selected.len(), 1);
        assert!(input.drag.is_none());
        input.pointer_down(&session, (150.0, -30.0), false, false);
        input.pointer_move(&session, (320.0, 120.0), false);
        input.pointer_up(&session, true);
        assert!(input.selected.contains("element-two"));
    }
    #[test]
    fn diagram_canvas_input_resize_rotate_flip_and_label() {
        let mut session = populated();
        let mut input = GestureController::default();
        input.selected.insert("element-one".into());
        input.pointer_down(&session, (100.0, 100.0), false, false);
        input.pointer_move(&session, (130.0, 120.0), false);
        session
            .execute(input.pointer_up(&session, true).unwrap())
            .unwrap();
        assert_eq!(session.doc().elements[0].w, 130.0);
        let h = selection_handles_world(&session.doc().elements[0], 1.0);
        input.pointer_down(&session, h.rotate, false, false);
        input.pointer_move(&session, (170.0, 60.0), true);
        session
            .execute(input.pointer_up(&session, true).unwrap())
            .unwrap();
        assert_eq!(session.doc().elements[0].rot % 15.0, 0.0);
        session
            .execute(input.flip_selected(&session, true).unwrap())
            .unwrap();
        assert!(session.doc().elements[0].flip_x);
        session
            .execute(input.flip_selected(&session, false).unwrap())
            .unwrap();
        assert!(session.doc().elements[0].flip_y);
        let element = &session.doc().elements[0];
        let center = (element.x + element.w / 2.0, element.y + element.h / 2.0);
        input.begin_label_edit(&session, center);
        assert_eq!(
            input.editing_label.as_ref().map(|(id, _)| id.as_str()),
            Some("element-one")
        );
        input.editing_label = Some(("element-one".into(), "Hello".into()));
        session
            .execute(input.commit_label_edit(&session).unwrap())
            .unwrap();
        assert_eq!(
            session.doc().elements[0]
                .labels
                .get("main")
                .map(String::as_str),
            Some("Hello")
        );
    }
    #[test]
    fn diagram_canvas_input_insert_and_connect_ports() {
        let mut session = populated();
        let mut input = GestureController {
            tool: DiagramTool::Insert("flowchart/rect".into()),
            ..Default::default()
        };
        input.pointer_down(&session, (400.0, 20.0), false, false);
        session
            .execute(input.pointer_up(&session, true).unwrap())
            .unwrap();
        assert_eq!(session.doc().elements.len(), 3);
        input.pointer_down(&session, (600.0, 20.0), false, false);
        assert!(input.pointer_up(&session, false).is_none());
        assert_eq!(session.doc().elements.len(), 3);
        input.tool = DiagramTool::ConnectOrthogonal;
        input.pointer_down(&session, (100.0, 50.0), false, false);
        input.pointer_move(&session, (200.0, 50.0), false);
        session
            .execute(input.pointer_up(&session, true).unwrap())
            .unwrap();
        assert!(
            matches!(&session.doc().connectors[0].from,ConnectorEndpoint::Attached { el, .. } if el == "element-one")
        );
        assert!(
            matches!(&session.doc().connectors[0].to,ConnectorEndpoint::Attached { el, .. } if el == "element-two")
        );
    }
    #[test]
    fn diagram_canvas_input_adjust_handle() {
        let mut session = populated();
        session.execute_json(r#"{"cmd":"apply_ops","ops":[{"op":"add_element","id":"rounded","shape":"flowchart/rounded-rect","x":400,"y":0,"w":160,"h":100}]}"#).unwrap();
        let element = session
            .doc()
            .elements
            .iter()
            .find(|e| e.id == "rounded")
            .unwrap();
        let def = session.catalog().get(&element.shape).unwrap();
        let handle = eval::evaluate_shape(def, element).handles[0].clone();
        let mut input = GestureController::default();
        input.selected.insert("rounded".into());
        input.pointer_down(&session, (handle.world_x, handle.world_y), false, false);
        assert!(matches!(input.drag, Some(DragKind::Adjust { .. })));
        input.pointer_move(&session, (handle.world_x + 25.0, handle.world_y), false);
        let cmd = input.pointer_up(&session, true).unwrap();
        session.execute(cmd).unwrap();
        assert!(
            !session
                .doc()
                .elements
                .iter()
                .find(|e| e.id == "rounded")
                .unwrap()
                .adj
                .is_empty()
        );
    }
}
