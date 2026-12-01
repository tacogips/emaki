use emaki_diagram_core::formula::{Guide, GuideArg, builtin_var, eval_guides};
use emaki_diagram_core::shape::{AdjustHandleDef, CoordExpr, PathCmd, PathFillMode, ShapeCatalog};
use std::collections::{BTreeMap, BTreeSet};

const LIBRARY: &str = include_str!("../assets/shapes/flowchart.shapes.jsonl");
const IDS: &[&str] = &[
    "rect",
    "rounded-rect",
    "ellipse",
    "diamond",
    "parallelogram",
    "cylinder",
    "document",
    "hexagon",
    "triangle",
    "arrow",
    "cloud",
];

#[test]
fn bundled_shapes_load_and_evaluate() {
    let catalog = ShapeCatalog::from_jsonl_str(LIBRARY).expect("valid library");
    assert_eq!(catalog.len(), IDS.len());
    for id in IDS {
        let shape = catalog
            .get(&format!("flowchart/{id}"))
            .expect("required shape");
        assert!(shape.ports.len() >= 3);
        assert_eq!(
            shape
                .ports
                .iter()
                .map(|p| &p.id)
                .collect::<BTreeSet<_>>()
                .len(),
            shape.ports.len()
        );
        if [
            "rounded-rect",
            "parallelogram",
            "cylinder",
            "hexagon",
            "triangle",
            "arrow",
        ]
        .contains(id)
        {
            assert!(!shape.ah_lst.is_empty());
        }
        let av: Vec<_> = shape
            .av_lst
            .iter()
            .map(|a| (a.name.clone(), a.val))
            .collect();
        let guides: Vec<_> = shape
            .gd_lst
            .iter()
            .map(|g| Guide {
                name: g.name.clone(),
                op: g.op.parse().expect("operator"),
                args: g
                    .args
                    .iter()
                    .map(|a| match a {
                        CoordExpr::Lit(v) => GuideArg::Lit(*v),
                        CoordExpr::Var(v) => GuideArg::Var(v.clone()),
                    })
                    .collect(),
            })
            .collect();
        for (w, h) in [
            (
                shape.default_size[0] as i64 * 100,
                shape.default_size[1] as i64 * 100,
            ),
            (4000, 4000),
            (30000, 12000),
        ] {
            let env = eval_guides(w, h, &av, &BTreeMap::new(), &guides);
            let v = |e: &CoordExpr| match e {
                CoordExpr::Lit(n) => *n,
                CoordExpr::Var(n) => env
                    .get(n)
                    .copied()
                    .or_else(|| builtin_var(n, w, h))
                    .unwrap_or_else(|| panic!("unknown {n}")),
            };
            let r = shape.text_rect.as_ref().expect("text rect");
            assert!(v(&r.l) < v(&r.r) && v(&r.t) < v(&r.b), "{id} {w}x{h}");
            for p in &shape.ports {
                v(&p.x);
                v(&p.y);
                if let Some(d) = &p.dir {
                    v(d);
                }
                if let Some(s) = &p.span {
                    v(&s.x1);
                    v(&s.y1);
                    v(&s.x2);
                    v(&s.y2);
                }
            }
            for handle in &shape.ah_lst {
                let expressions = match handle {
                    AdjustHandleDef::Xy {
                        x,
                        y,
                        min_x,
                        max_x,
                        min_y,
                        max_y,
                        ..
                    } => vec![
                        Some(x),
                        Some(y),
                        min_x.as_ref(),
                        max_x.as_ref(),
                        min_y.as_ref(),
                        max_y.as_ref(),
                    ],
                    AdjustHandleDef::Polar {
                        cx,
                        cy,
                        min_r,
                        max_r,
                        min_ang,
                        max_ang,
                        ..
                    } => vec![
                        Some(cx),
                        Some(cy),
                        min_r.as_ref(),
                        max_r.as_ref(),
                        min_ang.as_ref(),
                        max_ang.as_ref(),
                    ],
                };
                for expr in expressions.into_iter().flatten() {
                    v(expr);
                }
            }
            for path in &shape.path_lst {
                for cmd in &path.cmds {
                    let expressions = match cmd {
                        PathCmd::MoveTo { x, y } | PathCmd::LnTo { x, y } => vec![x, y],
                        PathCmd::ArcTo {
                            w_r,
                            h_r,
                            st_ang,
                            sw_ang,
                        } => vec![w_r, h_r, st_ang, sw_ang],
                        PathCmd::QuadBezTo { cx, cy, x, y } => vec![cx, cy, x, y],
                        PathCmd::CubicBezTo {
                            c1x,
                            c1y,
                            c2x,
                            c2y,
                            x,
                            y,
                        } => vec![c1x, c1y, c2x, c2y, x, y],
                        PathCmd::Close => vec![],
                    };
                    for expr in expressions {
                        v(expr);
                    }
                }
            }
            if *id == "rounded-rect" {
                let radius = env["r"];
                for port in &shape.ports {
                    let span = port.span.as_ref().expect("inset span");
                    match port.id.as_str() {
                        "n" | "s" => assert_eq!((v(&span.x1), v(&span.x2)), (radius, w - radius)),
                        _ => assert_eq!((v(&span.y1), v(&span.y2)), (radius, h - radius)),
                    }
                }
            }
        }
    }
    let c = catalog.get("flowchart/cylinder").expect("cylinder");
    assert!(
        c.path_lst
            .iter()
            .any(|p| p.fill == PathFillMode::Norm && p.stroke)
    );
    assert!(
        c.path_lst
            .iter()
            .any(|p| p.fill == PathFillMode::None && p.stroke)
    );
}

#[test]
fn custom_file_can_be_reloaded() {
    let mut catalog = ShapeCatalog::from_jsonl_str(LIBRARY).expect("library");
    let custom = LIBRARY
        .lines()
        .find(|line| line.contains("flowchart/rect\""))
        .expect("rectangle")
        .replace("flowchart/rect", "custom/badge");
    let file = std::env::temp_dir().join(format!("emaki-flowchart-{}.jsonl", std::process::id()));
    std::fs::write(&file, custom).expect("write");
    let contents = std::fs::read_to_string(&file).expect("read");
    std::fs::remove_file(file).expect("cleanup");
    assert_eq!(catalog.load_jsonl_str(&contents).expect("reload"), 1);
    assert!(catalog.get("custom/badge").is_some());
}
