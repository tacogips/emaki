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

    #[test]
    fn commands_map_and_undo() {
        use emaki_core::editor::{EditorConfig, EditorEngine};
        let mods = KeyMods {
            cmd: true,
            shift: true,
            ..Default::default()
        };
        assert_eq!(
            map_keystroke("f", mods, false, true),
            Some(EditCommand::Format)
        );
        assert_eq!(
            map_keystroke("x", KeyMods::default(), true, false),
            Some(EditCommand::VimKey {
                key: "x".into(),
                ctrl: false
            })
        );
        let mut engine = EditorEngine::new("abc", EditorConfig::default());
        assert!(apply_command(
            &mut engine,
            &EditCommand::Insert("😀".into())
        ));
        assert!(apply_command(&mut engine, &EditCommand::Undo));
        assert_eq!(engine.doc().as_str(), "abc");
    }

    #[test]
    fn ime_mark_and_commit_use_utf16_and_history() {
        use emaki_core::editor::{EditorConfig, EditorEngine};
        let mut engine = EditorEngine::new("a😀b", EditorConfig::default());
        assert_eq!(text_for_range(&engine, 1..3), ("😀".into(), 1..3));
        assert!(replace_and_mark_text_in_range(
            &mut engine,
            Some(1..3),
            "猫",
            Some(0..1)
        ));
        assert_eq!(marked_text_range(&engine), Some(1..2));
        assert!(replace_text_in_range(&mut engine, None, "犬"));
        assert_eq!(engine.doc().as_str(), "a犬b");
        assert_eq!(marked_text_range(&engine), None);
        assert!(engine.undo());
        assert_eq!(engine.doc().as_str(), "a猫b");
        assert!(replace_and_mark_text_in_range(
            &mut engine,
            Some(1..2),
            "",
            None
        ));
        assert_eq!(marked_text_range(&engine), None);
        assert_eq!(engine.doc().as_str(), "ab");
    }

    fn surface() -> (SurfaceState, LayoutInputs) {
        let inputs = LayoutInputs {
            doc_version: 0,
            scroll_y: 0,
            viewport: IRect {
                x: 0,
                y: 0,
                w: 100,
                h: 20,
            },
            wrap_width: 100,
            fold_version: 0,
            font_key: 0,
            ime_marked_range: None,
        };
        let row = super::super::layout::VisualRow {
            line: 0,
            wrap_index: 0,
            byte_range: 0..7,
            rect: inputs.viewport,
            runs: vec![
                super::super::layout::GeomRun {
                    byte_range: 0..5,
                    rect: IRect {
                        x: 0,
                        y: 0,
                        w: 30,
                        h: 20,
                    },
                    composing: false,
                },
                super::super::layout::GeomRun {
                    byte_range: 6..7,
                    rect: IRect {
                        x: 35,
                        y: 0,
                        w: 10,
                        h: 20,
                    },
                    composing: false,
                },
            ],
        };
        let mut surface = SurfaceState::default();
        let revision = surface.publish(inputs.clone(), 0, vec![row], vec![]);
        surface.set_ime_rows(
            revision,
            vec![super::super::layout::ImeRow {
                rect: inputs.viewport,
                stops: vec![(0, 0), (1, 10), (5, 30), (6, 35), (7, 45)],
                glyphs: vec![
                    super::super::layout::ImeGlyph {
                        bytes: 0..1,
                        x0: 0,
                        x1: 10,
                    },
                    super::super::layout::ImeGlyph {
                        bytes: 1..5,
                        x0: 10,
                        x1: 30,
                    },
                    super::super::layout::ImeGlyph {
                        bytes: 5..6,
                        x0: 30,
                        x1: 35,
                    },
                    super::super::layout::ImeGlyph {
                        bytes: 6..7,
                        x0: 35,
                        x1: 45,
                    },
                ],
            }],
        );
        (surface, inputs)
    }

    #[test]
    fn clipboard_commands_record_history_and_invalidate_edits() {
        use emaki_core::editor::{EditorConfig, EditorEngine};
        let mut engine = EditorEngine::new("a😀 b", EditorConfig::default());
        let (mut surface, inputs) = surface();
        engine.set_selection(Selection::new(1, 5));
        let mut clipboard = None;
        assert!(apply_command_with_clipboard(
            &mut engine,
            &mut surface,
            &EditCommand::Copy,
            &mut clipboard
        ));
        assert_eq!(clipboard.as_deref(), Some("😀"));
        assert!(surface.frame(&inputs, |_| (0, 0)).is_some());
        assert!(apply_command_with_clipboard(
            &mut engine,
            &mut surface,
            &EditCommand::Cut,
            &mut clipboard
        ));
        assert_eq!(engine.doc().as_str(), "a b");
        assert!(surface.frame(&inputs, |_| (0, 0)).is_none());
        assert!(engine.undo());
        assert_eq!(engine.doc().as_str(), "a😀 b");
        engine.set_selection(Selection::cursor(engine.doc().len()));
        assert!(apply_command_with_clipboard(
            &mut engine,
            &mut surface,
            &EditCommand::Paste,
            &mut clipboard
        ));
        assert_eq!(engine.doc().as_str(), "a😀 b😀");
        assert!(engine.undo());
        assert_eq!(engine.doc().as_str(), "a😀 b");
    }

    #[test]
    fn caret_scroll_invalidates_surface_without_edit() {
        use emaki_core::editor::{EditorConfig, EditorEngine};
        let mut engine = EditorEngine::new("one\ntwo\nthree", EditorConfig::default());
        engine.set_viewport_height(20.0);
        let (mut surface, inputs) = surface();
        let revision = engine.revision();
        let mut clipboard = None;
        assert!(apply_command_with_clipboard(
            &mut engine,
            &mut surface,
            &EditCommand::Down { extend: false },
            &mut clipboard
        ));
        assert_eq!(engine.revision(), revision);
        assert!(engine.scroll_top() > 0.0);
        assert!(surface.frame(&inputs, |_| (0, 0)).is_none());
    }

    #[test]
    fn ime_surface_and_geometry_are_revision_checked() {
        use emaki_core::editor::{EditorConfig, EditorEngine};
        let mut engine = EditorEngine::new("a😀 b", EditorConfig::default());
        let (mut surface, inputs) = surface();
        engine.set_composition(Some(DocRange::new(1, 5)));
        assert!(bounds_for_utf16_range(&engine, &surface, &inputs, 1..3).is_none());
        engine.set_composition(None);
        let mut edited = engine.clone();
        assert!(edited.insert_text("x"));
        assert!(bounds_for_utf16_range(&edited, &surface, &inputs, 1..3).is_none());
        assert_eq!(
            bounds_for_utf16_range(&engine, &surface, &inputs, 1..3),
            Some(IRect {
                x: 10,
                y: 0,
                w: 20,
                h: 20
            })
        );
        assert_eq!(
            bounds_for_utf16_range(&engine, &surface, &inputs, 3..4),
            Some(IRect {
                x: 30,
                y: 0,
                w: 5,
                h: 20
            })
        );
        assert_eq!(
            bounds_for_utf16_range(&engine, &surface, &inputs, 3..3),
            Some(IRect {
                x: 30,
                y: 0,
                w: 0,
                h: 20
            })
        );
        assert_eq!(
            bounds_for_utf16_range(&engine, &surface, &inputs, 0..5),
            Some(IRect {
                x: 0,
                y: 0,
                w: 45,
                h: 20
            })
        );
        let old_revision = surface.snapshot().expect("snapshot").revision;
        let old_rows = surface.snapshot().expect("snapshot").rows.clone();
        surface.publish(inputs.clone(), 0, old_rows, vec![]);
        assert!(bounds_for_utf16_range(&engine, &surface, &inputs, 1..3).is_none());
        surface.set_ime_rows(
            old_revision,
            vec![super::super::layout::ImeRow {
                rect: inputs.viewport,
                stops: vec![(1, 99)],
                glyphs: vec![],
            }],
        );
        assert!(bounds_for_utf16_range(&engine, &surface, &inputs, 1..1).is_none());
        assert!(replace_and_mark_text_in_range_with_surface(
            &mut engine,
            &mut surface,
            Some(1..3),
            "猫",
            None
        ));
        assert!(bounds_for_utf16_range(&engine, &surface, &inputs, 1..2).is_none());
        assert_eq!(marked_text_range(&engine), Some(1..2));
        unmark_text_with_surface(&mut engine, &mut surface);
        assert!(marked_text_range(&engine).is_none());
        assert!(engine.undo());
        assert_eq!(engine.doc().as_str(), "a😀 b");
    }
}

