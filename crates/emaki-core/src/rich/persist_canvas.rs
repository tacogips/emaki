//! Canvas portion of the document persistence format.
use std::collections::BTreeMap;

use super::{PersistError, json::Value};
use crate::canvas::{CanvasCamera, CanvasDoc, Pt, Shape, ShapeKind};
use crate::palette::Rgba;

fn object(fields: impl IntoIterator<Item = (&'static str, Value)>) -> Value {
    Value::Object(fields.into_iter().map(|(k, v)| (k.to_owned(), v)).collect())
}
fn number(n: f32) -> Value {
    Value::Number(if n.is_finite() { n } else { 0.0 }.to_string())
}
fn integer(n: u64) -> Value {
    Value::Number(n.to_string())
}
fn string(s: &str) -> Value {
    Value::String(s.to_owned())
}
fn point(p: Pt) -> Value {
    object([("x", number(p.x)), ("y", number(p.y))])
}
fn color(c: Rgba) -> Value {
    object([
        ("r", number(c.r)),
        ("g", number(c.g)),
        ("b", number(c.b)),
        ("a", number(c.a)),
    ])
}
fn shape(s: &Shape) -> Value {
    let kind = match &s.kind {
        ShapeKind::Freehand(points) => object([
            ("kind", string("freehand")),
            (
                "points",
                Value::Array(points.iter().copied().map(point).collect()),
            ),
        ]),
        ShapeKind::Rect { a, b } => corners("rect", *a, *b),
        ShapeKind::Ellipse { a, b } => corners("ellipse", *a, *b),
        ShapeKind::Line { a, b } => corners("line", *a, *b),
        ShapeKind::Arrow { a, b } => corners("arrow", *a, *b),
        ShapeKind::Text {
            origin,
            w,
            h,
            label,
        } => object([
            ("kind", string("text")),
            ("origin", point(*origin)),
            ("w", number(*w)),
            ("h", number(*h)),
            ("label", string(label)),
        ]),
    };
    object([
        ("id", integer(s.id)),
        ("kind", kind),
        ("stroke", color(s.stroke)),
        ("fill", s.fill.map_or(Value::Null, color)),
        ("strokeWidth", number(s.stroke_width)),
    ])
}
fn corners(kind: &str, a: Pt, b: Pt) -> Value {
    object([("kind", string(kind)), ("a", point(a)), ("b", point(b))])
}
pub(super) fn encode(c: &CanvasDoc) -> Value {
    object([
        ("id", integer(c.id)),
        ("title", string(&c.title)),
        (
            "camera",
            object([
                ("panX", number(c.camera.pan_x)),
                ("panY", number(c.camera.pan_y)),
                ("zoom", number(c.camera.zoom)),
            ]),
        ),
        (
            "shapes",
            Value::Array(c.shapes().iter().map(shape).collect()),
        ),
    ])
}
fn err(message: &str) -> PersistError {
    PersistError {
        offset: 0,
        message: message.to_owned(),
    }
}
fn obj(v: &Value) -> Result<&BTreeMap<String, Value>, PersistError> {
    match v {
        Value::Object(o) => Ok(o),
        _ => Err(err("expected object")),
    }
}
fn field<'a>(o: &'a BTreeMap<String, Value>, name: &str) -> Result<&'a Value, PersistError> {
    o.get(name).ok_or_else(|| err(&format!("missing {name}")))
}
fn text(v: &Value) -> Result<&str, PersistError> {
    match v {
        Value::String(s) => Ok(s),
        _ => Err(err("expected string")),
    }
}
fn uint(v: &Value) -> Result<u64, PersistError> {
    match v {
        Value::Number(n) => n.parse().map_err(|_| err("expected unsigned integer")),
        _ => Err(err("expected unsigned integer")),
    }
}
fn float(v: &Value) -> Result<f32, PersistError> {
    let n: f32 = match v {
        Value::Number(n) => n.parse().map_err(|_| err("expected number"))?,
        _ => return Err(err("expected number")),
    };
    if n.is_finite() {
        Ok(n)
    } else {
        Err(err("number out of range"))
    }
}
fn array(v: &Value) -> Result<&[Value], PersistError> {
    match v {
        Value::Array(a) => Ok(a),
        _ => Err(err("expected array")),
    }
}
fn get_point(v: &Value) -> Result<Pt, PersistError> {
    let o = obj(v)?;
    Ok(Pt::new(float(field(o, "x")?)?, float(field(o, "y")?)?))
}
fn get_color(v: &Value) -> Result<Rgba, PersistError> {
    let o = obj(v)?;
    Ok(Rgba::new(
        float(field(o, "r")?)?,
        float(field(o, "g")?)?,
        float(field(o, "b")?)?,
        float(field(o, "a")?)?,
    ))
}
fn get_shape(v: &Value) -> Result<Shape, PersistError> {
    let o = obj(v)?;
    let k = obj(field(o, "kind")?)?;
    let kind = match text(field(k, "kind")?)? {
        "freehand" => ShapeKind::Freehand(
            array(field(k, "points")?)?
                .iter()
                .map(get_point)
                .collect::<Result<_, _>>()?,
        ),
        "rect" => ShapeKind::Rect {
            a: get_point(field(k, "a")?)?,
            b: get_point(field(k, "b")?)?,
        },
        "ellipse" => ShapeKind::Ellipse {
            a: get_point(field(k, "a")?)?,
            b: get_point(field(k, "b")?)?,
        },
        "line" => ShapeKind::Line {
            a: get_point(field(k, "a")?)?,
            b: get_point(field(k, "b")?)?,
        },
        "arrow" => ShapeKind::Arrow {
            a: get_point(field(k, "a")?)?,
            b: get_point(field(k, "b")?)?,
        },
        "text" => ShapeKind::Text {
            origin: get_point(field(k, "origin")?)?,
            w: float(field(k, "w")?)?,
            h: float(field(k, "h")?)?,
            label: text(field(k, "label")?)?.to_owned(),
        },
        _ => return Err(err("unknown shape kind")),
    };
    Ok(Shape {
        id: uint(field(o, "id")?)?,
        kind,
        stroke: get_color(field(o, "stroke")?)?,
        fill: match field(o, "fill")? {
            Value::Null => None,
            v => Some(get_color(v)?),
        },
        stroke_width: float(field(o, "strokeWidth")?)?,
    })
}
pub(super) fn decode(v: &Value) -> Result<CanvasDoc, PersistError> {
    let o = obj(v)?;
    let c = obj(field(o, "camera")?)?;
    let camera = CanvasCamera {
        pan_x: float(field(c, "panX")?)?,
        pan_y: float(field(c, "panY")?)?,
        zoom: float(field(c, "zoom")?)?,
    };
    let shapes = array(field(o, "shapes")?)?
        .iter()
        .map(get_shape)
        .collect::<Result<_, _>>()?;
    CanvasDoc::restore(
        uint(field(o, "id")?)?,
        text(field(o, "title")?)?.to_owned(),
        camera,
        shapes,
    )
    .map_err(|e| err(&format!("invalid canvas: {e:?}")))
}
