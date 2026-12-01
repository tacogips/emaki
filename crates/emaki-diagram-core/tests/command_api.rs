use emaki_diagram_core::command::{CommandErrorCode, DiagramSession};
use emaki_diagram_core::model::DiagramDoc;
use emaki_diagram_core::reducer::ReducerOp;
use emaki_diagram_core::shape::ShapeCatalog;
use serde_json::{Value, json};

fn catalog(with_port: bool) -> ShapeCatalog {
    let ports = if with_port {
        json!([{ "id": "p", "x": 10, "y": 20 }])
    } else {
        json!([])
    };
    let shape = json!({"k":"shape","v":1,"id":"rect","name":"Rectangle",
        "defaultSize":[100,100],"ports":ports,
        "pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0}]}]});
    ShapeCatalog::from_jsonl_str(&shape.to_string()).unwrap()
}

fn session() -> DiagramSession {
    DiagramSession::new(DiagramDoc::new("doc", "Example"), catalog(true))
}

fn run(session: &mut DiagramSession, value: Value) -> Value {
    serde_json::from_str(&session.execute_json(&value.to_string()).unwrap()).unwrap()
}

#[test]
fn wire_ops_round_trip_and_execute() {
    let ops = json!([
        {"op":"add_element","id":"element-one","ref":"a","shape":"rect","x":1,"y":2,"flipX":true,"flipY":false},
        {"op":"add_element","id":"element-two","ref":"b","shape":"rect","x":30,"y":40},
        {"op":"update_element","id":"a","flipY":true},
        {"op":"move_elements","ids":["a"],"dx":1,"dy":2},
        {"op":"add_connector","id":"connector-one","ref":"c","from":{"el":"a","port":"p"},"to":{"el":"b","port":"p"},"labelPos":0.5,"labelOffset":[1,2]},
        {"op":"update_connector","id":"c","to":{"pt":[5,6]},"labelPos":0.25,"labelOffset":[3,4]},
        {"op":"delete_connectors","ids":["c"]},
        {"op":"upsert_style","id":"style","style":{"fill":"red"}},
        {"op":"delete_style","id":"style"},
        {"op":"set_scene_meta","scene":"main","name":"Changed"},
        {"op":"delete_elements","ids":["b"],"mode":"detach"}
    ]);
    let typed: Vec<ReducerOp> = serde_json::from_value(ops).unwrap();
    let wire = serde_json::to_value(&typed).unwrap();
    let decoded: Vec<ReducerOp> = serde_json::from_value(wire.clone()).unwrap();
    assert_eq!(typed, decoded);
    let mut s = session();
    run(&mut s, json!({"cmd":"apply_ops","ops":wire}));
    assert_eq!(s.doc().elements.len(), 1);
    assert_eq!(s.doc().scenes[0].name, "Changed");
}

#[test]
fn batch_ref_history_and_atomic_error() {
    let mut s = session();
    run(
        &mut s,
        json!({"cmd":"apply_ops","ops":[
            {"op":"add_element","id":"abcdef-one","ref":"a","shape":"rect","x":0,"y":0},
            {"op":"add_element","id":"abcdef-two","ref":"b","shape":"rect","x":100,"y":0},
            {"op":"add_connector","id":"connector","from":{"el":"a","port":"p"},"to":{"el":"b","port":"p"}}
        ]}),
    );
    assert_eq!((s.doc().elements.len(), s.doc().connectors.len()), (2, 1));
    run(&mut s, json!({"cmd":"undo"}));
    assert!(s.doc().elements.is_empty());
    assert!(s.doc().connectors.is_empty());
    run(&mut s, json!({"cmd":"redo"}));
    let before = s.doc().clone();
    let err = s
        .execute_json(
            &json!({"cmd":"apply_ops","ops":[
                {"op":"move_elements","ids":["abcdef-one"],"dx":10,"dy":20},
                {"op":"add_connector","from":{"pt":[0,0]},"to":{"el":"abcdef-one","port":"missing"}}
            ]})
            .to_string(),
        )
        .unwrap_err();
    assert_eq!(
        (err.code, err.op_index, err.field.as_deref()),
        (CommandErrorCode::InvalidPort, Some(1), Some("to.port"))
    );
    assert_eq!(s.doc(), &before);
    run(&mut s, json!({"cmd":"undo"}));
    assert!(s.doc().elements.is_empty());
}

#[test]
fn structured_errors_prefixes_and_queries() {
    let mut s = session();
    run(
        &mut s,
        json!({"cmd":"apply_ops","ops":[
            {"op":"add_element","id":"abcdef-one","shape":"rect","x":0,"y":0},
            {"op":"add_element","id":"abcdef-two","shape":"rect","x":100,"y":0}
        ]}),
    );
    let err = s.execute_json(r#"{"cmd":"undo","bad":1}"#).unwrap_err();
    assert_eq!(
        (err.code, err.field.as_deref()),
        (CommandErrorCode::UnknownField, Some("bad"))
    );
    let err = s
        .execute_json(
            r#"{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":[],"dx":0,"dy":0,"bad":1}]}"#,
        )
        .unwrap_err();
    assert_eq!(
        (err.code, err.op_index, err.field.as_deref()),
        (CommandErrorCode::UnknownField, Some(0), Some("bad"))
    );
    let err = s
        .execute_json(r#"{"cmd":"apply_ops","ops":[{"op":"nonsense"}]}"#)
        .unwrap_err();
    assert_eq!(
        (err.code, err.op_index),
        (CommandErrorCode::UnknownOp, Some(0))
    );
    let before = s.doc().clone();
    let err = s.execute_json(r#"{"cmd":"apply_ops","ops":[{"op":"delete_connectors","ids":[]},{"op":"move_elements","ids":[],"dx":0}]}"#).unwrap_err();
    assert_eq!(
        (err.code, err.op_index, err.field.as_deref()),
        (CommandErrorCode::MissingField, Some(1), Some("dy"))
    );
    assert_eq!(s.doc(), &before);
    let err = s
        .execute_json(r#"{"cmd":"get_element","id":"abcdef"}"#)
        .unwrap_err();
    assert_eq!(err.code, CommandErrorCode::AmbiguousId);
    assert_eq!(err.candidates, ["abcdef-one", "abcdef-two"]);
    let detail = run(&mut s, json!({"cmd":"get_element","id":"abcdef-o"}));
    assert!(detail.to_string().contains("abcdef-one"));
    run(
        &mut s,
        json!({"cmd":"apply_ops","ops":[{"op":"update_element","id":"abcdef-o","x":12}]}),
    );
    assert_eq!(s.doc().elements[0].x, 12.0);
    assert!(
        run(&mut s, json!({"cmd":"list_shapes"}))
            .to_string()
            .contains("rect")
    );
    assert!(
        run(&mut s, json!({"cmd":"scene_outline"}))
            .to_string()
            .contains("abcdef")
    );
    assert!(
        run(&mut s, json!({"cmd":"export_svg"}))
            .to_string()
            .contains("<svg")
    );
    assert!(
        run(&mut s, json!({"cmd":"export_jsonl"}))
            .to_string()
            .contains("abcdef-one")
    );
    run(
        &mut s,
        json!({"cmd":"apply_ops","ops":[{"op":"delete_elements","ids":["abcdef-o"]}]}),
    );
    assert_eq!(s.doc().elements.len(), 1);
}

#[test]
fn catalog_reload_keeps_history_and_reports_stale_port() {
    let mut s = session();
    run(
        &mut s,
        json!({"cmd":"apply_ops","ops":[
            {"op":"add_element","id":"element","shape":"rect","x":0,"y":0},
            {"op":"add_connector","id":"connector","from":{"el":"element","port":"p"},"to":{"pt":[1,2]}}
        ]}),
    );
    let before = s.doc().clone();
    assert!(!s.replace_catalog(catalog(false)).is_empty());
    assert_eq!(s.doc(), &before);
    run(
        &mut s,
        json!({"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["element"],"dx":5,"dy":0}]}),
    );
    run(&mut s, json!({"cmd":"undo"}));
    assert_eq!(s.doc(), &before);
    run(&mut s, json!({"cmd":"redo"}));
    assert_eq!(s.doc().elements[0].x, 5.0);
}

#[test]
fn empty_fit_resets_camera_without_history() {
    let mut s = session();
    run(
        &mut s,
        json!({"cmd":"set_camera","panX":20,"panY":30,"zoom":2}),
    );
    let camera = run(
        &mut s,
        json!({"cmd":"fit_to_content","viewportW":800,"viewportH":600}),
    );
    assert_eq!(camera, json!({"panX":0.0,"panY":0.0,"zoom":1.0}));
    assert!(!s.can_undo());
}
