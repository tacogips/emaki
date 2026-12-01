//! Connector endpoint resolution, routing, and arrowhead geometry.
use crate::{
    eval::{self, EvaluatedCmd},
    model::{ArrowheadKind, Connector, ConnectorEndpoint, DiagramDoc, RoutingAxis, RoutingKind},
    port,
    shape::ShapeCatalog,
    spatial::WorldRect,
};

pub const PORT_STUB: f64 = 20.0;
pub const LANE_STEP: f64 = 12.0;

#[derive(Debug, Clone, PartialEq)]
pub struct ArrowheadShape {
    pub filled: bool,
    pub cmds: Vec<EvaluatedCmd>,
}
#[derive(Debug, Clone, PartialEq)]
pub struct RoutedConnector {
    pub points: Vec<(f64, f64)>,
    pub start_dir: (f64, f64),
    pub end_dir: (f64, f64),
    pub label_pos: (f64, f64),
    pub aabb: WorldRect,
    pub stale_port_warning: Option<String>,
}

type Endpoint = (f64, f64, Option<(f64, f64)>, Option<String>);

pub fn resolve_endpoint(
    doc: &DiagramDoc,
    catalog: &ShapeCatalog,
    ep: &ConnectorEndpoint,
) -> Endpoint {
    let ConnectorEndpoint::Attached {
        el,
        port: port_id,
        pos,
        ..
    } = ep
    else {
        let ConnectorEndpoint::Free { pt, .. } = ep else {
            unreachable!()
        };
        return (pt[0], pt[1], None, None);
    };
    let Some(element) = doc.elements.iter().find(|e| &e.id == el) else {
        return (0.0, 0.0, None, Some(format!("missing element {el}")));
    };
    let fallback = || {
        (
            element.x + element.w / 2.0,
            element.y + element.h / 2.0,
            None,
            Some(format!("missing shape or port {el}.{port_id}")),
        )
    };
    let Some(def) = catalog.get(&element.shape) else {
        return fallback();
    };
    let Some(site) = def.ports.iter().find(|p| &p.id == port_id) else {
        return fallback();
    };
    let vars = eval::env(def, element);
    let value = |v| eval::value(v, &vars, element);
    let local = if let (Some(pos), Some(span)) = (pos, &site.span) {
        if let Ok(pos) = crate::model::quantize_pos(*pos) {
            let p = port::lerp_span(
                value(&span.x1),
                value(&span.y1),
                value(&span.x2),
                value(&span.y2),
                pos,
            );
            (p.x, p.y)
        } else {
            return fallback();
        }
    } else {
        (value(&site.x), value(&site.y))
    };
    let p = port::transform_port(
        (element.x * 100.0).round() as i64,
        (element.y * 100.0).round() as i64,
        (element.w * 100.0).round() as i64,
        (element.h * 100.0).round() as i64,
        (element.rot * 60000.0).round() as i64,
        element.flip_x,
        element.flip_y,
        local.0,
        local.1,
    );
    let dir = port::transform_dir(
        site.dir.as_ref().map_or(0, value),
        (element.rot * 60000.0).round() as i64,
        element.flip_x,
        element.flip_y,
    );
    let a = (dir as f64 / 60000.0).to_radians();
    (
        p.x as f64 / 100.0,
        p.y as f64 / 100.0,
        Some((a.cos(), a.sin())),
        None,
    )
}

