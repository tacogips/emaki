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

    #[test]
    fn readline_keybindings_map_and_respect_profile() {
        let ctrl = KeyMods {
            ctrl: true,
            ..Default::default()
        };
        let ctrl_shift = KeyMods {
            ctrl: true,
            shift: true,
            ..Default::default()
        };
        let ctrl_alt = KeyMods {
            ctrl: true,
            alt: true,
            ..Default::default()
        };
        let cmd_a = KeyMods {
            cmd: true,
            ..Default::default()
        };

        assert_eq!(KeymapProfile::default(), KeymapProfile::Readline);

        let expected = [
            ("a", EditCommand::Home { extend: false }),
            ("e", EditCommand::End { extend: false }),
            ("f", EditCommand::Right { extend: false }),
            ("b", EditCommand::Left { extend: false }),
            ("p", EditCommand::Up { extend: false }),
            ("n", EditCommand::Down { extend: false }),
            ("h", EditCommand::Backspace),
            ("d", EditCommand::Delete),
            ("k", EditCommand::KillToLineEnd),
            ("u", EditCommand::KillToLineStart),
            ("w", EditCommand::DeleteWordBackward),
        ];
        for (key, cmd) in expected {
            assert_eq!(map_keystroke(key, ctrl, false, true), Some(cmd.clone()));
            assert_eq!(
                map_keystroke_with_profile(key, ctrl, false, true, KeymapProfile::Readline),
                Some(cmd.clone())
            );
            // Vim insert mode (`vim_enabled: true, allows_text_input: true`) also gets readline.
            assert_eq!(map_keystroke(key, ctrl, true, true), Some(cmd));
            assert_eq!(
                map_keystroke_with_profile(key, ctrl, false, true, KeymapProfile::Basic),
                None
            );
            assert_eq!(map_keystroke(key, ctrl, false, false), None);
            assert_eq!(map_keystroke(key, ctrl_alt, false, true), None);
            assert_eq!(
                map_keystroke(key, ctrl, true, false),
                Some(EditCommand::VimKey {
                    key: key.to_owned(),
                    ctrl: true
                })
            );
        }

        for (key, cmd) in [
            ("A", EditCommand::Home { extend: true }),
            ("E", EditCommand::End { extend: true }),
            ("f", EditCommand::Right { extend: true }),
            ("b", EditCommand::Left { extend: true }),
            ("p", EditCommand::Up { extend: true }),
            ("n", EditCommand::Down { extend: true }),
        ] {
            assert_eq!(map_keystroke(key, ctrl_shift, false, true), Some(cmd));
        }

        // Basic profile still supports standard navigation and Cmd shortcuts.
        assert_eq!(
            map_keystroke_with_profile(
                "left",
                KeyMods::default(),
                false,
                true,
                KeymapProfile::Basic
            ),
            Some(EditCommand::Left { extend: false })
        );
        assert_eq!(
            map_keystroke_with_profile("a", cmd_a, false, true, KeymapProfile::Basic),
            Some(EditCommand::SelectAll)
        );
    }

    #[test]
    fn readline_navigation_and_char_deletion_work() {
        use emaki_core::editor::{EditorConfig, EditorEngine};
        let ctrl = KeyMods {
            ctrl: true,
            ..Default::default()
        };
        let run = |engine: &mut EditorEngine, key: &str| {
            let cmd = map_keystroke(key, ctrl, false, true).expect("readline key");
            assert!(apply_command(engine, &cmd));
        };
        let mut engine = EditorEngine::new("alpha\nbeta", EditorConfig::default());

        run(&mut engine, "e");
        assert_eq!(engine.selection(), Selection::cursor(5));
        run(&mut engine, "a");
        assert_eq!(engine.selection(), Selection::cursor(0));
        run(&mut engine, "f");
        assert_eq!(engine.selection(), Selection::cursor(1));
        run(&mut engine, "b");
        assert_eq!(engine.selection(), Selection::cursor(0));
        run(&mut engine, "n");
        assert_eq!(engine.selection(), Selection::cursor(6));
        run(&mut engine, "p");
        assert_eq!(engine.selection(), Selection::cursor(0));
        run(&mut engine, "d");
        assert_eq!(engine.doc().as_str(), "lpha\nbeta");
        engine.set_selection(Selection::cursor(2));
        run(&mut engine, "h");
        assert_eq!(engine.doc().as_str(), "lha\nbeta");
    }

    #[test]
    fn readline_kill_and_word_delete_ascii_and_utf8() {
        use emaki_core::editor::{EditorConfig, EditorEngine};

        // KillToLineEnd: mid-line, at line end (deletes newline), and at EOF.
        let mut engine = EditorEngine::new("hello world\nsecond", EditorConfig::default());
        engine.set_selection(Selection::cursor(5));
        assert!(apply_command(&mut engine, &EditCommand::KillToLineEnd));
        assert_eq!(engine.doc().as_str(), "hello\nsecond");
        assert_eq!(engine.selection(), Selection::cursor(5));

        assert!(apply_command(&mut engine, &EditCommand::KillToLineEnd));
        assert_eq!(engine.doc().as_str(), "hellosecond");
        assert_eq!(engine.selection(), Selection::cursor(5));

        engine.set_selection(Selection::cursor(engine.doc().len()));
        assert!(!apply_command(&mut engine, &EditCommand::KillToLineEnd));

        // KillToLineStart: mid-line and at start of line (no-op).
        let mut engine = EditorEngine::new("first\nsecond line", EditorConfig::default());
        engine.set_selection(Selection::cursor(12));
        assert!(apply_command(&mut engine, &EditCommand::KillToLineStart));
        assert_eq!(engine.doc().as_str(), "first\n line");
        assert_eq!(engine.selection(), Selection::cursor(6));
        assert!(!apply_command(&mut engine, &EditCommand::KillToLineStart));
        assert_eq!(engine.doc().as_str(), "first\n line");

        // DeleteWordBackward: skips trailing spaces, respects word boundaries, undoable.
        let mut engine = EditorEngine::new("foo bar   ", EditorConfig::default());
        engine.set_selection(Selection::cursor(engine.doc().len()));
        assert!(apply_command(&mut engine, &EditCommand::DeleteWordBackward));
        assert_eq!(engine.doc().as_str(), "foo ");
        assert!(apply_command(&mut engine, &EditCommand::DeleteWordBackward));
        assert_eq!(engine.doc().as_str(), "");
        assert!(!apply_command(
            &mut engine,
            &EditCommand::DeleteWordBackward
        ));
        assert!(engine.undo());
        assert_eq!(engine.doc().as_str(), "foo ");

        // UTF-8 / Japanese multibyte text.
        let mut engine =
            EditorEngine::new("こんにちは 世界\n日本語テスト😀", EditorConfig::default());
        let line0_end = "こんにちは 世界".len();
        engine.set_selection(Selection::cursor(line0_end));
        assert!(apply_command(&mut engine, &EditCommand::DeleteWordBackward));
        assert_eq!(engine.doc().as_str(), "こんにちは \n日本語テスト😀");

        // KillToLineStart on multibyte text.
        let after_ni = "こん".len();
        engine.set_selection(Selection::cursor(after_ni));
        assert!(apply_command(&mut engine, &EditCommand::KillToLineStart));
        assert_eq!(engine.doc().as_str(), "にちは \n日本語テスト😀");

        // KillToLineEnd on multibyte text.
        let after_nichi = "にち".len();
        engine.set_selection(Selection::cursor(after_nichi));
        assert!(apply_command(&mut engine, &EditCommand::KillToLineEnd));
        assert_eq!(engine.doc().as_str(), "にち\n日本語テスト😀");

        // DeleteWordBackward on emoji + Japanese.
        engine.set_selection(Selection::cursor(engine.doc().len()));
        assert!(apply_command(&mut engine, &EditCommand::DeleteWordBackward));
        assert_eq!(engine.doc().as_str(), "にち\n日本語テスト");
        assert!(apply_command(&mut engine, &EditCommand::DeleteWordBackward));
        assert_eq!(engine.doc().as_str(), "にち\n");
    }
}

