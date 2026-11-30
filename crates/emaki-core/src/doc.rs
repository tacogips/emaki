//! Text document, edits, position mapping, selection, read-only filtering, and composition range.
//! Ported from `proofs/Emaki/Doc.lean` and `src/core/editor-core.ts`.

/// Association bias when mapping a position through an edit.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Assoc {
    /// Stick to the left of insertions at the boundary (-1).
    Before,
    /// Move past insertions at the boundary (+1).
    After,
}

/// A single replacement edit replacing byte range `[from, to)` with `insert`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Edit {
    pub from: usize,
    pub to: usize,
    pub insert: String,
}

impl Edit {
    pub fn new(from: usize, to: usize, insert: impl Into<String>) -> Self {
        Self {
            from,
            to,
            insert: insert.into(),
        }
    }

    pub fn is_wf(&self, doc_len: usize) -> bool {
        self.from <= self.to && self.to <= doc_len
    }

    /// Map a byte offset through this edit with association bias (`Emaki.Doc.mapPos`).
    pub fn map_pos(&self, assoc: Assoc, pos: usize) -> usize {
        if pos < self.from {
            pos
        } else if pos > self.to {
            pos - (self.to - self.from) + self.insert.len()
        } else if self.from < self.to && pos == self.from {
            self.from
        } else if self.from < self.to && pos == self.to {
            self.from + self.insert.len()
        } else {
            match assoc {
                Assoc::Before => self.from,
                Assoc::After => self.from + self.insert.len(),
            }
        }
    }
}

/// A text selection with anchor and head byte offsets.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Selection {
    pub anchor: usize,
    pub head: usize,
}

impl Selection {
    pub const fn cursor(pos: usize) -> Self {
        Self {
            anchor: pos,
            head: pos,
        }
    }

    pub const fn new(anchor: usize, head: usize) -> Self {
        Self { anchor, head }
    }

    pub fn from(self) -> usize {
        self.anchor.min(self.head)
    }

    pub fn to(self) -> usize {
        self.anchor.max(self.head)
    }

    pub fn is_empty(self) -> bool {
        self.anchor == self.head
    }

    pub fn clamp(self, len: usize) -> Self {
        Self {
            anchor: self.anchor.min(len),
            head: self.head.min(len),
        }
    }
}

/// Inclusive-exclusive byte range `[from, to)`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Range {
    pub from: usize,
    pub to: usize,
}

impl Range {
    pub const fn new(from: usize, to: usize) -> Self {
        Self { from, to }
    }

    pub fn overlaps(self, other: Self) -> bool {
        self.from <= other.to && self.to >= other.from
    }

    pub fn map_through(self, edit: &Edit) -> Self {
        Self {
            from: edit.map_pos(Assoc::Before, self.from),
            to: edit.map_pos(Assoc::After, self.to),
        }
    }
}

/// User event classification for read-only transaction filtering (`Emaki.Doc.UserEvent`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum UserEvent {
    InputType,
    InputPaste,
    DeleteBackward,
    DeleteForward,
    Selection,
    Programmatic,
}

impl UserEvent {
    pub const fn is_user_edit(self) -> bool {
        matches!(
            self,
            Self::InputType | Self::InputPaste | Self::DeleteBackward | Self::DeleteForward
        )
    }
}

/// Read-only transaction filter (`Emaki.Doc.allowTransaction`).
pub const fn allow_transaction(read_only: bool, doc_changed: bool, event: UserEvent) -> bool {
    !(read_only && doc_changed && event.is_user_edit())
}

/// Line-indexed UTF-8 text document.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Document {
    text: String,
    /// Byte offset of the start of each 0-based line. Always non-empty (`line_starts[0] == 0`).
    line_starts: Vec<usize>,
}

impl Default for Document {
    fn default() -> Self {
        Self::new("")
    }
}

impl Document {
    pub fn new(text: impl Into<String>) -> Self {
        let text = text.into();
        let line_starts = compute_line_starts(&text);
        Self { text, line_starts }
    }

    pub fn as_str(&self) -> &str {
        &self.text
    }

    pub fn len(&self) -> usize {
        self.text.len()
    }

    pub fn is_empty(&self) -> bool {
        self.text.is_empty()
    }

    /// Number of lines in the document (always >= 1).
    pub fn line_count(&self) -> usize {
        self.line_starts.len()
    }

    /// Byte range `[start, end)` of line `line` excluding any trailing `\n`.
    pub fn line_range(&self, line: usize) -> Range {
        let idx = line.min(self.line_starts.len().saturating_sub(1));
        let start = self.line_starts[idx];
        let end = if idx + 1 < self.line_starts.len() {
            self.line_starts[idx + 1].saturating_sub(1)
        } else {
            self.text.len()
        };
        Range::new(start, end)
    }

    /// Text of 0-based `line` without trailing `\n`.
    pub fn line_text(&self, line: usize) -> &str {
        let r = self.line_range(line);
        &self.text[r.from..r.to]
    }

