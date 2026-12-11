//! Two-key text shaping & line-wrap cache with epoch + byte-budget eviction.
//!
//! Informed by Anomaly's `rune-text/src/layout/cache.rs` and
//! `research/28-resize-rewrap.md`:
//! - **Shape key** hashes `(text, font_key, runs)` independently of wrap width,
//!   so live window resizes reuse shaped lines without re-shaping.
//! - **Layout key** hashes `(shape_key, wrap_width_px)` to reuse wrapped lines
//!   across scroll, hover, and cursor-blink frames.

use std::collections::HashMap;
use std::hash::{Hash, Hasher};
use std::rc::Rc;

use gpui::{Pixels, ShapedLine, SharedString, TextRun, Window, WrappedLine};

/// Default per-surface byte budget (2 MiB).
pub const DEFAULT_TEXT_CACHE_BYTES: usize = 2 * 1024 * 1024;
/// Frames an unused entry is kept before becoming eligible for budget eviction.
const GRACE_EPOCHS: u64 = 2;

struct CachedShaped {
    line: ShapedLine,
    bytes: usize,
    last_epoch: u64,
}

struct CachedWrapped {
    line: Rc<WrappedLine>,
    bytes: usize,
    last_epoch: u64,
}

/// Per-surface cache of shaped and wrapped GPUI text lines.
pub struct TextShapeCache {
    shaped: HashMap<u64, CachedShaped>,
    wrapped: HashMap<u64, CachedWrapped>,
    total_bytes: usize,
    max_bytes: usize,
    epoch: u64,
}

impl Default for TextShapeCache {
    fn default() -> Self {
        Self::with_budget(DEFAULT_TEXT_CACHE_BYTES)
    }
}

impl std::fmt::Debug for TextShapeCache {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TextShapeCache")
            .field("shaped_entries", &self.shaped.len())
            .field("wrapped_entries", &self.wrapped.len())
            .field("total_bytes", &self.total_bytes)
            .field("max_bytes", &self.max_bytes)
            .field("epoch", &self.epoch)
            .finish()
    }
}

impl TextShapeCache {
    /// Creates a cache bounded to `max_bytes` of estimated entry heap usage.
    #[must_use]
    pub fn with_budget(max_bytes: usize) -> Self {
        Self {
            shaped: HashMap::new(),
            wrapped: HashMap::new(),
            total_bytes: 0,
            max_bytes,
            epoch: 0,
        }
    }

    /// Advances the frame epoch. Call once at the start of `prepaint`.
    pub fn begin_frame(&mut self) {
        self.epoch = self.epoch.wrapping_add(1);
    }

    /// Drops all cached entries.
    pub fn clear(&mut self) {
        self.shaped.clear();
        self.wrapped.clear();
        self.total_bytes = 0;
    }

    /// Returns an unwrapped [`ShapedLine`] cached by `(text, font_key, runs)`.
    pub fn get_or_shape_line(
        &mut self,
        text: &str,
        font_size: Pixels,
        font_key: u64,
        runs: &[TextRun],
        window: &Window,
    ) -> ShapedLine {
        let key = shape_key(text, font_key, runs);
        if let Some(entry) = self.shaped.get_mut(&key) {
            entry.last_epoch = self.epoch;
            return entry.line.clone();
        }
        let line = window.text_system().shape_line(
            SharedString::from(text.to_owned()),
            font_size,
            runs,
            None,
        );
        let bytes = estimate_line_bytes(text.len(), runs.len());
        self.insert_shaped(key, line.clone(), bytes);
        line
    }

    /// Returns a wrapped [`WrappedLine`] cached by `(shape_key, wrap_width_px)`.
    pub fn get_or_shape_wrapped(
        &mut self,
        text: &str,
        font_size: Pixels,
        font_key: u64,
        runs: &[TextRun],
        wrap_width: Option<Pixels>,
        window: &Window,
    ) -> Option<Rc<WrappedLine>> {
        let skey = shape_key(text, font_key, runs);
        let wrap_px = wrap_width.map(|w| f32::from(w).to_bits());
        let lkey = layout_key(skey, wrap_px);
        if let Some(entry) = self.wrapped.get_mut(&lkey) {
            entry.last_epoch = self.epoch;
            return Some(Rc::clone(&entry.line));
        }
        let shaped = window
            .text_system()
            .shape_text(
                SharedString::from(text.to_owned()),
                font_size,
                runs,
                wrap_width,
                None,
            )
            .ok()?;
        let line = Rc::new(shaped.into_iter().next()?);
        let bytes = estimate_line_bytes(text.len(), runs.len()).saturating_mul(2);
        self.insert_wrapped(lkey, Rc::clone(&line), bytes);
        Some(line)
    }

    fn insert_shaped(&mut self, key: u64, line: ShapedLine, bytes: usize) {
        if let Some(old) = self.shaped.insert(
            key,
            CachedShaped {
                line,
                bytes,
                last_epoch: self.epoch,
            },
        ) {
            self.total_bytes = self.total_bytes.saturating_sub(old.bytes);
        }
        self.total_bytes = self.total_bytes.saturating_add(bytes);
    }

    fn insert_wrapped(&mut self, key: u64, line: Rc<WrappedLine>, bytes: usize) {
        if let Some(old) = self.wrapped.insert(
            key,
            CachedWrapped {
                line,
                bytes,
                last_epoch: self.epoch,
            },
        ) {
            self.total_bytes = self.total_bytes.saturating_sub(old.bytes);
        }
        self.total_bytes = self.total_bytes.saturating_add(bytes);
    }

