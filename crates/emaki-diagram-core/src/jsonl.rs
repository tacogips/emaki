//! Deterministic JSONL scene notation.

use serde::de::DeserializeOwned;
use serde_json::{Map, Value};

use crate::model::{Connector, DiagramDoc, Element, Scene, StyleClass, UnknownRecord};

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JsonlError {
    pub line: usize,
    pub field: Option<String>,
    pub message: String,
}

fn parse_record<T: DeserializeOwned>(value: Value, line: usize) -> Result<T, JsonlError> {
    serde_json::from_value(value).map_err(|err| JsonlError {
        line,
        field: None,
        message: err.to_string(),
    })
}

/// Parse records while retaining extensions and unrecognized record kinds.
pub fn parse_doc_jsonl(text: &str) -> Result<DiagramDoc, JsonlError> {
    let mut doc: Option<DiagramDoc> = None;
    let mut records = Vec::new();
    for (index, line) in text.lines().enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        let line_number = index + 1;
        let mut value: Value = serde_json::from_str(line).map_err(|err| JsonlError {
            line: line_number,
            field: None,
            message: err.to_string(),
        })?;
        let object = value.as_object_mut().ok_or_else(|| JsonlError {
            line: line_number,
            field: None,
            message: "record must be an object".into(),
        })?;
        let kind = object
            .remove("k")
            .and_then(|v| v.as_str().map(str::to_owned))
            .ok_or_else(|| JsonlError {
                line: line_number,
                field: Some("k".into()),
                message: "missing or invalid record kind".into(),
            })?;
        if kind == "doc" {
            if doc.is_some() {
                return Err(JsonlError {
                    line: line_number,
                    field: Some("k".into()),
                    message: "duplicate document record".into(),
                });
            }
            // Collections are stored in separate records, not the document header.
            doc = Some(parse_record(value, line_number)?);
        } else {
            records.push((line_number, kind, value));
        }
    }
    let mut doc = doc.ok_or_else(|| JsonlError {
        line: 0,
        field: Some("k".into()),
        message: "missing document record".into(),
    })?;
    for (line, kind, value) in records {
        match kind.as_str() {
            "style" => doc.styles.push(parse_record::<StyleClass>(value, line)?),
            "scene" => doc.scenes.push(parse_record::<Scene>(value, line)?),
            "el" => doc.elements.push(parse_record::<Element>(value, line)?),
            "conn" => doc.connectors.push(parse_record::<Connector>(value, line)?),
            _ => {
                let data = value
                    .as_object()
                    .cloned()
                    .unwrap_or_default()
                    .into_iter()
                    .collect();
                doc.unknown_records.push(UnknownRecord { kind, data });
            }
        }
    }
    if doc.scenes.is_empty() {
        doc.scenes.push(Scene {
            id: "main".into(),
            name: "Main".into(),
            kind: None,
            order: None,
            routing: None,
            extra: Default::default(),
        });
    }
    let default_scene = doc.default_scene_id().to_owned();
    for element in &mut doc.elements {
        if element.scene.is_none() {
            element.scene = Some(default_scene.clone());
        }
    }
    for connector in &mut doc.connectors {
        if connector.scene.is_none() {
            connector.scene = Some(default_scene.clone());
        }
    }
    Ok(doc)
}

fn number(value: &mut Value, scale: f64) {
    if let Some(n) = value.as_f64() {
        let rounded = (n * scale).round() / scale;
        if rounded == 0.0 {
            *value = Value::from(0);
        } else if rounded.fract() == 0.0 && rounded.abs() <= i64::MAX as f64 {
            *value = Value::from(rounded as i64);
        } else if let Some(n) = serde_json::Number::from_f64(rounded) {
            *value = Value::Number(n);
        }
    }
}

fn round_value(value: &mut Value, scale: f64) {
    match value {
        Value::Array(items) => {
            for item in items {
                round_value(item, scale);
            }
        }
        Value::Number(_) => number(value, scale),
        _ => {}
    }
}

fn normalize_known(object: &mut Map<String, Value>, kind: &str, omit_scene: bool) {
    let coordinates: &[&str] = match kind {
        "el" => &["x", "y", "w", "h", "rot", "labelBounds", "textPadding"],
        "conn" => &["lane", "waypoints", "labelOffset"],
        _ => &[],
    };
    for key in coordinates {
        if let Some(value) = object.get_mut(*key) {
            round_value(value, 100.0);
        }
    }
    if kind == "conn" {
        for key in ["bend", "labelPos"] {
            if let Some(value) = object.get_mut(key) {
                round_value(value, 10_000.0);
            }
        }
        for key in ["from", "to"] {
            if let Some(endpoint) = object.get_mut(key).and_then(Value::as_object_mut) {
                if let Some(value) = endpoint.get_mut("pt") {
                    round_value(value, 100.0);
                }
                if let Some(value) = endpoint.get_mut("pos") {
                    round_value(value, 10_000.0);
                }
            }
        }
    }
    if let Some(style) = object.get_mut("style").and_then(Value::as_object_mut)
        && let Some(value) = style.get_mut("opacity")
    {
        round_value(value, 10_000.0);
    }
    if omit_scene {
        object.remove("s");
    }
    if kind == "el" {
        for key in ["flipX", "flipY", "hidden", "locked"] {
            if object.get(key) == Some(&Value::Bool(false)) {
                object.remove(key);
            }
        }
        if object.get("rot").and_then(Value::as_f64) == Some(0.0) {
            object.remove("rot");
        }
        for key in ["adj", "labels"] {
            if object
                .get(key)
                .and_then(Value::as_object)
                .is_some_and(Map::is_empty)
            {
                object.remove(key);
            }
        }
    }
    if kind == "conn"
        && object
            .get("waypoints")
            .and_then(Value::as_array)
            .is_some_and(Vec::is_empty)
    {
        object.remove("waypoints");
    }
    if object
        .get("style")
        .and_then(Value::as_object)
        .is_some_and(Map::is_empty)
    {
        object.remove("style");
    }
}

