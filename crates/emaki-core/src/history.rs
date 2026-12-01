//! Bounded undo/redo history ported from `proofs/Emaki/History.lean` and `src/core/undo-budget.ts`.

use std::collections::VecDeque;

use crate::doc::Selection;

/// Default undo byte budget (32 MiB) from `src/core/undo-budget.ts`.
pub const DEFAULT_HISTORY_BYTES: usize = 32 * 1024 * 1024;

/// A single undoable transaction snapshot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryEntry {
    pub before_doc: String,
    pub after_doc: String,
    pub before_sel: Selection,
    pub after_sel: Selection,
    pub bytes: usize,
}

impl HistoryEntry {
    pub fn new(
        before_doc: String,
        after_doc: String,
        before_sel: Selection,
        after_sel: Selection,
    ) -> Self {
        let bytes = 128 + before_doc.len() + after_doc.len();
        Self {
            before_doc,
            after_doc,
            before_sel,
            after_sel,
            bytes,
        }
    }
}

/// Bounded undo/redo history.
/// `done` has oldest at front and most recent at back; `undone` has oldest at front and most recent at back.
#[derive(Debug, Clone)]
pub struct History {
    done: VecDeque<HistoryEntry>,
    undone: VecDeque<HistoryEntry>,
    budget: usize,
    total_bytes: usize,
    reduced: bool,
}

impl Default for History {
    fn default() -> Self {
        Self::new(DEFAULT_HISTORY_BYTES)
    }
}

impl History {
    pub fn new(budget: usize) -> Self {
        Self {
            done: VecDeque::new(),
            undone: VecDeque::new(),
            budget,
            total_bytes: 0,
            reduced: false,
        }
    }

    pub fn budget(&self) -> usize {
        self.budget
    }

    pub fn total_bytes(&self) -> usize {
        self.total_bytes
    }

    pub fn reduced(&self) -> bool {
        self.reduced
    }

    pub fn undo_depth(&self) -> usize {
        self.done.len()
    }

    pub fn redo_depth(&self) -> usize {
        self.undone.len()
    }

    /// Push a new edit onto `done`, clearing `undone`, and enforce the byte budget.
    pub fn push(&mut self, entry: HistoryEntry) {
        for e in self.undone.drain(..) {
            self.total_bytes = self.total_bytes.saturating_sub(e.bytes);
        }
        self.total_bytes = self.total_bytes.saturating_add(entry.bytes);
        self.done.push_back(entry);
        self.trim();
    }

    /// Trim oldest entries from `done` first, then `undone`, until `total_bytes <= budget`.
    pub fn trim(&mut self) {
        while self.total_bytes > self.budget {
            if let Some(oldest) = self.done.pop_front() {
                self.total_bytes = self.total_bytes.saturating_sub(oldest.bytes);
                self.reduced = true;
            } else if let Some(oldest) = self.undone.pop_front() {
                self.total_bytes = self.total_bytes.saturating_sub(oldest.bytes);
                self.reduced = true;
            } else {
                break;
            }
        }
    }

    /// Pop the most recent entry from `done` and push it to `undone`.
    pub fn undo(&mut self) -> Option<HistoryEntry> {
        let entry = self.done.pop_back()?;
        self.undone.push_back(entry.clone());
        Some(entry)
    }

    /// Pop the most recently undone entry from `undone` and push it back to `done`.
    pub fn redo(&mut self) -> Option<HistoryEntry> {
        let entry = self.undone.pop_back()?;
        self.done.push_back(entry.clone());
        Some(entry)
    }

    /// Clear both undo and redo stacks (`EditorCore.resetHistory`).
    pub fn reset(&mut self) {
        self.done.clear();
        self.undone.clear();
        self.total_bytes = 0;
        self.reduced = false;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn undo_redo_roundtrip_and_budget() {
        let mut h = History::new(350);
        let e1 = HistoryEntry::new(
            "a".into(),
            "ab".into(),
            Selection::cursor(1),
            Selection::cursor(2),
        );
        let e2 = HistoryEntry::new(
            "ab".into(),
            "abc".into(),
            Selection::cursor(2),
            Selection::cursor(3),
        );
        h.push(e1.clone());
        h.push(e2.clone());
        assert!(h.total_bytes() <= h.budget());

        let u = h.undo().expect("undo entry");
        assert_eq!(u, e2);
        let r = h.redo().expect("redo entry");
        assert_eq!(r, e2);

        // Push a third entry that exceeds 400 bytes -> oldest trimmed
        let e3 = HistoryEntry::new(
            "abc".into(),
            "abcd".into(),
            Selection::cursor(3),
            Selection::cursor(4),
        );
        h.push(e3);
        assert!(h.total_bytes() <= h.budget());
        assert!(h.reduced());

        h.reset();
        assert_eq!(h.undo_depth(), 0);
        assert_eq!(h.redo_depth(), 0);
        assert_eq!(h.total_bytes(), 0);
        assert!(!h.reduced());
    }
}
