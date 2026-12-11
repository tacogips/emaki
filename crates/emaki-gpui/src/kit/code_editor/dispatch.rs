use std::ops::Range;

use emaki_core::{VimSnapshot, editor::EditorEngine};

use super::{CodeEditorConfig, CodeEditorEvent, EditCommand, KeyMods, SurfaceState, input};

#[derive(Debug, PartialEq, Eq)]
pub(super) enum KeyDispatch {
    Ignored,
    Handled,
    Apply(EditCommand),
}

fn vim_state(engine: &EditorEngine) -> (bool, Option<VimSnapshot>) {
    (engine.vim_enabled(), engine.vim_snapshot())
}

pub(super) fn text_input_accepted(engine: &EditorEngine) -> bool {
    engine.allows_text_input()
}

pub(super) fn dispatch_key(
    _config: &CodeEditorConfig,
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    key: &str,
    mods: KeyMods,
    mut emit: impl FnMut(CodeEditorEvent),
) -> KeyDispatch {
    let Some(command) =
        super::key_down_command(key, mods, engine.vim_enabled(), engine.allows_text_input())
    else {
        return KeyDispatch::Ignored;
    };
    let EditCommand::VimKey { key, ctrl } = command else {
        return KeyDispatch::Apply(command);
    };
    if key == "escape" && engine.composition().is_some() {
        return KeyDispatch::Ignored;
    }
    let before = vim_state(engine);
    let old = engine.revision();
    let (_, ex) = engine.handle_vim_key(&key, ctrl);
    surface.invalidate();
    if old != engine.revision() {
        emit(CodeEditorEvent::Changed {
            revision: engine.revision(),
        });
    }
    if ex.is_some_and(|(name, _)| name == "format") && super::format_engine(engine, &mut emit) {
        surface.invalidate();
        emit(CodeEditorEvent::Changed {
            revision: engine.revision(),
        });
    }
    if vim_state(engine) != before {
        emit(CodeEditorEvent::VimStateChanged);
    }
    KeyDispatch::Handled
}

pub(super) fn apply_engine_update<R>(
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    f: impl FnOnce(&mut EditorEngine) -> R,
    mut emit: impl FnMut(CodeEditorEvent),
) -> R {
    let before = vim_state(engine);
    let old = engine.revision();
    let result = f(engine);
    surface.invalidate();
    if old != engine.revision() {
        emit(CodeEditorEvent::Changed {
            revision: engine.revision(),
        });
    }
    if vim_state(engine) != before {
        emit(CodeEditorEvent::VimStateChanged);
    }
    result
}

pub(super) fn apply_vim_toggle(
    config: &mut CodeEditorConfig,
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    enabled: bool,
    mut emit: impl FnMut(CodeEditorEvent),
) {
    let before = vim_state(engine);
    config.vim = enabled;
    engine.set_vim_enabled(enabled);
    surface.invalidate();
    if vim_state(engine) != before {
        emit(CodeEditorEvent::VimStateChanged);
    }
}

pub(super) fn accept_text(
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    range: Option<Range<usize>>,
    text: &str,
    mut emit: impl FnMut(CodeEditorEvent),
) -> bool {
    if !text_input_accepted(engine)
        || !input::replace_text_in_range_with_surface(engine, surface, range, text)
    {
        return false;
    }
    emit(CodeEditorEvent::Changed {
        revision: engine.revision(),
    });
    true
}

pub(super) fn accept_marked_text(
    engine: &mut EditorEngine,
    surface: &mut SurfaceState,
    range: Option<Range<usize>>,
    text: &str,
    selection: Option<Range<usize>>,
    mut emit: impl FnMut(CodeEditorEvent),
) -> bool {
    if !text_input_accepted(engine)
        || !input::replace_and_mark_text_in_range_with_surface(
            engine, surface, range, text, selection,
        )
    {
        return false;
    }
    emit(CodeEditorEvent::Changed {
        revision: engine.revision(),
    });
    true
}
