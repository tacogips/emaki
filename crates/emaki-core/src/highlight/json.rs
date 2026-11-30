use super::{LineToken, TokenizerState};

/// Exact port of `src/language/json-tokenizer.ts`.
pub(super) fn tokenize_json_line(
    text: &str,
    state: &TokenizerState,
) -> (Vec<LineToken>, TokenizerState) {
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
