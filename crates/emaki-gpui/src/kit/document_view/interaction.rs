//! Read-only pointer, keyboard, clipboard and platform text interactions.

use std::ops::Range;

use super::{DocumentViewEvent, DocumentViewPart};
use crate::kit::{
    input::{self, EditCommand, KeyMods},
    layout::LayoutInputs,
};
use emaki_core::{
    doc::Selection,
    hop::{HopKind, HopStep},
};
use gpui::{
    Bounds, ClipboardItem, Context, EntityInputHandler, KeyDownEvent, MouseDownEvent,
    MouseMoveEvent, Pixels, Point, ScrollEvent, UTF16Selection, Window, px,
};

impl DocumentViewPart {
    pub(super) fn live_inputs(&self) -> Option<LayoutInputs> {
        let mut inputs = self.surface.snapshot()?.inputs.clone();
        inputs.doc_version = self.engine.revision();
        inputs.scroll_y = self.engine.scroll_top() as i32;
        inputs.ime_marked_range = None;
        Some(inputs)
    }

    pub(super) fn byte_for_point(&self, point: Point<Pixels>) -> Option<usize> {
        let bounds = self.bounds?;
        let x = f32::from(point.x - bounds.left());
        let y = f32::from(point.y - bounds.top());
        let live = self.live_inputs()?;
        let snapshot = self.surface.snapshot()?;
        if !self.surface.is_current(snapshot.revision, &live) {
            return None;
        }
        let text = self.engine.doc().as_str();
        let mut closest: Option<(f32, usize)> = None;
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
                    if closest.is_none_or(|(best, _)| distance < best) {
                        closest = Some((distance, byte));
                    }
                }
            }
        }
        closest.map(|(_, byte)| byte)
    }

    pub(super) fn mouse_down(
        &mut self,
        e: &MouseDownEvent,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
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
            cx.emit(DocumentViewEvent::SelectionChanged);
            cx.notify();
        }
    }

    pub(super) fn mouse_move(
        &mut self,
        e: &MouseMoveEvent,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        if e.dragging()
            && let (Some(anchor), Some(pos)) = (self.drag_anchor, self.byte_for_point(e.position))
        {
            self.engine.set_selection(Selection::new(anchor, pos));
            window.notify_text_selection_changed(&self.focus);
            cx.emit(DocumentViewEvent::SelectionChanged);
            cx.notify();
        }
    }

    pub(super) fn scroll(&mut self, e: &ScrollEvent, _: &mut Window, cx: &mut Context<Self>) {
        let delta = e
            .delta
            .pixel_delta(px(self.engine.heightmap().line_height()));
        self.pending_anchor = None;
        self.engine.scroll_by(-f32::from(delta.y));
        self.surface.invalidate();
        cx.notify();
    }

    pub(super) fn key_down(
        &mut self,
        event: &KeyDownEvent,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let key = &event.keystroke;
        let modifiers = key.modifiers;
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
                cx.emit(DocumentViewEvent::SelectionChanged);
            }
            cx.notify();
            return;
        }
        if modifiers.platform && key.key == "j" {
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
                cx.emit(DocumentViewEvent::SelectionChanged);
            }
            cx.notify();
            return;
        }
        let mods = KeyMods {
            cmd: modifiers.platform,
            ctrl: modifiers.control,
            alt: modifiers.alt,
            shift: modifiers.shift,
        };
        let Some(command) = input::map_keystroke(
            &key.key,
            mods,
            self.engine.vim_enabled(),
            self.engine.allows_text_input(),
        ) else {
            return;
        };
        if command == EditCommand::Copy {
            let selected = self.engine.selected_text().to_owned();
            if !selected.is_empty() {
                cx.write_to_clipboard(ClipboardItem::new_string(selected.clone()));
                cx.emit(DocumentViewEvent::Copied(selected));
            }
            return;
        }
        let before = self.engine.selection();
        if !dispatch_read_only(&mut self.engine, &command) {
            return;
        }
        self.surface.invalidate();
        if before != self.engine.selection() {
            window.notify_text_selection_changed(&self.focus);
            cx.emit(DocumentViewEvent::SelectionChanged);
        }
        cx.notify();
    }
}

fn dispatch_read_only(
    engine: &mut emaki_core::editor::EditorEngine,
    command: &EditCommand,
) -> bool {
    match command {
        EditCommand::VimKey { key, ctrl } => {
            engine.handle_vim_key(key, *ctrl);
            true
        }
        EditCommand::Left { .. }
        | EditCommand::Right { .. }
        | EditCommand::Up { .. }
        | EditCommand::Down { .. }
        | EditCommand::Home { .. }
        | EditCommand::End { .. }
        | EditCommand::SelectAll => {
            input::apply_command(engine, command);
            true
        }
        _ => false,
    }
}

impl EntityInputHandler for DocumentViewPart {
    fn text_for_range(
        &mut self,
        range: Range<usize>,
        actual: &mut Option<Range<usize>>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<String> {
        let (text, normalized) = input::text_for_range(&self.engine, range);
        *actual = Some(normalized);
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
        cx.emit(DocumentViewEvent::SelectionChanged);
        cx.notify();
    }
    fn text_length_utf16(&mut self, _: &mut Window, _: &mut Context<Self>) -> Option<usize> {
        Some(self.engine.doc().as_str().encode_utf16().count())
    }
    fn marked_text_range(&self, _: &mut Window, _: &mut Context<Self>) -> Option<Range<usize>> {
        None
    }
    fn unmark_text(&mut self, _: &mut Window, _: &mut Context<Self>) {}
    fn replace_text_in_range(
        &mut self,
        _: Option<Range<usize>>,
        _: &str,
        _: &mut Window,
        _: &mut Context<Self>,
    ) {
    }
    fn replace_and_mark_text_in_range(
        &mut self,
        _: Option<Range<usize>>,
        _: &str,
        _: Option<Range<usize>>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) {
    }
    fn bounds_for_range(
        &mut self,
        range: Range<usize>,
        bounds: Bounds<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<Bounds<Pixels>> {
        let rect = input::bounds_for_utf16_range(
            &self.engine,
            &self.surface,
            &self.live_inputs()?,
            range,
        )?;
        Some(Bounds::new(
            gpui::point(
                bounds.left() + px(rect.x as f32),
                bounds.top() + px(rect.y as f32),
            ),
            gpui::size(px(rect.w as f32), px(rect.h as f32)),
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
    use super::*;
    use emaki_core::editor::{EditorConfig, EditorEngine};

    #[test]
    fn read_only_vim_navigation_and_edit_attempts() {
        let mut engine = EditorEngine::new(
            "abc\ndef",
            EditorConfig {
                vim_enabled: true,
                read_only: true,
                ..Default::default()
            },
        );
        let run = |engine: &mut EditorEngine, key: &str| {
            let command = input::map_keystroke(
                key,
                KeyMods::default(),
                engine.vim_enabled(),
                engine.allows_text_input(),
            )
            .expect("vim key");
            assert!(dispatch_read_only(engine, &command));
        };
        run(&mut engine, "l");
        assert_eq!(engine.selection().head, 1);
        run(&mut engine, "d");
        run(&mut engine, "d");
        assert_eq!(engine.doc().as_str(), "abc\ndef");
        run(&mut engine, "i");
        run(&mut engine, "x");
        assert_eq!(engine.doc().as_str(), "abc\ndef");
        assert!(!dispatch_read_only(&mut engine, &EditCommand::Paste));
    }
}