use super::layout::{IRect, LayoutInputs, LayoutSnapshot, SurfaceState};
use emaki_core::doc::{Edit, Range as DocRange, Selection, UserEvent};
use emaki_core::editor::EditorEngine;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum KeymapProfile {
    #[default]
    Readline,
    Basic,
}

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
    KillToLineEnd,
    KillToLineStart,
    DeleteWordBackward,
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
    map_keystroke_with_profile(
        key,
        m,
        vim_enabled,
        allows_text_input,
        KeymapProfile::Readline,
    )
}
pub fn map_keystroke_with_profile(
    key: &str,
    m: KeyMods,
    vim_enabled: bool,
    allows_text_input: bool,
    profile: KeymapProfile,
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
    if profile == KeymapProfile::Readline && allows_text_input && m.ctrl && !m.alt {
        let readline_cmd = match key.to_ascii_lowercase().as_str() {
            "a" => Some(Home { extend: m.shift }),
            "e" => Some(End { extend: m.shift }),
            "f" => Some(Right { extend: m.shift }),
            "b" => Some(Left { extend: m.shift }),
            "p" => Some(Up { extend: m.shift }),
            "n" => Some(Down { extend: m.shift }),
            "h" => Some(Backspace),
            "d" => Some(Delete),
            "k" => Some(KillToLineEnd),
            "u" => Some(KillToLineStart),
            "w" => Some(DeleteWordBackward),
            _ => None,
        };
        if readline_cmd.is_some() {
            return readline_cmd;
        }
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
        KillToLineEnd => kill_to_line_end(engine),
        KillToLineStart => kill_to_line_start(engine),
        DeleteWordBackward => delete_word_backward(engine),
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

fn kill_to_line_end(engine: &mut EditorEngine) -> bool {
    let doc = engine.doc();
    let head = doc.clamp_char_boundary(engine.selection().head);
    let line = doc.line_at_offset(head);
    let line_end = doc.line_range(line).to;
    let to = if head < line_end {
        line_end
    } else if head < doc.len() {
        doc.next_char_boundary(head)
    } else {
        return false;
    };
    if head == to {
        return false;
    }
    let ok = engine.apply_edit(
        Edit::new(head, to, ""),
        Selection::cursor(head),
        UserEvent::DeleteForward,
        true,
    );
    if ok {
        engine.scroll_to_caret();
    }
    ok
}

fn kill_to_line_start(engine: &mut EditorEngine) -> bool {
    let doc = engine.doc();
    let head = doc.clamp_char_boundary(engine.selection().head);
    let line = doc.line_at_offset(head);
    let line_start = doc.line_range(line).from;
    if head <= line_start {
        return false;
    }
    let ok = engine.apply_edit(
        Edit::new(line_start, head, ""),
        Selection::cursor(line_start),
        UserEvent::DeleteBackward,
        true,
    );
    if ok {
        engine.scroll_to_caret();
    }
    ok
}

fn is_word_char(ch: char) -> bool {
    ch.is_alphanumeric() || ch == '_'
}

fn prev_word_boundary(text: &str, head: usize) -> usize {
    let prefix = &text[..head];
    let mut iter = prefix.char_indices().rev().peekable();
    while let Some(&(_, ch)) = iter.peek() {
        if ch.is_whitespace() {
            iter.next();
        } else {
            break;
        }
    }
    let Some((first_idx, first_ch)) = iter.next() else {
        return 0;
    };
    let target_is_word = is_word_char(first_ch);
    let mut start = first_idx;
    for (idx, ch) in iter {
        if ch.is_whitespace() || is_word_char(ch) != target_is_word {
            break;
        }
        start = idx;
    }
    start
}

fn delete_word_backward(engine: &mut EditorEngine) -> bool {
    let sel = engine.selection();
    let (from, to) = if !sel.is_empty() {
        (sel.from(), sel.to())
    } else {
        let doc = engine.doc();
        let head = doc.clamp_char_boundary(sel.head);
        if head == 0 {
            return false;
        }
        (prev_word_boundary(doc.as_str(), head), head)
    };
    if from == to {
        return false;
    }
    let ok = engine.apply_edit(
        Edit::new(from, to, ""),
        Selection::cursor(from),
        UserEvent::DeleteBackward,
        true,
    );
    if ok {
        engine.scroll_to_caret();
    }
    ok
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
