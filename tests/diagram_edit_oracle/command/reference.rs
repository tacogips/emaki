use emaki_diagram_core::{command::DiagramSession, model::DiagramDoc, shape::ShapeCatalog};

fn main() {
    let input = std::fs::read_to_string(std::env::args().nth(1).unwrap()).unwrap();
    let mut lines = input.lines();
    let catalog = ShapeCatalog::from_jsonl_str(lines.next().unwrap()).unwrap();
    let mut session = DiagramSession::new(DiagramDoc::new("doc", "Example"), catalog);
    for request in lines {
        let reply = session.execute_json(request)
            .unwrap_or_else(|e| serde_json::to_string(&e).unwrap());
        println!("{reply}");
    }
}
