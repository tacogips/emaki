//! Host-composable Vim status line and bar.

use emaki_core::VimSnapshot;
use gpui::prelude::*;
use gpui::{Div, Hsla, div, hsla, px};

/// Colors used by the Vim status bar.
#[derive(Debug, Clone, Copy)]
pub struct VimStatusTheme {
    pub background: Hsla,
    pub border: Hsla,
    pub text: Hsla,
    pub badge_bg: Hsla,
    pub badge_text: Hsla,
    pub message_text: Hsla,
    pub pending_text: Hsla,
}

impl Default for VimStatusTheme {
    fn default() -> Self {
        Self {
            background: hsla(0.0, 0.0, 0.12, 1.0),
            border: hsla(0.0, 0.0, 0.28, 1.0),
            text: hsla(0.0, 0.0, 0.90, 1.0),
            badge_bg: hsla(0.0, 0.0, 0.25, 1.0),
            badge_text: hsla(0.0, 0.0, 0.95, 1.0),
            message_text: hsla(0.0, 0.0, 0.80, 1.0),
            pending_text: hsla(0.0, 0.0, 0.90, 1.0),
        }
    }
}

/// Display-ready content derived from a Vim snapshot.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VimStatusLine {
    pub left: String,
    pub message: Option<String>,
    pub pending: Option<String>,
}

/// Formats the mode or prompt and any nonempty message and pending keys.
#[must_use]
pub fn vim_status_line(snapshot: &VimSnapshot) -> VimStatusLine {
    VimStatusLine {
        left: snapshot.prompt.as_ref().map_or_else(
            || format!("-- {} --", snapshot.label),
            |(kind, text)| format!("{}{text}", kind.prefix()),
        ),
        message: snapshot.message.as_ref().filter(|s| !s.is_empty()).cloned(),
        pending: (!snapshot.pending.is_empty()).then(|| snapshot.pending.clone()),
    }
}

/// Builds a stateless, host-composable status bar.
#[must_use]
pub fn vim_status_bar(snapshot: &VimSnapshot, theme: VimStatusTheme) -> Div {
    let line = vim_status_line(snapshot);
    let left = div().flex_none().child(line.left);
    let left = if snapshot.prompt.is_some() {
        left.text_color(theme.text)
    } else {
        left.bg(theme.badge_bg)
            .text_color(theme.badge_text)
            .px(px(4.0))
    };
    div()
        .w_full()
        .flex_none()
        .flex()
        .flex_row()
        .items_center()
        .gap(px(8.0))
        .px(px(8.0))
        .py(px(3.0))
        .border_t_1()
        .border_color(theme.border)
        .bg(theme.background)
        .text_sm()
        .child(left)
        .child(
            div()
                .flex_1()
                .overflow_hidden()
                .whitespace_nowrap()
                .text_color(theme.message_text)
                .children(line.message),
        )
        .child(
            div()
                .flex_none()
                .text_color(theme.pending_text)
                .children(line.pending),
        )
}

#[cfg(test)]
mod tests {
    use super::*;
    use emaki_core::{EditorConfig, EditorEngine};

    fn engine() -> EditorEngine {
        EditorEngine::new(
            "one\ntwo",
            EditorConfig {
                vim_enabled: true,
                ..Default::default()
            },
        )
    }

    fn line(keys: &[&str]) -> VimStatusLine {
        let mut editor = engine();
        for key in keys {
            editor.handle_vim_key(key, false);
        }
        vim_status_line(&editor.vim_snapshot().unwrap())
    }

    #[test]
    fn vim_status_normal() {
        assert_eq!(
            line(&[]),
            VimStatusLine {
                left: "-- NORMAL --".into(),
                message: None,
                pending: None
            }
        );
    }
    #[test]
    fn vim_status_insert_visual_and_line() {
        assert_eq!(line(&["i"]).left, "-- INSERT --");
        assert_eq!(line(&["v"]).left, "-- VISUAL --");
        assert_eq!(line(&["V"]).left, "-- V-LINE --");
    }
    #[test]
    fn vim_status_operator_pending() {
        let status = line(&["d"]);
        assert_eq!(status.left, "-- OP-PENDING --");
        assert_eq!(status.pending.as_deref(), Some("d"));
    }
    #[test]
    fn vim_status_prompts() {
        assert_eq!(line(&[":", "w", "q"]).left, ":wq");
        assert_eq!(line(&["/", "f", "o", "o"]).left, "/foo");
    }
    #[test]
    fn vim_status_live_count_prefix() {
        let status = line(&["2", "g"]);
        assert_eq!(status.left, "-- NORMAL --");
        assert_eq!(status.pending.as_deref(), Some("2g"));
    }
    #[test]
    fn vim_status_failed_search() {
        let status = line(&["/", "z", "z", "z", "enter"]);
        assert!(
            status
                .message
                .as_deref()
                .is_some_and(|s| s.contains("Pattern not found"))
        );
    }
    #[test]
    fn vim_status_empty_fields() {
        let mut snapshot = engine().vim_snapshot().unwrap();
        snapshot.message = Some(String::new());
        snapshot.pending = String::new();
        let status = vim_status_line(&snapshot);
        assert_eq!(status.message, None);
        assert_eq!(status.pending, None);
    }
    #[test]
    fn vim_status_bar_builds() {
        let mut editor = engine();
        let _bar = vim_status_bar(&editor.vim_snapshot().unwrap(), VimStatusTheme::default());
        editor.handle_vim_key(":", false);
        let _bar = vim_status_bar(&editor.vim_snapshot().unwrap(), VimStatusTheme::default());
    }
}
