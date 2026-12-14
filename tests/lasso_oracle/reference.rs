mod lasso;
use lasso::{HitBox, SurfacePt};
use std::fs::{self, File};
use std::io::{BufWriter, Write};

fn main() -> std::io::Result<()> {
    let mut cases = BufWriter::new(File::create("geometry")?);
    let mut seed = 0xb569_d52d_u32;
    let mut next = || {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        seed
    };
    for i in 0..8192 {
        let n = (next() % 17) as usize;
        let mut coord = || {
            let u = next();
            match i % 3 {
                0 => (u % 31) as i32 - 15,
                1 => u as i32,
                _ => [i32::MIN, i32::MIN+1, -1, 0, 1, i32::MAX-1, i32::MAX][u as usize % 7],
            }
        };
        let poly: Vec<_> = (0..n).map(|_| SurfacePt{x: coord(),y: coord()}).collect();
        let [ax,ay,bx,by] = [coord(),coord(),coord(),coord()];
        let mut b = HitBox{x0: ax.min(bx), y0: ay.min(by), x1: ax.max(bx), y1: ay.max(by)};
        if i % 7 == 0 && n > 0 {
            b = HitBox{x0:poly[0].x, y0:poly[0].y, x1:poly[0].x, y1:poly[0].y};
        }
        write!(cases, "{} {} {} {} {}", b.x0,b.y0,b.x1,b.y1,lasso::overlaps(&poly,&b) as u8)?;
        for p in &poly {
            write!(cases," {} {}",p.x,p.y)?;
        }
        writeln!(cases)?;
    }
    cases.flush()?;
    let mut ranges = BufWriter::new(File::create("ranges")?);
    for (id,text) in ["", " a.  b?!c", "  日本語。次の文！\n終？", "a\u{301}。👩‍💻?\r\n x", "。！？\n\n", "a\0b.\t　e…", "長い行の末尾まで句読点がない"].iter().enumerate() {
        fs::write(format!("text-{id}"), text)?;
        for start in (0..=text.len()+1).chain([usize::MAX]) {
            for end in (0..=text.len()+1).chain([usize::MAX]) {
                let (a,b) = lasso::expand_to_sentence(text,start,end);
                writeln!(ranges, "{id} {start} {end} {a} {b}")?;
            }
        }
    }
    ranges.flush()
}
