//! Sparse block heights and variable text heights around fixed-height rows.
//! Ported from `proofs/Emaki/Heightmap.lean` and `src/layout/heightmap.ts`.

use std::collections::BTreeMap;

/// Region within a line's vertical slot.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LineRegion {
    Above,
    Text,
    Below,
}

/// Sparse block/height override for a single 0-based line.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BlockEntry {
    pub line: usize,
    pub above: f32,
    pub below: f32,
    pub text_height: Option<f32>,
}

/// Sparse heightmap with O(log B) prefix-sum lookups (`src/layout/heightmap.ts`).
#[derive(Debug, Clone)]
pub struct Heightmap {
    line_height: f32,
    line_count: usize,
    blocks: Vec<BlockEntry>,
    /// `prefix[i]` = cumulative extra height (above + below + (text_height - line_height)) for `blocks[0..i]`.
    prefix: Vec<f32>,
    revision: u64,
}

impl Heightmap {
    pub fn new(line_height: f32) -> Self {
        assert!(
            line_height.is_finite() && line_height > 0.0,
            "Invalid line height"
        );
        Self {
            line_height,
            line_count: 0,
            blocks: Vec::new(),
            prefix: vec![0.0],
            revision: 0,
        }
    }

    pub fn line_height(&self) -> f32 {
        self.line_height
    }

    pub fn line_count(&self) -> usize {
        self.line_count
    }

    pub fn revision(&self) -> u64 {
        self.revision
    }

    pub fn set_line_height(&mut self, px: f32) {
        assert!(px.is_finite() && px > 0.0, "Invalid line height");
        if (px - self.line_height).abs() > f32::EPSILON {
            self.line_height = px;
            if self.blocks.iter().any(|b| b.text_height.is_some()) {
                self.rebuild_prefix();
            }
            self.revision += 1;
        }
    }

    pub fn set_line_count(&mut self, count: usize) {
        if count == self.line_count {
            return;
        }
        self.line_count = count;
        let had_blocks = !self.blocks.is_empty();
        self.blocks.retain(|b| b.line < count);
        self.rebuild_prefix();
        if had_blocks {
            self.revision += 1;
        }
    }

    pub fn set_blocks(&mut self, entries: &[BlockEntry]) {
        let mut merged: BTreeMap<usize, BlockEntry> = BTreeMap::new();
        for &e in entries {
            if !e.above.is_finite() || e.above < 0.0 || !e.below.is_finite() || e.below < 0.0 {
                continue;
            }
            if e.line >= self.line_count {
                continue;
            }
            let slot = merged.entry(e.line).or_insert(BlockEntry {
                line: e.line,
                above: 0.0,
                below: 0.0,
                text_height: None,
            });
            slot.above += e.above;
            slot.below += e.below;
        }
        // Preserve existing custom text heights.
        for &old in &self.blocks {
            if let Some(th) = old.text_height {
                let slot = merged.entry(old.line).or_insert(BlockEntry {
                    line: old.line,
                    above: 0.0,
                    below: 0.0,
                    text_height: None,
                });
                slot.text_height = Some(th);
            }
        }
        let next: Vec<BlockEntry> = merged
            .into_values()
            .filter(|e| e.above != 0.0 || e.below != 0.0 || e.text_height.is_some())
            .collect();
        if next == self.blocks {
            return;
        }
        self.blocks = next;
        self.rebuild_prefix();
        self.revision += 1;
    }

    pub fn set_text_heights(&mut self, entries: &[(usize, f32)]) {
        let mut merged: BTreeMap<usize, BlockEntry> = BTreeMap::new();
        for &old in &self.blocks {
            if old.above != 0.0 || old.below != 0.0 {
                merged.insert(
                    old.line,
                    BlockEntry {
                        line: old.line,
                        above: old.above,
                        below: old.below,
                        text_height: None,
                    },
                );
            }
        }
        for &(line, height) in entries {
            if line >= self.line_count
                || !height.is_finite()
                || height <= 0.0
                || (height - self.line_height).abs() <= f32::EPSILON
            {
                continue;
            }
            let slot = merged.entry(line).or_insert(BlockEntry {
                line,
                above: 0.0,
                below: 0.0,
                text_height: None,
            });
            slot.text_height = Some(height);
        }
        let next: Vec<BlockEntry> = merged.into_values().collect();
        if next == self.blocks {
            return;
        }
        self.blocks = next;
        self.rebuild_prefix();
        self.revision += 1;
    }

    pub fn text_height(&self, line: usize) -> f32 {
        let idx = self.lower_bound(line);
        self.blocks
            .get(idx)
            .filter(|e| e.line == line)
            .and_then(|e| e.text_height)
            .unwrap_or(self.line_height)
    }

    pub fn block_above(&self, line: usize) -> f32 {
        let idx = self.lower_bound(line);
        self.blocks
            .get(idx)
            .filter(|e| e.line == line)
            .map(|e| e.above)
            .unwrap_or(0.0)
    }

