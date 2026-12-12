//! Generic 1-column / 2-column draggable Bento grid layout engine and drag-preview elements.

use std::collections::BTreeSet;

use gpui::prelude::*;
use gpui::{AnyElement, Context, FontWeight, Render, SharedString, Window, div, px, relative};
use serde::{Deserialize, Serialize};

use crate::kit::bento::BentoTheme;

/// Relative drop placement of a dragged Bento panel anchored against an existing panel `T`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BentoDropPlacement<T> {
    BeforeRowOf(T),
    AfterRowOf(T),
    LeftOf(T),
    RightOf(T),
}

/// Live drag-and-drop preview state pairing the dragged item with its target placement.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BentoDragPreview<T> {
    pub dragged: T,
    pub placement: BentoDropPlacement<T>,
}

/// Payload carried by GPUI `.on_drag(...)` / `.on_drag_move(...)` / `.on_drop(...)` handlers.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BentoDraggedItem<T> {
    pub id: T,
}

/// Floating pill chip rendered underneath the cursor while dragging a Bento panel.
pub struct BentoDragChip {
    label: SharedString,
    theme: BentoTheme,
}

impl BentoDragChip {
    #[must_use]
    pub fn new(label: impl Into<SharedString>, theme: BentoTheme) -> Self {
        Self {
            label: label.into(),
            theme,
        }
    }
}

impl Render for BentoDragChip {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .px(px(12.0))
            .py(px(7.0))
            .rounded(px(8.0))
            .bg(self.theme.surface_elevated)
            .border_1()
            .border_color(self.theme.accent)
            .text_xs()
            .font_weight(FontWeight::SEMIBOLD)
            .text_color(self.theme.text_primary)
            .child(self.label.clone())
    }
}

/// Persistent 1-column / 2-column Bento grid arrangement and per-item visibility state.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(bound(
    serialize = "T: Serialize + Ord",
    deserialize = "T: Deserialize<'de> + Ord"
))]
pub struct BentoGridLayout<T: Ord> {
    #[serde(default = "Vec::new")]
    pub rows: Vec<Vec<T>>,
    #[serde(default = "BTreeSet::new")]
    pub hidden: BTreeSet<T>,
}

impl<T: Ord> Default for BentoGridLayout<T> {
    fn default() -> Self {
        Self {
            rows: Vec::new(),
            hidden: BTreeSet::new(),
        }
    }
}

impl<T: Copy + Eq + Ord> BentoGridLayout<T> {
    /// Creates a layout where every item in `all_ordered` occupies its own 1-column row.
    #[must_use]
    pub fn from_ordered(all_ordered: &[T]) -> Self {
        let mut layout = Self {
            rows: all_ordered.iter().copied().map(|id| vec![id]).collect(),
            hidden: BTreeSet::new(),
        };
        layout.normalize(all_ordered);
        layout
    }

    /// Deduplicates items, splits any row wider than 2 columns into 2-column pairs,
    /// drops unknown items not in `all_ordered`, and appends any missing items as 1-col rows.
    pub fn normalize(&mut self, all_ordered: &[T]) {
        let valid: BTreeSet<T> = all_ordered.iter().copied().collect();
        self.hidden.retain(|id| valid.contains(id));

        let mut seen = BTreeSet::new();
        let mut normalized: Vec<Vec<T>> = Vec::new();
        for row in std::mem::take(&mut self.rows) {
            let mut clean: Vec<T> = row
                .into_iter()
                .filter(|id| valid.contains(id) && seen.insert(*id))
                .collect();
            while clean.len() > 2 {
                let tail = clean.split_off(2);
                normalized.push(clean);
                clean = tail;
            }
            if !clean.is_empty() {
                normalized.push(clean);
            }
        }
        for &id in all_ordered {
            if seen.insert(id) {
                normalized.push(vec![id]);
            }
        }
        self.rows = normalized;
    }

    /// Returns all items flattened in current row-major visual order.
    #[must_use]
    pub fn all_items_in_order(&self) -> Vec<T> {
        self.rows.iter().flat_map(|r| r.iter().copied()).collect()
    }

    /// Returns `true` when `id` is not marked hidden.
    #[must_use]
    pub fn is_visible(&self, id: T) -> bool {
        !self.hidden.contains(&id)
    }

    /// Sets the visibility of `id`, returning `true` if the hidden set changed.
    pub fn set_visible(&mut self, id: T, visible: bool) -> bool {
        if visible {
            self.hidden.remove(&id)
        } else {
            self.hidden.insert(id)
        }
    }

