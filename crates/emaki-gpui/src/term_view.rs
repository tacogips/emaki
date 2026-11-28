//! Terminal Emulator Mode view for GPUI (`emaki_core::TermShell`):
//! - Ghostty/Lean-inspired VT buffer with ANSI SGR styling
//! - Shell-line-only editable input (`[prompt_start, doc.len()]`)
//! - Unrestricted Vim motions + Hop jump labels across scrollback & screen

use emaki_core::{CursorShape, HopKind, Rgba, TermShell};
use gpui::{div, prelude::*, px, Context, FocusHandle, Focusable, KeyDownEvent, Window};

use crate::color::to_hsla;

/// Interactive terminal emulator view backed by Lean-verified `TermShell`.
pub struct TerminalView {
    shell: TermShell,
    focus_handle: FocusHandle,
}

impl TerminalView {
    pub fn new(cx: &mut Context<Self>) -> Self {
        Self {
            shell: TermShell::new(),
            focus_handle: cx.focus_handle(),
        }
    }

    pub fn focus(&self, window: &mut Window) {
        window.focus(&self.focus_handle);
    }

    fn on_key_down(&mut self, event: &KeyDownEvent, _window: &mut Window, cx: &mut Context<Self>) {
        let ks = &event.keystroke;
        let line_count = self.shell.doc().line_count();
        let from_line = line_count.saturating_sub(40);
        let key_str = ks.key_char.as_deref().unwrap_or(ks.key.as_str());

        // When in Insert mode and typing printable text, insert strictly into the shell line!
        if !self.shell.is_hop_active()
            && self.shell.vim_snapshot().mode == emaki_core::VimMode::Insert
            && !ks.modifiers.control
            && !ks.modifiers.platform
            && !ks.modifiers.alt
            && ks.key != "escape"
            && ks.key != "enter"
            && ks.key != "backspace"
            && ks.key != "up"
            && ks.key != "down"
        {
            if let Some(ch) = ks.key_char.as_deref() {
                if !ch.is_empty() && !ch.chars().all(|c| c.is_control()) {
                    self.shell.insert_shell_text(ch);
                    cx.notify();
                    return;
                }
            }
        }

        let handled = self
            .shell
            .handle_key(key_str, ks.modifiers.control, from_line, line_count);
        if handled {
            cx.notify();
        }
    }
}

impl Focusable for TerminalView {
    fn focus_handle(&self, _cx: &gpui::App) -> FocusHandle {
        self.focus_handle.clone()
    }
}