fn normalized(v: (f64, f64)) -> (f64, f64) {
    let n = v.0.hypot(v.1);
    if n > 0.0 {
        (v.0 / n, v.1 / n)
    } else {
        (1.0, 0.0)
    }
}
fn add(p: (f64, f64), d: (f64, f64), n: f64) -> (f64, f64) {
    (p.0 + d.0 * n, p.1 + d.1 * n)
}
fn collision(points: &[(f64, f64)], obstacles: &[WorldRect]) -> bool {
    points.windows(2).any(|p| {
        obstacles.iter().any(|r| {
            let a = p[0];
            let b = p[1];
            if (a.0 - b.0).abs() < 1e-9 {
                a.0 >= r.min_x
                    && a.0 <= r.max_x
                    && a.1.min(b.1) <= r.max_y
                    && a.1.max(b.1) >= r.min_y
            } else if (a.1 - b.1).abs() < 1e-9 {
                a.1 >= r.min_y
                    && a.1 <= r.max_y
                    && a.0.min(b.0) <= r.max_x
                    && a.0.max(b.0) >= r.min_x
            } else {
                false
            }
        })
    })
}
fn endpoint_center(
    doc: &DiagramDoc,
    endpoint: &ConnectorEndpoint,
    fallback: (f64, f64),
) -> (f64, f64) {
    match endpoint {
        ConnectorEndpoint::Free { pt, .. } => (pt[0], pt[1]),
        ConnectorEndpoint::Attached { el, .. } => doc
            .elements
            .iter()
            .find(|e| e.id == *el)
            .map_or(fallback, |e| (e.x + e.w / 2.0, e.y + e.h / 2.0)),
    }
}
fn mid_point(points: &[(f64, f64)], fraction: f64) -> (f64, f64) {
    let total: f64 = points
        .windows(2)
        .map(|p| (p[1].0 - p[0].0).hypot(p[1].1 - p[0].1))
        .sum();
    let mut left = total * fraction.clamp(0.0, 1.0);
    for pair in points.windows(2) {
        let length = (pair[1].0 - pair[0].0).hypot(pair[1].1 - pair[0].1);
        if left <= length && length > 0.0 {
            return add(
                pair[0],
                (pair[1].0 - pair[0].0, pair[1].1 - pair[0].1),
                left / length,
            );
        }
        left -= length;
    }
    *points.last().unwrap_or(&(0.0, 0.0))
}

pub fn route_connector(
    doc: &DiagramDoc,
    catalog: &ShapeCatalog,
    conn: &Connector,
    obstacles: &[WorldRect],
) -> RoutedConnector {
    let (sx, sy, sd, sw) = resolve_endpoint(doc, catalog, &conn.from);
    let (ex, ey, ed, ew) = resolve_endpoint(doc, catalog, &conn.to);
    let start = (sx, sy);
    let end = (ex, ey);
    let along = normalized((ex - sx, ey - sy));
    let points = match conn.routing {
        RoutingKind::Straight => vec![start, end],
        RoutingKind::Manual => {
            let from = endpoint_center(doc, &conn.from, start);
            let to = endpoint_center(doc, &conn.to, end);
            let delta = (to.0 - from.0, to.1 - from.1);
            let length = delta.0.hypot(delta.1);
            let mut p = vec![start];
            for [u, v] in &conn.waypoints {
                p.push(if length < 1e-9 {
                    (from.0 + u, from.1 + v)
                } else {
                    (
                        from.0 + delta.0 * u - delta.1 * v / length,
                        from.1 + delta.1 * u + delta.0 * v / length,
                    )
                });
            }
            p.push(end);
            p
        }
        RoutingKind::Orthogonal => {
            let a = sd.map_or(start, |d| add(start, d, PORT_STUB));
            let b = ed.map_or(end, |d| add(end, d, PORT_STUB));
            let horizontal = match conn.axis {
                RoutingAxis::Horizontal => true,
                RoutingAxis::Vertical => false,
                RoutingAxis::Auto => (b.0 - a.0).abs() >= (b.1 - a.1).abs(),
            };
            let bend = conn.bend.unwrap_or(0.5).clamp(0.0, 1.0);
            let lane = conn.lane.unwrap_or(0.0).clamp(0.0, 8.0) * LANE_STEP;
            let base = if horizontal {
                a.0 + (b.0 - a.0) * bend
            } else {
                a.1 + (b.1 - a.1) * bend
            } + lane;
            let build = |mid| {
                if horizontal {
                    vec![start, a, (mid, a.1), (mid, b.1), b, end]
                } else {
                    vec![start, a, (a.0, mid), (b.0, mid), b, end]
                }
            };
            let mut route = build(base);
            if conn.avoid.unwrap_or(false) {
                for step in 1..=32 {
                    if !collision(&route[1..route.len() - 1], obstacles) {
                        break;
                    }
                    let offset = ((step + 1) / 2) as f64
                        * LANE_STEP
                        * if step % 2 == 1 { 1.0 } else { -1.0 };
                    route = build(base + offset);
                }
            }
            if conn.avoid.unwrap_or(false) && collision(&route[1..route.len() - 1], obstacles) {
                let alternate_base = if horizontal {
                    a.1 + (b.1 - a.1) * bend
                } else {
                    a.0 + (b.0 - a.0) * bend
                } + lane;
                for step in 0..=32 {
                    let offset = ((step + 1) / 2) as f64
                        * LANE_STEP
                        * if step % 2 == 1 { 1.0 } else { -1.0 };
                    let mid = alternate_base + offset;
                    let candidate = if horizontal {
                        vec![start, a, (a.0, mid), (b.0, mid), b, end]
                    } else {
                        vec![start, a, (mid, a.1), (mid, b.1), b, end]
                    };
                    if !collision(&candidate[1..candidate.len() - 1], obstacles) {
                        route = candidate;
                        break;
                    }
                }
            }
            route.dedup_by(|a, b| (a.0 - b.0).abs() < 1e-9 && (a.1 - b.1).abs() < 1e-9);
            route
        }
    };
    let start_dir = points
        .windows(2)
        .find_map(|p| (p[0] != p[1]).then(|| normalized((p[0].0 - p[1].0, p[0].1 - p[1].1))))
        .unwrap_or((-along.0, -along.1));
    let end_dir = points
        .windows(2)
        .rev()
        .find_map(|p| (p[0] != p[1]).then(|| normalized((p[1].0 - p[0].0, p[1].1 - p[0].1))))
        .unwrap_or(along);
    let mut label_pos = mid_point(&points, conn.label_pos.unwrap_or(0.5));
    if let Some([x, y]) = conn.label_offset {
        label_pos.0 += x;
        label_pos.1 += y;
    }
    RoutedConnector {
        aabb: WorldRect::from_points(&points).unwrap_or(WorldRect::from_xywh(0.0, 0.0, 0.0, 0.0)),
        points,
        start_dir,
        end_dir,
        label_pos,
        stale_port_warning: sw.or(ew),
    }
}

