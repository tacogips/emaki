//! Syntax formatters for Emaki (`Emaki/Format.lean`).
//! Supports JSON pretty-printing, Rust/TS indentation & trailing-whitespace normalization,
//! and Markdown spacing normalization.

use crate::highlight::LanguageId;

/// Format a document according to its `LanguageId`.
pub fn format_document(lang: LanguageId, text: &str) -> String {
    match lang {
        LanguageId::Json => format_json(text),
        LanguageId::Rust | LanguageId::TypeScript => format_braced_code(text, 4),
        LanguageId::Markdown => format_markdown(text),
        LanguageId::PlainText => trim_trailing_whitespace_lines(text),
    }
}

/// A strict JSON syntax error, with a UTF-8 byte offset.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FormatDiagnostic {
    pub message: String,
    pub offset: usize,
}

/// Validate JSON before formatting. This concrete validator is tested, not proved.
pub fn format_document_checked(lang: LanguageId, text: &str) -> Result<String, FormatDiagnostic> {
    if lang == LanguageId::Json {
        validate_json_strict(text)?;
    }
    Ok(format_document(lang, text))
}

fn validate_json_strict(text: &str) -> Result<(), FormatDiagnostic> {
    let mut parser = JsonValidator {
        bytes: text.as_bytes(),
        pos: 0,
    };
    parser.value()?;
    parser.ws();
    if parser.pos != parser.bytes.len() {
        return parser.error("trailing input");
    }
    Ok(())
}

struct JsonValidator<'a> {
    bytes: &'a [u8],
    pos: usize,
}

