#![allow(dead_code)]
mod doc;
mod vim;

use doc::{Document, Selection};
use std::io::{self, BufRead};
use vim::{VimController, VimEffect};

fn hex(s: &str) -> String {
    s.bytes().map(|x| format!("{x:02x}")).collect()
}

fn decode(s: &str) -> String {
    String::from_utf8((0..s.len()).step_by(2)
        .map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()).unwrap()
}

fn main() {
    let mut controller = VimController::new();
    for line in io::stdin().lock().lines() {
        let line = line.unwrap();
        let mut cols = line.split(',');
        let [op, ctrl, anchor, head] =
            std::array::from_fn(|_| cols.next().unwrap().parse::<usize>().unwrap());
        let key = decode(cols.next().unwrap());
        let text = decode(cols.next().unwrap());
        assert!(text.is_char_boundary(anchor) && text.is_char_boundary(head));
        let doc = Document::new(text);
        let mut result = (false, VimEffect::None);
        match op {
            0 => controller = VimController::new(),
            1 => result = controller.handle_key(&key, ctrl != 0, &doc, Selection {anchor, head}),
            2 => controller.handle_escape(),
            3 => controller.on_document_boundary(),
            4 => controller.blur(),
            5 => controller.tap_mode(),
            _ => unreachable!(),
        }
        let snap = controller.snapshot();
        let prompt = snap.prompt.map_or("-".to_owned(), |(kind, buf)| {
            format!("{}{}", kind.prefix(), hex(&buf))
        });
        let message = snap.message.as_deref().map(hex).unwrap_or_else(|| "-".into());
        print!("{},{},{},{},{},{},{},{},", result.0 as u8, snap.mode as u8,
               hex(snap.label), hex(&snap.pending), prompt, message,
               snap.cursor_shape as u8, controller.allows_text_input() as u8);
        match result.1 {
            VimEffect::None => println!("none"),
            VimEffect::Move(s) => println!("move,{},{}", s.anchor, s.head),
            VimEffect::Replace{from, to, insert, next_sel} =>
                println!("replace,{from},{to},{},{},{}", hex(&insert), next_sel.anchor, next_sel.head),
            VimEffect::Undo => println!("undo"),
            VimEffect::Redo => println!("redo"),
            VimEffect::ExCommand{name, args} => println!("ex,{},{}", hex(&name), hex(&args)),
        }
    }
}
