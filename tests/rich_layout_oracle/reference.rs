pub mod layout;
mod kit { pub use crate::layout; }
mod caret_rules;
mod layout_rules;
mod text_rows;
mod row_map;
mod row_geometry;
mod font_rules;
mod wrap;

use caret_rules::{CaretOwner, caret_owner, marker_ime_row};
use layout::{IRect, ImeRow};
use layout_rules::{Segment, segment_paragraph};
use row_geometry::{RowInput, build_row_geometry};
use std::io::Write;
use std::ops::Range;

struct SizeRange { range: Range<usize>, size: f32 }
include!("sizes.rs");

struct Out(Vec<u8>);
impl Out {
    fn n(&mut self, v: usize) { self.0.extend_from_slice(&(v as u64).to_le_bytes()); }
    fn f(&mut self, v: f32) { self.n(v.to_bits() as usize); }
    fn text(&mut self, v: &str) { self.n(v.len()); self.0.extend_from_slice(v.as_bytes()); }
    fn range(&mut self, v: Range<usize>) { self.n(v.start); self.n(v.end); }
    fn rect(&mut self, r: IRect) { for v in [r.x,r.y,r.w,r.h] { self.n(v as usize); } }
    fn ime(&mut self, row: ImeRow) {
        self.rect(row.rect);
        self.n(row.stops.len());
        for (off, x) in row.stops { self.n(off); self.n(x as usize); }
        self.n(row.glyphs.len());
        for g in row.glyphs { self.range(g.bytes); self.n(g.x0 as usize); self.n(g.x1 as usize); }
    }
    fn list(&mut self, v: &[usize]) { self.n(v.len()); for &x in v { self.n(x); } }
}

