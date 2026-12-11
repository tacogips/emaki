//! Shared text host contract. Layout and paint follow gpui-pre 0.3.14
//! `examples/input.rs`, `text_layout.rs`, and `text_wrapper.rs`; the layout/paint
//! split is informed by Zed `crates/editor/src/element.rs`, and wrap mapping by
//! gpui-base 0.11.0 `input/editor/display_map`. No code is adapted from them.

use emaki_core::editor::EditorEngine;

use super::layout::SurfaceState;

/// State owned by a part that hosts the shared text element.
pub trait TextHost: 'static {
    fn engine(&self) -> &EditorEngine;
    fn engine_mut(&mut self) -> &mut EditorEngine;
    fn surface(&self) -> &SurfaceState;
    fn surface_mut(&mut self) -> &mut SurfaceState;
    fn gutter(&self) -> bool;
    fn wrap(&self) -> bool;
}

use super::layout::{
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
    LayoutId, PaintQuad, Pixels, Point, ShapedLine, Style, TextAlign, TextRun, Window, WrappedLine,
    fill, point, px, relative, size,
};
use std::{
    hash::{Hash, Hasher},
    ops::Range,
    rc::Rc,
};

/// A GPUI element which lays out and paints a host's core editor state.
pub struct TextElement<H: TextHost> {
    owner: Entity<H>,
    show_cursor: bool,
}

impl<H: TextHost> TextElement<H> {
    pub fn new(owner: Entity<H>) -> Self {
        Self {
            owner,
            show_cursor: true,
        }
    }

    #[must_use]
    pub fn show_cursor(mut self, show_cursor: bool) -> Self {
        self.show_cursor = show_cursor;
        self
    }
}

struct PaintedLine {
    layout: Rc<WrappedLine>,
    origin: Point<Pixels>,
}

pub struct TextPrepaint {
    lines: Vec<PaintedLine>,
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
    snapshot: Option<&super::layout::LayoutSnapshot>,
    width: i32,
    font: u64,
) -> bool {
    snapshot.is_some_and(|snapshot| {
        snapshot.inputs.wrap_width != width || snapshot.inputs.font_key != font
    })
}

