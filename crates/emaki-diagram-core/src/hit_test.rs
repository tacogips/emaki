//! Geometry primitives for diagram hit testing.

/// The item selected by a point hit test.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HitTarget {
    Element(String),
    Connector(String),
}

/// Minimum screen-space tolerance used for stroked paths.
pub const HIT_SLOP_PX: f64 = 6.0;

/// Test whether a point lies inside a polygon using the even-odd rule.
#[must_use]
pub fn point_in_polygon_evenodd(x: f64, y: f64, poly: &[(f64, f64)]) -> bool {
    if poly.len() < 3 {
        return false;
    }
    let mut inside = false;
    let mut previous = poly[poly.len() - 1];
    for &current in poly {
        if (current.1 > y) != (previous.1 > y)
            && x < (previous.0 - current.0) * (y - current.1) / (previous.1 - current.1) + current.0
        {
            inside = !inside;
        }
        previous = current;
    }
    inside
}

/// Return the Euclidean distance to a finite segment, including degenerate segments.
#[must_use]
pub fn point_to_segment_dist(px: f64, py: f64, ax: f64, ay: f64, bx: f64, by: f64) -> f64 {
    let (dx, dy) = (bx - ax, by - ay);
    let length_squared = dx * dx + dy * dy;
    if length_squared == 0.0 {
        return (px - ax).hypot(py - ay);
    }
    let t = (((px - ax) * dx + (py - ay) * dy) / length_squared).clamp(0.0, 1.0);
    (px - (ax + t * dx)).hypot(py - (ay + t * dy))
}

/// Hit-test a transformed element against its filled and stroked outlines.
pub fn hit_test_element(
    el: &crate::model::Element,
    eval: &crate::eval::EvaluatedShape,
    stroke_width: f64,
    wx: f64,
    wy: f64,
    zoom: f64,
) -> bool {
    let (x, y) = crate::port::inverse_transform_f64(
        el.x, el.y, el.w, el.h, el.rot, el.flip_x, el.flip_y, wx, wy,
    );
    let slop = (stroke_width.max(0.0) / 2.0).max(HIT_SLOP_PX / zoom.max(0.000001));
    if x < -slop || y < -slop || x > el.w + slop || y > el.h + slop {
        return false;
    }
    for path in &eval.local_paths {
        let contours = crate::eval::flatten_path(&path.cmds);
        let mut inside = false;
        for (points, closed) in contours {
            if path.fill != crate::shape::PathFillMode::None
                && closed
                && point_in_polygon_evenodd(x, y, &points)
            {
                inside = !inside;
            }
            if path.stroke {
                for pair in points.windows(2) {
                    if point_to_segment_dist(x, y, pair[0].0, pair[0].1, pair[1].0, pair[1].1)
                        <= slop
                    {
                        return true;
                    }
                }
                if closed && points.len() > 1 {
                    let first = points[0];
                    let last = points[points.len() - 1];
                    if point_to_segment_dist(x, y, first.0, first.1, last.0, last.1) <= slop {
                        return true;
                    }
                }
            }
        }
        if inside {
            return true;
        }
    }
    false
}

/// Select the topmost visible item at a world-space point.
pub fn hit_test_point(
    doc: &crate::model::DiagramDoc,
    catalog: &crate::shape::ShapeCatalog,
    spatial: &crate::spatial::SpatialIndex,
    scene_id: &str,
    wx: f64,
    wy: f64,
    zoom: f64,
) -> Option<HitTarget> {
    let slop = HIT_SLOP_PX / zoom.max(0.000001);
    let obstacles: Vec<_> = doc
        .elements
        .iter()
        .filter(|el| {
            !el.hidden && el.scene.as_deref().unwrap_or(doc.default_scene_id()) == scene_id
        })
        .map(|el| crate::eval::element_world_aabb(el, 0.0))
        .collect();
    for id in spatial.query_point(wx, wy, slop).into_iter().rev() {
        if let Some(el) = doc.elements.iter().find(|el| {
            el.id == id
                && !el.hidden
                && el.scene.as_deref().unwrap_or(doc.default_scene_id()) == scene_id
        }) {
            let def = catalog.get(&el.shape);
            let evaluated = def.map_or_else(
                || crate::eval::fallback_shape(el),
                |def| crate::eval::evaluate_shape(def, el),
            );
            let style = doc.resolve_style(
                def.and_then(|d| d.style_defaults.as_ref()),
                el.class.as_deref(),
                el.style.as_ref(),
            );
            if hit_test_element(
                el,
                &evaluated,
                style.stroke_width.unwrap_or(1.0),
                wx,
                wy,
                zoom,
            ) {
                return Some(HitTarget::Element(id));
            }
        }
        if let Some(conn) = doc.connectors.iter().find(|conn| {
            conn.id == id && conn.scene.as_deref().unwrap_or(doc.default_scene_id()) == scene_id
        }) {
            let route = crate::routing::route_connector(doc, catalog, conn, &obstacles);
            let style = doc.resolve_style(None, conn.class.as_deref(), conn.style.as_ref());
            let tolerance = slop.max(style.stroke_width.unwrap_or(1.0) / 2.0);
            if route.points.windows(2).any(|pair| {
                point_to_segment_dist(wx, wy, pair[0].0, pair[0].1, pair[1].0, pair[1].1)
                    <= tolerance
            }) {
                return Some(HitTarget::Connector(id));
            }
        }
    }
    None
}

