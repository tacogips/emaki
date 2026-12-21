mod doc;
mod hop;
use doc::Document;
use hop::{DEFAULT_HOP_KEYS, HopKind, HopSession, HopStep, assign_labels, collect_hop_targets};

// Session rows go to the file `sessions`, apart from the 4099 target rows on stdout.
// Pending steps with at most 130 targets are written in full as `0 count (pos len runes)*`.
// Larger ones are `3 count digest`, FNV-1a 64 over the same little endian stream.
fn session_text(n: usize) -> String {
    format!("漢{}", " word".repeat(n))
}

fn head_byte(h: usize) -> usize {
    if h == 0 { 0 } else { 4 + 5 * (h - 1) }
}

fn fnv(h: &mut u64, bytes: &[u8]) {
    for b in bytes {
        *h ^= *b as u64;
        *h = h.wrapping_mul(0x100000001b3);
    }
}

fn encode_step(step: &HopStep, full: bool) -> String {
    match step {
        HopStep::Pending(labels) if full => {
            let mut s = format!("0 {}", labels.len());
            for l in labels {
                let cs: Vec<char> = l.label.chars().collect();
                s += &format!(" {} {}", l.pos, cs.len());
                for c in cs {
                    s += &format!(" {}", c as u32);
                }
            }
            s
        }
        HopStep::Pending(labels) => {
            let mut h = 0xcbf29ce484222325u64;
            for l in labels {
                let cs: Vec<char> = l.label.chars().collect();
                fnv(&mut h, &(l.pos as u64).to_le_bytes());
                fnv(&mut h, &(cs.len() as u64).to_le_bytes());
                for c in cs {
                    fnv(&mut h, &(c as u32).to_le_bytes());
                }
            }
            format!("3 {} {}", labels.len(), h)
        }
        HopStep::Jump(p) => format!("1 {p}"),
        HopStep::Cancel => "2".to_string(),
    }
}

fn session_row(out: &mut String, index: usize, seed: u64, n: usize, head: usize, input: &[char]) {
    let text = session_text(n);
    std::fs::write(format!("hopinput-{index}"), &text).unwrap();
    let doc = Document::new(&text);
    let full = n <= 130;
    let mut hop = HopSession::new();
    let mut steps = vec![];
    let mut step = hop.start(&doc, 0, doc.line_count() + 2, head_byte(head), HopKind::Word, None);
    steps.push(encode_step(&step, full));
    let mut fed = vec![];
    for &c in input {
        if !matches!(step, HopStep::Pending(_)) {
            break;
        }
        step = hop.feed_char(c);
        fed.push(c as u32);
        steps.push(encode_step(&step, full));
    }
    if !matches!(step, HopStep::Pending(_)) {
        assert!(!hop.is_active());
    }
    out.push_str(&format!("{seed} {n} {head} {}", fed.len()));
    for c in fed {
        out.push_str(&format!(" {c}"));
    }
    for s in steps {
        out.push_str(" ; ");
        out.push_str(&s);
    }
    out.push('\n');
}

fn sessions() {
    let mut out = String::new();
    let mut rows = 0;
    let mut x = 0x0123456789abcdefu64;
    for i in 0..240 {
        x ^= x << 13;
        x ^= x >> 7;
        x ^= x << 17;
        let n = 3 + (x % 35) as usize;
        let rank = ((x >> 8) % n as u64) as usize;
        let label: Vec<char> = assign_labels(n, DEFAULT_HOP_KEYS)[rank].chars().collect();
        let input = match i % 4 {
            0 => vec![],
            1 => vec![label[0]],
            2 => label,
            _ => vec!['!'],
        };
        session_row(&mut out, rows, x, n, 0, &input);
        rows += 1;
    }
    let z = DEFAULT_HOP_KEYS.chars().last().unwrap();
    for n in [0usize, 1, 2, 25, 26, 27, 37, 50, 51, 52, 4095, 4096, 4097] {
        let m = n.min(4096);
        let big = n >= 4095;
        let mut heads = vec![0];
        if n > 0 && (!big || n == 4096) {
            heads.push(n);
        }
        for head in heads {
            let mut scripts: Vec<Vec<char>> = vec![vec![]];
            if m >= 2 {
                let labels = assign_labels(m, DEFAULT_HOP_KEYS);
                scripts.push(vec!['!']);
                scripts.push(vec![z]);
                scripts.push(vec![z, z]);
                if !big {
                    scripts.push(vec![z, 'd']);
                }
                let mut ranks = vec![0, m - 1];
                if !big {
                    ranks.extend([1, m / 2, m - 2]);
                }
                for r in ranks {
                    let cs: Vec<char> = labels[r].chars().collect();
                    scripts.push(vec![cs[0]]);
                    scripts.push(cs);
                }
            }
            let mut seen: Vec<Vec<char>> = vec![];
            for s in scripts {
                if !seen.contains(&s) {
                    session_row(&mut out, rows, 0, n, head, &s);
                    rows += 1;
                    seen.push(s);
                }
            }
        }
    }
    out.push_str(&format!("END {rows}\n"));
    std::fs::write("sessions", out).unwrap();
}

fn main() {
    let mut seed = 0x4e4f4b4fu32;
    let mut rand = |limit: usize| {
        seed = seed.wrapping_mul(1664525).wrapping_add(1013904223);
        (seed as usize >> 8) % limit
    };
    let glyphs = ["a", "A", "X", "猫", "🙂", "β", "2", "_", "!", " ", "\t", "\n", "\u{301}", "�"];
    let queries = ['a', 'A', '猫', '🙂', '2', 'β', '_', ' ', '�'];
    for i in 0..65 {
        let text = if i == 64 { "a ".repeat(8200) } else {
            (0..i*3).map(|_| glyphs[rand(glyphs.len())]).collect::<String>()
        };
        std::fs::write(format!("input-{i}"), &text).unwrap();
        let doc = Document::new(&text);
        let boundaries: Vec<_> = text.char_indices().map(|(j,_)| j)
            .chain([text.len()]).collect();
        for j in 0..if i == 64 { 3 } else { 64 } {
            let mode = j % 3;
            let kind = [HopKind::Word, HopKind::Line, HopKind::Char1][mode];
            let (from,to,cursor,q) = if i == 64 {
                (0,1,text.len()-2,'a')
            } else {
                let n = doc.line_count()+2;
                let (from,to) = if j%4 == 0 {(rand(n),rand(n))} else {(0,n)};
                (from,to,boundaries[rand(boundaries.len())],queries[rand(queries.len())])
            };
            let hits = collect_hop_targets(&doc,from,to,cursor,kind,Some(q));
            if i == 64 && mode != 1 {
                assert_eq!(hits.len(),4096);
                assert_eq!(hits[0],cursor-2);
            }
            print!("{i} {from} {to} {cursor} {mode} {} {}",q as u32,hits.len());
            for hit in hits {print!(" {hit}")}
            println!();
        }
    }
    sessions();
}