fn colored_runs(
    text: &ExpandedTabs,
    tokens: &[LineToken],
    palette: &emaki_core::palette::Palette,
    style: &gpui::TextStyle,
    line_start: usize,
    line_style: Option<&LineFormatStyle>,
    marks: &[&Mark],
) -> Vec<TextRun> {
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

impl<H: TextHost> Element for TextElement<H> {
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
        let (engine, gutter, wrap, first, tokens, mut text_cache) =
            self.owner.update(cx, |host, cx| {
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
                (engine.clone(), gutter, wrap, first, tokens, text_cache)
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
        let mut ime_rows = Vec::new();
        let mut lines = Vec::new();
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
            let text = engine.doc().line_text(line_ix);
            let line_start = engine.doc().line_range(line_ix).from;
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
                &marks,
            );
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
            let y = engine.heightmap().line_top(line_ix) - scroll + extra_height;
            let origin = point(bounds.left() + px(gutter_width), bounds.top() + px(y));
            if let Some(bg) = line_style.and_then(|s| s.background) {
                backgrounds.push(fill(
                    Bounds::new(origin, size(px(width), layout.size(line_height).height)),
                    color(bg),
                ));
            }
            if gutter {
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
            let shaped_line = &layout.unwrapped_layout;
            let boundaries: Vec<usize> = line_tokens
                .iter()
                .flat_map(|t| [line_start + t.from, line_start + t.to])
                .collect();
            for (wrap_ix, pair) in breaks.windows(2).enumerate() {
                let local = expanded.source(pair[0])..expanded.source(pair[1]);
                let abs = line_start + local.start..line_start + local.end;
                let baseline_x = shaped_line.x_for_index(pair[0]);
                let row_y = y + wrap_ix as f32 * f32::from(line_height);
                let mut geom = Vec::new();
                for bytes in split_runs(&text[local.clone()], line_start + local.start, &boundaries)
                {
                    let x0 = shaped_line.x_for_index(expanded.display(bytes.start - line_start))
                        - baseline_x;
                    let x1 = shaped_line.x_for_index(expanded.display(bytes.end - line_start))
                        - baseline_x;
                    geom.push(GeomRun {
                        composing: composition
                            .as_ref()
                            .is_some_and(|c| c.start < bytes.end && bytes.start < c.end),
                        byte_range: bytes,
                        rect: IRect {
                            x: gutter_width as i32 + integer(x0),
                            y: row_y.floor() as i32,
                            w: integer(x1 - x0).max(1),
                            h: integer(line_height).max(1),
                        },
                    });
                }
                let row_rect = IRect {
                    x: gutter_width as i32,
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
                        let x = shaped_line.x_for_index(display_start) - baseline_x;
                        stops.push((line_start + source_start, gutter_width as i32 + integer(x)));
                    }
                    let start = display_start.max(pair[0]);
                    let end = display_end.min(pair[1]);
                    if start < end {
                        let x0 = shaped_line.x_for_index(start) - baseline_x;
                        let x1 = shaped_line.x_for_index(end) - baseline_x;
                        glyphs.push(ImeGlyph {
                            bytes: line_start + source_start..line_start + source_end,
                            x0: gutter_width as i32 + integer(x0),
                            x1: gutter_width as i32 + integer(x1),
                        });
                    }
                }
                if wrap_ix + 2 == breaks.len() {
                    let x = shaped_line.x_for_index(pair[1]) - baseline_x;
                    stops.push((line_start + text.len(), gutter_width as i32 + integer(x)));
                }
                ime_rows.push(ImeRow {
                    rect: row_rect,
                    stops,
                    glyphs,
                });
                if let Some(selected) = display_range_for_row(
                    &expanded,
                    line_start,
                    &selection_range,
                    &(pair[0]..pair[1]),
                ) {
                    let x0 = shaped_line.x_for_index(selected.start) - baseline_x;
                    let x1 = shaped_line.x_for_index(selected.end) - baseline_x;
                    backgrounds.push(fill(
                        Bounds::new(
                            point(origin.x + x0, bounds.top() + px(row_y)),
                            size(x1 - x0, line_height),
                        ),
                        color(engine.palette().selection),
                    ));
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
                        let x0 = shaped_line.x_for_index(range.start) - baseline_x;
                        let x1 = shaped_line.x_for_index(range.end) - baseline_x;
                        backgrounds.push(fill(
                            Bounds::new(
                                point(origin.x + x0, bounds.top() + px(row_y)),
                                size(x1 - x0, line_height),
                            ),
                            color(bg),
                        ));
                    }
                }
                if self.show_cursor
                    && let Some(caret) = selection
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
                    let x = shaped_line.x_for_index(caret) - baseline_x;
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
                    wrap_index: wrap_ix as u32,
                    byte_range: abs,
                    rect: row_rect,
                    runs: geom,
                });
            }
            let measured_height = (breaks.len().saturating_sub(1) as f32) * f32::from(line_height);
            extra_height += measured_height - engine.heightmap().text_height(line_ix);
            heights[line_ix].1 = measured_height;
            lines.push(PaintedLine { layout, origin });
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
            let revision = surface.publish(
                inputs,
                gutter_width as i32,
                clip_rows(rows, viewport),
                vec![],
            );
            surface.set_ime_rows(revision, ime_rows);
        });
        TextPrepaint {
            lines,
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
                for quad in state.foregrounds.drain(..) {
                    window.paint_quad(quad);
                }
            },
        );
    }
}

#[cfg(test)]
mod tests {
    use super::{
        ExpandedTabs, caret_in_row, color, colored_runs, display_range_for_row,
        wrap_metrics_changed,
    };
    use emaki_core::{
        decor::{Mark, MarkStyle, UnderlineStyle},
        highlight::LineToken,
        palette::{Palette, Rgba},
    };