impl JsonValidator<'_> {
    fn error<T>(&self, message: &str) -> Result<T, FormatDiagnostic> {
        Err(FormatDiagnostic {
            message: message.into(),
            offset: self.pos,
        })
    }
    fn peek(&self) -> Option<u8> {
        self.bytes.get(self.pos).copied()
    }
    fn take(&mut self, byte: u8) -> bool {
        if self.peek() == Some(byte) {
            self.pos += 1;
            true
        } else {
            false
        }
    }
    fn ws(&mut self) {
        while matches!(self.peek(), Some(b' ' | b'\t' | b'\n' | b'\r')) {
            self.pos += 1;
        }
    }
    fn value(&mut self) -> Result<(), FormatDiagnostic> {
        self.ws();
        match self.peek() {
            Some(b'"') => self.string(),
            Some(b'[') => self.sequence(b']', false),
            Some(b'{') => self.sequence(b'}', true),
            Some(b'-' | b'0'..=b'9') => self.number(),
            Some(b't') => self.literal(b"true"),
            Some(b'f') => self.literal(b"false"),
            Some(b'n') => self.literal(b"null"),
            _ => self.error("expected JSON value"),
        }
    }
    fn literal(&mut self, word: &[u8]) -> Result<(), FormatDiagnostic> {
        for &b in word {
            if !self.take(b) {
                return self.error("invalid literal");
            }
        }
        Ok(())
    }
    fn string(&mut self) -> Result<(), FormatDiagnostic> {
        if !self.take(b'"') {
            return self.error("expected string");
        }
        loop {
            match self.peek() {
                Some(b'"') => {
                    self.pos += 1;
                    return Ok(());
                }
                Some(b'\\') => {
                    self.pos += 1;
                    match self.peek() {
                        Some(b'"' | b'\\' | b'/' | b'b' | b'f' | b'n' | b'r' | b't') => {
                            self.pos += 1
                        }
                        Some(b'u') => {
                            self.pos += 1;
                            for _ in 0..4 {
                                if !self.peek().is_some_and(|b| b.is_ascii_hexdigit()) {
                                    return self.error("invalid Unicode escape");
                                }
                                self.pos += 1;
                            }
                        }
                        _ => return self.error("invalid escape"),
                    }
                }
                Some(0..=0x1f) => return self.error("unescaped control character"),
                Some(_) => self.pos += 1,
                None => return self.error("unterminated string"),
            }
        }
    }
    fn number(&mut self) -> Result<(), FormatDiagnostic> {
        self.take(b'-');
        if self.take(b'0') {
            if matches!(self.peek(), Some(b'0'..=b'9')) {
                return self.error("leading zero");
            }
        } else {
            if !matches!(self.peek(), Some(b'1'..=b'9')) {
                return self.error("expected digit");
            }
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        if self.take(b'.') {
            if !matches!(self.peek(), Some(b'0'..=b'9')) {
                return self.error("expected fractional digit");
            }
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        if matches!(self.peek(), Some(b'e' | b'E')) {
            self.pos += 1;
            if matches!(self.peek(), Some(b'+' | b'-')) {
                self.pos += 1;
            }
            if !matches!(self.peek(), Some(b'0'..=b'9')) {
                return self.error("expected exponent digit");
            }
            while matches!(self.peek(), Some(b'0'..=b'9')) {
                self.pos += 1;
            }
        }
        Ok(())
    }
    fn sequence(&mut self, close: u8, object: bool) -> Result<(), FormatDiagnostic> {
        self.pos += 1;
        self.ws();
        if self.take(close) {
            return Ok(());
        }
        loop {
            if object {
                self.ws();
                self.string()?;
                self.ws();
                if !self.take(b':') {
                    return self.error("expected colon");
                }
            }
            self.value()?;
            self.ws();
            if self.take(close) {
                return Ok(());
            }
            if !self.take(b',') {
                return self.error("expected comma or closing delimiter");
            }
        }
    }
}

/// Trim trailing spaces and tabs on every line (`Emaki.Format.trimTrailingWs`).
pub fn trim_trailing_whitespace_lines(text: &str) -> String {
    let had_trailing_nl = text.ends_with('\n');
    let mut out = String::with_capacity(text.len());
    for (idx, line) in text.split('\n').enumerate() {
        if idx > 0 {
            out.push('\n');
        }
        out.push_str(line.trim_end_matches([' ', '\t']));
    }
    if had_trailing_nl && !out.ends_with('\n') {
        out.push('\n');
    }
    out
}

/// Zero-dependency JSON pretty-printer (2-space indent, preserves string escapes, idempotent).
/// Falls back to trailing-whitespace trimming if the JSON has unbalanced delimiters.
pub fn format_json(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 64);
    let bytes = text.as_bytes();
    let mut i = 0;
    let mut indent: usize = 0;
    let mut in_string = false;

    while i < bytes.len() {
        let b = bytes[i];
        if in_string {
            let ch = text[i..].chars().next().unwrap();
            out.push(ch);
            i += ch.len_utf8();
            if b == b'\\' && i < bytes.len() {
                let esc = text[i..].chars().next().unwrap();
                out.push(esc);
                i += esc.len_utf8();
            } else if b == b'"' {
                in_string = false;
            }
            continue;
        }
        if b.is_ascii_whitespace() {
            i += 1;
            continue;
        }
        match b {
            b'"' => {
                in_string = true;
                out.push('"');
                i += 1;
            }
            b'{' | b'[' => {
                out.push(b as char);
                i += 1;
                // Peek next non-whitespace for empty `{}` or `[]`
                let mut j = i;
                while j < bytes.len() && bytes[j].is_ascii_whitespace() {
                    j += 1;
                }
                let closing = if b == b'{' { b'}' } else { b']' };
                if j < bytes.len() && bytes[j] == closing {
                    out.push(closing as char);
                    i = j + 1;
                } else {
                    indent += 1;
                    out.push('\n');
                    push_indent(&mut out, indent * 2);
                }
            }
            b'}' | b']' => {
                indent = indent.saturating_sub(1);
                out.push('\n');
                push_indent(&mut out, indent * 2);
                out.push(b as char);
                i += 1;
            }
            b',' => {
                out.push(',');
                out.push('\n');
                push_indent(&mut out, indent * 2);
                i += 1;
            }
            b':' => {
                out.push_str(": ");
                i += 1;
            }
            _ => {
                let ch = text[i..].chars().next().unwrap();
                out.push(ch);
                i += ch.len_utf8();
            }
        }
    }
    if in_string || indent != 0 {
        return trim_trailing_whitespace_lines(text);
    }
    if !out.is_empty() && !out.ends_with('\n') {
        out.push('\n');
    }
    out
}

