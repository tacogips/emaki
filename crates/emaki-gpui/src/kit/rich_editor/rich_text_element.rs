//! Shared text host contract. Layout and paint follow gpui-pre 0.3.14
//! `examples/input.rs`, `text_layout.rs`, and `text_wrapper.rs`; the layout/paint
//! split is informed by Zed `crates/editor/src/element.rs`, and wrap mapping by
//! gpui-base 0.11.0 `input/editor/display_map`. No code is adapted from them.

use super::caret_rules::{CaretOwner, Edge, caret_owner, marker_caret_rect, marker_ime_row};
use super::layout_rules::{Segment, segment_paragraph};
use super::row_geometry::{RowInput, build_row_geometry};
use super::row_map::{justify_row, justify_row_with_spacing, plan_total_fit_rows};
use super::sized_shape::{row_height, shape_sized_runs, size_ranges_for_segment, wrap_breaks};
use super::stack_rules::ParagraphStack;
use super::text_rows::{ExpandedTabs, colored_runs, display_range_for_row};
use crate::kit::text_element::TextHost;
#[cfg(test)]
use emaki_core::rich::RichSpan;
use emaki_core::rich::{BlockAlign, RichStore};

/// Rich state used by the text layout adapter.
pub(super) trait RichTextHost: TextHost {
    fn rich_store(&self) -> &RichStore;
    fn set_rich_media(&mut self, revision: u64, media: Vec<(u64, IRect)>);
}

use crate::kit::layout::{IRect, LayoutInputs, VisualRow, clip_rows};
use emaki_core::{highlight::LineToken, palette::Rgba as CoreRgba, vim::CursorShape};
use gpui::{
    App, Bounds, ContentMask, Element, ElementId, Entity, GlobalElementId, InspectorElementId,
    LayoutId, PaintQuad, Pixels, Point, ShapedLine, Style, TextAlign, TextRun, Window, WrappedLine,
    fill, point, px, relative, size,
};
use std::hash::{Hash, Hasher};
use std::rc::Rc;

/// A GPUI element which lays out and paints a host's core editor state.
pub(super) struct RichTextElement<H: RichTextHost> {
    owner: Entity<H>,
}

impl<H: RichTextHost> RichTextElement<H> {
    pub fn new(owner: Entity<H>) -> Self {
        Self { owner }
    }
}

struct PaintedLine {
    layout: Rc<WrappedLine>,
    origin: Point<Pixels>,
}

pub struct TextPrepaint {
    lines: Vec<PaintedLine>,
    justified: Vec<(ShapedLine, Point<Pixels>, Pixels)>,
    backgrounds: Vec<PaintQuad>,
    foregrounds: Vec<PaintQuad>,
    line_height: Pixels,
    gutter: Option<PaintQuad>,
    text_bounds: Bounds<Pixels>,
    gutter_bounds: Bounds<Pixels>,
    gutter_lines: Vec<(ShapedLine, Point<Pixels>)>,
}

pub(super) fn color(c: CoreRgba) -> gpui::Hsla {
    gpui::Rgba {
        r: c.r,
        g: c.g,
        b: c.b,
        a: c.a,
    }
    .into()
}

fn wrap_metrics_changed(
    snapshot: Option<&crate::kit::layout::LayoutSnapshot>,
    width: i32,
    font: u64,
) -> bool {
    snapshot.is_some_and(|snapshot| {
        snapshot.inputs.wrap_width != width || snapshot.inputs.font_key != font
    })
}

fn alignment_offset(align: BlockAlign, width: f32, natural_width: f32) -> f32 {
    let available = (width - natural_width).max(0.0);
    match align {
        BlockAlign::Center => available / 2.0,
        BlockAlign::Right => available,
        _ => 0.0,
    }
}

fn clipped_media(rect: IRect, viewport: IRect) -> Option<IRect> {
    let left = rect.x.max(viewport.x);
    let top = rect.y.max(viewport.y);
    let right = (rect.x + rect.w).min(viewport.x + viewport.w);
    let bottom = (rect.y + rect.h).min(viewport.y + viewport.h);
    (right > left && bottom > top).then_some(IRect {
        x: left,
        y: top,
        w: right - left,
        h: bottom - top,
    })
}

