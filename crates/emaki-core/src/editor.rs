//! Unified high-level Emaki editor engine combining Document, History, Heightmap,
//! Decorations, IncrementalHighlighter, Palette, and optional VimController.

use crate::decor::DecorationStore;
use crate::doc::{Document, Edit, Range, Selection, UserEvent, allow_transaction};
use crate::heightmap::Heightmap;
use crate::highlight::{IncrementalHighlighter, LanguageId, LineToken};
use crate::history::{History, HistoryEntry};
use crate::palette::Palette;
use crate::vim::{CursorShape, VimController, VimEffect, VimSnapshot};

/// Configuration options for creating an `EditorEngine`.
#[derive(Debug, Clone)]
pub struct EditorConfig {
    pub language: LanguageId,
    pub read_only: bool,
    pub line_numbers: bool,
    pub line_height: f32,
    pub font_size: f32,
    pub vim_enabled: bool,
    pub palette: Palette,
}

impl Default for EditorConfig {
    fn default() -> Self {
        Self {
            language: LanguageId::PlainText,
            read_only: false,
            line_numbers: true,
            line_height: 20.0,
            font_size: 13.5,
            vim_enabled: false,
            palette: Palette::fallback(),
        }
    }
}

/// Core Emaki editor state, completely independent of any UI framework.
#[derive(Debug, Clone)]
pub struct EditorEngine {
    doc: Document,
    selection: Selection,
    history: History,
    heightmap: Heightmap,
    decor: DecorationStore,
    highlighter: IncrementalHighlighter,
    palette: Palette,
    vim: Option<VimController>,
    read_only: bool,
    line_numbers: bool,
    font_size: f32,
    scroll_top: f32,
    viewport_height: f32,
    composition: Option<Range>,
    preferred_col: Option<usize>,
    clean_baseline: String,
    revision: u64,
}

impl EditorEngine {
    pub fn new(initial_text: impl Into<String>, config: EditorConfig) -> Self {
        let text = initial_text.into();
        let doc = Document::new(text.clone());
        let mut heightmap = Heightmap::new(config.line_height);
        heightmap.set_line_count(doc.line_count());
        let highlighter = IncrementalHighlighter::new(config.language);
        let vim = config.vim_enabled.then(VimController::new);
        Self {
            doc,
            selection: Selection::cursor(0),
            history: History::default(),
            heightmap,
            decor: DecorationStore::new(),
            highlighter,
            palette: config.palette,
            vim,
            read_only: config.read_only,
            line_numbers: config.line_numbers,
            font_size: config.font_size,
            scroll_top: 0.0,
            viewport_height: 600.0,
            composition: None,
            preferred_col: None,
            clean_baseline: text,
            revision: 0,
        }
    }

    pub fn doc(&self) -> &Document {
        &self.doc
    }

    pub fn selection(&self) -> Selection {
        self.selection
    }

    pub fn heightmap(&self) -> &Heightmap {
        &self.heightmap
    }

    pub fn heightmap_mut(&mut self) -> &mut Heightmap {
        &mut self.heightmap
    }

    pub fn decor(&self) -> &DecorationStore {
        &self.decor
    }

    pub fn decor_mut(&mut self) -> &mut DecorationStore {
        &mut self.decor
    }

    pub fn palette(&self) -> &Palette {
        &self.palette
    }

    pub fn history(&self) -> &History {
        &self.history
    }

    pub fn language(&self) -> LanguageId {
        self.highlighter.language()
    }

    pub fn set_language(&mut self, lang: LanguageId) {
        self.highlighter.set_language(lang);
        self.revision += 1;
    }

    pub fn is_read_only(&self) -> bool {
        self.read_only
    }

    pub fn set_read_only(&mut self, read_only: bool) {
        self.read_only = read_only;
    }

    pub fn line_numbers(&self) -> bool {
        self.line_numbers
    }

    pub fn font_size(&self) -> f32 {
        self.font_size
    }

    pub fn scroll_top(&self) -> f32 {
        self.scroll_top
    }

