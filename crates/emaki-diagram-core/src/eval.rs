//! Evaluation of data-driven shape geometry.
use crate::{
    formula::{self, Guide, GuideArg},
    model::Element,
    port,
    shape::{AdjustHandleDef, CoordExpr, PathCmd, PathFillMode, ShapeDef, TextRectDef},
    spatial::WorldRect,
};
use std::collections::BTreeMap;

#[derive(Debug, Clone, PartialEq)]
pub enum EvaluatedCmd {
    MoveTo(f64, f64),
    LineTo(f64, f64),
    QuadTo {
        cx: f64,
        cy: f64,
        x: f64,
        y: f64,
    },
    CubicTo {
        c1x: f64,
        c1y: f64,
        c2x: f64,
        c2y: f64,
        x: f64,
        y: f64,
    },
    ArcTo {
        rx: f64,
        ry: f64,
        start_rad: f64,
        sweep_rad: f64,
        end_x: f64,
        end_y: f64,
        center_x: f64,
        center_y: f64,
    },
    Close,
}
#[derive(Debug, Clone, PartialEq)]
pub struct EvaluatedPath {
    pub fill: PathFillMode,
    pub stroke: bool,
    pub cmds: Vec<EvaluatedCmd>,
}
#[derive(Debug, Clone, PartialEq)]
pub struct EvaluatedPort {
    pub id: String,
    pub local_x: f64,
    pub local_y: f64,
    pub world_x: f64,
    pub world_y: f64,
    pub dir_deg: f64,
    pub has_span: bool,
}
#[derive(Debug, Clone, PartialEq)]
pub struct EvaluatedHandle {
    pub index: usize,
    pub world_x: f64,
    pub world_y: f64,
}
#[derive(Debug, Clone, PartialEq)]
pub struct EvaluatedTextRect {
    pub slot: String,
    pub center_x: f64,
    pub center_y: f64,
    pub aabb: WorldRect,
}
#[derive(Debug, Clone, PartialEq)]
pub struct EvaluatedShape {
    pub paths: Vec<EvaluatedPath>,
    pub local_paths: Vec<EvaluatedPath>,
    pub ports: Vec<EvaluatedPort>,
    pub handles: Vec<EvaluatedHandle>,
    pub text_rects: Vec<EvaluatedTextRect>,
    pub world_aabb: WorldRect,
    pub missing_shape: bool,
}

pub(crate) fn env(def: &ShapeDef, el: &Element) -> BTreeMap<String, i64> {
    let av: Vec<_> = def.av_lst.iter().map(|a| (a.name.clone(), a.val)).collect();
    let gd: Vec<_> = def
        .gd_lst
        .iter()
        .filter_map(|g| {
            Some(Guide {
                name: g.name.clone(),
                op: g.op.parse().ok()?,
                args: g
                    .args
                    .iter()
                    .map(|a| match a {
                        CoordExpr::Lit(v) => GuideArg::Lit(*v),
                        CoordExpr::Var(v) => GuideArg::Var(v.clone()),
                    })
                    .collect(),
            })
        })
        .collect();
    formula::eval_guides(
        (el.w * 100.0).round() as i64,
        (el.h * 100.0).round() as i64,
        &av,
        &el.adj,
        &gd,
    )
}
pub(crate) fn value(e: &CoordExpr, vars: &BTreeMap<String, i64>, el: &Element) -> i64 {
    match e {
        CoordExpr::Lit(v) => *v,
        CoordExpr::Var(v) => vars
            .get(v)
            .copied()
            .or_else(|| {
                formula::builtin_var(
                    v,
                    (el.w * 100.0).round() as i64,
                    (el.h * 100.0).round() as i64,
                )
            })
            .unwrap_or(0),
    }
}
pub(crate) fn world(el: &Element, x: f64, y: f64) -> (f64, f64) {
    let (mut x, mut y) = (x - el.w / 2.0, y - el.h / 2.0);
    if el.flip_x {
        x = -x;
    }
    if el.flip_y {
        y = -y;
    }
    let (s, c) = el.rot.to_radians().sin_cos();
    (
        el.x + el.w / 2.0 + x * c - y * s,
        el.y + el.h / 2.0 + x * s + y * c,
    )
}
pub fn element_world_aabb(el: &Element, stroke_width: f64) -> WorldRect {
    WorldRect::from_points(&[
        world(el, 0.0, 0.0),
        world(el, el.w, 0.0),
        world(el, el.w, el.h),
        world(el, 0.0, el.h),
    ])
    .unwrap_or(WorldRect::from_xywh(el.x, el.y, el.w, el.h))
    .expand(stroke_width.max(0.0) / 2.0)
}

