#![allow(dead_code)]
mod doc;
mod stream;
mod vim;
use std::io::{self, BufRead};
use stream::StreamState;

fn hex(s: &str) -> String {
    s.bytes().map(|b| format!("{b:02x}")).collect()
}

fn main() {
    let mut state = StreamState::default();
    for line in io::stdin().lock().lines() {
        let line = line.unwrap();
        let mut parts = line.split(',');
        let [op, a, b, anchor, head] =
            std::array::from_fn(|_| parts.next().unwrap().parse::<usize>().unwrap());
        let text = parts.next().unwrap();
        let bytes = (0..text.len()).step_by(2)
            .map(|i| u8::from_str_radix(&text[i..i+2], 16).unwrap()).collect();
        let text = String::from_utf8(bytes).unwrap();
        let mut id = None;
        match op {
            0 => state = StreamState::default(),
            1 => state.edit_composer(&doc::Edit::new(a, b, text), doc::Selection{anchor, head}),
            2 => id = state.submit_composer(),
            3 => id = Some(state.start_stream()),
            4 => state.append_stream_by_id(a as u64, &text),
            5 => state.finish_stream_by_id(a as u64),
            6 => state.navigate_history(a),
            _ => unreachable!(),
        }
        assert!(state.is_well_formed());
        print!("{}:{}:{}:{}:{}:{}:{}", id.map_or(-1, |i| i as i64),
               state.next_id, hex(&state.composer), state.selection.anchor,
               state.selection.head, state.nav_index.map_or(-1, |i| i as i64),
               state.vim_mode.label());
        for entry in &state.entries {
            print!("|{}:{:?}:{}:{}", entry.id, entry.role, entry.streaming, hex(&entry.content));
        }
        println!();
    }
}
