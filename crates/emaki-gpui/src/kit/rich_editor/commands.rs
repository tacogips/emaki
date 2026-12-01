//! Display-independent rich editing commands.
use std::ops::Range;

use super::{RichHistory, edit_pushes_history};
use crate::kit::input;
use emaki_core::{
    canvas::CanvasDoc,
    doc::{Document, Edit, Selection, UserEvent},
    editor::{EditorConfig, EditorEngine},
    rich::{
        self, BlockAlign, DocEnvelope, ElementDisplay, ElementMetrics, MediaKind, PersistError,
        RichSpan, RichStore,
    },
};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InlineStyle {
    Bold,
    Italic,
    Underline,
    Strike,
}

pub(super) struct RichCommands {
    pub engine: EditorEngine,
    pub store: RichStore,
    pub history: RichHistory,
    pub canvases: Vec<CanvasDoc>,
}
impl RichCommands {
    pub fn new(text: impl Into<String>, store: RichStore) -> Self {
        Self {
            engine: EditorEngine::new(text, EditorConfig::default()),
            store,
            history: RichHistory::default(),
            canvases: Vec::new(),
        }
    }
    pub fn edit(&mut self, edit: Edit, selection: Selection, event: UserEvent) -> bool {
        let before = self.store.clone();
        let changed = self.engine.apply_edit(edit.clone(), selection, event, true);
        let pushed = edit_pushes_history(changed, true, &edit);
        debug_assert!(!changed || (edit.from == edit.to && edit.insert.is_empty()) || pushed);
        if pushed {
            self.store.map_through_edit(&edit);
            self.history
                .record_text(before, self.store.clone(), &self.engine);
        }
        changed
    }
    pub fn insert(&mut self, text: &str) -> bool {
        let selection = self.engine.selection();
        let edit = Edit::new(selection.from(), selection.to(), text);
        self.edit(
            edit,
            Selection::cursor(selection.from() + text.len()),
            UserEvent::InputType,
        )
    }
    pub fn insert_element(&mut self, media: MediaKind) -> bool {
        let selection = self.engine.selection();
        let start = selection.from();
        let edit = Edit::new(start, selection.to(), "\u{fffc}");
        let before = self.store.clone();
        let mut next = before.clone();
        let mut document = Document::new(self.engine.doc().as_str());
        let deletion = Edit::new(start, selection.to(), "");
        if !document.apply_edit(&deletion) {
            return false;
        }
        next.map_through_edit(&deletion);
        next.insert_element(
            &mut document,
            start,
            ElementDisplay::Block,
            media,
            ElementMetrics::clamped(320.0, 200.0, 200.0),
        );
        let changed = self.engine.apply_edit(
            edit.clone(),
            Selection::cursor(start + 3),
            UserEvent::InputType,
            true,
        );
        let pushed = edit_pushes_history(changed, true, &edit);
        debug_assert!(!changed || pushed);
        if pushed {
            self.store = next;
            self.history
                .record_text(before, self.store.clone(), &self.engine);
        }
        changed
    }
    pub fn toggle_style(&mut self, style: InlineStyle) -> bool {
        let selection = self.engine.selection();
        if selection.from() == selection.to() {
            return false;
        }
        let before = self.store.clone();
        let current = self
            .store
            .spans()
            .iter()
            .rev()
            .find_map(|span| {
                if span.from <= selection.from() && span.to >= selection.to() {
                    match style {
                        InlineStyle::Bold => span.bold,
                        InlineStyle::Italic => span.italic,
                        InlineStyle::Underline => span.underline,
                        InlineStyle::Strike => span.strike,
                    }
                } else {
                    None
                }
            })
            .unwrap_or(false);
        let mut span = RichSpan {
            from: selection.from(),
            to: selection.to(),
            inclusive: false,
            bold: None,
            italic: None,
            underline: None,
            strike: None,
            font_size: None,
            color: None,
            highlight: None,
        };
        match style {
            InlineStyle::Bold => span.bold = Some(!current),
            InlineStyle::Italic => span.italic = Some(!current),
            InlineStyle::Underline => span.underline = Some(!current),
            InlineStyle::Strike => span.strike = Some(!current),
        }
        self.store.add_span(span, self.engine.doc().len());
        self.history.record_format(before, self.store.clone());
        true
    }
    pub fn set_block_align(&mut self, align: BlockAlign) -> bool {
        let line = self
            .engine
            .doc()
            .line_at_offset(self.engine.selection().head);
        let before = self.store.clone();
        let mut block = self.store.block(line);
        block.align = align;
        self.store.set_block(line, block);
        self.history.record_format(before, self.store.clone());
        true
    }
    pub fn undo(&mut self) -> bool {
        self.history.undo(&mut self.engine, &mut self.store)
    }
    pub fn redo(&mut self) -> bool {
        self.history.redo(&mut self.engine, &mut self.store)
    }
    pub fn replace_ime(
        &mut self,
        range: Option<Range<usize>>,
        text: &str,
        marked_selection: Option<Option<Range<usize>>>,
    ) -> bool {
        let utf16 = range
            .clone()
            .or_else(|| input::marked_text_range(&self.engine))
            .unwrap_or_else(|| input::selected_text_range(&self.engine));
        let bytes = input::utf16_range_to_bytes(self.engine.doc().as_str(), utf16);
        let edit = Edit::new(bytes.start, bytes.end.max(bytes.start), text);
        let before = self.store.clone();
        let changed = match marked_selection {
            None => input::replace_text_in_range(&mut self.engine, range, text),
            Some(selection) => {
                input::replace_and_mark_text_in_range(&mut self.engine, range, text, selection)
            }
        };
        let pushed = edit_pushes_history(changed, true, &edit);
        debug_assert!(!changed || (edit.from == edit.to && edit.insert.is_empty()) || pushed);
        if pushed {
            self.store.map_through_edit(&edit);
            self.history
                .record_text(before, self.store.clone(), &self.engine);
        }
        changed
    }
    pub fn to_json(&self) -> String {
        rich::to_json(&DocEnvelope {
            doc_format: "rich".into(),
            language: None,
            text: self.engine.doc().as_str().into(),
            store: self.store.clone(),
            canvases: self.canvases.iter().filter(|doc| {
                self.store.elements().iter().any(|element| {
                    matches!(&element.media, MediaKind::Canvas { canvas_id, .. } if *canvas_id == doc.id)
                })
            }).cloned().collect(),
        })
    }
    pub fn load_json(&mut self, s: &str) -> Result<(), PersistError> {
        let env = rich::from_json(s)?;
        self.engine = EditorEngine::new(env.text, EditorConfig::default());
        self.store = env.store;
        self.canvases = env.canvases;
        self.history = RichHistory::default();
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn canvas_persistence_follows_anchor_undo_and_redo() {
        let mut c = RichCommands::new("abc", RichStore::new());
        c.engine.set_selection(Selection::cursor(1));
        assert!(c.insert_element(MediaKind::Canvas {
            canvas_id: 42,
            title: "Sketch".into()
        }));
        c.canvases.push(CanvasDoc::new(42, "Sketch"));
        let saved = rich::from_json(&c.to_json()).unwrap();
        assert_eq!(saved.canvases.len(), 1);
        assert_eq!(saved.canvases[0].id, 42);
        assert!(c.undo());
        assert!(rich::from_json(&c.to_json()).unwrap().canvases.is_empty());
        assert!(c.redo());
        assert_eq!(rich::from_json(&c.to_json()).unwrap().canvases[0].id, 42);
        c.engine
            .set_selection(Selection::new(0, c.engine.doc().len()));
        assert!(c.insert(""));
        assert!(rich::from_json(&c.to_json()).unwrap().canvases.is_empty());
        assert!(c.undo());
        let restored = rich::from_json(&c.to_json()).unwrap();
        assert_eq!(restored.canvases[0].id, 42);
        assert_eq!(restored.store.elements().len(), 1);
    }
    #[test]
    fn cross_block_image_delete_undo_and_roundtrip() {
        let mut c = RichCommands::new("Hello\nWorld", RichStore::new());
        c.engine.set_selection(Selection::cursor(5));
        assert!(c.insert_element(MediaKind::Image {
            src: "a".into(),
            alt: "b".into()
        }));
        assert_eq!(c.store.elements()[0].pos, 5);
        let json = c.to_json();
        let mut copy = RichCommands::new("", RichStore::new());
        copy.load_json(&json).unwrap();
        assert_eq!(copy.engine.doc().as_str(), c.engine.doc().as_str());
        assert_eq!(copy.store.elements(), c.store.elements());
        c.engine
            .set_selection(Selection::new(0, c.engine.doc().len()));
        assert!(c.insert(""));
        assert!(c.store.elements().is_empty());
        assert!(c.undo());
        assert_eq!(c.store.elements()[0].pos, 5);
        assert_eq!(c.engine.doc().as_str(), "Hello\u{fffc}\nWorld");
        assert!(c.redo());
        assert!(c.store.elements().is_empty());
    }
    #[test]
    fn image_undo_and_mixed_history_divergence() {
        let mut c = RichCommands::new("one\ntwo", RichStore::new());
        c.engine.set_selection(Selection::cursor(1));
        assert!(c.insert_element(MediaKind::Image {
            src: "image".into(),
            alt: "".into()
        }));
        assert!(c.undo());
        assert_eq!(c.engine.doc().as_str(), "one\ntwo");
        assert!(c.store.elements().is_empty());
        assert!(c.insert("X"));
        assert_eq!(c.engine.history().redo_depth(), 0);
        assert!(!c.redo());
        c.engine.set_selection(Selection::new(5, 8));
        assert!(c.toggle_style(InlineStyle::Bold));
        assert!(c.set_block_align(BlockAlign::Center));
        assert!(c.undo());
        assert_eq!(c.store.block(1).align, BlockAlign::Left);
        assert_eq!(c.store.spans().len(), 1);
        assert!(c.undo());
        assert!(c.store.spans().is_empty());
        assert!(c.undo());
        assert_eq!(c.engine.doc().as_str(), "one\ntwo");
        assert!(c.redo());
        assert!(c.redo());
        assert!(c.redo());
        assert_eq!(c.store.block(1).align, BlockAlign::Center);
        assert!(c.undo());
        assert!(c.undo());
        c.engine.set_selection(Selection::cursor(0));
        assert!(c.insert("Y"));
        assert!(!c.redo());
        assert_eq!(c.engine.history().redo_depth(), 0);
    }
    fn assert_anchors(c: &RichCommands) {
        let text = c.engine.doc().as_str();
        assert_eq!(
            c.store.elements().len(),
            text.chars().filter(|ch| *ch == '\u{fffc}').count()
        );
        for element in c.store.elements() {
            assert_eq!(text.get(element.pos..element.pos + 3), Some("\u{fffc}"));
        }
    }
    #[test]
    fn style_shifts_and_ime_keeps_anchor() {
        let mut c = RichCommands::new("AB", RichStore::new());
        c.engine.set_selection(Selection::cursor(1));
        assert!(c.insert_element(MediaKind::Image {
            src: "a".into(),
            alt: "b".into()
        }));
        assert_anchors(&c);
        c.engine.set_selection(Selection::new(4, 5));
        assert!(c.toggle_style(InlineStyle::Bold));
        assert_anchors(&c);
        c.engine.set_selection(Selection::cursor(0));
        assert!(c.replace_ime(None, "x", Some(None)));
        assert_anchors(&c);
        assert_eq!(c.store.elements()[0].pos, 2);
        assert_eq!(c.store.spans()[0].from, 5);
        let json = c.to_json();
        let mut copy = RichCommands::new("", RichStore::new());
        copy.load_json(&json).unwrap();
        assert_eq!(copy.engine.doc().as_str(), c.engine.doc().as_str());
        assert_eq!(copy.store.spans(), c.store.spans());
        assert_eq!(copy.store.elements(), c.store.elements());
        assert_anchors(&copy);
        assert!(c.replace_ime(None, "x", None));
        assert_anchors(&c);
        let depth = c.engine.history().undo_depth();
        let text = c.engine.doc().as_str().to_owned();
        input::unmark_text(&mut c.engine);
        assert_eq!(c.engine.history().undo_depth(), depth);
        assert_eq!(c.engine.doc().as_str(), text);
        assert_anchors(&c);
        assert!(c.undo());
        assert_anchors(&c);
        assert!(c.undo());
        assert_anchors(&c);
        assert_eq!(c.engine.doc().as_str(), "A\u{fffc}B");
        assert_eq!(c.store.elements()[0].pos, 1);
        assert!(c.undo());
        assert_anchors(&c);
        assert!(c.store.spans().is_empty());
        for _ in 0..3 {
            assert!(c.redo());
            assert_anchors(&c);
        }
        assert_eq!(c.store.elements()[0].pos, 2);
        assert_eq!(c.store.spans()[0].bold, Some(true));
    }
}