/// Flatten paths deterministically, using 16 segments per curve and quarter arc.
pub fn flatten_path(cmds: &[EvaluatedCmd]) -> Vec<(Vec<(f64, f64)>, bool)> {
    let mut result = Vec::new();
    let mut points = Vec::new();
    let mut cur = (0.0, 0.0);
    for cmd in cmds {
        match *cmd {
            EvaluatedCmd::MoveTo(x, y) => {
                if !points.is_empty() {
                    result.push((std::mem::take(&mut points), false));
                }
                cur = (x, y);
                points.push(cur);
            }
            EvaluatedCmd::LineTo(x, y) => {
                cur = (x, y);
                points.push(cur);
            }
            EvaluatedCmd::QuadTo { cx, cy, x, y } => {
                let p = cur;
                for i in 1..=16 {
                    let t = f64::from(i) / 16.0;
                    let u = 1.0 - t;
                    points.push((
                        u * u * p.0 + 2.0 * u * t * cx + t * t * x,
                        u * u * p.1 + 2.0 * u * t * cy + t * t * y,
                    ));
                }
                cur = (x, y);
            }
            EvaluatedCmd::CubicTo {
                c1x,
                c1y,
                c2x,
                c2y,
                x,
                y,
            } => {
                let p = cur;
                for i in 1..=16 {
                    let t = f64::from(i) / 16.0;
                    let u = 1.0 - t;
                    points.push((
                        u * u * u * p.0
                            + 3.0 * u * u * t * c1x
                            + 3.0 * u * t * t * c2x
                            + t * t * t * x,
                        u * u * u * p.1
                            + 3.0 * u * u * t * c1y
                            + 3.0 * u * t * t * c2y
                            + t * t * t * y,
                    ));
                }
                cur = (x, y);
            }
            EvaluatedCmd::ArcTo {
                rx,
                ry,
                start_rad,
                sweep_rad,
                end_x,
                end_y,
                center_x,
                center_y,
            } => {
                let n = ((sweep_rad.abs() / std::f64::consts::FRAC_PI_2 * 16.0).ceil() as usize)
                    .clamp(1, 4096);
                for i in 1..=n {
                    let a = start_rad + sweep_rad * i as f64 / n as f64;
                    points.push((center_x + rx * a.cos(), center_y + ry * a.sin()));
                }
                cur = (end_x, end_y);
            }
            EvaluatedCmd::Close => {
                if !points.is_empty() {
                    cur = points[0];
                    result.push((std::mem::take(&mut points), true));
                }
            }
        }
    }
    if !points.is_empty() {
        result.push((points, false));
    }
    result
}
fn text_rect(
    slot: &str,
    rect: &TextRectDef,
    vars: &BTreeMap<String, i64>,
    el: &Element,
) -> EvaluatedTextRect {
    let (l, t, r, b) = (
        value(&rect.l, vars, el) as f64 / 100.0,
        value(&rect.t, vars, el) as f64 / 100.0,
        value(&rect.r, vars, el) as f64 / 100.0,
        value(&rect.b, vars, el) as f64 / 100.0,
    );
    let center = world(el, (l + r) / 2.0, (t + b) / 2.0);
    let pts = [
        world(el, l, t),
        world(el, r, t),
        world(el, r, b),
        world(el, l, b),
    ];
    EvaluatedTextRect {
        slot: slot.into(),
        center_x: center.0,
        center_y: center.1,
        aabb: WorldRect::from_points(&pts).unwrap_or(WorldRect::from_xywh(el.x, el.y, el.w, el.h)),
    }
}
pub fn evaluate_shape(def: &ShapeDef, el: &Element) -> EvaluatedShape {
    let vars = env(def, el);
    let val = |v: &CoordExpr| value(v, &vars, el) as f64;
    let mut local_paths = Vec::new();
    for path in &def.path_lst {
        let sx = path.w.filter(|v| *v != 0).map_or(0.01, |w| el.w / w as f64);
        let sy = path.h.filter(|v| *v != 0).map_or(0.01, |h| el.h / h as f64);
        let mut cmds = Vec::new();
        let mut cur = (0.0, 0.0);
        let mut start = cur;
        for cmd in &path.cmds {
            let c = match cmd {
                PathCmd::MoveTo { x, y } => {
                    cur = (val(x) * sx, val(y) * sy);
                    start = cur;
                    EvaluatedCmd::MoveTo(cur.0, cur.1)
                }
                PathCmd::LnTo { x, y } => {
                    cur = (val(x) * sx, val(y) * sy);
                    EvaluatedCmd::LineTo(cur.0, cur.1)
                }
                PathCmd::QuadBezTo { cx, cy, x, y } => {
                    cur = (val(x) * sx, val(y) * sy);
                    EvaluatedCmd::QuadTo {
                        cx: val(cx) * sx,
                        cy: val(cy) * sy,
                        x: cur.0,
                        y: cur.1,
                    }
                }
                PathCmd::CubicBezTo {
                    c1x,
                    c1y,
                    c2x,
                    c2y,
                    x,
                    y,
                } => {
                    cur = (val(x) * sx, val(y) * sy);
                    EvaluatedCmd::CubicTo {
                        c1x: val(c1x) * sx,
                        c1y: val(c1y) * sy,
                        c2x: val(c2x) * sx,
                        c2y: val(c2y) * sy,
                        x: cur.0,
                        y: cur.1,
                    }
                }
                PathCmd::ArcTo {
                    w_r,
                    h_r,
                    st_ang,
                    sw_ang,
                } => {
                    let (rx, ry) = (val(w_r) * sx, val(h_r) * sy);
                    let a = (val(st_ang) / 60000.0).to_radians();
                    let sweep = (val(sw_ang) / 60000.0).to_radians();
                    let center = (cur.0 - rx * a.cos(), cur.1 - ry * a.sin());
                    cur = (
                        center.0 + rx * (a + sweep).cos(),
                        center.1 + ry * (a + sweep).sin(),
                    );
                    EvaluatedCmd::ArcTo {
                        rx,
                        ry,
                        start_rad: a,
                        sweep_rad: sweep,
                        end_x: cur.0,
                        end_y: cur.1,
                        center_x: center.0,
                        center_y: center.1,
                    }
                }
                PathCmd::Close => {
                    cur = start;
                    EvaluatedCmd::Close
                }
            };
            cmds.push(c);
        }
        local_paths.push(EvaluatedPath {
            fill: path.fill,
            stroke: path.stroke,
            cmds,
        });
    }
    let paths = local_paths
        .iter()
        .map(|p| {
            let mut cmds = Vec::new();
            let mut cur = (0.0, 0.0);
            let mut start = cur;
            for cmd in &p.cmds {
                let mapped = match *cmd {
                    EvaluatedCmd::MoveTo(x, y) => {
                        cur = (x, y);
                        start = cur;
                        let p = world(el, x, y);
                        EvaluatedCmd::MoveTo(p.0, p.1)
                    }
                    EvaluatedCmd::LineTo(x, y) => {
                        cur = (x, y);
                        let p = world(el, x, y);
                        EvaluatedCmd::LineTo(p.0, p.1)
                    }
                    EvaluatedCmd::QuadTo { cx, cy, x, y } => {
                        cur = (x, y);
                        let c = world(el, cx, cy);
                        let p = world(el, x, y);
                        EvaluatedCmd::QuadTo {
                            cx: c.0,
                            cy: c.1,
                            x: p.0,
                            y: p.1,
                        }
                    }
                    EvaluatedCmd::CubicTo {
                        c1x,
                        c1y,
                        c2x,
                        c2y,
                        x,
                        y,
                    } => {
                        cur = (x, y);
                        let a = world(el, c1x, c1y);
                        let b = world(el, c2x, c2y);
                        let p = world(el, x, y);
                        EvaluatedCmd::CubicTo {
                            c1x: a.0,
                            c1y: a.1,
                            c2x: b.0,
                            c2y: b.1,
                            x: p.0,
                            y: p.1,
                        }
                    }
                    EvaluatedCmd::ArcTo { end_x, end_y, .. } => {
                        let contour =
                            flatten_path(&[EvaluatedCmd::MoveTo(cur.0, cur.1), cmd.clone()]);
                        for &(x, y) in contour[0].0.iter().skip(1) {
                            let p = world(el, x, y);
                            cmds.push(EvaluatedCmd::LineTo(p.0, p.1));
                        }
                        cur = (end_x, end_y);
                        continue;
                    }
                    EvaluatedCmd::Close => {
                        cur = start;
                        EvaluatedCmd::Close
                    }
                };
                cmds.push(mapped);
            }
            EvaluatedPath {
                fill: p.fill,
                stroke: p.stroke,
                cmds,
            }
        })
        .collect();
    let ports = def
        .ports
        .iter()
        .map(|p| {
            let (x, y) = (val(&p.x) / 100.0, val(&p.y) / 100.0);
            let w = port::transform_port(
                (el.x * 100.0).round() as i64,
                (el.y * 100.0).round() as i64,
                (el.w * 100.0).round() as i64,
                (el.h * 100.0).round() as i64,
                (el.rot * 60000.0).round() as i64,
                el.flip_x,
                el.flip_y,
                val(&p.x) as i64,
                val(&p.y) as i64,
            );
            EvaluatedPort {
                id: p.id.clone(),
                local_x: x,
                local_y: y,
                world_x: w.x as f64 / 100.0,
                world_y: w.y as f64 / 100.0,
                dir_deg: port::transform_dir(
                    p.dir.as_ref().map_or(0, |d| value(d, &vars, el)),
                    (el.rot * 60000.0).round() as i64,
                    el.flip_x,
                    el.flip_y,
                ) as f64
                    / 60000.0,
                has_span: p.span.is_some(),
            }
        })
        .collect();
    let handles = def
        .ah_lst
        .iter()
        .enumerate()
        .map(|(index, h)| {
            let (x, y) = match h {
                AdjustHandleDef::Xy { x, y, .. } => (val(x) / 100.0, val(y) / 100.0),
                AdjustHandleDef::Polar { cx, cy, r, ang, .. } => {
                    let a = (val(ang) / 60000.0).to_radians();
                    (
                        val(cx) / 100.0 + val(r) / 100.0 * a.cos(),
                        val(cy) / 100.0 + val(r) / 100.0 * a.sin(),
                    )
                }
            };
            let (world_x, world_y) = world(el, x, y);
            EvaluatedHandle {
                index,
                world_x,
                world_y,
            }
        })
        .collect();
    let mut text_rects: Vec<_> = def
        .label_slots
        .iter()
        .map(|s| text_rect(&s.id, &s.rect, &vars, el))
        .collect();
    if text_rects.is_empty()
        && let Some(r) = &def.text_rect
    {
        text_rects.push(text_rect("main", r, &vars, el));
    }
    EvaluatedShape {
        paths,
        local_paths,
        ports,
        handles,
        text_rects,
        world_aabb: element_world_aabb(el, 0.0),
        missing_shape: false,
    }
}
pub fn fallback_shape(el: &Element) -> EvaluatedShape {
    let local = EvaluatedPath {
        fill: PathFillMode::None,
        stroke: true,
        cmds: vec![
            EvaluatedCmd::MoveTo(0.0, 0.0),
            EvaluatedCmd::LineTo(el.w, 0.0),
            EvaluatedCmd::LineTo(el.w, el.h),
            EvaluatedCmd::LineTo(0.0, el.h),
            EvaluatedCmd::Close,
        ],
    };
    let cmds = local
        .cmds
        .iter()
        .map(|c| match *c {
            EvaluatedCmd::MoveTo(x, y) => {
                let p = world(el, x, y);
                EvaluatedCmd::MoveTo(p.0, p.1)
            }
            EvaluatedCmd::LineTo(x, y) => {
                let p = world(el, x, y);
                EvaluatedCmd::LineTo(p.0, p.1)
            }
            _ => EvaluatedCmd::Close,
        })
        .collect();
    let aabb = element_world_aabb(el, 0.0);
    let (center_x, center_y) = world(el, el.w / 2.0, el.h / 2.0);
    EvaluatedShape {
        paths: vec![EvaluatedPath {
            cmds,
            ..local.clone()
        }],
        local_paths: vec![local],
        ports: vec![],
        handles: vec![],
        text_rects: vec![EvaluatedTextRect {
            slot: "main".into(),
            center_x,
            center_y,
            aabb,
        }],
        world_aabb: aabb,
        missing_shape: true,
    }
}

