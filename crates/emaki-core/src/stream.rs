//! Composer and streamed history state, ported from Emaki.Chat.
use crate::doc::{Edit, Selection};
use crate::vim::VimMode;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StreamRole {
    System,
    User,
    Assistant,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamEntry {
    pub id: u64,
    pub role: StreamRole,
    pub content: String,
    pub streaming: bool,
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StreamState {
    pub entries: Vec<StreamEntry>,
    pub next_id: u64,
    pub composer: String,
    pub selection: Selection,
    pub nav_index: Option<usize>,
    pub vim_mode: VimMode,
}
impl Default for StreamState {
    fn default() -> Self {
        Self {
            entries: Vec::new(),
            next_id: 0,
            composer: String::new(),
            selection: Selection::default(),
            nav_index: None,
            vim_mode: VimMode::Insert,
        }
    }
}
impl StreamState {
    pub fn edit_composer(&mut self, edit: &Edit, next_sel: Selection) {
        if edit.is_wf(self.composer.len())
            && self.composer.is_char_boundary(edit.from)
            && self.composer.is_char_boundary(edit.to)
        {
            self.composer
                .replace_range(edit.from..edit.to, &edit.insert);
            self.selection = next_sel.clamp(self.composer.len());
        }
    }
    pub fn submit_composer(&mut self) -> Option<u64> {
        if self.composer.is_empty() {
            return None;
        }
        let id = self.next_id;
        self.next_id += 1;
        self.entries.push(StreamEntry {
            id,
            role: StreamRole::User,
            content: std::mem::take(&mut self.composer),
            streaming: false,
        });
        self.selection = Selection::default();
        Some(id)
    }
    pub fn start_stream(&mut self) -> u64 {
        let id = self.next_id;
        self.next_id += 1;
        self.entries.push(StreamEntry {
            id,
            role: StreamRole::Assistant,
            content: String::new(),
            streaming: true,
        });
        id
    }
    pub fn append_stream_by_id(&mut self, id: u64, chunk: &str) {
        for entry in &mut self.entries {
            if entry.id == id && entry.streaming {
                entry.content.push_str(chunk);
            }
        }
    }
    pub fn finish_stream_by_id(&mut self, id: u64) {
        for entry in &mut self.entries {
            if entry.id == id {
                entry.streaming = false;
            }
        }
    }
    pub fn navigate_history(&mut self, idx: usize) {
        if !self.entries.is_empty() {
            self.nav_index = Some(idx.min(self.entries.len() - 1));
            self.vim_mode = VimMode::Normal;
        }
    }
    pub fn is_well_formed(&self) -> bool {
        self.selection.anchor <= self.composer.len()
            && self.selection.head <= self.composer.len()
            && self.entries.iter().enumerate().all(|(i, e)| {
                e.id < self.next_id && !self.entries[..i].iter().any(|other| other.id == e.id)
            })
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn stream_by_id_and_submit() {
        let mut s = StreamState::default();
        assert_eq!(s.submit_composer(), None);
        let a = s.start_stream();
        let b = s.start_stream();
        s.append_stream_by_id(a, "a");
        s.append_stream_by_id(b, "other");
        s.finish_stream_by_id(a);
        s.append_stream_by_id(a, "b");
        s.append_stream_by_id(99, "x");
        assert_eq!(s.entries[0].content, "a");
        assert_eq!(s.entries[1].content, "other");
        s.edit_composer(&Edit::new(0, 0, "猫"), Selection::cursor(3));
        assert_eq!(s.submit_composer(), Some(2));
        assert_eq!(s.entries[2].content, "猫");
        assert!(s.is_well_formed());
    }
    #[test]
    fn stream_well_formed_sequence() {
        let mut s = StreamState::default();
        let mut seed = 0x12345678u64;
        for _ in 0..200 {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            match seed % 6 {
                0 => {
                    s.start_stream();
                }
                1 => s.append_stream_by_id(seed % 20, "x"),
                2 => s.finish_stream_by_id(seed % 20),
                3 => s.edit_composer(&Edit::new(0, 0, "x"), Selection::cursor(1)),
                4 => {
                    s.submit_composer();
                }
                _ => s.navigate_history(seed as usize),
            }
            assert!(s.is_well_formed());
        }
    }
}
