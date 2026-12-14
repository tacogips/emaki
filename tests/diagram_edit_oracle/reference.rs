use emaki_diagram_core::{command::DiagramSession, model::{DiagramDoc,ConnectorEndpoint}, shape::ShapeCatalog};
use serde_json::json;

fn main() {
    let shape = json!({"k":"shape","v":1,"id":"rect","name":"Rectangle",
        "defaultSize":[100,50],"ports":[{"id":"p","x":10,"y":20}],
        "pathLst":[{"cmds":[{"op":"moveTo","x":0,"y":0}]}]});
    for seed in 0..64u32 {
        let mut s = DiagramSession::new(DiagramDoc::new("doc","Title"),
            ShapeCatalog::from_jsonl_str(&shape.to_string()).unwrap());
        let mut rng = seed;
        for i in 0..48 {
            rng = rng.wrapping_mul(1664525).wrapping_add(1013904223);
            let code = if i < 9 {i} else {(rng >> 16) % 16};
            let x = ((rng >> 8) % 301) as i32 - 150;
            let ops = match code {
                0 => json!([
                    {"op":"add_element","id":"abcdef-one","ref":"a","shape":"rect","x":x,"y":2},
                    {"op":"add_element","id":"abcdef-two","ref":"b","shape":"rect","x":30,"y":40},
                    {"op":"add_connector","id":"edge","from":{"el":"a","port":"p"},"to":{"el":"b","port":"p"}}
                ]),
                1 => json!([{"op":"move_elements","ids":["abcdef-o","abcdef-one"],"dx":x,"dy":2}]),
                2 => json!([{"op":"update_element","id":"abcdef-t","x":x,"flipX":true}]),
                3 => json!([{"op":"update_connector","id":"edge","labelPos":0.25,"to":{"pt":[5,6]}}]),
                4 => json!([{"op":"upsert_style","id":"style","style":{"fill":"red"}}]),
                5 => json!([{"op":"set_scene_meta","scene":"main","name":"日本語"}]),
                6 => json!([{"op":"update_element","id":"abcdef-one","y":x},
                            {"op":"move_elements","ids":["abcdef"],"dx":1,"dy":0}]),
                7 => json!([{"op":"delete_elements","ids":["abcdef-two"],"mode":"detach"}]),
                8 | 9 => json!([]),
                10 => json!([{"op":"delete_style","id":"style"}]),
                11 => json!([{"op":"delete_connectors","ids":["edge"]}]),
                12 => json!([{"op":"delete_elements","ids":["abcdef-one"],"mode":"cascade"}]),
                13 => json!([{"op":"add_element","id":"abcdef-two","shape":"rect","x":x,"y":2}]),
                14 => json!([{"op":"add_element","id":"abcdef-one","shape":"rect","x":x,"y":2}]),
                _ => json!([]),
            };
            let cmd = match code {
                8 => json!({"cmd":"undo"}),
                9 => json!({"cmd":"redo"}),
                _ => json!({"cmd":"apply_ops","ops":ops}),
            };
            let failed = match s.execute_json(&cmd.to_string()) {
                Ok(_) => -1,
                Err(e) => {
                    print!("{:?} ", e.code);
                    e.op_index.map_or(-2, |n| n as i32)
                }
            };
            let d = s.doc();
            print!("{} {} {} {} {} {} {}",code,failed,s.can_undo(),s.can_redo(),
                   d.scenes[0].name,d.styles.len(),d.elements.len());
            for e in &d.elements {
                print!(" {} {} {} {}", e.id, e.x.to_bits(), e.y.to_bits(), e.flip_x);
            }
            for c in &d.connectors {
                print!(" {} {}", c.id, c.label_pos.unwrap_or(-1.).to_bits());
                for ep in [&c.from, &c.to] {
                    match ep {
                        ConnectorEndpoint::Attached { el, port, .. } => print!(" {el}/{port}"),
                        ConnectorEndpoint::Free { pt, .. } => print!(" {}:{}", pt[0].to_bits(), pt[1].to_bits()),
                    }
                }
            }
            println!();
        }
    }
}
