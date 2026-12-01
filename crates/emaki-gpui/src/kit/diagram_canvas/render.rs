//! Headless geometry and overlay state for the diagram canvas renderer.

use std::collections::BTreeSet;

use emaki_diagram_core::{
    model::{Element, RoutingKind},
    shape::PathFillMode,
    spatial::WorldRect,
};
use gpui::{Hsla, Rgba};

pub const HANDLE_RADIUS_PX: f32 = 4.5;
pub const ROTATE_HANDLE_OFFSET_PX: f32 = 24.0;

#[derive(Debug, Clone)]
pub struct PreviewElement {
    pub id: Option<String>,
    pub element: Element,
}

#[derive(Debug, Clone)]
pub struct PreviewConnector {
    pub from: (f64, f64),
    pub to: (f64, f64),
    pub routing: RoutingKind,
}

#[derive(Debug, Clone, Default)]
pub struct RenderOverlayState {
    pub selected_ids: BTreeSet<String>,
    pub hovered_port: Option<(String, String)>,
    pub show_ports_for: Option<String>,
    pub marquee_world: Option<WorldRect>,
    pub preview_elements: Vec<PreviewElement>,
    pub preview_connector: Option<PreviewConnector>,
    pub editing_label: Option<(String, String)>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ResizeHandle {
    Nw,
    N,
    Ne,
    E,
    Se,
    S,
    Sw,
    W,
}

#[derive(Debug, Clone, PartialEq)]
pub struct SelectionHandles {
    pub resize: [(ResizeHandle, (f64, f64)); 8],
    pub rotate: (f64, f64),
}

/// Positions the handles in world space, using the same rotated box for input and paint.
pub fn selection_handles_world(el: &Element, zoom: f64) -> SelectionHandles {
    let (sin, cos) = el.rot.to_radians().sin_cos();
    let center = (el.x + el.w / 2.0, el.y + el.h / 2.0);
    let transform = |x: f64, y: f64| (center.0 + x * cos - y * sin, center.1 + x * sin + y * cos);
    let (x, y) = (el.w / 2.0, el.h / 2.0);
    let offset = f64::from(ROTATE_HANDLE_OFFSET_PX) / zoom.max(f64::EPSILON);
    SelectionHandles {
        resize: [
            (ResizeHandle::Nw, transform(-x, -y)),
            (ResizeHandle::N, transform(0.0, -y)),
            (ResizeHandle::Ne, transform(x, -y)),
            (ResizeHandle::E, transform(x, 0.0)),
            (ResizeHandle::Se, transform(x, y)),
            (ResizeHandle::S, transform(0.0, y)),
            (ResizeHandle::Sw, transform(-x, y)),
            (ResizeHandle::W, transform(-x, 0.0)),
        ],
        rotate: transform(0.0, -y - offset),
    }
}

/// Parses RGB or RGBA hexadecimal colors, multiplying alpha by opacity.
pub fn parse_hex_color(hex: &str, opacity: f32) -> Option<Hsla> {
    let hex = hex.strip_prefix('#')?;
    let expanded = match hex.len() {
        3 | 4 => hex.chars().flat_map(|c| [c, c]).collect::<String>(),
        6 | 8 => hex.to_owned(),
        _ => return None,
    };
    if !expanded.is_ascii() {
        return None;
    }
    let byte = |i| u8::from_str_radix(expanded.get(i..i + 2)?, 16).ok();
    let alpha = if expanded.len() == 8 { byte(6)? } else { 255 };
    Some(Hsla::from(Rgba {
        r: f32::from(byte(0)?) / 255.0,
        g: f32::from(byte(2)?) / 255.0,
        b: f32::from(byte(4)?) / 255.0,
        a: f32::from(alpha) / 255.0 * opacity.clamp(0.0, 1.0),
    }))
}

pub fn shade_fill_color(mut base: Hsla, mode: PathFillMode) -> Option<Hsla> {
    base.l = match mode {
        PathFillMode::None => return None,
        PathFillMode::Norm => base.l,
        PathFillMode::Lighten => base.l + (1.0 - base.l) * 0.4,
        PathFillMode::LightenLess => base.l + (1.0 - base.l) * 0.2,
        PathFillMode::Darken => base.l * 0.6,
        PathFillMode::DarkenLess => base.l * 0.8,
    };
    Some(base)
}

/// Paints the visible portion of a diagram in the canvas clip.
#[allow(clippy::too_many_arguments)] // The public adapter receives the independent canvas inputs.
pub fn paint_diagram(
    bounds: gpui::Bounds<gpui::Pixels>,
    doc: &emaki_diagram_core::model::DiagramDoc,
    scene_id: &str,
    catalog: &emaki_diagram_core::shape::ShapeCatalog,
    spatial: &emaki_diagram_core::spatial::SpatialIndex,
    camera: &emaki_diagram_core::camera::DiagramCamera,
    overlay: &RenderOverlayState,
    window: &mut gpui::Window,
    cx: &mut gpui::App,
) {
    use emaki_diagram_core::{eval, routing};
    use gpui::{ContentMask, PathBuilder, fill, point, px, size};

    let zoom = camera.zoom_f64();
    let project = |x: f64, y: f64| {
        let (x, y) = camera.world_to_screen_f64(x, y);
        point(
            bounds.origin.x + px(x as f32),
            bounds.origin.y + px(y as f32),
        )
    };
    let (left, top, right, bottom) = camera.visible_world_rect(
        f32::from(bounds.size.width) as f64,
        f32::from(bounds.size.height) as f64,
    );
    let visible = spatial.query_rect(WorldRect::from_xywh(left, top, right - left, bottom - top));
    window.with_content_mask(Some(ContentMask { bounds }), |window| {
        let mut step = 20.0;
        while step * zoom < 8.0 {
            step *= 2.0;
        }
        let mut x = (left / step).ceil() * step;
        while x <= right {
            let mut y = (top / step).ceil() * step;
            while y <= bottom {
                window.paint_quad(fill(
                    gpui::Bounds {
                        origin: project(x, y),
                        size: size(px(1.0), px(1.0)),
                    },
                    gpui::hsla(0.0, 0.0, 0.5, 0.35),
                ));
                y += step;
            }
            x += step;
        }
        let mut items = Vec::new();
        for element in &doc.elements {
            if !element.hidden
                && element.scene.as_deref().unwrap_or(doc.default_scene_id()) == scene_id
                && visible.contains(&element.id)
            {
                items.push((element.z.as_str(), element.id.as_str(), Some(element), None));
            }
        }
        for connector in &doc.connectors {
            if connector.scene.as_deref().unwrap_or(doc.default_scene_id()) == scene_id
                && visible.contains(&connector.id)
            {
                items.push((
                    connector.z.as_str(),
                    connector.id.as_str(),
                    None,
                    Some(connector),
                ));
            }
        }
        items.sort_by(|a, b| (a.0, a.1).cmp(&(b.0, b.1)));
        for (_, _, element, connector) in items {
            if let Some(element) = element {
                let def = catalog.get(&element.shape);
                let shape = def.map_or_else(
                    || eval::fallback_shape(element),
                    |def| eval::evaluate_shape(def, element),
                );
                let style = doc.resolve_style(
                    def.and_then(|d| d.style_defaults.as_ref()),
                    element.class.as_deref(),
                    element.style.as_ref(),
                );
                let opacity = style.opacity.unwrap_or(1.0) as f32;
                let fill_color = style
                    .fill
                    .as_deref()
                    .and_then(|c| parse_hex_color(c, opacity));
                let stroke_color = style
                    .stroke
                    .as_deref()
                    .and_then(|c| parse_hex_color(c, opacity))
                    .unwrap_or(gpui::hsla(0.0, 0.0, 0.15, opacity));
                for path in &shape.paths {
                    let draw =
                        |builder: PathBuilder| build_path(builder, &path.cmds, &project, zoom);
                    if let Some(color) = fill_color.and_then(|c| shade_fill_color(c, path.fill))
                        && let Some(path) = draw(shape_fill())
                    {
                        window.paint_path(path, color);
                    }
                    if path.stroke {
                        let cap = match style.stroke_cap.as_deref() {
                            Some("round") => gpui::LineCap::Round,
                            Some("square") => gpui::LineCap::Square,
                            _ => gpui::LineCap::Butt,
                        };
                        let join = match style.stroke_join.as_deref() {
                            Some("round") => gpui::LineJoin::Round,
                            Some("bevel") => gpui::LineJoin::Bevel,
                            _ => gpui::LineJoin::Miter,
                        };
                        let mut builder = PathBuilder::stroke(px(
                            (style.stroke_width.unwrap_or(1.0) * zoom) as f32,
                        ))
                        .with_style(gpui::PathStyle::Stroke(gpui::StrokeOptions {
                            line_width: (style.stroke_width.unwrap_or(1.0) * zoom) as f32,
                            line_cap: cap,
                            line_join: join,
                            miter_limit: style.stroke_miter_limit.unwrap_or(4.0) as f32,
                        }));
                        let preset = style.dash.as_ref().and_then(|v| v.as_str());
                        let dash =
                            style
                                .stroke_dash_array
                                .clone()
                                .unwrap_or_else(|| match preset {
                                    Some("dashed") => vec![6.0, 4.0],
                                    Some("dotted") => vec![1.0, 3.0],
                                    _ if shape.missing_shape => vec![6.0, 4.0],
                                    _ => Vec::new(),
                                });
                        if !dash.is_empty() && dash.iter().all(|d| d.is_finite() && *d > 0.0) {
                            builder = builder.dash_array(
                                &dash
                                    .iter()
                                    .map(|d| px((*d * zoom) as f32))
                                    .collect::<Vec<_>>(),
                            );
                        }
                        if let Some(path) = draw(builder) {
                            window.paint_path(path, stroke_color);
                        }
                    }
                }
                for rect in &shape.text_rects {
                    let draft = overlay
                        .editing_label
                        .as_ref()
                        .filter(|(id, _)| id == &element.id)
                        .map(|(_, text)| text);
                    if let Some(text) = draft.or_else(|| element.labels.get(&rect.slot)) {
                        let a = project(rect.aabb.min_x, rect.aabb.min_y);
                        let b = project(rect.aabb.max_x, rect.aabb.max_y);
                        paint_label(
                            text,
                            gpui::Bounds::from_corners(a, b),
                            (style.font_size.unwrap_or(14.0) * zoom) as f32,
                            bounds,
                            window,
                            cx,
                        );
                    }
                }
                if shape.missing_shape {
                    let a = project(element.x, element.y);
                    let b = project(element.x + element.w, element.y + element.h);
                    paint_label(
                        &element.shape,
                        gpui::Bounds::from_corners(a, b),
                        (12.0 * zoom) as f32,
                        bounds,
                        window,
                        cx,
                    );
                }
                if overlay.selected_ids.contains(&element.id) {
                    let corners = selection_handles_world(element, zoom);
                    let mut outline = PathBuilder::stroke(px(1.0));
                    for (index, handle) in [0, 2, 4, 6].into_iter().enumerate() {
                        let (x, y) = corners.resize[handle].1;
                        if index == 0 {
                            outline.move_to(project(x, y));
                        } else {
                            outline.line_to(project(x, y));
                        }
                    }
                    outline.close();
                    if let Ok(path) = outline.build() {
                        window.paint_path(path, gpui::hsla(0.6, 0.8, 0.5, 1.0));
                    }
                    if overlay.selected_ids.len() == 1 {
                        for handle in &shape.handles {
                            let p = project(handle.world_x, handle.world_y);
                            let mut diamond = nonzero_fill();
                            diamond.move_to(point(p.x, p.y - px(5.0)));
                            diamond.line_to(point(p.x + px(5.0), p.y));
                            diamond.line_to(point(p.x, p.y + px(5.0)));
                            diamond.line_to(point(p.x - px(5.0), p.y));
                            diamond.close();
                            if let Ok(path) = diamond.build() {
                                window.paint_path(path, gpui::hsla(0.1, 0.9, 0.5, 1.0));
                            }
                        }
                    }
                    let handles = selection_handles_world(element, zoom);
                    for (_, (x, y)) in handles
                        .resize
                        .into_iter()
                        .chain(std::iter::once((ResizeHandle::N, handles.rotate)))
                    {
                        let p = project(x, y);
                        window.paint_quad(fill(
                            gpui::Bounds {
                                origin: point(
                                    p.x - px(HANDLE_RADIUS_PX),
                                    p.y - px(HANDLE_RADIUS_PX),
                                ),
                                size: size(px(HANDLE_RADIUS_PX * 2.0), px(HANDLE_RADIUS_PX * 2.0)),
                            },
                            gpui::hsla(0.6, 0.8, 0.5, 1.0),
                        ));
                    }
                }
            }
            if let Some(element) = element
                && (overlay.show_ports_for.as_deref() == Some(element.id.as_str())
                    || overlay
                        .hovered_port
                        .as_ref()
                        .is_some_and(|(id, _)| id == &element.id))
                && let Some(def) = catalog.get(&element.shape)
            {
                for port in eval::evaluate_shape(def, element).ports {
                    let hovered = overlay
                        .hovered_port
                        .as_ref()
                        .is_some_and(|(id, port_id)| id == &element.id && port_id == &port.id);
                    if !hovered && overlay.show_ports_for.as_deref() != Some(element.id.as_str()) {
                        continue;
                    }
                    let p = project(port.world_x, port.world_y);
                    let mut ring = PathBuilder::stroke(px(2.0));
                    for index in 0..=16 {
                        let angle = std::f32::consts::TAU * index as f32 / 16.0;
                        let q = point(p.x + px(angle.cos() * 5.0), p.y + px(angle.sin() * 5.0));
                        if index == 0 {
                            ring.move_to(q);
                        } else {
                            ring.line_to(q);
                        }
                    }
                    if let Ok(path) = ring.build() {
                        let color = if hovered {
                            gpui::hsla(0.1, 0.9, 0.5, 1.0)
                        } else {
                            gpui::hsla(0.6, 0.8, 0.5, 1.0)
                        };
                        window.paint_path(path, color);
                    }
                }
            }
            if let Some(connector) = connector {
                let routed = routing::route_connector(doc, catalog, connector, &[]);
                let style =
                    doc.resolve_style(None, connector.class.as_deref(), connector.style.as_ref());
                let stroke_width = style.stroke_width.unwrap_or(1.0);
                let color = style
                    .stroke
                    .as_deref()
                    .and_then(|c| parse_hex_color(c, style.opacity.unwrap_or(1.0) as f32))
                    .unwrap_or(gpui::hsla(0.0, 0.0, 0.15, 1.0));
                let mut path = PathBuilder::stroke(px((stroke_width * zoom) as f32));
                if let Some(&(x, y)) = routed.points.first() {
                    path.move_to(project(x, y));
                    for &(x, y) in &routed.points[1..] {
                        path.line_to(project(x, y));
                    }
                    if let Ok(path) = path.build() {
                        window.paint_path(path, color);
                    }
                }
                if let Some(label) = &connector.label {
                    let p = project(routed.label_pos.0, routed.label_pos.1);
                    let label_bounds = gpui::Bounds {
                        origin: point(p.x - px(100.0), p.y - px(12.0)),
                        size: size(px(200.0), px(24.0)),
                    };
                    paint_label(
                        label,
                        label_bounds,
                        (style.font_size.unwrap_or(14.0) * zoom) as f32,
                        bounds,
                        window,
                        cx,
                    );
                }
                for (kind, tip, direction) in [
                    (
                        connector.heads.start,
                        routed.points.first().copied(),
                        routed.start_dir,
                    ),
                    (
                        connector.heads.end,
                        routed.points.last().copied(),
                        routed.end_dir,
                    ),
                ] {
                    if let (Some(kind), Some(tip)) = (kind, tip)
                        && let Some(head) =
                            routing::arrowhead_geometry(kind, tip, direction, stroke_width)
                    {
                        let path = if head.filled {
                            nonzero_fill()
                        } else {
                            PathBuilder::stroke(px((stroke_width * zoom) as f32))
                        };
                        if let Some(path) = build_path(path, &head.cmds, &project, zoom) {
                            window.paint_path(path, color);
                        }
                    }
                }
            }
        }
        for preview in &overlay.preview_elements {
            let element = &preview.element;
            let shape = catalog.get(&element.shape).map_or_else(
                || eval::fallback_shape(element),
                |def| eval::evaluate_shape(def, element),
            );
            for path in &shape.paths {
                let draw = |builder: PathBuilder| build_path(builder, &path.cmds, &project, zoom);
                if path.fill != PathFillMode::None
                    && let Some(path) = draw(shape_fill())
                {
                    window.paint_path(path, gpui::hsla(0.6, 0.8, 0.5, 0.2));
                }
                if path.stroke
                    && let Some(path) = draw(PathBuilder::stroke(px(1.0)))
                {
                    window.paint_path(path, gpui::hsla(0.6, 0.8, 0.5, 0.7));
                }
            }
        }
        if let Some(rect) = overlay.marquee_world {
            let a = project(rect.min_x, rect.min_y);
            let b = project(rect.max_x, rect.max_y);
            let mut path = PathBuilder::stroke(px(1.0)).dash_array(&[px(4.0), px(3.0)]);
            path.move_to(a);
            path.line_to(point(b.x, a.y));
            path.line_to(b);
            path.line_to(point(a.x, b.y));
            path.close();
            if let Ok(path) = path.build() {
                window.paint_path(path, gpui::hsla(0.6, 0.8, 0.5, 1.0));
            }
        }
        if let Some(preview) = &overlay.preview_connector {
            let mut path = PathBuilder::stroke(px(1.0)).dash_array(&[px(4.0), px(3.0)]);
            path.move_to(project(preview.from.0, preview.from.1));
            if preview.routing == RoutingKind::Orthogonal {
                path.line_to(project(preview.to.0, preview.from.1));
            }
            path.line_to(project(preview.to.0, preview.to.1));
            if let Ok(path) = path.build() {
                window.paint_path(path, gpui::hsla(0.6, 0.8, 0.5, 1.0));
            }
        }
    });
}

fn shape_fill_options() -> gpui::FillOptions {
    gpui::FillOptions {
        fill_rule: gpui::FillRule::EvenOdd,
    }
}

fn overlay_fill_options() -> gpui::FillOptions {
    gpui::FillOptions {
        fill_rule: gpui::FillRule::NonZero,
    }
}

fn shape_fill() -> gpui::PathBuilder {
    gpui::PathBuilder::fill().with_style(gpui::PathStyle::Fill(shape_fill_options()))
}

fn nonzero_fill() -> gpui::PathBuilder {
    gpui::PathBuilder::fill().with_style(gpui::PathStyle::Fill(overlay_fill_options()))
}

fn build_path(
    mut builder: gpui::PathBuilder,
    commands: &[emaki_diagram_core::eval::EvaluatedCmd],
    project: &impl Fn(f64, f64) -> gpui::Point<gpui::Pixels>,
    zoom: f64,
) -> Option<gpui::Path> {
    use emaki_diagram_core::eval::EvaluatedCmd;
    use gpui::{point, px};
    for command in commands {
        match *command {
            EvaluatedCmd::MoveTo(x, y) => builder.move_to(project(x, y)),
            EvaluatedCmd::LineTo(x, y) => builder.line_to(project(x, y)),
            EvaluatedCmd::QuadTo { cx, cy, x, y } => {
                builder.curve_to(project(x, y), project(cx, cy))
            }
            EvaluatedCmd::CubicTo {
                c1x,
                c1y,
                c2x,
                c2y,
                x,
                y,
            } => builder.cubic_bezier_to(project(x, y), project(c1x, c1y), project(c2x, c2y)),
            EvaluatedCmd::ArcTo {
                rx,
                ry,
                start_rad,
                sweep_rad,
                center_x,
                center_y,
                ..
            } => {
                if ![rx, ry, start_rad, sweep_rad, center_x, center_y, zoom]
                    .iter()
                    .all(|v| v.is_finite())
                    || rx <= 0.0
                    || ry <= 0.0
                    || zoom <= 0.0
                {
                    continue;
                }
                let segments =
                    ((sweep_rad.abs() / std::f64::consts::PI).ceil() as usize).clamp(1, 4096);
                let delta = sweep_rad / segments as f64;
                for segment in 1..=segments {
                    let angle = start_rad + delta * segment as f64;
                    let end = project(center_x + rx * angle.cos(), center_y + ry * angle.sin());
                    builder.arc_to(
                        point(px((rx * zoom) as f32), px((ry * zoom) as f32)),
                        px(0.0),
                        false,
                        delta > 0.0,
                        end,
                    );
                }
            }
            EvaluatedCmd::Close => builder.close(),
        }
    }
    builder.build().ok()
}

fn paint_label(
    text: &str,
    bounds: gpui::Bounds<gpui::Pixels>,
    font_size: f32,
    canvas_bounds: gpui::Bounds<gpui::Pixels>,
    window: &mut gpui::Window,
    cx: &mut gpui::App,
) {
    use gpui::{ContentMask, TextAlign, TextRun, point, px};
    let font_size = px(font_size.max(1.0));
    let run = TextRun {
        len: text.len(),
        font: window.text_style().font(),
        color: gpui::hsla(0.0, 0.0, 0.15, 1.0),
        background_color: None,
        underline: None,
        strikethrough: None,
    };
    let Ok(lines) = window.text_system().shape_text(
        text.to_owned().into(),
        font_size,
        &[run],
        Some(bounds.size.width),
        None,
    ) else {
        return;
    };
    let line_height = font_size * 1.2;
    let mut y = bounds.origin.y + (bounds.size.height - line_height * lines.len() as f32) / 2.0;
    window.with_content_mask(
        Some(ContentMask {
            bounds: bounds.intersect(&canvas_bounds),
        }),
        |window| {
            for line in &lines {
                let _ = line.paint(
                    point(bounds.origin.x, y),
                    line_height,
                    TextAlign::Center,
                    Some(bounds),
                    window,
                    cx,
                );
                y += line_height;
            }
        },
    );
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn diagram_canvas_fill_rules_match_shape_and_overlay_contract() {
        assert!(matches!(
            shape_fill_options().fill_rule,
            gpui::FillRule::EvenOdd
        ));
        assert!(matches!(
            overlay_fill_options().fill_rule,
            gpui::FillRule::NonZero
        ));
    }

    #[test]
    fn diagram_canvas_colors() {
        let red = parse_hex_color("#f008", 0.5).unwrap();
        assert!((red.a - 0.266_666_68).abs() < 1e-6);
        assert!(parse_hex_color("#xyz", 1.0).is_none());
        assert!(shade_fill_color(red, PathFillMode::None).is_none());
        assert!(shade_fill_color(red, PathFillMode::Lighten).unwrap().l > red.l);
        assert!(shade_fill_color(red, PathFillMode::Darken).unwrap().l < red.l);
    }

    #[test]
    fn diagram_canvas_handles_rotate_with_element() {
        let mut el = Element {
            id: "a".into(),
            scene: None,
            shape: "x".into(),
            x: 0.0,
            y: 0.0,
            w: 100.0,
            h: 40.0,
            rot: 0.0,
            flip_x: false,
            flip_y: false,
            z: "a".into(),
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
        };
        let handles = selection_handles_world(&el, 2.0);
        assert_eq!(handles.resize[0].1, (0.0, 0.0));
        assert_eq!(handles.rotate, (50.0, -12.0));
        el.rot = 90.0;
        let handles = selection_handles_world(&el, 2.0);
        assert!((handles.rotate.0 - 82.0).abs() < 1e-9);
        assert!((handles.rotate.1 - 20.0).abs() < 1e-9);
    }
}
