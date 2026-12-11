//! Code editor built on the shared text element. Layout and input approaches
//! reference gpui-base 0.11.0 input/editor and gpui-pre examples/input.rs;
//! Zed's editor gutter and cursor are design references only.
use std::ops::Range;

mod dispatch;
#[cfg(test)]
mod vim_tests;

use super::{
    input::{self, EditCommand, KeyMods},
    lasso_surface::{LassoFrame, LassoSurface},
    layout::{LayoutInputs, SurfaceState},
    text_element::{TextElement, TextHost},
};
use emaki_core::{
    doc::{Edit, Selection, UserEvent},
    editor::{EditorConfig, EditorEngine},
    highlight::LanguageId,
    hop::{HopKind, HopSession, HopStep},
};
use gpui::{
    App, Bounds, Context, ElementInputHandler, EntityInputHandler, EventEmitter, FocusHandle,
    Focusable, KeyDownEvent, MouseButton, MouseDownEvent, MouseMoveEvent, Pixels, Point, Render,
    ScrollEvent, UTF16Selection, Window, canvas, div, prelude::*, px,
};

#[derive(Debug, Clone)]
pub struct CodeEditorConfig {
    pub language: LanguageId,
    pub vim: bool,
    pub line_numbers: bool,
    pub read_only: bool,
    pub wrap: bool,
}
impl Default for CodeEditorConfig {
    fn default() -> Self {
        Self {
            language: LanguageId::PlainText,
            vim: false,
            line_numbers: true,
            read_only: false,
            wrap: false,
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CodeEditorEvent {
    Changed { revision: u64 },
    Submitted,
    VimStateChanged,
    FormatDiagnostic(String),
}
pub struct CodeEditorPart {
    engine: EditorEngine,
    config: CodeEditorConfig,
    focus: FocusHandle,
    surface: SurfaceState,
    hop: HopSession,
    bounds: Option<Bounds<Pixels>>,
    drag_anchor: Option<usize>,
}
impl EventEmitter<CodeEditorEvent> for CodeEditorPart {}
impl Focusable for CodeEditorPart {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}
impl CodeEditorPart {
    pub fn new(
        text: impl Into<String>,
        config: CodeEditorConfig,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let engine = EditorEngine::new(
            text,
            EditorConfig {
                language: config.language,
                vim_enabled: config.vim,
                line_numbers: config.line_numbers,
                read_only: config.read_only,
                ..Default::default()
            },
        );
        Self {
            engine,
            config,
            focus: cx.focus_handle(),
            surface: SurfaceState::default(),
            hop: HopSession::new(),
            bounds: None,
            drag_anchor: None,
        }
    }
    pub fn engine(&self) -> &EditorEngine {
        &self.engine
    }
    pub fn update_engine<R>(
        &mut self,
        f: impl FnOnce(&mut EditorEngine) -> R,
        cx: &mut Context<Self>,
    ) -> R {
        let result =
            dispatch::apply_engine_update(&mut self.engine, &mut self.surface, f, |e| cx.emit(e));
        cx.notify();
        result
    }
    pub fn set_vim_enabled(&mut self, enabled: bool, cx: &mut Context<Self>) {
        dispatch::apply_vim_toggle(
            &mut self.config,
            &mut self.engine,
            &mut self.surface,
            enabled,
            |e| cx.emit(e),
        );
        cx.notify();
    }
    pub fn vim_snapshot(&self) -> Option<emaki_core::VimSnapshot> {
        self.engine.vim_snapshot()
    }
    pub fn text(&self) -> String {
        self.engine.doc().as_str().to_owned()
    }
    pub fn set_text(&mut self, text: impl Into<String>, cx: &mut Context<Self>) {
        self.update_engine(|e| e.set_doc(text), cx);
    }
    pub fn format(&mut self, cx: &mut Context<Self>) -> bool {
        let old = self.engine.revision();
        let changed = format_engine(&mut self.engine, |event| cx.emit(event));
        if changed {
            self.surface.invalidate();
            if old != self.engine.revision() {
                cx.emit(CodeEditorEvent::Changed {
                    revision: self.engine.revision(),
                });
            }
            cx.notify();
        }
        changed
    }

    fn live_inputs(&self) -> Option<LayoutInputs> {
        let mut inputs = self.surface.snapshot()?.inputs.clone();
        inputs.doc_version = self.engine.revision();
        inputs.scroll_y = self.engine.scroll_top() as i32;
        inputs.ime_marked_range = self.engine.composition().map(|r| r.from..r.to);
        Some(inputs)
    }
    fn byte_for_point(&self, point: Point<Pixels>) -> Option<usize> {
        let bounds = self.bounds?;
        let x = f32::from(point.x - bounds.left());
        let y = f32::from(point.y - bounds.top());
        let live = self.live_inputs()?;
        let snapshot = self.surface.snapshot()?;
        if !self.surface.is_current(snapshot.revision, &live) {
            return None;
        }
        let text = self.engine.doc().as_str();
        let mut best: Option<(f32, usize)> = None;
        for row in &snapshot.rows {
            let start = row.byte_range.start.min(text.len());
            let end = row.byte_range.end.min(text.len());
            for byte in text
                .get(start..end)?
                .char_indices()
                .map(|(i, _)| start + i)
                .chain(std::iter::once(end))
            {
                if let Some(rect) = self.surface.ime_bounds(&live, byte..byte) {
                    let dx = (x - rect.x as f32).abs();
                    let dy = if y < rect.y as f32 {
                        rect.y as f32 - y
                    } else {
                        (y - (rect.y + rect.h) as f32).max(0.0)
                    };
                    let distance = dy * 1000.0 + dx;
                    if best.is_none_or(|(d, _)| distance < d) {
                        best = Some((distance, byte));
                    }
                }
            }
        }
        best.map(|(_, byte)| byte)
    }
    fn mouse_down(&mut self, e: &MouseDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        window.focus(&self.focus, cx);
        if let Some(pos) = self.byte_for_point(e.position) {
            let anchor = if e.modifiers.shift {
                self.engine.selection().anchor
            } else {
                pos
            };
            self.engine.set_selection(Selection::new(anchor, pos));
            self.drag_anchor = Some(anchor);
            window.notify_text_selection_changed(&self.focus);
            cx.notify();
        }
    }
    fn mouse_move(&mut self, e: &MouseMoveEvent, window: &mut Window, cx: &mut Context<Self>) {
        if e.dragging()
            && let (Some(anchor), Some(pos)) = (self.drag_anchor, self.byte_for_point(e.position))
        {
            self.engine.set_selection(Selection::new(anchor, pos));
            window.notify_text_selection_changed(&self.focus);
            cx.notify();
        }
    }
    fn scroll(&mut self, e: &ScrollEvent, _: &mut Window, cx: &mut Context<Self>) {
        let delta = e
            .delta
            .pixel_delta(px(self.engine.heightmap().line_height()));
        self.engine.scroll_by(-f32::from(delta.y));
        self.surface.invalidate();
        cx.notify();
    }
    fn key_down(&mut self, event: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        let key = &event.keystroke;
        let m = key.modifiers;
        if self.hop.is_active() {
            let step = if key.key == "escape" {
                self.hop.cancel();
                HopStep::Cancel
            } else if let Some(ch) = key.key_char.as_deref().and_then(|s| s.chars().next()) {
                self.hop.feed_char(ch)
            } else {
                return;
            };
            if let HopStep::Jump(pos) = step {
                self.engine.set_selection(Selection::cursor(pos));
                self.surface.invalidate();
            }
            cx.stop_propagation();
            cx.notify();
            return;
        }
        if m.platform && key.key == "j" {
            let (first, last) = self.engine.visible_lines();
            if let HopStep::Jump(pos) = self.hop.start(
                self.engine.doc(),
                first,
                last,
                self.engine.selection().head,
                HopKind::Word,
                None,
            ) {
                self.engine.set_selection(Selection::cursor(pos));
                self.surface.invalidate();
            }
            cx.stop_propagation();
            cx.notify();
            return;
        }
        if m.platform && key.key == "enter" {
            cx.emit(CodeEditorEvent::Submitted);
            cx.stop_propagation();
            return;
        }
        let mods = KeyMods {
            cmd: m.platform,
            ctrl: m.control,
            alt: m.alt,
            shift: m.shift,
        };
        match dispatch::dispatch_key(
            &self.config,
            &mut self.engine,
            &mut self.surface,
            &key.key,
            mods,
            |e| cx.emit(e),
        ) {
            dispatch::KeyDispatch::Ignored => return,
            dispatch::KeyDispatch::Handled => cx.notify(),
            dispatch::KeyDispatch::Apply(EditCommand::Format) => {
                self.format(cx);
            }
            dispatch::KeyDispatch::Apply(command) => {
                let old = self.engine.revision();
                input::apply_command_with_gpui_clipboard(
                    &mut self.engine,
                    &mut self.surface,
                    &command,
                    cx,
                );
                if old != self.engine.revision() {
                    cx.emit(CodeEditorEvent::Changed {
                        revision: self.engine.revision(),
                    });
                }
                cx.notify();
            }
        }
        cx.stop_propagation();
    }
}

/// Resolve the command handled directly in `CodeEditorPart::key_down`.
///
/// Printable characters (other than Enter and Tab) are deferred to
/// `EntityInputHandler::replace_text_in_range` so platform text input and IME
/// do not double-insert characters.
fn key_down_command(
    key: &str,
    mods: KeyMods,
    vim_enabled: bool,
    allows_text_input: bool,
) -> Option<EditCommand> {
    if vim_enabled && !mods.cmd && (key == "escape" || (mods.ctrl && key == "[")) {
        return Some(EditCommand::VimKey {
            key: "escape".into(),
            ctrl: false,
        });
    }
    let command = input::map_keystroke(key, mods, vim_enabled, allows_text_input)?;
    match &command {
        EditCommand::Insert(text)
            if allows_text_input
                && !mods.cmd
                && !mods.ctrl
                && !mods.alt
                && text != "\n"
                && text != "\t" =>
        {
            None
        }
        EditCommand::Escape => None,
        _ => Some(command),
    }
}
fn format_engine(engine: &mut EditorEngine, mut emit: impl FnMut(CodeEditorEvent)) -> bool {
    let text = engine.doc().as_str();
    let formatted = match emaki_core::format::format_document_checked(engine.language(), text) {
        Ok(formatted) => formatted,
        Err(diagnostic) => {
            emit(CodeEditorEvent::FormatDiagnostic(diagnostic.message));
            return false;
        }
    };
    if formatted == text {
        return false;
    }
    let len = text.len();
    engine.apply_edit(
        Edit::new(0, len, &formatted),
        Selection::cursor(formatted.len()),
        UserEvent::InputType,
        true,
    )
}

fn block_text_for_revision(
    engine: &EditorEngine,
    surface: &SurfaceState,
    live: &LayoutInputs,
    id: u64,
    revision: u64,
) -> Option<String> {
    let line = usize::try_from(id).ok()?;
    (line < engine.doc().line_count() && surface.is_current(revision, live))
        .then(|| engine.doc().line_text(line).to_owned())
}

impl TextHost for CodeEditorPart {
    fn engine(&self) -> &EditorEngine {
        &self.engine
    }
    fn engine_mut(&mut self) -> &mut EditorEngine {
        &mut self.engine
    }
    fn surface(&self) -> &SurfaceState {
        &self.surface
    }
    fn surface_mut(&mut self) -> &mut SurfaceState {
        &mut self.surface
    }
    fn gutter(&self) -> bool {
        self.config.line_numbers
    }
    fn wrap(&self) -> bool {
        self.config.wrap
    }
}
impl LassoSurface for CodeEditorPart {
    fn lasso_frame(&self, _: &App) -> Option<LassoFrame> {
        self.surface.frame(&self.live_inputs()?, |line| {
            (line as u64, self.engine.doc().line_range(line).from)
        })
    }
    fn block_text(&self, id: u64, rev: u64, _: &App) -> Option<String> {
        block_text_for_revision(&self.engine, &self.surface, &self.live_inputs()?, id, rev)
    }
}
impl Render for CodeEditorPart {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let entity = cx.entity();
        let focus = self.focus.clone();
        let show_cursor = self.focus.is_focused(window);
        let bounds_owner = entity.clone();
        let mut root = div()
            .relative()
            .size_full()
            .track_focus(&self.focus)
            .on_mouse_down(MouseButton::Left, cx.listener(Self::mouse_down))
            .on_mouse_move(cx.listener(Self::mouse_move))
            .on_scroll(cx.listener(Self::scroll))
            .on_key_down(cx.listener(Self::key_down))
            .child(TextElement::new(entity.clone()).show_cursor(show_cursor))
            .child(
                canvas(
                    move |bounds, _, cx| {
                        bounds_owner.update(cx, |this, _| this.bounds = Some(bounds));
                    },
                    move |bounds, (), window, cx| {
                        window.handle_input(&focus, ElementInputHandler::new(bounds, entity), cx);
                    },
                )
                .absolute()
                .size_full(),
            );
        if let Some(live) = self.live_inputs() {
            for label in self.hop.labels() {
                if let Some(rect) = self.surface.ime_bounds(&live, label.pos..label.pos) {
                    root = root.child(
                        div()
                            .absolute()
                            .left(px(rect.x as f32))
                            .top(px(rect.y as f32))
                            .child(label.label.clone()),
                    );
                }
            }
        }
        root
    }
}
impl EntityInputHandler for CodeEditorPart {
    fn accepts_text_input(&self, _: &mut Window, _: &mut Context<Self>) -> bool {
        dispatch::text_input_accepted(&self.engine)
    }
    fn text_for_range(
        &mut self,
        range: Range<usize>,
        actual: &mut Option<Range<usize>>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<String> {
        let (text, range) = input::text_for_range(&self.engine, range);
        *actual = Some(range);
        Some(text)
    }
    fn selected_text_range(
        &mut self,
        _: bool,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<UTF16Selection> {
        Some(UTF16Selection {
            range: input::selected_text_range(&self.engine),
            reversed: false,
        })
    }
    fn set_selected_text_range(
        &mut self,
        range: Range<usize>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let bytes = input::utf16_range_to_bytes(self.engine.doc().as_str(), range);
        self.engine
            .set_selection(Selection::new(bytes.start, bytes.end));
        window.notify_text_selection_changed(&self.focus);
        cx.notify();
    }
    fn text_length_utf16(&mut self, _: &mut Window, _: &mut Context<Self>) -> Option<usize> {
        Some(self.engine.doc().as_str().encode_utf16().count())
    }
    fn marked_text_range(&self, _: &mut Window, _: &mut Context<Self>) -> Option<Range<usize>> {
        input::marked_text_range(&self.engine)
    }
    fn unmark_text(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        input::unmark_text_with_surface(&mut self.engine, &mut self.surface);
        window.notify_text_input_changed(&self.focus);
        cx.notify();
    }
    fn replace_text_in_range(
        &mut self,
        range: Option<Range<usize>>,
        text: &str,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if dispatch::accept_text(&mut self.engine, &mut self.surface, range, text, |e| {
            cx.emit(e)
        }) {
            window.notify_text_input_changed(&self.focus);
            cx.notify();
        }
    }
    fn replace_and_mark_text_in_range(
        &mut self,
        range: Option<Range<usize>>,
        text: &str,
        selection: Option<Range<usize>>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if dispatch::accept_marked_text(
            &mut self.engine,
            &mut self.surface,
            range,
            text,
            selection,
            |e| cx.emit(e),
        ) {
            window.notify_text_input_changed(&self.focus);
            cx.notify();
        }
    }
    fn bounds_for_range(
        &mut self,
        range: Range<usize>,
        bounds: Bounds<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<Bounds<Pixels>> {
        let r = input::bounds_for_utf16_range(
            &self.engine,
            &self.surface,
            &self.live_inputs()?,
            range,
        )?;
        Some(Bounds::new(
            gpui::point(
                bounds.left() + px(r.x as f32),
                bounds.top() + px(r.y as f32),
            ),
            gpui::size(px(r.w as f32), px(r.h as f32)),
        ))
    }
    fn character_index_for_point(
        &mut self,
        point: Point<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<usize> {
        self.byte_for_point(point)
            .map(|byte| input::byte_to_utf16(self.engine.doc().as_str(), byte))
    }
}

#[cfg(test)]
mod tests {
    use super::super::layout::IRect;
    use super::*;
    #[test]
    fn format_is_one_undo_entry() {
        let mut e = EditorEngine::new(
            "{\"a\":1}",
            EditorConfig {
                language: LanguageId::Json,
                ..Default::default()
            },
        );
        assert!(format_engine(&mut e, |_| panic!("unexpected diagnostic")));
        assert_ne!(e.doc().as_str(), "{\"a\":1}");
        assert!(e.undo());
        assert_eq!(e.doc().as_str(), "{\"a\":1}");
    }
    #[test]
    fn invalid_json_returns_diagnostic_without_edit() {
        let mut e = EditorEngine::new(
            "1 2",
            EditorConfig {
                language: LanguageId::Json,
                ..Default::default()
            },
        );
        let mut events = Vec::new();
        assert!(!format_engine(&mut e, |event| events.push(event)));
        assert!(
            matches!(events.as_slice(), [CodeEditorEvent::FormatDiagnostic(message)] if !message.is_empty())
        );
        assert_eq!(e.doc().as_str(), "1 2");
        assert!(!e.undo());
    }
    #[test]
    fn vim_dd_is_one_undo_entry() {
        let mut e = EditorEngine::new(
            "one\ntwo\nthree",
            EditorConfig {
                vim_enabled: true,
                ..Default::default()
            },
        );
        e.handle_vim_key("d", false);
        e.handle_vim_key("d", false);
        assert_ne!(e.doc().as_str(), "one\ntwo\nthree");
        assert!(e.undo());
        assert_eq!(e.doc().as_str(), "one\ntwo\nthree");
    }
    #[test]
    fn stale_surface_revision_is_rejected() {
        let inputs = LayoutInputs {
            doc_version: 0,
            scroll_y: 0,
            viewport: IRect {
                x: 0,
                y: 0,
                w: 10,
                h: 10,
            },
            wrap_width: 0,
            fold_version: 0,
            font_key: 0,
            ime_marked_range: None,
        };
        let mut surface = SurfaceState::default();
        let old = surface.publish(inputs.clone(), 0, vec![], vec![]);
        let current = surface.publish(inputs.clone(), 0, vec![], vec![]);
        let engine = EditorEngine::new("first\n猫", EditorConfig::default());
        assert_eq!(
            block_text_for_revision(&engine, &surface, &inputs, 1, current).as_deref(),
            Some("猫")
        );
        assert_eq!(
            block_text_for_revision(&engine, &surface, &inputs, 1, old),
            None
        );
        assert_eq!(
            block_text_for_revision(&engine, &surface, &inputs, 2, current),
            None
        );
        let mut changed = inputs.clone();
        changed.doc_version += 1;
        assert_eq!(
            block_text_for_revision(&engine, &surface, &changed, 1, current),
            None
        );
    }

    #[test]
    fn printable_keys_defer_to_ime_without_double_insertion() {
        let mut engine = EditorEngine::new("", EditorConfig::default());
        let mut surface = SurfaceState::default();
        let keystrokes = [
            (
                "l",
                KeyMods {
                    shift: true,
                    ..Default::default()
                },
                "L",
            ),
            ("e", KeyMods::default(), "e"),
            ("a", KeyMods::default(), "a"),
            ("n", KeyMods::default(), "n"),
        ];
        for (key, mods, ime_text) in keystrokes {
            assert_eq!(
                key_down_command(key, mods, false, engine.allows_text_input()),
                None
            );
            // Vim insert mode (`vim_enabled: true, allows_text_input: true`) also defers.
            assert_eq!(key_down_command(key, mods, true, true), None);
            assert!(input::replace_text_in_range_with_surface(
                &mut engine,
                &mut surface,
                None,
                ime_text,
            ));
        }
        assert_eq!(engine.doc().as_str(), "Lean");
    }

    #[test]
    fn handled_edit_commands_remain_active_in_key_down() {
        let plain = KeyMods::default();
        let ctrl = KeyMods {
            ctrl: true,
            ..Default::default()
        };
        let cmd = KeyMods {
            cmd: true,
            ..Default::default()
        };
        let cmd_shift = KeyMods {
            cmd: true,
            shift: true,
            ..Default::default()
        };

        assert_eq!(
            key_down_command("enter", plain, false, true),
            Some(EditCommand::Insert("\n".into()))
        );
        assert_eq!(
            key_down_command("tab", plain, false, true),
            Some(EditCommand::Insert("\t".into()))
        );
        assert_eq!(
            key_down_command("backspace", plain, false, true),
            Some(EditCommand::Backspace)
        );
        assert_eq!(
            key_down_command("delete", plain, false, true),
            Some(EditCommand::Delete)
        );
        for (key, expected) in [
            ("left", EditCommand::Left { extend: false }),
            ("right", EditCommand::Right { extend: false }),
            ("up", EditCommand::Up { extend: false }),
            ("down", EditCommand::Down { extend: false }),
            ("home", EditCommand::Home { extend: false }),
            ("end", EditCommand::End { extend: false }),
        ] {
            assert_eq!(key_down_command(key, plain, false, true), Some(expected));
        }
        for (key, expected) in [
            ("a", EditCommand::SelectAll),
            ("c", EditCommand::Copy),
            ("v", EditCommand::Paste),
            ("x", EditCommand::Cut),
            ("z", EditCommand::Undo),
        ] {
            assert_eq!(key_down_command(key, cmd, false, true), Some(expected));
        }
        assert_eq!(
            key_down_command("z", cmd_shift, false, true),
            Some(EditCommand::Redo)
        );
        assert_eq!(
            key_down_command("f", cmd_shift, false, true),
            Some(EditCommand::Format)
        );
        for (key, expected) in [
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
        ] {
            assert_eq!(key_down_command(key, ctrl, false, true), Some(expected));
        }
        assert_eq!(
            key_down_command("x", plain, true, false),
            Some(EditCommand::VimKey {
                key: "x".into(),
                ctrl: false,
            })
        );
        assert_eq!(key_down_command("escape", plain, false, true), None);
    }
}
