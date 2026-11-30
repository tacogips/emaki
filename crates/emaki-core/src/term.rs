//! Ghostty/Lean-inspired terminal emulator mode with:
//! - Shell-line-only editable input (`[prompt_start, doc.len()]`)
//! - Immutable terminal scrollback & ANSI SGR color styling
//! - Unrestricted Vim motions & Hop jump navigation across scrollback and screen
//!
//! Ported from `proofs/Emaki/TermShell.lean` and `proofs/Emaki/Sgr.lean`.

use std::process::Command;

use crate::doc::{Document, Edit, Range, Selection};
use crate::hop::{HopKind, HopLabel, HopSession, HopStep};
use crate::palette::Rgba;
use crate::vim::{CursorShape, VimController, VimEffect, VimMode, VimSnapshot};

/// Styled span within the terminal buffer (from ANSI SGR escape sequences).
#[derive(Debug, Clone, PartialEq)]
pub struct AnsiSpan {
    pub range: Range,
    pub fg: Option<Rgba>,
    pub bold: bool,
}

/// Terminal emulator controller enforcing shell-line-only input while allowing
/// Vim motions and Hop jumps anywhere in the scrollback/screen buffer.
#[derive(Debug, Clone)]
pub struct TermShell {
    doc: Document,
    prompt_start: usize,
    selection: Selection,
    vim: VimController,
    hop: HopSession,
    ansi_spans: Vec<AnsiSpan>,
    cmd_history: Vec<String>,
    history_idx: Option<usize>,
    cwd: String,
}

impl Default for TermShell {
    fn default() -> Self {
        Self::new()
    }
}

impl TermShell {
    pub fn new() -> Self {
        let cwd = std::env::current_dir()
            .map(|p| p.display().to_string())
            .unwrap_or_else(|_| ".".to_string());
        let banner = "emaki-term (Ghostty/Lean VT mode) — Vim + Hop navigation, shell-line-only input\n\
                      Tips: Esc -> Normal mode (hjkl/w/b/gg/G), `f` -> Hop jump across scrollback, `i` -> snap to shell line\n";
        let prompt = format!("emaki:{}$ ", short_dir(&cwd));
        let full = format!("{banner}{prompt}");
        let prompt_start = full.len();
        let mut vim = VimController::new();
        vim.tap_mode(); // Start in Insert mode on the shell line
        Self {
            doc: Document::new(full),
            prompt_start,
            selection: Selection::cursor(prompt_start),
            vim,
            hop: HopSession::new(),
            ansi_spans: Vec::new(),
            cmd_history: Vec::new(),
            history_idx: None,
            cwd,
        }
    }

    pub fn doc(&self) -> &Document {
        &self.doc
    }

    pub fn prompt_start(&self) -> usize {
        self.prompt_start
    }

    pub fn selection(&self) -> Selection {
        self.selection
    }

    pub fn ansi_spans(&self) -> &[AnsiSpan] {
        &self.ansi_spans
    }

    pub fn vim_snapshot(&self) -> VimSnapshot {
        self.vim.snapshot()
    }

    pub fn cursor_shape(&self) -> CursorShape {
        self.vim.cursor_shape()
    }

    pub fn hop_labels(&self) -> &[HopLabel] {
        self.hop.labels()
    }

    pub fn is_hop_active(&self) -> bool {
        self.hop.is_active()
    }

    pub fn current_input(&self) -> &str {
        &self.doc.as_str()[self.prompt_start..]
    }

    /// Check whether an edit is strictly inside the active shell line (`Emaki.TermShell.isShellLineEdit`).
    pub fn is_shell_line_edit(&self, edit: &Edit) -> bool {
        self.prompt_start <= edit.from && edit.from <= edit.to && edit.to <= self.doc.len()
    }