fn ordered_record(
    kind: &str,
    mut object: Map<String, Value>,
    keys: &[&str],
    omit_scene: bool,
) -> String {
    normalize_known(&mut object, kind, omit_scene);
    object.remove("k");
    let mut fields = vec![format!(
        "\"k\":{}",
        serde_json::to_string(kind).expect("string serializes")
    )];
    for key in keys {
        if let Some(value) = object.remove(*key) {
            fields.push(format!(
                "{}:{}",
                serde_json::to_string(key).expect("key serializes"),
                value
            ));
        }
    }
    for (key, value) in object {
        fields.push(format!(
            "{}:{}",
            serde_json::to_string(&key).expect("key serializes"),
            value
        ));
    }
    format!("{{{}}}", fields.join(","))
}

fn object<T: serde::Serialize>(value: &T) -> Map<String, Value> {
    serde_json::to_value(value)
        .expect("diagram value serializes")
        .as_object()
        .cloned()
        .unwrap_or_default()
}

/// Serialize in stable record and field order.
#[must_use]
pub fn serialize_doc_jsonl(doc: &DiagramDoc) -> String {
    let mut header = object(doc);
    for key in [
        "styles",
        "scenes",
        "elements",
        "connectors",
        "unknown_records",
        "unknownRecords",
    ] {
        header.remove(key);
    }
    let mut lines = vec![ordered_record(
        "doc",
        header,
        &["v", "id", "title", "libraries"],
        false,
    )];
    let mut styles: Vec<_> = doc.styles.iter().collect();
    styles.sort_by(|a, b| a.id.cmp(&b.id));
    for style in styles {
        lines.push(ordered_record(
            "style",
            object(style),
            &["id", "extends", "style"],
            false,
        ));
    }
    let mut scenes: Vec<_> = doc.scenes.iter().collect();
    scenes.sort_by(|a, b| (&a.order, &a.id).cmp(&(&b.order, &b.id)));
    for scene in scenes {
        lines.push(ordered_record(
            "scene",
            object(scene),
            &["id", "name", "kind", "order", "routing"],
            false,
        ));
    }
    let omit_scene = doc.scenes.len() == 1 && doc.scenes[0].id == "main";
    let mut elements: Vec<_> = doc.elements.iter().collect();
    elements.sort_by(|a, b| (&a.scene, &a.z, &a.id).cmp(&(&b.scene, &b.z, &b.id)));
    for el in elements {
        lines.push(ordered_record(
            "el",
            object(el),
            &[
                "id",
                "s",
                "shape",
                "x",
                "y",
                "w",
                "h",
                "rot",
                "flipX",
                "flipY",
                "z",
                "adj",
                "class",
                "style",
                "labels",
                "hidden",
                "locked",
                "name",
                "labelBounds",
                "textResize",
                "textPadding",
            ],
            omit_scene && el.scene.as_deref().is_none_or(|s| s == "main"),
        ));
    }
    let mut connectors: Vec<_> = doc.connectors.iter().collect();
    connectors.sort_by(|a, b| (&a.scene, &a.z, &a.id).cmp(&(&b.scene, &b.z, &b.id)));
    for conn in connectors {
        lines.push(ordered_record(
            "conn",
            object(conn),
            &[
                "id",
                "s",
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
                "z",
                "class",
                "style",
            ],
            omit_scene && conn.scene.as_deref().is_none_or(|s| s == "main"),
        ));
    }
    let mut unknown: Vec<_> = doc
        .unknown_records
        .iter()
        .map(|record| {
            (
                record.kind.clone(),
                ordered_record(
                    &record.kind,
                    record.data.clone().into_iter().collect(),
                    &[],
                    false,
                ),
            )
        })
        .collect();
    unknown.sort();
    lines.extend(unknown.into_iter().map(|(_, line)| line));
    lines.join("\n") + "\n"
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn jsonl_round_trip_is_stable_and_preserves_extensions() {
        let input = "{\"k\":\"doc\",\"v\":1,\"id\":\"d\",\"title\":\"Test\",\"libraries\":[],\"future\":{\"a\":1}}\n{\"k\":\"el\",\"id\":\"a\",\"shape\":\"rect\",\"x\":-0.0,\"y\":12.50,\"w\":10,\"h\":20,\"z\":\"a\",\"future\":{\"nested\":[1,2]}}\n{\"k\":\"future\",\"data\":{\"x\":1}}\n";
        let first = serialize_doc_jsonl(&parse_doc_jsonl(input).expect("parse"));
        let second = serialize_doc_jsonl(&parse_doc_jsonl(&first).expect("reparse"));
        assert_eq!(first, second);
        assert!(first.contains("\"x\":0,\"y\":12.5"));
        assert!(first.contains("\"nested\":[1,2]"));
        assert!(first.contains("\"k\":\"future\""));
        assert!(!first.contains("\"rot\""));
        assert!(!first.contains("\"s\":"));
    }
}