    /// Evicts stale entries older than `GRACE_EPOCHS` when above `max_bytes`.
    pub fn evict_stale(&mut self) {
        if self.total_bytes <= self.max_bytes {
            return;
        }
        let current = self.epoch;
        let mut stale_wrapped: Vec<(u64, u64, usize)> = self
            .wrapped
            .iter()
            .filter(|(_, e)| current.wrapping_sub(e.last_epoch) > GRACE_EPOCHS)
            .map(|(&k, e)| (k, e.last_epoch, e.bytes))
            .collect();
        stale_wrapped.sort_by_key(|&(_, ep, _)| ep);
        for (k, _, b) in stale_wrapped {
            if self.total_bytes <= self.max_bytes {
                break;
            }
            if self.wrapped.remove(&k).is_some() {
                self.total_bytes = self.total_bytes.saturating_sub(b);
            }
        }
        if self.total_bytes <= self.max_bytes {
            return;
        }
        let mut stale_shaped: Vec<(u64, u64, usize)> = self
            .shaped
            .iter()
            .filter(|(_, e)| current.wrapping_sub(e.last_epoch) > GRACE_EPOCHS)
            .map(|(&k, e)| (k, e.last_epoch, e.bytes))
            .collect();
        stale_shaped.sort_by_key(|&(_, ep, _)| ep);
        for (k, _, b) in stale_shaped {
            if self.total_bytes <= self.max_bytes {
                break;
            }
            if self.shaped.remove(&k).is_some() {
                self.total_bytes = self.total_bytes.saturating_sub(b);
            }
        }
    }

    #[must_use]
    pub fn total_bytes(&self) -> usize {
        self.total_bytes
    }

    #[must_use]
    pub fn len(&self) -> usize {
        self.shaped.len() + self.wrapped.len()
    }

    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.shaped.is_empty() && self.wrapped.is_empty()
    }
}

/// Computes the wrap-independent shape cache key for a single line.
#[must_use]
pub fn shape_key(text: &str, font_key: u64, runs: &[TextRun]) -> u64 {
    let mut h = std::collections::hash_map::DefaultHasher::new();
    text.hash(&mut h);
    font_key.hash(&mut h);
    runs.len().hash(&mut h);
    for run in runs {
        run.len.hash(&mut h);
        run.font.hash(&mut h);
        hash_hsla(&mut h, run.color);
        if let Some(bg) = run.background_color {
            1u8.hash(&mut h);
            hash_hsla(&mut h, bg);
        } else {
            0u8.hash(&mut h);
        }
        if let Some(u) = run.underline {
            1u8.hash(&mut h);
            f32::from(u.thickness).to_bits().hash(&mut h);
            u.wavy.hash(&mut h);
            if let Some(c) = u.color {
                1u8.hash(&mut h);
                hash_hsla(&mut h, c);
            } else {
                0u8.hash(&mut h);
            }
        } else {
            0u8.hash(&mut h);
        }
        if let Some(s) = run.strikethrough {
            1u8.hash(&mut h);
            f32::from(s.thickness).to_bits().hash(&mut h);
            if let Some(c) = s.color {
                1u8.hash(&mut h);
                hash_hsla(&mut h, c);
            } else {
                0u8.hash(&mut h);
            }
        } else {
            0u8.hash(&mut h);
        }
    }
    h.finish()
}

/// Computes the wrap-dependent layout key from a [`shape_key`] and wrap width bits.
#[must_use]
pub fn layout_key(skey: u64, wrap_width_bits: Option<u32>) -> u64 {
    let mut h = std::collections::hash_map::DefaultHasher::new();
    skey.hash(&mut h);
    wrap_width_bits.hash(&mut h);
    h.finish()
}

fn hash_hsla(h: &mut impl Hasher, c: gpui::Hsla) {
    c.h.to_bits().hash(h);
    c.s.to_bits().hash(h);
    c.l.to_bits().hash(h);
    c.a.to_bits().hash(h);
}

fn estimate_line_bytes(text_len: usize, run_count: usize) -> usize {
    256usize
        .saturating_add(text_len.saturating_mul(64))
        .saturating_add(run_count.saturating_mul(48))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shape_key_is_independent_of_wrap_width_and_sensitive_to_runs() {
        let run_a = TextRun {
            len: 5,
            ..TextRun::default()
        };
        let mut run_b = run_a.clone();
        run_b.color = gpui::hsla(0.5, 0.5, 0.5, 1.0);
        let k1 = shape_key("hello", 42, &[run_a]);
        let k2 = shape_key("hello", 42, &[run_b]);
        assert_ne!(k1, k2);
        let l1 = layout_key(k1, Some(200.0f32.to_bits()));
        let l2 = layout_key(k1, Some(300.0f32.to_bits()));
        assert_ne!(l1, l2);
    }

    #[test]
    fn evict_stale_preserves_recent_epochs_and_reclaims_old_entries() {
        let mut cache = TextShapeCache::with_budget(500);
        cache.begin_frame(); // epoch 1
        cache.insert_shaped(1, ShapedLine::default(), 400);
        cache.begin_frame(); // epoch 2
        cache.insert_shaped(2, ShapedLine::default(), 400);
        // Both are within GRACE_EPOCHS of epoch 2 -> neither evicted yet.
        cache.evict_stale();
        assert_eq!(cache.len(), 2);

        cache.begin_frame(); // epoch 3
        cache.begin_frame(); // epoch 4 -> key 1 is now 3 epochs old (> GRACE_EPOCHS)
        cache.evict_stale();
        assert_eq!(cache.len(), 1);
        assert!(cache.shaped.contains_key(&2));
        assert_eq!(cache.total_bytes(), 400);
    }
}
