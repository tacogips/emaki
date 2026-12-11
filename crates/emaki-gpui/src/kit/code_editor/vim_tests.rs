use super::{
    CodeEditorConfig, CodeEditorEvent, EditCommand, EditorConfig, EditorEngine, KeyMods,
    SurfaceState, dispatch, input, key_down_command,
};
use emaki_core::vim::VimMode;

struct Fixture {
    config: CodeEditorConfig,
    engine: EditorEngine,
    surface: SurfaceState,
    events: Vec<CodeEditorEvent>,
}

impl Fixture {
    fn new(text: &str) -> Self {
        Self {
            config: CodeEditorConfig::default(),
            engine: EditorEngine::new(text, EditorConfig::default()),
            surface: SurfaceState::default(),
            events: Vec::new(),
        }
    }

    fn toggle(&mut self, enabled: bool) {
        dispatch::apply_vim_toggle(
            &mut self.config,
            &mut self.engine,
            &mut self.surface,
            enabled,
            |event| self.events.push(event),
        );
    }

    fn key(&mut self, key: &str) -> dispatch::KeyDispatch {
        dispatch::dispatch_key(
            &self.config,
            &mut self.engine,
            &mut self.surface,
            key,
            KeyMods::default(),
            |event| self.events.push(event),
        )
    }

    fn take(&mut self) -> Vec<CodeEditorEvent> {
        std::mem::take(&mut self.events)
    }

    fn mode(&self) -> VimMode {
        self.engine.vim_snapshot().expect("Vim enabled").mode
    }

    fn changed(&self) -> CodeEditorEvent {
        CodeEditorEvent::Changed {
            revision: self.engine.revision(),
        }
    }
}

#[test]
fn runtime_toggle_routes_using_engine_and_orders_events() {
    let mut f = Fixture::new("one\ntwo");
    dispatch::apply_engine_update(
        &mut f.engine,
        &mut f.surface,
        |e| e.set_vim_enabled(true),
        |event| f.events.push(event),
    );
    let changed = f.changed();
    assert_eq!(f.take(), vec![changed, CodeEditorEvent::VimStateChanged]);
    assert!(!f.config.vim);
    assert!(!dispatch::accept_text(
        &mut f.engine,
        &mut f.surface,
        None,
        "q",
        |event| f.events.push(event)
    ));
    assert_eq!(f.engine.doc().as_str(), "one\ntwo");
    assert!(f.take().is_empty());
    assert_eq!(f.key("i"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.mode(), VimMode::Insert);
    assert_eq!(f.key("x"), dispatch::KeyDispatch::Ignored);
    assert!(f.take().is_empty());
    assert!(dispatch::accept_text(
        &mut f.engine,
        &mut f.surface,
        None,
        "x",
        |event| f.events.push(event)
    ));
    let changed = f.changed();
    assert_eq!(f.take(), vec![changed]);
    assert_eq!(f.engine.doc().as_str(), "xone\ntwo");
    assert_eq!(f.key("escape"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.mode(), VimMode::Normal);
    assert_eq!(f.key("d"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.key("d"), dispatch::KeyDispatch::Handled);
    let changed = f.changed();
    assert_eq!(f.take(), vec![changed, CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.engine.doc().as_str(), "two");
}

#[test]
fn convenience_toggle_is_idempotent() {
    let mut f = Fixture::new("");
    f.toggle(true);
    assert!(f.config.vim);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    f.toggle(true);
    assert!(f.take().is_empty());
    f.toggle(false);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert!(!f.config.vim);
    assert!(dispatch::text_input_accepted(&f.engine));
}

#[test]
fn text_input_gate_tracks_modal_state() {
    let mut f = Fixture::new("");
    f.toggle(true);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert!(!dispatch::text_input_accepted(&f.engine));
    assert!(!dispatch::accept_marked_text(
        &mut f.engine,
        &mut f.surface,
        None,
        "か",
        None,
        |event| f.events.push(event)
    ));
    assert!(f.take().is_empty());
    assert_eq!(f.key("v"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert!(!dispatch::text_input_accepted(&f.engine));
    assert_eq!(f.key("escape"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.key(":"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert!(!dispatch::text_input_accepted(&f.engine));
    assert_eq!(f.key("escape"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.key("i"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert!(dispatch::text_input_accepted(&f.engine));
}

#[test]
fn composition_gets_first_escape() {
    let mut f = Fixture::new("");
    f.toggle(true);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.key("i"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert!(dispatch::accept_marked_text(
        &mut f.engine,
        &mut f.surface,
        None,
        "か",
        None,
        |event| f.events.push(event)
    ));
    let changed = f.changed();
    assert_eq!(f.take(), vec![changed]);
    assert!(f.engine.composition().is_some());
    assert_eq!(f.key("escape"), dispatch::KeyDispatch::Ignored);
    assert!(f.take().is_empty());
    assert_eq!(f.mode(), VimMode::Insert);
    input::unmark_text_with_surface(&mut f.engine, &mut f.surface);
    assert_eq!(f.key("escape"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.mode(), VimMode::Normal);
    assert_eq!(f.key("i"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(
        dispatch::dispatch_key(
            &f.config,
            &mut f.engine,
            &mut f.surface,
            "[",
            KeyMods {
                ctrl: true,
                ..Default::default()
            },
            |event| f.events.push(event),
        ),
        dispatch::KeyDispatch::Handled
    );
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.mode(), VimMode::Normal);
}

#[test]
fn escape_mapping_preserves_non_vim_and_command_keys() {
    let plain = KeyMods::default();
    let ctrl = KeyMods {
        ctrl: true,
        ..plain
    };
    let cmd = KeyMods { cmd: true, ..plain };
    let escape = Some(EditCommand::VimKey {
        key: "escape".into(),
        ctrl: false,
    });
    assert_eq!(key_down_command("escape", plain, false, true), None);
    assert_eq!(key_down_command("escape", plain, true, true), escape);
    assert_eq!(key_down_command("[", ctrl, true, true), escape);
    assert_ne!(key_down_command("escape", cmd, true, true), escape);
}

#[test]
fn insert_text_emits_only_changed() {
    let mut f = Fixture::new("");
    f.toggle(true);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert_eq!(f.key("i"), dispatch::KeyDispatch::Handled);
    assert_eq!(f.take(), vec![CodeEditorEvent::VimStateChanged]);
    assert!(dispatch::accept_text(
        &mut f.engine,
        &mut f.surface,
        None,
        "x",
        |event| f.events.push(event)
    ));
    let changed = f.changed();
    assert_eq!(f.take(), vec![changed]);
}
