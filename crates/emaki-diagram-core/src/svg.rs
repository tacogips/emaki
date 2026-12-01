//! Deterministic standalone SVG export for diagram scenes.
use std::fmt::Write;

use crate::{
    eval::{self, EvaluatedCmd},
    model::{DiagramDoc, VisualStyle},
    routing::{arrowhead_geometry, route_connector},
    shape::{PathFillMode, ShapeCatalog},
    spatial::WorldRect,
};

#[derive(Debug, Clone, PartialEq)]
pub struct SvgExportOptions {
    pub scene: Option<String>,
    pub padding: f64,
    pub background: Option<String>,
}
impl Default for SvgExportOptions {
    fn default() -> Self {
        Self {
            scene: None,
            padding: 16.0,
            background: None,
        }
    }
}

fn escape(value: &str) -> String {
    value
        .replace('&', "&amp;")
        .replace('<', "&lt;")
        .replace('>', "&gt;")
        .replace('"', "&quot;")
        .replace('\'', "&apos;")
}

fn path_data(cmds: &[EvaluatedCmd]) -> String {
    let mut out = String::new();
    for cmd in cmds {
        match *cmd {
            EvaluatedCmd::MoveTo(x, y) => {
                let _ = write!(out, "M{x} {y} ");
            }
            EvaluatedCmd::LineTo(x, y) => {
                let _ = write!(out, "L{x} {y} ");
            }
            EvaluatedCmd::QuadTo { cx, cy, x, y } => {
                let _ = write!(out, "Q{cx} {cy} {x} {y} ");
            }
            EvaluatedCmd::CubicTo {
                c1x,
                c1y,
                c2x,
                c2y,
                x,
                y,
            } => {
                let _ = write!(out, "C{c1x} {c1y} {c2x} {c2y} {x} {y} ");
            }
            EvaluatedCmd::ArcTo {
                rx,
                ry,
                sweep_rad,
                end_x,
                end_y,
                ..
            } => {
                let large = i32::from(sweep_rad.abs() > std::f64::consts::PI);
                let sweep = i32::from(sweep_rad >= 0.0);
                let _ = write!(
                    out,
                    "A{} {} 0 {large} {sweep} {end_x} {end_y} ",
                    rx.abs(),
                    ry.abs()
                );
            }
            EvaluatedCmd::Close => out.push_str("Z "),
        }
    }
    out
}

fn shade(fill: &str, mode: PathFillMode) -> String {
    let factor = match mode {
        PathFillMode::Lighten => 0.4,
        PathFillMode::LightenLess => 0.2,
        PathFillMode::Darken => -0.4,
        PathFillMode::DarkenLess => -0.2,
        _ => return fill.to_owned(),
    };
    let Some(hex) = fill
        .strip_prefix('#')
        .filter(|s| s.len() == 6 && s.is_ascii())
    else {
        return fill.to_owned();
    };
    let Ok(rgb) = u32::from_str_radix(hex, 16) else {
        return fill.to_owned();
    };
    let channel = |shift| {
        let c = f64::from((rgb >> shift) & 255_u32);
        if factor > 0.0 {
            (c + (255.0 - c) * factor).round() as u8
        } else {
            (c * (1.0 + factor)).round() as u8
        }
    };
    format!("#{:02x}{:02x}{:02x}", channel(16), channel(8), channel(0))
}

