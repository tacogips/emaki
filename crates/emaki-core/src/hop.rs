//! Hop jump labels for fast Vim/Terminal navigation (`proofs/Emaki/Hop.lean`, `src/vim/hop.ts`).

use crate::doc::Document;

pub const DEFAULT_HOP_KEYS: &str = "asdghklqwertyuiopzxcvbnmfj";
pub const HOP_TARGET_LIMIT: usize = 4096;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HopKind {
    Word,
    Line,
    Char1,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HopLabel {
    pub pos: usize,
    pub label: String,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum HopStep {
    Pending(Vec<HopLabel>),
    Jump(usize),
    Cancel,
}

/// Assign prefix-free jump labels to `count` targets (`src/vim/hop.ts: assignLabels`).
pub fn assign_labels(count: usize, keys: &str) -> Vec<String> {
    let alphabet: Vec<char> = keys.chars().collect();
    let target_count = count.min(HOP_TARGET_LIMIT);
    if target_count == 0 || alphabet.len() < 2 {
        return Vec::new();
    }
    let mut labels: Vec<String> = alphabet.iter().map(|c| c.to_string()).collect();
    while labels.len() < target_count {
        let Some(last) = labels.pop() else {
            break;
        };
        for &ch in &alphabet {
            let mut next = last.clone();
            next.push(ch);
            labels.push(next);
        }
    }
    labels.truncate(target_count);
    labels
}

/// Collect visible Hop targets in `[from_line, to_line)` ordered by distance from `cursor`.
pub fn collect_hop_targets(
    doc: &Document,
    from_line: usize,
    to_line: usize,
    cursor: usize,
    kind: HopKind,
    query_char: Option<char>,
) -> Vec<usize> {
    let total = doc.line_count();
    let start_line = from_line.min(total);
    let end_line = to_line.clamp(start_line, total);
    let (cur_line, cur_col) = doc.offset_to_line_col(cursor);

    let mut targets: Vec<(usize, usize, usize)> = Vec::new();
    for line_idx in start_line..end_line {
        let r = doc.line_range(line_idx);
        let text = doc.line_text(line_idx);
        match kind {
            HopKind::Line => {
                let first_non_ws = text
                    .char_indices()
                    .find(|&(_, c)| !c.is_whitespace())
                    .map(|(idx, _)| r.from + idx)
                    .unwrap_or(r.from);
                if first_non_ws != cursor {
                    targets.push((first_non_ws, line_idx, first_non_ws - r.from));
                }
            }
            HopKind::Word => {
                let mut prev_is_word = false;
                for (col, (byte_idx, ch)) in text.char_indices().enumerate() {
                    let is_word = ch.is_alphanumeric() || ch == '_';
                    if is_word && !prev_is_word {
                        let pos = r.from + byte_idx;
                        if pos != cursor {
                            targets.push((pos, line_idx, col));
                        }
                    }
                    prev_is_word = is_word;
                }
            }
            HopKind::Char1 => {
                if let Some(q) = query_char {
                    let q_lower = q.to_ascii_lowercase();
                    for (col, (byte_idx, ch)) in text.char_indices().enumerate() {
                        if ch == q || (q.is_ascii_lowercase() && ch.to_ascii_lowercase() == q_lower)
                        {
                            let pos = r.from + byte_idx;
                            if pos != cursor {
                                targets.push((pos, line_idx, col));
                            }
                        }
                    }
                }
            }
        }
    }

    targets.sort_by_key(|&(pos, line, col)| {
        (
            line.abs_diff(cur_line),
            col.abs_diff(cur_col),
            usize::from(pos < cursor),
        )
    });
    targets.truncate(HOP_TARGET_LIMIT);
    targets.into_iter().map(|(pos, _, _)| pos).collect()
}

/// Interactive Hop session (`Emaki.Hop.feedChar`).
#[derive(Debug, Clone)]
pub struct HopSession {
    labels: Vec<HopLabel>,
    active: bool,
}

impl Default for HopSession {
    fn default() -> Self {
        Self::new()
    }
}

impl HopSession {
    pub fn new() -> Self {
        Self {
            labels: Vec::new(),
            active: false,
        }
    }

    pub fn is_active(&self) -> bool {
        self.active
    }

    pub fn labels(&self) -> &[HopLabel] {
        &self.labels
    }

    pub fn cancel(&mut self) {
        self.labels.clear();
        self.active = false;
    }

    pub fn start(
        &mut self,
        doc: &Document,
        from_line: usize,
        to_line: usize,
        cursor: usize,
        kind: HopKind,
        query_char: Option<char>,
    ) -> HopStep {
        let positions = collect_hop_targets(doc, from_line, to_line, cursor, kind, query_char);
        if positions.is_empty() {
            self.cancel();
            return HopStep::Cancel;
        }
        if positions.len() == 1 {
            self.cancel();
            return HopStep::Jump(positions[0]);
        }
        let assigned = assign_labels(positions.len(), DEFAULT_HOP_KEYS);
        self.labels = positions
            .into_iter()
            .zip(assigned)
            .map(|(pos, label)| HopLabel { pos, label })
            .collect();
        self.active = true;
        HopStep::Pending(self.labels.clone())
    }

    /// Feed a typed label character (`Emaki.Hop.feedChar`).
    pub fn feed_char(&mut self, ch: char) -> HopStep {
        if !self.active {
            return HopStep::Cancel;
        }
        let next: Vec<HopLabel> = self
            .labels
            .iter()
            .filter_map(|l| {
                let mut chars = l.label.chars();
                if chars.next() == Some(ch) {
                    Some(HopLabel {
                        pos: l.pos,
                        label: chars.as_str().to_string(),
                    })
                } else {
                    None
                }
            })
            .collect();

        if next.is_empty() {
            self.cancel();
            return HopStep::Cancel;
        }
        if let Some(hit) = next.iter().find(|l| l.label.is_empty()) {
            let pos = hit.pos;
            self.cancel();
            return HopStep::Jump(pos);
        }
        self.labels = next;
        HopStep::Pending(self.labels.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hop_labels_are_prefix_free_and_jump_in_bounds() {
        let doc = Document::new("alpha beta gamma\ndelta epsilon zeta\neta theta iota");
        let mut hop = HopSession::new();
        let step = hop.start(&doc, 0, 3, 0, HopKind::Word, None);
        let HopStep::Pending(labels) = step else {
            panic!("expected pending labels");
        };
        assert!(!labels.is_empty());
        // Verify every target is in bounds and labels are prefix-free
        for (i, a) in labels.iter().enumerate() {
            assert!(a.pos <= doc.len());
            for (j, b) in labels.iter().enumerate() {
                if i != j {
                    assert!(!b.label.starts_with(&a.label));
                }
            }
        }
        let target = labels[0].clone();
        let mut final_pos = None;
        for ch in target.label.chars() {
            match hop.feed_char(ch) {
                HopStep::Jump(p) => final_pos = Some(p),
                HopStep::Pending(_) => {}
                HopStep::Cancel => panic!("unexpected cancel"),
            }
        }
        assert_eq!(final_pos, Some(target.pos));
    }
}
