use super::{LineToken, TokenizerState};

pub(super) fn tokenize_markdown_line(
    text: &str,
    state: &TokenizerState,
) -> (Vec<LineToken>, TokenizerState) {
    let mut in_fence = match state {
        TokenizerState::MarkdownFence { in_fence } => *in_fence,
        _ => false,
    };
    let trimmed = text.trim_start();
    if trimmed.starts_with("```") {
        in_fence = !in_fence;
        return (
            vec![LineToken {
                from: 0,
                to: text.len(),
                tag: "meta",
            }],
            TokenizerState::MarkdownFence { in_fence },
        );
    }
    if in_fence {
        return (
            vec![LineToken {
                from: 0,
                to: text.len(),
                tag: "string",
            }],
            TokenizerState::MarkdownFence { in_fence },
        );
    }
    if trimmed.starts_with('#') {
        return (
            vec![LineToken {
                from: 0,
                to: text.len(),
                tag: "heading",
            }],
            TokenizerState::MarkdownFence { in_fence: false },
        );
    }
    if trimmed.starts_with('>') {
        return (
            vec![LineToken {
                from: 0,
                to: text.len(),
                tag: "comment",
            }],
            TokenizerState::MarkdownFence { in_fence: false },
        );
    }
    (
        Vec::new(),
        TokenizerState::MarkdownFence { in_fence: false },
    )
}
