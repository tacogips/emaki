//! Uniform-grid indexing for world-space rectangles.

use std::collections::{BTreeMap, BTreeSet};

pub const CELL_SIZE: f64 = 256.0;
const MAX_CELLS: u64 = 4096;
type Cell = (i32, i32);

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct WorldRect {
    pub min_x: f64,
    pub min_y: f64,
    pub max_x: f64,
    pub max_y: f64,
}

impl WorldRect {
    #[must_use]
    pub fn from_xywh(x: f64, y: f64, w: f64, h: f64) -> Self {
        if ![x, y, w, h].iter().all(|value| value.is_finite()) {
            return Self {
                min_x: f64::NAN,
                min_y: f64::NAN,
                max_x: f64::NAN,
                max_y: f64::NAN,
            };
        }
        Self {
            min_x: x.min(x + w),
            min_y: y.min(y + h),
            max_x: x.max(x + w),
            max_y: y.max(y + h),
        }
    }

    #[must_use]
    pub fn from_points(pts: &[(f64, f64)]) -> Option<Self> {
        let &(x, y) = pts.first()?;
        if !pts.iter().all(|(x, y)| x.is_finite() && y.is_finite()) {
            return None;
        }
        Some(
            pts.iter()
                .fold(Self::from_xywh(x, y, 0.0, 0.0), |rect, &(x, y)| {
                    rect.union(Self::from_xywh(x, y, 0.0, 0.0))
                }),
        )
    }