fn main() {
    let mut out = Out(vec![]);
    let mut state = 713u32;
    let mut next = |n: usize| {
        state = state.wrapping_mul(1664525).wrapping_add(1013904223);
        ((state >> 8) as usize) % n
    };
    let letters = [" ", "a", "日本", "\t", "👨‍💻", "\u{fffc}", "\u{fffc}\u{fffc}", "ש", "e\u{301}", "。", "　", "字"];
    for i in 0..1024 {
        let text: String = (0..next(24)).map(|_|letters[next(letters.len())]).collect();
        out.text(&text);
        let mut anchors: Vec<_> = text.match_indices('\u{fffc}').enumerate()
            .map(|(i,(p,_))| (i as u64+1,p)).collect(); anchors.reverse();
        anchors.extend([(99,0),(100,usize::MAX),(101,1),(102,text.len())]);
        out.n(anchors.len());
        for &(id,p) in &anchors { out.n(id as usize); out.n(p); }
        let parts = segment_paragraph(&text,0..text.len(),&anchors);
        out.n(parts.len());
        let mut markers = vec![];
        for part in parts {
            match part {
                Segment::Text(r) => {out.n(0);out.range(r);}
                Segment::Block{element_id,marker} => {
                    out.n(element_id as usize);out.range(marker.clone());markers.push(marker);
                }
            }
        }
        for h in 0..=text.len() {
            match caret_owner(h,&markers) {
                CaretOwner::Text => out.n(0),
                CaretOwner::MarkerStart(k) => out.n(2*k+1),
                CaretOwner::MarkerEnd(k) => out.n(2*k+2),
            }
        }
        for k in 0..markers.len() {
            out.ime(marker_ime_row(IRect{x:-3,y:7,w:32,h:19},k,&markers,1.5));
        }
        let expanded = text_rows::ExpandedTabs::new(&text);
        out.text(&expanded.text);
        for h in 0..=text.len()+1 {
            out.n(expanded.display(h));
            out.n(expanded.display_exact(h).unwrap_or(usize::MAX));
        }
        for h in 0..=expanded.text.len()+1 { out.n(expanded.source(h)); }
        let stops: Vec<_> = expanded.text.char_indices().map(|(p,_)|p)
            .chain([expanded.text.len()]).enumerate()
            .map(|(j,p)| (p,j as f32 * 5.375)).collect();
        let gaps: Vec<_> = expanded.text.match_indices(' ').map(|(p,_)|p).collect();
        out.n(stops.len());
        for &(p,x) in &stops { out.n(p); out.f(x); }
        out.list(&gaps);
        let breaks: Vec<_> = gaps.iter().map(|g|g+1).collect();
        out.list(&wrap::wrap_breaks(&stops,&breaks,27.25));
        let spacing = [-2.0, 0.0, 0.00005, 4.5][i%4];
        out.f(spacing);
        let map = row_map::justify_row_with_spacing(&stops,&gaps,spacing);
        let integer = row_map::justify_row(&stops,&gaps,stops.last().unwrap().1,155.25,true);
        for &(p,x) in &stops {
            out.f(map.x_for_byte(p)); out.n(map.byte_for_x(x));
            out.f(integer.x_for_byte(p)); out.n(integer.byte_for_x(x));
        }
        let at = |k:usize| 13 + expanded.boundaries[k].0;
        let end = expanded.boundaries.len()-1;
        let sel = at(end/4)..at(3*end/4);
        let comp = at(end/3)..at(2*end/3);
        let caret = at(next(end+1));
        let boundaries = [sel.start,sel.end,comp.start,comp.end];
        let mut boundaries = boundaries.to_vec();
        boundaries.sort(); boundaries.dedup();
        let edges: Vec<_> = markers.iter().flat_map(|m|[13+m.start,13+m.end]).collect();
        let mut edges = edges; edges.dedup();
        out.range(sel.clone());out.range(comp.clone());out.n(caret);
        out.list(&boundaries); out.list(&edges);
        let input = RowInput {
            source:&text, expanded:&expanded, display_range:0..expanded.text.len(),
            gaps:&gaps, fragment_edges:&[], line_start:13, origin_x:-2.75, row_y:4.75,
            row_height:17.875, row_width:160.0, last_row:true, selection:&sel,
            caret:Some(caret), composition:Some(&comp), boundaries:&boundaries, marker_edges:&edges,
        };
        let row = build_row_geometry(&input,&map);
        out.ime(row.ime.clone());
        let viewport = IRect { x:next(100) as i32-10, y:next(30) as i32-5,
                               w:next(180) as i32, h:next(48) as i32 };
        out.rect(viewport);
        let inputs = layout::LayoutInputs{doc_version:1,scroll_y:0,viewport,wrap_width:160,
            fold_version:0,font_key:0,ime_marked_range:Some(comp.clone())};
        let mut surface = layout::SurfaceState::default();
        let rev = surface.publish(inputs.clone(),0,vec![],vec![]);
        surface.set_ime_rows(rev,vec![row.ime.clone()]);
        for bytes in [sel.clone(),comp.clone(),caret..caret,sel.end..sel.start,13..at(end)] {
            let result = surface.ime_bounds(&inputs,bytes);
            out.n(result.is_some() as usize);
            if let Some(r) = result {out.rect(r);}
        }
        let clipped = layout::clip_rows(vec![layout::VisualRow {
            line:3,wrap_index:0,byte_range:13..at(end),rect:row.ime.rect,runs:row.runs.clone(),
        }],viewport);
        out.n(clipped.len());
        for line in clipped {
            out.rect(line.rect);
            out.n(line.runs.len());
            for run in line.runs {out.range(run.byte_range);out.rect(run.rect);out.n(run.composing as usize);}
        }
        out.n(row.piece_xs.len());
        for (p,x) in row.piece_xs {out.n(p);out.f(x);}
        out.n(row.runs.len());
        for r in row.runs {out.range(r.byte_range);out.rect(r.rect);out.n(r.composing as usize);}
        out.n(row.selection.is_some() as usize);
        if let Some((a,b)) = row.selection {out.f(a);out.f(b);}
        out.n(row.caret_x.is_some() as usize);
        if let Some(x) = row.caret_x {out.f(x);}
    }
    for text in ["ab", "a\tb", "a日b", "a😀b", "e\u{301}\t字"] {
        out.text_span_cases(text);
    }
    out.surface_cases();
    std::io::stdout().write_all(&out.0).unwrap();
}

impl Out {
    fn text_span_cases(&mut self, s: &str) {
        let text = text_rows::ExpandedTabs::new(s);
        for a in 0..=s.len()+1 {
            for b in 0..=s.len()+1 {
                let local = [text_rows::Cut{from:a,to:b}];
                let absolute = [text_rows::Cut{from:a+7,to:b+7}];
                self.list(&text_rows::lengths(&text, &local, &[], &[], 7));
                self.list(&text_rows::lengths(&text, &[], &absolute, &[], 7));
                self.list(&text_rows::lengths(&text, &[], &[], &absolute, 7));
                let sizes = [SizeRange{range:0..s.len(),size:18.0},SizeRange{range:a..b,size:510.0}];
                let parts = size_fragments(s, &sizes, 16.0);
                self.n(parts.is_some() as usize);
                if let Some(parts) = parts {
                    self.n(parts.len());
                    for (range, size) in parts { self.range(range); self.f(size); }
                }
            }
        }
    }
}

