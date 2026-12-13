//! Compile a bounded declarative subset of Typst with bundled fonts. All
//! sources (including MiTeX translations) pass through the same syntax gate.

use super::{Block, BlockKind};
use std::collections::VecDeque;
use std::sync::{LazyLock, Mutex};
use typst::diag::{FileError, FileResult};
use typst::foundations::{Bytes, Datetime, Duration};
use typst::syntax::{FileId, Source, SyntaxKind as K, SyntaxNode};
use typst::text::{Font, FontBook};
use typst::utils::LazyHash;
use typst::{Library, LibraryExt, World};

#[derive(Clone, Copy, PartialEq, Eq)]
pub(super) enum Syntax {
    Typst,
    TypstFragment,
    TypstMath,
    Latex,
    LatexMath,
}

static FONTS: LazyLock<Vec<Font>> = LazyLock::new(|| {
    let fonts = typst_assets::fonts().flat_map(|bytes| Font::iter(Bytes::new(bytes)));
    // Typst's embedded fonts lack CJK glyphs. The path is fixed by the
    // platform and never influenced by a document or its assets.
    #[cfg(target_os = "macos")]
    let fonts = fonts.chain(
        std::fs::read("/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc")
            .into_iter()
            .flat_map(|font| Font::iter(Bytes::new(font))),
    );
    fonts.collect()
});

struct Preview(Source);
impl World for Preview {
    fn library(&self) -> &LazyHash<Library> {
        static LIBRARY: LazyLock<LazyHash<Library>> =
            LazyLock::new(|| LazyHash::new(Library::default()));
        &LIBRARY
    }
    fn book(&self) -> &LazyHash<FontBook> {
        static BOOK: LazyLock<LazyHash<FontBook>> =
            LazyLock::new(|| LazyHash::new(FontBook::from_fonts(FONTS.iter())));
        &BOOK
    }
    fn main(&self) -> FileId {
        self.0.id()
    }
    fn source(&self, id: FileId) -> FileResult<Source> {
        if id == self.main() {
            Ok(self.0.clone())
        } else {
            Err(FileError::AccessDenied)
        }
    }
    fn file(&self, _: FileId) -> FileResult<Bytes> {
        Err(FileError::AccessDenied)
    }
    fn font(&self, index: usize) -> Option<Font> {
        FONTS.get(index).cloned()
    }
    fn today(&self, _: Option<Duration>) -> Option<Datetime> {
        None
    }
}

// No loops, dynamic evaluation, imports, external assets or unbounded
// repetition. Only layout functions may be called from code.
fn allowed(node: &SyntaxNode, depth: usize) -> bool {
    if depth > 64 {
        return false;
    }
    match node.kind() {
        K::Error
        | K::WhileLoop
        | K::ForLoop
        | K::Closure
        | K::LetBinding
        | K::ModuleImport
        | K::ModuleInclude
        | K::ShowRule
        | K::Contextual
        | K::Binary
        | K::Spread
        | K::CodeBlock => return false,
        K::FuncCall | K::SetRule => {
            let Some(target) = node
                .children()
                .find(|n| !matches!(n.kind(), K::Space | K::Set))
            else {
                return false;
            };
            if !matches!(
                target.full_text().as_str(),
                "page"
                    | "text"
                    | "par"
                    | "heading"
                    | "strong"
                    | "emph"
                    | "align"
                    | "block"
                    | "box"
                    | "rect"
                    | "square"
                    | "circle"
                    | "ellipse"
                    | "line"
                    | "polygon"
                    | "path"
                    | "move"
                    | "rotate"
                    | "grid"
                    | "grid.cell"
                    | "table"
                    | "table.cell"
                    | "table.header"
                    | "columns"
                    | "stack"
                    | "figure"
                    | "list"
                    | "enum"
                    | "terms"
                    | "place"
                    | "math.equation"
                    | "math"
                    | "rgb"
                    | "luma"
                    | "h"
                    | "v"
                    | "linebreak"
                    | "pagebreak"
                    | "raw"
                    | "underline"
                    | "strike"
                    | "super"
                    | "sub"
                    | "smallcaps"
                    | "link"
                    | "quote"
            ) {
                return false;
            }
        }
        K::Int | K::Float | K::Numeric => {
            let value = node
                .leaf_text()
                .trim_end_matches(|c: char| c.is_ascii_alphabetic() || c == '%');
            if !value.parse::<f64>().is_ok_and(|n| n.abs() <= 4096.) {
                return false;
            }
        }
        _ => {}
    }
    node.children().all(|n| allowed(n, depth + 1))
}