/// Indentation & trailing-whitespace formatter for brace-delimited languages (Rust, TypeScript).
pub fn format_braced_code(text: &str, indent_width: usize) -> String {
    let mut out = String::with_capacity(text.len());
    let mut level: usize = 0;
    let lines: Vec<&str> = text.lines().collect();
    for (idx, raw_line) in lines.iter().enumerate() {
        let trimmed = raw_line.trim();
        if trimmed.is_empty() {
            if idx > 0 {
                out.push('\n');
            }
            continue;
        }
        let leading_closes = trimmed
            .bytes()
            .take_while(|&b| matches!(b, b'}' | b']' | b')'))
            .count();
        let line_level = level.saturating_sub(leading_closes);
        if idx > 0 {
            out.push('\n');
        }
        push_indent(&mut out, line_level * indent_width);
        out.push_str(trimmed);

        // Track brace balance outside strings and line comments.
        let mut opens = 0usize;
        let mut closes = 0usize;
        let bytes = trimmed.as_bytes();
        let mut i = 0;
        let mut in_str: Option<u8> = None;
        while i < bytes.len() {
            let b = bytes[i];
            if let Some(q) = in_str {
                if b == b'\\' {
                    i = (i + 2).min(bytes.len());
                    continue;
                }
                if b == q {
                    in_str = None;
                }
                i += 1;
                continue;
            }
            if i + 1 < bytes.len() && b == b'/' && bytes[i + 1] == b'/' {
                break;
            }
            if b == b'"' || b == b'\'' {
                in_str = Some(b);
                i += 1;
                continue;
            }
            match b {
                b'{' | b'[' | b'(' => opens += 1,
                b'}' | b']' | b')' => closes += 1,
                _ => {}
            }
            i += 1;
        }
        level = level.saturating_add(opens).saturating_sub(closes);
    }
    if text.ends_with('\n') && !out.ends_with('\n') {
        out.push('\n');
    }
    out
}

/// Normalize Markdown trailing whitespace and collapse 3+ blank lines to 2.
pub fn format_markdown(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut blank_run = 0usize;
    for (idx, line) in text.lines().enumerate() {
        let trimmed = line.trim_end_matches([' ', '\t']);
        if trimmed.is_empty() {
            blank_run += 1;
            if blank_run > 1 {
                continue;
            }
        } else {
            blank_run = 0;
        }
        if idx > 0 {
            out.push('\n');
        }
        out.push_str(trimmed);
    }
    if text.ends_with('\n') && !out.ends_with('\n') {
        out.push('\n');
    }
    out
}

fn push_indent(out: &mut String, spaces: usize) {
    for _ in 0..spaces {
        out.push(' ');
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_format_is_idempotent() {
        let raw = r#"{"b":1,"a":[true,{"k":"v"}]}"#;
        let once = format_document(LanguageId::Json, raw);
        let twice = format_document(LanguageId::Json, &once);
        assert_eq!(once, twice);
        assert!(once.contains("  \"b\": 1,"));
    }

    #[test]
    fn rust_format_indents_braces() {
        let raw = "fn main() {\nlet x = 1;\nif x > 0 {\nprintln!(\"hi\");\n}\n}\n";
        let once = format_document(LanguageId::Rust, raw);
        let twice = format_document(LanguageId::Rust, &once);
        assert_eq!(once, twice);
        assert!(once.contains("    let x = 1;"));
        assert!(once.contains("        println!(\"hi\");"));
    }
}

#[cfg(test)]
mod checked_tests {
    use super::*;
    #[test]
    fn trailing_input_offset() {
        assert_eq!(
            format_document_checked(LanguageId::Json, "1 2")
                .unwrap_err()
                .offset,
            2
        );
    }
    #[test]
    fn trailing_comma() {
        assert!(format_document_checked(LanguageId::Json, "{\"a\":1,}").is_err());
    }
    #[test]
    fn unterminated() {
        assert!(format_document_checked(LanguageId::Json, "\"abc").is_err());
    }
    #[test]
    fn valid_json() {
        let s = " {\"a\":[1,true,null,\"x\\n\"]} ";
        assert_eq!(
            format_document_checked(LanguageId::Json, s).unwrap(),
            format_json(s)
        );
    }
    #[test]
    fn other_language() {
        let s = "fn a(){}\n";
        assert_eq!(
            format_document_checked(LanguageId::Rust, s).unwrap(),
            format_document(LanguageId::Rust, s)
        );
    }
    #[test]
    fn invalid_numbers_and_escapes() {
        for s in ["01", "1.", "1e+", "[1,]", "\"\\q\"", "falsex"] {
            assert!(format_document_checked(LanguageId::Json, s).is_err(), "{s}");
        }
    }
}
