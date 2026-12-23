//! Map Djot events to native blocks. Only explicit typesetting containers
//! interpret their contents as another language.
use super::{
    Block, BlockKind, InlineRun, MathRenderer,
    typeset::{self, Syntax},
};
use jotdown::{Container as C, Event as E, ListKind, Parser};
use std::ops::Range;

struct Builder {
    blocks: Vec<Block>,
    kind: BlockKind,
    line: u32,
    runs: Vec<InlineRun>,
    style: InlineRun,
    styles: Vec<InlineRun>,
    typesets: usize,
}

impl Builder {
    fn flush(&mut self) {
        if !self.runs.is_empty() || matches!(self.kind, BlockKind::Image { .. }) {
            self.blocks.push(Block {
                source_line: self.line,
                kind: std::mem::replace(&mut self.kind, BlockKind::Paragraph),
                runs: std::mem::take(&mut self.runs),
            });
        }
    }
    fn begin(&mut self, kind: BlockKind, line: u32) {
        self.flush();
        self.kind = kind;
        self.line = line;
    }
    fn push(&mut self, text: &str) {
        if !text.is_empty() {
            self.runs.push(InlineRun {
                text: text.into(),
                ..self.style.clone()
            });
        }
    }
    fn render(&mut self, syntax: Syntax, text: &str, line: u32) {
        self.flush();
        self.typesets += 1;
        if self.typesets <= 64 {
            self.blocks.extend(typeset::render(syntax, text, line));
        } else {
            self.blocks.push(Block::plain(line, BlockKind::Code, text));
        }
    }
}

fn language(name: &str) -> Option<Syntax> {
    match name {
        "typst" | "typ" => Some(Syntax::TypstFragment),
        "typst-math" => Some(Syntax::TypstMath),
        "latex" | "tex" => Some(Syntax::Latex),
        "latex-math" => Some(Syntax::LatexMath),
        _ => None,
    }
}

fn consume<'s>(events: &mut impl Iterator<Item = (E<'s>, Range<usize>)>) -> Option<Range<usize>> {
    let mut depth = 0usize;
    for (event, range) in events {
        match event {
            E::Start(..) => depth += 1,
            E::End(_) if depth == 0 => return Some(range),
            E::End(_) => depth -= 1,
            _ => {}
        }
    }
    None
}

// A typeset div is opaque. An image-shaped string inside it must never
// request sidecar import by the host.
pub(super) fn image_targets(source: &str) -> Vec<String> {
    let mut targets = Vec::new();
    let mut events = Parser::new(source).into_offset_iter();
    while let Some((event, _)) = events.next() {
        match event {
            E::Start(C::Div { class }, _) if language(&class).is_some() => {
                consume(&mut events);
            }
            E::Start(C::Image(path, _), _) => targets.push(path.into_owned()),
            _ => {}
        }
    }
    targets
}

