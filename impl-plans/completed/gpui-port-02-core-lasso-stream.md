# gpui-port-02-core-lasso-stream

- **planId**: `gpui-port-02-core-lasso-stream` · **planPath**: `impl-plans/active/gpui-port-02-core-lasso-stream.md`
- **Wave**: 1 · **dependsOn**: none
- **Design**: §2 (matrix rows Lasso/Chat), §3.3 (integer lasso px), §3.6 (lasso contract), §3.9 (stream). Lean sources: `proofs/Emaki/Lasso.lean`, `proofs/Emaki/PageView.lean` (`isSentenceEnd`, `scanSentenceStart`, `scanSentenceEnd`, `expandToSentence`), `proofs/Emaki/Chat.lean`.

## Intent & Context
Add the two missing pure modules to zero-dependency `emaki-core`, plus the module registration that later plans need:
- `lasso`: a port of `Lasso.lean` and `PageView.expandToSentence`, plus the Rust-only overlap predicate.
- `stream`: a one-to-one port of `Chat.lean` under domain-neutral names.
- Register `pub mod protocol;` as an **empty placeholder** so that plan 05 can own `protocol.rs` without touching `lib.rs`.

## Non-goals
- No GPUI code. No protocol logic (plan 05). No Lean changes (plan 06 adds the oracle subcommands). No third-party crates.

## File-level changes and pinned contracts
1. `crates/emaki-core/src/lib.rs`: add `pub mod lasso; pub mod protocol; pub mod stream;` in alphabetical order, plus re-exports `pub use lasso::{HitBox, LassoTarget, SelectionExtracted, SurfacePt, TargetKind};` and `pub use stream::{StreamEntry, StreamRole, StreamState};`. Change nothing else.
2. `crates/emaki-core/src/protocol.rs`: a placeholder containing only `//! Deterministic FrontendCommand → StatePatch / RenderFrame protocol (implemented by gpui-port-05).`
3. `crates/emaki-core/src/lasso.rs` (split into `lasso/sentence.rs` if it exceeds ~600 lines). **Pinned API, used by plans 06, 07, 10 and 15:**
   - `pub struct SurfacePt { pub x: i32, pub y: i32 }`
   - `pub struct HitBox { pub x0: i32, pub y0: i32, pub x1: i32, pub y1: i32 }` with `fn contains_pt(&self, p: SurfacePt) -> bool` (inclusive bounds, like Lean `containsPt`)
   - `pub enum TargetKind { TextSpan { block_id: u64, from: usize, to: usize }, MediaElement { id: u64 } }` (`from`/`to` are **block-relative UTF-8 byte offsets**)
   - `pub struct LassoTarget { pub hit_box: HitBox, pub kind: TargetKind }`
   - `pub fn is_valid_polygon(poly: &[SurfacePt]) -> bool` (`len >= 3`)
   - `pub fn overlaps(poly: &[SurfacePt], b: &HitBox) -> bool`: true if (a) any box corner or the centre is inside the polygon by the even-odd rule, or (b) any polygon vertex is in the box, or (c) any polygon edge intersects any box edge. Use exact integer cross-product arithmetic in `i64`, with no floats.
   - `pub fn filter_hits_with(poly, targets: &[LassoTarget], overlaps: impl Fn(&[SurfacePt], &HitBox) -> bool) -> Vec<LassoTarget>` (Lean `filterHits`; empty if the polygon is invalid; keeps input order) and `pub fn filter_hits(poly, targets) -> Vec<LassoTarget>` using `overlaps`.
   - `pub fn extract_media_ids(hits: &[LassoTarget]) -> Vec<u64>` (order preserved, like Lean `filterMap`)
   - `pub fn expand_to_sentence(text: &str, from: usize, to: usize) -> (usize, usize)`: byte-offset version of Lean `expandToSentence`. Convert to char indices internally, apply the Lean algorithm exactly (terminators `. ! ? 。 ！ ？ \n`), then convert back to byte offsets. Out-of-range inputs are clamped the same way as in Lean.
   - `pub fn expand_block_hit(block_text: &str, from: usize, to: usize) -> (usize, usize)` (= `expand_to_sentence`)
   - `pub struct SelectionExtracted { pub text_ranges: Vec<(u64, std::ops::Range<usize>)>, pub expanded_text: String, pub media_elements: Vec<u64>, pub crop_box: Option<HitBox> }`
   - `pub fn select(poly, targets, mut block_text: impl FnMut(u64) -> Option<String>) -> Option<SelectionExtracted>`. Steps: filter hits; group text hits by `block_id` in first-appearance order; for each block take `[min from, max to)`, expand it with `expand_block_hit`, and append the expanded slice to `expanded_text` (blocks joined with `"\n"`). Media IDs come from `extract_media_ids`. `crop_box` is the bounding box of all hit boxes (`None` if there are no hits). Return **`None` if any `block_text` call returns `None`**; plan 10 relies on this. An invalid polygon gives `Some` with empty fields.
