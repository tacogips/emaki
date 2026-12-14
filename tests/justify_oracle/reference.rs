#![allow(dead_code)]
mod justify;
use justify::*;

fn main() {
    for seed in 0usize..1024 {
        let n = seed % 23;
        let mut p = Paragraph::new(3.5);
        for i in 0..n {
            let v = (i * 31 + seed * 7 + i * i) % 67;
            if i > 0 { p.push_gap((v % 7) as f64, v % 3); }
            p.push_word(v as f64 * 0.5, (v % 9 + 1) as f64, v % 2);
            if v % 3 == 0 { p.set_end_hang(i, 2.0); }
            if v % 5 == 0 { p.set_start_hang(i, 1.5); }
        }
        let mut o = if seed % 2 == 0 { Options::default() } else { Options::word_spacing_only() };
        if seed % 4 >= 2 { o.mode = Mode::Strict; }
        if seed % 5 == 0 {
            o.protrusion = 0.75;
            p.set_protrusions(vec![1.0;n], vec![2.0;n]);
        }
        o.lines = match seed % 3 {
            1 => Some(LineCount::Exactly(1 + seed % 6)),
            2 => Some(LineCount::Ragged),
            _ => None,
        };
        let w = 1.0 + (seed * 13 % 140) as f64;
        let widths = [w, w * 0.75, w * 1.5];
        let layout = solve(&p, &widths[..1+seed%2*2], &o).unwrap();
        print!("{} {} {} {}", seed, layout.lines.len(), layout.cost.to_bits(), layout.candidates);
        for l in &layout.lines {
            print!(" {} {} {} {} {}", l.start, l.end, l.relaxed as u8, l.last as u8, l.fitness);
            for v in [l.width, l.natural, l.word_spacing, l.tracking, l.hanging, l.opening,
                      l.residual, l.cost, l.set_width(&p)] {
                print!(" {}", v.to_bits());
            }
        }
        let pretty = pretty_breaks(&p, w, &PrettyOptions::default());
        print!(" {}", pretty.len());
        for (start, end) in pretty { print!(" {start} {end}"); }
        println!();
    }
}