impl<H: RichTextHost> Element for RichTextElement<H> {
    type RequestLayoutState = ();
    type PrepaintState = TextPrepaint;

    fn id(&self) -> Option<ElementId> {
        None
    }
    fn source_location(&self) -> Option<&'static core::panic::Location<'static>> {
        None
    }
    fn request_layout(
        &mut self,
        _: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        window: &mut Window,
        cx: &mut App,
    ) -> (LayoutId, ()) {
        let mut style = Style::default();
        style.size.width = relative(1.).into();
        style.size.height = relative(1.).into();
        (window.request_layout(style, [], cx), ())
    }

    fn prepaint(
        &mut self,
        _: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        bounds: Bounds<Pixels>,
        _: &mut (),
        window: &mut Window,
        cx: &mut App,
    ) -> TextPrepaint {
        let style = window.text_style();
        let font_size = px(self.owner.read(cx).engine().font_size());
        let mut hasher = std::collections::hash_map::DefaultHasher::new();
        style.font().hash(&mut hasher);
        f32::from(font_size).to_bits().hash(&mut hasher);
        let font_key = hasher.finish();
        let (engine, store, gutter, wrap, first, tokens, mut text_cache) =
            self.owner.update(cx, |host, cx| {
                let store = host.rich_store().clone();
                let gutter = host.gutter();
                let wrap = host.wrap();
                let width =
                    (f32::from(bounds.size.width) - if gutter { 40.0 } else { 0.0 }).max(0.0);
                let expected_width = if wrap { width as i32 } else { 0 };
                let stale_heights =
                    wrap_metrics_changed(host.surface().snapshot(), expected_width, font_key);
                let text_cache = host.surface_mut().take_text_cache();
                let engine = host.engine_mut();
                if stale_heights {
                    engine.heightmap_mut().set_text_heights(&[]);
                }
                engine.set_viewport_height(f32::from(bounds.size.height).max(1.));
                let (first, last) = engine.visible_lines();
                let tokens = engine.tokens_for_lines(first, last);
                if engine.highlight_is_approximate() {
                    engine.catch_up_highlight();
                    cx.notify();
                }
                (
                    engine.clone(),
                    store,
                    gutter,
                    wrap,
                    first,
                    tokens,
                    text_cache,
                )
            });
        text_cache.begin_frame();
        let gutter_width = if gutter { 40.0 } else { 0.0 };
        let width = (f32::from(bounds.size.width) - gutter_width).max(0.0);
        let height = f32::from(bounds.size.height).max(0.0);
        let viewport = IRect {
            x: gutter_width as i32,
            y: 0,
            w: width as i32,
            h: height as i32,
        };
        let line_height = px(engine.heightmap().line_height());
        let scroll = engine.scroll_top();
        let selection = engine.selection();
        let selection_range = selection.from()..selection.to();
        let composition = engine.composition().map(|r| r.from..r.to);
        let mut rows = Vec::new();
        let mut media = Vec::new();
        let mut raw_media = Vec::new();
        let mut ime_rows = Vec::new();
        let mut lines = Vec::new();
        let mut justified = Vec::new();
        let mut backgrounds = Vec::new();
        let mut foregrounds = Vec::new();
        let mut gutter_lines = Vec::new();
        let line_formats = engine.decor().resolve_line_formats(engine.doc());
        let marks: Vec<_> = engine.decor().all_marks().collect();
        let mut heights: Vec<_> = (0..engine.doc().line_count())
            .map(|line| (line, engine.heightmap().text_height(line)))
            .collect();
        let gutter_quad = if gutter {
            Some(fill(
                Bounds::new(bounds.origin, size(px(gutter_width), bounds.size.height)),
                color(engine.palette().gutter_bg),
            ))
        } else {
            None
        };
        let mut extra_height = 0.0;
        for (offset, line_tokens) in tokens.iter().enumerate() {
            let line_ix = first + offset;
            let line_range = engine.doc().line_range(line_ix);
            let paragraph_y = engine.heightmap().line_top(line_ix) - scroll + extra_height;
            let positions: Vec<_> = store.elements().iter().map(|e| (e.id, e.pos)).collect();
            let mut segments = segment_paragraph(
                engine.doc().as_str(),
                line_range.from..line_range.to,
                &positions,
            );
            if segments.is_empty() {
                segments.push(Segment::Text(line_range.from..line_range.to));
            }
            let markers: Vec<_> = segments
                .iter()
                .filter_map(|segment| match segment {
                    Segment::Block { marker, .. } => Some(marker.clone()),
                    Segment::Text(_) => None,
                })
                .collect();
            let owner = caret_owner(selection.head, &markers);
            let stroke_w = match engine.cursor_shape() {
                CursorShape::Bar => 2.0,
                CursorShape::Block | CursorShape::Underline => f32::from(font_size) * 0.6,
            };
            let mut stack = ParagraphStack::new(paragraph_y);
            let mut row_index = 0u32;
            for segment in segments {
                let line_start = match segment {
                    Segment::Text(ref range) => range.start,
                    Segment::Block {
                        element_id,
                        ref marker,
                    } => {
                        let Some(element) = store.elements().iter().find(|e| e.id == element_id)
                        else {
                            continue;
                        };
                        let rect = stack.push_block(
                            gutter_width as i32,
                            width as i32,
                            element.metrics.height,
                        );
                        if let Some(clipped) = clipped_media(rect, viewport) {
                            media.push((element.id, clipped));
                            raw_media.push((element.id, rect));
                        }
                        rows.push(VisualRow {
                            line: line_ix,
                            wrap_index: row_index,
                            byte_range: marker.clone(),
                            rect,
                            runs: vec![],
                        });
                        let Some(marker_index) = markers.iter().position(|m| m == marker) else {
                            continue;
                        };
                        ime_rows.push(marker_ime_row(rect, marker_index, &markers, stroke_w));
                        if selection_range.start < marker.end && marker.start < selection_range.end
                        {
                            backgrounds.push(fill(
                                Bounds::new(
                                    point(
                                        bounds.left() + px(rect.x as f32),
                                        bounds.top() + px(rect.y as f32),
                                    ),
                                    size(px(rect.w as f32), px(rect.h as f32)),
                                ),
                                color(engine.palette().selection),
                            ));
                        }
                        let edge = match owner {
                            CaretOwner::MarkerStart(i) if i == marker_index => Some(Edge::Start),
                            CaretOwner::MarkerEnd(i) if i == marker_index => Some(Edge::End),
                            _ => None,
                        };
                        if let Some(edge) = edge.filter(|_| selection.is_empty()) {
                            let (x, y, w, h) = marker_caret_rect(rect, edge, stroke_w);
                            foregrounds.push(fill(
                                Bounds::new(
                                    point(bounds.left() + px(x), bounds.top() + px(y)),
                                    size(px(w), px(h)),
                                ),
                                color(engine.palette().cursor),
                            ));
                        }
                        row_index += 1;
                        continue;
                    }
                };
                let Segment::Text(range) = segment else {
                    unreachable!()
                };
                let Some(text) = engine.doc().as_str().get(range.clone()) else {
                    continue;
                };
                let segment_offset = range.start - line_range.from;
                let segment_tokens: Vec<_> = line_tokens
                    .iter()
                    .filter_map(|token| {
                        let from = token.from.max(segment_offset);
                        let to = token.to.min(segment_offset + text.len());
                        (from < to).then(|| LineToken {
                            from: from - segment_offset,
                            to: to - segment_offset,
                            tag: token.tag,
                        })
                    })
                    .collect();
                let line_tokens = &segment_tokens;
                let expanded = ExpandedTabs::new(text);
                let line_style = line_formats
                    .iter()
                    .find(|format| format.line == line_ix)
                    .map(|format| &format.style);
                let runs = colored_runs(
                    &expanded,
                    line_tokens,
                    engine.palette(),
                    &style,
                    line_start,
                    line_style,
                    (&marks, store.spans()),
                );
                let sizes = size_ranges_for_segment(
                    engine.doc().as_str(),
                    range.clone(),
                    &expanded,
                    store.spans(),
                    f32::from(font_size),
                );
                let sized = if sizes.is_empty() {
                    None
                } else {
                    shape_sized_runs(window, &expanded.text, &runs, &sizes, f32::from(font_size))
                };
                let Some(layout) = text_cache.get_or_shape_wrapped(
                    &expanded.text,
                    font_size,
                    font_key,
                    &runs,
                    wrap.then_some(px(width.max(1.))),
                    window,
                ) else {
                    continue;
                };
                let y = stack.y();
                let natural_width = f32::from(layout.size(line_height).width).min(width);
                let offset = alignment_offset(store.block(line_ix).align, width, natural_width);
                let origin = point(
                    bounds.left() + px(gutter_width + offset),
                    bounds.top() + px(y),
                );
                if gutter && row_index == 0 {
                    let label = (line_ix + 1).to_string();
                    let run = TextRun {
                        len: label.len(),
                        font: style.font(),
                        color: color(engine.palette().gutter),
                        background_color: None,
                        underline: None,
                        strikethrough: None,
                    };
                    let shaped =
                        text_cache.get_or_shape_line(&label, font_size, font_key, &[run], window);
                    let x = (gutter_width - f32::from(shaped.width()) - 5.).max(0.);
                    gutter_lines.push((shaped, point(bounds.left() + px(x), bounds.top() + px(y))));
                }
                let mut breaks = vec![0];
                for boundary in layout.wrap_boundaries() {
                    let glyph = &layout.runs()[boundary.run_ix].glyphs[boundary.glyph_ix];
                    breaks.push(glyph.index);
                }
                breaks.push(expanded.text.len());
                let mut cumulative = Vec::new();
                let mut advance = 0.0;
                if let Some(fragments) = &sized {
                    for fragment in fragments {
                        for (index, _) in fragment.line.text.char_indices() {
                            cumulative.push((
                                fragment.range.start + index,
                                advance + f32::from(fragment.line.x_for_index(index)),
                            ));
                        }
                        advance += f32::from(fragment.line.width());
                    }
                    cumulative.push((expanded.text.len(), advance));
                    if wrap {
                        let whitespace: Vec<_> = expanded
                            .text
                            .char_indices()
                            .filter_map(|(i, ch)| ch.is_whitespace().then_some(i))
                            .collect();
                        breaks = wrap_breaks(&cumulative, &whitespace, width.max(1.0));
                    } else {
                        breaks = vec![0, expanded.text.len()];
                    }
                }
                let fragment_sizes: Vec<_> = sized.as_ref().map_or_else(Vec::new, |fragments| {
                    fragments
                        .iter()
                        .map(|f| (f.range.clone(), f32::from(f.font_size)))
                        .collect()
                });
                let background_index = backgrounds.len();
                let mut segment_height = 0.0;
                let shaped_line = &layout.unwrapped_layout;
                let is_justify = store.block(line_ix).align == BlockAlign::Justify;
                let mut total_fit_spacings: Option<Vec<f32>> = None;
                if is_justify && wrap {
                    let full_stops: Vec<(usize, f32)> = if sized.is_some() {
                        cumulative.clone()
                    } else {
                        expanded
                            .text
                            .char_indices()
                            .map(|(i, _)| (i, f32::from(shaped_line.x_for_index(i))))
                            .chain(std::iter::once((
                                expanded.text.len(),
                                f32::from(shaped_line.x_for_index(expanded.text.len())),
                            )))
                            .collect()
                    };
                    if let Some(planned) =
                        plan_total_fit_rows(&expanded.text, &full_stops, width.max(1.0))
                    {
                        breaks = std::iter::once(0)
                            .chain(planned.iter().map(|row| row.byte_range.end))
                            .collect();
                        total_fit_spacings =
                            Some(planned.into_iter().map(|row| row.word_spacing).collect());
                    }
                }
                let paint_line = (is_justify && sized.is_none()).then(|| {
                    text_cache.get_or_shape_line(&expanded.text, font_size, font_key, &runs, window)
                });
                let mut paint_cursor = paint_line.as_ref().map(ShapedLine::cursor);
                let boundaries: Vec<usize> = line_tokens
                    .iter()
                    .flat_map(|t| [line_start + t.from, line_start + t.to])
                    .collect();
                for (wrap_ix, pair) in breaks.windows(2).enumerate() {
                    let local = expanded.source(pair[0])..expanded.source(pair[1]);
                    let abs = line_start + local.start..line_start + local.end;
                    let baseline_x = shaped_line.x_for_index(pair[0]);
                    let row_y = y + segment_height;
                    let row_h = row_height(
                        pair[0]..pair[1],
                        &fragment_sizes,
                        f32::from(font_size),
                        f32::from(line_height),
                    );
                    segment_height += row_h;
                    let natural_stops: Vec<_> = if sized.is_some() {
                        let row_start_x = cumulative
                            .iter()
                            .find(|(i, _)| *i == pair[0])
                            .map_or(0.0, |(_, x)| *x);
                        cumulative
                            .iter()
                            .filter(|(i, _)| pair[0] <= *i && *i <= pair[1])
                            .map(|(i, x)| (*i, *x - row_start_x))
                            .collect()
                    } else {
                        expanded
                            .text
                            .char_indices()
                            .map(|(i, _)| i)
                            .chain(std::iter::once(expanded.text.len()))
                            .filter(|i| pair[0] <= *i && *i <= pair[1])
                            .map(|i| (i, f32::from(shaped_line.x_for_index(i) - baseline_x)))
                            .collect()
                    };
                    let row_text = expanded.text.get(pair[0]..pair[1]).unwrap_or("");
                    let mut gaps = Vec::new();
                    let mut in_word = false;
                    let mut gap = None;
                    for (index, ch) in row_text.char_indices() {
                        if ch.is_whitespace() {
                            if in_word {
                                gap = Some(pair[0] + index);
                            }
                        } else {
                            if let Some(gap) = gap.take() {
                                gaps.push(gap);
                            }
                            in_word = true;
                        }
                    }
                    let visible_end =
                        pair[0] + row_text.trim_end_matches(char::is_whitespace).len();
                    let row_width = natural_stops
                        .iter()
                        .find(|(i, _)| *i == visible_end)
                        .map_or(0.0, |(_, x)| *x);
                    let row_offset = if sized.is_some() {
                        alignment_offset(store.block(line_ix).align, width, row_width)
                    } else {
                        offset
                    };
                    let origin = point(
                        bounds.left() + px(gutter_width + row_offset),
                        bounds.top() + px(y),
                    );
                    let xmap = if let Some(spacing) =
                        total_fit_spacings.as_ref().and_then(|s| s.get(wrap_ix))
                    {
                        justify_row_with_spacing(&natural_stops, &gaps, *spacing)
                    } else {
                        justify_row(
                            &natural_stops,
                            &gaps,
                            row_width,
                            width,
                            is_justify && wrap_ix + 2 < breaks.len(),
                        )
                    };
                    let marker_edges: Vec<_> =
                        markers.iter().flat_map(|m| [m.start, m.end]).collect();
                    let fragment_edges: Vec<_> = fragment_sizes
                        .iter()
                        .flat_map(|(r, _)| [r.start, r.end])
                        .collect();
                    let geometry = build_row_geometry(
                        &RowInput {
                            source: text,
                            expanded: &expanded,
                            display_range: pair[0]..pair[1],
                            gaps: &gaps,
                            fragment_edges: &fragment_edges,
                            line_start,
                            origin_x: gutter_width + row_offset,
                            row_y,
                            row_height: row_h,
                            row_width: width,
                            last_row: wrap_ix + 2 == breaks.len(),
                            selection: &selection_range,
                            caret: (selection.is_empty() && owner == CaretOwner::Text)
                                .then_some(selection.head),
                            composition: composition.as_ref(),
                            boundaries: &boundaries,
                            marker_edges: &marker_edges,
                        },
                        &xmap,
                    );
                    if let Some(fragments) = &sized {
                        for (index, &(start, x)) in geometry.piece_xs.iter().enumerate() {
                            let end = geometry
                                .piece_xs
                                .get(index + 1)
                                .map_or(pair[1], |(byte, _)| *byte);
                            if let Some(fragment) = fragments
                                .iter()
                                .find(|f| f.range.start <= start && end <= f.range.end)
                            {
                                let mut cursor = fragment.line.cursor();
                                let _ = cursor.take_until(start - fragment.range.start);
                                let piece = cursor.take_until(end - fragment.range.start);
                                justified.push((
                                    piece,
                                    point(origin.x + px(x), bounds.top() + px(row_y)),
                                    px(row_h),
                                ));
                            }
                        }
                    } else if is_justify && let Some(paint_cursor) = paint_cursor.as_mut() {
                        for (index, &(start, x)) in geometry.piece_xs.iter().enumerate() {
                            let end = geometry
                                .piece_xs
                                .get(index + 1)
                                .map_or(pair[1], |(byte, _)| *byte);
                            let piece = paint_cursor.take_until(end);
                            let _ = start;
                            justified.push((
                                piece,
                                point(origin.x + px(x), bounds.top() + px(row_y)),
                                px(row_h),
                            ));
                        }
                    }
                    let row_rect = geometry.ime.rect;
                    for span in store.spans() {
                        if let (Some(bg), Some(range)) = (
                            span.highlight,
                            display_range_for_row(
                                &expanded,
                                line_start,
                                &(span.from..span.to),
                                &(pair[0]..pair[1]),
                            ),
                        ) {
                            let x0 = px(geometry.x_for_byte(range.start));
                            let x1 = px(geometry.x_for_byte(range.end));
                            backgrounds.push(fill(
                                Bounds::new(
                                    point(origin.x + x0, bounds.top() + px(row_y)),
                                    size(x1 - x0, px(row_h)),
                                ),
                                color(bg),
                            ));
                        }
                    }
                    for mark in engine.decor().all_marks() {
                        if let (Some(bg), Some(range)) = (
                            mark.style.background,
                            display_range_for_row(
                                &expanded,
                                line_start,
                                &(mark.from..mark.to),
                                &(pair[0]..pair[1]),
                            ),
                        ) {
                            let x0 = px(geometry.x_for_byte(range.start));
                            let x1 = px(geometry.x_for_byte(range.end));
                            backgrounds.push(fill(
                                Bounds::new(
                                    point(origin.x + x0, bounds.top() + px(row_y)),
                                    size(x1 - x0, px(row_h)),
                                ),
                                color(bg),
                            ));
                        }
                    }
                    if let Some((x0, x1)) = geometry.selection {
                        backgrounds.push(fill(
                            Bounds::new(
                                point(origin.x + px(x0), bounds.top() + px(row_y)),
                                size(px(x1 - x0), px(row_h)),
                            ),
                            color(engine.palette().selection),
                        ));
                    }
                    if let Some(caret_x) = geometry.caret_x {
                        let x = px(caret_x);
                        let (w, h, dy) = match engine.cursor_shape() {
                            CursorShape::Bar => (2.0, row_h, 0.0),
                            CursorShape::Block => (f32::from(font_size) * 0.6, row_h, 0.0),
                            CursorShape::Underline => {
                                (f32::from(font_size) * 0.6, 2.0, row_h - 2.0)
                            }
                        };
                        foregrounds.push(fill(
                            Bounds::new(
                                point(origin.x + x, bounds.top() + px(row_y + dy)),
                                size(px(w), px(h)),
                            ),
                            color(engine.palette().cursor),
                        ));
                    }
                    ime_rows.push(geometry.ime);
                    rows.push(VisualRow {
                        line: line_ix,
                        wrap_index: row_index + wrap_ix as u32,
                        byte_range: abs,
                        rect: row_rect,
                        runs: geometry.runs,
                    });
                }
                let text_rows = breaks.len().saturating_sub(1);
                if let Some(bg) = line_style.and_then(|s| s.background) {
                    backgrounds.insert(
                        background_index,
                        fill(
                            Bounds::new(origin, size(px(width), px(segment_height))),
                            color(bg),
                        ),
                    );
                }
                stack.push_text(segment_height);
                row_index += text_rows as u32;
                if !is_justify && sized.is_none() {
                    lines.push(PaintedLine { layout, origin });
                }
            }
            extra_height += stack.height() - engine.heightmap().text_height(line_ix);
            heights[line_ix].1 = stack.height();
        }
        let inputs = LayoutInputs {
            doc_version: engine.revision(),
            scroll_y: scroll as i32,
            viewport,
            wrap_width: if wrap { width as i32 } else { 0 },
            fold_version: 0,
            font_key,
            ime_marked_range: composition,
        };
        text_cache.evict_stale();
        self.owner.update(cx, |host, cx| {
            let heightmap = host.engine_mut().heightmap_mut();
            let previous_revision = heightmap.revision();
            heightmap.set_text_heights(&heights);
            if heightmap.revision() != previous_revision {
                cx.notify();
            }
            let surface = host.surface_mut();
            surface.restore_text_cache(text_cache);
            let media_changed = surface
                .snapshot()
                .is_none_or(|snapshot| snapshot.inputs != inputs || snapshot.media != media);
            if media_changed {
                cx.notify();
            }
            let revision = surface.publish(
                inputs,
                gutter_width as i32,
                clip_rows(rows, viewport),
                media,
            );
            surface.set_ime_rows(revision, ime_rows);
            host.set_rich_media(revision, raw_media);
        });
        TextPrepaint {
            lines,
            justified,
            backgrounds,
            foregrounds,
            line_height,
            gutter: gutter_quad,
            text_bounds: Bounds::new(
                point(bounds.left() + px(gutter_width), bounds.top()),
                size(px(width), bounds.size.height),
            ),
            gutter_bounds: Bounds::new(bounds.origin, size(px(gutter_width), bounds.size.height)),
            gutter_lines,
        }
    }

