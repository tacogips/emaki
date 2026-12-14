mod doc;
mod hop;
use doc::Document;
use hop::{HopKind, collect_hop_targets};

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
}
