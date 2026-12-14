use std::io::{self, BufRead};
fn main() {
    for line in io::stdin().lock().lines() {
        let line = line.unwrap();
        let t = line.trim();
        if t.is_empty() {
            continue;
        }
        let bits = u64::from_str_radix(t.trim_start_matches("0x"), 16).unwrap();
        let v = f64::from_bits(bits);
        if v.is_finite() {
            println!("{t} {v}");
        }
    }
}
