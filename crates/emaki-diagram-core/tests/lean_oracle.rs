use std::io::Write;
use std::path::PathBuf;
use std::process::{Command, Stdio};

use emaki_diagram_core::model::{ConnectorEndpoint, DiagramDoc};
use emaki_diagram_core::reducer::{DiagramHistory, ReducerOp, apply_batch, redo, undo};
use emaki_diagram_core::shape::ShapeCatalog;
use serde_json::{Value, json};

fn catalog(with_port: bool) -> ShapeCatalog {
    let ports = if with_port {
        json!([{"id":"1","x":10,"y":20,"span":{"x1":0,"y1":20,"x2":20,"y2":20}}, {"id":"2","x":5,"y":5}])
    } else {
        json!([])
    };
    let shape = |id: &str, ports: Value| {
        json!({"k":"shape","v":1,"id":id,"name":id,"defaultSize":[100,100],"ports":ports,"pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0}]}]}).to_string()
    };
    ShapeCatalog::from_jsonl_str(&format!(
        "{}\n{}",
        shape("1", ports.clone()),
        shape("2", ports)
    ))
    .unwrap()
}

fn endpoint(ep: &ConnectorEndpoint) -> String {
    match ep {
        ConnectorEndpoint::Free { pt, .. } => format!("0 {} {}", pt[0] as i64, pt[1] as i64),
        ConnectorEndpoint::Attached { el, port, .. } => format!("1 {el} {port}"),
    }
}
fn dump(ok: bool, doc: &DiagramDoc, history: &DiagramHistory) -> String {
    let mut s = format!("{} {}", i32::from(ok), doc.elements.len());
    for e in &doc.elements {
        s.push_str(&format!(
            " {} {} {} {}",
            e.id, e.shape, e.x as i64, e.y as i64
        ));
    }
    s.push_str(&format!(" {}", doc.connectors.len()));
    for c in &doc.connectors {
        s.push_str(&format!(
            " {} {} {}",
            c.id,
            endpoint(&c.from),
            endpoint(&c.to)
        ));
    }
    s.push_str(&format!(" {} {}", history.undo_len(), history.redo_len()));
    s
}
fn batch(
    doc: &mut DiagramDoc,
    history: &mut DiagramHistory,
    cat: &ShapeCatalog,
    wire: Vec<Value>,
) -> bool {
    let ops: Vec<ReducerOp> = wire
        .into_iter()
        .map(|v| serde_json::from_value(v).unwrap())
        .collect();
    apply_batch(doc, history, cat, &ops).is_ok()
}

#[test]
fn diagram_reducer() {
    let path = std::env::var_os("EMAKI_ORACLE_PATH").map_or_else(
        || PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../proofs/.lake/build/bin/oracle"),
        PathBuf::from,
    );
    let mut child = match Command::new(&path)
        .arg("diagram_reducer")
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
    {
        Ok(child) => child,
        Err(e)
            if e.kind() == std::io::ErrorKind::NotFound
                && std::env::var("EMAKI_REQUIRE_ORACLE").as_deref() != Ok("1") =>
        {
            eprintln!("lean_oracle: SKIPPED family=diagram_reducer — oracle missing");
            return;
        }
        Err(e) => panic!("cannot start oracle {}: {e}", path.display()),
    };
    let mut cases = Vec::new();
    let mut seed = 0x1234_5678_9abc_def0_u64;
    for i in 0..260 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let x = (seed % 100) as i64 - 50;
        let y = ((seed >> 8) % 100) as i64 - 50;
        let mut doc = DiagramDoc::new("d", "d");
        let mut hist = DiagramHistory::default();
        let mut cat = catalog(true);
        // Two shapes, each with one spanned and one point-only port.
        let mut input =
            "2 1 2 1 10 20 1 0 20 20 20 2 5 5 0 0 0 0 0 2 2 1 10 20 1 0 20 20 20 2 5 5 0 0 0 0 0 10"
                .to_owned();
        let mut out = Vec::new();
        let ops = vec![
            json!({"op":"add_element","id":"1","shape":"1","x":x,"y":y,"w":100,"h":100}),
            json!({"op":"add_element","id":"2","shape":"1","x":0,"y":0,"w":100,"h":100}),
        ];
        input.push_str(&format!(
            " 8 2 0 1 1 {x} {y} 100 100 0 0 0 0 2 1 0 0 100 100 0 0 0"
        ));
        let ok = batch(&mut doc, &mut hist, &cat, ops);
        out.push(dump(ok, &doc, &hist));
        input.push_str(" 8 1 4 3 1 1 1 1 2500 0 30 40 0 0");
        let ok = batch(
            &mut doc,
            &mut hist,
            &cat,
            vec![
                json!({"op":"add_connector","id":"3","from":{"el":"1","port":"1","pos":0.25},"to":{"pt":[30,40]}}),
            ],
        );
        out.push(dump(ok, &doc, &hist));
        // Exercise the remaining Lean sub-operations in one atomic batch.
        input
            .push_str(" 8 5 5 3 1 1 1 1 2500 0 31 41 0 0 6 3 7 9 8 9 4 3 1 1 1 1 2500 0 30 40 0 0");
        let ok = batch(
            &mut doc,
            &mut hist,
            &cat,
            vec![
                json!({"op":"update_connector","id":"3","from":{"el":"1","port":"1","pos":0.25},"to":{"pt":[31,41]}}),
                json!({"op":"delete_connectors","ids":["3"]}),
                json!({"op":"upsert_style","id":"9","style":{}}),
                json!({"op":"delete_style","id":"9"}),
                json!({"op":"add_connector","id":"3","from":{"el":"1","port":"1","pos":0.25},"to":{"pt":[30,40]}}),
            ],
        );
        out.push(dump(ok, &doc, &hist));
        // An invalid port in the second operation must roll back the preceding move.
        input.push_str(" 8 2 2 2 7 8 4 4 1 2 2 1 2500 0 0 0 0 0");
        let ok = batch(
            &mut doc,
            &mut hist,
            &cat,
            vec![
                json!({"op":"move_elements","ids":["2"],"dx":7,"dy":8}),
                json!({"op":"add_connector","id":"4","from":{"el":"2","port":"2","pos":0.25},"to":{"pt":[0,0]}}),
            ],
        );
        out.push(dump(ok, &doc, &hist));
        input.push_str(&format!(" 8 1 1 1 2 {x} {y} 100 100 0 0 0"));
        let ok = batch(
            &mut doc,
            &mut hist,
            &cat,
            vec![json!({"op":"update_element","id":"1","shape":"2"})],
        );
        out.push(dump(ok, &doc, &hist));
        input.push_str(" 11 2 1 0 2 0");
        cat = catalog(false);
        out.push(dump(true, &doc, &hist));
        input.push_str(" 8 1 2 2 7 8");
        let ok = batch(
            &mut doc,
            &mut hist,
            &cat,
            vec![json!({"op":"move_elements","ids":["2"],"dx":7,"dy":8})],
        );
        out.push(dump(ok, &doc, &hist));
        let mode = i % 2;
        input.push_str(&format!(" 8 1 3 1 {mode}"));
        let ok = batch(
            &mut doc,
            &mut hist,
            &cat,
            vec![
                json!({"op":"delete_elements","ids":["1"],"mode":if mode == 0 {"cascade"} else {"detach"}}),
            ],
        );
        out.push(dump(ok, &doc, &hist));
        input.push_str(" 9");
        undo(&mut doc, &mut hist);
        out.push(dump(true, &doc, &hist));
        input.push_str(" 10");
        redo(&mut doc, &mut hist);
        out.push(dump(true, &doc, &hist));
        cases.push((input, out.join(" ; ")));
    }
    let mut stdin = child.stdin.take().unwrap();
    let input = cases
        .iter()
        .map(|(line, _)| format!("{line}\n"))
        .collect::<String>();
    let writer = std::thread::spawn(move || stdin.write_all(input.as_bytes()));
    let output = child.wait_with_output().unwrap();
    writer.join().unwrap().unwrap();
    assert!(output.status.success());
    let stdout = String::from_utf8(output.stdout).unwrap();
    let lines: Vec<_> = stdout.lines().collect();
    assert_eq!(lines.len(), cases.len());
    for (i, ((input, expected), actual)) in cases.iter().zip(lines).enumerate() {
        assert_eq!(actual, expected, "case={i} input={input}");
    }
    println!(
        "lean_oracle: COMPARED family=diagram_reducer cases={} mismatches=0",
        cases.len()
    );
}

#[test]
fn reducer_atomic_error_index_and_prefix() {
    use emaki_diagram_core::reducer::{ReducerErrorCode, resolve_id};
    use std::collections::BTreeMap;
    let mut doc = DiagramDoc::new("d", "d");
    let mut history = DiagramHistory::default();
    let cat = catalog(true);
    let ops: Vec<ReducerOp> = vec![
        json!({"op":"add_element","id":"abcdef-one","shape":"1","x":0,"y":0}),
        json!({"op":"add_element","id":"abcdef-two","shape":"1","x":0,"y":0}),
        json!({"op":"add_connector","id":"c","from":{"pt":[0,0]},"to":{"el":"abcdef-one","port":"missing"}}),
    ].into_iter().map(|v| serde_json::from_value(v).unwrap()).collect();
    let original = doc.clone();
    let original_history = history.clone();
    let err = apply_batch(&mut doc, &mut history, &cat, &ops).unwrap_err();
    assert_eq!(
        (err.code, err.op_index, err.field.as_deref()),
        (ReducerErrorCode::InvalidPort, Some(2), Some("to.port"))
    );
    assert_eq!(doc, original);
    assert_eq!(history, original_history);
    apply_batch(&mut doc, &mut history, &cat, &ops[..2]).unwrap();
    let refs = BTreeMap::new();
    assert_eq!(
        resolve_id(&doc, &refs, "abcdef-o", "id", None).unwrap(),
        "abcdef-one"
    );
    assert_eq!(
        resolve_id(&doc, &refs, "abcde", "id", None)
            .unwrap_err()
            .code,
        ReducerErrorCode::NotFound
    );
    let err = resolve_id(&doc, &refs, "abcdef", "id", None).unwrap_err();
    assert_eq!(err.code, ReducerErrorCode::AmbiguousId);
    assert_eq!(err.candidates, ["abcdef-one", "abcdef-two"]);
}

#[test]
fn reducer_stale_port_detach_and_history() {
    let mut doc = DiagramDoc::new("d", "d");
    let mut history = DiagramHistory::default();
    assert!(batch(
        &mut doc,
        &mut history,
        &catalog(true),
        vec![
            json!({"op":"add_element","id":"1","shape":"1","x":10,"y":20}),
            json!({"op":"add_connector","id":"2","from":{"el":"1","port":"1"},"to":{"pt":[0,0]}}),
        ]
    ));
    let stale = catalog(false);
    assert!(batch(
        &mut doc,
        &mut history,
        &stale,
        vec![json!({"op":"update_element","id":"1","shape":"1"})]
    ));
    assert!(batch(
        &mut doc,
        &mut history,
        &ShapeCatalog::new(),
        vec![json!({"op":"update_element","id":"1","shape":"1"})]
    ));
    assert!(batch(
        &mut doc,
        &mut history,
        &stale,
        vec![json!({"op":"delete_elements","ids":["1"],"mode":"detach"})]
    ));
    assert!(
        matches!(&doc.connectors[0].from, ConnectorEndpoint::Free { pt, .. } if *pt == [60.0, 70.0])
    );
    assert!(undo(&mut doc, &mut history));
    assert!(redo(&mut doc, &mut history));
    assert!(
        matches!(&doc.connectors[0].from, ConnectorEndpoint::Free { pt, .. } if *pt == [60.0, 70.0])
    );
}