    #[must_use]
    pub fn expand(self, pad: f64) -> Self {
        Self {
            min_x: self.min_x - pad,
            min_y: self.min_y - pad,
            max_x: self.max_x + pad,
            max_y: self.max_y + pad,
        }
    }
    #[must_use]
    pub fn intersects(self, other: Self) -> bool {
        self.min_x <= other.max_x
            && self.max_x >= other.min_x
            && self.min_y <= other.max_y
            && self.max_y >= other.min_y
    }
    #[must_use]
    pub fn contains_point(self, x: f64, y: f64) -> bool {
        x >= self.min_x && x <= self.max_x && y >= self.min_y && y <= self.max_y
    }
    #[must_use]
    pub fn union(self, other: Self) -> Self {
        Self {
            min_x: self.min_x.min(other.min_x),
            min_y: self.min_y.min(other.min_y),
            max_x: self.max_x.max(other.max_x),
            max_y: self.max_y.max(other.max_y),
        }
    }
    #[must_use]
    pub fn width(self) -> f64 {
        self.max_x - self.min_x
    }
    #[must_use]
    pub fn height(self) -> f64 {
        self.max_y - self.min_y
    }
    fn valid(self) -> bool {
        self.min_x.is_finite()
            && self.min_y.is_finite()
            && self.max_x.is_finite()
            && self.max_y.is_finite()
            && self.min_x <= self.max_x
            && self.min_y <= self.max_y
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct SpatialEntry {
    pub id: String,
    pub z: String,
    pub rect: WorldRect,
}

#[derive(Debug, Default, Clone)]
pub struct SpatialIndex {
    cells: BTreeMap<Cell, Vec<String>>,
    entries: BTreeMap<String, SpatialEntry>,
    entry_cells: BTreeMap<String, Vec<Cell>>,
    oversized: BTreeSet<String>,
}

// None means the rectangle is too large or far away for bounded grid enumeration.
fn cells_for(rect: WorldRect) -> Option<Vec<Cell>> {
    let coords = [rect.min_x, rect.min_y, rect.max_x, rect.max_y].map(|v| (v / CELL_SIZE).floor());
    if coords
        .iter()
        .any(|&v| v < f64::from(i32::MIN) || v > f64::from(i32::MAX))
    {
        return None;
    }
    let [min_x, min_y, max_x, max_y] = coords.map(|v| v as i32);
    let width = (i64::from(max_x) - i64::from(min_x) + 1) as u64;
    let height = (i64::from(max_y) - i64::from(min_y) + 1) as u64;
    if width.saturating_mul(height) > MAX_CELLS {
        return None;
    }
    let mut cells = Vec::new();
    for x in min_x..=max_x {
        for y in min_y..=max_y {
            cells.push((x, y));
        }
    }
    Some(cells)
}

impl SpatialIndex {
    #[must_use]
    pub fn new() -> Self {
        Self::default()
    }
    pub fn clear(&mut self) {
        self.cells.clear();
        self.entries.clear();
        self.entry_cells.clear();
        self.oversized.clear();
    }
    #[must_use]
    pub fn len(&self) -> usize {
        self.entries.len()
    }
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }
    pub fn upsert(&mut self, id: String, z: String, rect: WorldRect) {
        if !rect.valid() {
            return;
        }
        self.remove(&id);
        if let Some(cells) = cells_for(rect) {
            for cell in &cells {
                self.cells.entry(*cell).or_default().push(id.clone());
            }
            self.entry_cells.insert(id.clone(), cells);
        } else {
            self.oversized.insert(id.clone());
        }
        self.entries
            .insert(id.clone(), SpatialEntry { id, z, rect });
    }
    pub fn remove(&mut self, id: &str) -> bool {
        if let Some(cells) = self.entry_cells.remove(id) {
            for cell in cells {
                if let Some(bucket) = self.cells.get_mut(&cell) {
                    bucket.retain(|candidate| candidate != id);
                    if bucket.is_empty() {
                        self.cells.remove(&cell);
                    }
                }
            }
        }
        self.oversized.remove(id);
        self.entries.remove(id).is_some()
    }
    #[must_use]
    pub fn get(&self, id: &str) -> Option<&SpatialEntry> {
        self.entries.get(id)
    }
    pub fn rebuild<I: IntoIterator<Item = SpatialEntry>>(&mut self, items: I) {
        self.clear();
        for entry in items {
            self.upsert(entry.id, entry.z, entry.rect);
        }
    }
    #[must_use]
    pub fn query_rect(&self, rect: WorldRect) -> Vec<String> {
        if !rect.valid() {
            return Vec::new();
        }
        let mut ids = BTreeSet::new();
        if let Some(cells) = cells_for(rect) {
            ids.extend(self.oversized.iter());
            for cell in cells {
                if let Some(bucket) = self.cells.get(&cell) {
                    ids.extend(bucket);
                }
            }
        } else {
            ids.extend(self.entries.keys());
        }
        let mut matches: Vec<_> = ids
            .into_iter()
            .filter_map(|id| self.entries.get(id))
            .filter(|entry| entry.rect.intersects(rect))
            .collect();
        matches.sort_unstable_by(|a, b| (&a.z, &a.id).cmp(&(&b.z, &b.id)));
        matches.into_iter().map(|entry| entry.id.clone()).collect()
    }
    #[must_use]
    pub fn query_point(&self, x: f64, y: f64, pad: f64) -> Vec<String> {
        if !x.is_finite() || !y.is_finite() || !pad.is_finite() || pad < 0.0 {
            return Vec::new();
        }
        self.query_rect(WorldRect::from_xywh(x, y, 0.0, 0.0).expand(pad))
    }
    #[must_use]
    pub fn content_bounds(&self) -> Option<WorldRect> {
        self.entries
            .values()
            .map(|entry| entry.rect)
            .reduce(WorldRect::union)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn random(seed: &mut u64) -> f64 {
        *seed = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        ((*seed >> 32) % 4000) as f64 - 2000.0
    }
    #[test]
    fn spatial_matches_brute_force() {
        let mut seed = 7;
        let mut index = SpatialIndex::new();
        for i in 0..300 {
            let (x, y) = (random(&mut seed), random(&mut seed));
            let w = if i % 9 == 0 {
                0.0
            } else {
                random(&mut seed).abs()
            };
            let h = if i % 11 == 0 {
                0.0
            } else {
                random(&mut seed).abs()
            };
            index.upsert(
                format!("id{i:03}"),
                format!("{}", i % 7),
                WorldRect::from_xywh(x, y, w, h),
            );
        }
        index.upsert(
            "huge".into(),
            "0".into(),
            WorldRect::from_xywh(-1e20, -1e20, 2e20, 2e20),
        );
        for _ in 0..100 {
            let rect = WorldRect::from_xywh(
                random(&mut seed),
                random(&mut seed),
                random(&mut seed).abs(),
                random(&mut seed).abs(),
            );
            let mut expected: Vec<_> = index
                .entries
                .values()
                .filter(|e| e.rect.intersects(rect))
                .collect();
            expected.sort_unstable_by(|a, b| (&a.z, &a.id).cmp(&(&b.z, &b.id)));
            assert_eq!(
                index.query_rect(rect),
                expected.iter().map(|e| e.id.clone()).collect::<Vec<_>>()
            );
        }
        assert_eq!(
            index
                .query_rect(WorldRect::from_xywh(-1e21, -1e21, 2e21, 2e21))
                .len(),
            301
        );
    }
    #[test]
    fn spatial_updates_boundaries_and_invalid_rectangles() {
        let mut index = SpatialIndex::new();
        index.upsert(
            "a".into(),
            "1".into(),
            WorldRect::from_xywh(-256.0, 0.0, 512.0, 0.0),
        );
        assert_eq!(index.query_point(-256.0, 0.0, 0.0), ["a"]);
        assert_eq!(index.query_point(256.0, 0.0, 0.0), ["a"]);
        index.upsert(
            "a".into(),
            "1".into(),
            WorldRect::from_xywh(1000.0, 0.0, 2.0, 2.0),
        );
        assert!(index.query_point(0.0, 0.0, 0.0).is_empty());
        index.upsert(
            "bad".into(),
            "0".into(),
            WorldRect {
                min_x: f64::NAN,
                min_y: 0.0,
                max_x: 1.0,
                max_y: 1.0,
            },
        );
        assert!(index.query_point(f64::INFINITY, 0.0, 0.0).is_empty());
        index.upsert(
            "bad-width".into(),
            "0".into(),
            WorldRect::from_xywh(0.0, 0.0, f64::NAN, 1.0),
        );
        assert_eq!(index.len(), 1);
        assert!(index.remove("a"));
        assert!(index.is_empty());
        assert!(index.query_point(1000.0, 0.0, 0.0).is_empty());
    }
}