pub fn arrowhead_geometry(
    kind: ArrowheadKind,
    tip: (f64, f64),
    dir: (f64, f64),
    stroke_width: f64,
) -> Option<ArrowheadShape> {
    if kind == ArrowheadKind::None {
        return None;
    }
    let d = normalized(dir);
    let n = (-d.1, d.0);
    let size = (stroke_width.max(1.0) * 4.0).max(8.0);
    let p = |back: f64, side: f64| {
        (
            tip.0 - d.0 * back * size + n.0 * side * size,
            tip.1 - d.1 * back * size + n.1 * side * size,
        )
    };
    let mut cmds = Vec::new();
    let mut line = |points: &[(f64, f64)], close: bool| {
        if let Some(first) = points.first() {
            cmds.push(EvaluatedCmd::MoveTo(first.0, first.1));
        }
        for p in &points[1..] {
            cmds.push(EvaluatedCmd::LineTo(p.0, p.1));
        }
        if close {
            cmds.push(EvaluatedCmd::Close);
        }
    };
    let filled = matches!(
        kind,
        ArrowheadKind::Arrow
            | ArrowheadKind::Triangle
            | ArrowheadKind::Dot
            | ArrowheadKind::Diamond
    );
    match kind {
        ArrowheadKind::Arrow | ArrowheadKind::Triangle => {
            line(&[tip, p(1.0, 0.5), p(1.0, -0.5)], true)
        }
        ArrowheadKind::Open => line(&[p(1.0, 0.5), tip, p(1.0, -0.5)], false),
        ArrowheadKind::Diamond | ArrowheadKind::DiamondOpen => {
            line(&[tip, p(0.5, 0.5), p(1.0, 0.0), p(0.5, -0.5)], true)
        }
        ArrowheadKind::Dot | ArrowheadKind::Circle => {
            let points: Vec<_> = (0..16)
                .map(|i| {
                    let a = std::f64::consts::TAU * f64::from(i) / 16.0;
                    p(0.5 + 0.5 * a.cos(), 0.5 * a.sin())
                })
                .collect();
            line(&points, true);
        }
        ArrowheadKind::Bar => line(&[p(0.0, 0.5), p(0.0, -0.5)], false),
        ArrowheadKind::CrowFoot => {
            line(&[p(1.0, 0.5), tip, p(1.0, -0.5)], false);
            line(&[tip, p(1.0, 0.0)], false);
        }
        ArrowheadKind::None => return None,
    }
    Some(ArrowheadShape { filled, cmds })
}

