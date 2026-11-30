//! Shared text host contract. Layout and paint follow gpui-pre 0.3.14
//! `examples/input.rs`, `text_layout.rs`, and `text_wrapper.rs`; the layout/paint
//! split is informed by Zed `crates/editor/src/element.rs`, and wrap mapping by
//! gpui-base 0.11.0 `input/editor/display_map`. No code is adapted from them.

use super::layout_rules::{Segment, segment_paragraph};
use super::row_map::justify_row;
use super::stack_rules::ParagraphStack;
use crate::kit::text_element::TextHost;
use emaki_core::rich::{BlockAlign, RichSpan, RichStore};

/// Rich state used by the text layout adapter.
pub(super) trait RichTextHost: TextHost {
    fn rich_store(&self) -> &RichStore;
    fn set_rich_media(&mut self, revision: u64, media: Vec<(u64, IRect)>);
}

use crate::kit::layout::{
    GeomRun, IRect, ImeGlyph, ImeRow, LayoutInputs, VisualRow, clip_rows, split_runs,
};
use emaki_core::{
    decor::{FontStyle, FontWeight, LineFormatStyle, Mark},
    highlight::LineToken,
    palette::Rgba as CoreRgba,
    vim::CursorShape,
};
use gpui::{
    App, Bounds, ContentMask, Element, ElementId, Entity, GlobalElementId, InspectorElementId,
    LayoutId, PaintQuad, Pixels, Point, ShapedLine, SharedString, Style, TextAlign, TextRun,
    Window, WrappedLine, fill, point, px, relative, size,
};
use std::{
    hash::{Hash, Hasher},
    ops::Range,
};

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
    layout: WrappedLine,
    origin: Point<Pixels>,
}

pub struct TextPrepaint {
    lines: Vec<PaintedLine>,
    justified: Vec<(ShapedLine, Point<Pixels>)>,
    backgrounds: Vec<PaintQuad>,
    foregrounds: Vec<PaintQuad>,
    line_height: Pixels,
    gutter: Option<PaintQuad>,
    text_bounds: Bounds<Pixels>,
    gutter_bounds: Bounds<Pixels>,
    gutter_lines: Vec<(ShapedLine, Point<Pixels>)>,
}

/// Maps document byte boundaries to the text passed to the shaper.
struct ExpandedTabs {
    text: String,
    boundaries: Vec<(usize, usize)>,
}

impl ExpandedTabs {
    fn new(source: &str) -> Self {
        let mut text = String::new();
        let mut boundaries = vec![(0, 0)];
        let mut column = 0usize;
        for (index, ch) in source.char_indices() {
            if ch == '\t' {
                let count = 4 - column % 4;
                text.extend(std::iter::repeat_n(' ', count));
                column += count;
            } else {
                text.push(ch);
                column += 1;
            }
            boundaries.push((index + ch.len_utf8(), text.len()));
        }
        Self { text, boundaries }
    }
    fn display(&self, source: usize) -> usize {
        let index = self
            .boundaries
            .partition_point(|&(s, _)| s <= source)
            .saturating_sub(1);
        self.boundaries[index].1
    }
    fn source(&self, display: usize) -> usize {
        let index = self
            .boundaries
            .partition_point(|&(_, d)| d <= display)
            .saturating_sub(1);
        self.boundaries[index].0
    }
}

fn color(c: CoreRgba) -> gpui::Hsla {
    gpui::Rgba {
        r: c.r,
        g: c.g,
        b: c.b,
        a: c.a,
    }
    .into()
}

