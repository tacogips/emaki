//! Incremental line-based syntax highlighter and built-in zero-dependency tokenizers.
//! Ported from `proofs/Emaki/Highlight.lean`, `src/language/incremental.ts`, and `src/language/json-tokenizer.ts`.

use std::collections::{BTreeMap, HashMap};

use crate::doc::Document;

/// A token within a single line (`[from, to)` byte offsets relative to line start).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LineToken {
    pub from: usize,
    pub to: usize,
    pub tag: &'static str,
}

/// A token with document-absolute byte offsets.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TokenSpan {
    pub from: usize,
    pub to: usize,
    pub tag: &'static str,
}

/// Built-in language IDs supported by `emaki-core`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum LanguageId {
    PlainText,
    Json,
    Rust,
    Markdown,
    TypeScript,
}

impl LanguageId {
    pub const fn name(self) -> &'static str {
        match self {
            Self::PlainText => "plaintext",
            Self::Json => "json",
            Self::Rust => "rust",
            Self::Markdown => "markdown",
            Self::TypeScript => "typescript",
        }
    }

    /// Resolve language from filename or extension (case-insensitive, `README.md` §Selecting a language).
    pub fn from_filename(filename: &str) -> Self {
        let lower = filename.to_ascii_lowercase();
        if lower.ends_with(".json") || lower.ends_with(".jsonc") {
            Self::Json
        } else if lower.ends_with(".rs") {
            Self::Rust
        } else if lower.ends_with(".md")
            || lower.ends_with(".markdown")
            || lower.ends_with(".mdown")
        {
            Self::Markdown
        } else if lower.ends_with(".ts")
            || lower.ends_with(".tsx")
            || lower.ends_with(".js")
            || lower.ends_with(".jsx")
            || lower.ends_with(".mjs")
            || lower.ends_with(".cjs")
        {
            Self::TypeScript
        } else {
            Self::PlainText
        }
    }
}

/// Tokenizer state carried across line boundaries.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum TokenizerState {
    Plain,
    Json { stack: String, expect_key: bool },
    BlockComment { depth: u32 },
    MarkdownFence { in_fence: bool },
}

/// Tokenize a single line for `lang`, returning `(tokens, next_state)`.
pub fn tokenize_line(
    lang: LanguageId,
    text: &str,
    state: &TokenizerState,
) -> (Vec<LineToken>, TokenizerState) {
    match lang {
        LanguageId::PlainText => (Vec::new(), TokenizerState::Plain),
        LanguageId::Json => tokenize_json_line(text, state),
        LanguageId::Rust => tokenize_rust_line(text, state),
        LanguageId::Markdown => tokenize_markdown_line(text, state),
        LanguageId::TypeScript => tokenize_ts_line(text, state),
    }
}

pub fn start_state(lang: LanguageId) -> TokenizerState {
    match lang {
        LanguageId::PlainText => TokenizerState::Plain,
        LanguageId::Json => TokenizerState::Json {
            stack: String::new(),
            expect_key: false,
        },
        LanguageId::Rust | LanguageId::TypeScript => TokenizerState::BlockComment { depth: 0 },
        LanguageId::Markdown => TokenizerState::MarkdownFence { in_fence: false },
    }
}

/// Checkpoint-based incremental highlighter (`src/language/incremental.ts`, `Emaki/Highlight.lean`).
#[derive(Debug, Clone)]
pub struct IncrementalHighlighter {
    lang: LanguageId,
    checkpoint_every: usize,
    max_lines_per_frame: usize,
    checkpoints: BTreeMap<usize, TokenizerState>,
    stale: BTreeMap<usize, TokenizerState>,
    cache: HashMap<(String, TokenizerState), (Vec<LineToken>, TokenizerState)>,
    cache_capacity: usize,
    cursor: usize,
    cursor_state: TokenizerState,
    changed_through: usize,
    furthest: usize,
    pub approximate: bool,
    pub lines_tokenized: u64,
    pub cache_hits: u64,
}

