//! UTF-16 boundary helpers; see gpui-pre 0.3.14 examples/input.rs.
use std::ops::Range;

/// Snap an offset inside a surrogate pair down to the preceding character.
pub fn utf16_to_byte(text: &str, u16_offset: usize) -> usize {
    let mut units = 0;
    for (byte, ch) in text.char_indices() {
        let next = units + ch.len_utf16();
        if u16_offset < next {
            return byte;
        }
        units = next;
    }
    text.len()
}
/// Clamp and snap an arbitrary byte offset down to a character boundary.
pub fn byte_to_utf16(text: &str, byte: usize) -> usize {
    let mut end = byte.min(text.len());
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    text[..end].encode_utf16().count()
}
pub fn utf16_range_to_bytes(text: &str, range: Range<usize>) -> Range<usize> {
    utf16_to_byte(text, range.start)..utf16_to_byte(text, range.end)
}
pub fn bytes_range_to_utf16(text: &str, range: Range<usize>) -> Range<usize> {
    byte_to_utf16(text, range.start)..byte_to_utf16(text, range.end)
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn utf16_boundaries_snap_and_clamp() {
        let text = "a😀b";
        assert_eq!(utf16_to_byte(text, 3), 5);
        assert_eq!(utf16_to_byte(text, 2), 1);
        assert_eq!(byte_to_utf16(text, 3), 1);
        assert_eq!(utf16_to_byte(text, 20), text.len());
        assert_eq!(bytes_range_to_utf16(text, 1..5), 1..3);
    }
}