/// Return visible elements whose indexed bounds intersect the marquee.
pub fn marquee_select(
    doc: &crate::model::DiagramDoc,
    spatial: &crate::spatial::SpatialIndex,
    scene_id: &str,
    rect: crate::spatial::WorldRect,
) -> Vec<String> {
    spatial
        .query_rect(rect)
        .into_iter()
        .filter(|id| {
            doc.elements.iter().any(|el| {
                &el.id == id
                    && !el.hidden
                    && el.scene.as_deref().unwrap_or(doc.default_scene_id()) == scene_id
            })
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hit_test_diamond_and_empty_polygon() {
        let diamond = [(50.0, 0.0), (100.0, 50.0), (50.0, 100.0), (0.0, 50.0)];
        assert!(point_in_polygon_evenodd(50.0, 50.0, &diamond));
        assert!(!point_in_polygon_evenodd(5.0, 5.0, &diamond));
        assert!(!point_in_polygon_evenodd(0.0, 0.0, &[]));
    }

    #[test]
    fn hit_test_element_diamond_outline() {
        let def: crate::shape::ShapeDef = serde_json::from_str(r#"{"v":1,"id":"diamond","name":"Diamond","defaultSize":[100,100],"pathLst":[{"w":100,"h":100,"stroke":false,"cmds":[{"op":"moveTo","x":50,"y":0},{"op":"lnTo","x":100,"y":50},{"op":"lnTo","x":50,"y":100},{"op":"lnTo","x":0,"y":50},{"op":"close"}]}]}"#).expect("shape");
        let el: crate::model::Element = serde_json::from_str(
            r#"{"id":"e","shape":"diamond","x":0,"y":0,"w":100,"h":100,"z":"a"}"#,
        )
        .expect("element");
        let eval = crate::eval::evaluate_shape(&def, &el);
        assert!(hit_test_element(&el, &eval, 0.0, 50.0, 50.0, 1.0));
        assert!(!hit_test_element(&el, &eval, 0.0, 5.0, 5.0, 1.0));
    }

    #[test]
    fn hit_test_scene_order_and_marquee() {
        use crate::{
            model::{DiagramDoc, Element},
            shape::ShapeCatalog,
            spatial::{SpatialIndex, WorldRect},
        };
        let mut doc = DiagramDoc::new("d", "D");
        for (id, z, hidden) in [("a", "1", false), ("b", "2", false), ("c", "3", true)] {
            let mut el: Element = serde_json::from_str(&format!(
                r#"{{"id":"{id}","shape":"missing","x":0,"y":0,"w":100,"h":100,"z":"{z}"}}"#
            ))
            .expect("element");
            el.hidden = hidden;
            doc.elements.push(el);
        }
        let mut index = SpatialIndex::new();
        for el in &doc.elements {
            index.upsert(
                el.id.clone(),
                el.z.clone(),
                WorldRect::from_xywh(0.0, 0.0, 100.0, 100.0),
            );
        }
        let catalog = ShapeCatalog::new();
        assert_eq!(
            hit_test_point(&doc, &catalog, &index, "main", 0.0, 50.0, 1.0),
            Some(HitTarget::Element("b".into()))
        );
        assert_eq!(
            marquee_select(
                &doc,
                &index,
                "main",
                WorldRect::from_xywh(0.0, 0.0, 10.0, 10.0)
            ),
            ["a", "b"]
        );
        assert!(
            marquee_select(
                &doc,
                &index,
                "other",
                WorldRect::from_xywh(0.0, 0.0, 10.0, 10.0)
            )
            .is_empty()
        );
    }

    #[test]
    fn hit_test_rotated_rectangle() {
        let def: crate::shape::ShapeDef = serde_json::from_str(r#"{"v":1,"id":"rect","name":"Rect","defaultSize":[100,100],"pathLst":[{"w":100,"h":100,"stroke":false,"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":100,"y":0},{"op":"lnTo","x":100,"y":100},{"op":"lnTo","x":0,"y":100},{"op":"close"}]}]}"#).expect("shape");
        let el: crate::model::Element = serde_json::from_str(
            r#"{"id":"e","shape":"rect","x":0,"y":0,"w":100,"h":100,"rot":45,"z":"a"}"#,
        )
        .expect("element");
        let evaluated = crate::eval::evaluate_shape(&def, &el);
        assert!(hit_test_element(&el, &evaluated, 1.0, 50.0, 50.0, 1.0));
        assert!(!hit_test_element(&el, &evaluated, 1.0, 0.0, 0.0, 1.0));
    }

    #[test]
    fn hit_test_rotated_open_stroke() {
        let def: crate::shape::ShapeDef = serde_json::from_str(r#"{"v":1,"id":"line","name":"Line","defaultSize":[100,100],"pathLst":[{"w":100,"h":100,"fill":"none","cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":100,"y":0}]}]}"#).expect("shape");
        let el: crate::model::Element = serde_json::from_str(
            r#"{"id":"e","shape":"line","x":0,"y":0,"w":100,"h":100,"rot":90,"z":"a"}"#,
        )
        .expect("element");
        let evaluated = crate::eval::evaluate_shape(&def, &el);
        assert!(hit_test_element(&el, &evaluated, 1.0, 98.0, 50.0, 1.0));
        assert!(!hit_test_element(&el, &evaluated, 1.0, 50.0, 50.0, 1.0));
    }

    #[test]
    fn hit_test_segment_projection_and_degenerate_segment() {
        assert_eq!(point_to_segment_dist(5.0, 3.0, 0.0, 0.0, 10.0, 0.0), 3.0);
        assert_eq!(point_to_segment_dist(13.0, 4.0, 0.0, 0.0, 10.0, 0.0), 5.0);
        assert_eq!(point_to_segment_dist(3.0, 4.0, 0.0, 0.0, 0.0, 0.0), 5.0);
    }
}
