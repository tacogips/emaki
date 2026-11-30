//! Zero-dependency emaki-doc-v1 persistence. Non-finite floats are written as zero.
use super::*;
use crate::canvas::CanvasDoc;

#[path = "persist_canvas.rs"]
mod canvas;
#[path = "json.rs"]
mod json;
use json::Value;

#[derive(Debug, Clone)]
pub struct DocEnvelope {
    pub doc_format: String,
    pub language: Option<String>,
    pub text: String,
    pub store: RichStore,
    pub canvases: Vec<CanvasDoc>,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PersistError {
    pub offset: usize,
    pub message: String,
}
fn err(message: &str) -> PersistError {
    PersistError {
        offset: 0,
        message: message.into(),
    }
}
fn obj(fields: Vec<(&str, Value)>) -> Value {
    Value::Object(fields.into_iter().map(|(k, v)| (k.into(), v)).collect())
}
fn strv(s: &str) -> Value {
    Value::String(s.into())
}
fn num(n: impl ToString) -> Value {
    Value::Number(n.to_string())
}
fn float(n: f32) -> Value {
    num(if n.is_finite() { n } else { 0.0 })
}
fn opt<T>(v: Option<T>, f: impl FnOnce(T) -> Value) -> Value {
    v.map_or(Value::Null, f)
}
fn color(c: Rgba) -> Value {
    obj(vec![
        ("r", float(c.r)),
        ("g", float(c.g)),
        ("b", float(c.b)),
        ("a", float(c.a)),
    ])
}
fn span(s: &RichSpan) -> Value {
    obj(vec![
        ("from", num(s.from)),
        ("to", num(s.to)),
        ("inclusive", Value::Bool(s.inclusive)),
        ("bold", opt(s.bold, Value::Bool)),
        ("italic", opt(s.italic, Value::Bool)),
        ("underline", opt(s.underline, Value::Bool)),
        ("strike", opt(s.strike, Value::Bool)),
        ("fontSize", opt(s.font_size, float)),
        ("color", opt(s.color, color)),
        ("highlight", opt(s.highlight, color)),
    ])
}
fn block(line: usize, b: &BlockLayout) -> Value {
    obj(vec![
        ("line", num(line)),
        (
            "align",
            strv(match b.align {
                BlockAlign::Left => "left",
                BlockAlign::Center => "center",
                BlockAlign::Right => "right",
                BlockAlign::Justify => "justify",
            }),
        ),
        ("indent", float(b.indent)),
        ("spaceBefore", float(b.space_before)),
        ("spaceAfter", float(b.space_after)),
        ("headingLevel", num(b.heading_level)),
        ("background", opt(b.background, color)),
    ])
}
fn element(e: &RichElement) -> Value {
    let m = match &e.media {
        MediaKind::Image { src, alt } => obj(vec![
            ("kind", strv("image")),
            ("src", strv(src)),
            ("alt", strv(alt)),
        ]),
        MediaKind::Video {
            src,
            poster,
            duration_ms,
            playing,
            position_ms,
        } => obj(vec![
            ("kind", strv("video")),
            ("src", strv(src)),
            ("poster", opt(poster.as_deref(), strv)),
            ("durationMs", num(duration_ms)),
            ("playing", Value::Bool(*playing)),
            ("positionMs", num(position_ms)),
        ]),
        MediaKind::Canvas { canvas_id, title } => obj(vec![
            ("kind", strv("canvas")),
            ("canvasId", num(canvas_id)),
            ("title", strv(title)),
        ]),
        MediaKind::Custom { kind, payload } => obj(vec![
            ("kind", strv("custom")),
            ("customKind", strv(kind)),
            ("payload", strv(payload)),
        ]),
    };
    obj(vec![
        ("id", num(e.id)),
        ("anchor", num(e.pos)),
        (
            "display",
            strv(match e.display {
                ElementDisplay::Inline => "inline",
                ElementDisplay::Block => "block",
            }),
        ),
        (
            "metrics",
            obj(vec![
                ("width", float(e.metrics.width)),
                ("height", float(e.metrics.height)),
                ("ascent", float(e.metrics.ascent)),
            ]),
        ),
        ("media", m),
    ])
}
/// Serialize persistent document fields; transient playback and canvas history are not saved.
pub fn to_json(env: &DocEnvelope) -> String {
    let fields = [
        ("format", strv("emaki-doc-v1")),
        ("docFormat", strv(&env.doc_format)),
        ("language", opt(env.language.as_deref(), strv)),
        ("text", strv(&env.text)),
        (
            "spans",
            Value::Array(env.store.spans.iter().map(span).collect()),
        ),
        (
            "blocks",
            Value::Array(env.store.blocks.iter().map(|(&l, b)| block(l, b)).collect()),
        ),
        (
            "elements",
            Value::Array(env.store.elements.iter().map(element).collect()),
        ),
        (
            "canvases",
            Value::Array(env.canvases.iter().map(canvas::encode).collect()),
        ),
    ];
    format!(
        "{{{}}}",
        fields
            .into_iter()
            .map(|(k, v)| format!("{}:{}", json::stringify(&strv(k)), json::stringify(&v)))
            .collect::<Vec<_>>()
            .join(",")
    )
}
fn field<'a>(v: &'a Value, k: &str) -> Result<&'a Value, PersistError> {
    if let Value::Object(m) = v {
        m.get(k).ok_or_else(|| err(&format!("missing {k}")))
    } else {
        Err(err("expected object"))
    }
}
fn string(v: &Value) -> Result<String, PersistError> {
    if let Value::String(s) = v {
        Ok(s.clone())
    } else {
        Err(err("expected string"))
    }
}
fn number<T: std::str::FromStr>(v: &Value) -> Result<T, PersistError> {
    if let Value::Number(s) = v {
        s.parse().map_err(|_| err("invalid number"))
    } else {
        Err(err("expected number"))
    }
}
fn fl(v: &Value) -> Result<f32, PersistError> {
    let n: f32 = number(v)?;
    if n.is_finite() {
        Ok(n)
    } else {
        Err(err("non-finite number"))
    }
}
fn boolean(v: &Value) -> Result<bool, PersistError> {
    if let Value::Bool(b) = v {
        Ok(*b)
    } else {
        Err(err("expected boolean"))
    }
}
fn optional<T>(
    v: &Value,
    f: impl FnOnce(&Value) -> Result<T, PersistError>,
) -> Result<Option<T>, PersistError> {
    if matches!(v, Value::Null) {
        Ok(None)
    } else {
        f(v).map(Some)
    }
}
fn array(v: &Value) -> Result<&[Value], PersistError> {
    if let Value::Array(a) = v {
        Ok(a)
    } else {
        Err(err("expected array"))
    }
}
fn col(v: &Value) -> Result<Rgba, PersistError> {
    Ok(Rgba::new(
        fl(field(v, "r")?)?,
        fl(field(v, "g")?)?,
        fl(field(v, "b")?)?,
        fl(field(v, "a")?)?,
    ))
}
fn read_span(v: &Value) -> Result<RichSpan, PersistError> {
    Ok(RichSpan {
        from: number(field(v, "from")?)?,
        to: number(field(v, "to")?)?,
        inclusive: boolean(field(v, "inclusive")?)?,
        bold: optional(field(v, "bold")?, boolean)?,
        italic: optional(field(v, "italic")?, boolean)?,
        underline: optional(field(v, "underline")?, boolean)?,
        strike: optional(field(v, "strike")?, boolean)?,
        font_size: optional(field(v, "fontSize")?, fl)?,
        color: optional(field(v, "color")?, col)?,
        highlight: optional(field(v, "highlight")?, col)?,
    })
}
fn read_block(v: &Value) -> Result<(usize, BlockLayout), PersistError> {
    let align = match string(field(v, "align")?)?.as_str() {
        "left" => BlockAlign::Left,
        "center" => BlockAlign::Center,
        "right" => BlockAlign::Right,
        "justify" => BlockAlign::Justify,
        _ => return Err(err("invalid alignment")),
    };
    Ok((
        number(field(v, "line")?)?,
        BlockLayout {
            align,
            indent: fl(field(v, "indent")?)?,
            space_before: fl(field(v, "spaceBefore")?)?,
            space_after: fl(field(v, "spaceAfter")?)?,
            heading_level: number(field(v, "headingLevel")?)?,
            background: optional(field(v, "background")?, col)?,
        },
    ))
}
fn read_element(v: &Value) -> Result<RichElement, PersistError> {
    let m = field(v, "media")?;
    let media = match string(field(m, "kind")?)?.as_str() {
        "image" => MediaKind::Image {
            src: string(field(m, "src")?)?,
            alt: string(field(m, "alt")?)?,
        },
        "video" => MediaKind::Video {
            src: string(field(m, "src")?)?,
            poster: optional(field(m, "poster")?, string)?,
            duration_ms: number(field(m, "durationMs")?)?,
            playing: boolean(field(m, "playing")?)?,
            position_ms: number(field(m, "positionMs")?)?,
        },
        "canvas" => MediaKind::Canvas {
            canvas_id: number(field(m, "canvasId")?)?,
            title: string(field(m, "title")?)?,
        },
        "custom" => MediaKind::Custom {
            kind: string(field(m, "customKind")?)?,
            payload: string(field(m, "payload")?)?,
        },
        _ => return Err(err("invalid media kind")),
    };
    let display = match string(field(v, "display")?)?.as_str() {
        "inline" => ElementDisplay::Inline,
        "block" => ElementDisplay::Block,
        _ => return Err(err("invalid display")),
    };
    let metrics = field(v, "metrics")?;
    Ok(RichElement {
        id: number(field(v, "id")?)?,
        pos: number(field(v, "anchor")?)?,
        display,
        media,
        metrics: ElementMetrics {
            width: fl(field(metrics, "width")?)?,
            height: fl(field(metrics, "height")?)?,
            ascent: fl(field(metrics, "ascent")?)?,
        },
    })
}
/// Parse an envelope, ignoring unknown object keys.
pub fn from_json(s: &str) -> Result<DocEnvelope, PersistError> {
    let root = json::parse(s)?;
    if string(field(&root, "format")?)? != "emaki-doc-v1" {
        return Err(err("unsupported format"));
    }
    let mut store = RichStore::new();
    store.spans = array(field(&root, "spans")?)?
        .iter()
        .map(read_span)
        .collect::<Result<_, _>>()?;
    for v in array(field(&root, "blocks")?)? {
        let (line, b) = read_block(v)?;
        store.blocks.insert(line, b);
    }
    for v in array(field(&root, "elements")?)? {
        let e = read_element(v)?;
        if store.elements.iter().any(|x| x.id == e.id) {
            return Err(err("duplicate element id"));
        }
        store.next_id = store.next_id.max(
            e.id.checked_add(1)
                .ok_or_else(|| err("element id space exhausted"))?,
        );
        if matches!(e.media, MediaKind::Video { .. }) {
            store.playback.insert(e.id, MediaPlayback::default());
        }
        store.elements.push(e);
    }
    Ok(DocEnvelope {
        doc_format: string(field(&root, "docFormat")?)?,
        language: optional(field(&root, "language")?, string)?,
        text: string(field(&root, "text")?)?,
        store,
        canvases: array(field(&root, "canvases")?)?
            .iter()
            .map(canvas::decode)
            .collect::<Result<_, _>>()?,
    })
}