use super::layout::{IRect, LayoutInputs, LayoutSnapshot, SurfaceState};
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

/// Dispatch a command using text supplied by the host clipboard. A changed
/// clipboard value should be written back by the host for copy and cut.
pub fn apply_command_with_clipboard(
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    cmd: &EditCommand,
    clipboard: &mut Option<String>,
) -> bool {
    let revision = engine.revision();
    let scroll_top = engine.scroll_top();
    let result = match cmd {
        EditCommand::Copy | EditCommand::Cut => {
            let selected = engine.selected_text();
            if selected.is_empty() {
                false
            } else {
                *clipboard = Some(selected.to_owned());
                if matches!(cmd, EditCommand::Cut) {
                    engine.delete_backward()
                } else {
                    true
                }
            }
        }
        EditCommand::Paste => clipboard
            .as_deref()
            .filter(|text| !text.is_empty())
            .is_some_and(|text| engine.insert_text(text)),
        _ => apply_command(engine, cmd),
    };
    if engine.revision() != revision || engine.scroll_top() != scroll_top {
        surface.invalidate();
    }
    result
}

/// GPUI clipboard adapter for host key handlers.
pub fn apply_command_with_gpui_clipboard(
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    cmd: &EditCommand,
    cx: &mut gpui::App,
) -> bool {
    let mut clipboard = if matches!(cmd, EditCommand::Paste) {
        cx.read_from_clipboard().and_then(|item| item.text())
    } else {
        None
    };
    let result = apply_command_with_clipboard(engine, surface, cmd, &mut clipboard);
    if matches!(cmd, EditCommand::Copy | EditCommand::Cut)
        && let Some(text) = clipboard
    {
        cx.write_to_clipboard(gpui::ClipboardItem::new_string(text));
    }
    result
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
        engine
            .set_composition((!text.is_empty()).then(|| DocRange::new(start, start + text.len())));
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

/// IME replacement with synchronous lasso-surface invalidation.
pub fn replace_text_in_range_with_surface(
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    range: Option<Range<usize>>,
    text: &str,
) -> bool {
    let changed = replace_text_in_range(engine, range, text);
    if changed {
        surface.invalidate();
    }
    changed
}

/// Marked IME replacement with synchronous lasso-surface invalidation.
pub fn replace_and_mark_text_in_range_with_surface(
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    range: Option<Range<usize>>,
    text: &str,
    selection: Option<Range<usize>>,
) -> bool {
    let changed = replace_and_mark_text_in_range(engine, range, text, selection);
    if changed {
        surface.invalidate();
    }
    changed
}

pub fn unmark_text_with_surface(engine: &mut EditorEngine, surface: &mut SurfaceState) {
    if engine.composition().is_some() {
        unmark_text(engine);
        surface.invalidate();
    }
}

/// Return a conservative first-row rectangle for a document-byte range.
/// Snapshot runs describe words, not individual glyphs, so intra-run positions
/// cannot be recovered exactly from this representation.
pub fn bounds_for_range(snapshot: &LayoutSnapshot, range: Range<usize>) -> Option<IRect> {
    let row = snapshot
        .rows
        .iter()
        .find(|row| row.byte_range.start <= range.start && range.start <= row.byte_range.end)?;
    let mut matching = row.runs.iter().filter(|run| {
        if range.is_empty() {
            run.byte_range.start <= range.start && range.start <= run.byte_range.end
        } else {
            run.byte_range.start < range.end && range.start < run.byte_range.end
        }
    });
    let Some(first) = matching.next() else {
        return Some(row.rect);
    };
    Some(matching.fold(first.rect, |a, run| {
        let b = run.rect;
        let x = a.x.min(b.x);
        let y = a.y.min(b.y);
        let right = a.x.saturating_add(a.w).max(b.x.saturating_add(b.w));
        let bottom = a.y.saturating_add(a.h).max(b.y.saturating_add(b.h));
        IRect {
            x,
            y,
            w: right.saturating_sub(x),
            h: bottom.saturating_sub(y),
        }
    }))
}

/// Convert the IME's UTF-16 range and reject invalidated or stale geometry.
pub fn bounds_for_utf16_range(
    engine: &EditorEngine,
    surface: &SurfaceState,
    live: &LayoutInputs,
    range: Range<usize>,
) -> Option<IRect> {
    let marked = engine.composition().map(|range| range.from..range.to);
    if engine.revision() != live.doc_version || marked != live.ime_marked_range {
        return None;
    }
    surface.ime_bounds(live, utf16_range_to_bytes(engine.doc().as_str(), range))
}
