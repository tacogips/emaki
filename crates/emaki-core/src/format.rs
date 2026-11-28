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