    /// Apply a user edit ONLY if it stays within `[prompt_start, doc.len()]`.
    /// Terminal output & scrollback `[0, prompt_start)` are strictly immutable.
    pub fn apply_shell_input(&mut self, edit: Edit) -> bool {
        if !self.is_shell_line_edit(&edit) {
            return false;
        }
        let next = edit.from + edit.insert.len();
        if !self.doc.apply_edit(&edit) {
            return false;
        }
        self.selection = Selection::cursor(next.min(self.doc.len()));
        true
    }

    /// Snap cursor into the editable shell line `[prompt_start, doc.len()]` when entering Insert mode.
    pub fn enter_shell_insert(&mut self) {
        if self.vim.mode() != VimMode::Insert {
            self.vim.tap_mode();
        }
        let snapped = self
            .selection
            .head
            .max(self.prompt_start)
            .min(self.doc.len());
        self.selection = Selection::cursor(snapped);
    }

    /// Insert typed text into the shell line (snapping cursor if needed in Insert mode).
    pub fn insert_shell_text(&mut self, text: &str) -> bool {
        if self.vim.mode() != VimMode::Insert {
            return false;
        }
        let from = self.selection.from().max(self.prompt_start);
        let to = self.selection.to().max(self.prompt_start);
        self.apply_shell_input(Edit::new(from, to, text))
    }

    pub fn backspace_shell(&mut self) -> bool {
        if self.vim.mode() != VimMode::Insert {
            return false;
        }
        if self.selection.head <= self.prompt_start && self.selection.is_empty() {
            return false;
        }
        let (from, to) = if !self.selection.is_empty() {
            (
                self.selection.from().max(self.prompt_start),
                self.selection.to().max(self.prompt_start),
            )
        } else {
            let prev = self.doc.prev_char_boundary(self.selection.head);
            (prev.max(self.prompt_start), self.selection.head)
        };
        if from >= to {
            return false;
        }
        self.apply_shell_input(Edit::new(from, to, ""))
    }

    /// Start Hop jump across visible terminal scrollback & screen lines.
    pub fn start_hop(&mut self, from_line: usize, to_line: usize, kind: HopKind) -> HopStep {
        self.hop.start(
            &self.doc,
            from_line,
            to_line,
            self.selection.head,
            kind,
            None,
        )
    }

    /// Handle a key in Terminal mode (Hop -> Vim -> Shell line editing).
    pub fn handle_key(&mut self, key: &str, ctrl: bool, from_line: usize, to_line: usize) -> bool {
        if self.hop.is_active() {
            if key == "escape" {
                self.hop.cancel();
                return true;
            }
            if key.chars().count() == 1 {
                let ch = key.chars().next().unwrap();
                match self.hop.feed_char(ch) {
                    HopStep::Jump(pos) => {
                        self.selection = Selection::cursor(pos.min(self.doc.len()));
                    }
                    HopStep::Pending(_) | HopStep::Cancel => {}
                }
                return true;
            }
            return true;
        }

        // In Normal mode, `f` triggers Hop word jump across scrollback & screen!
        if self.vim.mode() == VimMode::Normal && !ctrl && (key == "f" || key == "s") {
            let kind = if key == "f" {
                HopKind::Word
            } else {
                HopKind::Line
            };
            if let HopStep::Jump(pos) = self.start_hop(from_line, to_line, kind) {
                self.selection = Selection::cursor(pos.min(self.doc.len()));
            }
            return true;
        }

        // Entering insert mode from Normal (`i`, `a`, `A`) snaps to the shell line
        if self.vim.mode() == VimMode::Normal && !ctrl && matches!(key, "i" | "a" | "A") {
            self.enter_shell_insert();
            if key == "A" {
                self.selection = Selection::cursor(self.doc.len());
            }
            return true;
        }

        // Shell command submission on Enter in Insert mode
        if self.vim.mode() == VimMode::Insert && key == "enter" {
            self.submit_shell_command();
            return true;
        }

        // Shell history Up/Down in Insert mode
        if self.vim.mode() == VimMode::Insert && key == "up" {
            self.recall_history(-1);
            return true;
        }
        if self.vim.mode() == VimMode::Insert && key == "down" {
            self.recall_history(1);
            return true;
        }

        if self.vim.mode() == VimMode::Insert && key == "backspace" {
            return self.backspace_shell();
        }

        // Delegate to Vim controller; edits outside shell line are blocked!
        let (consumed, effect) = self.vim.handle_key(key, ctrl, &self.doc, self.selection);
        match effect {
            VimEffect::Move(sel) => {
                self.selection = sel.clamp(self.doc.len());
            }
            VimEffect::Replace {
                from,
                to,
                insert,
                next_sel: _,
            } => {
                // Enforce shell-line-only edit guard!
                self.apply_shell_input(Edit::new(from, to, insert));
            }
            VimEffect::None | VimEffect::Undo | VimEffect::Redo | VimEffect::ExCommand { .. } => {}
        }
        consumed
    }