fn integer(v: Pixels) -> i32 {
    f32::from(v).floor() as i32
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
        BlockAlign::Left | BlockAlign::Justify => 0.0,
        BlockAlign::Center => available / 2.0,
        BlockAlign::Right => available,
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

fn colored_runs(
    text: &ExpandedTabs,
    tokens: &[LineToken],
    palette: &emaki_core::palette::Palette,
    style: &gpui::TextStyle,
    line_start: usize,
    line_style: Option<&LineFormatStyle>,
    decorations: (&[&Mark], &[RichSpan]),
) -> Vec<TextRun> {
    let (marks, spans) = decorations;
    let mut out = Vec::new();
    let source_len = text.boundaries.last().map_or(0, |b| b.0);
    let mut boundaries = vec![0, source_len];
    for token in tokens {
        boundaries.extend([token.from.min(source_len), token.to.min(source_len)]);
    }
    for mark in marks {
        boundaries.extend([
            mark.from.saturating_sub(line_start).min(source_len),
            mark.to.saturating_sub(line_start).min(source_len),
        ]);
    }
    for span in spans {
        boundaries.extend([
            span.from.saturating_sub(line_start).min(source_len),
            span.to.saturating_sub(line_start).min(source_len),
        ]);
    }
    boundaries.sort_unstable();
    boundaries.dedup();
    for pair in boundaries.windows(2) {
        let start = pair[0];
        let end = pair[1];
        let len = text.display(end).saturating_sub(text.display(start));
        if len == 0 {
            continue;
        }
        let syntax = tokens
            .iter()
            .find(|t| t.from <= start && start < t.to)
            .and_then(|t| palette.tokens.get(t.tag))
            .copied();
        let mut foreground = line_style
            .and_then(|s| s.color)
            .or(syntax)
            .unwrap_or(palette.text);
        let mut font = style.font();
        if let Some(weight) = line_style.and_then(|s| s.font_weight) {
            font.weight = match weight {
                FontWeight::Normal => gpui::FontWeight::NORMAL,
                FontWeight::Bold => gpui::FontWeight::BOLD,
            };
        }
        if let Some(font_style) = line_style.and_then(|s| s.font_style) {
            font.style = match font_style {
                FontStyle::Normal => gpui::FontStyle::Normal,
                FontStyle::Italic => gpui::FontStyle::Italic,
            };
        }
        let mut underline = None;
        let mut strikethrough = None;
        for mark in marks
            .iter()
            .filter(|m| m.from < line_start + end && line_start + start < m.to)
        {
            if let Some(c) = mark.style.color {
                foreground = c;
            }
            if let Some(opacity) = mark.style.opacity {
                foreground = foreground.mul_alpha(opacity);
            }
            if let Some(weight) = mark.style.font_weight {
                font.weight = match weight {
                    FontWeight::Normal => gpui::FontWeight::NORMAL,
                    FontWeight::Bold => gpui::FontWeight::BOLD,
                };
            }
            if let Some(font_style) = mark.style.font_style {
                font.style = match font_style {
                    FontStyle::Normal => gpui::FontStyle::Normal,
                    FontStyle::Italic => gpui::FontStyle::Italic,
                };
            }
            if let Some(u) = mark.style.underline {
                underline = Some(gpui::UnderlineStyle {
                    color: Some(color(u.color)),
                    thickness: px(f32::from(u.thickness)),
                    wavy: false,
                });
            }
            if let Some(c) = mark.style.strike {
                strikethrough = Some(gpui::StrikethroughStyle {
                    color: Some(color(c)),
                    thickness: px(1.),
                });
            }
        }
        for span in spans
            .iter()
            .filter(|span| span.from < line_start + end && line_start + start < span.to)
        {
            if let Some(bold) = span.bold {
                font.weight = if bold {
                    gpui::FontWeight::BOLD
                } else {
                    gpui::FontWeight::NORMAL
                };
            }
            if let Some(italic) = span.italic {
                font.style = if italic {
                    gpui::FontStyle::Italic
                } else {
                    gpui::FontStyle::Normal
                };
            }
            if let Some(c) = span.color {
                foreground = c;
            }
            if let Some(enabled) = span.underline {
                underline = enabled.then(|| gpui::UnderlineStyle {
                    color: Some(color(foreground)),
                    thickness: px(1.0),
                    wavy: false,
                });
            }
            if let Some(enabled) = span.strike {
                strikethrough = enabled.then(|| gpui::StrikethroughStyle {
                    color: Some(color(foreground)),
                    thickness: px(1.0),
                });
            }
        }
        if let Some(opacity) = line_style.and_then(|s| s.opacity) {
            foreground = foreground.mul_alpha(opacity);
        }
        out.push(TextRun {
            len,
            font,
            color: color(foreground),
            background_color: None,
            underline,
            strikethrough,
        });
    }
    out
}

fn row_intersection(range: &Range<usize>, row: &Range<usize>) -> Option<Range<usize>> {
    let start = range.start.max(row.start);
    let end = range.end.min(row.end);
    (start < end).then_some(start..end)
}

fn display_range_for_row(
    text: &ExpandedTabs,
    line_start: usize,
    source: &Range<usize>,
    row: &Range<usize>,
) -> Option<Range<usize>> {
    let line_end = line_start + text.boundaries.last().map_or(0, |b| b.0);
    let clipped = row_intersection(source, &(line_start..line_end))?;
    row_intersection(
        &(text.display(clipped.start - line_start)..text.display(clipped.end - line_start)),
        row,
    )
}

fn caret_in_row(
    text: &ExpandedTabs,
    line_start: usize,
    caret: usize,
    row: &Range<usize>,
    last_row: bool,
) -> Option<usize> {
    let line_end = line_start + text.boundaries.last().map_or(0, |b| b.0);
    if caret < line_start || caret > line_end {
        return None;
    }
    let display = text.display(caret - line_start);
    (row.start <= display && (display < row.end || (last_row && display == row.end)))
        .then_some(display)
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
        let (engine, store, gutter, wrap, first, tokens) = self.owner.update(cx, |host, cx| {
            let store = host.rich_store().clone();
            let gutter = host.gutter();
            let wrap = host.wrap();
            let width = (f32::from(bounds.size.width) - if gutter { 40.0 } else { 0.0 }).max(0.0);
            let expected_width = if wrap { width as i32 } else { 0 };
            let stale_heights =
                wrap_metrics_changed(host.surface().snapshot(), expected_width, font_key);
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
            (engine.clone(), store, gutter, wrap, first, tokens)
        });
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
                        ime_rows.push(ImeRow {
                            rect,
                            stops: vec![(marker.start, rect.x), (marker.end, rect.x + rect.w)],
                            glyphs: vec![ImeGlyph {
                                bytes: marker.clone(),
                                x0: rect.x,
                                x1: rect.x + rect.w,
                            }],
                        });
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
                        if selection.is_empty() && selection.head == marker.start {
                            foregrounds.push(fill(
                                Bounds::new(
                                    point(
                                        bounds.left() + px(rect.x as f32),
                                        bounds.top() + px(rect.y as f32),
                                    ),
                                    size(px(2.0), px(rect.h as f32)),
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
                let Ok(shaped) = window.text_system().shape_text(
                    SharedString::from(expanded.text.clone()),
                    font_size,
                    &runs,
                    wrap.then_some(px(width.max(1.))),
                    None,
                ) else {
                    continue;
                };
                let Some(layout) = shaped.into_iter().next() else {
                    continue;
                };
                let y = stack.y();
                let natural_width = f32::from(layout.size(line_height).width).min(width);
                let offset = alignment_offset(store.block(line_ix).align, width, natural_width);
                let origin = point(
                    bounds.left() + px(gutter_width + offset),
                    bounds.top() + px(y),
                );
                if let Some(bg) = line_style.and_then(|s| s.background) {
                    backgrounds.push(fill(
                        Bounds::new(origin, size(px(width), layout.size(line_height).height)),
                        color(bg),
                    ));
                }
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
                        window
                            .text_system()
                            .shape_line(label.into(), font_size, &[run], None);
                    let x = (gutter_width - f32::from(shaped.width()) - 5.).max(0.);
                    gutter_lines.push((shaped, point(bounds.left() + px(x), bounds.top() + px(y))));
                }
                let mut breaks = vec![0];
                for boundary in layout.wrap_boundaries() {
                    let glyph = &layout.runs()[boundary.run_ix].glyphs[boundary.glyph_ix];
                    breaks.push(glyph.index);
                }
                breaks.push(expanded.text.len());
                let shaped_line = &layout.unwrapped_layout;
                let paint_line = window.text_system().shape_line(
                    SharedString::from(expanded.text.clone()),
                    font_size,
                    &runs,
                    None,
                );
                let mut paint_cursor = paint_line.cursor();
                let is_justify = store.block(line_ix).align == BlockAlign::Justify;
                let boundaries: Vec<usize> = line_tokens
                    .iter()
                    .flat_map(|t| [line_start + t.from, line_start + t.to])
                    .collect();
                for (wrap_ix, pair) in breaks.windows(2).enumerate() {
                    let local = expanded.source(pair[0])..expanded.source(pair[1]);
                    let abs = line_start + local.start..line_start + local.end;
                    let baseline_x = shaped_line.x_for_index(pair[0]);
                    let row_y = y + wrap_ix as f32 * f32::from(line_height);
                    let natural_stops: Vec<_> = expanded
                        .text
                        .char_indices()
                        .map(|(i, _)| i)
                        .chain(std::iter::once(expanded.text.len()))
                        .filter(|i| pair[0] <= *i && *i <= pair[1])
                        .map(|i| (i, f32::from(shaped_line.x_for_index(i) - baseline_x)))
                        .collect();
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
                    let row_width = f32::from(shaped_line.x_for_index(pair[1]) - baseline_x);
                    let xmap = justify_row(
                        &natural_stops,
                        &gaps,
                        row_width,
                        width,
                        is_justify && wrap_ix + 2 < breaks.len(),
                    );
                    let mapped = |byte| px(xmap.x_for_byte(byte));
                    if is_justify {
                        let mut piece_start = pair[0];
                        for end in gaps
                            .iter()
                            .map(|gap| {
                                gap + expanded.text[*gap..]
                                    .chars()
                                    .next()
                                    .map_or(0, char::len_utf8)
                            })
                            .chain(std::iter::once(pair[1]))
                        {
                            let piece = paint_cursor.take_until(end);
                            justified.push((
                                piece,
                                point(origin.x + mapped(piece_start), bounds.top() + px(row_y)),
                            ));
                            piece_start = end;
                        }
                    }
                    let mut geom = Vec::new();
                    for bytes in
                        split_runs(&text[local.clone()], line_start + local.start, &boundaries)
                    {
                        let x0 = mapped(expanded.display(bytes.start - line_start));
                        let x1 = mapped(expanded.display(bytes.end - line_start));
                        geom.push(GeomRun {
                            composing: composition
                                .as_ref()
                                .is_some_and(|c| c.start < bytes.end && bytes.start < c.end),
                            byte_range: bytes,
                            rect: IRect {
                                x: (gutter_width + offset) as i32 + integer(x0),
                                y: row_y.floor() as i32,
                                w: integer(x1 - x0).max(1),
                                h: integer(line_height).max(1),
                            },
                        });
                    }
                    let row_rect = IRect {
                        x: (gutter_width + offset) as i32,
                        y: row_y.floor() as i32,
                        w: width as i32,
                        h: integer(line_height).max(1),
                    };
                    let mut stops = Vec::new();
                    let mut glyphs = Vec::new();
                    for pair_offsets in expanded.boundaries.windows(2) {
                        let (source_start, display_start) = pair_offsets[0];
                        let (source_end, display_end) = pair_offsets[1];
                        if display_start >= pair[0]
                            && (display_start < pair[1]
                                || (wrap_ix + 2 == breaks.len() && display_start == pair[1]))
                        {
                            let x = mapped(display_start);
                            stops.push((
                                line_start + source_start,
                                (gutter_width + offset) as i32 + integer(x),
                            ));
                        }
                        let start = display_start.max(pair[0]);
                        let end = display_end.min(pair[1]);
                        if start < end {
                            let x0 = mapped(start);
                            let x1 = mapped(end);
                            glyphs.push(ImeGlyph {
                                bytes: line_start + source_start..line_start + source_end,
                                x0: (gutter_width + offset) as i32 + integer(x0),
                                x1: (gutter_width + offset) as i32 + integer(x1),
                            });
                        }
                    }
                    if wrap_ix + 2 == breaks.len() {
                        let x = mapped(pair[1]);
                        stops.push((
                            line_start + text.len(),
                            (gutter_width + offset) as i32 + integer(x),
                        ));
                    }
                    ime_rows.push(ImeRow {
                        rect: row_rect,
                        stops,
                        glyphs,
                    });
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
                            let x0 = mapped(range.start);
                            let x1 = mapped(range.end);
                            backgrounds.push(fill(
                                Bounds::new(
                                    point(origin.x + x0, bounds.top() + px(row_y)),
                                    size(x1 - x0, line_height),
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
                            let x0 = mapped(range.start);
                            let x1 = mapped(range.end);
                            backgrounds.push(fill(
                                Bounds::new(
                                    point(origin.x + x0, bounds.top() + px(row_y)),
                                    size(x1 - x0, line_height),
                                ),
                                color(bg),
                            ));
                        }
                    }
                    if let Some(selected) = display_range_for_row(
                        &expanded,
                        line_start,
                        &selection_range,
                        &(pair[0]..pair[1]),
                    ) {
                        let x0 = mapped(selected.start);
                        let x1 = mapped(selected.end);
                        backgrounds.push(fill(
                            Bounds::new(
                                point(origin.x + x0, bounds.top() + px(row_y)),
                                size(x1 - x0, line_height),
                            ),
                            color(engine.palette().selection),
                        ));
                    }
                    if let Some(caret) = selection
                        .is_empty()
                        .then(|| {
                            caret_in_row(
                                &expanded,
                                line_start,
                                selection.head,
                                &(pair[0]..pair[1]),
                                wrap_ix + 2 == breaks.len(),
                            )
                        })
                        .flatten()
                    {
                        let x = mapped(caret);
                        let (w, h, dy) = match engine.cursor_shape() {
                            CursorShape::Bar => (2.0, f32::from(line_height), 0.0),
                            CursorShape::Block => {
                                (f32::from(font_size) * 0.6, f32::from(line_height), 0.0)
                            }
                            CursorShape::Underline => (
                                f32::from(font_size) * 0.6,
                                2.0,
                                f32::from(line_height) - 2.0,
                            ),
                        };
                        foregrounds.push(fill(
                            Bounds::new(
                                point(origin.x + x, bounds.top() + px(row_y + dy)),
                                size(px(w), px(h)),
                            ),
                            color(engine.palette().cursor),
                        ));
                    }
                    rows.push(VisualRow {
                        line: line_ix,
                        wrap_index: row_index + wrap_ix as u32,
                        byte_range: abs,
                        rect: row_rect,
                        runs: geom,
                    });
                }
                let text_rows = breaks.len().saturating_sub(1);
                stack.push_text(text_rows as f32 * f32::from(line_height));
                row_index += text_rows as u32;
                if !is_justify {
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
        self.owner.update(cx, |host, cx| {
            let heightmap = host.engine_mut().heightmap_mut();
            let previous_revision = heightmap.revision();
            heightmap.set_text_heights(&heights);
            if heightmap.revision() != previous_revision {
                cx.notify();
            }
            let surface = host.surface_mut();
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
                for (line, origin) in &state.justified {
                    let _ = line.paint(
                        *origin,
                        state.line_height,
                        TextAlign::Left,
                        None,
                        window,
                        cx,
                    );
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
