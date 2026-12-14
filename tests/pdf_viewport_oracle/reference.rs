#![allow(dead_code)]
extern crate self as emaki_core;
pub mod heightmap;
mod reader_view;
mod viewport;
use heightmap::{Heightmap, BlockEntry};
use viewport::*;
use std::io::{self, Write};

fn main() {
    let mut out = io::BufWriter::new(io::stdout().lock());
    macro_rules! put { ($($x:expr),*) => { $(out.write_all(&($x as u64).to_le_bytes()).unwrap();)* } }
    macro_rules! fl { ($($x:expr),*) => { put!($(($x).to_bits()),*) } }
    let mut map = Heightmap::new(731.25);
    map.set_line_count(137);
    map.set_blocks(&[
        BlockEntry{line:1,above:2.5,below:8.,text_height:Some(1200.25)},
        BlockEntry{line:33,above:0.,below:16.,text_height:Some(403.5)},
        BlockEntry{line:136,above:16.,below:0.,text_height:None},
    ]);
    let mut seed = 0x87fcf51u32;
    let mut rand = || {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        seed
    };
    let edge = [-1.,-0.,0.,1.,0.5,1.25,2.,3.,3.5,32.,149.,632., 4095.5,
                4096.,f32::MIN_POSITIVE,f32::MAX,f32::INFINITY,f32::NEG_INFINITY,f32::NAN];
    let keys = ["pageup","pagedown","up","down","space","Space","", "日本"];
    for i in 0..8192 {
        let mut w=(rand()%32000) as f32/8.;
        let mut h=(rand()%32000) as f32/8.;
        let mut scale=(rand()%5000) as f32/1024.;
        let mut dpi=(rand()%1200) as f32/4.;
        let x=edge[(i/5)%edge.len()];
        match i%5 {
            0 => w=x,
            1 => h=x,
            2 => scale=x,
            3 => dpi=x,
            _ => w=32.+6.*((i%401) as f32+0.5),
        }
        let zoom = if i%4==0 {rand()} else {rand()%501};
        let page = match i%6 {0=>0,1=>u32::MAX,2=>u32::MAX-1,_=>rand()%137};
        let count = [0,1,137,u32::MAX][(i/6)%4];
        let start=rand()%138;
        let end=rand()%138;
        let scroll=(rand()%1200000) as f32/10.-125.;
        let delta=(rand()%10000) as f32/4.-1250.;
        fl!(w,h,scale,dpi,scroll,delta);
        put!(zoom,page,count,start,end);
        put!(clamp_zoom(zoom),fit_width_zoom(w),reader_view::page_lod_width(w,scale),
             retina_page_width_px(w,h,scale));
        fl!(effective_render_dpi(dpi,zoom,scale));
        let pages = reader_view::visible_pages(&map,scroll,h);
        put!(pages.start,pages.end);
        let a = reader_view::NormPt{x:page as u16,y:start as u16};
        let b = reader_view::NormPt{x:zoom as u16,y:end as u16};
        for p in reader_view::drag_rect_polygon(a,b) { put!(p.x,p.y); }
        let visible=[page,start,end,page];
        let keep=keep_window(&visible[..i%5],count);
        for range in [keep,last_rendered_retain_window(keep)] {
            put!(range.is_some());
            if let Some((a,b))=range {put!(a,b);}
        }
        let (lo,hi)=scroll_limits(&map,start,end,h);
        fl!(lo,hi,scrolled(scroll,delta,lo,hi),clamp_scroll_x(delta,w,h));
        let key=keys[i%8];
        let key_delta=key_scroll_delta(key,(i/8)%2==0,h);
        put!(key_delta.is_some());
        if let Some(d)=key_delta {fl!(d);}
        let jump=key_page(key,page,count);
        put!(jump.is_some());
        if let Some(j)=jump {put!(j);}
        let thumb=scrollbar_geometry(scroll,lo,hi,h);
        put!(thumb.is_some());
        if let Some(t)=thumb {fl!(t.thumb_top,t.thumb_height);}
    }
    out.flush().unwrap();
}