    fn recall_history(&mut self, dir: isize) {
        if self.cmd_history.is_empty() {
            return;
        }
        let next_idx = match (self.history_idx, dir) {
            (None, d) if d < 0 => Some(self.cmd_history.len() - 1),
            (Some(i), d) if d < 0 => Some(i.saturating_sub(1)),
            (Some(i), d) if d > 0 && i + 1 < self.cmd_history.len() => Some(i + 1),
            _ => None,
        };
        self.history_idx = next_idx;
        let replacement = next_idx
            .and_then(|i| self.cmd_history.get(i))
            .cloned()
            .unwrap_or_default();
        let end = self.doc.len();
        self.apply_shell_input(Edit::new(self.prompt_start, end, replacement));
    }

    /// Execute the active shell line and append ANSI-parsed output + new prompt.
    pub fn submit_shell_command(&mut self) {
        let cmd = self.current_input().trim().to_string();
        self.history_idx = None;
        if !cmd.is_empty() {
            self.cmd_history.push(cmd.clone());
        }

        let output_raw = if cmd.is_empty() {
            String::new()
        } else if cmd == "clear" {
            let prompt = format!("emaki:{}$ ", short_dir(&self.cwd));
            self.doc = Document::new(prompt.clone());
            self.prompt_start = prompt.len();
            self.selection = Selection::cursor(self.prompt_start);
            self.ansi_spans.clear();
            return;
        } else if let Some(rest) = cmd.strip_prefix("cd ") {
            let target = rest.trim();
            match std::env::set_current_dir(target) {
                Ok(()) => {
                    if let Ok(p) = std::env::current_dir() {
                        self.cwd = p.display().to_string();
                    }
                    String::new()
                }
                Err(e) => format!("\x1b[31mcd: {e}\x1b[0m\n"),
            }
        } else {
            match Command::new("/bin/sh")
                .arg("-c")
                .arg(&cmd)
                .current_dir(&self.cwd)
                .output()
            {
                Ok(out) => {
                    let mut s = String::from_utf8_lossy(&out.stdout).into_owned();
                    let err = String::from_utf8_lossy(&out.stderr);
                    if !err.is_empty() {
                        s.push_str("\x1b[31m");
                        s.push_str(&err);
                        s.push_str("\x1b[0m");
                    }
                    if !s.is_empty() && !s.ends_with('\n') {
                        s.push('\n');
                    }
                    s
                }
                Err(e) => format!("\x1b[31mexec error: {e}\x1b[0m\n"),
            }
        };

        let base_offset = self.doc.len() + 1;
        let (clean_output, mut new_spans) = strip_ansi_with_spans(&output_raw, base_offset);
        self.ansi_spans.append(&mut new_spans);

        let prompt = format!("emaki:{}$ ", short_dir(&self.cwd));
        let append = format!("\n{clean_output}{prompt}");
        let end = self.doc.len();
        self.doc.apply_edit(&Edit::new(end, end, append));
        self.prompt_start = self.doc.len();
        self.selection = Selection::cursor(self.prompt_start);
    }
}