    pub fn viewport_height(&self) -> f32 {
        self.viewport_height
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn is_dirty(&self) -> bool {
        self.doc.as_str() != self.clean_baseline
    }

    pub fn mark_clean(&mut self) {
        self.clean_baseline = self.doc.as_str().to_string();
    }

    pub fn composition(&self) -> Option<Range> {
        self.composition
    }

    pub fn set_composition(&mut self, range: Option<Range>) {
        self.composition = range;
    }

    pub fn vim_enabled(&self) -> bool {
        self.vim.is_some()
    }

    pub fn set_vim_enabled(&mut self, enabled: bool) {
        if enabled && self.vim.is_none() {
            self.vim = Some(VimController::new());
        } else if !enabled {
            self.vim = None;
        }
        self.revision += 1;
    }

    pub fn vim_snapshot(&self) -> Option<VimSnapshot> {
        self.vim.as_ref().map(VimController::snapshot)
    }

    pub fn cursor_shape(&self) -> CursorShape {
        self.vim
            .as_ref()
            .map(VimController::cursor_shape)
            .unwrap_or(CursorShape::Bar)
    }

    pub fn allows_text_input(&self) -> bool {
        !self.read_only
            && self
                .vim
                .as_ref()
                .map(VimController::allows_text_input)
                .unwrap_or(true)
    }

    pub fn set_viewport_height(&mut self, height: f32) {
        if height.is_finite() && height > 0.0 {
            self.viewport_height = height;
            self.scroll_top = self
                .heightmap
                .clamp_scroll(self.scroll_top, self.viewport_height);
        }
    }

    pub fn scroll_to(&mut self, top: f32) {
        self.scroll_top = self.heightmap.clamp_scroll(top, self.viewport_height);
    }

    pub fn scroll_by(&mut self, delta_y: f32) {
        self.scroll_to(self.scroll_top + delta_y);
    }

    pub fn scroll_to_caret(&mut self) {
        let line = self.doc.line_at_offset(self.selection.head);
        let top = self.heightmap.line_top(line);
        let bottom = top + self.heightmap.text_height(line);
        if top < self.scroll_top {
            self.scroll_to(top);
        } else if bottom > self.scroll_top + self.viewport_height {
            self.scroll_to(bottom - self.viewport_height);
        }
    }

    pub fn visible_lines(&self) -> (usize, usize) {
        self.heightmap
            .visible_range(self.scroll_top, self.viewport_height)
    }

    pub fn tokens_for_lines(&mut self, from_line: usize, to_line: usize) -> Vec<Vec<LineToken>> {
        self.highlighter
            .tokens_for_lines(&self.doc, from_line, to_line)
    }

    /// Whether the most recent visible-token request used approximate lexer state.
    pub fn highlight_is_approximate(&self) -> bool {
        self.highlighter.approximate
    }

    /// Advance highlighting and return whether its current target has been reached.
    pub fn catch_up_highlight(&mut self) -> bool {
        !self.highlighter.catch_up(&self.doc)
    }

    /// Replace the entire document without pushing to history (`EditorHandle.setDoc`).
    pub fn set_doc(&mut self, text: impl Into<String>) {
        let text = text.into();
        self.doc = Document::new(text.clone());
        self.clean_baseline = text;
        self.selection = Selection::cursor(0);
        self.composition = None;
        self.preferred_col = None;
        self.heightmap.set_line_count(self.doc.line_count());
        self.scroll_top = 0.0;
        self.highlighter.reset();
        if let Some(vim) = &mut self.vim {
            vim.on_document_boundary();
        }
        self.revision += 1;
    }

    pub fn set_selection(&mut self, sel: Selection) {
        self.selection = sel.clamp(self.doc.len());
        self.selection.anchor = self.doc.clamp_char_boundary(self.selection.anchor);
        self.selection.head = self.doc.clamp_char_boundary(self.selection.head);
        self.preferred_col = None;
    }

    pub fn select_all(&mut self) {
        self.selection = Selection::new(0, self.doc.len());
        self.preferred_col = None;
    }

    /// Apply a replacement edit with read-only filtering, history tracking,
    /// decoration mapping, heightmap sync, and incremental highlight invalidation.
    pub fn apply_edit(
        &mut self,
        edit: Edit,
        next_sel: Selection,
        event: UserEvent,
        record_history: bool,
    ) -> bool {
        let doc_changed = edit.from != edit.to || !edit.insert.is_empty();
        if !allow_transaction(self.read_only, doc_changed, event) {
            return false;
        }
        let first_line = self.doc.line_at_offset(edit.from);
        let old_lines = self.doc.line_count();
        let before_doc = if record_history && doc_changed {
            Some(self.doc.as_str().to_string())
        } else {
            None
        };
        let before_sel = self.selection;

        if !self.doc.apply_edit(&edit) {
            return false;
        }

        let new_lines = self.doc.line_count();
        let last_new_line = self.doc.line_at_offset(edit.from + edit.insert.len());
        let line_delta = new_lines as isize - old_lines as isize;

        self.selection = next_sel.clamp(self.doc.len());
        self.selection.anchor = self.doc.clamp_char_boundary(self.selection.anchor);
        self.selection.head = self.doc.clamp_char_boundary(self.selection.head);
        self.preferred_col = None;

        if let Some(comp) = self.composition {
            self.composition = Some(comp.map_through(&edit));
        }

        self.decor.map_through_edit(&edit);
        self.heightmap.set_line_count(new_lines);
        self.highlighter
            .invalidate_from(first_line, last_new_line, line_delta);

        if let Some(before) = before_doc {
            let entry = HistoryEntry::new(
                before,
                self.doc.as_str().to_string(),
                before_sel,
                self.selection,
            );
            self.history.push(entry);
        }

        self.revision += 1;
        true
    }

    pub fn insert_text(&mut self, text: &str) -> bool {
        let from = self.selection.from();
        let to = self.selection.to();
        let next = from + text.len();
        let ok = self.apply_edit(
            Edit::new(from, to, text),
            Selection::cursor(next),
            UserEvent::InputType,
            true,
        );
        if ok {
            self.scroll_to_caret();
        }
        ok
    }

    pub fn delete_backward(&mut self) -> bool {
        let (from, to) = if !self.selection.is_empty() {
            (self.selection.from(), self.selection.to())
        } else {
            let prev = self.doc.prev_char_boundary(self.selection.head);
            (prev, self.selection.head)
        };
        if from == to {
            return false;
        }
        let ok = self.apply_edit(
            Edit::new(from, to, ""),
            Selection::cursor(from),
            UserEvent::DeleteBackward,
            true,
        );
        if ok {
            self.scroll_to_caret();
        }
        ok
    }

    pub fn delete_forward(&mut self) -> bool {
        let (from, to) = if !self.selection.is_empty() {
            (self.selection.from(), self.selection.to())
        } else {
            let next = self.doc.next_char_boundary(self.selection.head);
            (self.selection.head, next)
        };
        if from == to {
            return false;
        }
        let ok = self.apply_edit(
            Edit::new(from, to, ""),
            Selection::cursor(from),
            UserEvent::DeleteForward,
            true,
        );
        if ok {
            self.scroll_to_caret();
        }
        ok
    }

    pub fn selected_text(&self) -> &str {
        &self.doc.as_str()[self.selection.from()..self.selection.to()]
    }

    pub fn move_left(&mut self, extend: bool) {
        let next = if !extend && !self.selection.is_empty() {
            self.selection.from()
        } else {
            self.doc.prev_char_boundary(self.selection.head)
        };
        self.move_head(next, extend);
    }

    pub fn move_right(&mut self, extend: bool) {
        let next = if !extend && !self.selection.is_empty() {
            self.selection.to()
        } else {
            self.doc.next_char_boundary(self.selection.head)
        };
        self.move_head(next, extend);
    }

    pub fn move_up(&mut self, extend: bool) {
        let (line, col) = self.doc.offset_to_line_col(self.selection.head);
        let pref = self.preferred_col.unwrap_or(col);
        let next = if line == 0 {
            0
        } else {
            self.doc.line_col_to_offset(line - 1, pref)
        };
        self.move_head(next, extend);
        self.preferred_col = Some(pref);
    }

    pub fn move_down(&mut self, extend: bool) {
        let (line, col) = self.doc.offset_to_line_col(self.selection.head);
        let pref = self.preferred_col.unwrap_or(col);
        let next = if line + 1 >= self.doc.line_count() {
            self.doc.len()
        } else {
            self.doc.line_col_to_offset(line + 1, pref)
        };
        self.move_head(next, extend);
        self.preferred_col = Some(pref);
    }

    pub fn move_line_start(&mut self, extend: bool) {
        let line = self.doc.line_at_offset(self.selection.head);
        let pos = self.doc.line_range(line).from;
        self.move_head(pos, extend);
    }

    pub fn move_line_end(&mut self, extend: bool) {
        let line = self.doc.line_at_offset(self.selection.head);
        let pos = self.doc.line_range(line).to;
        self.move_head(pos, extend);
    }

    fn move_head(&mut self, pos: usize, extend: bool) {
        let anchor = if extend { self.selection.anchor } else { pos };
        self.selection = Selection::new(anchor, pos);
        self.preferred_col = None;
        self.scroll_to_caret();
    }

    pub fn undo(&mut self) -> bool {
        let Some(entry) = self.history.undo() else {
            return false;
        };
        self.doc = Document::new(entry.before_doc);
        self.selection = entry.before_sel.clamp(self.doc.len());
        self.heightmap.set_line_count(self.doc.line_count());
        self.highlighter.reset();
        self.scroll_to_caret();
        self.revision += 1;
        true
    }

    pub fn redo(&mut self) -> bool {
        let Some(entry) = self.history.redo() else {
            return false;
        };
        self.doc = Document::new(entry.after_doc);
        self.selection = entry.after_sel.clamp(self.doc.len());
        self.heightmap.set_line_count(self.doc.line_count());
        self.highlighter.reset();
        self.scroll_to_caret();
        self.revision += 1;
        true
    }

    /// Route a key event through Vim when enabled. Returns `(consumed, Option<(ex_name, ex_args)>)`.
    pub fn handle_vim_key(&mut self, key: &str, ctrl: bool) -> (bool, Option<(String, String)>) {
        let Some(mut vim) = self.vim.take() else {
            return (false, None);
        };
        let (consumed, effect) = vim.handle_key(key, ctrl, &self.doc, self.selection);
        self.vim = Some(vim);
        let mut ex_cmd = None;
        match effect {
            VimEffect::None => {}
            VimEffect::Move(sel) => {
                self.set_selection(sel);
                self.scroll_to_caret();
            }
            VimEffect::Replace {
                from,
                to,
                insert,
                next_sel,
            } => {
                self.apply_edit(
                    Edit::new(from, to, insert),
                    next_sel,
                    UserEvent::InputType,
                    true,
                );
                self.scroll_to_caret();
            }
            VimEffect::Undo => {
                self.undo();
            }
            VimEffect::Redo => {
                self.redo();
            }
            VimEffect::ExCommand { name, args } => {
                ex_cmd = Some((name, args));
            }
        }
        (consumed, ex_cmd)
    }

    pub fn on_blur(&mut self) {
        if let Some(vim) = &mut self.vim {
            vim.blur();
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn highlight_status_and_catch_up_converge_after_offscreen_edit() {
        use crate::highlight::{start_state, tokenize_line};

        let text = vec!["let value = 1;"; 7000].join("\n");
        let mut ed = EditorEngine::new(
            text,
            EditorConfig {
                language: LanguageId::Rust,
                ..Default::default()
            },
        );
        assert!(!ed.highlight_is_approximate());
        assert!(ed.insert_text("/*"));
        ed.tokens_for_lines(6500, 6501);
        assert!(ed.highlight_is_approximate());
        assert!(!ed.catch_up_highlight());
        while !ed.catch_up_highlight() {}
        assert!(ed.highlight_is_approximate());
        let actual = ed.tokens_for_lines(6500, 6501);
        assert!(!ed.highlight_is_approximate());
        let mut state = start_state(LanguageId::Rust);
        let mut expected = Vec::new();
        for line in 0..=6500 {
            let (tokens, next) = tokenize_line(LanguageId::Rust, ed.doc().line_text(line), &state);
            state = next;
            if line == 6500 {
                expected = tokens;
            }
        }
        assert_eq!(actual, vec![expected]);
    }

    #[test]
    fn editor_engine_edit_undo_redo_and_vim() {
        let mut ed = EditorEngine::new(
            "fn main() {\n    println!(\"hi\");\n}\n",
            EditorConfig {
                language: LanguageId::Rust,
                vim_enabled: true,
                ..Default::default()
            },
        );
        assert!(!ed.is_dirty());
        assert_eq!(ed.cursor_shape(), CursorShape::Block);

        // Enter insert mode via Vim
        let (consumed, _) = ed.handle_vim_key("i", false);
        assert!(consumed);
        assert_eq!(ed.cursor_shape(), CursorShape::Bar);
        assert!(ed.allows_text_input());

        assert!(ed.insert_text("// hello\n"));
        assert!(ed.is_dirty());
        assert_eq!(ed.doc().line_count(), 5);

        assert!(ed.undo());
        assert!(!ed.is_dirty());
        assert_eq!(ed.doc().line_count(), 4);

        assert!(ed.redo());
        assert!(ed.is_dirty());
        assert_eq!(ed.doc().line_count(), 5);
    }
}
