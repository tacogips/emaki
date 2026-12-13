//! Structured text and typeset images for native previews.

/// The syntax of the original UTF-8 source.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Format {
    Djot,
    Typst,
    Latex,
}

/// A styled span of text.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct InlineRun {
    pub text: String,
    pub bold: bool,
    pub italic: bool,
    pub strike: bool,
    pub code: bool,
    pub link_href: Option<String>,
}

/// Presentation hints. Image paths are unresolved, never fetched by the parser.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BlockKind {
    Heading(u8),
    Paragraph,
    Quote,
    ListItem {
        marker: String,
        depth: u16,
    },
    Code,
    Rule,
    Image {
        src: String,
    },
    Raster {
        png: Vec<u8>,
        width: u32,
        height: u32,
    },
}

/// Ordered display block with its zero-based source anchor.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Block {
    pub source_line: u32,
    pub kind: BlockKind,
    pub runs: Vec<InlineRun>,
}

impl Block {
    /// Plain text, or alternate text for media.
    #[must_use]
    pub fn text(&self) -> String {
        self.runs.iter().map(|r| r.text.as_str()).collect()
    }
}

mod djot;
mod typeset;

impl Block {
    fn plain(source_line: u32, kind: BlockKind, text: &str) -> Self {
        Self {
            source_line,
            kind,
            runs: vec![InlineRun {
                text: text.into(),
                ..Default::default()
            }],
        }
    }
}

/// Retrieve image references without typesetting. The caller controls resolution.
#[must_use]
pub fn image_targets(format: Format, source: &str) -> Vec<String> {
    if format != Format::Djot {
        return Vec::new();
    }
    djot::image_targets(source)
}

/// Preview without resolving external documents or fetching packages. Equations become images.
#[must_use]
pub fn parse(format: Format, source: &str) -> Vec<Block> {
    preview(format, source, None)
}

/// Customize inline LaTeX presentation for a text-only paragraph renderer.
#[must_use]
pub fn parse_with_inline_math(
    format: Format,
    source: &str,
    math: impl Fn(&str) -> String,
) -> Vec<Block> {
    preview(format, source, Some(&math))
}

type MathRenderer<'a> = Option<&'a dyn Fn(&str) -> String>;

fn preview(format: Format, source: &str, math: MathRenderer<'_>) -> Vec<Block> {
    if source.trim().is_empty() {
        return Vec::new();
    }
    match format {
        Format::Djot => djot::parse(source, math),
        Format::Typst => typeset::render(typeset::Syntax::Typst, source, 0),
        Format::Latex => typeset::render(typeset::Syntax::Latex, source, 0),
    }
}
#[cfg(test)]
mod tests;
