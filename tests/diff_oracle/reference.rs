// Compile with the unmodified Rust baseline extracted into .raven.
mod diff;
use diff::{DiffOp, Hunk, align_hunk, apply_diff, myers_diff};
use std::io::{self, Write};

fn main() -> io::Result<()> {
    let mut out = io::BufWriter::new(io::stdout().lock());
    // Heap codes enumerate every binary word of length 0 through 6.
    let mut words: Vec<String> = (1..128u32).map(|mut n| {
        let mut s = String::new();
        while n != 1 {
            s.push(if n & 1 == 0 { 'a' } else { 'b' });
            n >>= 1;
        }
        s
    }).collect();
    words.extend(["abababababababab", "babababababababa", "abcabba", "cbabac",
                  "aaaaaabaaaaaa", "aaaabaaaaaaaa"].map(str::to_owned));
    for a in &words {
        for b in &words {
            let (left, right) = (a.as_bytes(), b.as_bytes());
            let ops = myers_diff(left, right, usize::MAX).unwrap();
            assert_eq!(apply_diff(&ops, left).unwrap(), right);
            let mut encoded = String::new();
            let mut cost = 0;
            for op in &ops {
                let (tag, byte) = match op {
                    DiffOp::Equal(x) => ('=', x),
                    DiffOp::Delete(x) => ('-', x),
                    DiffOp::Insert(x) => ('+', x),
                };
                cost += usize::from(tag != '=');
                encoded.push(tag);
                encoded.push(*byte as char);
            }
            if cost > 0 {
                assert!(myers_diff(left, right, cost-1).is_none());
            }
            assert_eq!(myers_diff(left, right, cost).unwrap(), ops);
            writeln!(out, "D,{a},{b},{cost},{encoded}")?;
        }
    }
    let bounds = [0, 1, 2, 5, usize::MAX-1, usize::MAX];
    for a in bounds {
        for b in bounds {
            for c in bounds {
                for d in bounds {
                    let h = align_hunk(Hunk { a_from:a, a_to:b, b_from:c, b_to:d });
                    writeln!(out, "H,{a},{b},{c},{d},{},{},{},{},{}",
                             h.paired, h.removed, h.added, h.a_fillers, h.b_fillers)?;
                }
            }
        }
    }
    out.flush()
}