    /// Toggles the visibility of `id`.
    pub fn toggle_visible(&mut self, id: T) {
        if !self.hidden.remove(&id) {
            self.hidden.insert(id);
        }
    }

    /// Projects the row arrangement that would result from dropping `dragged` at `placement`.
    #[must_use]
    pub fn projected_rows(&self, dragged: T, placement: BentoDropPlacement<T>) -> Vec<Vec<T>> {
        let mut rows: Vec<Vec<T>> = self
            .rows
            .iter()
            .map(|r| r.iter().copied().filter(|id| *id != dragged).collect())
            .filter(|r: &Vec<T>| !r.is_empty())
            .collect();

        let anchor = match placement {
            BentoDropPlacement::BeforeRowOf(a)
            | BentoDropPlacement::AfterRowOf(a)
            | BentoDropPlacement::LeftOf(a)
            | BentoDropPlacement::RightOf(a) => a,
        };

        let Some(row_idx) = rows.iter().position(|r| r.contains(&anchor)) else {
            rows.push(vec![dragged]);
            return rows;
        };

        match placement {
            BentoDropPlacement::BeforeRowOf(_) => {
                rows.insert(row_idx, vec![dragged]);
            }
            BentoDropPlacement::AfterRowOf(_) => {
                rows.insert(row_idx + 1, vec![dragged]);
            }
            BentoDropPlacement::LeftOf(_) => {
                if rows[row_idx].len() < 2 {
                    rows[row_idx].insert(0, dragged);
                } else {
                    rows.insert(row_idx, vec![dragged]);
                }
            }
            BentoDropPlacement::RightOf(_) => {
                if rows[row_idx].len() < 2 {
                    rows[row_idx].push(dragged);
                } else {
                    rows.insert(row_idx + 1, vec![dragged]);
                }
            }
        }
        rows
    }

    /// Commits a drop operation and normalizes against `all_ordered`. Returns `true` if rows changed.
    pub fn apply_drop(
        &mut self,
        dragged: T,
        placement: BentoDropPlacement<T>,
        all_ordered: &[T],
    ) -> bool {
        self.normalize(all_ordered);
        let next = self.projected_rows(dragged, placement);
        if next == self.rows {
            return false;
        }
        self.rows = next;
        self.normalize(all_ordered);
        true
    }

    /// Filters `rows` (or `projected_rows` when a live drag `preview` is active) down to visible items.
    #[must_use]
    pub fn visible_rows_with_preview(&self, preview: Option<BentoDragPreview<T>>) -> Vec<Vec<T>> {
        let source = match preview {
            Some(p) => self.projected_rows(p.dragged, p.placement),
            None => self.rows.clone(),
        };
        source
            .into_iter()
            .map(|r| {
                r.into_iter()
                    .filter(|id| self.is_visible(*id))
                    .collect::<Vec<_>>()
            })
            .filter(|r| !r.is_empty())
            .collect()
    }
}

/// Classifies normalized row-relative pointer coordinates `(rel_x, rel_y) in [0, 1]^2`
/// into a 1-column (`BeforeRowOf` / `AfterRowOf`) or 2-column (`LeftOf` / `RightOf`) drop placement.
#[must_use]
pub fn classify_bento_row_drop<T: Copy>(
    rel_x: f32,
    rel_y: f32,
    non_dragged_in_row: &[T],
) -> Option<BentoDropPlacement<T>> {
    let anchor = *non_dragged_in_row.first()?;
    if rel_y < 0.22 {
        return Some(BentoDropPlacement::BeforeRowOf(anchor));
    }
    if rel_y > 0.78 {
        return Some(BentoDropPlacement::AfterRowOf(anchor));
    }
    if non_dragged_in_row.len() == 1 {
        if rel_x < 0.5 {
            Some(BentoDropPlacement::LeftOf(anchor))
        } else {
            Some(BentoDropPlacement::RightOf(anchor))
        }
    } else if rel_y < 0.5 {
        Some(BentoDropPlacement::BeforeRowOf(anchor))
    } else {
        Some(BentoDropPlacement::AfterRowOf(anchor))
    }
}

