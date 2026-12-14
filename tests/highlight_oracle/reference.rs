#![allow(dead_code)]
mod doc;
mod highlight;
use highlight::{IncrementalHighlighter, LanguageId, start_state, tokenize_line};
use std::{env, fs};

fn main() {
    offscreen();
    for path in env::args().skip(1) {
        let lang = LanguageId::from_filename(&path);
        let doc = doc::Document::new(fs::read_to_string(path).unwrap());
        let mut incremental = IncrementalHighlighter::new(lang);
        let mut state = start_state(lang);
        for start in (0..doc.line_count()).step_by(17) {
            let end = (start + 17).min(doc.line_count());
            let batch = incremental.tokens_for_lines(&doc, start, end);
            assert_eq!(batch.len(), end-start);
            for (i, actual) in batch.iter().enumerate() {
                let line = start+i;
                let (expected, next) = tokenize_line(lang, doc.line_text(line), &state);
                assert_eq!(*actual, expected);
                state = next;
                print!("{} {}", lang.name(), line);
                for t in actual {
                    print!(" {}:{}:{}", t.from, t.to, t.tag);
                }
                println!();
            }
        }
    }
}

// Always derive the far viewport from a full scan, bypassing Rust checkpoints.
fn offscreen() {
    let mut doc = doc::Document::new("let price = 100; // 円\n".repeat(4300));
    let pos = doc.line_col_to_offset(10, 0);
    let shifted = "\n".repeat(32);
    for (phase, (remove, insert)) in [(0, ""), (0, "/*"), (2, ""), (0, &shifted[..]), (32, "")].iter().enumerate() {
        if phase > 0 {
            assert!(doc.apply_edit(&doc::Edit::new(pos, pos + remove, *insert)));
        }
        let mut state = start_state(LanguageId::Rust);
        for line in 0..4020 {
            let (tokens, next) = tokenize_line(LanguageId::Rust, doc.line_text(line), &state);
            state = next;
            if line >= 4001 {
                print!("edit{} {}", phase, line);
                for t in tokens {
                    print!(" {}:{}:{}", t.from, t.to, t.tag);
                }
                println!();
            }
        }
    }
}
