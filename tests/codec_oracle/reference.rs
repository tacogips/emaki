#![allow(dead_code, unused_imports)]
mod canvas;
mod doc;
mod palette;
mod rich;

use std::io::{self, BufRead};

fn main() {
    let edit = std::env::args().nth(1).as_deref() == Some("--edit");
    for line in io::stdin().lock().lines() {
        match rich::from_json(&line.unwrap()) {
            Ok(mut env) => {
                if edit {
                    let change = doc::Edit::new(0, 0, "追記😀");
                    env.store.map_through_edit(&change);
                    env.text.insert_str(0, &change.insert);
                    let c = &mut env.canvases[0];
                    let a = c.camera.screen_to_world(canvas::Pt::new(12., 12.));
                    let b = c.camera.screen_to_world(canvas::Pt::new(42., 27.));
                    let id = c.add_shape(canvas::ShapeKind::Arrow { a, b }, None);
                    assert!(c.undo() && c.redo());
                    assert_eq!(c.shapes().last().unwrap().id, id);
                }
                let json = rich::to_json(&env);
                let reopened = rich::from_json(&json).unwrap();
                assert_eq!(rich::to_json(&reopened), json);
                println!("ok\t{json}");
            }
            Err(e) => println!("error\t{}\t{}", e.offset, e.message),
        }
    }
}
