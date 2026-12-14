pub mod input;
mod kit { pub use crate::input; }
include!("history.rs");
mod commands;
use commands::{InlineStyle,RichCommands};
use emaki_core::{doc::Selection, rich::{BlockAlign,MediaKind}};

fn main() {
    let mut random = 0xcafef00d_u64;
    for trial in 0..64 {
        let mut c = RichCommands::new("日本語🙂\n文".to_owned(), RichStore::new());
        for step in 0..72 {
            random = random.wrapping_mul(6364136223846793005).wrapping_add(1);
            let op = if step < 13 {step} else if step < 21 { [17,9,10,0,18,9,12,19][step-13] } else {((random >> 32) % 17) as usize};
            let n = c.engine.doc().len();
            let applied = match op {
                0 => { c.engine.set_selection(Selection{anchor:n,head:0}); true }
                1 => c.toggle_style(InlineStyle::Bold),
                2 => c.toggle_style(InlineStyle::Italic),
                3 => c.set_block_align(BlockAlign::Center),
                4 => { c.engine.set_selection(Selection::cursor(n)); true }
                5 => c.insert_element(MediaKind::Image{src:"絵.png".into(),alt:"図".into()}),
                6 => c.insert("語🙂"),
                7 => c.replace_ime(None,"に",Some(Some(0..1))),
                8 => c.replace_ime(None,"日本",None),
                9 => c.undo(),
                10 => c.redo(),
                11 => c.insert("\nA"),
                12 => c.load_json(&c.to_json()).is_ok(),
                13 => c.toggle_style(InlineStyle::Underline),
                14 => c.toggle_style(InlineStyle::Strike),
                15 => c.replace_ime(Some(0..1),"文",None),
                17 => {
                    let ok = c.insert_element(MediaKind::Canvas { canvas_id: 42, title:"図".into() });
                    c.canvases.push(emaki_core::canvas::CanvasDoc::new(42, "図"));
                    ok
                }
                18 => c.insert(""),
                19 => c.replace_ime(Some(4..5),"新",Some(None)),
                _ => { input::unmark_text(&mut c.engine); true }
            };
            let s = c.engine.selection();
            let m = input::marked_text_range(&c.engine);
            let marked = m.is_some();
            let m = m.unwrap_or(0..0);
            println!("{trial}\t{step}\t{op}\t{applied}\t{}\t{}\t{marked}\t{}\t{}\t{}\t{}\t{}",
                s.anchor,s.head,m.start,m.end,c.history.undo.len(),c.history.redo.len(),c.to_json());
        }
    }
}
