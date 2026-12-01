//! Shape library schemas and validated JSONL loading.
use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Serialize};

use crate::model::VisualStyle;

pub type ExtraMap = BTreeMap<String, serde_json::Value>;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct LibraryHeader {
    pub v: u32,
    pub namespace: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub license: Option<String>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum CoordExpr {
    Lit(i64),
    Var(String),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct AdjustValueDef {
    pub name: String,
    pub val: i64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GuideDef {
    pub name: String,
    pub op: String,
    pub args: Vec<CoordExpr>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(
    tag = "kind",
    rename_all = "camelCase",
    rename_all_fields = "camelCase"
)]
pub enum AdjustHandleDef {
    Xy {
        gd_ref_x: Option<String>,
        gd_ref_y: Option<String>,
        x: CoordExpr,
        y: CoordExpr,
        min_x: Option<CoordExpr>,
        max_x: Option<CoordExpr>,
        min_y: Option<CoordExpr>,
        max_y: Option<CoordExpr>,
    },
    Polar {
        gd_ref_r: Option<String>,
        gd_ref_ang: Option<String>,
        cx: CoordExpr,
        cy: CoordExpr,
        r: CoordExpr,
        ang: CoordExpr,
        min_r: Option<CoordExpr>,
        max_r: Option<CoordExpr>,
        min_ang: Option<CoordExpr>,
        max_ang: Option<CoordExpr>,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PortSpan {
    pub x1: CoordExpr,
    pub y1: CoordExpr,
    pub x2: CoordExpr,
    pub y2: CoordExpr,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PortDef {
    pub id: String,
    pub x: CoordExpr,
    pub y: CoordExpr,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dir: Option<CoordExpr>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub span: Option<PortSpan>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TextRectDef {
    pub l: CoordExpr,
    pub t: CoordExpr,
    pub r: CoordExpr,
    pub b: CoordExpr,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LabelSlotDef {
    pub id: String,
    pub rect: TextRectDef,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum PathFillMode {
    #[default]
    Norm,
    None,
    Lighten,
    LightenLess,
    Darken,
    DarkenLess,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "op", rename_all = "camelCase", rename_all_fields = "camelCase")]
pub enum PathCmd {
    MoveTo {
        x: CoordExpr,
        y: CoordExpr,
    },
    LnTo {
        x: CoordExpr,
        y: CoordExpr,
    },
    ArcTo {
        w_r: CoordExpr,
        h_r: CoordExpr,
        st_ang: CoordExpr,
        sw_ang: CoordExpr,
    },
    QuadBezTo {
        cx: CoordExpr,
        cy: CoordExpr,
        x: CoordExpr,
        y: CoordExpr,
    },
    CubicBezTo {
        c1x: CoordExpr,
        c1y: CoordExpr,
        c2x: CoordExpr,
        c2y: CoordExpr,
        x: CoordExpr,
        y: CoordExpr,
    },
    Close,
}
fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PathDef {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub w: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub h: Option<i64>,
    #[serde(default)]
    pub fill: PathFillMode,
    #[serde(default = "default_true")]
    pub stroke: bool,
    pub cmds: Vec<PathCmd>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ShapeDef {
    pub v: u32,
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub category: Option<String>,
    pub default_size: [f64; 2],
    #[serde(default)]
    pub av_lst: Vec<AdjustValueDef>,
    #[serde(default)]
    pub gd_lst: Vec<GuideDef>,
    #[serde(default)]
    pub ah_lst: Vec<AdjustHandleDef>,
    #[serde(default)]
    pub ports: Vec<PortDef>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_rect: Option<TextRectDef>,
    #[serde(default)]
    pub label_slots: Vec<LabelSlotDef>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub style_defaults: Option<VisualStyle>,
    pub path_lst: Vec<PathDef>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ShapeLoadError {
    pub line: usize,
    pub field: Option<String>,
    pub message: String,
}
impl std::fmt::Display for ShapeLoadError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "line {}: {}", self.line, self.message)
    }
}
impl std::error::Error for ShapeLoadError {}

#[derive(Debug, Clone, Default)]
pub struct ShapeCatalog {
    shapes: BTreeMap<String, ShapeDef>,
    pub headers: Vec<LibraryHeader>,
}
impl ShapeCatalog {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn from_jsonl_str(text: &str) -> Result<Self, ShapeLoadError> {
        let mut result = Self::new();
        result.load_jsonl_str(text)?;
        Ok(result)
    }
    pub fn load_jsonl_str(&mut self, text: &str) -> Result<usize, ShapeLoadError> {
        let mut shapes = BTreeMap::new();
        let mut headers = Vec::new();
        for (index, line) in text.lines().enumerate() {
            if line.trim().is_empty() {
                continue;
            }
            let line_no = index + 1;
            let err = |field: Option<&str>, message: String| ShapeLoadError {
                line: line_no,
                field: field.map(str::to_owned),
                message,
            };
            let mut value: serde_json::Value =
                serde_json::from_str(line).map_err(|e| err(None, e.to_string()))?;
            let obj = value
                .as_object_mut()
                .ok_or_else(|| err(None, "expected object".into()))?;
            let kind = obj
                .remove("k")
                .and_then(|v| v.as_str().map(str::to_owned))
                .ok_or_else(|| err(Some("k"), "missing record kind".into()))?;
            match kind.as_str() {
                "lib" => headers
                    .push(serde_json::from_value(value).map_err(|e| err(None, e.to_string()))?),
                "shape" => {
                    let shape: ShapeDef =
                        serde_json::from_value(value).map_err(|e| err(None, e.to_string()))?;
                    validate_shape(&shape).map_err(|(field, message)| err(Some(field), message))?;
                    if shapes.contains_key(&shape.id) {
                        return Err(err(Some("id"), format!("duplicate shape id {}", shape.id)));
                    }
                    shapes.insert(shape.id.clone(), shape);
                }
                _ => return Err(err(Some("k"), format!("unknown record kind {kind}"))),
            }
        }
        let count = shapes.len();
        self.shapes.extend(shapes);
        self.headers.extend(headers);
        Ok(count)
    }
    pub fn get(&self, id: &str) -> Option<&ShapeDef> {
        self.shapes.get(id)
    }
    pub fn list(&self, namespace: Option<&str>, category: Option<&str>) -> Vec<&ShapeDef> {
        self.shapes
            .values()
            .filter(|s| {
                namespace
                    .is_none_or(|n| s.id.split_once('/').is_some_and(|(prefix, _)| prefix == n))
                    && category.is_none_or(|c| s.category.as_deref() == Some(c))
            })
            .collect()
    }
    pub fn len(&self) -> usize {
        self.shapes.len()
    }
    pub fn is_empty(&self) -> bool {
        self.shapes.is_empty()
    }
}

fn validate_shape(shape: &ShapeDef) -> Result<(), (&'static str, String)> {
    if shape
        .default_size
        .iter()
        .any(|v| !v.is_finite() || *v <= 0.0)
    {
        return Err(("defaultSize", "size must be positive and finite".into()));
    }
    if shape.path_lst.is_empty() {
        return Err(("pathLst", "path list is empty".into()));
    }
    let mut ports = BTreeSet::new();
    for port in &shape.ports {
        if !ports.insert(&port.id) {
            return Err(("ports", format!("duplicate port id {}", port.id)));
        }
    }
    let mut names: BTreeSet<&str> = [
        "l", "t", "r", "b", "w", "h", "hc", "vc", "ss", "ls", "wd2", "wd3", "wd4", "wd5", "wd6",
        "wd8", "wd10", "wd12", "wd32", "hd2", "hd3", "hd4", "hd5", "hd6", "hd8", "hd10", "hd12",
        "hd32", "ssd2", "ssd4", "ssd6", "ssd8", "ssd16", "ssd32", "cd2", "cd4", "cd8", "3cd4",
        "3cd8", "5cd8", "7cd8",
    ]
    .into_iter()
    .collect();
    names.extend(shape.av_lst.iter().map(|a| a.name.as_str()));
    const OPS: &[&str] = &[
        "val", "*/", "+-", "+/", "?:", "abs", "at2", "cat2", "cos", "max", "min", "mod", "pin",
        "sat2", "sin", "sqrt", "tan",
    ];
    for guide in &shape.gd_lst {
        if !OPS.contains(&guide.op.as_str()) {
            return Err(("gdLst", format!("unknown guide op {}", guide.op)));
        }
        for arg in &guide.args {
            if let CoordExpr::Var(name) = arg
                && !names.contains(name.as_str())
            {
                return Err((
                    "gdLst",
                    format!("unknown or forward guide reference {name}"),
                ));
            }
        }
        names.insert(&guide.name);
    }
    for handle in &shape.ah_lst {
        let expressions: Vec<&CoordExpr> = match handle {
            AdjustHandleDef::Xy {
                x,
                y,
                min_x,
                max_x,
                min_y,
                max_y,
                ..
            } => [
                Some(x),
                Some(y),
                min_x.as_ref(),
                max_x.as_ref(),
                min_y.as_ref(),
                max_y.as_ref(),
            ]
            .into_iter()
            .flatten()
            .collect(),
            AdjustHandleDef::Polar {
                cx,
                cy,
                r,
                ang,
                min_r,
                max_r,
                min_ang,
                max_ang,
                ..
            } => [
                Some(cx),
                Some(cy),
                Some(r),
                Some(ang),
                min_r.as_ref(),
                max_r.as_ref(),
                min_ang.as_ref(),
                max_ang.as_ref(),
            ]
            .into_iter()
            .flatten()
            .collect(),
        };
        for expr in expressions {
            if let CoordExpr::Var(name) = expr
                && !names.contains(name.as_str())
            {
                return Err(("ahLst", format!("unknown guide reference {name}")));
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    fn shape(extra: &str) -> String {
        format!(
            r#"{{"k":"shape","v":1,"id":"ns/a","name":"A","defaultSize":[10,20],"pathLst":[{{"w":100,"h":100,"cmds":[{{"op":"moveTo","x":0,"y":0}},{{"op":"close"}}]}}]{extra}}}"#
        )
    }
    #[test]
    fn shape_load_and_atomic_error() {
        let good = shape(
            r#", "avLst":[{"name":"adj","val":10}],"gdLst":[{"name":"x","op":"val","args":["adj"]}],"ahLst":[{"kind":"xy","gdRefX":"adj","x":"x","y":0}],"ports":[{"id":"p","x":"x","y":0,"span":{"x1":0,"y1":0,"x2":"w","y2":0}},{"id":"q","x":0,"y":0}],"textRect":{"l":0,"t":0,"r":"w","b":"h"}"#,
        );
        let mut catalog = ShapeCatalog::from_jsonl_str(&good).expect("valid shape");
        assert_eq!(catalog.len(), 1);
        let loaded = catalog.get("ns/a").expect("shape exists");
        assert_eq!(loaded.ah_lst.len(), 1);
        assert!(loaded.ports[0].span.is_some());
        assert!(loaded.ports[1].span.is_none());
        let bad = shape(r#", "gdLst":[{"name":"x","op":"val","args":["later"]}]"#);
        assert_eq!(
            catalog
                .load_jsonl_str(&bad)
                .expect_err("forward reference")
                .field
                .as_deref(),
            Some("gdLst")
        );
        assert_eq!(catalog.len(), 1);
        assert_eq!(
            ShapeCatalog::from_jsonl_str(&format!("{good}\n{good}"))
                .expect_err("duplicate")
                .field
                .as_deref(),
            Some("id")
        );
    }
    #[test]
    fn shape_polar_handle_serde_and_guide_validation() {
        let good = shape(
            r#", "avLst":[{"name":"radius","val":100},{"name":"angle","val":0}],"ahLst":[{"kind":"polar","gdRefR":"radius","gdRefAng":"angle","cx":"hc","cy":"vc","r":"radius","ang":"angle"}]"#,
        );
        let catalog = ShapeCatalog::from_jsonl_str(&good).expect("polar shape");
        let handle = &catalog.get("ns/a").expect("shape").ah_lst[0];
        let json = serde_json::to_value(handle).expect("serialize");
        assert_eq!(json["r"], "radius");
        assert_eq!(json["ang"], "angle");
        for (field, bad) in [
            ("r", good.replace("\"r\":\"radius\"", "\"r\":\"missing\"")),
            (
                "ang",
                good.replace("\"ang\":\"angle\"", "\"ang\":\"missing\""),
            ),
        ] {
            assert_eq!(
                ShapeCatalog::from_jsonl_str(&bad)
                    .expect_err(field)
                    .field
                    .as_deref(),
                Some("ahLst")
            );
        }
    }
    #[test]
    fn shape_rejects_invalid_fields() {
        let unknown = shape(r#", "gdLst":[{"name":"x","op":"bad","args":[]}]"#);
        assert_eq!(
            ShapeCatalog::from_jsonl_str(&unknown)
                .expect_err("unknown op")
                .field
                .as_deref(),
            Some("gdLst")
        );
        let duplicate = shape(r#", "ports":[{"id":"p","x":0,"y":0},{"id":"p","x":0,"y":0}]"#);
        assert_eq!(
            ShapeCatalog::from_jsonl_str(&duplicate)
                .expect_err("duplicate port")
                .field
                .as_deref(),
            Some("ports")
        );
        let empty = r#"{"k":"shape","v":1,"id":"a","name":"A","defaultSize":[1,1],"pathLst":[]}"#;
        assert_eq!(
            ShapeCatalog::from_jsonl_str(empty)
                .expect_err("empty path")
                .field
                .as_deref(),
            Some("pathLst")
        );
    }
}