    pub fn block_below(&self, line: usize) -> f32 {
        let idx = self.lower_bound(line);
        self.blocks
            .get(idx)
            .filter(|e| e.line == line)
            .map(|e| e.below)
            .unwrap_or(0.0)
    }

    /// Top y-coordinate of line `line`'s slot (including `above` widgets).
    pub fn line_start(&self, line: usize) -> f32 {
        let idx = self.lower_bound(line);
        (line as f32) * self.line_height + self.prefix[idx]
    }

    /// Top y-coordinate of line `line`'s text region.
    pub fn line_top(&self, line: usize) -> f32 {
        self.line_start(line) + self.block_above(line)
    }

    pub fn total_height(&self) -> f32 {
        (self.line_count as f32) * self.line_height + self.prefix[self.blocks.len()]
    }

    /// Inverse of `line_top`: map vertical offset `y` to `(line, region)`.
    pub fn line_at_height(&self, y: f32) -> (usize, LineRegion) {
        if self.line_count == 0 {
            return (0, LineRegion::Text);
        }
        if y < 0.0 {
            return (
                0,
                if self.block_above(0) > 0.0 {
                    LineRegion::Above
                } else {
                    LineRegion::Text
                },
            );
        }
        if y >= self.total_height() {
            return (self.line_count - 1, LineRegion::Text);
        }

        let mut low = 0usize;
        let mut high = self.blocks.len();
        while low < high {
            let mid = low + (high - low) / 2;
            let start = (self.blocks[mid].line as f32) * self.line_height + self.prefix[mid];
            if start <= y {
                low = mid + 1;
            } else {
                high = mid;
            }
        }
        if let Some(index) = low.checked_sub(1) {
            let entry = &self.blocks[index];
            let start = (entry.line as f32) * self.line_height + self.prefix[index];
            if y < start + entry.above {
                return (entry.line, LineRegion::Above);
            }
            let h = entry.text_height.unwrap_or(self.line_height);
            if y < start + entry.above + h {
                return (entry.line, LineRegion::Text);
            }
            if y < start + entry.above + h + entry.below {
                return (entry.line, LineRegion::Below);
            }
        }
        let line =
            (((y - self.prefix[low]) / self.line_height).floor() as usize).min(self.line_count - 1);
        (line, LineRegion::Text)
    }

    pub fn max_scroll(&self, viewport_height: f32) -> f32 {
        (self.total_height() - viewport_height.max(0.0)).max(0.0)
    }

    pub fn clamp_scroll(&self, scroll_top: f32, viewport_height: f32) -> f32 {
        scroll_top.clamp(0.0, self.max_scroll(viewport_height))
    }

    /// Visible line range `[from_line, to_line)` for `[scroll_top, scroll_top + viewport_height)`.
    pub fn visible_range(&self, scroll_top: f32, viewport_height: f32) -> (usize, usize) {
        if self.line_count == 0 {
            return (0, 0);
        }
        let (from_line, _) = self.line_at_height(scroll_top.max(0.0));
        let (last_line, _) = self.line_at_height((scroll_top + viewport_height.max(0.0)).max(0.0));
        let to_line = (last_line + 1).max(from_line).min(self.line_count);
        (from_line, to_line)
    }

    fn lower_bound(&self, line: usize) -> usize {
        self.blocks.partition_point(|e| e.line < line)
    }

    fn rebuild_prefix(&mut self) {
        self.prefix.clear();
        self.prefix.reserve(self.blocks.len() + 1);
        self.prefix.push(0.0);
        for e in &self.blocks {
            let prev = *self.prefix.last().unwrap_or(&0.0);
            let delta =
                e.above + e.below + e.text_height.map(|h| h - self.line_height).unwrap_or(0.0);
            self.prefix.push(prev + delta);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn line_at_height_inverts_line_top() {
        let mut hm = Heightmap::new(18.0);
        hm.set_line_count(20);
        hm.set_blocks(&[
            BlockEntry {
                line: 2,
                above: 10.0,
                below: 6.0,
                text_height: None,
            },
            BlockEntry {
                line: 7,
                above: 0.0,
                below: 24.0,
                text_height: None,
            },
        ]);
        hm.set_text_heights(&[(5, 30.0)]);

        for l in 0..20 {
            let top = hm.line_top(l);
            assert_eq!(hm.line_at_height(top), (l, LineRegion::Text));
        }
        assert_eq!(
            hm.line_at_height(hm.line_start(2) + 2.0),
            (2, LineRegion::Above)
        );
        assert_eq!(
            hm.line_at_height(hm.line_top(2) + 19.0),
            (2, LineRegion::Below)
        );
        let (from, to) = hm.visible_range(0.0, 100.0);
        assert_eq!(from, 0);
        assert!(to <= 20 && to > from);
    }
}