fn short_dir(path: &str) -> &str {
    path.rsplit('/')
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or(path)
}

/// Minimal ANSI SGR parser (`\x1b[...m`) producing plain text + `AnsiSpan` color runs.
fn strip_ansi_with_spans(input: &str, base_offset: usize) -> (String, Vec<AnsiSpan>) {
    let mut out = String::with_capacity(input.len());
    let mut spans = Vec::new();
    let bytes = input.as_bytes();
    let mut i = 0;
    let mut cur_fg: Option<Rgba> = None;
    let mut cur_bold = false;
    let mut span_start = base_offset;

    while i < bytes.len() {
        if bytes[i] == 0x1b && i + 1 < bytes.len() && bytes[i + 1] == b'[' {
            let now = base_offset + out.len();
            if now > span_start && (cur_fg.is_some() || cur_bold) {
                spans.push(AnsiSpan {
                    range: Range::new(span_start, now),
                    fg: cur_fg,
                    bold: cur_bold,
                });
            }
            i += 2;
            let param_start = i;
            while i < bytes.len() && !(0x40..=0x7e).contains(&bytes[i]) {
                i += 1;
            }
            let final_byte = bytes.get(i).copied().unwrap_or(0);
            if final_byte == b'm' {
                let params = &input[param_start..i];
                for part in params.split(';') {
                    match part.parse::<u8>().unwrap_or(0) {
                        0 => {
                            cur_fg = None;
                            cur_bold = false;
                        }
                        1 => cur_bold = true,
                        31 => cur_fg = Some(Rgba::from_u8(191, 97, 106, 255)),
                        32 => cur_fg = Some(Rgba::from_u8(163, 190, 140, 255)),
                        33 => cur_fg = Some(Rgba::from_u8(235, 203, 139, 255)),
                        34 => cur_fg = Some(Rgba::from_u8(129, 161, 193, 255)),
                        35 => cur_fg = Some(Rgba::from_u8(180, 142, 173, 255)),
                        36 => cur_fg = Some(Rgba::from_u8(136, 192, 208, 255)),
                        _ => {}
                    }
                }
            }
            i = (i + 1).min(bytes.len());
            span_start = base_offset + out.len();
            continue;
        }
        let ch = input[i..].chars().next().unwrap();
        out.push(ch);
        i += ch.len_utf8();
    }
    let end = base_offset + out.len();
    if end > span_start && (cur_fg.is_some() || cur_bold) {
        spans.push(AnsiSpan {
            range: Range::new(span_start, end),
            fg: cur_fg,
            bold: cur_bold,
        });
    }
    (out, spans)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shell_line_guard_protects_output_and_allows_hop_jump() {
        let mut term = TermShell::new();
        let prompt_start = term.prompt_start();
        let orig_output = term.doc().as_str()[..prompt_start].to_string();

        // Attempting to edit inside output region is rejected
        assert!(!term.apply_shell_input(Edit::new(0, 5, "hack")));
        assert_eq!(&term.doc().as_str()[..prompt_start], orig_output);

        // Typing into the shell line succeeds
        assert!(term.insert_shell_text("echo hi"));
        assert_eq!(term.current_input(), "echo hi");

        // Escape to Normal mode and jump into scrollback via Vim `gg`
        term.handle_key("escape", false, 0, term.doc().line_count());
        term.handle_key("g", false, 0, term.doc().line_count());
        term.handle_key("g", false, 0, term.doc().line_count());
        assert_eq!(term.selection().head, 0);

        // Hop jump in Normal mode
        let step = term.start_hop(0, term.doc().line_count(), HopKind::Word);
        assert!(matches!(step, HopStep::Pending(_)));

        // Re-entering Insert mode snaps cursor back into the editable shell line
        term.enter_shell_insert();
        assert!(term.selection().head >= term.prompt_start());
    }
}