/// Builds a translucent accented skeleton drop-target placeholder card while dragging a panel.
#[must_use]
pub fn bento_ghost_placeholder(label: impl Into<SharedString>, theme: &BentoTheme) -> AnyElement {
    let skeleton_bar = |w_frac: f32| {
        div()
            .h(px(10.0))
            .w(relative(w_frac))
            .rounded(px(5.0))
            .bg(theme.accent.opacity(0.18))
    };

    div()
        .flex()
        .flex_col()
        .flex_1()
        .min_w_0()
        .min_h(px(124.0))
        .p(px(14.0))
        .gap(px(10.0))
        .rounded(px(theme.card_radius))
        .bg(theme.accent_muted.opacity(0.32))
        .border_2()
        .border_color(theme.accent.opacity(0.75))
        .child(
            div()
                .flex()
                .flex_row()
                .items_center()
                .justify_between()
                .w_full()
                .child(
                    div()
                        .text_xs()
                        .font_weight(FontWeight::SEMIBOLD)
                        .text_color(theme.text_primary.opacity(0.85))
                        .child(label.into()),
                )
                .child(div().text_xs().text_color(theme.accent).child("Drop here")),
        )
        .child(
            div()
                .flex()
                .flex_col()
                .gap(px(8.0))
                .w_full()
                .pt(px(4.0))
                .child(skeleton_bar(0.72))
                .child(skeleton_bar(0.52))
                .child(skeleton_bar(0.85)),
        )
        .into_any_element()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
    enum Section {
        A,
        B,
        C,
        D,
    }

    const ALL: [Section; 4] = [Section::A, Section::B, Section::C, Section::D];

    #[test]
    fn bento_grid_1col_and_2col_drop_and_visibility() {
        let mut grid = BentoGridLayout::from_ordered(&ALL);
        assert_eq!(
            grid.rows,
            vec![
                vec![Section::A],
                vec![Section::B],
                vec![Section::C],
                vec![Section::D],
            ]
        );

        assert!(grid.apply_drop(Section::C, BentoDropPlacement::RightOf(Section::A), &ALL));
        assert_eq!(
            grid.rows,
            vec![
                vec![Section::A, Section::C],
                vec![Section::B],
                vec![Section::D],
            ]
        );

        assert!(grid.apply_drop(Section::B, BentoDropPlacement::LeftOf(Section::D), &ALL));
        assert_eq!(
            grid.rows,
            vec![vec![Section::A, Section::C], vec![Section::B, Section::D],]
        );

        // Dropping LeftOf on an already-2-col row inserts a new 1-col row before it.
        assert!(grid.apply_drop(Section::D, BentoDropPlacement::LeftOf(Section::A), &ALL));
        assert_eq!(
            grid.rows,
            vec![
                vec![Section::D],
                vec![Section::A, Section::C],
                vec![Section::B],
            ]
        );

        grid.toggle_visible(Section::C);
        assert!(!grid.is_visible(Section::C));
        assert_eq!(
            grid.visible_rows_with_preview(None),
            vec![vec![Section::D], vec![Section::A], vec![Section::B]]
        );
    }

    #[test]
    fn bento_grid_normalize_splits_wide_rows_and_appends_missing() {
        let mut grid = BentoGridLayout {
            rows: vec![vec![Section::A, Section::B, Section::C]],
            hidden: BTreeSet::new(),
        };
        grid.normalize(&ALL);
        assert_eq!(
            grid.rows,
            vec![
                vec![Section::A, Section::B],
                vec![Section::C],
                vec![Section::D],
            ]
        );
    }

    #[test]
    fn classify_bento_row_drop_zones() {
        assert_eq!(
            classify_bento_row_drop(0.25, 0.5, &[Section::A]),
            Some(BentoDropPlacement::LeftOf(Section::A))
        );
        assert_eq!(
            classify_bento_row_drop(0.75, 0.5, &[Section::A]),
            Some(BentoDropPlacement::RightOf(Section::A))
        );
        assert_eq!(
            classify_bento_row_drop(0.5, 0.1, &[Section::A]),
            Some(BentoDropPlacement::BeforeRowOf(Section::A))
        );
        assert_eq!(
            classify_bento_row_drop(0.5, 0.9, &[Section::A]),
            Some(BentoDropPlacement::AfterRowOf(Section::A))
        );
        assert_eq!(
            classify_bento_row_drop(0.2, 0.4, &[Section::A, Section::B]),
            Some(BentoDropPlacement::BeforeRowOf(Section::A))
        );
        assert_eq!(
            classify_bento_row_drop(0.8, 0.6, &[Section::A, Section::B]),
            Some(BentoDropPlacement::AfterRowOf(Section::A))
        );
        assert_eq!(classify_bento_row_drop::<Section>(0.5, 0.5, &[]), None);
    }
}