// Publication traces through the original frame, is_current and invalidate.
impl Out {
    fn frame(&mut self, frame: Option<layout::LassoFrame>) {
        self.n(frame.is_some() as usize);
        let Some(frame) = frame else { return };
        self.n(frame.revision as usize);
        self.n(frame.targets.len());
        for target in frame.targets {
            let b = target.hit_box;
            for v in [b.x0, b.y0, b.x1, b.y1] { self.n(v as usize); }
            match target.kind {
                layout::TargetKind::TextSpan { block_id, from, to } => {
                    for v in [0, block_id as usize, from, to] { self.n(v); }
                }
                layout::TargetKind::MediaElement { id } => {
                    for v in [1, id as usize, 0, 0] { self.n(v); }
                }
            }
        }
    }

    fn surface_cases(&mut self) {
        let mut state = 91u32;
        let mut next = |n: usize| {
            state = state.wrapping_mul(1664525).wrapping_add(1013904223);
            ((state >> 8) as usize) % n
        };
        let pieces = ["ab", "猫😀", "", "。 x", "e\u{301}"];
        for i in 0..256 {
            let text = (0..1 + next(4)).map(|_| pieces[next(pieces.len())])
                .collect::<Vec<_>>().join("\n");
            let mut starts = vec![0];
            starts.extend(text.match_indices('\n').map(|(p, _)| p + 1));
            self.text(&text);
            let viewport = IRect { x: next(40) as i32 - 10, y: next(20) as i32 - 5,
                                   w: next(200) as i32, h: next(100) as i32 };
            self.rect(viewport);
            let mut rows = Vec::new();
            let count = next(4);
            self.n(count);
            for _ in 0..count {
                let line = next(starts.len());
                let rect = boxed(&mut next);
                let run_count = next(4);
                self.n(line);
                self.rect(rect);
                self.n(run_count);
                let mut runs = Vec::new();
                for _ in 0..run_count {
                    let from = next(text.len() + 4);
                    let to = from + next(6);
                    let rect = boxed(&mut next);
                    let composing = next(4) == 0;
                    self.range(from..to);
                    self.rect(rect);
                    self.n(composing as usize);
                    runs.push(layout::GeomRun { byte_range: from..to, rect, composing });
                }
                rows.push(layout::VisualRow { line, wrap_index: 0, byte_range: 0..0, rect, runs });
            }
            let mut media = Vec::new();
            let count = next(3);
            self.n(count);
            for _ in 0..count {
                let id = next(1000);
                let rect = boxed(&mut next);
                self.n(id);
                self.rect(rect);
                media.push((id as u64, rect));
            }
            let drift = i % 7;
            self.n(drift);

            let inputs = layout::LayoutInputs { doc_version: 0, scroll_y: 0, viewport,
                wrap_width: 160, fold_version: 0, font_key: 0, ime_marked_range: None };
            let mut changed = inputs.clone();
            match drift {
                0 => changed.doc_version += 1,
                1 => changed.scroll_y += 1,
                2 => changed.viewport.w += 1,
                3 => changed.wrap_width += 1,
                4 => changed.fold_version += 1,
                5 => changed.font_key += 1,
                _ => changed.ime_marked_range = Some(0..1),
            }
            let rows = layout::clip_rows(rows, viewport);
            let block_of = |line: usize| (line as u64, starts[line]);
            let mut surface = layout::SurfaceState::default();
            self.frame(surface.frame(&inputs, &block_of));
            let first = surface.publish(inputs.clone(), 0, rows.clone(), media.clone());
            self.n(first as usize);
            self.frame(surface.frame(&inputs, &block_of));
            self.n(surface.is_current(first, &changed) as usize);
            self.frame(surface.frame(&changed, &block_of));
            let second = surface.publish(inputs.clone(), 0, rows.clone(), media.clone());
            self.n(second as usize);
            self.n(surface.is_current(first, &inputs) as usize);
            self.n(surface.is_current(second, &inputs) as usize);
            surface.invalidate();
            surface.invalidate();
            self.n(surface.is_current(second, &inputs) as usize);
            self.frame(surface.frame(&inputs, &block_of));
            let third = surface.publish(inputs.clone(), 0, rows, media);
            self.n(third as usize);
            self.frame(surface.frame(&inputs, &block_of));
        }
    }
}

// A random box, sometimes at the signed limit so hit boxes saturate.
fn boxed(next: &mut impl FnMut(usize) -> usize) -> IRect {
    let x = if next(8) == 0 { i32::MAX - next(5) as i32 } else { next(200) as i32 - 50 };
    IRect { x, y: next(120) as i32 - 30, w: next(100) as i32, h: next(30) as i32 }
}