    #[test]
    fn expanded_tabs_preserve_utf8_document_offsets() {
        let expanded = ExpandedTabs::new("猫😀\t犬\tX");
        assert_eq!(expanded.text, "猫😀  犬   X");
        assert_eq!(expanded.display(7), 7);
        assert_eq!(expanded.display(8), 9);
        assert_eq!(expanded.source(8), 7);
        assert_eq!(expanded.source(9), 8);
        assert_eq!(expanded.source(expanded.display(11)), 11);
        assert_eq!(expanded.source(expanded.text.len()), 13);
    }

    #[test]
    fn edits_keep_measured_wrap_height_until_font_or_width_changes() {
        use super::super::layout::{IRect, LayoutInputs, SurfaceState};
        use emaki_core::editor::{EditorConfig, EditorEngine};
        let mut engine = EditorEngine::new("one\ntwo\nthree", EditorConfig::default());
        engine.heightmap_mut().set_text_heights(&[(0, 60.0)]);
        let inputs = LayoutInputs {
            doc_version: engine.revision(),
            scroll_y: 0,
            viewport: IRect {
                x: 0,
                y: 0,
                w: 100,
                h: 40,
            },
            wrap_width: 100,
            fold_version: 0,
            font_key: 7,
            ime_marked_range: None,
        };
        let mut surface = SurfaceState::default();
        surface.publish(inputs, 0, vec![], vec![]);
        assert!(engine.insert_text("x"));
        assert!(!wrap_metrics_changed(surface.snapshot(), 100, 7));
        assert_eq!(engine.heightmap().text_height(0), 60.0);
        assert!(wrap_metrics_changed(surface.snapshot(), 90, 7));
        assert!(wrap_metrics_changed(surface.snapshot(), 100, 8));
    }

    #[test]
    fn split_tab_selection_and_caret_use_display_rows() {
        let text = ExpandedTabs::new("a\tb");
        assert_eq!(
            display_range_for_row(&text, 10, &(11..12), &(0..2)),
            Some(1..2)
        );
        assert_eq!(
            display_range_for_row(&text, 10, &(11..12), &(2..5)),
            Some(2..4)
        );
        assert_eq!(caret_in_row(&text, 10, 11, &(0..2), false), Some(1));
        assert_eq!(caret_in_row(&text, 10, 11, &(2..5), true), None);
        assert_eq!(caret_in_row(&text, 10, 12, &(2..5), true), Some(4));
        assert_eq!(caret_in_row(&text, 10, 13, &(2..5), true), Some(5));
    }

    #[test]
    fn decoration_overrides_syntax_on_its_source_range() {
        let text = ExpandedTabs::new("猫\tX");
        let mut palette = Palette::fallback();
        let syntax = Rgba::from_u8(10, 20, 30, 255);
        let marked = Rgba::from_u8(200, 30, 40, 255);
        palette.tokens.insert("test".into(), syntax);
        let token = LineToken {
            from: 0,
            to: 5,
            tag: "test",
        };
        let mark = Mark::new(
            3,
            4,
            MarkStyle {
                color: Some(marked),
                underline: Some(UnderlineStyle {
                    color: marked,
                    thickness: 2,
                }),
                ..Default::default()
            },
        );
        let runs = colored_runs(
            &text,
            &[token],
            &palette,
            &gpui::TextStyle::default(),
            0,
            None,
            &[&mark],
        );
        assert_eq!(
            runs.iter().map(|r| r.len).collect::<Vec<_>>(),
            vec![3, 3, 1]
        );
        assert_eq!(runs[0].color, color(syntax));
        assert_eq!(runs[1].color, color(marked));
        assert!(runs[1].underline.is_some());
        assert_eq!(runs[2].color, color(syntax));
    }
}
