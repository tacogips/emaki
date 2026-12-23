//! Test-only reference generator. `djot.rs` is the unmodified pinned module.
//! This file supplies only the parent types it imports, a recording stand-in
//! for the external typeset compiler and the record printer.
//!
//! Usage: emaki-djot-reference CASES
//! CASES lines are `case <id> <cb|nocb> <hex source>`.

use std::cell::RefCell;

mod djot;

#[derive(Clone, Default, PartialEq)]
pub struct InlineRun {
    pub text: String,
    pub bold: bool,
    pub italic: bool,
    pub strike: bool,
    pub code: bool,
    pub link_href: Option<String>,
}

pub enum BlockKind {
    Paragraph,
    Heading(u8),
    Quote,
    ListItem { marker: String, depth: u16 },
    Code,
    Rule,
    Image { src: String },
    Typeset,
}

pub struct Block {
    pub source_line: u32,
    pub kind: BlockKind,
    pub runs: Vec<InlineRun>,
}

impl Block {
    pub fn plain(line: u32, kind: BlockKind, text: &str) -> Block {
        let mut runs = Vec::new();
        if !text.is_empty() {
            runs.push(InlineRun {
                text: text.into(),
                ..InlineRun::default()
            });
        }
        Block {
            source_line: line,
            kind,
            runs,
        }
    }
}

pub type MathRenderer<'a> = Option<&'a dyn Fn(&str) -> String>;

thread_local! {
    static CALLS: RefCell<Vec<(&'static str, u32, String)>> = const { RefCell::new(Vec::new()) };
}

mod typeset {
    use super::{Block, BlockKind, CALLS};

    pub enum Syntax {
        TypstFragment,
        TypstMath,
        Latex,
        LatexMath,
    }

    pub fn render(syntax: Syntax, text: &str, line: u32) -> Vec<Block> {
        let name = match syntax {
            Syntax::TypstFragment => "typst_fragment",
            Syntax::TypstMath => "typst_math",
            Syntax::Latex => "latex",
            Syntax::LatexMath => "latex_math",
        };
        CALLS.with(|calls| calls.borrow_mut().push((name, line, text.into())));
        vec![Block {
            source_line: line,
            kind: BlockKind::Typeset,
            runs: Vec::new(),
        }]
    }
}

fn hex(s: &str) -> String {
    if s.is_empty() {
        return "-".into();
    }
    s.bytes().map(|b| format!("{b:02x}")).collect()
}

fn unhex(s: &str) -> String {
    if s == "-" {
        return String::new();
    }
    let bytes = (0..s.len() / 2)
        .map(|i| u8::from_str_radix(&s[2 * i..2 * i + 2], 16).expect("hex"))
        .collect();
    String::from_utf8(bytes).expect("utf-8")
}

fn same_attributes(a: &InlineRun, b: &InlineRun) -> bool {
    a.bold == b.bold
        && a.italic == b.italic
        && a.strike == b.strike
        && a.code == b.code
        && a.link_href == b.link_href
}

fn print_block(i: usize, block: &Block) {
    let p = format!("block.{i}");
    let name = match &block.kind {
        BlockKind::Paragraph => "paragraph",
        BlockKind::Heading(_) => "heading",
        BlockKind::Quote => "quote",
        BlockKind::ListItem { .. } => "list",
        BlockKind::Code => "code",
        BlockKind::Rule => "rule",
        BlockKind::Image { .. } => "image",
        BlockKind::Typeset => "typeset",
    };
    println!("{p}.kind {name}");
    println!("{p}.line {}", block.source_line);
    match &block.kind {
        BlockKind::Heading(level) => println!("{p}.level {level}"),
        BlockKind::ListItem { marker, depth } => {
            println!("{p}.marker {}", hex(marker));
            println!("{p}.depth {depth}");
        }
        BlockKind::Image { src } => println!("{p}.src {}", hex(src)),
        BlockKind::Typeset => return,
        _ => {}
    }
    let mut merged: Vec<InlineRun> = Vec::new();
    for run in &block.runs {
        if run.text.is_empty() {
            continue;
        }
        match merged.last_mut() {
            Some(last) if same_attributes(last, run) => last.text.push_str(&run.text),
            _ => merged.push(run.clone()),
        }
    }
    let text: String = merged.iter().map(|r| r.text.as_str()).collect();
    println!("{p}.text {}", hex(&text));
    println!("{p}.runs {}", merged.len());
    let mut at = 0;
    for (k, run) in merged.iter().enumerate() {
        let mut style = String::new();
        for (on, letter) in [
            (run.bold, 'b'),
            (run.italic, 'i'),
            (run.strike, 's'),
            (run.code, 'c'),
        ] {
            if on {
                style.push(letter);
            }
        }
        if style.is_empty() {
            style.push('-');
        }
        let href = match &run.link_href {
            Some(h) if h.is_empty() => "+".into(),
            Some(h) => format!("+{}", hex(h)),
            None => "-".into(),
        };
        println!("{p}.run.{k}.span {}..{}", at, at + run.text.len());
        println!("{p}.run.{k}.style {style}");
        println!("{p}.run.{k}.href {href}");
        at += run.text.len();
    }
}

fn main() {
    let path = std::env::args().nth(1).expect("usage: CASES");
    let cases = std::fs::read_to_string(path).expect("cases");
    for line in cases.lines() {
        let fields: Vec<&str> = line.split(' ').collect();
        let [_, id, mode, encoded] = fields[..] else {
            panic!("malformed case line");
        };
        let source = unhex(encoded);
        CALLS.with(|calls| calls.borrow_mut().clear());
        let math: RefCell<Vec<String>> = RefCell::new(Vec::new());
        let callback = |body: &str| {
            let mut seen = math.borrow_mut();
            let token = format!("\u{e000}{}\u{e001}", seen.len());
            assert!(!source.contains(&token), "token collides with the input");
            seen.push(body.into());
            token
        };
        let renderer: MathRenderer<'_> = if mode == "cb" { Some(&callback) } else { None };
        let blocks = djot::parse(&source, renderer);
        println!("case {id}");
        println!("source {encoded}");
        println!("blocks {}", blocks.len());
        for (i, block) in blocks.iter().enumerate() {
            print_block(i, block);
        }
        let targets = djot::image_targets(&source);
        println!("targets {}", targets.len());
        for (i, target) in targets.iter().enumerate() {
            println!("target.{i} {}", hex(target));
        }
        let seen = math.borrow();
        println!("math {}", seen.len());
        for (i, body) in seen.iter().enumerate() {
            println!("math.{i} {}", hex(body));
        }
        CALLS.with(|calls| {
            let calls = calls.borrow();
            println!("calls {}", calls.len());
            for (i, (syntax, line, body)) in calls.iter().enumerate() {
                println!("call.{i}.syntax {syntax}");
                println!("call.{i}.line {line}");
                println!("call.{i}.body {}", hex(body));
            }
        });
        println!("end");
    }
}
