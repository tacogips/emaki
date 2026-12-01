use super::{LineToken, TokenizerState};

pub(super) fn tokenize_rust_line(
    text: &str,
    state: &TokenizerState,
) -> (Vec<LineToken>, TokenizerState) {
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
