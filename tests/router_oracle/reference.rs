use emaki_diagram_core::{model::DiagramDoc, routing::route_connector, shape::ShapeCatalog};
use serde_json::json;
use std::io::{self, BufRead};

fn main() {
    // Card catalogue from the Bukko knowledge canvas.
    let catalog = ShapeCatalog::from_jsonl_str(r#"{"k":"shape","v":1,"id":"bukko-card","name":"card","defaultSize":[100,100],"ports":[{"id":"left","x":0,"y":"vc","dir":10800000},{"id":"right","x":"w","y":"vc","dir":0},{"id":"top","x":"hc","y":0,"dir":16200000},{"id":"bottom","x":"hc","y":"h","dir":5400000}],"pathLst":[{"cmds":[]}]}"#).unwrap();
    let mut seen = std::collections::BTreeSet::new();
    let mut count = 0;
    let points_only = std::env::args().nth(1).as_deref() == Some("--points-only");
    for line in io::stdin().lock().lines() {
        let line = line.unwrap();
        let mut words = line.split_ascii_whitespace();
        let (p, q) = (words.next().unwrap(), words.next().unwrap());
        let v: Vec<f64> = words.map(|w| w.parse().unwrap()).collect();
        let el = |i: usize, id: &str| json!({"id":id,"shape":"bukko-card","x":v[i],"y":v[i+1],"w":v[i+2],"h":v[i+3],"z":id});
        let doc: DiagramDoc = serde_json::from_value(json!({
            "id":"doc", "v":1, "title":"port oracle", "elements":[el(0,"a"),el(4,"b")],
            "connectors":[{"id":"c","from":{"el":"a","port":p},"to":{"el":"b","port":q},"routing":"orthogonal","axis":"auto","z":"c"}]
        })).unwrap();
        let r = route_connector(&doc, &catalog, &doc.connectors[0], &[]);
        assert!(r.stale_port_warning.is_none());
        assert_eq!(v[8], r.points.len() as f64, "{line}");
        let mut expected = vec![];
        for (x, y) in r.points {
            expected.extend([x, y]);
        }
        if !points_only {
            for (x, y) in [r.start_dir, r.end_dir, r.label_pos] {
                expected.extend([x, y]);
            }
            expected.extend([r.aabb.min_x, r.aabb.min_y, r.aabb.max_x, r.aabb.max_y]);
        }
        assert_eq!(v.len(), 9 + expected.len());
        for (i, (a, b)) in v[9..].iter().zip(expected).enumerate() {
            assert!(
                (a - b).abs() <= 1e-9,
                "row {count}, component {i}: {a} vs Rust {b}, {line}"
            );
        }
        seen.insert((p.to_string(), q.to_string()));
        count += 1;
    }
    assert_eq!(seen.len(), 16);
    assert_eq!(count, 1024);
    println!(
        "All {count} routes agree with Rust across {} ordered port pairs.",
        seen.len()
    );
}