impl Render for TerminalView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let bg = to_hsla(Rgba::new(0.04, 0.05, 0.075, 1.0));
        let fg = to_hsla(Rgba::from_u8(216, 222, 233, 255));
        let muted = to_hsla(Rgba::from_u8(122, 127, 135, 255));
        let shell_bg = to_hsla(Rgba::new(0.09, 0.12, 0.17, 1.0));
        let accent = to_hsla(Rgba::from_u8(136, 192, 208, 255));
        let hop_bg = to_hsla(Rgba::from_u8(235, 203, 139, 255));
        let hop_fg = to_hsla(Rgba::from_u8(20, 24, 32, 255));

        let snap = self.shell.vim_snapshot();
        let doc = self.shell.doc();
        let total = doc.line_count();
        let start_line = total.saturating_sub(36);
        let prompt_line = doc.line_at_offset(self.shell.prompt_start());
        let (cur_line, cur_col) = doc.offset_to_line_col(self.shell.selection().head);
        let hop_labels = self.shell.hop_labels().to_vec();
        let cursor_shape = self.shell.cursor_shape();

        div()
            .size_full()
            .flex()
            .flex_col()
            .bg(bg)
            .track_focus(&self.focus_handle)
            .on_key_down(cx.listener(Self::on_key_down))
            .on_mouse_down(
                gpui::MouseButton::Left,
                cx.listener(|this, _, window, cx| {
                    this.focus(window);
                    cx.notify();
                }),
            )
            .child(
                // Terminal header / mode banner
                div()
                    .w_full()
                    .px(px(12.0))
                    .py(px(6.0))
                    .bg(to_hsla(Rgba::new(0.07, 0.09, 0.13, 1.0)))
                    .flex()
                    .items_center()
                    .justify_between()
                    .text_size(px(12.0))
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(10.0))
                            .child(
                                div()
                                    .px(px(6.0))
                                    .py(px(1.0))
                                    .rounded(px(3.0))
                                    .bg(accent)
                                    .text_color(bg)
                                    .child(format!("TERM: {}", snap.label)),
                            )
                            .child(
                                div().text_color(muted).child(if self.shell.is_hop_active() {
                                    format!(
                                        "HOP ACTIVE ({} targets) — type label to jump, Esc to cancel",
                                        hop_labels.len()
                                    )
                                } else {
                                    "Output immutable | Input confined to shell line | Esc+f: Hop jump".to_string()
                                }),
                            ),
                    )
                    .child(
                        div()
                            .id("term-hop-btn")
                            .px(px(8.0))
                            .py(px(2.0))
                            .rounded(px(4.0))
                            .bg(hop_bg)
                            .text_color(hop_fg)
                            .cursor_pointer()
                            .on_mouse_down(
                                gpui::MouseButton::Left,
                                cx.listener(move |this, _, window, cx| {
                                    this.focus(window);
                                    this.shell.start_hop(start_line, total, HopKind::Word);
                                    cx.notify();
                                }),
                            )
                            .child("Hop Jump (f)"),
                    ),
            )
            .child(
                // Scrollback + active shell line rendering
                div()
                    .flex_1()
                    .w_full()
                    .p(px(12.0))
                    .flex()
                    .flex_col()
                    .gap(px(2.0))
                    .overflow_hidden()
                    .font_family("Menlo")
                    .text_size(px(13.0))
                    .children((start_line..total).map(|line_idx| {
                        let line_text = doc.line_text(line_idx).to_string();
                        let line_range = doc.line_range(line_idx);
                        let is_shell_line = line_idx == prompt_line;
                        let is_cur_line = line_idx == cur_line;

                        // Collect any Hop labels on this line
                        let line_hops: Vec<String> = hop_labels
                            .iter()
                            .filter(|h| h.pos >= line_range.from && h.pos <= line_range.to)
                            .take(6)
                            .map(|h| h.label.clone())
                            .collect();

                        let cursor_marker = if is_cur_line {
                            match cursor_shape {
                                CursorShape::Bar => "|",
                                CursorShape::Block => "█",
                                CursorShape::Underline => "_",
                            }
                        } else {
                            ""
                        };

                        let rendered_line = if is_cur_line {
                            let mut chars: Vec<char> = line_text.chars().collect();
                            let idx = cur_col.min(chars.len());
                            let before: String = chars.drain(..idx).collect();
                            let after: String = chars.into_iter().collect();
                            format!("{before}{cursor_marker}{after}")
                        } else {
                            line_text
                        };

                        div()
                            .w_full()
                            .px(px(6.0))
                            .py(px(1.0))
                            .rounded(px(3.0))
                            .bg(if is_shell_line {
                                shell_bg
                            } else if is_cur_line {
                                to_hsla(Rgba::new(0.11, 0.14, 0.20, 0.7))
                            } else {
                                bg
                            })
                            .flex()
                            .items_center()
                            .justify_between()
                            .child(
                                div()
                                    .text_color(if is_shell_line { accent } else { fg })
                                    .child(if rendered_line.is_empty() {
                                        " ".to_string()
                                    } else {
                                        rendered_line
                                    }),
                            )
                            .when(!line_hops.is_empty(), |el| {
                                el.child(
                                    div()
                                        .flex()
                                        .gap(px(4.0))
                                        .children(line_hops.into_iter().map(|lbl| {
                                            div()
                                                .px(px(4.0))
                                                .rounded(px(2.0))
                                                .bg(hop_bg)
                                                .text_color(hop_fg)
                                                .text_size(px(11.0))
                                                .child(lbl)
                                        })),
                                )
                            })
                    })),
            )
    }
}