impl IncrementalHighlighter {
    pub fn new(lang: LanguageId) -> Self {
        let initial = start_state(lang);
        let mut checkpoints = BTreeMap::new();
        checkpoints.insert(0, initial.clone());
        Self {
            lang,
            checkpoint_every: 32,
            max_lines_per_frame: 2000,
            checkpoints,
            stale: BTreeMap::new(),
            cache: HashMap::new(),
            cache_capacity: 4096,
            cursor: 0,
            cursor_state: initial,
            changed_through: 0,
            furthest: 0,
            approximate: false,
            lines_tokenized: 0,
            cache_hits: 0,
        }
    }

    pub fn language(&self) -> LanguageId {
        self.lang
    }

    pub fn set_language(&mut self, lang: LanguageId) {
        self.lang = lang;
        self.reset();
    }

    pub fn reset(&mut self) {
        self.checkpoints.clear();
        self.stale.clear();
        self.cache.clear();
        self.cursor = 0;
        self.cursor_state = start_state(self.lang);
        self.checkpoints.insert(0, self.cursor_state.clone());
        self.changed_through = 0;
        self.furthest = 0;
        self.approximate = false;
    }

    /// Invalidate checkpoints strictly after `first_changed_line` (`Emaki.Highlight.invalidateFrom`).
    pub fn invalidate_from(
        &mut self,
        first_changed_line: usize,
        last_new_line: usize,
        line_delta: isize,
    ) {
        let old = std::mem::take(&mut self.checkpoints);
        self.stale.clear();
        for (line, st) in old {
            if line <= first_changed_line {
                self.checkpoints.insert(line, st);
            } else if line_delta == 0 {
                self.stale.insert(line, st);
            } else if (line as isize + line_delta) > last_new_line as isize
                && line_delta % (self.checkpoint_every as isize) == 0
            {
                let shifted = (line as isize + line_delta) as usize;
                self.stale.insert(shifted, st);
            }
        }
        self.changed_through = last_new_line;
        let start = (first_changed_line / self.checkpoint_every) * self.checkpoint_every;
        if let Some(st) = self.checkpoints.get(&start).cloned() {
            self.cursor = start;
            self.cursor_state = st;
        } else {
            self.cursor = 0;
            self.cursor_state = start_state(self.lang);
            self.checkpoints.insert(0, self.cursor_state.clone());
        }
    }

    fn tokenize_cached(
        &mut self,
        text: &str,
        state: &TokenizerState,
    ) -> (Vec<LineToken>, TokenizerState) {
        let key = (text.to_string(), state.clone());
        if let Some(hit) = self.cache.get(&key) {
            self.cache_hits += 1;
            return hit.clone();
        }
        let res = tokenize_line(self.lang, text, state);
        self.lines_tokenized += 1;
        if self.cache_capacity > 0 {
            if self.cache.len() >= self.cache_capacity {
                self.cache.clear();
            }
            self.cache.insert(key, res.clone());
        }
        res
    }

    fn record_checkpoint(&mut self, line: usize, state: &TokenizerState) {
        if !line.is_multiple_of(self.checkpoint_every) {
            return;
        }
        self.checkpoints.insert(line, state.clone());
        if let Some(prev) = self.stale.get(&line) {
            if line > self.changed_through && prev == state {
                let promoted: Vec<(usize, TokenizerState)> = self
                    .stale
                    .iter()
                    .filter(|&(&n, _)| n > line)
                    .map(|(&n, s)| (n, s.clone()))
                    .collect();
                for (n, s) in promoted {
                    self.checkpoints.insert(n, s);
                }
                self.stale.clear();
                return;
            }
        }
        self.stale.remove(&line);
    }

    fn advance(&mut self, doc: &Document, target: usize) -> bool {
        let mut count = 0;
        let target = target.min(doc.line_count());
        while self.cursor < target && count < self.max_lines_per_frame {
            let line_text = doc.line_text(self.cursor).to_string();
            let (_, next_state) = self.tokenize_cached(&line_text, &self.cursor_state.clone());
            self.cursor_state = next_state;
            self.cursor += 1;
            count += 1;
            let cur = self.cursor;
            let st = self.cursor_state.clone();
            self.record_checkpoint(cur, &st);

            let aligned = (target / self.checkpoint_every) * self.checkpoint_every;
            if aligned > self.cursor {
                if let Some(known) = self.checkpoints.get(&aligned).cloned() {
                    self.cursor = aligned;
                    self.cursor_state = known;
                }
            }
        }
        self.cursor >= target
    }