use super::layout::{IRect, LayoutSnapshot};
use emaki_core::doc::{Edit, Range as DocRange, Selection, UserEvent};
use emaki_core::editor::EditorEngine;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct KeyMods {
    pub cmd: bool,
    pub ctrl: bool,
    pub alt: bool,
    pub shift: bool,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EditCommand {
    Insert(String),
    Backspace,
    Delete,
    Left { extend: bool },
    Right { extend: bool },
    Up { extend: bool },
    Down { extend: bool },
    Home { extend: bool },
    End { extend: bool },
    SelectAll,
    Undo,
    Redo,
    Copy,
    Cut,
    Paste,
    Format,
    Escape,
    VimKey { key: String, ctrl: bool },
}
pub fn map_keystroke(
    key: &str,
    m: KeyMods,
    vim_enabled: bool,
    allows_text_input: bool,
) -> Option<EditCommand> {
    use EditCommand::*;
    if m.cmd {
        return match (key.to_ascii_lowercase().as_str(), m.shift) {
            ("f", true) => Some(Format),
            ("a", _) => Some(SelectAll),
            ("z", true) => Some(Redo),
            ("z", false) => Some(Undo),
            ("c", _) => Some(Copy),
            ("x", _) => Some(Cut),
            ("v", _) => Some(Paste),
            _ => None,
        };
    }
    if vim_enabled && !allows_text_input {
        return Some(VimKey {
            key: key.to_owned(),
            ctrl: m.ctrl,
        });
    }
    match key {
        "backspace" => Some(Backspace),
        "delete" => Some(Delete),
        "left" => Some(Left { extend: m.shift }),
        "right" => Some(Right { extend: m.shift }),
        "up" => Some(Up { extend: m.shift }),
        "down" => Some(Down { extend: m.shift }),
        "home" => Some(Home { extend: m.shift }),
        "end" => Some(End { extend: m.shift }),
        "escape" => Some(Escape),
        "enter" if allows_text_input => Some(Insert("\n".into())),
        "tab" if allows_text_input => Some(Insert("\t".into())),
        _ if allows_text_input && !m.ctrl && !m.alt && key.chars().count() == 1 => {
            Some(Insert(key.to_owned()))
        }
        _ => None,
    }
}
pub fn apply_command(engine: &mut EditorEngine, cmd: &EditCommand) -> bool {
    use EditCommand::*;
    match cmd {
        Insert(s) => engine.insert_text(s),
        Backspace => engine.delete_backward(),
        Delete => engine.delete_forward(),
        Left { extend } => {
            engine.move_left(*extend);
            true
        }
        Right { extend } => {
            engine.move_right(*extend);
            true
        }
        Up { extend } => {
            engine.move_up(*extend);
            true
        }
        Down { extend } => {
            engine.move_down(*extend);
            true
        }
        Home { extend } => {
            engine.move_line_start(*extend);
            true
        }
        End { extend } => {
            engine.move_line_end(*extend);
            true
        }
        SelectAll => {
            engine.select_all();
            true
        }
        Undo => engine.undo(),
        Redo => engine.redo(),
        VimKey { key, ctrl } => engine.handle_vim_key(key, *ctrl).0,
        Format => {
            let formatted =
                emaki_core::format::format_document(engine.language(), engine.doc().as_str());
            let len = engine.doc().len();
            engine.apply_edit(
                Edit::new(0, len, &formatted),
                Selection::cursor(formatted.len()),
                UserEvent::InputType,
                true,
            )
        }
        Copy | Cut | Paste | Escape => false,
    }
}
pub fn text_for_range(engine: &EditorEngine, range: Range<usize>) -> (String, Range<usize>) {
    let text = engine.doc().as_str();
    let bytes = utf16_range_to_bytes(text, range);
    let end = bytes.end.max(bytes.start);
    (
        text[bytes.start..end].to_owned(),
        bytes_range_to_utf16(text, bytes.start..end),
    )
}
pub fn selected_text_range(engine: &EditorEngine) -> Range<usize> {
    let sel = engine.selection();
    bytes_range_to_utf16(engine.doc().as_str(), sel.from()..sel.to())
}
pub fn marked_text_range(engine: &EditorEngine) -> Option<Range<usize>> {
    engine
        .composition()
        .map(|r| bytes_range_to_utf16(engine.doc().as_str(), r.from..r.to))
}
pub fn replace_text_in_range(
    engine: &mut EditorEngine,
    range: Option<Range<usize>>,
    text: &str,
) -> bool {
    let range = range
        .or_else(|| marked_text_range(engine))
        .unwrap_or_else(|| selected_text_range(engine));
    let bytes = utf16_range_to_bytes(engine.doc().as_str(), range);
    let end = bytes.end.max(bytes.start);
    let changed = engine.apply_edit(
        Edit::new(bytes.start, end, text),
        Selection::cursor(bytes.start + text.len()),
        UserEvent::InputType,
        true,
    );
    if changed {
        engine.set_composition(None);
    }
    changed
}
pub fn replace_and_mark_text_in_range(
    engine: &mut EditorEngine,
    range: Option<Range<usize>>,
    text: &str,
    selection: Option<Range<usize>>,
) -> bool {
    let range = range
        .or_else(|| marked_text_range(engine))
        .unwrap_or_else(|| selected_text_range(engine));
    let bytes = utf16_range_to_bytes(engine.doc().as_str(), range);
    let start = bytes.start;
    let end = bytes.end.max(start);
    let changed = engine.apply_edit(
        Edit::new(start, end, text),
        Selection::cursor(start + text.len()),
        UserEvent::InputType,
        true,
    );
    if changed {
        engine.set_composition(Some(DocRange::new(start, start + text.len())));
        if let Some(selection) = selection {
            let s = utf16_range_to_bytes(text, selection);
            engine.set_selection(Selection::new(start + s.start, start + s.end));
        }
    }
    changed
}
pub fn unmark_text(engine: &mut EditorEngine) {
    engine.set_composition(None);
}
pub fn bounds_for_range(snapshot: &LayoutSnapshot, range: Range<usize>) -> Option<IRect> {
    snapshot
        .rows
        .iter()
        .flat_map(|r| &r.runs)
        .find(|r| r.byte_range.start <= range.start && r.byte_range.end >= range.end)
        .map(|r| r.rect)
}
