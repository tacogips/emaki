//! Main GPUI Kit workspace combining:
//! 1. Code Editor Mode (powered by `gpui_component::input::Editor` + tree-sitter + syntax format + Hop)
//! 2. Rich Text + Media + Nodetto-style Drawing Canvas Mode
//! 3. Terminal Emulator Mode (shell-line-only input + Vim + Hop jump)

use std::path::PathBuf;

use emaki_core::{Document, HopKind, HopSession, HopStep, LanguageId, Rgba, format_document};
use gpui::{Context, Entity, Focusable as _, KeyDownEvent, Window, div, prelude::*, px};
use gpui_component::Sizable as _;
use gpui_component::button::{Button, ButtonVariants as _};
use gpui_component::input::{Editor, EditorState, Position};

use crate::color::to_hsla;
use crate::rich_view::RichMediaView;
use crate::term_view::TerminalView;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WorkspaceMode {
    Code,
    RichMedia,
    Terminal,
}

/// Top-level Emaki GPUI Kit application view.
pub struct EmakiWorkspace {
    mode: WorkspaceMode,
    language: LanguageId,
    file_path: Option<PathBuf>,
    code_editor: Entity<EditorState>,
    rich_view: Entity<RichMediaView>,
    term_view: Entity<TerminalView>,
    hop: HopSession,
    status_message: Option<String>,
}

impl EmakiWorkspace {
    pub fn new(
        initial_text: impl Into<String>,
        language: LanguageId,
        file_path: Option<PathBuf>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let initial_text = initial_text.into();
        let lang_str = language.name();
        let code_editor = cx.new(|cx| {
            EditorState::new(window, cx)
                .language(lang_str)
                .line_number(true)
                .default_value(initial_text)
        });
        let rich_view = cx.new(|cx| RichMediaView::new(window, cx));
        let term_view = cx.new(TerminalView::new);

        Self {
            mode: WorkspaceMode::Code,
            language,
            file_path,
            code_editor,
            rich_view,
            term_view,
            hop: HopSession::new(),
            status_message: Some(
                "Ready — GPUI Kit Editor + Syntax Format + Rich/Canvas + Term".into(),
            ),
        }
    }

    pub fn format_code(&mut self, window: &mut Window, cx: &mut Context<Self>) {
        let current = self.code_editor.read(cx).value().to_string();
        let formatted = format_document(self.language, &current);
        self.code_editor.update(cx, |state, cx| {
            state.set_value(formatted, window, cx);
        });
        self.status_message = Some(format!("Formatted ({})", self.language.name()));
        cx.notify();
    }

    pub fn set_language(&mut self, lang: LanguageId, window: &mut Window, cx: &mut Context<Self>) {
        self.language = lang;
        let current = self.code_editor.read(cx).value().to_string();
        let lang_name = lang.name();
        self.code_editor = cx.new(|cx| {
            EditorState::new(window, cx)
                .language(lang_name)
                .line_number(true)
                .default_value(current)
        });
        self.status_message = Some(format!("Language switched to {lang_name}"));
        cx.notify();
    }

    pub fn save_file(&mut self, cx: &mut Context<Self>) {
        let Some(path) = self.file_path.clone() else {
            self.status_message =
                Some("No file path (pass a file path on CLI to enable Save)".into());
            cx.notify();
            return;
        };
        let text = self.code_editor.read(cx).value().to_string();
        match std::fs::write(&path, text) {
            Ok(()) => self.status_message = Some(format!("Saved {}", path.display())),
            Err(e) => self.status_message = Some(format!("Save error: {e}")),
        }
        cx.notify();
    }

    fn start_code_hop(&mut self, cx: &mut Context<Self>) {
        let text = self.code_editor.read(cx).value().to_string();
        let cursor = self.code_editor.read(cx).cursor();
        let doc = Document::new(text);
        self.hop
            .start(&doc, 0, doc.line_count(), cursor, HopKind::Word, None);
        self.status_message = Some(format!(
            "Hop active ({} targets) — type label to jump, Esc to cancel",
            self.hop.labels().len()
        ));
        cx.notify();
    }