    /// Return tokens per line for `[from_line, to_line)` (visible-first highlighting).
    pub fn tokens_for_lines(
        &mut self,
        doc: &Document,
        from_line: usize,
        to_line: usize,
    ) -> Vec<Vec<LineToken>> {
        let total = doc.line_count();
        let from = from_line.min(total);
        let to = to_line.clamp(from, total);
        self.furthest = self.furthest.max(from);

        let nearest = self
            .checkpoints
            .range(..=from)
            .next_back()
            .map(|(&l, _)| l)
            .unwrap_or(0);
        if self.cursor > from || nearest > self.cursor {
            self.cursor = nearest;
            self.cursor_state = self
                .checkpoints
                .get(&nearest)
                .cloned()
                .unwrap_or_else(|| start_state(self.lang));
        }

        self.approximate = !self.advance(doc, from);
        let mut state = self.cursor_state.clone();
        let mut out = Vec::with_capacity(to - from);
        for line_idx in from..to {
            let line_text = doc.line_text(line_idx).to_string();
            let (tokens, next_state) = self.tokenize_cached(&line_text, &state);
            out.push(tokens);
            state = next_state;
            if !self.approximate {
                self.record_checkpoint(line_idx + 1, &state);
            }
        }
        if !self.approximate {
            self.cursor = to;
            self.cursor_state = state;
        }
        out
    }

    pub fn catch_up(&mut self, doc: &Document) -> bool {
        let target = self.furthest.min(doc.line_count());
        self.advance(doc, target);
        self.cursor < target
    }
}

/// Exact port of `src/language/json-tokenizer.ts`.
fn tokenize_json_line(text: &str, state: &TokenizerState) -> (Vec<LineToken>, TokenizerState) {
    let (mut stack, mut expect_key) = match state {
        TokenizerState::Json { stack, expect_key } => (stack.clone(), *expect_key),
        _ => (String::new(), false),
    };
    let bytes = text.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0;

    while i < bytes.len() {
        let b = bytes[i];
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        let from = i;
        if b == b'"' {
            i += 1;
            let mut closed = false;
            while i < bytes.len() {
                if bytes[i] == b'\\' {
                    i = (i + 2).min(bytes.len());
                    continue;
                }
                if bytes[i] == b'"' {
                    i += 1;
                    closed = true;
                    break;
                }
                i += 1;
            }
            if !closed {
                tokens.push(LineToken {
                    from,
                    to: i,
                    tag: "json-string",
                });
                return (tokens, state.clone());
            }
            let rest = text[i..].trim_start();
            let is_key = expect_key && rest.starts_with(':');
            tokens.push(LineToken {
                from,
                to: i,
                tag: if is_key { "json-key" } else { "json-string" },
            });
            if !is_key {
                expect_key = false;
            }
            continue;
        }
        if matches!(b, b'{' | b'}' | b'[' | b']' | b':' | b',') {
            i += 1;
            tokens.push(LineToken {
                from,
                to: i,
                tag: "json-punct",
            });
            match b {
                b'{' => {
                    stack.push('{');
                    expect_key = true;
                }
                b'[' => {
                    stack.push('[');
                    expect_key = false;
                }
                b'}' | b']' => {
                    stack.pop();
                    expect_key = false;
                }
                b',' => {
                    expect_key = stack.ends_with('{');
                }
                _ => {
                    expect_key = false;
                }
            }
            continue;
        }
        let rest = &text[i..];
        if let Some(len) = match_json_literal(rest, "true") {
            i += len;
            tokens.push(LineToken {
                from,
                to: i,
                tag: "json-bool",
            });
            expect_key = false;
        } else if let Some(len) = match_json_literal(rest, "false") {
            i += len;
            tokens.push(LineToken {
                from,
                to: i,
                tag: "json-bool",
            });
            expect_key = false;
        } else if let Some(len) = match_json_literal(rest, "null") {
            i += len;
            tokens.push(LineToken {
                from,
                to: i,
                tag: "json-null",
            });
            expect_key = false;
        } else if let Some(len) = match_json_number(rest) {
            i += len;
            tokens.push(LineToken {
                from,
                to: i,
                tag: "json-number",
            });
            expect_key = false;
        } else {
            let ch_len = rest.chars().next().map(|c| c.len_utf8()).unwrap_or(1);
            i += ch_len;
            tokens.push(LineToken {
                from,
                to: i,
                tag: "json-invalid",
            });
        }
    }

    (tokens, TokenizerState::Json { stack, expect_key })
}

