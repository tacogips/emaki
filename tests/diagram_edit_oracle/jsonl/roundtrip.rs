use emaki_diagram_core::jsonl::{parse_doc_jsonl, serialize_doc_jsonl};

fn main() {
    let text = std::fs::read_to_string(std::env::args_os().nth(1).unwrap()).unwrap();
    let doc = parse_doc_jsonl(&text).unwrap();
    print!("{}", serialize_doc_jsonl(&doc));
}
