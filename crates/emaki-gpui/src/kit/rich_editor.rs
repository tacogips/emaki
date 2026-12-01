//! Rich editor history. Rich snapshots share one ordered log with text edits;
//! core history is touched only for text entries. Rich text layout references
//! gpui-component 0.11.0 `src/text` as an approach, with no code adapted.

mod blocks;
mod caret_rules;
mod commands;
mod font_rules;
#[cfg(test)]
mod history_tests;
mod layout_rules;
mod rich_text_element;
mod row_geometry;
mod row_map;
mod sized_shape;
mod stack_rules;
mod text_rows;
mod view;

pub use commands::InlineStyle;
pub use view::{RichEditorEvent, RichEditorPart};

use std::collections::VecDeque;

use emaki_core::{doc::Edit, editor::EditorEngine, rich::RichStore};

const RICH_HISTORY_MAX_ENTRIES: usize = 1000;

#[derive(Clone)]
enum RichEntry {
    Text { before: RichStore, after: RichStore },
    Format { before: RichStore, after: RichStore },
}

impl RichEntry {
    fn is_text(&self) -> bool {
        matches!(self, Self::Text { .. })
    }
    fn before(&self) -> &RichStore {
        match self {
            Self::Text { before, .. } | Self::Format { before, .. } => before,
        }
    }
    fn after(&self) -> &RichStore {
        match self {
            Self::Text { after, .. } | Self::Format { after, .. } => after,
        }
    }
}

/// Ordered snapshots paired with the reachable suffix of the core history.
#[derive(Default)]
pub struct RichHistory {
    undo: VecDeque<RichEntry>,
    redo: VecDeque<RichEntry>,
}

/// Whether an apply_edit call necessarily pushed an entry into core history.
pub fn edit_pushes_history(returned: bool, record_history: bool, edit: &Edit) -> bool {
    returned && record_history && (edit.from != edit.to || !edit.insert.is_empty())
}

impl RichHistory {
    pub fn record_text(&mut self, before: RichStore, after: RichStore, engine: &EditorEngine) {
        self.push(RichEntry::Text { before, after });
        self.reconcile(engine.history().undo_depth(), engine.history().redo_depth());
    }

    pub fn record_format(&mut self, before: RichStore, after: RichStore) {
        self.push(RichEntry::Format { before, after });
    }

    fn push(&mut self, entry: RichEntry) {
        self.redo.clear();
        self.undo.push_back(entry);
        while self.undo.len() > RICH_HISTORY_MAX_ENTRIES {
            self.undo.pop_front();
        }
    }

    pub fn reconcile(&mut self, undo_depth: usize, redo_depth: usize) {
        fn trim(entries: &mut VecDeque<RichEntry>, depth: usize) {
            while entries.iter().filter(|entry| entry.is_text()).count() > depth {
                entries.pop_front();
            }
        }
        trim(&mut self.undo, undo_depth);
        trim(&mut self.redo, redo_depth);
    }

    pub fn undo(&mut self, engine: &mut EditorEngine, store: &mut RichStore) -> bool {
        let Some(entry) = self.undo.pop_back() else {
            return false;
        };
        if entry.is_text() && !engine.undo() {
            debug_assert!(false, "rich text history must match core history");
            self.undo.push_back(entry);
            return false;
        }
        *store = entry.before().clone();
        self.redo.push_back(entry);
        self.reconcile(engine.history().undo_depth(), engine.history().redo_depth());
        true
    }

    pub fn redo(&mut self, engine: &mut EditorEngine, store: &mut RichStore) -> bool {
        let Some(entry) = self.redo.pop_back() else {
            return false;
        };
        if entry.is_text() && !engine.redo() {
            debug_assert!(false, "rich text history must match core history");
            self.redo.push_back(entry);
            return false;
        }
        *store = entry.after().clone();
        self.undo.push_back(entry);
        self.reconcile(engine.history().undo_depth(), engine.history().redo_depth());
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use emaki_core::{
        doc::{Selection, UserEvent},
        editor::EditorConfig,
        rich::{BlockAlign, BlockLayout},
    };

    #[test]
    fn push_detection_and_ordered_history() {
        let edit = Edit::new(0, 0, "X");
        assert!(edit_pushes_history(true, true, &edit));
        assert!(!edit_pushes_history(false, true, &edit));
        assert!(!edit_pushes_history(true, false, &edit));
        assert!(!edit_pushes_history(true, true, &Edit::new(0, 0, "")));
        let mut engine = EditorEngine::new("abc", EditorConfig::default());
        let mut store = RichStore::new();
        let mut history = RichHistory::default();
        let before = store.clone();
        assert!(engine.apply_edit(edit, Selection::cursor(1), UserEvent::InputType, true));
        history.record_text(before, store.clone(), &engine);
        let before = store.clone();
        store.set_block(
            0,
            BlockLayout {
                align: BlockAlign::Center,
                ..Default::default()
            },
        );
        history.record_format(before, store.clone());
        assert!(history.undo(&mut engine, &mut store));
        assert_eq!(store.block(0).align, BlockAlign::Left);
        assert_eq!(engine.doc().as_str(), "Xabc");
        assert!(history.undo(&mut engine, &mut store));
        assert_eq!(engine.doc().as_str(), "abc");
        assert!(history.redo(&mut engine, &mut store));
        assert!(history.redo(&mut engine, &mut store));
        assert_eq!(store.block(0).align, BlockAlign::Center);
    }
}
