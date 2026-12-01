fn is_word_char(c: char) -> bool {
    c.is_alphanumeric() || c == '_'
}

pub(super) fn next_word_start(text: &str, from: usize) -> usize {
    let mut iter = text[from..].char_indices().peekable();
    if let Some(&(_, first)) = iter.peek() {
        let word = is_word_char(first);
        if !first.is_whitespace() {
            while let Some(&(_, c)) = iter.peek() {
                if !c.is_whitespace() && is_word_char(c) == word {
                    iter.next();
                } else {
                    break;
                }
            }
        }
        while let Some(&(_, c)) = iter.peek() {
            if c.is_whitespace() {
                iter.next();
            } else {
                break;
            }
        }
    }
    iter.peek()
        .map(|&(idx, _)| from + idx)
        .unwrap_or(text.len())
}

pub(super) fn prev_word_start(text: &str, from: usize) -> usize {
    let prefix = &text[..from];
    let mut chars: Vec<(usize, char)> = prefix.char_indices().collect();
    while chars.last().is_some_and(|&(_, c)| c.is_whitespace()) {
        chars.pop();
    }
    if let Some(&(_, last)) = chars.last() {
        let word = is_word_char(last);
        while chars
            .last()
            .is_some_and(|&(_, c)| !c.is_whitespace() && is_word_char(c) == word)
        {
            chars.pop();
        }
        chars
            .last()
            .map(|&(idx, c)| idx + c.len_utf8())
            .unwrap_or(0)
    } else {
        0
    }
}

pub(super) fn next_word_end(text: &str, from: usize) -> usize {
    let mut iter = text[from..].char_indices().peekable();
    iter.next();
    while let Some(&(_, c)) = iter.peek() {
        if c.is_whitespace() {
            iter.next();
        } else {
            break;
        }
    }
    let mut last_idx = from;
    if let Some(&(idx, first)) = iter.peek() {
        let word = is_word_char(first);
        last_idx = from + idx;
        iter.next();
        while let Some(&(i, c)) = iter.peek() {
            if !c.is_whitespace() && is_word_char(c) == word {
                last_idx = from + i;
                iter.next();
            } else {
                break;
            }
        }
    }
    last_idx
}
