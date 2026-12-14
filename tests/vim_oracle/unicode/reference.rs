// Derive ranges solely from the same compiler as the pinned Rust controller oracle.
use std::{env, fs};

fn ranges(label: &str, predicate: fn(char) -> bool) {
    println!("@(private)\n{label}_table := [?]Rune_Range{{");
    let mut start = None;
    for point in 0..=0x110000 {
        if char::from_u32(point).is_some_and(predicate) {
            start.get_or_insert(point);
        } else if let Some(from) = start.take() {
            println!("\t{{0x{from:X}, 0x{:X}}},", point - 1);
        }
    }
    println!("}}");
}

fn main() {
    println!("package vim\n\n// Derived by tests/vim_oracle/unicode/reference.rs from Rust Unicode {:?}.",
             char::UNICODE_VERSION);
    ranges("alpha", char::is_alphabetic);
    println!();
    ranges("number", char::is_numeric);
    let expected: Vec<u8> = (0..=0x10ffff).map(|point| {
        char::from_u32(point).map_or(255, |c| {
            u8::from(c.is_whitespace()) | (u8::from(c.is_alphanumeric()) << 1)
                | (u8::from(c == '_' || c.is_alphanumeric()) << 2)
        })
    }).collect();
    fs::write(env::args().nth(1).unwrap(), expected).unwrap();
}