4. `crates/emaki-core/src/stream.rs`. **Pinned API, used by plans 05, 06 and 14:**
   - `pub enum StreamRole { System, User, Assistant }`
   - `pub struct StreamEntry { pub id: u64, pub role: StreamRole, pub content: String, pub streaming: bool }`
   - `pub struct StreamState { pub entries: Vec<StreamEntry>, pub next_id: u64, pub composer: String, pub selection: crate::doc::Selection, pub nav_index: Option<usize>, pub vim_mode: crate::vim::VimMode }` with `Default`.
   - These methods mirror Lean exactly: `edit_composer(&mut self, edit: &crate::doc::Edit, next_sel: Selection)` (applies only to the composer and never touches entries); `submit_composer(&mut self) -> Option<u64>` (follow Lean `submitComposer` exactly, including the empty-composer case); `start_stream(&mut self) -> u64` (`startAssistantStream`); `append_stream_by_id(&mut self, id: u64, chunk: &str)` (appends only if the entry is `streaming`); `finish_stream_by_id(&mut self, id: u64)`; `navigate_history(&mut self, idx: usize)` (no-op when empty; otherwise clamps to `len-1` and sets `vim_mode = Normal`).
   - `pub fn is_well_formed(&self) -> bool` (ids < `next_id`, ids unique, selection within composer bounds).

## Patterns to imitate
- Module style and inline `#[cfg(test)] mod tests` in `crates/emaki-core/src/doc.rs`; `Edit`/`Selection` usage in `crates/emaki-core/src/editor.rs:apply_edit`.

## Pitfalls
- Lean works in char indices and Rust in bytes. `expand_to_sentence` must return char boundaries. Test with CJK and emoji.
- The `overlaps` edge cases: a polygon entirely inside a big box (vertex-in-box), a box entirely inside the polygon (corner-in-polygon), and crossing without either containing the other (edge intersection). Collinear or touching edges count as an intersection.
- Do not dedupe or reorder hits; Lean `filter` preserves order.
- `append_stream_by_id` on a finished or unknown id is a no-op, never a panic.
- Never `unwrap` on user-derived indices. clippy is `deny(all)`.

## Tests (input → expected)
- A 2-vertex polygon → `filter_hits` is empty; `select` gives `Some` with empty fields.
- A small triangle inside box (0,0,100,100) → hit. A large square around box (10,10,20,20) → hit. A thin diagonal crossing the box with no vertex inside → hit. A disjoint polygon → no hit.
- `expand_to_sentence("One. Two.", 0, 4) == (0, 4)`; `("One. Two.", 6, 7) == (4, 9)` (follow the Lean algorithm; confirm the exact value against `PageView.lean`); `"今日は。晴れ！"` with a range inside the second sentence → the bytes of the second sentence.
- `select` over two blocks where `block_text` returns `None` for one → `None`.
- Stream: start, append "a", finish, append "b" → content "a". Two concurrent streams receive appends only by id. Submit with an empty composer → matches Lean. `is_well_formed` holds after every op in a random sequence of 200 ops (fixed seed; hand-written xorshift, no crates).

## Verification (each must exit 0)
- `mise run check`
- `mise x -- rustfmt --edition 2024 --check crates/emaki-core/src/lib.rs crates/emaki-core/src/lasso.rs crates/emaki-core/src/stream.rs crates/emaki-core/src/protocol.rs` (plus any `lasso/*.rs`) → no diff (blocking).
- `mise x -- cargo nextest run -p emaki-core -E 'test(/lasso|stream/)'` → new tests pass (blocking).
- `mise run clippy-core` → **advisory**. It blocks only on diagnostics in this plan's own writePaths. Diagnostics in sibling files are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide `verify:fast`.
- `wc -l crates/emaki-core/src/lasso.rs crates/emaki-core/src/stream.rs` → each < 1000.

## Done criteria
- The pinned signatures exist exactly as written (other plans compile against them). Tests pass. `protocol.rs` is the placeholder only. The progress log has hashes.

## Progress Log
(worker appends here)

- 2026-11-30: Implemented the pinned lasso and stream APIs, module exports, and protocol placeholder. Existing Lean models specify filtering, expansion, and stream behavior; Rust tests exercise the ports and Rust-only geometry. Exact cross products use i128 intermediates because i32 coordinate differences can overflow i64 products.
- Scoped checks on the shared moving tree: `mise run check`, scoped rustfmt check, and focused nextest (5 passed) succeeded; `mise run verify:fast` passed (25 tests). Logs and pre-edit hashes are under `tmp/gpui-port-20261130/gpui-port-02-core-lasso-stream/`. Formal review and serial post-wave verification remain downstream.
- Source SHA-256: `lib.rs` 2e637ccdcfa043fdbe9041ca02067bdcedf6e84b1efb06d69076513158741229; `lasso.rs` 3dbb7974be22d3f5d93264345e3e1d0dd65eb0a8d65040cd3f98907fad0fbf8f; `stream.rs` 1ac1c80ea6008296588958c577509c133c65a770d12de7eedd6f6707448cd4dd; `protocol.rs` 75905c47a734abb4d233ea49d272de730a6d69e2760d3ddc8e98f4bc391b16e5.
