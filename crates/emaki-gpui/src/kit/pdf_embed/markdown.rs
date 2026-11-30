//! Convert whole-line PDF directives into rich document anchors.

use emaki_core::{
    doc::Document,
    highlight::LanguageId,
    rich::{ElementDisplay, ElementMetrics, MediaKind, RichStore},
};

use crate::kit::document_view::DocumentSource;

/// Preserve ordinary Markdown and turn PDF directives outside fences into block elements.
pub fn markdown_document(markdown: &str) -> DocumentSource {
    let mut text = String::new();
    let mut anchors = Vec::new();
    let mut in_fence = false;
    for line in markdown.split_inclusive('\n') {
        let (content, ending) = if let Some(content) = line.strip_suffix("\r\n") {
            (content, "\r\n")
        } else if let Some(content) = line.strip_suffix('\n') {
            (content, "\n")
        } else {
            (line, "")
        };
        if content.trim_start().starts_with("```") {
            in_fence = !in_fence;
            text.push_str(content);
        } else if !in_fence {
            let target = content
                .trim()
                .strip_prefix("![[")
                .and_then(|s| s.strip_suffix("]]"));
            if let Some(target) = target.filter(|s| {
                s.split('#')
                    .next()
                    .unwrap_or_default()
                    .to_ascii_lowercase()
                    .contains(".pdf")
            }) {
                let page = target
                    .split_once('#')
                    .is_some_and(|(_, fragment)| fragment.starts_with("page="));
                anchors.push((text.len(), target.to_owned(), page));
            } else {
                text.push_str(content);
            }
        } else {
            text.push_str(content);
        }
        text.push_str(ending);
    }
    if anchors.is_empty() {
        return DocumentSource::Text {
            text: markdown.to_owned(),
            language: LanguageId::Markdown,
        };
    }
    let mut doc = Document::new(&text);
    let mut store = RichStore::new();
    for (index, (pos, payload, page)) in anchors.into_iter().enumerate() {
        let (kind, height) = if page {
            ("pdf-page", 420.0)
        } else {
            ("pdf-book", 480.0)
        };
        store.insert_element(
            &mut doc,
            pos + index * '\u{fffc}'.len_utf8(),
            ElementDisplay::Block,
            MediaKind::Custom {
                kind: kind.into(),
                payload,
            },
            ElementMetrics::clamped(600.0, height, height),
        );
    }
    DocumentSource::Rich {
        text: doc.as_str().to_owned(),
        store,
        canvases: vec![],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn markdown_preserves_fenced_and_plain_text() {
        for input in ["plain 日本語\n", "```md\n![[x.pdf]]\n```\n"] {
            let DocumentSource::Text { text, language } = markdown_document(input) else {
                panic!("expected text")
            };
            assert_eq!(text, input);
            assert_eq!(language, LanguageId::Markdown);
        }
    }

    #[test]
    fn markdown_converts_only_outside_fences_and_preserves_offsets() {
        let input = "日本語\r\n```\r\n![[ignored.pdf]]\r\n```\r\n ![[X.PDF#page=2]] \r\n![[x.pdf]]";
        let DocumentSource::Rich {
            text,
            store,
            canvases,
        } = markdown_document(input)
        else {
            panic!("expected rich")
        };
        assert_eq!(
            text,
            "日本語\r\n```\r\n![[ignored.pdf]]\r\n```\r\n\u{fffc}\r\n\u{fffc}"
        );
        assert!(canvases.is_empty());
        let elements = store.elements();
        assert_eq!(elements.len(), 2);
        for element in elements {
            assert!(text[element.pos..].starts_with('\u{fffc}'));
        }
        assert_eq!(
            elements[0].media,
            MediaKind::Custom {
                kind: "pdf-page".into(),
                payload: "X.PDF#page=2".into()
            }
        );
        assert_eq!(elements[0].metrics.height, 420.0);
        assert_eq!(
            elements[1].media,
            MediaKind::Custom {
                kind: "pdf-book".into(),
                payload: "x.pdf".into()
            }
        );
        assert_eq!(elements[1].metrics.height, 480.0);
    }
}
