//! Diagram document data and its shared JSON wire types.

use std::collections::{BTreeMap, BTreeSet};

use serde::{Deserialize, Deserializer, Serialize};

use crate::shape::ExtraMap;

/// Style properties omitted here inherit from the preceding style layer.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VisualStyle {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fill: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stroke: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stroke_width: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stroke_cap: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stroke_join: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stroke_miter_limit: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stroke_dash_array: Option<Vec<f64>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stroke_dash_offset: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dash: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub corner_radius: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub opacity: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub font_size: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub font_family: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub font_weight: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub font_style: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub line_height: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub letter_spacing: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_align: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_decoration: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub vertical_align: Option<String>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

impl VisualStyle {
    fn overlay(&mut self, other: &Self) {
        macro_rules! apply {
            ($($field:ident),* $(,)?) => { $(if other.$field.is_some() { self.$field = other.$field.clone(); })* };
        }
        apply!(
            fill,
            stroke,
            stroke_width,
            stroke_cap,
            stroke_join,
            stroke_miter_limit,
            stroke_dash_array,
            stroke_dash_offset,
            dash,
            corner_radius,
            opacity,
            color,
            font_size,
            font_family,
            font_weight,
            font_style,
            line_height,
            letter_spacing,
            text_align,
            text_decoration,
            vertical_align
        );
        self.extra.extend(other.extra.clone());
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StyleClass {
    pub id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub extends: Option<String>,
    pub style: VisualStyle,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum RoutingKind {
    #[default]
    Straight,
    Orthogonal,
    Manual,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum RoutingAxis {
    #[default]
    Auto,
    Horizontal,
    Vertical,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ArrowheadKind {
    #[default]
    None,
    Arrow,
    Triangle,
    Dot,
    Open,
    Diamond,
    DiamondOpen,
    Circle,
    Bar,
    CrowFoot,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Arrowheads {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start: Option<ArrowheadKind>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub end: Option<ArrowheadKind>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SceneRouting {
    pub routing: RoutingKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub avoid: Option<bool>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Scene {
    pub id: String,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub order: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub routing: Option<SceneRouting>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Element {
    pub id: String,
    #[serde(rename = "s", default, skip_serializing_if = "Option::is_none")]
    pub scene: Option<String>,
    pub shape: String,
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
    #[serde(default)]
    pub rot: f64,
    #[serde(default)]
    pub flip_x: bool,
    #[serde(default)]
    pub flip_y: bool,
    pub z: String,
    #[serde(default)]
    pub adj: BTreeMap<String, i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub class: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub style: Option<VisualStyle>,
    #[serde(default)]
    pub labels: BTreeMap<String, String>,
    #[serde(default)]
    pub hidden: bool,
    #[serde(default)]
    pub locked: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label_bounds: Option<[f64; 4]>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_resize: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_padding: Option<f64>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
#[serde(untagged)]
pub enum ConnectorEndpoint {
    Attached {
        el: String,
        port: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pos: Option<f64>,
        #[serde(flatten)]
        extra: ExtraMap,
    },
    Free {
        pt: [f64; 2],
        #[serde(flatten)]
        extra: ExtraMap,
    },
}

impl<'de> Deserialize<'de> for ConnectorEndpoint {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        use serde::de::Error;
        let mut fields = BTreeMap::<String, serde_json::Value>::deserialize(deserializer)?;
        let pt = fields.remove("pt");
        let el = fields.remove("el");
        let port = fields.remove("port");
        let pos = fields.remove("pos");
        if let Some(pt) = pt {
            if el.is_some() || port.is_some() || pos.is_some() {
                return Err(D::Error::custom(
                    "free endpoint cannot contain attachment fields",
                ));
            }
            Ok(Self::Free {
                pt: serde_json::from_value(pt).map_err(D::Error::custom)?,
                extra: fields,
            })
        } else {
            let el = el.ok_or_else(|| D::Error::missing_field("el"))?;
            let port = port.ok_or_else(|| D::Error::missing_field("port"))?;
            Ok(Self::Attached {
                el: serde_json::from_value(el).map_err(D::Error::custom)?,
                port: serde_json::from_value(port).map_err(D::Error::custom)?,
                pos: pos
                    .map(serde_json::from_value)
                    .transpose()
                    .map_err(D::Error::custom)?
                    .flatten(),
                extra: fields,
            })
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Connector {
    pub id: String,
    #[serde(rename = "s", default, skip_serializing_if = "Option::is_none")]
    pub scene: Option<String>,
    pub from: ConnectorEndpoint,
    pub to: ConnectorEndpoint,
    #[serde(default)]
    pub routing: RoutingKind,
    #[serde(default)]
    pub axis: RoutingAxis,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bend: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lane: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub avoid: Option<bool>,
    #[serde(default)]
    pub waypoints: Vec<[f64; 2]>,
    #[serde(default)]
    pub heads: Arrowheads,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label_pos: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label_offset: Option<[f64; 2]>,
    pub z: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub class: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub style: Option<VisualStyle>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct UnknownRecord {
    pub kind: String,
    pub data: ExtraMap,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct DiagramDoc {
    pub v: u32,
    pub id: String,
    pub title: String,
    #[serde(default)]
    pub libraries: Vec<String>,
    #[serde(default)]
    pub styles: Vec<StyleClass>,
    #[serde(default)]
    pub scenes: Vec<Scene>,
    #[serde(default)]
    pub elements: Vec<Element>,
    #[serde(default)]
    pub connectors: Vec<Connector>,
    #[serde(default)]
    pub unknown_records: Vec<UnknownRecord>,
    #[serde(flatten)]
    pub extra: ExtraMap,
}

impl DiagramDoc {
    pub fn new(id: impl Into<String>, title: impl Into<String>) -> Self {
        Self {
            v: 1,
            id: id.into(),
            title: title.into(),
            libraries: Vec::new(),
            styles: Vec::new(),
            scenes: vec![Scene {
                id: "main".into(),
                name: "Main".into(),
                kind: None,
                order: None,
                routing: None,
                extra: ExtraMap::new(),
            }],
            elements: Vec::new(),
            connectors: Vec::new(),
            unknown_records: Vec::new(),
            extra: ExtraMap::new(),
        }
    }

    pub fn default_scene_id(&self) -> &str {
        self.scenes
            .first()
            .map_or("main", |scene| scene.id.as_str())
    }

    pub fn resolve_style(
        &self,
        shape_defaults: Option<&VisualStyle>,
        class: Option<&str>,
        inline: Option<&VisualStyle>,
    ) -> VisualStyle {
        let mut result = shape_defaults.cloned().unwrap_or_default();
        let mut chain = Vec::new();
        let mut seen = BTreeSet::new();
        let mut current = class;
        while let Some(id) = current {
            if !seen.insert(id) {
                break;
            }
            let Some(style) = self.styles.iter().find(|style| style.id == id) else {
                break;
            };
            chain.push(&style.style);
            current = style.extends.as_deref();
        }
        for style in chain.into_iter().rev() {
            result.overlay(style);
        }
        if let Some(style) = inline {
            result.overlay(style);
        }
        result
    }
}

pub fn quantize_pos(pos: f64) -> Result<u32, String> {
    if !pos.is_finite() || !(0.0..=1.0).contains(&pos) {
        return Err("position must be finite and in [0, 1]".into());
    }
    Ok((pos * 10_000.0).round() as u32)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn model_endpoint_rejects_mixed_and_preserves_extra() {
        assert!(
            serde_json::from_value::<ConnectorEndpoint>(json!({"pt":[1,2],"el":"a","port":"p"}))
                .is_err()
        );
        let value = json!({"el":"a","port":"p","pos":0.5,"future":{"x":2}});
        let endpoint: ConnectorEndpoint = serde_json::from_value(value.clone()).unwrap();
        assert_eq!(serde_json::to_value(endpoint).unwrap(), value);
    }

    #[test]
    fn model_style_inheritance_and_cycle() {
        let mut doc = DiagramDoc::new("d", "title");
        let parent = StyleClass {
            id: "parent".into(),
            extends: Some("child".into()),
            style: VisualStyle {
                fill: Some("red".into()),
                ..Default::default()
            },
            extra: ExtraMap::new(),
        };
        let child = StyleClass {
            id: "child".into(),
            extends: Some("parent".into()),
            style: VisualStyle {
                stroke: Some("blue".into()),
                ..Default::default()
            },
            extra: ExtraMap::new(),
        };
        doc.styles = vec![parent, child];
        let result = doc.resolve_style(
            None,
            Some("child"),
            Some(&VisualStyle {
                fill: Some("green".into()),
                ..Default::default()
            }),
        );
        assert_eq!(result.fill.as_deref(), Some("green"));
        assert_eq!(result.stroke.as_deref(), Some("blue"));
    }

    #[test]
    fn model_quantize_rejects_invalid_positions() {
        assert_eq!(quantize_pos(0.12345), Ok(1235));
        assert!(quantize_pos(f64::NAN).is_err());
        assert!(quantize_pos(-0.1).is_err());
        assert!(quantize_pos(1.1).is_err());
    }
}
