use emaki_diagram_core::model::*;
use emaki_diagram_core::shape::*;
use emaki_diagram_core::svg::{SvgExportOptions, export_svg};

fn case1() -> String {
    let catalog = ShapeCatalog::from_jsonl_str(r#"{"k":"shape","v":1,"id":"s","name":"s","defaultSize":[100,100],"textRect":{"l":0,"t":0,"r":"w","b":"h"},"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0},{"op":"lnTo","x":"w","y":"h"}]}]}"#).unwrap();
    let mut doc = DiagramDoc::new("d", "D");
    doc.elements.push(serde_json::from_str(r#"{"id":"e","shape":"s","x":0,"y":0,"w":100,"h":100,"z":"a","labels":{"main":"<&>\"'"}}"#).unwrap());
    export_svg(&doc, &catalog, &SvgExportOptions::default())
}

fn case2a() -> String {
    let catalog = ShapeCatalog::from_jsonl_str(r#"{"k":"shape","v":1,"id":"s","name":"s","defaultSize":[100,100],"pathLst":[{"w":100,"h":100,"stroke":false,"cmds":[{"op":"moveTo","x":20,"y":30},{"op":"lnTo","x":40,"y":50}]}]}"#).unwrap();
    let mut doc = DiagramDoc::new("d", "D");
    doc.elements.push(serde_json::from_str(r#"{"id":"e","shape":"s","x":0,"y":0,"w":100,"h":100,"z":"a"}"#).unwrap());
    export_svg(&doc, &catalog, &SvgExportOptions { padding: 0.0, ..Default::default() })
}

fn case2b() -> String {
    let catalog = ShapeCatalog::from_jsonl_str(r#"{"k":"shape","v":1,"id":"s","name":"s","defaultSize":[100,100],"pathLst":[{"w":100,"h":100,"stroke":false,"cmds":[{"op":"moveTo","x":20,"y":30},{"op":"lnTo","x":40,"y":50}]}]}"#).unwrap();
    let mut doc = DiagramDoc::new("d", "D");
    doc.connectors.push(serde_json::from_str(r#"{"id":"c","from":{"pt":[0,0]},"to":{"pt":[100,0]},"heads":{"end":"bar"},"style":{"strokeWidth":2},"z":"a"}"#).unwrap());
    export_svg(&doc, &catalog, &SvgExportOptions { padding: 0.0, ..Default::default() })
}

fn case3_complex() -> String {
    let cat_str = concat!(
        r##"{"k":"shape","v":1,"id":"rich","name":"Rich","defaultSize":[100,100],"##,
        r##""styleDefaults":{"fill":"#808080","stroke":"#112233","strokeWidth":2.5},"##,
        r##""ports":[{"id":"r","x":"w","y":"vc","dir":0},{"id":"l","x":0,"y":"vc","dir":10800000}],"##,
        r##""labelSlots":[{"id":"top","rect":{"l":0,"t":0,"r":"w","b":3000}},{"id":"bot","rect":{"l":0,"t":7000,"r":"w","b":"h"}}],"##,
        r##""pathLst":["##,
        r##"{"w":100,"h":100,"fill":"lighten","cmds":[{"op":"moveTo","x":10,"y":10},{"op":"quadBezTo","cx":50,"cy":0,"x":90,"y":10},{"op":"cubicBezTo","c1x":100,"c1y":40,"c2x":100,"c2y":60,"x":90,"y":90},{"op":"arcTo","wR":20,"hR":15,"stAng":0,"swAng":13500000},{"op":"close"}]},"##,
        r##"{"w":100,"h":100,"fill":"darkenLess","stroke":false,"cmds":[{"op":"moveTo","x":20,"y":20},{"op":"lnTo","x":80,"y":80}]}"##,
        r##"]}"##
    );
    let catalog = ShapeCatalog::from_jsonl_str(cat_str).unwrap();
    let mut doc = DiagramDoc::new("d", "D");
    doc.styles.push(serde_json::from_str(r##"{"id":"p","extends":"c","style":{"stroke":"#445566","strokeCap":"ro\"und","strokeJoin":"mi<ter","strokeMiterLimit":4.5,"strokeDashArray":[3,1.5],"strokeDashOffset":0.25,"opacity":0.8,"color":"#a&b","fontSize":14,"fontFamily":"A'B"}}"##).unwrap());
    doc.styles.push(serde_json::from_str(r##"{"id":"c","extends":"p","style":{"stroke":"#778899"}}"##).unwrap());
    doc.elements.push(serde_json::from_str(r#"{"id":"e2","shape":"rich","x":200,"y":10,"w":80,"h":60,"rot":30,"flipX":true,"z":"a","class":"c","labels":{"bot":"B<>&\"'"},"locked":true}"#).unwrap());
    doc.elements.push(serde_json::from_str(r#"{"id":"e1","shape":"rich","x":10,"y":20,"w":100,"h":80,"z":"a","labels":{"top":"T"}}"#).unwrap());
    doc.elements.push(serde_json::from_str(r#"{"id":"miss","shape":"unknown","x":50,"y":150,"w":40,"h":30,"z":"b"}"#).unwrap());
    doc.elements.push(serde_json::from_str(r#"{"id":"hid","shape":"rich","x":0,"y":0,"w":10,"h":10,"z":"0","hidden":true}"#).unwrap());
    doc.connectors.push(serde_json::from_str(r#"{"id":"c1","from":{"el":"e1","port":"r"},"to":{"el":"e2","port":"l"},"routing":"orthogonal","avoid":true,"heads":{"start":"dot","end":"crow-foot"},"label":"L<&>","labelPos":0.25,"labelOffset":[5,-3],"z":"a","style":{"strokeWidth":-2}}"#).unwrap());
    doc.connectors.push(serde_json::from_str(r#"{"id":"c2","from":{"pt":[0,0]},"to":{"pt":[50,50]},"routing":"manual","waypoints":[[0.5,10]],"heads":{"start":"diamond","end":"diamond-open"},"z":"b"}"#).unwrap());
    export_svg(&doc, &catalog, &SvgExportOptions { scene: None, padding: 8.0, background: Some("bg\"<&>'".into()) })
}

fn main() {
    println!("CASE1:{}", case1());
    println!("CASE2A:{}", case2a());
    println!("CASE2B:{}", case2b());
    println!("CASE3:{}", case3_complex());
}