fn match_json_literal(s: &str, lit: &str) -> Option<usize> {
    if !s.starts_with(lit) {
        return None;
    }
    let next = s[lit.len()..].chars().next();
    if next.is_some_and(|c| c.is_ascii_alphanumeric() || c == '_') {
        None
    } else {
        Some(lit.len())
    }
}

fn match_json_number(s: &str) -> Option<usize> {
    let b = s.as_bytes();
    let mut i = 0;
    if i < b.len() && b[i] == b'-' {
        i += 1;
    }
    if i >= b.len() || !b[i].is_ascii_digit() {
        return None;
    }
    if b[i] == b'0' {
        i += 1;
    } else {
        while i < b.len() && b[i].is_ascii_digit() {
            i += 1;
        }
    }
    if i < b.len() && b[i] == b'.' {
        let dot = i;
        i += 1;
        if i < b.len() && b[i].is_ascii_digit() {
            while i < b.len() && b[i].is_ascii_digit() {
                i += 1;
            }
        } else {
            i = dot;
        }
    }
    if i < b.len() && (b[i] == b'e' || b[i] == b'E') {
        let exp = i;
        i += 1;
        if i < b.len() && (b[i] == b'+' || b[i] == b'-') {
            i += 1;
        }
        if i < b.len() && b[i].is_ascii_digit() {
            while i < b.len() && b[i].is_ascii_digit() {
                i += 1;
            }
        } else {
            i = exp;
        }
    }
    Some(i)
}