fn translate(syntax: Syntax, source: &str) -> Option<String> {
    match syntax {
        Syntax::Typst | Syntax::TypstFragment => Some(source.into()),
        Syntax::TypstMath => Some(format!("$ {source} $")),
        Syntax::LatexMath => Some(format!(
            "$ {} $",
            mitex::convert_math_no_macro(source, None).ok()?
        )),
        Syntax::Latex => {
            let body = if let Some((_, rest)) = source.split_once(r"\begin{document}") {
                rest.split_once(r"\end{document}")?.0
            } else {
                source
            };
            // Reject macro definitions and file commands before MiTeX sees them.
            if body.split('\\').skip(1).any(|part| {
                let cmd = part
                    .split(|c: char| !c.is_ascii_alphabetic())
                    .next()
                    .unwrap_or("");
                cmd.ends_with("command")
                    || cmd.ends_with("Command")
                    || cmd.ends_with("environment")
                    || cmd.starts_with("Declare")
                    || cmd.starts_with("AtBegin")
                    || cmd.starts_with("AtEnd")
                    || matches!(
                        cmd,
                        "def"
                            | "gdef"
                            | "input"
                            | "include"
                            | "includegraphics"
                            | "write"
                            | "usepackage"
                    )
            }) {
                return None;
            }
            if !body.contains(['$', '\n'])
                && !body.contains(r"\[")
                && !body.contains(r"\(")
                && (body.contains(['^', '_'])
                    || [
                        r"\frac", r"\sqrt", r"\sum", r"\int", r"\alpha", r"\beta", r"\pi",
                    ]
                    .iter()
                    .any(|c| body.contains(c)))
            {
                return translate(Syntax::LatexMath, body);
            }
            let normalized = body
                .replace(r"\begin{equation}", r"\[")
                .replace(r"\end{equation}", r"\]")
                .replace(r"\begin{equation*}", r"\[")
                .replace(r"\end{equation*}", r"\]");
            mitex::convert_text(&normalized, None).ok()
        }
    }
}

fn compile(syntax: Syntax, source: &str) -> Option<Vec<BlockKind>> {
    // Bound input complexity before entering the recursive parsers.
    let mut depth = 0usize;
    for c in source.chars() {
        match c {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth = depth.saturating_sub(1),
            _ => {}
        }
        if depth > 64 {
            return None;
        }
    }
    let markup = translate(syntax, source)?;
    let height = if markup.len() > 3000 || markup.lines().count() > 60 {
        "720pt"
    } else {
        "auto"
    };
    // Crop absolute-size drawings to their content. Relative drawings need
    // a concrete page width, as do full documents with wrapping paragraphs.
    let drawing = syntax == Syntax::TypstFragment
        && !markup.contains('%')
        && [
            "#rect(",
            "#square(",
            "#circle(",
            "#ellipse(",
            "#line(",
            "#polygon(",
        ]
        .iter()
        .any(|prefix| markup.starts_with(prefix));
    let width = if drawing || (markup.starts_with("$ ") && markup.ends_with(" $")) {
        "auto"
    } else {
        "480pt"
    };
    let start = format!(
        "#set page(width: {width}, height: {height}, margin: 14pt)\n#set text(size: 14pt)\n"
    );
    let world = Preview(Source::detached(format!("{start}{markup}")));
    if !allowed(world.0.root(), 0) {
        return None;
    }
    let output = typst::compile::<typst_layout::PagedDocument>(&world);
    typst::comemo::evict(4);
    let doc = output.output.ok()?;
    let mut pixels = 0.;
    let mut pages = Vec::new();
    for page in doc.pages() {
        let size = page.frame.size();
        let (w, h) = (size.x.to_pt(), size.y.to_pt());
        pixels += 4. * w * h;
        if !(0.0..=4096.).contains(&w)
            || !(0.0..=4096.).contains(&h)
            || pixels > 16_000_000.
            || pages.len() >= 32
        {
            return None;
        }
        let image = typst_render::render(page, &Default::default());
        pages.push(BlockKind::Raster {
            png: image.encode_png().ok()?,
            width: image.width(),
            height: image.height(),
        });
    }
    (!pages.is_empty()).then_some(pages)
}

struct Entry {
    syntax: Syntax,
    source: String,
    pages: Option<Vec<BlockKind>>,
}

fn cached(syntax: Syntax, source: &str) -> Option<Vec<BlockKind>> {
    static CACHE: Mutex<VecDeque<Entry>> = Mutex::new(VecDeque::new());
    let mut cache = CACHE.lock().ok()?;
    if let Some(hit) = cache
        .iter()
        .find(|e| e.syntax == syntax && e.source == source)
    {
        return hit.pages.clone();
    }
    // Larger than a typical UI-thread stack, especially in debug builds.
    let pages = std::thread::scope(|scope| {
        std::thread::Builder::new()
            .stack_size(16 * 1024 * 1024)
            .spawn_scoped(scope, || compile(syntax, source))
            .ok()?
            .join()
            .ok()?
    });
    let bytes = |pages: &Option<Vec<BlockKind>>| {
        pages
            .iter()
            .flatten()
            .map(|page| match page {
                BlockKind::Raster { png, .. } => png.len(),
                _ => 0,
            })
            .sum::<usize>()
    };
    let incoming = bytes(&pages);
    if incoming > 8 * 1024 * 1024 {
        return pages;
    }
    let mut total = incoming + cache.iter().map(|entry| bytes(&entry.pages)).sum::<usize>();
    while cache.len() >= 32 || total > 16 * 1024 * 1024 {
        total -= bytes(&cache.pop_front()?.pages);
    }
    cache.push_back(Entry {
        syntax,
        source: source.into(),
        pages: pages.clone(),
    });
    pages
}

pub(super) fn render(syntax: Syntax, source: &str, line: u32) -> Vec<Block> {
    let source = source.trim();
    if source.len() <= 64 * 1024
        && let Some(pages) = cached(syntax, source)
    {
        return pages
            .into_iter()
            .enumerate()
            .map(|(i, kind)| Block::plain(line, kind, if i == 0 { source } else { "" }))
            .collect();
    }
    vec![Block::plain(line, BlockKind::Code, source)]
}
