#![allow(dead_code)]
mod typography;
use typography::*;
use std::io::{self, Write};

fn number(n: u32) {
    io::stdout().write_all(&n.to_le_bytes()).unwrap();
}
fn text(s: &str) {
    number(s.len() as u32);
    io::stdout().write_all(s.as_bytes()).unwrap();
}
fn sample(s: &str) {
    text(s);
    number(first_strong_direction(s).map_or(2, |d| d as u32));
    number(is_whitespace_collapsed(s) as u32);
    let flat = collapse_whitespace(s);
    assert_eq!(flat, collapse_whitespace_owned(s.to_owned()));
    text(&flat);
    let families = parse_font_family_list(s);
    number(families.len() as u32);
    for family in families { text(&family); }
}
fn main() {
    for factor in [-1.0f32, 0., 0.125, 0.9, 1., 1.1, 1.5, 2., 13.25] {
        number(factor.to_bits());
        let t = TypographyScale::DEFAULT.scaled(factor);
        for style in [t.caption,t.xs,t.sm,t.body,t.label,t.section,t.title,t.heading_1,
                      t.heading_2,t.heading_3,t.mono_body,t.mono_caption] {
            for f in [style.size,style.weight,style.line_height,style.tracking,style.resolved_line_height()] {
                number(f.to_bits());
            }
            number(match style.family {
                FontSlot::System => 0, FontSlot::Sans => 1, FontSlot::Serif => 2,
                FontSlot::Mono => 3, FontSlot::Named(_) => unreachable!(),
            });
            number(style.italic as u32);
        }
    }
    let parts = ["","A","a","日","א","ع","1","🙂"," ","\t","\r\n","\u{a0}","\u{202f}",
                 "\u{3000}","\u{301}","\u{2066}","\u{2067}","\u{2068}","\u{2069}",",","'","\"","\0"];
    for a in parts { for b in parts { for c in parts {
        sample(&format!("{a}{b}{c}"));
    }}}
    for s in ["A\u{898}Σ,a\u{898}ς", "AΣ\u{898}A,aσ\u{898}a", "'Noto Sans JP', \"日,本\", noto sans jp", "İ,i\u{307}", "ΟΣ,ος,οσ",
              "\u{2066}\u{2068}א\u{2069}A\u{2069}ع", "日本語\t\r\n  本文"] { sample(s); }
}