    fn paint(
        &mut self,
        _: Option<&GlobalElementId>,
        _: Option<&InspectorElementId>,
        _bounds: Bounds<Pixels>,
        _: &mut (),
        state: &mut TextPrepaint,
        window: &mut Window,
        cx: &mut App,
    ) {
        if let Some(gutter) = state.gutter.take() {
            window.paint_quad(gutter);
        }
        window.with_content_mask(
            Some(ContentMask {
                bounds: state.gutter_bounds,
            }),
            |window| {
                for (label, origin) in &state.gutter_lines {
                    let _ = label.paint(
                        *origin,
                        state.line_height,
                        TextAlign::Left,
                        None,
                        window,
                        cx,
                    );
                }
            },
        );
        window.with_content_mask(
            Some(ContentMask {
                bounds: state.text_bounds,
            }),
            |window| {
                for quad in state.backgrounds.drain(..) {
                    window.paint_quad(quad);
                }
                for line in &state.lines {
                    let _ = line.layout.paint(
                        line.origin,
                        state.line_height,
                        TextAlign::Left,
                        None,
                        window,
                        cx,
                    );
                }
                for (line, origin, height) in &state.justified {
                    let _ = line.paint(*origin, *height, TextAlign::Left, None, window, cx);
                }
                for quad in state.foregrounds.drain(..) {
                    window.paint_quad(quad);
                }
            },
        );
    }
}

#[cfg(test)]
#[path = "rich_text_tests.rs"]
mod tests;