impl PartialEq for DocEnvelope {
    fn eq(&self, other: &Self) -> bool {
        self.doc_format == other.doc_format
            && self.language == other.language
            && self.text == other.text
            && self.store.spans == other.store.spans
            && self.store.blocks == other.store.blocks
            && self.store.elements == other.store.elements
            && self.canvases.len() == other.canvases.len()
            && self.canvases.iter().zip(&other.canvases).all(|(a, b)| {
                a.id == b.id
                    && a.title == b.title
                    && a.camera == b.camera
                    && a.shapes() == b.shapes()
            })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::canvas::{CanvasCamera, Pt, ShapeKind};
    #[test]
    fn persist_round_trip_rich_and_canvas() {
        let mut doc = Document::new("漢😀");
        let mut store = RichStore::new();
        for media in [
            MediaKind::Image {
                src: "図.png".into(),
                alt: "image".into(),
            },
            MediaKind::Video {
                src: "v".into(),
                poster: Some("p".into()),
                duration_ms: 1000,
                playing: true,
                position_ms: 30,
            },
            MediaKind::Custom {
                kind: "widget".into(),
                payload: "😀".into(),
            },
        ] {
            let pos = doc.len();
            store.insert_element(
                &mut doc,
                pos,
                ElementDisplay::Block,
                media,
                ElementMetrics::clamped(40.0, 20.0, 10.0),
            );
        }
        store.add_span(
            RichSpan {
                from: 0,
                to: 3,
                inclusive: true,
                bold: Some(true),
                italic: None,
                underline: Some(false),
                strike: None,
                font_size: Some(14.5),
                color: Some(Rgba::new(1.0, 0.0, 0.2, 1.0)),
                highlight: None,
            },
            doc.len(),
        );
        store.set_block(
            0,
            BlockLayout {
                align: BlockAlign::Center,
                indent: 3.0,
                ..BlockLayout::default()
            },
        );
        let mut c = CanvasDoc::new(8, "絵");
        c.camera = CanvasCamera {
            pan_x: 2.0,
            pan_y: -4.0,
            zoom: 1.5,
        };
        for _ in 0..7 {
            c.add_shape(
                ShapeKind::Rect {
                    a: Pt::new(1.0, 2.0),
                    b: Pt::new(3.0, 4.0),
                },
                None,
            );
        }
        let c = CanvasDoc::restore(
            c.id,
            c.title.clone(),
            c.camera,
            vec![c.shapes()[2].clone(), c.shapes()[6].clone()],
        )
        .unwrap();
        let env = DocEnvelope {
            doc_format: "rich".into(),
            language: Some("rust".into()),
            text: doc.as_str().into(),
            store,
            canvases: vec![c],
        };
        let mut legacy = env.store.clone();
        assert!(!legacy.toggle_video_playback(2));
        legacy.seek_video(2, 5000);
        assert!(matches!(
            &legacy.elements()[1].media,
            MediaKind::Video {
                playing: false,
                position_ms: 1000,
                ..
            }
        ));
        let encoded = to_json(&env);
        assert!(encoded.contains(r#""format":"emaki-doc-v1""#));
        assert!(encoded.contains(r#""kind":"custom""#));
        let decoded = from_json(&encoded).unwrap();
        assert_eq!(decoded, env);
        assert_eq!(
            decoded.canvases[0]
                .shapes()
                .iter()
                .map(|s| s.id)
                .collect::<Vec<_>>(),
            vec![3, 7]
        );
        let unknown = encoded.replacen('{', "{\"unknown\":{\"a\":[1,true,null]},", 1);
        assert_eq!(from_json(&unknown).unwrap(), env);
        assert!(from_json(&encoded.replacen("emaki-doc-v1", "wrong", 1)).is_err());
        let e = from_json("{\"format\": ").unwrap_err();
        assert_eq!(e.offset, 11);
    }
}
