//! Vim modal state machine ported from `proofs/Emaki/Vim.lean` and `src/vim/*`.

use crate::doc::{Document, Selection};

mod motions;

use motions::{next_word_end, next_word_start, prev_word_start};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VimMode {
    Normal,
    Insert,
    Replace,
    Visual,
    VisualLine,
    OperatorPending,
}

impl VimMode {
    pub const fn label(self) -> &'static str {
        match self {
            Self::Normal => "NORMAL",
            Self::Insert => "INSERT",
            Self::Replace => "REPLACE",
            Self::Visual => "VISUAL",
            Self::VisualLine => "V-LINE",
            Self::OperatorPending => "OP-PENDING",
        }
    }

    pub const fn cursor_shape(self) -> CursorShape {
        match self {
            Self::Insert => CursorShape::Bar,
            Self::Replace | Self::OperatorPending => CursorShape::Underline,
            Self::Normal | Self::Visual | Self::VisualLine => CursorShape::Block,
        }
    }

    pub const fn allows_text_input(self) -> bool {
        matches!(self, Self::Insert | Self::Replace)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CursorShape {
    Bar,
    Block,
    Underline,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PromptKind {
    Ex,
    SearchForward,
    SearchBackward,
}

impl PromptKind {
    pub const fn prefix(self) -> char {
        match self {
            Self::Ex => ':',
            Self::SearchForward => '/',
            Self::SearchBackward => '?',
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VimSnapshot {
    pub mode: VimMode,
    pub label: &'static str,
    pub pending: String,
    pub prompt: Option<(PromptKind, String)>,
    pub message: Option<String>,
    pub cursor_shape: CursorShape,
}

/// Actions requested by the Vim controller for the host editor to perform.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum VimEffect {
    None,
    Move(Selection),
    Replace {
        from: usize,
        to: usize,
        insert: String,
        next_sel: Selection,
    },
    Undo,
    Redo,
    ExCommand {
        name: String,
        args: String,
    },
}

/// Clamp a character column to a valid normal-mode position (`Emaki.Vim.clampNormalCol`).
pub fn clamp_normal_col(col: usize, line_char_len: usize) -> usize {
    if line_char_len == 0 {
        0
    } else {
        col.min(line_char_len - 1)
    }
}

#[derive(Debug, Clone)]
pub struct VimController {
    mode: VimMode,
    pending: String,
    count: Option<usize>,
    prompt: Option<(PromptKind, String)>,
    message: Option<String>,
    visual_anchor: Option<usize>,
    yank_register: String,
    yank_linewise: bool,
    last_search: Option<(PromptKind, String)>,
}

impl Default for VimController {
    fn default() -> Self {
        Self::new()
    }
}

impl VimController {
    pub fn new() -> Self {
        Self {
            mode: VimMode::Normal,
            pending: String::new(),
            count: None,
            prompt: None,
            message: None,
            visual_anchor: None,
            yank_register: String::new(),
            yank_linewise: false,
            last_search: None,
        }
    }

    pub fn mode(&self) -> VimMode {
        self.mode
    }

    pub fn cursor_shape(&self) -> CursorShape {
        self.mode.cursor_shape()
    }

    pub fn allows_text_input(&self) -> bool {
        self.prompt.is_none() && self.mode.allows_text_input()
    }

    pub fn snapshot(&self) -> VimSnapshot {
        VimSnapshot {
            mode: self.mode,
            label: self.mode.label(),
            pending: self.pending.clone(),
            prompt: self.prompt.clone(),
            message: self.message.clone(),
            cursor_shape: self.mode.cursor_shape(),
        }
    }

    /// `<Esc>` always returns to Normal mode (`Emaki.Vim.escape_returns_normal`).
    pub fn handle_escape(&mut self) {
        self.mode = VimMode::Normal;
        self.pending.clear();
        self.count = None;
        self.prompt = None;
        self.visual_anchor = None;
    }

    /// Document boundary reset (`Emaki.Vim.docBoundary_returns_normal`).
    pub fn on_document_boundary(&mut self) {
        self.handle_escape();
        self.message = None;
    }

    /// Blur clears pending input and exits operator-pending (`Emaki.Vim.blur_clears_operator_pending`).
    pub fn blur(&mut self) {
        if self.mode == VimMode::OperatorPending {
            self.mode = VimMode::Normal;
        }
        self.pending.clear();
        self.count = None;
    }

    /// Mode toggle button (`Emaki.Vim.tapMode`).
    pub fn tap_mode(&mut self) {
        if self.prompt.is_some() {
            return;
        }
        let next = if self.mode == VimMode::Insert {
            VimMode::Normal
        } else {
            VimMode::Insert
        };
        self.handle_escape();
        self.mode = next;
    }

    /// Handle a key press (`key` is GPUI key string like `"escape"`, `"h"`, `"d"`, `"enter"`, `"backspace"`, or a single char).
    /// Returns `(consumed, effect)`.
    pub fn handle_key(
        &mut self,
        key: &str,
        ctrl: bool,
        doc: &Document,
        sel: Selection,
    ) -> (bool, VimEffect) {
        if key == "escape" || (ctrl && key == "[") {
            let was_insert = self.mode == VimMode::Insert;
            self.handle_escape();
            let eff = if was_insert {
                let (line, col) = doc.offset_to_line_col(sel.head);
                let line_len = doc.line_text(line).chars().count();
                let next_col = clamp_normal_col(col.saturating_sub(1), line_len);
                VimEffect::Move(Selection::cursor(doc.line_col_to_offset(line, next_col)))
            } else {
                VimEffect::Move(Selection::cursor(sel.head))
            };
            return (true, eff);
        }

        // Prompt mode (`:`, `/`, `?`)
        if let Some((kind, mut buf)) = self.prompt.take() {
            match key {
                "enter" => {
                    return (true, self.submit_prompt(kind, &buf, doc, sel));
                }
                "backspace" => {
                    if buf.pop().is_none() {
                        // Empty backspace closes prompt
                        return (true, VimEffect::None);
                    }
                    self.prompt = Some((kind, buf));
                    return (true, VimEffect::None);
                }
                k if !ctrl && k.chars().count() == 1 => {
                    buf.push_str(k);
                    self.prompt = Some((kind, buf));
                    return (true, VimEffect::None);
                }
                _ => {
                    self.prompt = Some((kind, buf));
                    return (true, VimEffect::None);
                }
            }
        }

        // Insert / Replace modes let regular typing through to the editor.
        if self.mode == VimMode::Insert || self.mode == VimMode::Replace {
            return (false, VimEffect::None);
        }

        self.message = None;

        // Ctrl-r redo in Normal mode
        if ctrl && key == "r" && self.mode == VimMode::Normal {
            self.pending.clear();
            self.count = None;
            return (true, VimEffect::Redo);
        }
        if ctrl {
            return (false, VimEffect::None);
        }

        // Accumulate count digits (1..9 start a count, 0 continues an existing count)
        if key.len() == 1 {
            let ch = key.chars().next().unwrap();
            if ch.is_ascii_digit() && (ch != '0' || self.count.is_some()) {
                let digit = (ch as u8 - b'0') as usize;
                let next = self
                    .count
                    .unwrap_or(0)
                    .saturating_mul(10)
                    .saturating_add(digit)
                    .min(10_000);
                self.count = Some(next);
                self.pending.push(ch);
                return (true, VimEffect::None);
            }
        }

        let count = self.count.unwrap_or(1);

        // Operator-pending (`d`, `c`, `y`)
        if self.mode == VimMode::OperatorPending {
            let op = self.pending.chars().last().unwrap_or('d');
            self.pending.clear();
            self.count = None;
            self.mode = VimMode::Normal;
            if key.len() == 1 && key.starts_with(op) {
                return (true, self.apply_line_operator(op, count, doc, sel));
            }
            if key == "$" || key == "w" {
                let target = self.motion_target(key, count, doc, sel.head);
                let from = sel.head.min(target);
                let to = sel.head.max(target);
                return (true, self.apply_range_operator(op, from, to, doc));
            }
            return (true, VimEffect::None);
        }

        // Pending `g` prefix (`gg`)
        if self.pending.ends_with('g') {
            self.pending.clear();
            self.count = None;
            if key == "g" {
                let target_line = count
                    .saturating_sub(1)
                    .min(doc.line_count().saturating_sub(1));
                let pos = doc.line_col_to_offset(target_line, 0);
                return (true, self.move_effect(pos));
            }
            return (true, VimEffect::None);
        }

        // Visual / VisualLine operators
        if matches!(self.mode, VimMode::Visual | VimMode::VisualLine) {
            match key {
                "d" | "x" | "c" | "y" => {
                    let op = if key == "x" {
                        'd'
                    } else {
                        key.chars().next().unwrap()
                    };
                    let (from, to) = if self.mode == VimMode::VisualLine {
                        let start_line = doc.line_at_offset(sel.from());
                        let end_line = doc.line_at_offset(sel.to());
                        let r_start = doc.line_range(start_line);
                        let r_end = doc.line_range(end_line);
                        let end_with_nl = (r_end.to + 1).min(doc.len());
                        (r_start.from, end_with_nl)
                    } else {
                        (sel.from(), doc.next_char_boundary(sel.to()).min(doc.len()))
                    };
                    self.mode = VimMode::Normal;
                    self.visual_anchor = None;
                    self.count = None;
                    self.pending.clear();
                    return (true, self.apply_range_operator(op, from, to, doc));
                }
                _ => {}
            }
        }

        let typed_count = std::mem::take(&mut self.pending);
        self.count = None;

        match key {
            "h" | "j" | "k" | "l" | "0" | "^" | "$" | "w" | "b" | "e" | "G" => {
                let target = self.motion_target(key, count, doc, sel.head);
                (true, self.move_effect(target))
            }
            "g" => {
                self.pending = typed_count;
                self.pending.push('g');
                (true, VimEffect::None)
            }
            "i" => {
                self.mode = VimMode::Insert;
                (true, VimEffect::Move(Selection::cursor(sel.head)))
            }
            "a" => {
                self.mode = VimMode::Insert;
                let line = doc.line_at_offset(sel.head);
                let end = doc.line_range(line).to;
                let next = if sel.head < end {
                    doc.next_char_boundary(sel.head)
                } else {
                    sel.head
                };
                (true, VimEffect::Move(Selection::cursor(next)))
            }
            "I" => {
                self.mode = VimMode::Insert;
                let line = doc.line_at_offset(sel.head);
                let text = doc.line_text(line);
                let indent = text.chars().take_while(|c| c.is_whitespace()).count();
                let pos = doc.line_col_to_offset(line, indent);
                (true, VimEffect::Move(Selection::cursor(pos)))
            }
            "A" => {
                self.mode = VimMode::Insert;
                let line = doc.line_at_offset(sel.head);
                let end = doc.line_range(line).to;
                (true, VimEffect::Move(Selection::cursor(end)))
            }
            "o" => {
                self.mode = VimMode::Insert;
                let line = doc.line_at_offset(sel.head);
                let end = doc.line_range(line).to;
                (
                    true,
                    VimEffect::Replace {
                        from: end,
                        to: end,
                        insert: "\n".to_string(),
                        next_sel: Selection::cursor(end + 1),
                    },
                )
            }
            "O" => {
                self.mode = VimMode::Insert;
                let line = doc.line_at_offset(sel.head);
                let start = doc.line_range(line).from;
                (
                    true,
                    VimEffect::Replace {
                        from: start,
                        to: start,
                        insert: "\n".to_string(),
                        next_sel: Selection::cursor(start),
                    },
                )
            }
            "v" => {
                if self.mode == VimMode::Visual {
                    self.handle_escape();
                    (true, VimEffect::Move(Selection::cursor(sel.head)))
                } else {
                    self.mode = VimMode::Visual;
                    self.visual_anchor = Some(sel.head);
                    (true, VimEffect::Move(Selection::new(sel.head, sel.head)))
                }
            }
            "V" => {
                if self.mode == VimMode::VisualLine {
                    self.handle_escape();
                    (true, VimEffect::Move(Selection::cursor(sel.head)))
                } else {
                    self.mode = VimMode::VisualLine;
                    self.visual_anchor = Some(sel.head);
                    let line = doc.line_at_offset(sel.head);
                    let r = doc.line_range(line);
                    (true, VimEffect::Move(Selection::new(r.from, r.to)))
                }
            }
            "d" | "c" | "y" => {
                self.pending = typed_count;
                self.mode = VimMode::OperatorPending;
                self.pending.push_str(key);
                (true, VimEffect::None)
            }
            "x" => {
                let line = doc.line_at_offset(sel.head);
                let r = doc.line_range(line);
                if sel.head < r.to {
                    let next = doc.next_char_boundary(sel.head);
                    self.yank_register = doc.as_str()[sel.head..next].to_string();
                    self.yank_linewise = false;
                    (
                        true,
                        VimEffect::Replace {
                            from: sel.head,
                            to: next,
                            insert: String::new(),
                            next_sel: Selection::cursor(sel.head),
                        },
                    )
                } else {
                    (true, VimEffect::None)
                }
            }
            "p" => {
                if self.yank_register.is_empty() {
                    return (true, VimEffect::None);
                }
                if self.yank_linewise {
                    let line = doc.line_at_offset(sel.head);
                    let end = doc.line_range(line).to;
                    let text = format!("\n{}", self.yank_register.trim_end_matches('\n'));
                    (
                        true,
                        VimEffect::Replace {
                            from: end,
                            to: end,
                            insert: text,
                            next_sel: Selection::cursor(end + 1),
                        },
                    )
                } else {
                    let line = doc.line_at_offset(sel.head);
                    let end = doc.line_range(line).to;
                    let at = if sel.head < end {
                        doc.next_char_boundary(sel.head)
                    } else {
                        sel.head
                    };
                    let ins = self.yank_register.clone();
                    let next = at + ins.len();
                    (
                        true,
                        VimEffect::Replace {
                            from: at,
                            to: at,
                            insert: ins,
                            next_sel: Selection::cursor(next.saturating_sub(1).max(at)),
                        },
                    )
                }
            }
            "u" => (true, VimEffect::Undo),
            ":" => {
                self.prompt = Some((PromptKind::Ex, String::new()));
                (true, VimEffect::None)
            }
            "/" => {
                self.prompt = Some((PromptKind::SearchForward, String::new()));
                (true, VimEffect::None)
            }
            "?" => {
                self.prompt = Some((PromptKind::SearchBackward, String::new()));
                (true, VimEffect::None)
            }
            "n" => {
                if let Some((kind, query)) = self.last_search.clone() {
                    (true, self.run_search(kind, &query, doc, sel))
                } else {
                    (true, VimEffect::None)
                }
            }
            "N" => {
                if let Some((kind, query)) = self.last_search.clone() {
                    let rev = match kind {
                        PromptKind::SearchForward => PromptKind::SearchBackward,
                        _ => PromptKind::SearchForward,
                    };
                    (true, self.run_search(rev, &query, doc, sel))
                } else {
                    (true, VimEffect::None)
                }
            }
            _ => (true, VimEffect::None),
        }
    }

    fn move_effect(&self, target: usize) -> VimEffect {
        if let Some(anchor) = self.visual_anchor {
            VimEffect::Move(Selection::new(anchor, target))
        } else {
            VimEffect::Move(Selection::cursor(target))
        }
    }

    fn motion_target(&self, key: &str, count: usize, doc: &Document, head: usize) -> usize {
        let (line, col) = doc.offset_to_line_col(head);
        match key {
            "h" => doc.line_col_to_offset(line, col.saturating_sub(count)),
            "l" => {
                let len = doc.line_text(line).chars().count();
                doc.line_col_to_offset(line, clamp_normal_col(col.saturating_add(count), len))
            }
            "j" => {
                let next_line = (line + count).min(doc.line_count().saturating_sub(1));
                let len = doc.line_text(next_line).chars().count();
                doc.line_col_to_offset(next_line, clamp_normal_col(col, len))
            }
            "k" => {
                let next_line = line.saturating_sub(count);
                let len = doc.line_text(next_line).chars().count();
                doc.line_col_to_offset(next_line, clamp_normal_col(col, len))
            }
            "0" => doc.line_col_to_offset(line, 0),
            "^" => {
                let indent = doc
                    .line_text(line)
                    .chars()
                    .take_while(|c| c.is_whitespace())
                    .count();
                doc.line_col_to_offset(line, indent)
            }
            "$" => {
                let len = doc.line_text(line).chars().count();
                doc.line_col_to_offset(line, clamp_normal_col(len, len))
            }
            "G" => {
                let target_line = doc.line_count().saturating_sub(1);
                doc.line_col_to_offset(target_line, 0)
            }
            "w" => {
                let mut pos = head;
                for _ in 0..count {
                    pos = next_word_start(doc.as_str(), pos);
                }
                pos
            }
            "b" => {
                let mut pos = head;
                for _ in 0..count {
                    pos = prev_word_start(doc.as_str(), pos);
                }
                pos
            }
            "e" => {
                let mut pos = head;
                for _ in 0..count {
                    pos = next_word_end(doc.as_str(), pos);
                }
                pos
            }
            _ => head,
        }
    }

    fn apply_line_operator(
        &mut self,
        op: char,
        count: usize,
        doc: &Document,
        sel: Selection,
    ) -> VimEffect {
        let start_line = doc.line_at_offset(sel.head);
        let end_line =
            (start_line + count.saturating_sub(1)).min(doc.line_count().saturating_sub(1));
        let r_start = doc.line_range(start_line);
        let r_end = doc.line_range(end_line);
        let mut from = r_start.from;
        let mut to = if end_line + 1 < doc.line_count() {
            r_end.to + 1
        } else {
            if start_line > 0 {
                from = from.saturating_sub(1);
            }
            r_end.to
        };
        if op == 'c' {
            from = r_start.from;
            to = r_end.to;
            self.mode = VimMode::Insert;
        }
        self.yank_register = doc.as_str()[r_start.from..r_end.to].to_string();
        self.yank_linewise = true;
        if op == 'y' {
            self.message = Some(format!("{} line(s) yanked", end_line - start_line + 1));
            return VimEffect::None;
        }
        VimEffect::Replace {
            from,
            to,
            insert: String::new(),
            next_sel: Selection::cursor(from),
        }
    }

    fn apply_range_operator(
        &mut self,
        op: char,
        from: usize,
        to: usize,
        doc: &Document,
    ) -> VimEffect {
        if from >= to || to > doc.len() {
            return VimEffect::None;
        }
        self.yank_register = doc.as_str()[from..to].to_string();
        self.yank_linewise = false;
        if op == 'y' {
            return VimEffect::Move(Selection::cursor(from));
        }
        if op == 'c' {
            self.mode = VimMode::Insert;
        }
        VimEffect::Replace {
            from,
            to,
            insert: String::new(),
            next_sel: Selection::cursor(from),
        }
    }

    fn submit_prompt(
        &mut self,
        kind: PromptKind,
        text: &str,
        doc: &Document,
        sel: Selection,
    ) -> VimEffect {
        match kind {
            PromptKind::Ex => {
                let trimmed = text.trim();
                if let Ok(line_num) = trimmed.parse::<usize>() {
                    let target = line_num
                        .saturating_sub(1)
                        .min(doc.line_count().saturating_sub(1));
                    return VimEffect::Move(Selection::cursor(doc.line_col_to_offset(target, 0)));
                }
                if trimmed == "noh" || trimmed == "nohlsearch" {
                    self.last_search = None;
                    return VimEffect::None;
                }
                let mut parts = trimmed.splitn(2, char::is_whitespace);
                let name = parts.next().unwrap_or("").to_string();
                let args = parts.next().unwrap_or("").trim().to_string();
                if name.is_empty() {
                    VimEffect::None
                } else {
                    VimEffect::ExCommand { name, args }
                }
            }
            PromptKind::SearchForward | PromptKind::SearchBackward => {
                self.last_search = Some((kind, text.to_string()));
                self.run_search(kind, text, doc, sel)
            }
        }
    }

    fn run_search(
        &mut self,
        kind: PromptKind,
        query: &str,
        doc: &Document,
        sel: Selection,
    ) -> VimEffect {
        if query.is_empty() {
            return VimEffect::None;
        }
        let text = doc.as_str();
        let found = match kind {
            PromptKind::SearchForward => {
                let start = doc.next_char_boundary(sel.head);
                text[start..]
                    .find(query)
                    .map(|idx| start + idx)
                    .or_else(|| text[..start].find(query))
            }
            PromptKind::SearchBackward => text[..sel.head]
                .rfind(query)
                .or_else(|| text[sel.head..].rfind(query).map(|idx| sel.head + idx)),
            PromptKind::Ex => None,
        };
        if let Some(pos) = found {
            VimEffect::Move(Selection::cursor(pos))
        } else {
            self.message = Some(format!("Pattern not found: {query}"));
            VimEffect::None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replace_mode_uses_underline_cursor() {
        assert_eq!(VimMode::Replace.cursor_shape(), CursorShape::Underline);
    }

    #[test]
    fn escape_blur_and_tap_mode_invariants() {
        let mut vim = VimController::new();
        let doc = Document::new("hello world\nsecond line");
        assert_eq!(vim.mode(), VimMode::Normal);
        assert_eq!(vim.cursor_shape(), CursorShape::Block);

        // Enter insert mode
        vim.handle_key("i", false, &doc, Selection::cursor(2));
        assert_eq!(vim.mode(), VimMode::Insert);
        assert_eq!(vim.cursor_shape(), CursorShape::Bar);

        // Escape returns to Normal
        vim.handle_key("escape", false, &doc, Selection::cursor(2));
        assert_eq!(vim.mode(), VimMode::Normal);

        // Operator-pending uses underline and blur returns to Normal
        vim.handle_key("d", false, &doc, Selection::cursor(0));
        assert_eq!(vim.mode(), VimMode::OperatorPending);
        assert_eq!(vim.cursor_shape(), CursorShape::Underline);
        vim.blur();
        assert_eq!(vim.mode(), VimMode::Normal);

        // tap_mode toggles Normal <-> Insert
        vim.tap_mode();
        assert_eq!(vim.mode(), VimMode::Insert);
        vim.tap_mode();
        assert_eq!(vim.mode(), VimMode::Normal);
    }

    #[test]
    fn motions_and_dd_operator() {
        let mut vim = VimController::new();
        let doc = Document::new("alpha beta\ngamma delta");
        let (_, eff) = vim.handle_key("w", false, &doc, Selection::cursor(0));
        assert_eq!(eff, VimEffect::Move(Selection::cursor(6)));

        vim.handle_key("d", false, &doc, Selection::cursor(0));
        let (_, eff) = vim.handle_key("d", false, &doc, Selection::cursor(0));
        assert_eq!(
            eff,
            VimEffect::Replace {
                from: 0,
                to: 11,
                insert: String::new(),
                next_sel: Selection::cursor(0),
            }
        );
    }

    fn pending_editor() -> crate::editor::EditorEngine {
        crate::editor::EditorEngine::new(
            "one\ntwo\nthree",
            crate::editor::EditorConfig {
                vim_enabled: true,
                ..Default::default()
            },
        )
    }

    #[test]
    fn vim_pending_count_gg() {
        let mut editor = pending_editor();
        editor.handle_vim_key("2", false);
        assert_eq!(editor.vim_snapshot().unwrap().pending, "2");
        editor.handle_vim_key("g", false);
        assert_eq!(editor.vim_snapshot().unwrap().pending, "2g");
        editor.handle_vim_key("g", false);
        assert_eq!(editor.vim_snapshot().unwrap().pending, "");
        assert_eq!(editor.selection().head, 0);
    }

    #[test]
    fn vim_pending_count_dd() {
        let mut editor = pending_editor();
        editor.handle_vim_key("2", false);
        editor.handle_vim_key("d", false);
        let snapshot = editor.vim_snapshot().unwrap();
        assert_eq!(snapshot.pending, "2d");
        assert_eq!(snapshot.mode, VimMode::OperatorPending);
        editor.handle_vim_key("d", false);
        let snapshot = editor.vim_snapshot().unwrap();
        assert_eq!(snapshot.pending, "");
        assert_eq!(snapshot.mode, VimMode::Normal);
        assert_eq!(editor.doc().as_str(), "two\nthree");
    }

    #[test]
    fn vim_pending_count_operator_zero_cancels() {
        let mut editor = pending_editor();
        for key in ["2", "d", "0"] {
            editor.handle_vim_key(key, false);
        }
        let snapshot = editor.vim_snapshot().unwrap();
        assert_eq!(snapshot.mode, VimMode::Normal);
        assert_eq!(snapshot.pending, "");
        assert_eq!(editor.doc().as_str(), "one\ntwo\nthree");
        editor.handle_vim_key("i", false);
        let snapshot = editor.vim_snapshot().unwrap();
        assert_eq!(snapshot.mode, VimMode::Insert);
        assert_eq!(snapshot.pending, "");
    }

    #[test]
    fn vim_pending_count_g_escape_clears() {
        let mut editor = pending_editor();
        for key in ["2", "g", "escape"] {
            editor.handle_vim_key(key, false);
        }
        let snapshot = editor.vim_snapshot().unwrap();
        assert_eq!(snapshot.mode, VimMode::Normal);
        assert_eq!(snapshot.pending, "");
    }

    #[test]
    fn vim_pending_bare_prefixes() {
        let mut editor = pending_editor();
        editor.handle_vim_key("g", false);
        editor.handle_vim_key("g", false);
        assert_eq!(editor.selection().head, 0);
        editor.handle_vim_key("d", false);
        assert_eq!(editor.vim_snapshot().unwrap().pending, "d");
        editor.handle_vim_key("d", false);
        assert_eq!(editor.doc().as_str(), "two\nthree");
        assert_eq!(editor.vim_snapshot().unwrap().pending, "");
    }
}
