//! Minimal JSON syntax for the persistence envelope.
use std::collections::BTreeMap;
use std::fmt::Write;

use super::PersistError;

#[derive(Debug, Clone, PartialEq)]
pub(super) enum Value {
    Null,
    Bool(bool),
    Number(String),
    String(String),
    Array(Vec<Value>),
    Object(BTreeMap<String, Value>),
}

pub(super) fn parse(input: &str) -> Result<Value, PersistError> {
    let mut parser = Parser { input, pos: 0 };
    let value = parser.value()?;
    parser.ws();
    if parser.pos != input.len() {
        return parser.error("trailing input");
    }
    Ok(value)
}

struct Parser<'a> {
    input: &'a str,
    pos: usize,
}

impl Parser<'_> {
    fn error<T>(&self, message: &str) -> Result<T, PersistError> {
        Err(PersistError {
            offset: self.pos,
            message: message.into(),
        })
    }

    fn peek(&self) -> Option<u8> {
        self.input.as_bytes().get(self.pos).copied()
    }
    fn ws(&mut self) {
        while matches!(self.peek(), Some(b' ' | b'\t' | b'\r' | b'\n')) {
            self.pos += 1;
        }
    }
    fn consume(&mut self, byte: u8) -> bool {
        if self.peek() == Some(byte) {
            self.pos += 1;
            true
        } else {
            false
        }
    }
    fn value(&mut self) -> Result<Value, PersistError> {
        self.ws();
        match self.peek() {
            Some(b'n') => {
                self.literal("null")?;
                Ok(Value::Null)
            }
            Some(b't') => {
                self.literal("true")?;
                Ok(Value::Bool(true))
            }
            Some(b'f') => {
                self.literal("false")?;
                Ok(Value::Bool(false))
            }
            Some(b'"') => Ok(Value::String(self.string()?)),
            Some(b'[') => self.array(),
            Some(b'{') => self.object(),
            Some(b'-' | b'0'..=b'9') => self.number(),
            _ => self.error("expected JSON value"),
        }
    }
    fn literal(&mut self, word: &str) -> Result<(), PersistError> {
        if self.input[self.pos..].starts_with(word) {
            self.pos += word.len();
            Ok(())
        } else {
            self.error("invalid literal")
        }
    }
    fn string(&mut self) -> Result<String, PersistError> {
        if !self.consume(b'"') {
            return self.error("expected string");
        }
        let mut result = String::new();
        loop {
            match self.peek() {
                Some(b'"') => {
                    self.pos += 1;
                    return Ok(result);
                }
                Some(b'\\') => {
                    self.pos += 1;
                    let escape = self.peek().ok_or_else(|| PersistError {
                        offset: self.pos,
                        message: "unterminated escape".into(),
                    })?;
                    self.pos += 1;
                    match escape {
                        b'"' => result.push('"'),
                        b'\\' => result.push('\\'),
                        b'/' => result.push('/'),
                        b'b' => result.push('\u{8}'),
                        b'f' => result.push('\u{c}'),
                        b'n' => result.push('\n'),
                        b'r' => result.push('\r'),
                        b't' => result.push('\t'),
                        b'u' => {
                            let first = self.hex4()?;
                            let code = if (0xd800..=0xdbff).contains(&first) {
                                if !self.consume(b'\\') || !self.consume(b'u') {
                                    return self.error("expected low surrogate");
                                }
                                let second = self.hex4()?;
                                if !(0xdc00..=0xdfff).contains(&second) {
                                    return self.error("invalid low surrogate");
                                }
                                0x10000 + ((first - 0xd800) << 10) + (second - 0xdc00)
                            } else if (0xdc00..=0xdfff).contains(&first) {
                                return self.error("unexpected low surrogate");
                            } else {
                                first
                            };
                            let Some(ch) = char::from_u32(code) else {
                                return self.error("invalid Unicode scalar");
                            };
                            result.push(ch);
                        }
                        _ => return self.error("invalid escape"),
                    }
                }
                Some(0..=0x1f) => return self.error("unescaped control character"),
                Some(_) => {
                    let Some(ch) = self.input[self.pos..].chars().next() else {
                        return self.error("unterminated string");
                    };
                    self.pos += ch.len_utf8();
                    result.push(ch);
                }
                None => return self.error("unterminated string"),
            }
        }
    }
    fn hex4(&mut self) -> Result<u32, PersistError> {
        let mut n = 0;
        for _ in 0..4 {
            let Some(byte) = self.peek() else {
                return self.error("incomplete Unicode escape");
            };
            let Some(digit) = char::from(byte).to_digit(16) else {
                return self.error("invalid Unicode escape");
            };
            n = n * 16 + digit;
            self.pos += 1;
        }
        Ok(n)
    }
    fn number(&mut self) -> Result<Value, PersistError> {
        let start = self.pos;
        self.consume(b'-');
        if self.consume(b'0') {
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
        if self.consume(b'.') {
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
        Ok(Value::Number(self.input[start..self.pos].into()))
    }
    fn array(&mut self) -> Result<Value, PersistError> {
        self.pos += 1;
        self.ws();
        let mut values = Vec::new();
        if self.consume(b']') {
            return Ok(Value::Array(values));
        }
        loop {
            values.push(self.value()?);
            self.ws();
            if self.consume(b']') {
                return Ok(Value::Array(values));
            }
            if !self.consume(b',') {
                return self.error("expected comma or closing bracket");
            }
        }
    }
    fn object(&mut self) -> Result<Value, PersistError> {
        self.pos += 1;
        self.ws();
        let mut values = BTreeMap::new();
        if self.consume(b'}') {
            return Ok(Value::Object(values));
        }
        loop {
            self.ws();
            let key = self.string()?;
            self.ws();
            if !self.consume(b':') {
                return self.error("expected colon");
            }
            values.insert(key, self.value()?);
            self.ws();
            if self.consume(b'}') {
                return Ok(Value::Object(values));
            }
            if !self.consume(b',') {
                return self.error("expected comma or closing brace");
            }
        }
    }
}

pub(super) fn stringify(value: &Value) -> String {
    let mut out = String::new();
    write_value(value, &mut out);
    out
}

fn write_value(value: &Value, out: &mut String) {
    match value {
        Value::Null => out.push_str("null"),
        Value::Bool(value) => out.push_str(if *value { "true" } else { "false" }),
        Value::Number(value) => out.push_str(value),
        Value::String(value) => write_string(value, out),
        Value::Array(values) => {
            out.push('[');
            for (i, value) in values.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_value(value, out);
            }
            out.push(']');
        }
        Value::Object(values) => {
            out.push('{');
            for (i, (key, value)) in values.iter().enumerate() {
                if i > 0 {
                    out.push(',');
                }
                write_string(key, out);
                out.push(':');
                write_value(value, out);
            }
            out.push('}');
        }
    }
}
fn write_string(value: &str, out: &mut String) {
    out.push('"');
    for ch in value.chars() {
        match ch {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            '\u{8}' => out.push_str("\\b"),
            '\u{c}' => out.push_str("\\f"),
            '\n' => out.push_str("\\n"),
            '\r' => out.push_str("\\r"),
            '\t' => out.push_str("\\t"),
            c if c <= '\u{1f}' => {
                let _ = write!(out, "\\u{:04x}", c as u32);
            }
            c => out.push(c),
        }
    }
    out.push('"');
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn json_surrogate_and_escaped_strings() {
        assert_eq!(
            parse(r#""\ud83d\ude00""#).unwrap(),
            Value::String("😀".into())
        );
        let value = Value::String("漢😀\u{fffc}\n\"\\\u{1}".into());
        assert_eq!(parse(&stringify(&value)).unwrap(), value);
        assert!(parse(r#""\ud83dX""#).is_err());
        assert!(parse(r#""\ude00""#).is_err());
    }

    #[test]
    fn json_rejects_invalid_syntax_with_offsets() {
        for input in ["[1,]", "{\"a\":1,}", "01", "1.", "true false"] {
            let error = parse(input).unwrap_err();
            assert!(error.offset <= input.len());
        }
    }
}