    fn on_key_down(&mut self, event: &KeyDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        let ks = &event.keystroke;
        let cmd = ks.modifiers.platform || ks.modifiers.control;

        if self.mode == WorkspaceMode::Code && self.hop.is_active() {
            if ks.key == "escape" {
                self.hop.cancel();
                self.status_message = Some("Hop cancelled".into());
                cx.notify();
                return;
            }
            if let Some(ch) = ks.key_char.as_deref().and_then(|s| s.chars().next()) {
                match self.hop.feed_char(ch) {
                    HopStep::Jump(offset) => {
                        let text = self.code_editor.read(cx).value().to_string();
                        let doc = Document::new(text);
                        let (line, col) = doc.offset_to_line_col(offset);
                        self.code_editor.update(cx, |state, cx| {
                            state.set_cursor_position(
                                Position::new(line as u32, col as u32),
                                window,
                                cx,
                            );
                        });
                        self.status_message =
                            Some(format!("Hopped to Ln {}, Col {}", line + 1, col + 1));
                    }
                    HopStep::Pending(rem) => {
                        self.status_message = Some(format!("Hop: {} candidate(s)", rem.len()));
                    }
                    HopStep::Cancel => {
                        self.status_message = Some("Hop: no match".into());
                    }
                }
                cx.notify();
                return;
            }
        }

        if cmd {
            match ks.key.as_str() {
                "f" if ks.modifiers.shift => {
                    if self.mode == WorkspaceMode::Code {
                        self.format_code(window, cx);
                    }
                }
                "j" => {
                    if self.mode == WorkspaceMode::Code {
                        self.start_code_hop(cx);
                    }
                }
                "s" => {
                    if self.mode == WorkspaceMode::Code {
                        self.save_file(cx);
                    }
                }
                "1" => {
                    self.mode = WorkspaceMode::Code;
                    cx.notify();
                }
                "2" => {
                    self.mode = WorkspaceMode::RichMedia;
                    cx.notify();
                }
                "3" => {
                    self.mode = WorkspaceMode::Terminal;
                    let handle = self.term_view.read(cx).focus_handle(cx);
                    window.focus(&handle, cx);
                    cx.notify();
                }
                "q" => cx.quit(),
                _ => {}
            }
        }
    }
}

impl Render for EmakiWorkspace {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let bg = to_hsla(Rgba::new(0.047, 0.059, 0.082, 1.0));
        let bar_bg = to_hsla(Rgba::new(0.075, 0.095, 0.135, 1.0));
        let fg = to_hsla(Rgba::from_u8(216, 222, 233, 255));
        let muted = to_hsla(Rgba::from_u8(136, 148, 168, 255));
        let hop_bg = to_hsla(Rgba::from_u8(235, 203, 139, 255));
        let hop_fg = to_hsla(Rgba::from_u8(20, 24, 32, 255));

        let cur_mode = self.mode;
        let cur_lang = self.language;

        let mode_btn = |id: &'static str, label: &'static str, mode: WorkspaceMode| {
            let btn = Button::new(id).label(label).xsmall();
            let btn = if cur_mode == mode {
                btn.primary()
            } else {
                btn.ghost()
            };
            btn.on_click(cx.listener(move |this, _, window, cx| {
                this.mode = mode;
                if mode == WorkspaceMode::Terminal {
                    let handle = this.term_view.read(cx).focus_handle(cx);
                    window.focus(&handle, cx);
                }
                cx.notify();
            }))
        };

        let lang_btn = |id: &'static str, label: &'static str, lang: LanguageId| {
            let btn = Button::new(id).label(label).xsmall();
            let btn = if cur_lang == lang {
                btn.secondary()
            } else {
                btn.ghost()
            };
            btn.on_click(cx.listener(move |this, _, window, cx| {
                this.set_language(lang, window, cx);
            }))
        };

        let hop_preview: Vec<String> = self
            .hop
            .labels()
            .iter()
            .take(12)
            .map(|h| format!("{}:@{}", h.label, h.pos))
            .collect();

