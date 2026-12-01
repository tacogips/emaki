use std::{ops::Range, sync::Arc};

use super::{
    blocks::Blocks,
    commands::{InlineStyle, RichCommands},
    rich_text_element::{RichTextElement, RichTextHost},
};
use crate::kit::{
    custom_element::{CustomElementRegistry, HostDocument},
    input::{self, EditCommand, KeyMods},
    lasso_surface::{LassoFrame, LassoSurface},
    layout::{IRect, LayoutInputs, SurfaceState},
    media::VideoFrameSource,
    pdf_embed::host_embeds::EmbedKey,
    text_element::TextHost,
    widgets,
};
use emaki_core::{
    doc::{Edit, Selection, UserEvent},
    editor::EditorEngine,
    rich::{BlockAlign, MediaKind, PersistError, RichStore},
};
use gpui::{
    App, Bounds, Context, ElementInputHandler, EntityInputHandler, EventEmitter, FocusHandle,
    Focusable, KeyDownEvent, MouseButton, MouseDownEvent, MouseMoveEvent, Pixels, Point, Render,
    ScrollEvent, UTF16Selection, Window, canvas, div, prelude::*, px,
};

fn media_byte_for_point(
    media: &[(u64, IRect)],
    x: f32,
    y: f32,
    position: impl Fn(u64) -> Option<usize>,
) -> Option<usize> {
    media.iter().find_map(|(id, rect)| {
        (x >= rect.x as f32
            && x < (rect.x + rect.w) as f32
            && y >= rect.y as f32
            && y < (rect.y + rect.h) as f32)
            .then(|| position(*id))
            .flatten()
    })
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RichEditorEvent {
    Changed,
    Submitted,
}

pub struct RichEditorPart {
    commands: RichCommands,
    document_rev: u64,
    focus: FocusHandle,
    surface: SurfaceState,
    bounds: Option<Bounds<Pixels>>,
    drag_anchor: Option<usize>,
    media: Arc<dyn VideoFrameSource>,
    customs: CustomElementRegistry,
    blocks: Blocks,
    rich_media: Option<(u64, Vec<(u64, IRect)>)>,
}
impl EventEmitter<RichEditorEvent> for RichEditorPart {}
impl Focusable for RichEditorPart {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}
impl RichEditorPart {
    pub fn new(
        text: impl Into<String>,
        store: RichStore,
        media: Arc<dyn VideoFrameSource>,
        customs: CustomElementRegistry,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let result = Self {
            commands: RichCommands::new(text, store),
            document_rev: 0,
            focus: cx.focus_handle(),
            surface: SurfaceState::default(),
            bounds: None,
            drag_anchor: None,
            media,
            customs,
            blocks: Blocks::default(),
            rich_media: None,
        };
        result.notify_document(cx);
        let host = cx.entity_id();
        cx.on_release(move |this, cx| this.customs.release_host(host, cx))
            .detach();
        result
    }
    pub(super) fn canvas_changed(
        &mut self,
        doc: emaki_core::canvas::CanvasDoc,
        cx: &mut Context<Self>,
    ) {
        if let Some(existing) = self.commands.canvases.iter_mut().find(|c| c.id == doc.id) {
            *existing = doc;
        } else {
            self.commands.canvases.push(doc);
        }
        self.changed(true, cx);
    }
    pub fn text(&self) -> String {
        self.commands.engine.doc().as_str().to_owned()
    }
    pub fn store(&self) -> &RichStore {
        &self.commands.store
    }
    fn notify_document(&self, cx: &mut Context<Self>) {
        let live = self
            .commands
            .store
            .elements()
            .iter()
            .filter_map(|element| {
                if let MediaKind::Custom { kind, payload } = &element.media {
                    Some(EmbedKey {
                        element_id: element.id,
                        kind: kind.clone(),
                        payload: payload.clone(),
                    })
                } else {
                    None
                }
            })
            .collect();
        self.customs.notify_host_document(
            &HostDocument {
                host: cx.entity_id(),
                document_rev: self.document_rev,
                live,
            },
            cx,
        );
    }
    fn changed(&mut self, changed: bool, cx: &mut Context<Self>) {
        if changed {
            self.notify_document(cx);
            self.surface.invalidate();
            cx.emit(RichEditorEvent::Changed);
            cx.notify();
        }
    }
    pub fn insert_text(&mut self, text: &str, cx: &mut Context<Self>) {
        let changed = self.commands.insert(text);
        self.changed(changed, cx);
    }
    pub fn clear(&mut self, cx: &mut Context<Self>) {
        let len = self.commands.engine.doc().len();
        let changed = self.commands.edit(
            Edit::new(0, len, ""),
            Selection::cursor(0),
            UserEvent::InputType,
        );
        self.changed(changed, cx);
    }
    pub fn toggle_style(&mut self, style: InlineStyle, cx: &mut Context<Self>) {
        let changed = self.commands.toggle_style(style);
        self.changed(changed, cx);
    }
    pub fn set_block_align(&mut self, align: BlockAlign, cx: &mut Context<Self>) {
        let changed = self.commands.set_block_align(align);
        self.changed(changed, cx);
    }
    pub fn insert_image(
        &mut self,
        src: impl Into<String>,
        alt: impl Into<String>,
        cx: &mut Context<Self>,
    ) {
        let changed = self.commands.insert_element(MediaKind::Image {
            src: src.into(),
            alt: alt.into(),
        });
        self.changed(changed, cx);
    }
    pub fn insert_video(
        &mut self,
        src: impl Into<String>,
        poster: Option<String>,
        cx: &mut Context<Self>,
    ) {
        let changed = self.commands.insert_element(MediaKind::Video {
            src: src.into(),
            poster,
            duration_ms: 0,
            playing: false,
            position_ms: 0,
        });
        self.changed(changed, cx);
    }
    pub fn insert_canvas(&mut self, title: impl Into<String>, cx: &mut Context<Self>) {
        let title = title.into();
        let id = self
            .commands
            .canvases
            .iter()
            .map(|c| c.id)
            .max()
            .unwrap_or(0)
            .saturating_add(1);
        let changed = self.commands.insert_element(MediaKind::Canvas {
            canvas_id: id,
            title: title.clone(),
        });
        if changed {
            self.commands
                .canvases
                .push(emaki_core::canvas::CanvasDoc::new(id, title));
        }
        self.changed(changed, cx);
    }
    pub fn insert_custom(
        &mut self,
        kind: impl Into<String>,
        payload: impl Into<String>,
        cx: &mut Context<Self>,
    ) {
        let changed = self.commands.insert_element(MediaKind::Custom {
            kind: kind.into(),
            payload: payload.into(),
        });
        self.changed(changed, cx);
    }
    pub fn to_json(&self) -> String {
        self.commands.to_json()
    }
    pub fn load_json(&mut self, s: &str, cx: &mut Context<Self>) -> Result<(), PersistError> {
        self.commands.load_json(s)?;
        self.document_rev = self.document_rev.saturating_add(1);
        self.blocks = Blocks::default();
        self.rich_media = None;
        self.changed(true, cx);
        Ok(())
    }
    fn pick_media(&mut self, video: bool, cx: &mut Context<Self>) {
        let receiver = cx.prompt_for_paths(gpui::PathPromptOptions {
            files: true,
            directories: false,
            multiple: false,
            prompt: Some(
                if video {
                    "Choose video"
                } else {
                    "Choose image"
                }
                .into(),
            ),
        });
        cx.spawn(async move |this, cx| {
            if let Ok(Ok(Some(paths))) = receiver.await
                && let Some(path) = paths.into_iter().next()
            {
                let src = path.to_string_lossy().into_owned();
                let alt = path
                    .file_name()
                    .map_or_else(String::new, |name| name.to_string_lossy().into_owned());
                let _ = this.update(cx, |this, cx| {
                    if video {
                        this.insert_video(src, None, cx);
                    } else {
                        this.insert_image(src, alt, cx);
                    }
                });
            }
        })
        .detach();
    }
    fn live_inputs(&self) -> Option<LayoutInputs> {
        let mut inputs = self.surface.snapshot()?.inputs.clone();
        inputs.doc_version = self.commands.engine.revision();
        inputs.scroll_y = self.commands.engine.scroll_top() as i32;
        inputs.ime_marked_range = self.commands.engine.composition().map(|r| r.from..r.to);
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
        if let Some(byte) = media_byte_for_point(&snapshot.media, x, y, |id| {
            self.commands
                .store
                .elements()
                .iter()
                .find(|element| element.id == id)
                .map(|element| element.pos)
        }) {
            return Some(byte);
        }
        let text = self.commands.engine.doc().as_str();
        let mut best: Option<(f32, usize)> = None;
        for row in &snapshot.rows {
            let start = row.byte_range.start.min(text.len());
            let end = row.byte_range.end.min(text.len());
            let stops: Vec<_> = text
                .get(start..end)?
                .char_indices()
                .map(|(i, _)| start + i)
                .chain(std::iter::once(end))
                .filter_map(|byte| {
                    self.surface
                        .ime_bounds(&live, byte..byte)
                        .map(|rect| (byte, rect.x as f32))
                })
                .collect();
            if !stops.is_empty() {
                let map = super::row_map::justify_row(&stops, &[], 0.0, 0.0, false);
                let byte = map.byte_for_x(x);
                let dx = (x - map.x_for_byte(byte)).abs();
                let dy = if y < row.rect.y as f32 {
                    row.rect.y as f32 - y
                } else {
                    (y - (row.rect.y + row.rect.h) as f32).max(0.0)
                };
                let distance = dy * 1000.0 + dx;
                if best.is_none_or(|(d, _)| distance < d) {
                    best = Some((distance, byte));
                }
            }
        }
        best.map(|(_, byte)| byte)
    }
    fn mouse_down(&mut self, e: &MouseDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        window.focus(&self.focus, cx);
        if let Some(pos) = self.byte_for_point(e.position) {
            let anchor = if e.modifiers.shift {
                self.commands.engine.selection().anchor
            } else {
                pos
            };
            self.commands
                .engine
                .set_selection(Selection::new(anchor, pos));
            self.drag_anchor = Some(anchor);
            window.notify_text_selection_changed(&self.focus);
            cx.notify();
        }
    }
    fn mouse_move(&mut self, e: &MouseMoveEvent, window: &mut Window, cx: &mut Context<Self>) {
        if e.dragging()
            && let (Some(anchor), Some(pos)) = (self.drag_anchor, self.byte_for_point(e.position))
        {
            self.commands
                .engine
                .set_selection(Selection::new(anchor, pos));
            window.notify_text_selection_changed(&self.focus);
            cx.notify();
        }
    }
    fn scroll(&mut self, e: &ScrollEvent, _: &mut Window, cx: &mut Context<Self>) {
        let delta = e
            .delta
            .pixel_delta(px(self.commands.engine.heightmap().line_height()));
        self.commands.engine.scroll_by(-f32::from(delta.y));
        self.surface.invalidate();
        cx.notify();
    }
    fn key_down(&mut self, e: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        let k = &e.keystroke;
        let m = k.modifiers;
        if m.platform && k.key == "enter" {
            cx.emit(RichEditorEvent::Submitted);
            return;
        }
        let mods = KeyMods {
            cmd: m.platform,
            ctrl: m.control,
            alt: m.alt,
            shift: m.shift,
        };
        let Some(cmd) = input::map_keystroke(&k.key, mods, false, true) else {
            return;
        };
        let changed = match cmd {
            EditCommand::Undo => self.commands.undo(),
            EditCommand::Redo => self.commands.redo(),
            EditCommand::Insert(s) => self.commands.insert(&s),
            EditCommand::Backspace | EditCommand::Delete => {
                let sel = self.commands.engine.selection();
                let text = self.commands.engine.doc().as_str();
                let (mut from, mut to) = (sel.from(), sel.to());
                if from == to {
                    if matches!(cmd, EditCommand::Backspace) {
                        from = text[..from]
                            .char_indices()
                            .next_back()
                            .map_or(from, |(i, _)| i);
                    } else {
                        to = text[to..].chars().next().map_or(to, |c| to + c.len_utf8());
                    }
                }
                self.commands.edit(
                    Edit::new(from, to, ""),
                    Selection::cursor(from),
                    UserEvent::InputType,
                )
            }
            EditCommand::Copy | EditCommand::Cut => {
                let selected = self.commands.engine.selected_text().to_owned();
                if selected.is_empty() {
                    false
                } else {
                    cx.write_to_clipboard(gpui::ClipboardItem::new_string(selected));
                    if matches!(cmd, EditCommand::Cut) {
                        self.commands.insert("")
                    } else {
                        false
                    }
                }
            }
            EditCommand::Paste => cx
                .read_from_clipboard()
                .and_then(|item| item.text())
                .is_some_and(|s| self.commands.insert(&s)),
            EditCommand::Format | EditCommand::VimKey { .. } => false,
            other => {
                input::apply_command(&mut self.commands.engine, &other);
                self.surface.invalidate();
                cx.notify();
                false
            }
        };
        self.changed(changed, cx);
    }
}
impl TextHost for RichEditorPart {
    fn engine(&self) -> &EditorEngine {
        &self.commands.engine
    }
    fn engine_mut(&mut self) -> &mut EditorEngine {
        &mut self.commands.engine
    }
    fn surface(&self) -> &SurfaceState {
        &self.surface
    }
    fn surface_mut(&mut self) -> &mut SurfaceState {
        &mut self.surface
    }
    fn gutter(&self) -> bool {
        false
    }
    fn wrap(&self) -> bool {
        true
    }
}
impl RichTextHost for RichEditorPart {
    fn rich_store(&self) -> &RichStore {
        &self.commands.store
    }
    fn set_rich_media(&mut self, revision: u64, media: Vec<(u64, IRect)>) {
        self.rich_media = Some((revision, media));
    }
}
impl LassoSurface for RichEditorPart {
    fn lasso_frame(&self, _: &App) -> Option<LassoFrame> {
        self.surface.frame(&self.live_inputs()?, |line| {
            (
                line as u64,
                self.commands.engine.doc().line_range(line).from,
            )
        })
    }
    fn block_text(&self, id: u64, rev: u64, _: &App) -> Option<String> {
        let line = usize::try_from(id).ok()?;
        let inputs = self.live_inputs()?;
        (line < self.commands.engine.doc().line_count() && self.surface.is_current(rev, &inputs))
            .then(|| self.commands.engine.doc().line_text(line).to_owned())
    }
}
impl Render for RichEditorPart {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let entity = cx.entity();
        let owner = entity.clone();
        let focus = self.focus.clone();
        let mut toolbar = widgets::toolbar();
        for (id, label, style) in [
            ("bold", "B", InlineStyle::Bold),
            ("italic", "I", InlineStyle::Italic),
            ("underline", "U", InlineStyle::Underline),
            ("strike", "S", InlineStyle::Strike),
        ] {
            toolbar = toolbar.child(
                widgets::button(id, label)
                    .on_click(cx.listener(move |this, _, _, cx| this.toggle_style(style, cx))),
            );
        }
        toolbar =
            toolbar
                .child(widgets::button("align-left", "Left").on_click(
                    cx.listener(|this, _, _, cx| this.set_block_align(BlockAlign::Left, cx)),
                ))
                .child(widgets::button("align-center", "Center").on_click(
                    cx.listener(|this, _, _, cx| this.set_block_align(BlockAlign::Center, cx)),
                ))
                .child(widgets::button("align-right", "Right").on_click(
                    cx.listener(|this, _, _, cx| this.set_block_align(BlockAlign::Right, cx)),
                ))
                .child(
                    widgets::button("insert-image", "+ Image")
                        .on_click(cx.listener(|this, _, _, cx| this.pick_media(false, cx))),
                )
                .child(
                    widgets::button("insert-video", "+ Video")
                        .on_click(cx.listener(|this, _, _, cx| this.pick_media(true, cx))),
                )
                .child(
                    widgets::button("insert-canvas", "+ Drawing Canvas")
                        .on_click(cx.listener(|this, _, _, cx| this.insert_canvas("Drawing", cx))),
                );
        let media = self.blocks.render(
            &self.commands.store,
            &self.media,
            &self.customs,
            (&self.commands.canvases, self.document_rev),
            window,
            cx,
        );
        let mut editor = div()
            .relative()
            .overflow_hidden()
            .w_full()
            .min_h(px(80.0))
            .track_focus(&self.focus)
            .on_mouse_down(MouseButton::Left, cx.listener(Self::mouse_down))
            .on_mouse_move(cx.listener(Self::mouse_move))
            .on_scroll(cx.listener(Self::scroll))
            .on_key_down(cx.listener(Self::key_down))
            .child(RichTextElement::new(entity.clone()))
            .child(
                canvas(
                    move |bounds, _, cx| {
                        owner.update(cx, |this, _| this.bounds = Some(bounds));
                    },
                    move |bounds, (), window, cx| {
                        window.handle_input(&focus, ElementInputHandler::new(bounds, entity), cx);
                    },
                )
                .absolute()
                .size_full(),
            );
        let live = self.live_inputs();
        let snapshot = self.rich_media.as_ref().filter(|(revision, _)| {
            live.as_ref()
                .is_some_and(|live| self.surface.is_current(*revision, live))
        });
        let mut fallback = Vec::new();
        for (id, element) in media {
            if let Some((_, rects)) = snapshot {
                if let Some((_, rect)) = rects.iter().find(|(media_id, _)| *media_id == id) {
                    editor = editor.child(
                        div()
                            .absolute()
                            .left(px(rect.x as f32))
                            .top(px(rect.y as f32))
                            .w(px(rect.w as f32))
                            .h(px(rect.h as f32))
                            .child(element),
                    );
                }
            } else {
                fallback.push(element);
            }
        }
        div()
            .flex()
            .flex_col()
            .size_full()
            .child(toolbar)
            .child(editor)
            .children(fallback)
    }
}
impl EntityInputHandler for RichEditorPart {
    fn text_for_range(
        &mut self,
        range: Range<usize>,
        actual: &mut Option<Range<usize>>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<String> {
        let (text, r) = input::text_for_range(&self.commands.engine, range);
        *actual = Some(r);
        Some(text)
    }
    fn selected_text_range(
        &mut self,
        _: bool,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<UTF16Selection> {
        Some(UTF16Selection {
            range: input::selected_text_range(&self.commands.engine),
            reversed: false,
        })
    }
    fn set_selected_text_range(
        &mut self,
        range: Range<usize>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let r = input::utf16_range_to_bytes(self.commands.engine.doc().as_str(), range);
        self.commands
            .engine
            .set_selection(Selection::new(r.start, r.end));
        window.notify_text_selection_changed(&self.focus);
        cx.notify();
    }
    fn text_length_utf16(&mut self, _: &mut Window, _: &mut Context<Self>) -> Option<usize> {
        Some(self.commands.engine.doc().as_str().encode_utf16().count())
    }
    fn marked_text_range(&self, _: &mut Window, _: &mut Context<Self>) -> Option<Range<usize>> {
        input::marked_text_range(&self.commands.engine)
    }
    fn unmark_text(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        input::unmark_text_with_surface(&mut self.commands.engine, &mut self.surface);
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
        let changed = self.commands.replace_ime(range, text, None);
        if changed {
            window.notify_text_input_changed(&self.focus);
        }
        self.changed(changed, cx);
    }
    fn replace_and_mark_text_in_range(
        &mut self,
        range: Option<Range<usize>>,
        text: &str,
        selection: Option<Range<usize>>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        let changed = self.commands.replace_ime(range, text, Some(selection));
        if changed {
            window.notify_text_input_changed(&self.focus);
        }
        self.changed(changed, cx);
    }
    fn bounds_for_range(
        &mut self,
        range: Range<usize>,
        bounds: Bounds<Pixels>,
        _: &mut Window,
        _: &mut Context<Self>,
    ) -> Option<Bounds<Pixels>> {
        let r = input::bounds_for_utf16_range(
            &self.commands.engine,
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
            .map(|b| input::byte_to_utf16(self.commands.engine.doc().as_str(), b))
    }
}

#[cfg(test)]
mod media_hit_tests {
    use super::*;

    #[test]
    fn block_hits_return_marker_starts() {
        let media = [
            (
                1,
                IRect {
                    x: 0,
                    y: 20,
                    w: 300,
                    h: 100,
                },
            ),
            (
                2,
                IRect {
                    x: 0,
                    y: 120,
                    w: 300,
                    h: 100,
                },
            ),
        ];
        let positions = |id| match id {
            1 => Some(1),
            2 => Some(4),
            _ => None,
        };
        assert_eq!(media_byte_for_point(&media, 20.0, 30.0, positions), Some(1));
        assert_eq!(
            media_byte_for_point(&media, 20.0, 120.0, positions),
            Some(4)
        );
        assert_eq!(media_byte_for_point(&media, 300.0, 120.0, positions), None);
    }
}