/// Solve monotone adjust expressions in local guide coordinates.
pub fn drag_adjust_handle(
    def: &ShapeDef,
    el: &Element,
    handle_idx: usize,
    wx: f64,
    wy: f64,
) -> BTreeMap<String, i64> {
    let mut result = el.adj.clone();
    let Some(handle) = def.ah_lst.get(handle_idx) else {
        return result;
    };
    let (x, y) =
        port::inverse_transform_f64(el.x, el.y, el.w, el.h, el.rot, el.flip_x, el.flip_y, wx, wy);
    let vars = env(def, el);
    let mut targets = Vec::new();
    match handle {
        AdjustHandleDef::Xy {
            gd_ref_x,
            gd_ref_y,
            x: ex,
            y: ey,
            min_x,
            max_x,
            min_y,
            max_y,
        } => {
            targets.push((gd_ref_x, ex, min_x, max_x, x * 100.0, 100000));
            targets.push((gd_ref_y, ey, min_y, max_y, y * 100.0, 100000));
        }
        AdjustHandleDef::Polar {
            gd_ref_r,
            gd_ref_ang,
            cx,
            cy,
            r,
            ang,
            min_r,
            max_r,
            min_ang,
            max_ang,
        } => {
            let dx = x * 100.0 - value(cx, &vars, el) as f64;
            let dy = y * 100.0 - value(cy, &vars, el) as f64;
            let lo = min_ang.as_ref().map_or(0, |v| value(v, &vars, el)) as f64;
            let hi = max_ang.as_ref().map_or(21600000, |v| value(v, &vars, el)) as f64;
            let raw = dy.atan2(dx).to_degrees() * 60000.0;
            let base = lo + (raw - lo).rem_euclid(21600000.0);
            let previous = base - 21600000.0;
            let distance = |a: f64| {
                if a < lo {
                    lo - a
                } else if a > hi {
                    a - hi
                } else {
                    0.0
                }
            };
            let angle = if distance(previous) < distance(base) {
                previous
            } else {
                base
            };
            targets.push((gd_ref_r, r, min_r, max_r, dx.hypot(dy), 100000));
            targets.push((gd_ref_ang, ang, min_ang, max_ang, angle, 21600000));
        }
    }
    for (name, expr, min, max, target, default_max) in targets {
        let Some(name) = name else {
            continue;
        };
        let mut probe = el.clone();
        probe.adj = result.clone();
        let vars = env(def, &probe);
        let mut lo = min.as_ref().map_or(0, |v| value(v, &vars, &probe));
        let mut hi = max
            .as_ref()
            .map_or(default_max, |v| value(v, &vars, &probe));
        if lo > hi {
            std::mem::swap(&mut lo, &mut hi);
        }
        let sample = |v: i64, probe: &mut Element| {
            probe.adj.insert(name.clone(), v);
            value(expr, &env(def, probe), probe) as f64
        };
        let low_value = sample(lo, &mut probe);
        let high_value = sample(hi, &mut probe);
        let increasing = low_value <= high_value;
        if (increasing && target <= low_value) || (!increasing && target >= low_value) {
            result.insert(name.clone(), lo);
            continue;
        }
        if (increasing && target >= high_value) || (!increasing && target <= high_value) {
            result.insert(name.clone(), hi);
            continue;
        }
        for _ in 0..20 {
            if lo >= hi {
                break;
            }
            let mid = lo + (hi - lo) / 2;
            let sampled = sample(mid, &mut probe);
            if (increasing && sampled < target) || (!increasing && sampled > target) {
                lo = mid + 1;
            } else {
                hi = mid;
            }
        }
        result.insert(name.clone(), lo);
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn eval_polar_handle_forward_and_inverse() {
        let def: ShapeDef = serde_json::from_str(r#"{"v":1,"id":"polar","name":"Polar","defaultSize":[100,100],"avLst":[{"name":"radius","val":2000},{"name":"angle","val":0}],"ahLst":[{"kind":"polar","gdRefR":"radius","gdRefAng":"angle","cx":"hc","cy":"vc","r":"radius","ang":"angle","minR":0,"maxR":5000,"minAng":0,"maxAng":21600000}],"pathLst":[]}"#).expect("shape");
        let el: Element = serde_json::from_str(r#"{"id":"e","shape":"polar","x":10,"y":20,"w":100,"h":100,"rot":90,"flipX":true,"z":"a"}"#).expect("element");
        let handle = &evaluate_shape(&def, &el).handles[0];
        let expected = world(&el, 70.0, 50.0);
        assert!((handle.world_x - expected.0).abs() < 1e-8);
        assert!((handle.world_y - expected.1).abs() < 1e-8);
        let target = world(&el, 50.0, 80.0);
        let adj = drag_adjust_handle(&def, &el, 0, target.0, target.1);
        assert!((adj["radius"] - 3000).abs() <= 1);
        assert!((adj["angle"] - 5400000).abs() <= 21);
    }
    #[test]
    fn eval_reversed_xy_and_polar_bounds() {
        let def: ShapeDef = serde_json::from_str(r#"{"v":1,"id":"d","name":"D","defaultSize":[100,100],"avLst":[{"name":"a","val":0}],"gdLst":[{"name":"reversed","op":"+-","args":["w",0,"a"]}],"ahLst":[{"kind":"xy","gdRefX":"a","x":"reversed","y":0,"minX":0,"maxX":10000},{"kind":"polar","gdRefAng":"a","cx":"hc","cy":"vc","r":2000,"ang":"a","minAng":0,"maxAng":5400000}],"pathLst":[]}"#).expect("shape");
        let el: Element =
            serde_json::from_str(r#"{"id":"e","shape":"d","x":0,"y":0,"w":100,"h":100,"z":"a"}"#)
                .expect("element");
        assert_eq!(drag_adjust_handle(&def, &el, 0, 75.0, 0.0)["a"], 2500);
        let angle = (-10.0_f64).to_radians();
        let result = drag_adjust_handle(
            &def,
            &el,
            1,
            50.0 + 20.0 * angle.cos(),
            50.0 + 20.0 * angle.sin(),
        );
        assert_eq!(result["a"], 0);
    }

    #[test]
    fn eval_preserves_cubic_and_closes_before_arc() {
        let def: ShapeDef = serde_json::from_str(r#"{"v":1,"id":"d","name":"D","defaultSize":[100,100],"pathLst":[{"w":100,"h":100,"cmds":[{"op":"moveTo","x":10,"y":10},{"op":"cubicBezTo","c1x":20,"c1y":10,"c2x":30,"c2y":10,"x":40,"y":10},{"op":"close"},{"op":"arcTo","wR":10,"hR":10,"stAng":0,"swAng":5400000}]}]}"#).expect("shape");
        let el: Element = serde_json::from_str(
            r#"{"id":"e","shape":"d","x":0,"y":0,"w":100,"h":100,"rot":90,"z":"a"}"#,
        )
        .expect("element");
        let shape = evaluate_shape(&def, &el);
        assert!(matches!(
            shape.paths[0].cmds[1],
            EvaluatedCmd::CubicTo { .. }
        ));
        let EvaluatedCmd::ArcTo {
            center_x, center_y, ..
        } = shape.local_paths[0].cmds[3]
        else {
            panic!("arc")
        };
        assert!((center_x - 0.0).abs() < 1e-8 && (center_y - 10.0).abs() < 1e-8);
    }
}