        div()
            .size_full()
            .flex()
            .flex_col()
            .bg(bg)
            .text_color(fg)
            .on_key_down(cx.listener(Self::on_key_down))
            .child(
                // Top toolbar (GPUI Kit Buttons)
                div()
                    .w_full()
                    .h(px(38.0))
                    .px(px(12.0))
                    .bg(bar_bg)
                    .flex()
                    .items_center()
                    .justify_between()
                    .child(
                        div()
                            .flex()
                            .items_center()
                            .gap(px(6.0))
                            .child(mode_btn(
                                "mode-code",
                                "1. Code (GPUI Kit)",
                                WorkspaceMode::Code,
                            ))
                            .child(mode_btn(
                                "mode-rich",
                                "2. Rich + Media + Canvas",
                                WorkspaceMode::RichMedia,
                            ))
                            .child(mode_btn(
                                "mode-term",
                                "3. Terminal (Vim+Hop)",
                                WorkspaceMode::Terminal,
                            )),
                    )
                    .when(self.mode == WorkspaceMode::Code, |el| {
                        el.child(
                            div()
                                .flex()
                                .items_center()
                                .gap(px(4.0))
                                .child(lang_btn("lang-rs", "Rust", LanguageId::Rust))
                                .child(lang_btn("lang-ts", "TS", LanguageId::TypeScript))
                                .child(lang_btn("lang-json", "JSON", LanguageId::Json))
                                .child(lang_btn("lang-md", "MD", LanguageId::Markdown))
                                .child(
                                    Button::new("btn-format")
                                        .label("Format")
                                        .xsmall()
                                        .primary()
                                        .on_click(cx.listener(|this, _, window, cx| {
                                            this.format_code(window, cx);
                                        })),
                                )
                                .child(
                                    Button::new("btn-hop")
                                        .label("Hop")
                                        .xsmall()
                                        .secondary()
                                        .on_click(cx.listener(|this, _, _, cx| {
                                            this.start_code_hop(cx);
                                        })),
                                ),
                        )
                    }),
            )
            .when(
                self.mode == WorkspaceMode::Code && !hop_preview.is_empty(),
                |el| {
                    el.child(
                        div()
                            .w_full()
                            .px(px(12.0))
                            .py(px(4.0))
                            .bg(to_hsla(Rgba::new(0.12, 0.15, 0.21, 1.0)))
                            .flex()
                            .items_center()
                            .gap(px(6.0))
                            .child(
                                div()
                                    .px(px(6.0))
                                    .rounded(px(3.0))
                                    .bg(hop_bg)
                                    .text_color(hop_fg)
                                    .text_size(px(11.0))
                                    .child("HOP"),
                            )
                            .children(hop_preview.into_iter().map(|s| {
                                div()
                                    .px(px(5.0))
                                    .rounded(px(3.0))
                                    .bg(bar_bg)
                                    .text_size(px(11.0))
                                    .text_color(fg)
                                    .child(s)
                            })),
                    )
                },
            )
            .child(
                // Active workspace content
                div()
                    .flex_1()
                    .w_full()
                    .overflow_hidden()
                    .child(match self.mode {
                        WorkspaceMode::Code => Editor::new(&self.code_editor)
                            .size_full()
                            .into_any_element(),
                        WorkspaceMode::RichMedia => self.rich_view.clone().into_any_element(),
                        WorkspaceMode::Terminal => self.term_view.clone().into_any_element(),
                    }),
            )
            .child(
                // Bottom status bar
                div()
                    .w_full()
                    .h(px(26.0))
                    .px(px(12.0))
                    .bg(bar_bg)
                    .flex()
                    .items_center()
                    .justify_between()
                    .text_size(px(11.0))
                    .child(
                        div()
                            .text_color(fg)
                            .child(self.status_message.clone().unwrap_or_default()),
                    )
                    .child(div().text_color(muted).child(
                        "Cmd+1/2/3: Switch Mode | Cmd+Shift+F: Format | Cmd+J: Hop | Cmd+Q: Quit",
                    )),
            )
    }
}

/// Detect language from optional file path.
pub fn language_for_path(path: Option<&PathBuf>) -> LanguageId {
    path.and_then(|p| p.file_name())
        .map(|n| LanguageId::from_filename(&n.to_string_lossy()))
        .unwrap_or(LanguageId::Rust)
}
