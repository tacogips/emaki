use super::compare;
use emaki_core::doc::Selection;
use emaki_core::heightmap::{BlockEntry, Heightmap, LineRegion};
use emaki_core::history::{History, HistoryEntry};

#[test]
fn history() {
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..220 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let budget = if i == 0 { 0 } else { (seed as usize % 500) + 1 };
        let mut h = History::new(budget);
        let mut ops = Vec::new();
        for _ in 0..12 {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            let op = match seed % 6 {
                0 => 0,
                1 => 1,
                _ => 2 + (seed as usize >> 8) % 178,
            };
            ops.push(op);
            match op {
                0 => {
                    h.undo();
                }
                1 => {
                    h.redo();
                }
                bytes => h.push(HistoryEntry {
                    before_doc: String::new(),
                    after_doc: String::new(),
                    before_sel: Selection::cursor(0),
                    after_sel: Selection::cursor(0),
                    bytes,
                }),
            }
        }
        let input = std::iter::once(budget)
            .chain(ops)
            .map(|n| n.to_string())
            .collect::<Vec<_>>()
            .join(" ");
        let output = format!(
            "{} {} {} {}",
            h.undo_depth(),
            h.redo_depth(),
            h.total_bytes(),
            u8::from(h.reduced())
        );
        cases.push((input, output));
    }
    compare("history", &cases);
}

#[test]
fn heightmap() {
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    let mut cases = Vec::new();
    for i in 0..220 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let lh = (seed as usize % 20) + 1;
        let count = ((seed >> 8) as usize % 15) + 1;
        let block = (seed >> 16) as usize % count;
        let above = (seed >> 24) as usize % 12;
        let below = (seed >> 32) as usize % 12;
        let th = ((seed >> 40) as usize % 30) + 1;
        let line = (seed >> 48) as usize % count;
        let y = if i == 0 {
            0
        } else {
            (seed >> 10) as usize % 350
        };
        let scroll = (seed >> 20) as usize % 350;
        let view = (seed >> 30) as usize % 120;
        let mut hm = Heightmap::new(lh as f32);
        hm.set_line_count(count);
        hm.set_blocks(&[BlockEntry {
            line: block,
            above: above as f32,
            below: below as f32,
            text_height: None,
        }]);
        hm.set_text_heights(&[(block, th as f32)]);
        let (at, region) = hm.line_at_height(y as f32);
        let region = match region {
            LineRegion::Above => 0,
            LineRegion::Text => 1,
            LineRegion::Below => 2,
        };
        let (from, to) = hm.visible_range(scroll as f32, view as f32);
        let input = format!("{lh} {count} {block} {above} {below} {th} {line} {y} {scroll} {view}");
        let output = format!(
            "{} {} {at} {region} {from} {to} {}",
            hm.line_top(line),
            hm.total_height(),
            hm.clamp_scroll(scroll as f32, view as f32)
        );
        cases.push((input, output));
    }
    compare("heightmap", &cases);
}
