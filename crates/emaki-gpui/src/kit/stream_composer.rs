//! Stream history and input composition. Event subscriptions follow gpui-pre's
//! entity/event model; editor approaches are documented in the component modules.
use std::sync::Arc;

use emaki_core::{
    doc::{Edit, Selection},
    rich::RichStore,
    stream::StreamState,
};
use gpui::{
    App, Context, Entity, EventEmitter, FocusHandle, Focusable, Render, Subscription, Window, div,
    prelude::*,
};

use super::{
    code_editor::{CodeEditorConfig, CodeEditorEvent, CodeEditorPart},
    custom_element::CustomElementRegistry,
    document_view::{DocumentSource, DocumentViewPart},
    media::VideoFrameSource,
    rich_editor::{RichEditorEvent, RichEditorPart},
};

pub enum ComposerKind {
    Code(CodeEditorConfig),
    Rich,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StreamComposerEvent {
    Submitted { id: u64, text: String },
}

enum Composer {
    Code(Entity<CodeEditorPart>),
    Rich(Entity<RichEditorPart>),
}

pub struct StreamComposer {
    history: Entity<DocumentViewPart>,
    composer: Composer,
    _subscription: Subscription,
}

impl EventEmitter<StreamComposerEvent> for StreamComposer {}
impl Focusable for StreamComposer {
    fn focus_handle(&self, cx: &App) -> FocusHandle {
        match &self.composer {
            Composer::Code(editor) => editor.read(cx).focus_handle(cx),
            Composer::Rich(editor) => editor.read(cx).focus_handle(cx),
        }
    }
}

impl StreamComposer {
    pub fn new(
        kind: ComposerKind,
        media: Arc<dyn VideoFrameSource>,
        customs: CustomElementRegistry,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let history = cx.new(|cx| {
            DocumentViewPart::new(
                DocumentSource::Stream(StreamState::default()),
                media.clone(),
                customs.clone(),
                window,
                cx,
            )
        });
        let (composer, subscription) = match kind {
            ComposerKind::Code(config) => {
                let editor = cx.new(|cx| CodeEditorPart::new("", config, window, cx));
                let subscription = cx.subscribe(&editor, |this, _, event, cx| {
                    if matches!(event, CodeEditorEvent::Submitted) {
                        this.submit(cx);
                    }
                });
                (Composer::Code(editor), subscription)
            }
            ComposerKind::Rich => {
                let editor = cx.new(|cx| {
                    RichEditorPart::new("", RichStore::default(), media, customs, window, cx)
                });
                let subscription = cx.subscribe(&editor, |this, _, event, cx| {
                    if matches!(event, RichEditorEvent::Submitted) {
                        this.submit(cx);
                    }
                });
                (Composer::Rich(editor), subscription)
            }
        };
        Self {
            history,
            composer,
            _subscription: subscription,
        }
    }

    fn submit(&mut self, cx: &mut Context<Self>) {
        let text = self.composer_text(cx);
        if text.is_empty() {
            return;
        }
        let id = self.history.update(cx, |history, cx| {
            history.update_stream(|state| submit(state, &text), cx)
        });
        if let Some(id) = id {
            match &self.composer {
                Composer::Code(editor) => editor.update(cx, |editor, cx| editor.set_text("", cx)),
                Composer::Rich(editor) => editor.update(cx, |editor, cx| editor.clear(cx)),
            }
            cx.emit(StreamComposerEvent::Submitted { id, text });
        }
    }

    pub fn start_stream(&mut self, cx: &mut Context<Self>) -> u64 {
        self.history.update(cx, |view, cx| {
            view.update_stream(StreamState::start_stream, cx)
        })
    }
    pub fn append_stream(&mut self, id: u64, chunk: &str, cx: &mut Context<Self>) {
        self.history.update(cx, |view, cx| {
            view.update_stream(|state| state.append_stream_by_id(id, chunk), cx)
        });
    }
    pub fn finish_stream(&mut self, id: u64, cx: &mut Context<Self>) {
        self.history.update(cx, |view, cx| {
            view.update_stream(|state| state.finish_stream_by_id(id), cx)
        });
    }
    pub fn history(&self, cx: &App) -> StreamState {
        self.history
            .read(cx)
            .stream()
            .expect("composer history is a stream")
            .clone()
    }
    pub fn history_view(&self) -> &Entity<DocumentViewPart> {
        &self.history
    }
    pub fn composer_text(&self, cx: &App) -> String {
        match &self.composer {
            Composer::Code(editor) => editor.read(cx).text(),
            Composer::Rich(editor) => editor.read(cx).text(),
        }
    }
}

impl Render for StreamComposer {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let input = match &self.composer {
            Composer::Code(editor) => editor.clone().into_any_element(),
            Composer::Rich(editor) => editor.clone().into_any_element(),
        };
        div()
            .flex()
            .flex_col()
            .size_full()
            .child(div().flex_1().min_h_0().child(self.history.clone()))
            .child(div().flex_1().min_h_0().child(input))
    }
}

fn submit(state: &mut StreamState, text: &str) -> Option<u64> {
    if text.is_empty() {
        return None;
    }
    state.edit_composer(
        &Edit::new(0, state.composer.len(), text),
        Selection::cursor(text.len()),
    );
    state.submit_composer()
}

#[cfg(test)]
mod tests {
    use super::*;
    use emaki_core::stream::StreamRole;

    #[test]
    fn submit_and_stream_use_distinct_ids() {
        let mut state = StreamState::default();
        assert_eq!(submit(&mut state, "hi"), Some(0));
        assert_eq!(state.entries[0].role, StreamRole::User);
        assert!(state.composer.is_empty());
        let id = state.start_stream();
        assert_eq!(id, 1);
        state.append_stream_by_id(id, "a");
        state.finish_stream_by_id(id);
        state.append_stream_by_id(id, "b");
        state.append_stream_by_id(99, "ignored");
        assert_eq!(state.entries[0].content, "hi");
        assert_eq!(state.entries[1].content, "a");
    }

    #[test]
    fn empty_submit_is_unchanged_and_states_are_independent() {
        let mut first = StreamState::default();
        let mut second = StreamState::default();
        assert_eq!(submit(&mut first, ""), None);
        assert_eq!(first, StreamState::default());
        assert_eq!(submit(&mut first, "hi"), Some(0));
        assert_eq!(submit(&mut second, "other"), Some(0));
        assert_eq!(first.entries[0].content, "hi");
        assert_eq!(second.entries[0].content, "other");
    }
}
