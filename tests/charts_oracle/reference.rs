// Each case starts with the input scalars. All result fields follow in API order.
// Scalars occupy one little-endian u64, including the raw bits of binary32 values.
#![allow(dead_code)]
mod charts;
use charts::*;
use std::io::{self, Write};

fn main() {
    let mut out = io::BufWriter::new(io::stdout().lock());
    macro_rules! put { ($($x:expr),*) => { $(out.write_all(&($x as u64).to_le_bytes()).unwrap();)* } }
    macro_rules! fl { ($($x:expr),*) => { put!($(($x).to_bits()),*) } }
    macro_rules! rect { ($r:expr) => { fl!($r.x,$r.y,$r.width,$r.height) } }
    let mut seed = 0xcabe517u32;
    let mut next = || {
        seed ^= seed << 13;
        seed ^= seed >> 17;
        seed ^= seed << 5;
        seed
    };
    let specials = [0.,-0.,-1.,0.005,0.015,0.125,0.375,1.005,9.995,10.5,11.5,
        999.5,1000.,1250.,999999.5,1e6,1e9,1e12,1e24,f64::EPSILON,f64::MAX,
        f64::MIN_POSITIVE,f64::INFINITY,f64::NEG_INFINITY,f64::NAN];
    for i in 0..8192 {
        let value = if i < specials.len() { specials[i] }
            else if i%2==0 {f64::from_bits((next() as u64)<<32 | next() as u64)}
            else { (next()%10000000) as f64 / 8.0 };
        fl!(value);
        let text = format_compact_value(value);
        put!(text.len());
        out.write_all(text.as_bytes()).unwrap();
    }
    for i in 0..1024usize {
        let mut v = [0f32;32];
        for x in &mut v { *x = (next()%10000) as f32/16.0; }
        v[0] = (v[0]-300.)*0.25;
        v[1] *= 0.25;
        v[4] *= 0.05;
        v[5] = (i%141) as f32/100.-0.1;
        v[6] = (i%170) as f32-20.;
        v[7] = (i%321) as f32/13.-12.;
        if i%7==0 {v[3]=0.;}
        if i%11==0 {v[2]=1.;}
        if i%13==0 {v[4]=-1.;}
        if i%17==0 {v[6]=f32::NAN;}
        if i%19==0 {v[5]=f32::INFINITY;}
        for x in v {fl!(x);}
        let p=Rect2{x:v[0],y:v[1],width:v[2],height:v[3]};
        let frac=v[5];
        let stops=ThresholdStops{critical_max:v[8]/6.,warning_max:v[9]/6.,caution_max:v[10]/6.};
        put!(classify_threshold(v[6],stops),is_full_circle(frac));
        fl!(effective_health_percent(v[6],i%2==0),progress_to_sweep_rad(frac));
        let ring=compute_donut_ring_geometry(p,v[4]);
        put!(ring.is_some());
        if let Some(g)=ring {
            fl!(g.center.x,g.center.y,g.radius,g.stroke_width);
            let arcs=donut_arc_cubics(g.center,g.radius,v[7],progress_to_sweep_rad(frac));
            put!(arcs.len());
            for a in arcs {for pt in [a.p0,a.c1,a.c2,a.p1] {fl!(pt.x,pt.y);}}
        }
        let buckets: &[&[f64]]=&[&[v[12] as f64,-1.,v[13] as f64], &[], &[10., f64::NAN],
                                 &[v[14] as f64,1.,v[15] as f64,0.125]];
        let visible=[i&1!=0,i&2!=0,i&4!=0,i&8!=0];
        let params=StackedBarLayoutParams{target_y_ticks:i%11,bar_gap_ratio:frac,
            max_bar_width:(i%3==0).then_some(v[4]),min_bar_width:v[11]/50.};
        let layout=compute_stacked_bar_layout(buckets,&visible,p,params);
        rect!(layout.plot_rect);
        fl!(layout.scale.min,layout.scale.max,layout.scale.step);
        put!(layout.scale.ticks.len());
        for x in &layout.scale.ticks {fl!(x);}
        put!(layout.gridlines.len());
        for g in &layout.gridlines {fl!(g.value,g.y);}
        put!(layout.columns.len());
        for c in &layout.columns {
            put!(c.bucket_index);
            fl!(c.slot_x,c.slot_width,c.bar_x,c.bar_width,c.total,c.stack_top_y);
            put!(c.segments.len());
            for s in &c.segments {put!(s.series_index,s.is_topmost);fl!(s.value);rect!(s.rect);}
        }
        for j in -1..=9 {
            let pos=Point2{x:p.x+p.width*j as f32/8.,y:p.y+p.height/2.};
            put!(hit_test_bar_column(&layout,pos).map_or(0,|n|n+1));
        }
        let labels=compute_x_axis_labels(&v[10..18],&v[18..18+i%9],p.x,p.width,v[4]);
        put!(labels.len());
        for l in labels {put!(l.bucket_index,l.alignment);fl!(l.center_x,l.left_x,l.max_width);}
        let viewport=Size2{width:v[18],height:v[19]};
        let anchor=Rect2{x:v[20],y:v[21],width:v[22]/10.,height:v[23]/10.};
        let metrics=TooltipContentMetrics{header_width:v[12],header_lines:i%4,
            row_widths:vec![(v[13],v[14]),(v[15],v[16])],row_lines:vec![i%6,i%8],
            total_row_width:(v[17],v[11]),total_lines:i%3,line_height:14.5,
            padding_x:4.,padding_y:6.,row_gap:2.,swatch_and_gap:10.,col_gap:5.,
            divider_height:1.,anchor_gap:3.};
        let tw=tooltip_target_width(&metrics,viewport,v[4]);
        fl!(tw.natural_width,tw.final_box_width,tw.final_inner_width);
        put!(tw.is_width_constrained,row_needs_vertical_stack(10.,v[13],5.,v[14],tw.final_inner_width),
             estimate_wrapped_lines(v[13],tw.final_inner_width));
        let l=compute_tooltip_layout(&metrics,anchor,p,viewport,v[4]);
        fl!(l.origin.x,l.origin.y,l.box_size.width,l.box_size.height,l.content_size.width,l.content_size.height);
        put!(l.overflow_mode,l.scroll_mode,l.scroll_rows,l.rows_viewport_height.is_some());
        if let Some(y)=l.rows_viewport_height {fl!(y);}
        let tip=Rect2{x:l.origin.x,y:l.origin.y,width:l.box_size.width,height:l.box_size.height};
        let bridge=tooltip_bridge_corridor(anchor,tip);
        rect!(bridge);
        for j in (24..32).step_by(2) {
            put!(resolve_tooltip_pointer(Point2{x:v[j],y:v[j+1]},p,anchor,tip));
        }
    }
    out.flush().unwrap();
}
