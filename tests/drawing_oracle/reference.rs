#![allow(dead_code)]
mod canvas;
mod palette;

use canvas::{CanvasCamera, CanvasDoc, Pt, ShapeKind::*};

fn main() {
    let a = Pt::new(13., -7.);
    let b = Pt::new(-9., 12.);
    // Each of the ten possible operations occurs in every position of
    // a four-step history. Check every intermediate state, including no-ops.
    for history in 0..10000 {
        let mut doc = CanvasDoc::new(0, "図形");
        let mut code = history;
        for step in 0..4 {
            let op = code % 10;
            code /= 10;
            let result = match op {
                0 => doc.add_shape(Freehand(vec![a, Pt::new(30., 20.), b]), None),
                1 => doc.add_shape(Rect { a, b }, None),
                2 => doc.add_shape(Ellipse { a: b, b: a }, None),
                3 => doc.add_shape(Line { a, b }, None),
                4 => doc.add_shape(Arrow { a: b, b: a }, None),
                5 => doc.add_shape(Text { origin: b, w: 13., h: 2., label: "見出し".into() }, None),
                6 => doc.delete_shape(1) as u64,
                7 => { doc.clear(); 0 }
                8 => doc.undo() as u64,
                9 => doc.redo() as u64,
                _ => unreachable!(),
            };
            // No ID exceeds 4 here, so the order and membership are recoverable.
            let ids = doc.shapes().iter().fold(0, |n, shape| n*10 + shape.id);
            print!("H,{step},{op},{result},{ids}");
            for point in [a, b, Pt::new(0., 0.), Pt::new(30., 20.), Pt::new(4., 14.), Pt::new(31., 21.)] {
                print!(",{}", doc.hit_test(point).unwrap_or(0));
            }
            println!();
        }
    }
    let values = [-100., -0.5, 0., 0.2, 1.25, 4., 8192.5];
    for x in values {
        for y in values {
            for z in values {
                let mut c = CanvasCamera { pan_x: 9.5, pan_y: -1.75, zoom: 1. };
                c.set_zoom(z);
                let screen = c.world_to_screen(Pt::new(x,y));
                let world = c.screen_to_world(Pt::new(x,y));
                print!("C");
                for f in [x, y, z, c.zoom, screen.x, screen.y, world.x, world.y] {
                    print!(",{}", f.to_bits());
                }
                println!();
            }
        }
    }
}
