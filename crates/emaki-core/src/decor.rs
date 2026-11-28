//! Decorations (marks, line formats), edit mapping, and precedence resolution.
//! Ported from `proofs/Emaki/Decor.lean` and `src/decor/*`.

use std::collections::BTreeMap;

use crate::doc::{Assoc, Document, Edit};
use crate::palette::Rgba;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FontWeight {
    Normal,
    Bold,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FontStyle {
    Normal,
    Italic,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct UnderlineStyle {
    pub color: Rgba,
    pub thickness: u8,
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct MarkStyle {
    pub color: Option<Rgba>,
    pub background: Option<Rgba>,
    pub font_weight: Option<FontWeight>,
    pub font_style: Option<FontStyle>,
    pub underline: Option<UnderlineStyle>,
    pub strike: Option<Rgba>,
    pub opacity: Option<f32>,
    pub min_width: Option<f32>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct Mark {
    pub from: usize,
    pub to: usize,
    pub style: MarkStyle,
}

impl Mark {
    pub fn new(from: usize, to: usize, style: MarkStyle) -> Self {
        Self { from, to, style }
    }

    /// Map mark through an edit (`Emaki.Decor.mapMark`).
    pub fn map_through(&self, edit: &Edit) -> Option<Self> {
        let from = edit.map_pos(Assoc::After, self.from);
        let to = edit.map_pos(Assoc::Before, self.to);
        if from >= to && self.style.min_width.is_none() {
            return None;
        }
        Some(Self {
            from,
            to: from.max(to),
            style: self.style.clone(),
        })
    }
}

#[derive(Debug, Clone, Default, PartialEq)]
pub struct LineFormatStyle {
    pub background: Option<Rgba>,
    pub color: Option<Rgba>,
    pub font_weight: Option<FontWeight>,
    pub font_style: Option<FontStyle>,
    pub opacity: Option<f32>,
    pub bar_color: Option<Rgba>,
    pub bar_width: Option<f32>,
    pub gutter_marker: Option<(String, Rgba)>,
    pub gutter_background: Option<Rgba>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct LineFormat {
    pub pos: usize,
    pub style: LineFormatStyle,
}

#[derive(Debug, Clone, PartialEq)]
pub struct ResolvedLineFormat {
    pub line: usize,
    pub style: LineFormatStyle,
}

/// Owner-keyed store of static marks and line formats (`src/decor/store.ts`).
#[derive(Debug, Clone, Default)]
pub struct DecorationStore {
    marks: BTreeMap<String, Vec<Mark>>,
    line_formats: BTreeMap<String, Vec<LineFormat>>,
    revision: u64,
}

impl DecorationStore {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn set_marks(&mut self, owner: impl Into<String>, marks: Vec<Mark>, doc_len: usize) {
        let valid: Vec<Mark> = marks
            .into_iter()
            .filter(|m| m.from <= m.to && m.to <= doc_len)
            .collect();
        self.marks.insert(owner.into(), valid);
        self.revision += 1;
    }

    pub fn clear_marks(&mut self, owner: &str) {
        if self.marks.remove(owner).is_some() {
            self.revision += 1;
        }
    }

    pub fn set_line_formats(
        &mut self,
        owner: impl Into<String>,
        formats: Vec<LineFormat>,
        doc_len: usize,
    ) {
        let valid: Vec<LineFormat> = formats.into_iter().filter(|f| f.pos <= doc_len).collect();
        self.line_formats.insert(owner.into(), valid);
        self.revision += 1;
    }

    pub fn clear_line_formats(&mut self, owner: &str) {
        if self.line_formats.remove(owner).is_some() {
            self.revision += 1;
        }
    }

    pub fn map_through_edit(&mut self, edit: &Edit) {
        let mut changed = false;
        for list in self.marks.values_mut() {
            let next: Vec<Mark> = list.iter().filter_map(|m| m.map_through(edit)).collect();
            *list = next;
            changed = true;
        }
        for list in self.line_formats.values_mut() {
            let next: Vec<LineFormat> = list
                .iter()
                .filter_map(|f| {
                    // Drop formats strictly inside a deleted range (`MapMode.TrackDel`).
                    if f.pos > edit.from && f.pos < edit.to {
                        None
                    } else {
                        Some(LineFormat {
                            pos: edit.map_pos(Assoc::Before, f.pos),
                            style: f.style.clone(),
                        })
                    }
                })
                .collect();
            *list = next;
            changed = true;
        }
        if changed {
            self.revision += 1;
        }
    }

    pub fn all_marks(&self) -> impl Iterator<Item = &Mark> {
        self.marks.values().flat_map(|v| v.iter())
    }

    pub fn resolve_line_formats(&self, doc: &Document) -> Vec<ResolvedLineFormat> {
        self.line_formats
            .values()
            .flat_map(|v| v.iter())
            .map(|f| ResolvedLineFormat {
                line: doc.line_at_offset(f.pos),
                style: f.style.clone(),
            })
            .collect()
    }
}

/// Plain-mode text color precedence: `default < syntax < line < mark` (`Emaki.Decor.resolvePlainColor`).
pub fn resolve_plain_color(
    default: Rgba,
    syntax: Option<Rgba>,
    line: Option<Rgba>,
    mark: Option<Rgba>,
) -> Rgba {
    mark.or(line).or(syntax).unwrap_or(default)
}

/// Rich-mode text color precedence: `default < syntax < block_text < inline < line < mark`.
pub fn resolve_rich_color(
    default: Rgba,
    syntax: Option<Rgba>,
    block_text: Option<Rgba>,
    inline: Option<Rgba>,
    line: Option<Rgba>,
    mark: Option<Rgba>,
) -> Rgba {
    mark.or(line)
        .or(inline)
        .or(block_text)
        .or(syntax)
        .unwrap_or(default)
}

/// Plain-mode font weight precedence: `default < line < mark`.
pub fn resolve_plain_font_weight(
    default: FontWeight,
    line: Option<FontWeight>,
    mark: Option<FontWeight>,
) -> FontWeight {
    mark.or(line).unwrap_or(default)
}

/// Multiplicative opacity combination clamped to `[0.0, 1.0]`.
pub fn combine_opacity(a: f32, b: f32) -> f32 {
    (a.clamp(0.0, 1.0) * b.clamp(0.0, 1.0)).clamp(0.0, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn precedence_and_edit_mapping() {
        let def = Rgba::from_u8(200, 200, 200, 255);
        let syn = Rgba::from_u8(100, 150, 200, 255);
        let lin = Rgba::from_u8(255, 200, 0, 255);
        let mrk = Rgba::from_u8(255, 0, 0, 255);

        assert_eq!(
            resolve_plain_color(def, Some(syn), Some(lin), Some(mrk)),
            mrk
        );
        assert_eq!(resolve_plain_color(def, Some(syn), Some(lin), None), lin);
        assert_eq!(resolve_plain_color(def, Some(syn), None, None), syn);
        assert_eq!(resolve_plain_color(def, None, None, None), def);

        let mut store = DecorationStore::new();
        store.set_marks(
            "test",
            vec![Mark::new(
                2,
                5,
                MarkStyle {
                    color: Some(mrk),
                    ..Default::default()
                },
            )],
            10,
        );
        // Delete range [1, 6) collapses the mark -> dropped.
        store.map_through_edit(&Edit::new(1, 6, ""));
        assert_eq!(store.all_marks().count(), 0);
    }
}