    /// 0-based line index containing `byte_offset`.
    pub fn line_at_offset(&self, byte_offset: usize) -> usize {
        let pos = byte_offset.min(self.text.len());
        match self.line_starts.binary_search(&pos) {
            Ok(idx) => idx,
            Err(idx) => idx.saturating_sub(1),
        }
    }

    /// Convert a byte offset to `(line, char_col)` (both 0-based).
    pub fn offset_to_line_col(&self, byte_offset: usize) -> (usize, usize) {
        let pos = self.clamp_char_boundary(byte_offset);
        let line = self.line_at_offset(pos);
        let start = self.line_starts[line];
        let col = self.text[start..pos].chars().count();
        (line, col)
    }

    /// Convert `(line, char_col)` (0-based) to a valid UTF-8 byte offset.
    pub fn line_col_to_offset(&self, line: usize, col: usize) -> usize {
        let r = self.line_range(line);
        let line_str = &self.text[r.from..r.to];
        for (i, (byte_idx, _)) in line_str.char_indices().enumerate() {
            if i == col {
                return r.from + byte_idx;
            }
        }
        r.to
    }

    /// Clamp a byte offset to a valid UTF-8 character boundary within `[0, len]`.
    pub fn clamp_char_boundary(&self, offset: usize) -> usize {
        let mut pos = offset.min(self.text.len());
        while pos > 0 && !self.text.is_char_boundary(pos) {
            pos -= 1;
        }
        pos
    }

    /// Previous UTF-8 character boundary before `offset` (or 0).
    pub fn prev_char_boundary(&self, offset: usize) -> usize {
        let pos = self.clamp_char_boundary(offset);
        if pos == 0 {
            return 0;
        }
        let mut p = pos - 1;
        while p > 0 && !self.text.is_char_boundary(p) {
            p -= 1;
        }
        p
    }

    /// Next UTF-8 character boundary after `offset` (or `len`).
    pub fn next_char_boundary(&self, offset: usize) -> usize {
        let pos = self.clamp_char_boundary(offset);
        if pos >= self.text.len() {
            return self.text.len();
        }
        let mut p = pos + 1;
        while p < self.text.len() && !self.text.is_char_boundary(p) {
            p += 1;
        }
        p
    }

    /// Apply a well-formed edit in place. Returns `false` if the edit is out of bounds or not on char boundaries.
    pub fn apply_edit(&mut self, edit: &Edit) -> bool {
        if !edit.is_wf(self.text.len())
            || !self.text.is_char_boundary(edit.from)
            || !self.text.is_char_boundary(edit.to)
        {
            return false;
        }
        self.text.replace_range(edit.from..edit.to, &edit.insert);
        self.line_starts = compute_line_starts(&self.text);
        true
    }
}

fn compute_line_starts(text: &str) -> Vec<usize> {
    let mut starts = vec![0];
    for (idx, b) in text.bytes().enumerate() {
        if b == b'\n' {
            starts.push(idx + 1);
        }
    }
    starts
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn edit_length_and_map_pos() {
        let mut doc = Document::new("hello world");
        let edit = Edit::new(5, 11, " emaki");
        assert!(edit.is_wf(doc.len()));
        assert_eq!(edit.map_pos(Assoc::Before, 3), 3);
        assert_eq!(edit.map_pos(Assoc::Before, 7), 5);
        assert_eq!(edit.map_pos(Assoc::After, 7), 11);
        assert_eq!(edit.map_pos(Assoc::Before, 11), 11);
        assert_eq!(edit.map_pos(Assoc::After, 11), 11);
        assert!(doc.apply_edit(&edit));
        assert_eq!(doc.as_str(), "hello emaki");
    }

    #[test]
    fn replacement_endpoints_ignore_association() {
        let edit = Edit::new(1, 4, "😀");
        for assoc in [Assoc::Before, Assoc::After] {
            assert_eq!(edit.map_pos(assoc, 1), 1);
            assert_eq!(edit.map_pos(assoc, 4), 5);
        }
    }

    #[test]
    fn line_indexing_and_utf8() {
        let doc = Document::new("あいう\nabc\n");
        assert_eq!(doc.line_count(), 3);
        assert_eq!(doc.line_text(0), "あいう");
        assert_eq!(doc.line_text(1), "abc");
        assert_eq!(doc.line_text(2), "");
        assert_eq!(doc.line_col_to_offset(0, 1), 3);
        assert_eq!(doc.offset_to_line_col(3), (0, 1));
        assert_eq!(doc.offset_to_line_col(doc.line_col_to_offset(1, 2)), (1, 2));
    }

    #[test]
    fn readonly_filter_matches_spec() {
        assert!(!allow_transaction(true, true, UserEvent::InputType));
        assert!(!allow_transaction(true, true, UserEvent::DeleteBackward));
        assert!(allow_transaction(true, false, UserEvent::Selection));
        assert!(allow_transaction(true, true, UserEvent::Programmatic));
        assert!(allow_transaction(false, true, UserEvent::InputType));
    }
}
