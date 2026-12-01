//! Typed, transport-independent diagram commands.
use crate::{
    camera::{DiagramCamera, FpPt, FpRect, ZOOM_SCALE},
    eval,
    jsonl::{self, JsonlError},
    model::{ConnectorEndpoint, DiagramDoc},
    reducer::{self, DiagramHistory, ReducerError, ReducerErrorCode, ReducerOp},
    routing,
    shape::{ShapeCatalog, ShapeDef},
    spatial::SpatialIndex,
    svg::{self, SvgExportOptions},
};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::{collections::BTreeMap, fmt::Write};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum CommandErrorCode {
    InvalidJson,
    UnknownCommand,
    UnknownOp,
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
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct CommandError {
    pub code: CommandErrorCode,
    pub op_index: Option<usize>,
    pub field: Option<String>,
    pub message: String,
    pub candidates: Vec<String>,
}
impl From<ReducerError> for CommandError {
    fn from(e: ReducerError) -> Self {
        Self {
            code: match e.code {
                ReducerErrorCode::UnknownField => CommandErrorCode::UnknownField,
                ReducerErrorCode::MissingField => CommandErrorCode::MissingField,
                ReducerErrorCode::InvalidValue => CommandErrorCode::InvalidValue,
                ReducerErrorCode::NotFound => CommandErrorCode::NotFound,
                ReducerErrorCode::AmbiguousId => CommandErrorCode::AmbiguousId,
                ReducerErrorCode::DuplicateId => CommandErrorCode::DuplicateId,
                ReducerErrorCode::InvalidShape => CommandErrorCode::InvalidShape,
                ReducerErrorCode::InvalidPort => CommandErrorCode::InvalidPort,
                ReducerErrorCode::InvalidGeometry => CommandErrorCode::InvalidGeometry,
                ReducerErrorCode::CycleDetected => CommandErrorCode::CycleDetected,
            },
            op_index: e.op_index,
            field: e.field,
            message: e.message,
            candidates: e.candidates,
        }
    }
}
fn error(
    code: CommandErrorCode,
    field: Option<&str>,
    index: Option<usize>,
    message: impl Into<String>,
) -> CommandError {
    CommandError {
        code,
        op_index: index,
        field: field.map(str::to_owned),
        message: message.into(),
        candidates: vec![],
    }
}
#[derive(Debug, Clone, Copy, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum OutlineIdMode {
    #[default]
    Short,
    Full,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(
    tag = "cmd",
    rename_all = "snake_case",
    rename_all_fields = "camelCase",
    deny_unknown_fields
)]
pub enum DiagramCommand {
    ApplyOps {
        ops: Vec<ReducerOp>,
    },
    Undo,
    Redo,
    SetCamera {
        pan_x: f64,
        pan_y: f64,
        zoom: f64,
    },
    ZoomAt {
        screen_x: f64,
        screen_y: f64,
        zoom: f64,
    },
    FitToContent {
        viewport_w: f64,
        viewport_h: f64,
        margin: Option<f64>,
    },
    ListShapes {
        namespace: Option<String>,
        category: Option<String>,
    },
    SceneOutline {
        scene: Option<String>,
        ids: Option<OutlineIdMode>,
    },
    GetElement {
        id: String,
    },
    ExportSvg {
        scene: Option<String>,
        padding: Option<f64>,
        background: Option<String>,
    },
    ExportJsonl,
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ShapeSummary {
    pub id: String,
    pub name: String,
    pub category: Option<String>,
    pub default_size: [f64; 2],
    pub av_lst: Vec<crate::shape::AdjustValueDef>,
    pub ah_lst: Vec<crate::shape::AdjustHandleDef>,
    pub ports: Vec<Value>,
    pub label_slots: Vec<crate::shape::LabelSlotDef>,
}
impl From<&ShapeDef> for ShapeSummary {
    fn from(s: &ShapeDef) -> Self {
        Self {
            id: s.id.clone(),
            name: s.name.clone(),
            category: s.category.clone(),
            default_size: s.default_size,
            av_lst: s.av_lst.clone(),
            ah_lst: s.ah_lst.clone(),
            ports: s
                .ports
                .iter()
                .map(|p| json!({"id":p.id,"hasSpan":p.span.is_some()}))
                .collect(),
            label_slots: s.label_slots.clone(),
        }
    }
}
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(untagged, rename_all_fields = "camelCase")]
pub enum CommandResponse {
    Applied {
        created: Vec<(Option<String>, String)>,
        touched: usize,
        can_undo: bool,
        can_redo: bool,
    },
    History {
        changed: bool,
        can_undo: bool,
        can_redo: bool,
    },
    Camera {
        pan_x: f64,
        pan_y: f64,
        zoom: f64,
    },
    Shapes {
        shapes: Vec<ShapeSummary>,
    },
    Outline {
        text: String,
        element_count: usize,
        connector_count: usize,
    },
    ElementDetail(Value),
    Svg {
        svg: String,
    },
    Jsonl {
        jsonl: String,
    },
}
/// A headless session suitable for a host application's MCP tool adapter.
///
/// The host adds the tool name as `cmd` to its argument object, passes the JSON
/// to `execute_json`, and returns its result as tool text or its serialized error
/// as an MCP error. No transport or MCP dependency is required here.
pub struct DiagramSession {
    doc: DiagramDoc,
    history: DiagramHistory,
    catalog: ShapeCatalog,
    camera: DiagramCamera,
    spatial: SpatialIndex,
}
impl DiagramSession {
    pub fn new(doc: DiagramDoc, catalog: ShapeCatalog) -> Self {
        let mut s = Self {
            doc,
            history: DiagramHistory::default(),
            catalog,
            camera: DiagramCamera::default(),
            spatial: SpatialIndex::new(),
        };
        s.rebuild();
        s
    }
    pub fn from_jsonl(text: &str, catalog: ShapeCatalog) -> Result<Self, JsonlError> {
        Ok(Self::new(jsonl::parse_doc_jsonl(text)?, catalog))
    }
    pub fn doc(&self) -> &DiagramDoc {
        &self.doc
    }
    pub fn catalog(&self) -> &ShapeCatalog {
        &self.catalog
    }
    pub fn camera(&self) -> &DiagramCamera {
        &self.camera
    }
    pub fn spatial(&self) -> &SpatialIndex {
        &self.spatial
    }
    pub fn can_undo(&self) -> bool {
        self.history.can_undo()
    }
    pub fn can_redo(&self) -> bool {
        self.history.can_redo()
    }
    fn rebuild(&mut self) -> Vec<String> {
        self.spatial.clear();
        let mut obstacles = Vec::new();
        for e in &self.doc.elements {
            let r = eval::element_world_aabb(e, 0.0);
            obstacles.push(r);
            self.spatial.upsert(e.id.clone(), e.z.clone(), r);
        }
        let mut warnings = Vec::new();
        for c in &self.doc.connectors {
            let route = routing::route_connector(&self.doc, &self.catalog, c, &obstacles);
            self.spatial.upsert(c.id.clone(), c.z.clone(), route.aabb);
            if let Some(w) = route.stale_port_warning {
                warnings.push(w);
            }
        }
        warnings
    }
    pub fn replace_catalog(&mut self, catalog: ShapeCatalog) -> Vec<String> {
        self.catalog = catalog;
        self.rebuild()
    }
    fn history_response(&self, changed: bool) -> CommandResponse {
        CommandResponse::History {
            changed,
            can_undo: self.can_undo(),
            can_redo: self.can_redo(),
        }
    }
    fn camera_response(&self) -> CommandResponse {
        CommandResponse::Camera {
            pan_x: self.camera.pan_x as f64 / 100.0,
            pan_y: self.camera.pan_y as f64 / 100.0,
            zoom: self.camera.zoom_f64(),
        }
    }
    pub fn execute(&mut self, cmd: DiagramCommand) -> Result<CommandResponse, CommandError> {
        Ok(match cmd {
            DiagramCommand::ApplyOps { ops } => {
                let out =
                    reducer::apply_batch(&mut self.doc, &mut self.history, &self.catalog, &ops)?;
                self.rebuild();
                CommandResponse::Applied {
                    created: out.created_ids,
                    touched: out.touched_count,
                    can_undo: self.can_undo(),
                    can_redo: self.can_redo(),
                }
            }
            DiagramCommand::Undo => {
                let changed = reducer::undo(&mut self.doc, &mut self.history);
                self.rebuild();
                self.history_response(changed)
            }
            DiagramCommand::Redo => {
                let changed = reducer::redo(&mut self.doc, &mut self.history);
                self.rebuild();
                self.history_response(changed)
            }
            DiagramCommand::SetCamera { pan_x, pan_y, zoom } => {
                validate_numbers(&[pan_x, pan_y, zoom])?;
                if zoom <= 0.0 {
                    return Err(error(
                        CommandErrorCode::InvalidValue,
                        Some("zoom"),
                        None,
                        "zoom must be positive",
                    ));
                }
                self.camera = DiagramCamera::from_f64(pan_x, pan_y, zoom);
                self.camera_response()
            }
            DiagramCommand::ZoomAt {
                screen_x,
                screen_y,
                zoom,
            } => {
                validate_numbers(&[screen_x, screen_y, zoom])?;
                if zoom <= 0.0 {
                    return Err(error(
                        CommandErrorCode::InvalidValue,
                        Some("zoom"),
                        None,
                        "zoom must be positive",
                    ));
                }
                self.camera = self.camera.zoom_at(
                    FpPt {
                        x: (screen_x * 100.0).round() as i64,
                        y: (screen_y * 100.0).round() as i64,
                    },
                    (zoom * f64::from(ZOOM_SCALE)).round() as u32,
                );
                self.camera_response()
            }
            DiagramCommand::FitToContent {
                viewport_w,
                viewport_h,
                margin,
            } => {
                let m = margin.unwrap_or(16.0);
                validate_numbers(&[viewport_w, viewport_h, m])?;
                if viewport_w <= 0.0 || viewport_h <= 0.0 || m < 0.0 {
                    return Err(error(
                        CommandErrorCode::InvalidValue,
                        None,
                        None,
                        "invalid viewport or margin",
                    ));
                }
                self.camera = if let Some(b) = self.spatial.content_bounds() {
                    let fp = |v: f64| (v * 100.0).round() as i64;
                    DiagramCamera::fit_to_bounds(
                        FpRect {
                            min_x: fp(b.min_x),
                            min_y: fp(b.min_y),
                            max_x: fp(b.max_x),
                            max_y: fp(b.max_y),
                        },
                        fp(viewport_w),
                        fp(viewport_h),
                        fp(m),
                    )
                } else {
                    DiagramCamera::default()
                };
                self.camera_response()
            }
            DiagramCommand::ListShapes {
                namespace,
                category,
            } => CommandResponse::Shapes {
                shapes: self
                    .catalog
                    .list(namespace.as_deref(), category.as_deref())
                    .into_iter()
                    .map(ShapeSummary::from)
                    .collect(),
            },
            DiagramCommand::SceneOutline { scene, ids } => {
                self.outline(scene.as_deref(), ids.unwrap_or_default())
            }
            DiagramCommand::GetElement { id } => CommandResponse::ElementDetail(self.detail(&id)?),
            DiagramCommand::ExportSvg {
                scene,
                padding,
                background,
            } => {
                let p = padding.unwrap_or(16.0);
                validate_numbers(&[p])?;
                CommandResponse::Svg {
                    svg: svg::export_svg(
                        &self.doc,
                        &self.catalog,
                        &SvgExportOptions {
                            scene,
                            padding: p,
                            background,
                        },
                    ),
                }
            }
            DiagramCommand::ExportJsonl => CommandResponse::Jsonl {
                jsonl: jsonl::serialize_doc_jsonl(&self.doc),
            },
        })
    }
    pub fn execute_json(&mut self, request_json: &str) -> Result<String, CommandError> {
        let value: Value = serde_json::from_str(request_json)
            .map_err(|e| error(CommandErrorCode::InvalidJson, None, None, e.to_string()))?;
        validate_request(&value)?;
        let cmd: DiagramCommand = serde_json::from_value(value).map_err(|e| {
            let msg = e.to_string();
            let field = msg
                .strip_prefix("missing field `")
                .and_then(|s| s.split('`').next());
            error(
                if field.is_some() {
                    CommandErrorCode::MissingField
                } else {
                    CommandErrorCode::InvalidValue
                },
                field,
                None,
                &msg,
            )
        })?;
        let response = self.execute(cmd)?;
        serde_json::to_string(&response)
            .map_err(|e| error(CommandErrorCode::InvalidValue, None, None, e.to_string()))
    }
    fn detail(&self, id: &str) -> Result<Value, CommandError> {
        let id = reducer::resolve_id(&self.doc, &BTreeMap::new(), id, "id", None)?;
        if let Some(e) = self.doc.elements.iter().find(|e| e.id == id) {
            let def = self.catalog.get(&e.shape);
            let ports=def.map(|d|eval::evaluate_shape(d,e).ports.into_iter().map(|p|json!({"id":p.id,"x":p.world_x,"y":p.world_y,"dir":p.dir_deg,"hasSpan":p.has_span})).collect::<Vec<_>>()).unwrap_or_default();
            let mut v = serde_json::to_value(e)
                .map_err(|e| error(CommandErrorCode::InvalidValue, None, None, e.to_string()))?;
            v["ports"] = json!(ports);
            v["effectiveStyle"] = json!(self.doc.resolve_style(
                def.and_then(|d| d.style_defaults.as_ref()),
                e.class.as_deref(),
                e.style.as_ref()
            ));
            Ok(v)
        } else if let Some(c) = self.doc.connectors.iter().find(|c| c.id == id) {
            let mut v = serde_json::to_value(c)
                .map_err(|e| error(CommandErrorCode::InvalidValue, None, None, e.to_string()))?;
            v["effectiveStyle"] = json!(self.doc.resolve_style(
                None,
                c.class.as_deref(),
                c.style.as_ref()
            ));
            let a = routing::resolve_endpoint(&self.doc, &self.catalog, &c.from);
            let b = routing::resolve_endpoint(&self.doc, &self.catalog, &c.to);
            v["resolvedFrom"] = json!([a.0, a.1]);
            v["resolvedTo"] = json!([b.0, b.1]);
            Ok(v)
        } else {
            Err(error(
                CommandErrorCode::NotFound,
                Some("id"),
                None,
                "ID not found",
            ))
        }
    }
    fn outline(&self, scene: Option<&str>, mode: OutlineIdMode) -> CommandResponse {
        let scene = scene.unwrap_or_else(|| self.doc.default_scene_id());
        let ids: Vec<&str> = self
            .doc
            .elements
            .iter()
            .map(|e| e.id.as_str())
            .chain(self.doc.connectors.iter().map(|c| c.id.as_str()))
            .collect();
        let short = reducer::short_ids(&ids);
        let display = |id: &str| -> String {
            if matches!(mode, OutlineIdMode::Full) {
                id.to_owned()
            } else {
                short.get(id).cloned().unwrap_or_else(|| id.to_owned())
            }
        };
        let mut text = format!(
            "document {} \"{}\"\n  scene {}\n",
            self.doc.id, self.doc.title, scene
        );
        let mut elements: Vec<_> = self
            .doc
            .elements
            .iter()
            .filter(|e| e.scene.as_deref().unwrap_or(self.doc.default_scene_id()) == scene)
            .collect();
        elements.sort_by(|a, b| {
            a.y.total_cmp(&b.y)
                .then(a.x.total_cmp(&b.x))
                .then(a.id.cmp(&b.id))
        });
        for e in &elements {
            let label = e.labels.values().next().map(String::as_str).unwrap_or("");
            let _ = write!(
                text,
                "    {} {} {:?} @{},{} {}x{}",
                e.shape,
                display(&e.id),
                label,
                e.x,
                e.y,
                e.w,
                e.h
            );
            if e.rot != 0.0 {
                let _ = write!(text, " rot={}", e.rot);
            }
            if e.flip_x || e.flip_y {
                let _ = write!(
                    text,
                    " flip={}{}",
                    if e.flip_x { "x" } else { "" },
                    if e.flip_y { "y" } else { "" }
                );
            }
            text.push('\n');
        }
        let conns: Vec<_> = self
            .doc
            .connectors
            .iter()
            .filter(|c| c.scene.as_deref().unwrap_or(self.doc.default_scene_id()) == scene)
            .collect();
        let endpoint = |ep: &ConnectorEndpoint| match ep {
            ConnectorEndpoint::Attached { el, port, .. } => format!("{}.{}", display(el), port),
            ConnectorEndpoint::Free { pt, .. } => format!("{},{}", pt[0], pt[1]),
        };
        for c in &conns {
            let _ = writeln!(
                text,
                "    conn {} {} -> {} {:?}",
                display(&c.id),
                endpoint(&c.from),
                endpoint(&c.to),
                c.label.as_deref().unwrap_or("")
            );
        }
        CommandResponse::Outline {
            text,
            element_count: elements.len(),
            connector_count: conns.len(),
        }
    }
}
fn validate_numbers(v: &[f64]) -> Result<(), CommandError> {
    if v.iter().all(|n| n.is_finite()) {
        Ok(())
    } else {
        Err(error(
            CommandErrorCode::InvalidValue,
            None,
            None,
            "values must be finite",
        ))
    }
}
fn validate_request(v: &Value) -> Result<(), CommandError> {
    let obj = v.as_object().ok_or_else(|| {
        error(
            CommandErrorCode::InvalidJson,
            None,
            None,
            "command must be an object",
        )
    })?;
    let name = obj.get("cmd").and_then(Value::as_str).ok_or_else(|| {
        error(
            CommandErrorCode::MissingField,
            Some("cmd"),
            None,
            "missing command",
        )
    })?;
    let fields: &[&str] = match name {
        "apply_ops" => &["cmd", "ops"],
        "undo" | "redo" | "export_jsonl" => &["cmd"],
        "set_camera" => &["cmd", "panX", "panY", "zoom"],
        "zoom_at" => &["cmd", "screenX", "screenY", "zoom"],
        "fit_to_content" => &["cmd", "viewportW", "viewportH", "margin"],
        "list_shapes" => &["cmd", "namespace", "category"],
        "scene_outline" => &["cmd", "scene", "ids"],
        "get_element" => &["cmd", "id"],
        "export_svg" => &["cmd", "scene", "padding", "background"],
        _ => {
            return Err(error(
                CommandErrorCode::UnknownCommand,
                Some("cmd"),
                None,
                format!("unknown command {name}"),
            ));
        }
    };
    for key in obj.keys() {
        if !fields.contains(&key.as_str()) {
            return Err(error(
                CommandErrorCode::UnknownField,
                Some(key),
                None,
                "unknown command field",
            ));
        }
    }
    if name == "apply_ops"
        && let Some(ops) = obj.get("ops").and_then(Value::as_array)
    {
        for (i, op) in ops.iter().enumerate() {
            let o = op.as_object().ok_or_else(|| {
                error(
                    CommandErrorCode::InvalidValue,
                    None,
                    Some(i),
                    "op must be an object",
                )
            })?;
            let tag = o.get("op").and_then(Value::as_str).ok_or_else(|| {
                error(
                    CommandErrorCode::MissingField,
                    Some("op"),
                    Some(i),
                    "missing op",
                )
            })?;
            let known = reducer::known_op_fields(tag).ok_or_else(|| {
                error(
                    CommandErrorCode::UnknownOp,
                    Some("op"),
                    Some(i),
                    format!("unknown op {tag}"),
                )
            })?;
            for key in o.keys() {
                if key != "op" && !known.contains(&key.as_str()) {
                    return Err(error(
                        CommandErrorCode::UnknownField,
                        Some(key),
                        Some(i),
                        "unknown op field",
                    ));
                }
            }
            serde_json::from_value::<ReducerOp>(op.clone()).map_err(|e| {
                let message = e.to_string();
                let field = message
                    .strip_prefix("missing field `")
                    .and_then(|s| s.split('`').next());
                error(
                    if field.is_some() {
                        CommandErrorCode::MissingField
                    } else {
                        CommandErrorCode::InvalidValue
                    },
                    field,
                    Some(i),
                    &message,
                )
            })?;
        }
    }
    Ok(())
}
