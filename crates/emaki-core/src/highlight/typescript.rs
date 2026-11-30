use super::{LineToken, TokenizerState};

pub(super) fn tokenize_ts_line(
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
