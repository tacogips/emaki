# diagram-05-spatial-index

- **planId**: `diagram-05-spatial-index` · **planPath**: `impl-plans/active/diagram-05-spatial-index.md` · **Wave** 2 · **dependsOn**: `diagram-01-workspace-scaffold`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §6.3. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Implement the pure uniform-grid spatial hash index (`crates/emaki-diagram-core/src/spatial.rs`) used for O(visible) viewport culling, local hit-test candidate filtering, and marquee selection. Completely self-contained so it runs in parallel with plans 03 and 04 in Wave 2.

## Non-goals
- No dependency on `shape.rs`, `model.rs`, or GPUI.
- No R-tree or third-party spatial crate.

## File-level changes
1. `crates/emaki-diagram-core/src/spatial.rs`:
   - `pub const CELL_SIZE: f64 = 256.0;`
   - `#[derive(Debug, Clone, Copy, PartialEq)] pub struct WorldRect { pub min_x: f64, pub min_y: f64, pub max_x: f64, pub max_y: f64 }`
     - Methods: `from_xywh(x, y, w, h)`, `from_points(pts: &[(f64, f64)]) -> Option<Self>`, `expand(self, pad: f64) -> Self`, `intersects(self, other: Self) -> bool`, `contains_point(self, x: f64, y: f64) -> bool`, `union(self, other: Self) -> Self`, `width(self) -> f64`, `height(self) -> f64`.
   - `#[derive(Debug, Clone, PartialEq)] pub struct SpatialEntry { pub id: String, pub z: String, pub rect: WorldRect }`
   - `#[derive(Debug, Default, Clone)] pub struct SpatialIndex`:
     - Uniform grid `BTreeMap<(i32, i32), Vec<String>>` (or `HashMap` + sorted output) + `entries: BTreeMap<String, SpatialEntry>` + per-entry cell-range bookkeeping for fast `upsert` and `remove`.
     - Methods: `new()`, `clear()`, `len()`, `is_empty()`, `upsert(&mut self, id: String, z: String, rect: WorldRect)`, `remove(&mut self, id: &str) -> bool`, `get(&self, id: &str) -> Option<&SpatialEntry>`, `rebuild<I: IntoIterator<Item = SpatialEntry>>(&mut self, items: I)`, `query_rect(&self, rect: WorldRect) -> Vec<String>` (deduplicated IDs whose `entry.rect.intersects(rect)`, sorted in ascending `(z, id)` paint order), `query_point(&self, x: f64, y: f64, pad: f64) -> Vec<String>` (calls `query_rect` on point rect expanded by `pad`), `content_bounds(&self) -> Option<WorldRect>`.

## Pitfalls
- Guard against non-finite or huge coordinates (`NaN`/`Inf` rects must be ignored rather than creating infinite cell loops); cap cell span per single entry cleanly (or clamp cell coords to safe `i32` bounds).
- Handle negative coordinates with `floor(coord / CELL_SIZE)` so `-0.1` maps to cell `-1` and `0.1` maps to cell `0` with no seam gap.
- `query_rect` must NEVER return duplicate IDs even when an element spans multiple grid cells, and must sort results deterministically by `(z.as_str(), id.as_str())`.

## Test cases
- Equivalence property test: 300 deterministic seeded entries (positive, negative, zero-width lines, large spanning boxes) queried by 100 random rects -> `SpatialIndex::query_rect` matches brute-force filter sorted by `(z, id)` with 100% identity.
- Update/remove test: moving an entry across cell boundaries leaves no stale entries in old cells; removing an entry removes it from all queries.
- Boundary touch test: rects touching at exact cell boundary `256.0` and `-256.0` are found reliably.
- Non-finite rect does not panic or loop.

## Acceptance Criteria
1. `mise run check-pkg emaki-diagram-core` exits 0.
2. `mise x -- cargo nextest run -p emaki-diagram-core spatial` passes all tests.
3. `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` exits 0.
4. `crates/emaki-diagram-core/src/spatial.rs` is under 1000 lines.

## Verification
- `mise run check-pkg emaki-diagram-core` → exit 0.
- `mise x -- cargo nextest run -p emaki-diagram-core spatial` → exit 0.
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-05-spatial-index.md`

Implementation phase complete; scoped gates passed. Formal review and serial wave verification remain downstream. See the progress log for evidence.