pub(super) fn parse(source: &str, math: MathRenderer<'_>) -> Vec<Block> {
    let mut out = Builder {
        blocks: vec![],
        kind: BlockKind::Paragraph,
        line: 0,
        runs: vec![],
        style: InlineRun::default(),
        styles: vec![],
        typesets: 0,
    };
    let mut quotes = 0usize;
    let mut lists = Vec::new();
    let mut next_item = None;
    let mut events = Parser::new(source).into_offset_iter();
    let breaks: Vec<_> = source.match_indices('\n').map(|(pos, _)| pos).collect();
    while let Some((event, range)) = events.next() {
        let line = breaks.partition_point(|&i| i < range.start) as u32;
        match event {
            E::Start(C::Heading { level, .. }, _) => {
                out.begin(BlockKind::Heading(level.min(6) as u8), line)
            }
            E::Start(C::Paragraph | C::Caption | C::DescriptionTerm, _) => {
                let kind = next_item.take().unwrap_or(if quotes > 0 {
                    BlockKind::Quote
                } else {
                    BlockKind::Paragraph
                });
                out.begin(kind, line);
            }
            E::Start(C::Blockquote, _) => quotes += 1,
            E::End(C::Blockquote) => quotes = quotes.saturating_sub(1),
            E::Start(C::List { kind, .. }, _) => lists.push(match kind {
                ListKind::Ordered { start, .. } => Some(start),
                _ => None,
            }),
            E::End(C::List { .. }) => {
                lists.pop();
            }
            E::Start(item @ (C::ListItem | C::TaskListItem { .. }), _) => {
                let marker = match item {
                    C::TaskListItem { checked } => if checked { "[x]" } else { "[ ]" }.into(),
                    _ => {
                        if let Some(Some(number)) = lists.last_mut() {
                            let marker = format!("{number}.");
                            *number = number.saturating_add(1);
                            marker
                        } else {
                            "•".into()
                        }
                    }
                };
                next_item = Some(BlockKind::ListItem {
                    marker,
                    depth: lists.len().saturating_sub(1) as u16,
                });
            }
            E::End(C::ListItem | C::TaskListItem { .. }) => next_item = None,
            E::Start(C::TableRow { .. }, _) => out.begin(BlockKind::Paragraph, line),
            E::Start(C::TableCell { head, .. }, _) => {
                if !out.runs.is_empty() {
                    out.push("  |  ");
                }
                out.styles.push(out.style.clone());
                out.style.bold = head;
            }
            E::Start(C::LinkDefinition { .. }, _) => {
                consume(&mut events);
            }
            E::Start(C::Image(src, _), _) => {
                out.begin(
                    BlockKind::Image {
                        src: src.into_owned(),
                    },
                    line,
                );
            }
            E::Start(C::Math { display }, _) => {
                let Some(end) = consume(&mut events) else {
                    continue;
                };
                let body = &source[range.end..end.start];
                if !display && let Some(callback) = math {
                    out.push(&callback(body));
                } else {
                    out.render(Syntax::LatexMath, body, line);
                }
            }
            E::Start(C::Div { class: name } | C::CodeBlock { language: name }, _)
                if language(&name).is_some() =>
            {
                let end = consume(&mut events).unwrap_or(source.len()..source.len());
                if end.is_empty() {
                    out.flush();
                    out.blocks.push(Block::plain(
                        line,
                        BlockKind::Code,
                        &source[range.start..end.start],
                    ));
                } else if let Some(syntax) = language(&name) {
                    out.render(syntax, &source[range.end..end.start], line);
                }
            }
            E::Start(C::CodeBlock { .. } | C::RawBlock { .. }, _) => {
                out.begin(BlockKind::Code, line)
            }
            E::Start(
                style @ (C::Strong | C::Emphasis | C::Delete | C::Verbatim | C::Link(..)),
                _,
            ) => {
                out.styles.push(out.style.clone());
                match style {
                    C::Strong => out.style.bold = true,
                    C::Emphasis => out.style.italic = true,
                    C::Delete => out.style.strike = true,
                    C::Verbatim => out.style.code = true,
                    C::Link(href, _) => out.style.link_href = Some(href.into_owned()),
                    _ => {}
                }
            }
            E::End(
                C::Strong
                | C::Emphasis
                | C::Delete
                | C::Verbatim
                | C::Link(..)
                | C::TableCell { .. },
            ) => out.style = out.styles.pop().unwrap_or_default(),
            E::End(
                C::Paragraph
                | C::Heading { .. }
                | C::CodeBlock { .. }
                | C::RawBlock { .. }
                | C::Image(..)
                | C::TableRow { .. }
                | C::Caption
                | C::DescriptionTerm,
            ) => out.flush(),
            E::Str(s) => out.push(&s),
            E::FootnoteReference(label) => out.push(&format!("[{label}]")),
            E::Symbol(s) => out.push(&format!(":{s}:")),
            E::ThematicBreak(_) => {
                out.flush();
                out.blocks.push(Block::plain(line, BlockKind::Rule, ""));
            }
            E::Softbreak => out.push(" "),
            E::Hardbreak => out.push("\n"),
            E::NonBreakingSpace => out.push("\u{a0}"),
            E::Ellipsis => out.push("…"),
            E::LeftSingleQuote => out.push("‘"),
            E::RightSingleQuote => out.push("’"),
            E::LeftDoubleQuote => out.push("“"),
            E::RightDoubleQuote => out.push("”"),
            E::EnDash => out.push("–"),
            E::EmDash => out.push("—"),
            _ => {}
        }
    }
    out.flush();
    out.blocks
}