fn tokenize_rust_line(text: &str, state: &TokenizerState) -> (Vec<LineToken>, TokenizerState) {
    let mut depth = match state {
        TokenizerState::BlockComment { depth } => *depth,
        _ => 0,
    };
    let bytes = text.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0;

    while i < bytes.len() {
        if depth > 0 {
            let from = i;
            while i < bytes.len() && depth > 0 {
                if i + 1 < bytes.len() && bytes[i] == b'/' && bytes[i + 1] == b'*' {
                    depth += 1;
                    i += 2;
                } else if i + 1 < bytes.len() && bytes[i] == b'*' && bytes[i + 1] == b'/' {
                    depth -= 1;
                    i += 2;
                } else {
                    i += 1;
                }
            }
            tokens.push(LineToken {
                from,
                to: i,
                tag: "comment",
            });
            continue;
        }
        let b = bytes[i];
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        let from = i;
        if i + 1 < bytes.len() && b == b'/' && bytes[i + 1] == b'/' {
            tokens.push(LineToken {
                from,
                to: bytes.len(),
                tag: "comment",
            });
            break;
        }
        if i + 1 < bytes.len() && b == b'/' && bytes[i + 1] == b'*' {
            depth = 1;
            i += 2;
            while i < bytes.len() && depth > 0 {
                if i + 1 < bytes.len() && bytes[i] == b'/' && bytes[i + 1] == b'*' {
                    depth += 1;
                    i += 2;
                } else if i + 1 < bytes.len() && bytes[i] == b'*' && bytes[i + 1] == b'/' {
                    depth -= 1;
                    i += 2;
                } else {
                    i += 1;
                }
            }
            tokens.push(LineToken {
                from,
                to: i,
                tag: "comment",
            });
            continue;
        }
        if b == b'"' {
            i += 1;
            while i < bytes.len() {
                if bytes[i] == b'\\' {
                    i = (i + 2).min(bytes.len());
                } else if bytes[i] == b'"' {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            tokens.push(LineToken {
                from,
                to: i,
                tag: "string",
            });
            continue;
        }
        if b == b'#' && i + 1 < bytes.len() && (bytes[i + 1] == b'[' || bytes[i + 1] == b'!') {
            tokens.push(LineToken {
                from,
                to: bytes.len(),
                tag: "meta",
            });
            break;
        }
        if b.is_ascii_digit() {
            while i < bytes.len()
                && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_' || bytes[i] == b'.')
            {
                i += 1;
            }
            tokens.push(LineToken {
                from,
                to: i,
                tag: "number",
            });
            continue;
        }
        if b.is_ascii_alphabetic() || b == b'_' {
            while i < bytes.len() && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_') {
                i += 1;
            }
            let word = &text[from..i];
            let tag = if is_rust_keyword(word) {
                "keyword"
            } else if is_rust_primitive_type(word)
                || word.starts_with(|c: char| c.is_ascii_uppercase())
            {
                "type"
            } else if i < bytes.len() && bytes[i] == b'!' {
                i += 1;
                "function"
            } else if i < bytes.len() && bytes[i] == b'(' {
                "function"
            } else {
                "variable"
            };
            tokens.push(LineToken { from, to: i, tag });
            continue;
        }
        if matches!(
            b,
            b'(' | b')' | b'{' | b'}' | b'[' | b']' | b',' | b';' | b':' | b'.'
        ) {
            i += 1;
            tokens.push(LineToken {
                from,
                to: i,
                tag: "punctuation",
            });
        } else {
            let ch_len = text[i..].chars().next().map(|c| c.len_utf8()).unwrap_or(1);
            i += ch_len;
            tokens.push(LineToken {
                from,
                to: i,
                tag: "operator",
            });
        }
    }

    (tokens, TokenizerState::BlockComment { depth })
}

fn is_rust_keyword(w: &str) -> bool {
    matches!(
        w,
        "as" | "async"
            | "await"
            | "break"
            | "const"
            | "continue"
            | "crate"
            | "dyn"
            | "else"
            | "enum"
            | "extern"
            | "false"
            | "fn"
            | "for"
            | "if"
            | "impl"
            | "in"
            | "let"
            | "loop"
            | "match"
            | "mod"
            | "move"
            | "mut"
            | "pub"
            | "ref"
            | "return"
            | "self"
            | "Self"
            | "static"
            | "struct"
            | "super"
            | "trait"
            | "true"
            | "type"
            | "unsafe"
            | "use"
            | "where"
            | "while"
    )
}

fn is_rust_primitive_type(w: &str) -> bool {
    matches!(
        w,
        "bool"
            | "char"
            | "str"
            | "u8"
            | "u16"
            | "u32"
            | "u64"
            | "u128"
            | "usize"
            | "i8"
            | "i16"
            | "i32"
            | "i64"
            | "i128"
            | "isize"
            | "f32"
            | "f64"
    )
}

fn tokenize_ts_line(text: &str, state: &TokenizerState) -> (Vec<LineToken>, TokenizerState) {
    let mut depth = match state {
        TokenizerState::BlockComment { depth } => *depth,
        _ => 0,
    };
    let bytes = text.as_bytes();
    let mut tokens = Vec::new();
    let mut i = 0;

    while i < bytes.len() {
        if depth > 0 {
            let from = i;
            while i < bytes.len() {
                if i + 1 < bytes.len() && bytes[i] == b'*' && bytes[i + 1] == b'/' {
                    depth = 0;
                    i += 2;
                    break;
                }
                i += 1;
            }
            tokens.push(LineToken {
                from,
                to: i,
                tag: "comment",
            });
            continue;
        }
        let b = bytes[i];
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        let from = i;
        if i + 1 < bytes.len() && b == b'/' && bytes[i + 1] == b'/' {
            tokens.push(LineToken {
                from,
                to: bytes.len(),
                tag: "comment",
            });
            break;
        }
        if i + 1 < bytes.len() && b == b'/' && bytes[i + 1] == b'*' {
            depth = 1;
            i += 2;
            while i < bytes.len() {
                if i + 1 < bytes.len() && bytes[i] == b'*' && bytes[i + 1] == b'/' {
                    depth = 0;
                    i += 2;
                    break;
                }
                i += 1;
            }
            tokens.push(LineToken {
                from,
                to: i,
                tag: "comment",
            });
            continue;
        }
        if b == b'"' || b == b'\'' || b == b'`' {
            let quote = b;
            i += 1;
            while i < bytes.len() {
                if bytes[i] == b'\\' {
                    i = (i + 2).min(bytes.len());
                } else if bytes[i] == quote {
                    i += 1;
                    break;
                } else {
                    i += 1;
                }
            }
            tokens.push(LineToken {
                from,
                to: i,
                tag: "string",
            });
            continue;
        }
        if b.is_ascii_digit() {
            while i < bytes.len()
                && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_' || bytes[i] == b'.')
            {
                i += 1;
            }
            tokens.push(LineToken {
                from,
                to: i,
                tag: "number",
            });
            continue;
        }
        if b.is_ascii_alphabetic() || b == b'_' || b == b'$' {
            while i < bytes.len()
                && (bytes[i].is_ascii_alphanumeric() || bytes[i] == b'_' || bytes[i] == b'$')
            {
                i += 1;
            }
            let word = &text[from..i];
            let tag = if matches!(
                word,
                "async"
                    | "await"
                    | "break"
                    | "case"
                    | "catch"
                    | "class"
                    | "const"
                    | "continue"
                    | "default"
                    | "else"
                    | "enum"
                    | "export"
                    | "extends"
                    | "false"
                    | "finally"
                    | "for"
                    | "from"
                    | "function"
                    | "if"
                    | "implements"
                    | "import"
                    | "in"
                    | "interface"
                    | "let"
                    | "new"
                    | "null"
                    | "of"
                    | "private"
                    | "public"
                    | "readonly"
                    | "return"
                    | "static"
                    | "switch"
                    | "this"
                    | "throw"
                    | "true"
                    | "try"
                    | "type"
                    | "typeof"
                    | "undefined"
                    | "var"
                    | "void"
                    | "while"
            ) {
                "keyword"
            } else if word.starts_with(|c: char| c.is_ascii_uppercase()) {
                "type"
            } else if i < bytes.len() && bytes[i] == b'(' {
                "function"
            } else {
                "variable"
            };
            tokens.push(LineToken { from, to: i, tag });
            continue;
        }
        let ch_len = text[i..].chars().next().map(|c| c.len_utf8()).unwrap_or(1);
        i += ch_len;
        tokens.push(LineToken {
            from,
            to: i,
            tag: "punctuation",
        });
    }

    (tokens, TokenizerState::BlockComment { depth })
}

fn tokenize_markdown_line(text: &str, state: &TokenizerState) -> (Vec<LineToken>, TokenizerState) {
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

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn incremental_matches_full_tokenization() {
        let doc = Document::new("{\n  \"hello\": true,\n  \"count\": 42\n}");
        let mut inc = IncrementalHighlighter::new(LanguageId::Json);
        let inc_tokens = inc.tokens_for_lines(&doc, 0, doc.line_count());
        assert!(!inc.approximate);

        // Full from-scratch reference
        let mut st = start_state(LanguageId::Json);
        let mut full_tokens = Vec::new();
        for l in 0..doc.line_count() {
            let (toks, next) = tokenize_line(LanguageId::Json, doc.line_text(l), &st);
            full_tokens.push(toks);
            st = next;
        }
        assert_eq!(inc_tokens, full_tokens);
    }

    #[test]
    fn rust_block_comment_across_lines() {
        let doc = Document::new("/* start\n   middle\n*/ fn main() {}");
        let mut inc = IncrementalHighlighter::new(LanguageId::Rust);
        let toks = inc.tokens_for_lines(&doc, 0, 3);
        assert_eq!(toks[0][0].tag, "comment");
        assert_eq!(toks[1][0].tag, "comment");
        assert_eq!(toks[2][0].tag, "comment");
        assert_eq!(toks[2][1].tag, "keyword");
    }
}
