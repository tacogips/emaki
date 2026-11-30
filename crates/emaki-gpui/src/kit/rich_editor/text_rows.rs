//! Text expansion and style runs for rich layout.
use super::rich_text_element::color;
use emaki_core::{
    decor::{FontStyle, FontWeight, LineFormatStyle, Mark},
    highlight::LineToken,
    rich::RichSpan,
};
use gpui::{TextRun, px};
use std::ops::Range;

/// Maps document byte boundaries to the text passed to the shaper.
pub(super) struct ExpandedTabs {
    pub(super) text: String,
    pub(super) boundaries: Vec<(usize, usize)>,
}

impl ExpandedTabs {
    pub(super) fn new(source: &str) -> Self {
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
    pub(super) fn display_exact(&self, source: usize) -> Option<usize> {
        self.boundaries
            .binary_search_by_key(&source, |&(s, _)| s)
            .ok()
            .map(|index| self.boundaries[index].1)
    }
    pub(super) fn display(&self, source: usize) -> usize {
        let index = self
            .boundaries
            .partition_point(|&(s, _)| s <= source)
            .saturating_sub(1);
        self.boundaries[index].1
    }
    pub(super) fn source(&self, display: usize) -> usize {
        let index = self
            .boundaries
            .partition_point(|&(_, d)| d <= display)
            .saturating_sub(1);
        self.boundaries[index].0
    }
}

pub(super) fn colored_runs(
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

pub(super) fn display_range_for_row(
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

pub(super) fn caret_in_row(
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