fn style_attrs(style: &VisualStyle, fill: &str, stroke: &str) -> String {
    let mut out = format!(" fill=\"{}\" stroke=\"{}\"", escape(fill), escape(stroke));
    if let Some(v) = style.stroke_width {
        let _ = write!(out, " stroke-width=\"{v}\"");
    }
    if let Some(v) = &style.stroke_cap {
        let _ = write!(out, " stroke-linecap=\"{}\"", escape(v));
    }
    if let Some(v) = &style.stroke_join {
        let _ = write!(out, " stroke-linejoin=\"{}\"", escape(v));
    }
    if let Some(v) = style.stroke_miter_limit {
        let _ = write!(out, " stroke-miterlimit=\"{v}\"");
    }
    if let Some(v) = &style.stroke_dash_array {
        let values = v
            .iter()
            .map(ToString::to_string)
            .collect::<Vec<_>>()
            .join(",");
        let _ = write!(out, " stroke-dasharray=\"{values}\"");
    }
    if let Some(v) = style.stroke_dash_offset {
        let _ = write!(out, " stroke-dashoffset=\"{v}\"");
    }
    if let Some(v) = style.opacity {
        let _ = write!(out, " opacity=\"{v}\"");
    }
    out
}

fn text_attrs(style: &VisualStyle) -> String {
    let mut out = format!(
        " fill=\"{}\" text-anchor=\"middle\" dominant-baseline=\"middle\"",
        escape(style.color.as_deref().unwrap_or("#000000"))
    );
    if let Some(v) = style.font_size {
        let _ = write!(out, " font-size=\"{v}\"");
    }
    if let Some(v) = &style.font_family {
        let _ = write!(out, " font-family=\"{}\"", escape(v));
    }
    out
}

fn include_bounds(bounds: &mut Option<WorldRect>, rect: Option<WorldRect>) {
    if let Some(rect) = rect {
        *bounds = Some(bounds.map_or(rect, |current| current.union(rect)));
    }
}

fn command_bounds(cmds: &[EvaluatedCmd], stroke_width: f64) -> Option<WorldRect> {
    let points: Vec<_> = eval::flatten_path(cmds)
        .into_iter()
        .flat_map(|(points, _)| points)
        .collect();
    WorldRect::from_points(&points).map(|rect| rect.expand(stroke_width.max(0.0) / 2.0))
}

