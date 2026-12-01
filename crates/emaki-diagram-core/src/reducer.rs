//! Diagram reducer functionality.

use std::collections::BTreeMap;

use crate::model::DiagramDoc;

pub const MIN_PREFIX: usize = 6;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ReducerErrorCode {
    UnknownField,
    MissingField,
    InvalidValue,
    NotFound,
    AmbiguousId,
    DuplicateId,
    InvalidShape,
    InvalidPort,
    InvalidGeometry,
    CycleDetected,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReducerError {
    pub code: ReducerErrorCode,
    pub op_index: Option<usize>,
    pub field: Option<String>,
    pub message: String,
    pub candidates: Vec<String>,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct DiagramHistory {
    undo: Vec<DiagramDoc>,
    redo: Vec<DiagramDoc>,
}

impl DiagramHistory {
    pub fn can_undo(&self) -> bool {
        !self.undo.is_empty()
    }
    pub fn can_redo(&self) -> bool {
        !self.redo.is_empty()
    }
    pub fn undo_len(&self) -> usize {
        self.undo.len()
    }
    pub fn redo_len(&self) -> usize {
        self.redo.len()
    }
    pub fn clear(&mut self) {
        self.undo.clear();
        self.redo.clear();
    }
}

pub fn resolve_id(
    doc: &DiagramDoc,
    refs: &BTreeMap<String, String>,
    query: &str,
    field: &str,
    op_index: Option<usize>,
) -> Result<String, ReducerError> {
    if let Some(id) = refs.get(query) {
        return Ok(id.clone());
    }
    let ids = doc
        .elements
        .iter()
        .map(|e| &e.id)
        .chain(doc.connectors.iter().map(|c| &c.id));
    let mut candidates: Vec<String> = ids
        .filter(|id| id.as_str() == query || (query.len() >= MIN_PREFIX && id.starts_with(query)))
        .cloned()
        .collect();
    if candidates.iter().any(|id| id == query) {
        return Ok(query.to_owned());
    }
    candidates.sort();
    candidates.dedup();
    if candidates.len() == 1 {
        return Ok(candidates.remove(0));
    }
    let code = if candidates.is_empty() {
        ReducerErrorCode::NotFound
    } else {
        ReducerErrorCode::AmbiguousId
    };
    Err(ReducerError {
        code,
        op_index,
        field: Some(field.to_owned()),
        message: format!("could not resolve ID: {query}"),
        candidates,
    })
}

/// Return the shortest unambiguous prefix for each ID, with a six-byte minimum.
pub fn short_ids(ids: &[&str]) -> BTreeMap<String, String> {
    ids.iter()
        .map(|id| {
            let end = id
                .char_indices()
                .map(|(i, _)| i)
                .chain(std::iter::once(id.len()))
                .find(|&i| {
                    i >= MIN_PREFIX
                        && ids
                            .iter()
                            .all(|other| other == id || !other.starts_with(&id[..i]))
                })
                .unwrap_or(id.len());
            ((*id).to_owned(), id[..end].to_owned())
        })
        .collect()
}

/// Restore the previous document without consulting the shape catalog.
pub fn undo(doc: &mut DiagramDoc, history: &mut DiagramHistory) -> bool {
    let Some(previous) = history.undo.pop() else {
        return false;
    };
    history.redo.push(std::mem::replace(doc, previous));
    true
}

/// Restore a document previously undone without consulting the shape catalog.
pub fn redo(doc: &mut DiagramDoc, history: &mut DiagramHistory) -> bool {
    let Some(next) = history.redo.pop() else {
        return false;
    };
    history.undo.push(std::mem::replace(doc, next));
    true
}

use crate::model::{
    Arrowheads, ConnectorEndpoint, RoutingAxis, RoutingKind, SceneRouting, VisualStyle,
};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum DeleteMode {
    #[default]
    Cascade,
    Detach,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
pub enum ReducerOp {
    AddElement {
        #[serde(default)]
        id: Option<String>,
        #[serde(default, rename = "ref")]
        ref_name: Option<String>,
        #[serde(default)]
        scene: Option<String>,
        shape: String,
        x: f64,
        y: f64,
        #[serde(default)]
        w: Option<f64>,
        #[serde(default)]
        h: Option<f64>,
        #[serde(default)]
        rot: Option<f64>,
        #[serde(default, rename = "flipX")]
        flip_x: Option<bool>,
        #[serde(default, rename = "flipY")]
        flip_y: Option<bool>,
        #[serde(default)]
        adj: Option<BTreeMap<String, i64>>,
        #[serde(default)]
        class: Option<String>,
        #[serde(default)]
        style: Option<VisualStyle>,
        #[serde(default)]
        labels: Option<BTreeMap<String, String>>,
        #[serde(default)]
        z: Option<String>,
    },
    UpdateElement {
        id: String,
        #[serde(default)]
        shape: Option<String>,
        #[serde(default)]
        x: Option<f64>,
        #[serde(default)]
        y: Option<f64>,
        #[serde(default)]
        w: Option<f64>,
        #[serde(default)]
        h: Option<f64>,
        #[serde(default)]
        rot: Option<f64>,
        #[serde(default, rename = "flipX")]
        flip_x: Option<bool>,
        #[serde(default, rename = "flipY")]
        flip_y: Option<bool>,
        #[serde(default)]
        adj: Option<BTreeMap<String, i64>>,
        #[serde(default)]
        class: Option<String>,
        #[serde(default)]
        style: Option<VisualStyle>,
        #[serde(default)]
        labels: Option<BTreeMap<String, String>>,
        #[serde(default)]
        z: Option<String>,
        #[serde(default)]
        hidden: Option<bool>,
        #[serde(default)]
        locked: Option<bool>,
        #[serde(default)]
        name: Option<String>,
    },
    MoveElements {
        ids: Vec<String>,
        dx: f64,
        dy: f64,
    },
    DeleteElements {
        ids: Vec<String>,
        #[serde(default)]
        mode: DeleteMode,
    },
    AddConnector {
        #[serde(default)]
        id: Option<String>,
        #[serde(default, rename = "ref")]
        ref_name: Option<String>,
        #[serde(default)]
        scene: Option<String>,
        from: ConnectorEndpoint,
        to: ConnectorEndpoint,
        #[serde(default)]
        routing: Option<RoutingKind>,
        #[serde(default)]
        axis: Option<RoutingAxis>,
        #[serde(default)]
        bend: Option<f64>,
        #[serde(default)]
        lane: Option<f64>,
        #[serde(default)]
        avoid: Option<bool>,
        #[serde(default)]
        waypoints: Option<Vec<[f64; 2]>>,
        #[serde(default)]
        heads: Option<Arrowheads>,
        #[serde(default)]
        label: Option<String>,
        #[serde(default, rename = "labelPos")]
        label_pos: Option<f64>,
        #[serde(default, rename = "labelOffset")]
        label_offset: Option<[f64; 2]>,
        #[serde(default)]
        class: Option<String>,
        #[serde(default)]
        style: Option<VisualStyle>,
        #[serde(default)]
        z: Option<String>,
    },
    UpdateConnector {
        id: String,
        #[serde(default)]
        from: Option<ConnectorEndpoint>,
        #[serde(default)]
        to: Option<ConnectorEndpoint>,
        #[serde(default)]
        routing: Option<RoutingKind>,
        #[serde(default)]
        axis: Option<RoutingAxis>,
        #[serde(default)]
        bend: Option<f64>,
        #[serde(default)]
        lane: Option<f64>,
        #[serde(default)]
        avoid: Option<bool>,
        #[serde(default)]
        waypoints: Option<Vec<[f64; 2]>>,
        #[serde(default)]
        heads: Option<Arrowheads>,
        #[serde(default)]
        label: Option<String>,
        #[serde(default, rename = "labelPos")]
        label_pos: Option<f64>,
        #[serde(default, rename = "labelOffset")]
        label_offset: Option<[f64; 2]>,
        #[serde(default)]
        class: Option<String>,
        #[serde(default)]
        style: Option<VisualStyle>,
        #[serde(default)]
        z: Option<String>,
    },
    DeleteConnectors {
        ids: Vec<String>,
    },
    UpsertStyle {
        id: String,
        #[serde(default)]
        extends: Option<String>,
        style: VisualStyle,
    },
    DeleteStyle {
        id: String,
    },
    SetSceneMeta {
        #[serde(default)]
        scene: Option<String>,
        #[serde(default)]
        name: Option<String>,
        #[serde(default)]
        routing: Option<SceneRouting>,
    },
}

/// Allowed wire keys for each reducer operation.
pub fn known_op_fields(op_name: &str) -> Option<&'static [&'static str]> {
    match op_name {
        "add_element" => Some(&[
            "op", "id", "ref", "scene", "shape", "x", "y", "w", "h", "rot", "flipX", "flipY",
            "adj", "class", "style", "labels", "z",
        ]),
        "update_element" => Some(&[
            "op", "id", "shape", "x", "y", "w", "h", "rot", "flipX", "flipY", "adj", "class",
            "style", "labels", "z", "hidden", "locked", "name",
        ]),
        "move_elements" => Some(&["op", "ids", "dx", "dy"]),
        "delete_elements" => Some(&["op", "ids", "mode"]),
        "add_connector" => Some(&[
            "op",
            "id",
            "ref",
            "scene",
            "from",
            "to",
            "routing",
            "axis",
            "bend",
            "lane",
            "avoid",
            "waypoints",
            "heads",
            "label",
            "labelPos",
            "labelOffset",
            "class",
            "style",
            "z",
        ]),
        "update_connector" => Some(&[
            "op",
            "id",
            "from",
            "to",
            "routing",
            "axis",
            "bend",
            "lane",
            "avoid",
            "waypoints",
            "heads",
            "label",
            "labelPos",
            "labelOffset",
            "class",
            "style",
            "z",
        ]),
        "delete_connectors" => Some(&["op", "ids"]),
        "upsert_style" => Some(&["op", "id", "extends", "style"]),
        "delete_style" => Some(&["op", "id"]),
        "set_scene_meta" => Some(&["op", "scene", "name", "routing"]),
        _ => None,
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct BatchOutcome {
    pub created_ids: Vec<(Option<String>, String)>,
    pub touched_count: usize,
}

use crate::model::{Connector, Element, StyleClass};
use crate::shape::ShapeCatalog;

fn failure(code: ReducerErrorCode, index: usize, field: &str, message: &str) -> ReducerError {
    ReducerError {
        code,
        op_index: Some(index),
        field: Some(field.to_owned()),
        message: message.to_owned(),
        candidates: Vec::new(),
    }
}

fn element_id(
    doc: &DiagramDoc,
    refs: &BTreeMap<String, String>,
    id: &str,
    index: usize,
    field: &str,
) -> Result<String, ReducerError> {
    let resolved = resolve_id(doc, refs, id, field, Some(index))?;
    if doc.elements.iter().any(|e| e.id == resolved) {
        Ok(resolved)
    } else {
        Err(failure(
            ReducerErrorCode::NotFound,
            index,
            field,
            "element not found",
        ))
    }
}

fn connector_id(
    doc: &DiagramDoc,
    refs: &BTreeMap<String, String>,
    id: &str,
    index: usize,
    field: &str,
) -> Result<String, ReducerError> {
    let resolved = resolve_id(doc, refs, id, field, Some(index))?;
    if doc.connectors.iter().any(|c| c.id == resolved) {
        Ok(resolved)
    } else {
        Err(failure(
            ReducerErrorCode::NotFound,
            index,
            field,
            "connector not found",
        ))
    }
}

fn new_id(
    doc: &DiagramDoc,
    requested: &Option<String>,
    index: usize,
) -> Result<String, ReducerError> {
    let exists = |id: &str| {
        doc.elements.iter().any(|e| e.id == id) || doc.connectors.iter().any(|c| c.id == id)
    };
    if let Some(id) = requested {
        if exists(id) {
            return Err(failure(
                ReducerErrorCode::DuplicateId,
                index,
                "id",
                "duplicate ID",
            ));
        }
        return Ok(id.clone());
    }
    Ok((1_u64..)
        .map(|n| format!("diagram-{n:08}"))
        .find(|id| !exists(id))
        .expect("ID space exhausted"))
}

fn validate_size(w: f64, h: f64, index: usize) -> Result<(), ReducerError> {
    for (field, v) in [("w", w), ("h", h)] {
        if !v.is_finite() || v <= 0.0 {
            return Err(failure(
                ReducerErrorCode::InvalidGeometry,
                index,
                field,
                "size must be finite and positive",
            ));
        }
    }
    Ok(())
}

fn endpoint(
    doc: &DiagramDoc,
    refs: &BTreeMap<String, String>,
    catalog: &ShapeCatalog,
    ep: &ConnectorEndpoint,
    index: usize,
    field: &str,
) -> Result<ConnectorEndpoint, ReducerError> {
    let mut result = ep.clone();
    if let ConnectorEndpoint::Attached { el, port, pos, .. } = &mut result {
        *el = element_id(doc, refs, el, index, &format!("{field}.el"))?;
        let element = doc
            .elements
            .iter()
            .find(|e| e.id == *el)
            .expect("resolved element");
        let shape = catalog.get(&element.shape).ok_or_else(|| {
            failure(
                ReducerErrorCode::InvalidShape,
                index,
                &format!("{field}.el"),
                "shape missing from catalog",
            )
        })?;
        let site = shape.ports.iter().find(|p| p.id == *port).ok_or_else(|| {
            failure(
                ReducerErrorCode::InvalidPort,
                index,
                &format!("{field}.port"),
                "port not found",
            )
        })?;
        if let Some(value) = pos
            && (site.span.is_none() || crate::model::quantize_pos(*value).is_err())
        {
            return Err(failure(
                ReducerErrorCode::InvalidPort,
                index,
                &format!("{field}.pos"),
                "invalid port position or missing span",
            ));
        }
    }
    Ok(result)
}

fn check_style_cycles(doc: &DiagramDoc, index: usize) -> Result<(), ReducerError> {
    for start in &doc.styles {
        let mut seen = std::collections::BTreeSet::new();
        let mut current = Some(start.id.as_str());
        while let Some(id) = current {
            if !seen.insert(id) {
                return Err(failure(
                    ReducerErrorCode::CycleDetected,
                    index,
                    "extends",
                    "style inheritance cycle",
                ));
            }
            current = doc
                .styles
                .iter()
                .find(|s| s.id == id)
                .and_then(|s| s.extends.as_deref());
        }
    }
    Ok(())
}

/// Apply a batch atomically as one undo step.
pub fn apply_batch(
    doc: &mut DiagramDoc,
    history: &mut DiagramHistory,
    catalog: &ShapeCatalog,
    ops: &[ReducerOp],
) -> Result<BatchOutcome, ReducerError> {
    let mut work = doc.clone();
    let mut refs = BTreeMap::new();
    let mut outcome = BatchOutcome {
        created_ids: Vec::new(),
        touched_count: 0,
    };
    for (index, op) in ops.iter().enumerate() {
        match op {
            ReducerOp::AddElement {
                id,
                ref_name,
                scene,
                shape,
                x,
                y,
                w,
                h,
                rot,
                flip_x,
                flip_y,
                adj,
                class,
                style,
                labels,
                z,
            } => {
                let def = catalog.get(shape).ok_or_else(|| {
                    failure(
                        ReducerErrorCode::InvalidShape,
                        index,
                        "shape",
                        "shape not found",
                    )
                })?;
                let (w, h) = (
                    w.unwrap_or(def.default_size[0]),
                    h.unwrap_or(def.default_size[1]),
                );
                validate_size(w, h, index)?;
                let id = new_id(&work, id, index)?;
                work.elements.push(Element {
                    id: id.clone(),
                    scene: scene.clone(),
                    shape: shape.clone(),
                    x: *x,
                    y: *y,
                    w,
                    h,
                    rot: rot.unwrap_or(0.0),
                    flip_x: flip_x.unwrap_or(false),
                    flip_y: flip_y.unwrap_or(false),
                    z: z.clone().unwrap_or_default(),
                    adj: adj.clone().unwrap_or_default(),
                    class: class.clone(),
                    style: style.clone(),
                    labels: labels.clone().unwrap_or_default(),
                    hidden: false,
                    locked: false,
                    name: None,
                    label_bounds: None,
                    text_resize: None,
                    text_padding: None,
                    extra: BTreeMap::new(),
                });
                if let Some(name) = ref_name {
                    refs.insert(name.clone(), id.clone());
                }
                outcome.created_ids.push((ref_name.clone(), id));
                outcome.touched_count += 1;
            }
            ReducerOp::UpdateElement {
                id,
                shape,
                x,
                y,
                w,
                h,
                rot,
                flip_x,
                flip_y,
                adj,
                class,
                style,
                labels,
                z,
                hidden,
                locked,
                name,
            } => {
                let id = element_id(&work, &refs, id, index, "id")?;
                let e = work
                    .elements
                    .iter_mut()
                    .find(|e| e.id == id)
                    .expect("resolved element");
                let shape_changed = shape.as_ref().is_some_and(|new| new != &e.shape);
                if shape_changed && shape.as_ref().is_some_and(|new| catalog.get(new).is_none()) {
                    return Err(failure(
                        ReducerErrorCode::InvalidShape,
                        index,
                        "shape",
                        "shape not found",
                    ));
                }
                macro_rules! update_fields {
                    ($($field:ident),* $(,)?) => { $(if let Some(v) = $field { e.$field = v.clone(); })* };
                }
                update_fields!(
                    shape, x, y, w, h, rot, flip_x, flip_y, adj, labels, z, hidden, locked
                );
                validate_size(e.w, e.h, index)?;
                if let Some(v) = class {
                    e.class = Some(v.clone());
                }
                if let Some(v) = style {
                    e.style = Some(v.clone());
                }
                if let Some(v) = name {
                    e.name = Some(v.clone());
                }
                if shape_changed {
                    for c in &work.connectors {
                        for (field, ep) in [("from", &c.from), ("to", &c.to)] {
                            if matches!(ep, ConnectorEndpoint::Attached { el, .. } if el == &id) {
                                endpoint(&work, &refs, catalog, ep, index, field)?;
                            }
                        }
                    }
                }
                outcome.touched_count += 1;
            }
            ReducerOp::MoveElements { ids, dx, dy } => {
                let ids = ids
                    .iter()
                    .map(|id| element_id(&work, &refs, id, index, "ids"))
                    .collect::<Result<Vec<_>, _>>()?;
                for id in ids {
                    let e = work
                        .elements
                        .iter_mut()
                        .find(|e| e.id == id)
                        .expect("resolved element");
                    e.x += dx;
                    e.y += dy;
                    outcome.touched_count += 1;
                }
            }
            ReducerOp::DeleteElements { ids, mode } => {
                let ids = ids
                    .iter()
                    .map(|id| element_id(&work, &refs, id, index, "ids"))
                    .collect::<Result<Vec<_>, _>>()?;
                let attached = |ep: &ConnectorEndpoint| matches!(ep, ConnectorEndpoint::Attached { el, .. } if ids.contains(el));
                if *mode == DeleteMode::Cascade {
                    work.connectors
                        .retain(|c| !attached(&c.from) && !attached(&c.to));
                } else {
                    let replacement: Vec<_> = work
                        .connectors
                        .iter()
                        .map(|c| {
                            let convert = |ep: &ConnectorEndpoint| {
                                if attached(ep) {
                                    let (x, y, _, _) =
                                        crate::routing::resolve_endpoint(&work, catalog, ep);
                                    ConnectorEndpoint::Free {
                                        pt: [x, y],
                                        extra: BTreeMap::new(),
                                    }
                                } else {
                                    ep.clone()
                                }
                            };
                            (convert(&c.from), convert(&c.to))
                        })
                        .collect();
                    for (c, (from, to)) in work.connectors.iter_mut().zip(replacement) {
                        c.from = from;
                        c.to = to;
                    }
                }
                work.elements.retain(|e| !ids.contains(&e.id));
                outcome.touched_count += ids.len();
            }
            ReducerOp::AddConnector {
                id,
                ref_name,
                scene,
                from,
                to,
                routing,
                axis,
                bend,
                lane,
                avoid,
                waypoints,
                heads,
                label,
                label_pos,
                label_offset,
                class,
                style,
                z,
            } => {
                let from = endpoint(&work, &refs, catalog, from, index, "from")?;
                let to = endpoint(&work, &refs, catalog, to, index, "to")?;
                let id = new_id(&work, id, index)?;
                work.connectors.push(Connector {
                    id: id.clone(),
                    scene: scene.clone(),
                    from,
                    to,
                    routing: routing.unwrap_or_default(),
                    axis: axis.unwrap_or_default(),
                    bend: *bend,
                    lane: *lane,
                    avoid: *avoid,
                    waypoints: waypoints.clone().unwrap_or_default(),
                    heads: heads.clone().unwrap_or_default(),
                    label: label.clone(),
                    label_pos: *label_pos,
                    label_offset: *label_offset,
                    z: z.clone().unwrap_or_default(),
                    class: class.clone(),
                    style: style.clone(),
                    extra: BTreeMap::new(),
                });
                if let Some(name) = ref_name {
                    refs.insert(name.clone(), id.clone());
                }
                outcome.created_ids.push((ref_name.clone(), id));
                outcome.touched_count += 1;
            }
            ReducerOp::UpdateConnector {
                id,
                from,
                to,
                routing,
                axis,
                bend,
                lane,
                avoid,
                waypoints,
                heads,
                label,
                label_pos,
                label_offset,
                class,
                style,
                z,
            } => {
                let id = connector_id(&work, &refs, id, index, "id")?;
                let from = from
                    .as_ref()
                    .map(|ep| endpoint(&work, &refs, catalog, ep, index, "from"))
                    .transpose()?;
                let to = to
                    .as_ref()
                    .map(|ep| endpoint(&work, &refs, catalog, ep, index, "to"))
                    .transpose()?;
                let c = work
                    .connectors
                    .iter_mut()
                    .find(|c| c.id == id)
                    .expect("resolved connector");
                if let Some(v) = from {
                    c.from = v;
                }
                if let Some(v) = to {
                    c.to = v;
                }
                if let Some(v) = routing {
                    c.routing = *v;
                }
                if let Some(v) = axis {
                    c.axis = *v;
                }
                if let Some(v) = bend {
                    c.bend = Some(*v);
                }
                if let Some(v) = lane {
                    c.lane = Some(*v);
                }
                if let Some(v) = avoid {
                    c.avoid = Some(*v);
                }
                if let Some(v) = waypoints {
                    c.waypoints.clone_from(v);
                }
                if let Some(v) = heads {
                    c.heads = v.clone();
                }
                if let Some(v) = label {
                    c.label = Some(v.clone());
                }
                if let Some(v) = label_pos {
                    c.label_pos = Some(*v);
                }
                if let Some(v) = label_offset {
                    c.label_offset = Some(*v);
                }
                if let Some(v) = class {
                    c.class = Some(v.clone());
                }
                if let Some(v) = style {
                    c.style = Some(v.clone());
                }
                if let Some(v) = z {
                    c.z.clone_from(v);
                }
                outcome.touched_count += 1;
            }
            ReducerOp::DeleteConnectors { ids } => {
                let ids = ids
                    .iter()
                    .map(|id| connector_id(&work, &refs, id, index, "ids"))
                    .collect::<Result<Vec<_>, _>>()?;
                work.connectors.retain(|c| !ids.contains(&c.id));
                outcome.touched_count += ids.len();
            }
            ReducerOp::UpsertStyle { id, extends, style } => {
                if let Some(s) = work.styles.iter_mut().find(|s| s.id == *id) {
                    s.extends.clone_from(extends);
                    s.style.clone_from(style);
                } else {
                    work.styles.push(StyleClass {
                        id: id.clone(),
                        extends: extends.clone(),
                        style: style.clone(),
                        extra: BTreeMap::new(),
                    });
                }
                check_style_cycles(&work, index)?;
                outcome.touched_count += 1;
            }
            ReducerOp::DeleteStyle { id } => {
                if !work.styles.iter().any(|s| s.id == *id) {
                    return Err(failure(
                        ReducerErrorCode::NotFound,
                        index,
                        "id",
                        "style not found",
                    ));
                }
                work.styles.retain(|s| s.id != *id);
                outcome.touched_count += 1;
            }
            ReducerOp::SetSceneMeta {
                scene,
                name,
                routing,
            } => {
                let selected = match scene {
                    Some(id) => work.scenes.iter_mut().find(|s| s.id == *id),
                    None => work.scenes.first_mut(),
                };
                let selected = selected.ok_or_else(|| {
                    failure(
                        ReducerErrorCode::NotFound,
                        index,
                        "scene",
                        "scene not found",
                    )
                })?;
                if let Some(v) = name {
                    selected.name.clone_from(v);
                }
                if let Some(v) = routing {
                    selected.routing = Some(v.clone());
                }
                outcome.touched_count += 1;
            }
        }
    }
    if !ops.is_empty() {
        history.undo.push(std::mem::replace(doc, work));
        history.redo.clear();
    }
    Ok(outcome)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reducer_short_ids_disambiguate() {
        let prefixes = short_ids(&["abcdef-one", "abcdef-two", "unique-id"]);
        assert_eq!(prefixes["abcdef-one"], "abcdef-o");
        assert_eq!(prefixes["abcdef-two"], "abcdef-t");
        assert_eq!(prefixes["unique-id"], "unique");
    }

    #[test]
    fn reducer_history_round_trip() {
        let old = DiagramDoc::new("doc", "old");
        let mut doc = DiagramDoc::new("doc", "new");
        let mut history = DiagramHistory {
            undo: vec![old.clone()],
            redo: vec![],
        };
        assert!(undo(&mut doc, &mut history));
        assert_eq!(doc, old);
        assert!(redo(&mut doc, &mut history));
        assert_eq!(doc.title, "new");
        assert!(!redo(&mut doc, &mut history));
    }

    #[test]
    fn reducer_wire_contract() {
        let delete: ReducerOp =
            serde_json::from_str(r#"{"op":"delete_elements","ids":["a"]}"#).unwrap();
        assert!(matches!(
            delete,
            ReducerOp::DeleteElements {
                mode: DeleteMode::Cascade,
                ..
            }
        ));
        let value = serde_json::json!({"op":"add_element","ref":"new","shape":"rect","x":1.0,"y":2.0,"flipX":true});
        let op: ReducerOp = serde_json::from_value(value).unwrap();
        let encoded = serde_json::to_value(op).unwrap();
        assert_eq!(encoded["ref"], "new");
        assert_eq!(encoded["flipX"], true);
        assert!(
            serde_json::from_str::<ReducerOp>(
                r#"{"op":"delete_elements","ids":[],"unexpected":1}"#
            )
            .is_err()
        );
        assert!(known_op_fields("add_element").unwrap().contains(&"ref"));
        assert!(known_op_fields("add_element").unwrap().contains(&"flipX"));
        assert!(known_op_fields("unknown").is_none());
    }
}
