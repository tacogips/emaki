//! Keyboard navigation shared by result lists and their single-line search
//! inputs.
//!
//! `CodeEditorPart` handles Up, Down, and Enter itself and stops propagation, so
//! a list that owns such an input must claim those keys with `capture_key_down`
//! on an element wrapping the input; a bubble-phase handler never sees them.

use gpui::{App, Entity, Keystroke};

use crate::kit::code_editor::CodeEditorPart;

/// Keyboard navigation action for a selectable list.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ListKey {
    Up,
    Down,
    Activate,
}

/// The list command for `key`. Modified arrows stay with the text editor
/// (selection, caret jumps); Enter is claimed with any modifier so that it
/// never inserts a newline into a single-line input.
#[must_use]
pub fn list_key(key: &Keystroke) -> Option<ListKey> {
    let m = key.modifiers;
    let plain = !(m.shift || m.control || m.alt || m.platform);
    match key.key.as_str() {
        "enter" => Some(ListKey::Activate),
        "up" if plain => Some(ListKey::Up),
        "down" if plain => Some(ListKey::Down),
        _ => None,
    }
}

/// [`list_key`] for a key aimed at `input`: an IME composition owns every key.
#[must_use]
pub fn input_list_key(
    input: &Entity<CodeEditorPart>,
    key: &Keystroke,
    cx: &App,
) -> Option<ListKey> {
    if input.read(cx).engine().composition().is_some() {
        return None;
    }
    list_key(key)
}

/// Moves an optional list selection forward or backward within `0..len`.
#[must_use]
pub fn step_index(current: Option<usize>, len: usize, forward: bool) -> Option<usize> {
    if len == 0 {
        return None;
    }
    Some(match current {
        None if forward => 0,
        None => len - 1,
        Some(i) if forward => (i + 1).min(len - 1),
        Some(i) => i.saturating_sub(1),
    })
}

/// The row Enter opens from a search input: the selection, else the first row of
/// a non-empty query's results. `None` when the rows on screen do not belong to
/// the typed `query` (or there are none), so the caller should search instead.
#[must_use]
pub fn activation_target(
    query: &str,
    shown_query: &str,
    selected: Option<usize>,
    len: usize,
) -> Option<usize> {
    if query != shown_query || len == 0 {
        return None;
    }
    selected
        .filter(|&i| i < len)
        .or_else(|| (!query.is_empty()).then_some(0))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(source: &'static str) -> Option<ListKey> {
        match Keystroke::parse(source) {
            Ok(parsed) => list_key(&parsed),
            Err(err) => panic!("invalid test keystroke {source:?}: {err}"),
        }
    }

    #[test]
    fn claims_plain_arrows_and_any_enter() {
        assert_eq!(key("up"), Some(ListKey::Up));
        assert_eq!(key("down"), Some(ListKey::Down));
        assert_eq!(key("enter"), Some(ListKey::Activate));
        assert_eq!(key("shift-enter"), Some(ListKey::Activate));
        assert_eq!(key("cmd-enter"), Some(ListKey::Activate));
        for passed_through in ["shift-down", "cmd-up", "alt-down", "left", "right", "a"] {
            assert_eq!(key(passed_through), None, "{passed_through}");
        }
    }

    #[test]
    fn step_index_clamps_and_initializes() {
        assert_eq!(step_index(None, 0, true), None);
        assert_eq!(step_index(None, 3, true), Some(0));
        assert_eq!(step_index(None, 3, false), Some(2));
        assert_eq!(step_index(Some(0), 3, false), Some(0));
        assert_eq!(step_index(Some(2), 3, true), Some(2));
        assert_eq!(step_index(Some(1), 3, true), Some(2));
        assert_eq!(step_index(Some(1), 3, false), Some(0));
    }

    #[test]
    fn enter_opens_only_rows_that_match_the_typed_query() {
        assert_eq!(activation_target("lean", "lean", Some(2), 3), Some(2));
        assert_eq!(activation_target("lean", "lean", None, 3), Some(0));
        assert_eq!(activation_target("lean", "lean", Some(9), 3), Some(0));
        // Edited since the last search, or no rows: search instead.
        assert_eq!(activation_target("leans", "lean", Some(1), 3), None);
        assert_eq!(activation_target("lean", "lean", None, 0), None);
        // An unfiltered list opens only an explicit selection.
        assert_eq!(activation_target("", "", None, 3), None);
        assert_eq!(activation_target("", "", Some(1), 3), Some(1));
    }
}