/// Export a scene with stable paint order and escaped text and attribute values.
pub fn export_svg(doc: &DiagramDoc, catalog: &ShapeCatalog, opts: &SvgExportOptions) -> String {
    let scene = opts
        .scene
        .as_deref()
        .unwrap_or_else(|| doc.default_scene_id());
    let mut items = Vec::new();
    for (i, el) in doc.elements.iter().enumerate() {
        if !el.hidden
            && el
                .scene
                .as_deref()
                .unwrap_or_else(|| doc.default_scene_id())
                == scene
        {
            items.push((&el.z, &el.id, false, i));
        }
    }
    for (i, conn) in doc.connectors.iter().enumerate() {
        if conn
            .scene
            .as_deref()
            .unwrap_or_else(|| doc.default_scene_id())
            == scene
        {
            items.push((&conn.z, &conn.id, true, i));
        }
    }
    items.sort_by(|a, b| (a.0, a.1, a.2).cmp(&(b.0, b.1, b.2)));
    let obstacles: Vec<_> = doc
        .elements
        .iter()
        .filter(|el| {
            !el.hidden
                && el
                    .scene
                    .as_deref()
                    .unwrap_or_else(|| doc.default_scene_id())
                    == scene
        })
        .map(|el| eval::element_world_aabb(el, 0.0))
        .collect();
    let mut bounds: Option<WorldRect> = None;
    for &(_, _, connector, i) in &items {
        if connector {
            let conn = &doc.connectors[i];
            let route = route_connector(doc, catalog, conn, &obstacles);
            let style = doc.resolve_style(None, conn.class.as_deref(), conn.style.as_ref());
            let width = style.stroke_width.unwrap_or(1.0).max(0.0);
            include_bounds(
                &mut bounds,
                WorldRect::from_points(&route.points).map(|rect| rect.expand(width / 2.0)),
            );
            if let (Some(&start), Some(&end)) = (route.points.first(), route.points.last()) {
                for (kind, tip, dir) in [
                    (conn.heads.start, start, route.start_dir),
                    (conn.heads.end, end, route.end_dir),
                ] {
                    if let Some(head) = kind.and_then(|k| arrowhead_geometry(k, tip, dir, width)) {
                        include_bounds(&mut bounds, command_bounds(&head.cmds, width));
                    }
                }
            }
        } else {
            let el = &doc.elements[i];
            let def = catalog.get(&el.shape);
            let style = doc.resolve_style(
                def.and_then(|d| d.style_defaults.as_ref()),
                el.class.as_deref(),
                el.style.as_ref(),
            );
            let shape =
                def.map_or_else(|| eval::fallback_shape(el), |d| eval::evaluate_shape(d, el));
            for path in &shape.paths {
                let width = if path.stroke {
                    style.stroke_width.unwrap_or(1.0)
                } else {
                    0.0
                };
                include_bounds(&mut bounds, command_bounds(&path.cmds, width));
            }
        }
    }
    let rect = bounds
        .unwrap_or(WorldRect::from_xywh(0.0, 0.0, 0.0, 0.0))
        .expand(opts.padding.max(0.0));
    let mut out = format!(
        "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"{} {} {} {}\">",
        rect.min_x,
        rect.min_y,
        rect.width(),
        rect.height()
    );
    if let Some(background) = &opts.background {
        let _ = write!(
            out,
            "<rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\" fill=\"{}\"/>",
            rect.min_x,
            rect.min_y,
            rect.width(),
            rect.height(),
            escape(background)
        );
    }
    for (order, &(_, _, connector, i)) in items.iter().enumerate() {
        if connector {
            let conn = &doc.connectors[i];
            let route = route_connector(doc, catalog, conn, &obstacles);
            let style = doc.resolve_style(None, conn.class.as_deref(), conn.style.as_ref());
            let stroke = style.stroke.as_deref().unwrap_or("#000000");
            let mut d = String::new();
            for (index, &(x, y)) in route.points.iter().enumerate() {
                let _ = write!(d, "{}{x} {y} ", if index == 0 { 'M' } else { 'L' });
            }
            let _ = write!(
                out,
                "<path d=\"{d}\"{}/>",
                style_attrs(&style, "none", stroke)
            );
            if let (Some(&start), Some(&end)) = (route.points.first(), route.points.last()) {
                for (kind, tip, dir) in [
                    (conn.heads.start, start, route.start_dir),
                    (conn.heads.end, end, route.end_dir),
                ] {
                    if let Some(geometry) = kind.and_then(|k| {
                        arrowhead_geometry(k, tip, dir, style.stroke_width.unwrap_or(1.0))
                    }) {
                        let fill = if geometry.filled { stroke } else { "none" };
                        let _ = write!(
                            out,
                            "<path d=\"{}\"{}/>",
                            path_data(&geometry.cmds),
                            style_attrs(&style, fill, stroke)
                        );
                    }
                }
            }
            if let Some(label) = &conn.label {
                let (x, y) = route.label_pos;
                let _ = write!(
                    out,
                    "<text x=\"{x}\" y=\"{y}\"{}>{}</text>",
                    text_attrs(&style),
                    escape(label)
                );
            }
        } else {
            let el = &doc.elements[i];
            let def = catalog.get(&el.shape);
            let shape =
                def.map_or_else(|| eval::fallback_shape(el), |d| eval::evaluate_shape(d, el));
            let style = doc.resolve_style(
                def.and_then(|d| d.style_defaults.as_ref()),
                el.class.as_deref(),
                el.style.as_ref(),
            );
            for path in &shape.paths {
                let fill = if path.fill == PathFillMode::None {
                    "none".to_owned()
                } else {
                    shade(style.fill.as_deref().unwrap_or("#ffffff"), path.fill)
                };
                let stroke = if path.stroke {
                    style.stroke.as_deref().unwrap_or("#000000")
                } else {
                    "none"
                };
                let dash = if shape.missing_shape && style.stroke_dash_array.is_none() {
                    " stroke-dasharray=\"4,4\""
                } else {
                    ""
                };
                let _ = write!(
                    out,
                    "<path d=\"{}\"{}{dash}/>",
                    path_data(&path.cmds),
                    style_attrs(&style, &fill, stroke)
                );
            }
            for (slot_index, slot) in shape.text_rects.iter().enumerate() {
                if let Some(label) = el.labels.get(&slot.slot) {
                    let clip = format!("clip-{order}-{slot_index}");
                    let r = slot.aabb;
                    let _ = write!(
                        out,
                        "<clipPath id=\"{clip}\"><rect x=\"{}\" y=\"{}\" width=\"{}\" height=\"{}\"/></clipPath><text x=\"{}\" y=\"{}\" clip-path=\"url(#{clip})\"{}>{}</text>",
                        r.min_x,
                        r.min_y,
                        r.width(),
                        r.height(),
                        slot.center_x,
                        slot.center_y,
                        text_attrs(&style),
                        escape(label)
                    );
                }
            }
        }
    }
    out.push_str("</svg>");
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn svg_is_deterministic_and_escapes_clipped_labels() {
        let catalog = ShapeCatalog::from_jsonl_str(r#"{"k":"shape","v":1,"id":"s","name":"s","defaultSize":[100,100],"textRect":{"l":0,"t":0,"r":"w","b":"h"},"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":"w","y":"h"}]}]}"#).unwrap();
        let mut doc = DiagramDoc::new("d", "D");
        doc.elements.push(serde_json::from_str(r#"{"id":"e","shape":"s","x":0,"y":0,"w":100,"h":100,"z":"a","labels":{"main":"<&>\"'"}}"#).unwrap());
        let svg = export_svg(&doc, &catalog, &SvgExportOptions::default());
        assert_eq!(
            svg,
            export_svg(&doc, &catalog, &SvgExportOptions::default())
        );
        assert!(svg.starts_with("<svg xmlns=\"http://www.w3.org/2000/svg\""));
        assert!(svg.contains("<clipPath"));
        assert!(svg.contains("&lt;&amp;&gt;&quot;&apos;"));
    }
    #[test]
    fn svg_viewbox_uses_shape_and_arrowhead_geometry() {
        let catalog = ShapeCatalog::from_jsonl_str(r#"{"k":"shape","v":1,"id":"s","name":"s","defaultSize":[100,100],"pathLst":[{"w":100,"h":100,"stroke":false,"cmds":[{"op":"moveTo","x":20,"y":30},{"op":"lnTo","x":40,"y":50}]}]}"#).unwrap();
        let mut doc = DiagramDoc::new("d", "D");
        doc.elements.push(
            serde_json::from_str(r#"{"id":"e","shape":"s","x":0,"y":0,"w":100,"h":100,"z":"a"}"#)
                .unwrap(),
        );
        let opts = SvgExportOptions {
            padding: 0.0,
            ..Default::default()
        };
        assert!(export_svg(&doc, &catalog, &opts).contains("viewBox=\"20 30 20 20\""));
        doc.elements.clear();
        doc.connectors.push(serde_json::from_str(r#"{"id":"c","from":{"pt":[0,0]},"to":{"pt":[100,0]},"heads":{"end":"bar"},"style":{"strokeWidth":2},"z":"a"}"#).unwrap());
        let svg = export_svg(&doc, &catalog, &opts);
        let route = route_connector(&doc, &catalog, &doc.connectors[0], &[]);
        let head = arrowhead_geometry(
            doc.connectors[0].heads.end.unwrap(),
            *route.points.last().unwrap(),
            route.end_dir,
            2.0,
        )
        .unwrap();
        let head_bounds = command_bounds(&head.cmds, 2.0).unwrap();
        assert!(head_bounds.height() > 2.0);
        let expected = WorldRect::from_points(&route.points)
            .unwrap()
            .expand(1.0)
            .union(head_bounds);
        assert!(svg.contains(&format!(
            "viewBox=\"{} {} {} {}\"",
            expected.min_x,
            expected.min_y,
            expected.width(),
            expected.height()
        )));
    }
}
