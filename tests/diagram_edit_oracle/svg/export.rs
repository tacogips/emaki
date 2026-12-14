use emaki_diagram_core::{jsonl::parse_doc_jsonl, shape::ShapeCatalog, svg::{export_svg, SvgExportOptions}};

fn main() {
    let lib = include_str!("../../emaki-gpui/assets/shapes/flowchart.shapes.jsonl");
    let catalog = ShapeCatalog::from_jsonl_str(lib).unwrap();
    let opts = SvgExportOptions { background: Some("#fbfafa".into()), ..Default::default() };
    for file in std::env::args().skip(1) {
        let text = std::fs::read_to_string(file).unwrap();
        let doc = parse_doc_jsonl(&text).unwrap();
        println!("{}", export_svg(&doc, &catalog, &opts));
    }
}