#[cfg(test)]
mod tests {
    use super::*;
    fn connector(routing: &str) -> Connector {
        serde_json::from_str(&format!(r#"{{"id":"c","from":{{"pt":[0,0]}},"to":{{"pt":[100,0]}},"routing":"{routing}","z":"a"}}"#)).expect("connector")
    }
    #[test]
    fn routing_straight_manual_and_obstacles() {
        let doc = DiagramDoc::new("d", "d");
        let catalog = ShapeCatalog::new();
        let mut conn = connector("straight");
        assert_eq!(
            route_connector(&doc, &catalog, &conn, &[]).points,
            vec![(0.0, 0.0), (100.0, 0.0)]
        );
        conn.routing = RoutingKind::Manual;
        conn.waypoints = vec![[0.5, 10.0]];
        assert_eq!(
            route_connector(&doc, &catalog, &conn, &[]).points[1],
            (50.0, 10.0)
        );
        conn.routing = RoutingKind::Orthogonal;
        conn.avoid = Some(true);
        conn.axis = RoutingAxis::Vertical;
        let obstacle = WorldRect::from_xywh(40.0, -5.0, 20.0, 10.0);
        let routed = route_connector(&doc, &catalog, &conn, &[obstacle]);
        assert!(!collision(&routed.points, &[obstacle]));
        conn.axis = RoutingAxis::Auto;
        let automatic = route_connector(&doc, &catalog, &conn, &[obstacle]);
        assert!(!collision(&automatic.points, &[obstacle]));
        assert_eq!(
            automatic,
            route_connector(&doc, &catalog, &conn, &[obstacle])
        );
    }
    #[test]
    fn routing_spanned_port_and_missing_port() {
        let library = r#"{"k":"shape","v":1,"id":"s","name":"s","defaultSize":[100,100],"ports":[{"id":"p","x":"w","y":"vc","dir":0,"span":{"x1":"w","y1":0,"x2":"w","y2":"h"}}],"pathLst":[{"cmds":[]}] }"#;
        let catalog = ShapeCatalog::from_jsonl_str(library).expect("catalog");
        let mut doc = DiagramDoc::new("d", "d");
        doc.elements.push(
            serde_json::from_str(
                r#"{"id":"e","shape":"s","x":0,"y":0,"w":100,"h":100,"rot":90,"z":"a"}"#,
            )
            .expect("element"),
        );
        let endpoint: ConnectorEndpoint =
            serde_json::from_str(r#"{"el":"e","port":"p","pos":0.25}"#).expect("endpoint");
        let (x, y, dir, warning) = resolve_endpoint(&doc, &catalog, &endpoint);
        assert_eq!((x, y), (75.0, 100.0));
        let dir = dir.expect("normal");
        assert!(dir.0.abs() < 1e-9 && (dir.1 - 1.0).abs() < 1e-9);
        assert!(warning.is_none());
        let mut conn = connector("orthogonal");
        conn.from = endpoint;
        let route = route_connector(&doc, &catalog, &conn, &[]);
        assert!(
            (route.points[1].0 - 75.0).abs() < 1e-9 && (route.points[1].1 - 120.0).abs() < 1e-9
        );
        conn.routing = RoutingKind::Manual;
        conn.to = serde_json::from_str(r#"{"pt":[150,50]}"#).expect("free endpoint");
        conn.waypoints = vec![[0.5, 10.0]];
        assert_eq!(
            route_connector(&doc, &catalog, &conn, &[]).points[1],
            (100.0, 60.0)
        );
        let missing = ShapeCatalog::new();
        let (x, y, _, warning) = resolve_endpoint(&doc, &missing, &conn.from);
        assert_eq!((x, y), (50.0, 50.0));
        assert!(warning.is_some());
    }
    #[test]
    fn routing_arrowhead_kinds_have_geometry() {
        for kind in [
            ArrowheadKind::Arrow,
            ArrowheadKind::Triangle,
            ArrowheadKind::Dot,
            ArrowheadKind::Open,
            ArrowheadKind::Diamond,
            ArrowheadKind::DiamondOpen,
            ArrowheadKind::Circle,
            ArrowheadKind::Bar,
            ArrowheadKind::CrowFoot,
        ] {
            assert!(
                !arrowhead_geometry(kind, (0.0, 0.0), (1.0, 0.0), 1.0)
                    .expect("geometry")
                    .cmds
                    .is_empty()
            );
        }
        assert!(arrowhead_geometry(ArrowheadKind::None, (0.0, 0.0), (1.0, 0.0), 1.0).is_none());
    }
}
