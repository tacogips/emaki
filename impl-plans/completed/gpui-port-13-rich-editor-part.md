# gpui-port-13-rich-editor-part

- **planId**: `gpui-port-13-rich-editor-part` · **planPath**: `impl-plans/active/gpui-port-13-rich-editor-part.md`
- **Wave (continuation run 2, session-996)**: 2, together with plan 12, after plan 08's A1 split (plans 03, 07 and 09 are accepted at 3871ea2). Import media types only through `crate::kit::media::*`. Previous header: **Wave**: 2 (continuation session-995) · **dependsOn**: `gpui-port-03-core-rich-media`, `gpui-port-07-gpui-text-foundation`, `gpui-port-08-gpui-media`, `gpui-port-09-draw-canvas-part`
- **Design**: §3.1, §3.5 (image/video/persistence), §3.7 row `RichEditorPart`, §3.7.1; TASK-003 spike (c): cross-block selection, delete + undo, image load, and video play/pause/seek with poster fallback.

## Intent & Context
Implement `kit::rich_editor::RichEditorPart`, a rich prose editor whose state is `EditorEngine` (text) plus `RichStore` (spans, blocks, `U+FFFC` elements). It has an inline formatting toolbar (`kit::widgets`) and element insertion (`+ Image`, `+ Video`, `+ Drawing Canvas`, host custom elements).

## Non-goals
- No collaborative editing, no clipboard rich formats beyond plain text, no core edits, no Markdown import.

## Pinned contract
- `pub struct RichEditorPart`: implements `Render + Focusable + EventEmitter<RichEditorEvent> + EntityInputHandler + TextHost + LassoSurface`.
- `pub fn new(text: impl Into<String>, store: RichStore, media: Arc<dyn VideoFrameSource>, customs: CustomElementRegistry, window, cx) -> Self`
- Accessors and formatting:
  - `pub fn text(&self) -> String`
  - `pub fn clear(&mut self, cx)` (used by plan 14 after submit; records one undo entry)
  - `pub fn store(&self) -> &RichStore`
  - `pub fn toggle_style(&mut self, style: InlineStyle, cx)`, with `InlineStyle::{Bold, Italic, Underline, Strike}`
  - `pub fn set_block_align(&mut self, align: BlockAlign, cx)`
- Element insertion: `pub fn insert_image(&mut self, src, alt, cx)`, `insert_video(src, poster, cx)`, `insert_canvas(title, cx)`, `insert_custom(kind, payload, cx)`. Each inserts `U+FFFC` at the caret through `EditorEngine::apply_edit` (one undo entry) and calls `RichStore::insert_element`.
- Persistence: `pub fn to_json(&self) -> String` and `pub fn load_json(&mut self, s: &str, cx) -> Result<(), PersistError>`, both via `emaki_core::rich::{to_json, from_json}`.
- `pub enum RichEditorEvent { Changed, Submitted }`. `Submitted` (`Cmd+Enter`) is for `StreamComposer`.

## Key behaviour
- Every text edit applies `RichStore::map_through_edit(&edit)` right after the `EditorEngine` edit, so spans and anchors follow the text. Deleting an anchor removes its element (core semantics).
- **Undo/redo: one ordered rich history over text and formatting** (design review S3-P13-RICH-HISTORY and S3-P13-FORMATTING-UNDO). This lives entirely in plan 13 and uses no new core or plan-07 API. Do **not** key it by `EditorEngine::revision()`, which apply_edit, undo and redo all increment. Do **not** detect recording from aggregate `History` counters. Document the approach in the module docs.
  - A pure helper `RichHistory { undo: VecDeque<RichEntry>, redo: VecDeque<RichEntry> }` holds `enum RichEntry { Text { before: RichStore, after: RichStore }, Format { before: RichStore, after: RichStore } }`. Undo and redo walk this single ordered log, one user-visible transition per entry. Only `Text` entries touch core history.
  - *Knowing that a core push happened (transaction outcome, not counters)*: the part mutates text only through `EditorEngine::apply_edit(edit, sel, event, record_history)` (and plan 07's `replace_range`, which wraps it and records one entry). In `editor.rs` `apply_edit`, a call that returns `true` with `record_history == true` and `doc_changed` (`edit.from != edit.to || !edit.insert.is_empty()`) always performs exactly one `History::push` (editor.rs:283–326). The command layer computes `pushed = returned_true && record_history && doc_changed` with one pure function, `edit_pushes_history(returned, record_history, &edit) -> bool`, which both the part and the tests use.
  - *Text edit*: `before = store.clone()`, apply the core edit, then `map_through_edit`. If `pushed`, push `Text { before, after: store.clone() }` onto `undo` and clear `redo`. If the core call returns `false`, change nothing.
  - **Every authoritative text change is recorded** (review S3-P13-RICH-HISTORY, round 3). `RichEditorPart` always passes `record_history = true` for every edit that changes the document: typing, delete, paste, element insertion, `clear`, and both IME paths. The IME paths go through plan 07's `kit::input::replace_text_in_range` (committed text) and `replace_and_mark_text_in_range` (marked text), which already call `apply_edit(.., UserEvent::InputType, true)` (`crates/emaki-gpui/src/kit/input.rs:188–234`). So a nonempty marked-text update, its replacement and its commit each produce a core push and a paired rich `Text` entry. The part never calls `apply_edit` with `record_history = false` for a document-changing edit, so `returned_true && doc_changed && !pushed` cannot happen. Debug-assert this in the command layer. The no-entry path is reserved for operations that leave the document text unchanged: selection or caret moves, `unmark_text` (composition cleared, text unchanged), and empty edits. Whole-store snapshots in `Text`/`Format` entries therefore always pair with the exact text they were taken against.
  - *Format operation* (`toggle_style`, `set_block_align`): `before = store.clone()`, apply. If the operation was applied (non-empty selection for `toggle_style`; an existing target block for `set_block_align`), push `Format { before, after: store.clone() }` and clear `redo`. A no-op pushes nothing. `RichStore` has no `PartialEq` and core is not changed, so "applied" is the operation's own outcome. Text is never changed.
  - *Undo*: pop the back of `undo`. For `Text`, call `engine.undo()`; if it returns `true`, set store to `before` and push the entry onto `redo`. If it returns `false` (unreachable while the invariant holds; debug-assert), put the entry back and change nothing. For `Format`, set store to `before`, push onto `redo`, and leave text and core untouched. An empty `undo` is a no-op, and `engine.undo()` is **not** called. *Redo* mirrors this with `after` and `engine.redo()`.
  - *Invariant and trimming (no fingerprint)*: the `Text` entries in `undo` are the newest `k ≤ history().undo_depth()` entries of core `done`, in order. The `Text` entries in `redo` are likewise the newest of core `undone`. After every pushed text edit, undo and redo, call `reconcile(undo_depth, redo_depth)`: pop from the **front** of `undo` (any kind) while its `Text` count is greater than `undo_depth`, then the same for `redo` against `redo_depth`. Because the push is known, this is correct even when trimming evicts an equal-cost entry and every aggregate counter looks unchanged, and even when the new entry itself is trimmed (depth 0). Core `trim` drops the oldest `done` first, then the oldest `undone`, so front-popping preserves the newest-suffix invariant.
  - *Bound*: `Text` entries are bounded by core depth. Total entries are capped at `RICH_HISTORY_MAX_ENTRIES = 1000` by popping the oldest entry of any kind from the front. Dropping a `Text` entry keeps the invariant: core may keep older entries that rich no longer reaches, and undo stops at the oldest rich entry.
  - A format operation clears the rich `redo` but cannot clear core `undone`, because there is no core API for that. The stale core redo entries are never replayed, because `engine.redo()` is called only for a rich `Text` entry, and the next pushed text edit clears them in core. They stay inside the core byte budget.
- Cross-block selection plus delete removes the text and any anchored elements. Undo restores both (spike c).
- Video blocks use `VideoBlockView` (plan 08): Play/Pause/scrubber call `play/pause/seek`. The poster fallback and `Unavailable` label are shown when appropriate.
- Image blocks use `img(src)` with a missing-asset fallback card. Canvas blocks embed `DrawCanvasPart::new(doc, editable = true)`.
- `LassoSurface`: blocks are paragraphs (lines); media rects are included; `block_text` is revision-gated.

## File-level changes
- `crates/emaki-gpui/src/kit/rich_editor.rs` (split to `kit/rich_editor/toolbar.rs` and `kit/rich_editor/blocks.rs` if it nears 1000 lines).

## Patterns to imitate
- `crates/emaki-gpui/src/rich_view.rs:RichMediaView` (legacy UX for toolbar and media cards; port the behaviour without `gpui_component`); `gpui-component-0.11.0/src/text` (rich layout approach; cite in docs).

## Pitfalls
- Every mutation calls `SurfaceState::invalidate()` synchronously.
- `U+FFFC` is 3 bytes in UTF-8. Element anchors are byte offsets.
- `RichHistory` is bounded: `Text` entries by core depth (via `reconcile`), and total entries by `RICH_HISTORY_MAX_ENTRIES`.
- Do not mutate text without going through `apply_edit`/`replace_range` plus `edit_pushes_history`. Do not mutate `RichStore` outside a text edit or a recorded format operation. Never call `engine.undo()`/`engine.redo()` except from a rich `Text` entry.

## Tests (pure, through a non-window command layer) (input → expected)
- "Hello\nWorld", insert an image at byte 5, select across both lines, delete → the text and the anchored element are removed. Undo → the text, the element and its original anchor (byte 5) are restored. Redo → both are removed again (spike c).
- Divergent edit: after the undo above, type a character → `history().redo_depth() == 0` and the rich `redo` is empty. A further redo is a no-op that changes neither the text nor the store. Anchors, elements and spans stay aligned with the text.
- `edit_pushes_history` table: (`true`, record, non-empty edit) → true; a `false` return → false; `record_history == false` → false; an empty edit (`from == to`, empty insert) → false.
- Same-cost eviction regression (reviewer capture bd402f). `EditorEngine` has no budget setter and plan 13 must not change core, so drive `RichHistory` with a standalone `emaki_core::history::History::new(160)`, pushing `HistoryEntry::new(before_text, after_text, ..)` exactly when `edit_pushes_history` says so. Use three length-preserving edits on an 8-byte document (each entry costs 144). A replaces three ASCII bytes with an element anchor `U+FFFC` (3 bytes) and inserts the element. B replaces that `U+FFFC` with three ASCII bytes, deleting the element. C changes a different character. After C, core holds only C (`undo_depth == 1`) even though the counters equal those after B. `reconcile` leaves exactly one rich `Text` entry, C's. Steps, in order: (1) undo → text equals the post-B text and the store has **no** element (C's `before`). (2) A second, consecutive undo → no-op: rich `undo` is empty, `engine.undo()`/`History::undo` is not called, and text and store are still post-B. (3) Redo → the post-C text and store (C's `after`). (4) Undo again → post-B text and store again, with no element.
- General trimming: with the same standalone `History`, after every edit, undo and redo, the `Text` count in rich `undo`/`redo` is ≤ `undo_depth()`/`redo_depth()`, and undo down to the oldest reachable entry restores text and store that match (anchors point at `U+FFFC`).
- Mixed text + formatting order (two paragraphs): type `X` in paragraph 1, then `toggle_style(Bold)` on a word in paragraph 2, then `set_block_align(Center)` on paragraph 2. Undo 1 → alignment reverted; text, bold span and core depth unchanged. Undo 2 → bold span removed; text unchanged. Undo 3 → `X` removed (core undo). Redo ×3 reapplies `X`, then bold, then alignment, in that order. Divergent case: after two undos, type `Y` → rich `redo` and core `undone` are both empty, the alignment and bold redo entries are gone, and redo is a no-op.
- IME + formatting anchor regression (reviewer capture 8e607f), driven through the same command layer with the plan 07 helpers. Start with `A\u{FFFC}B`, an image element anchored at byte 1, and `toggle_style(Bold)` on `B` (a Format entry). Then `replace_and_mark_text_in_range(None at byte 0, "x")` (marked) → a core push and a paired rich `Text` entry; the anchor is at byte 2. Then commit via `replace_text_in_range` with the marked range and `"x"` → another paired entry. After **every** step, and after each undo and redo back through commit → marked → Format, plus redo forward again, assert `text[anchor..anchor+3] == "\u{FFFC}"` for every element, and that the element count matches the `U+FFFC` count in the text. In particular, undoing past both IME entries restores `A\u{FFFC}B`, then undoing the Format entry removes bold with the anchor still at byte 1 pointing to `U+FFFC`. `unmark_text` alone creates no entry and changes no text.
- Command-layer guard: each command-layer edit helper, given a document-changing edit, calls `apply_edit` with `record_history == true` (assert through a test-only counter or a debug assertion that `doc_changed && returned_true ⇒ pushed`).
- Format-then-redo isolation: type `X`, undo (core `undone` has 1), then `toggle_style(Bold)` → rich `redo` is cleared, and redo is a no-op that never calls `engine.redo()` (text still lacks `X`).
- `insert_image` at offset 5 → text contains `U+FFFC` at byte 5 and the store has the element anchored at 5. Undo → both gone.
- `toggle_style(Bold)` on a selection → a span exists. Typing before it shifts the span.
- `to_json` → `load_json` round trip preserves text, spans and elements.

## Verification (each must exit 0)
- `mise run check-gpui`
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::rich_editor/)'`
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/rich_editor.rs` (plus any `kit/rich_editor/*.rs`) → no diff (blocking).
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → **advisory**. It blocks only on diagnostics in this plan's own writePaths. Other files' diagnostics are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide result.

## Done criteria
- Pinned API present. Tests pass. No `gpui_component`. The progress log has hashes and references.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 2)
- Blocker: the Cargo build output had no authorized location (artifactRoots was empty, and target/ is outside this plan's writePaths).
- Decision: this plan owns the scratch directory `tmp/cargo-target/gpui-port-13-rich-editor-part`, listed in both writePaths and artifactRoots. It is gitignored under `tmp/`. Run **every** cargo, nextest and clippy command with `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part` as a prefix. For example: `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise run check-gpui` and `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::rich_editor/)'`. rustfmt needs no prefix.
- Do not write to the repository `target/`, because the same-wave plan 12 also builds and serial reconciliation owns `target/`. Do not edit mise.toml.
- Scope, contract, tests and done criteria are unchanged. Plan 08 is accepted, so `crate::kit::media::*` is available.

## Continuation run 3 design sync (2026-11-30, session-997)
Source of truth: design-docs/specs/design-gpui-port.md §3.7.2, accepted by step3-design-review, which found no remaining findings. Ownership, writePaths, artifactRoots, scratch `CARGO_TARGET_DIR` and the pinned public API are unchanged. Only the three remaining layout gaps from the Progress Log below are scoped here. Everything already done (RichHistory, IME, persistence, media geometry, toolbar, center/right) stays and must keep passing.

### Intent
Fix three rendering gaps: blocks must render at mid-paragraph anchors, justify must be painted, and persisted font sizes must reach shaping. None of this changes `RichStore` data, core, Lean (`Rich.lean` already models `fontSize` and `justify` as data), or shared Plan 07 code. It is tested, not proved.

### Non-goals (this section)
- No edits to `crates/emaki-core/**`, `crates/emaki-gpui/src/kit/layout.rs`, `kit/text_element.rs`, `kit/input.rs` or `kit/lasso_surface.rs`. Read those modules' types; do not change them. Editing them would need a scope amendment, and the amendment budget is exhausted.
- No normalisation or rewriting of loaded store data (no clamping of the stored `font_size`, no dropping of invalid anchors from the store). The `to_json` output for a loaded document must keep the loaded values.
- No inline (in-row) media and no new public API.

### File-level changes
- **New** `crates/emaki-gpui/src/kit/rich_editor/layout_rules.rs`: pure, display-free helpers plus their `#[cfg(test)]` tests. Register it as a `mod` from `kit/rich_editor.rs`. Pinned shapes (crate-private):
  - `pub(super) fn valid_anchor(text: &str, para: Range<usize>, anchor: usize) -> Option<Range<usize>>`. Returns `Some(a..e)` only when `para.start <= a`, `a.checked_add(3) == Some(e)`, `e <= para.end` and `text.get(a..e) == Some("\u{FFFC}")`.
  - `pub(super) enum Segment { Text(Range<usize>), Block { element_id: u64, marker: Range<usize> } }`
  - `pub(super) fn segment_paragraph(text: &str, para: Range<usize>, elements: &[(u64, usize)]) -> Vec<Segment>`. `elements` is `(id, anchor)` in **store order**. Filter with `valid_anchor`; the first claimant of a marker wins. Sort the survivors by marker start, then do one pass that emits non-empty `Text` ranges and one `Block` per marker. Bytes covered by `Text` segments plus `Block` markers equal `para` exactly, with no overlap. An invalid anchor's bytes stay inside a `Text` range.
  - `pub(super) fn effective_font_size(span: Option<f32>, base: f32) -> f32`. `Some(sz)` becomes `sz.clamp(1.0, 400.0)` and `None` becomes `base`.
  - A per-row justified byte↔x map, for example `pub(super) struct RowXMap` built by `pub(super) fn justify_row(natural_stops: &[(usize, f32)], gap_bytes: &[usize], natural_width: f32, wrap_width: f32, justify: bool) -> RowXMap`, with `x_for_byte(&self, byte) -> f32` and `byte_for_x(&self, x) -> usize`. When `justify` is true and there is at least one gap: `slack = wrap_width - natural_width` (integer px). Each gap gets `slack / n`, and the first `slack % n` gaps get 1 px more. A byte's x shifts by the sum of the extras of the gaps before it. When `justify` is false (last row of a segment), or there are no gaps, or `slack <= 0`, the result is the identity mapping. The internal shape is the implementer's choice; these names and semantics are the contract.
- `crates/emaki-gpui/src/kit/rich_editor/rich_text_element.rs` (877 lines now; **must stay < 1000**). In `prepaint`, lay out each paragraph through `segment_paragraph`. Text segments get rows; each `Block` gets one full-width row at the next `y`, and its rect is what `set_rich_media` publishes. The marker glyph is not shaped or painted. For `BlockAlign::Justify` rows, build a `RowXMap` (`justify = !last_row_of_segment`). Glyph paint, selection rects, caret, IME stops/`bounds_for_range` and the `LayoutSnapshot` `GeomRun` rects must all read x **only** from that map. Remove the current Justify→left fallback in `alignment_offset`. Text-run font size comes from `effective_font_size(span.font_size, base)`, and row height is the largest line height in the row. If the file would reach 1000 lines, move prepaint helpers into `layout_rules.rs` or a new `kit/rich_editor/prepaint.rs`.
- `crates/emaki-gpui/src/kit/rich_editor/view.rs`: `byte_for_point` must go through the same published per-row map/geometry (via `RowXMap::byte_for_x`), not natural shaped x. A click on a block row maps to that marker's start byte.
- `crates/emaki-gpui/src/kit/rich_editor/blocks.rs`: render each block element at the rect the element published, not after the paragraph. Keep the `CanvasDoc::new` fallback unchanged.

### Patterns to imitate
- `rich_text_element.rs:alignment_offset`, `colored_runs`, `display_range_for_row` and the existing `#[cfg(test)] alignment_and_media_clipping`, for pure helper plus test style.
- `rich_editor/commands.rs`, for display-free command tests. `history_tests.rs`, for the test-module layout.

### Pitfalls
- Never write `text[a..a + 3]` or any other unchecked slice built from a stored offset. Use `valid_anchor`/`str::get`. `emaki-doc-v1` loads unvalidated anchors (`crates/emaki-core/src/rich/persist.rs` keeps numeric offsets and input order).
- Store order is not anchor order. Sort only after validation.
- Adjacent markers, and markers at the paragraph start or end, produce **no** empty text row.
- Justify is never applied to the last row of a segment. A segment ends at a paragraph end, a hard break or a block. Rows with no gaps are never stretched.
- Do not compute the justified x in paint and the natural x for input or lasso. One map per row, reused everywhere (§3.7.2). Lasso freshness and clipping rules (§3.7.1) are unchanged.
- `effective_font_size` is applied at shaping only. Do not write the clamped value back into the store.
- Every geometry change still bumps the snapshot revision and calls `SurfaceState::invalidate()`, as before.

### Tests to add (display-free, in `layout_rules.rs` or `kit/rich_editor/*_tests.rs`) (input → expected)
- `A\u{FFFC}B\u{FFFC}C`, elements `[(2, 5), (1, 1)]` (reverse store order) → `[Text(A), Block{1}, Text(B), Block{2}, Text(C)]`. Each byte is covered once.
- `\u{FFFC}\u{FFFC}` with two elements → `[Block, Block]` and no `Text` segment.
- Anchor at the paragraph start or end → no empty `Text` segment at that edge.
- Two elements claiming the same marker → only the first in store order becomes a `Block`.
- `A😀Z` with an anchor at byte 2 (start not on a boundary) → `[Text(0..6)]`, no block, no panic.
- `A😀Z` with an anchor at byte 1 (start on a boundary, end 4 not) → `[Text(0..6)]`, no block, no panic.
- Anchor `usize::MAX` → `[Text(whole)]`, no panic. Anchor pointing at an ASCII byte → `[Text(whole)]`.
- Row layout for a mid-paragraph anchor → the pre-text row `y` < block row `y` < post-text row `y`, and the block rect is what the media list receives.
- `justify_row`, natural width 50, one gap, wrap 70, `justify = true` → the second word's `x_for_byte` shifts +20, and `byte_for_x(painted x of the second word + 1)` returns a byte of the second word. The selection rect, IME bounds and lasso `GeomRun` for that word, derived from the same map, all shift +20.
- `justify_row` with `justify = false` (last row), and with zero gaps → identity mapping.
- Three gaps, slack 7 → extras `[3, 2, 2]`.
- `effective_font_size(Some(0.0), 16.0) == 1.0`, `(Some(800.0), 16.0) == 400.0`, `(Some(14.5), 16.0) == 14.5`, and `(None, 16.0) == 16.0`.
- `load_json` of an envelope with a span `fontSize` of 0, and of one with 800 → the effective run sizes are 1 and 400. `to_json` still writes 0 and 800 back. A live span of 24 and the same span after `to_json`/`load_json` resolve to the same size, and the row containing the 24 px run is taller than a base-size row.

### Verification (each must exit 0; record the complete log path and exit code in the Progress Log)
- `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise run check-gpui`
- `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::rich_editor/)'`. All previous tests plus every new test above pass.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/rich_editor.rs crates/emaki-gpui/src/kit/rich_editor/*.rs` → no diff.
- `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`. Advisory, as above: it blocks only on this plan's files.
- `wc -l crates/emaki-gpui/src/kit/rich_editor.rs crates/emaki-gpui/src/kit/rich_editor/*.rs` → every file < 1000.
- `rg -n 'text\[[^]]*anchor' crates/emaki-gpui/src/kit/rich_editor` → no matches (exit 1), so no unchecked anchor slice remains.

### Done criteria (this section)
- Every new test listed above exists and passes. Justify is no longer mapped to left. Blocks render at anchors. Font sizes are applied at shaping.
- No file outside `kit/rich_editor.rs` and `kit/rich_editor/` was modified by this plan (pre/post SHA-256 recorded in the Progress Log).
- The Progress Log entry lists source hashes, log paths and exit codes, and states that these behaviours are tested, not proved.

### Execution hygiene
- Read each file fresh before editing it, and record its pre-edit SHA-256. Record the post-edit SHA-256 in the evidence directory `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/`. If a file's hash drifts from the recorded pre-hash, caused by a same-wave sibling, stop editing that file and report it for serial reconciliation. No git operations.

## Continuation run 4: Step 6 (2026-11-30, session-998)
Source of truth: design-docs/specs/design-gpui-port.md §3.7.2, accepted by step3-design-review in session-998. The relevant parts are *Marker caret*, *Justified alignment*, *Persisted font sizes in shaping*, *Mixed-size shaping*, *Per-range isolation before shaping* and *Defensive recovery*. Ownership, writePaths, artifactRoots, scratch `CARGO_TARGET_DIR` and the pinned public API are all unchanged. Everything listed in the Progress Log as done stays done and must keep passing: RichHistory, IME, persistence, media geometry, toolbar, segmentation, `ParagraphStack`, and the production RowXMap justification in `rich_text_element.rs`. **The amendment budget is exhausted, so stay inside `kit/rich_editor.rs` and `kit/rich_editor/`.** If anything needs a path outside them, stop and report it as a blocker. Do not work around it.

### Intent
Close the four remaining gaps recorded by continuation 2:
1. Persisted and live font sizes must reach shaping through `sized_shape.rs`, with mixed-size wrapping and row heights.
2. The marker caret must have one owner per byte, an inward stroke, and UTF-16 IME bounds (§3.7.2).
3. The justified geometry must be shown to come from one per-row map by behavioural tests over the same helpers prepaint uses.
4. Every file must stay under 1000 lines (`rich_text_element.rs` is 952 lines today).
All of these are GPUI-only and are tested, not proved. No Lean change.

### Non-goals
- No edits outside `crates/emaki-gpui/src/kit/rich_editor.rs` and `crates/emaki-gpui/src/kit/rich_editor/`. In particular, do not edit `kit/layout.rs` (`ImeRow`, `SurfaceState::ime_bounds`, `split_runs`), `kit/input.rs` (`bounds_for_utf16_range`, `utf16_range_to_bytes`), `kit/text_element.rs`, `kit/lasso_surface.rs`, or anything under `crates/emaki-core/**`. Read them only.
- Never rewrite store data: no clamping of the stored `font_size`, and no dropping or normalising of spans or anchors. No new public API. No inline media.
- No changes to `RowXMap` semantics (`row_map.rs`) beyond what is needed to call it from new helpers.

### Ordered file-level changes
1. **Mechanical split first, with no behaviour change** (do this before any feature edit, then rerun nextest, which must stay 18/18). Move `ExpandedTabs` (`rich_text_element.rs:66–104`), `colored_runs`, `row_intersection`, `display_range_for_row` and `caret_in_row` into a new `crates/emaki-gpui/src/kit/rich_editor/text_rows.rs` as `pub(super)` items. Register `mod text_rows;` in `kit/rich_editor.rs` and import them back into `rich_text_element.rs`. Keep the names and bodies as they are.
2. **New** `crates/emaki-gpui/src/kit/rich_editor/row_geometry.rs`: pure, display-free builders that prepaint **must** call for each text row, and that the tests call directly. Pinned crate-private shape (field names may differ, semantics may not):
   - `pub(super) struct RowGeometry { pub piece_xs: Vec<(usize, f32)>, pub runs: Vec<GeomRun>, pub ime: ImeRow, pub selection: Option<(f32, f32)>, pub caret_x: Option<f32> }`
   - `pub(super) fn build_row_geometry(input: &RowInput<'_>, xmap: &RowXMap) -> RowGeometry`. `RowInput` carries the expanded text, display row range, gaps, source line start, origin x (`gutter + offset`), row y/height, selection range, caret byte (already resolved by caret ownership, step 3), composition, and run boundaries.
   - Move the corresponding inline code out of `prepaint`: the justified piece loop, the `GeomRun` loop, the IME `stops`/`glyphs` loop, the selection rect and the caret x. Every x is read only through `xmap.x_for_byte`. Prepaint keeps painting, pushing quads, and calling `stack`/`rows`/`ime_rows`. `GeomRun`, `ImeRow` and `ImeGlyph` are the existing `kit::layout` types, used read-only. `ImeRow` is `pub(crate)`, so it is reachable.
3. **New** `crates/emaki-gpui/src/kit/rich_editor/caret_rules.rs`, which is pure:
   - `pub(super) enum CaretOwner { MarkerStart(usize /*segment index or element id*/), MarkerEnd(usize), Text }`
   - `pub(super) fn caret_owner(head: usize, markers: &[Range<usize>]) -> CaretOwner`. `markers` holds the valid marker ranges of the paragraph, sorted, exactly as `segment_paragraph` emits them. The precedence is start, then end, then text (§3.7.2).
   - `pub(super) fn marker_caret_rect(rect: IRect, edge: Edge, stroke_w: f32) -> (f32, f32, f32, f32)`. A start edge gives `x = rect.x`, an end edge gives `x = rect.x + rect.w − stroke_w`, and the height is `rect.h`. `stroke_w` comes from the cursor shape exactly as the existing caret code computes it (Bar = 2, Block/Underline = `font_size * 0.6`), but the height is always the full block height.
   - Prepaint wiring:
     - A text row paints its caret only when `caret_owner(..) == Text`. Pass `None` as the caret to `build_row_geometry` otherwise.
     - A block row paints the marker caret when it owns `head`.
     - **IME empty-range stops follow the same ownership.** A block row's `ImeRow` keeps its `marker.start` stop. It publishes its `marker.end` stop only when no valid marker starts at that byte, and that stop's x is the inward x `rect.x + rect.w − stroke_w`. A text row omits a stop for any byte that a marker owns. This matters because `SurfaceState::ime_bounds` returns the **first** row whose stops contain the byte.
     - The marker's non-empty IME glyph (`marker.start..marker.end`, `x0 = rect.x`, `x1 = rect.x + rect.w`) stays as it is, so the UTF-16 marker range resolves to the block rect.
4. **`crates/emaki-gpui/src/kit/rich_editor/sized_shape.rs`**: register it with `mod sized_shape;` in `kit/rich_editor.rs` and remove anything that becomes dead. Add:
   - `pub(super) fn size_ranges_for_segment(source: &str, segment: Range<usize>, expanded: &ExpandedTabs, spans: &[RichSpan]) -> Vec<SizeRange>`. This is the **only** production conversion from store spans to shaping sizes. It walks spans in store order and keeps only those with `font_size: Some(_)`. For each one: (a) clip `from..to` to `segment`, where the segment bounds are char boundaries; (b) skip it if it is reversed, empty after clipping, or `source.get(start..end).is_none()`; (c) map each endpoint relative to the segment start through an **exact** lookup in `expanded.boundaries`, which needs a small `pub(super) fn display_exact(&self, source: usize) -> Option<usize>` on `ExpandedTabs` in `text_rows.rs`, and skip the range if either lookup is `None`; (d) push `SizeRange { range: display_start..display_end, size: effective_font_size(Some(sz), base) }`. **Never** call the flooring `ExpandedTabs::display` here.
   - Pure wrapping over fragment advances: `pub(super) fn wrap_breaks(stops: &[(usize, f32)], break_after: &[usize], width: f32) -> Vec<usize>`. `stops` are display byte → cumulative natural x across all fragments laid end to end. `break_after` are whitespace display bytes. It breaks greedily at the last whitespace boundary at or below `width`. **Trailing whitespace hangs.** A row's fit width is measured from the row start to the end of its last non-whitespace char, so whitespace before a break does not count toward `width` or toward the row's natural width used by `justify_row`. The break index is placed just after that whitespace, so the whitespace bytes belong to the row before the break. A single word wider than `width` breaks at the last char stop that fits, and at least one char per row. The returned vector starts with 0 and ends with `text.len()`, matching the existing `breaks` convention.
   - `pub(super) fn row_height(row: Range<usize>, fragments: &[(Range<usize>, f32 /*size*/)], base_size: f32, base_line_height: f32) -> f32`. This is the maximum of `base_line_height` and `size * base_line_height / base_size` over the fragments that overlap the row.
5. **Prepaint wiring for sizes** (`rich_text_element.rs`, or the moved helpers). For each text segment, compute `sizes = size_ranges_for_segment(..)`.
   - If `sizes` is empty, keep the existing single-size `shape_text`/`shape_line` path **unchanged**.
   - Otherwise, call `shape_sized_runs(window, &expanded.text, &runs, &sizes, base)`. Build the cumulative stops from the fragments' `ShapedLine::x_for_index` plus the running fragment offset. Compute `breaks` with `wrap_breaks` (or a single row when `!wrap`). Build each row's `RowXMap` over those stops through the same `justify_row` call, and paint each fragment piece at its mapped x and at its own font size. Each row is `row_height` tall. `ParagraphStack::push_text` gets the **sum** of the row heights, not `rows * line_height`, and the heightmap `heights` entry for the line is updated the same way.
   - *Defensive recovery*: if `shape_sized_runs` returns `None` after the filtering above, which can only be a style-run coverage failure, shape the segment through the existing single-size path, keeping its style runs and `RowXMap`. It must never fall back to left alignment.
   - Revision and `font_key`: any change to the effective sizes changes geometry, so it must be inside the `LayoutInputs`/revision bump. `doc_version` already changes on every span edit, and `load_json` replaces the store and must invalidate the surface as today. Confirm this, and do not add new invalidation APIs.
6. `crates/emaki-gpui/src/kit/rich_editor/view.rs`: no behaviour change is expected. `byte_for_point` already maps media to `element.pos` and text through the published IME geometry. Change it only if a test below shows that it reads the omitted stops. Any such fix stays in `view.rs`.

### Patterns to imitate
- `kit/rich_editor/layout_rules.rs` and `stack_rules.rs` (a pure helper plus `#[cfg(test)] mod tests`), `row_map.rs` tests, `rich_text_tests.rs` (`span()` builder), and `font_rules.rs::persisted_sizes_are_resolved_without_rewriting_data` (load or save through `RichCommands`).
- `rich_text_element.rs:prepaint` existing block row publication (`ImeRow { rect, stops, glyphs }` around line 472).

### Pitfalls (likely mistakes)
- Do not validate a size range after converting it to display coordinates. `A猫B` with source `2..4` floors to display `1..4` and would wrongly resize `猫` to 400.
- Do not apply the caret rule in paint only. IME empty-range stops and text-row stops must follow the same owner, or `ime_bounds` returns the first, wrong row.
- Do not pass UTF-8 offsets to `bounds_for_utf16_range`. Tests must convert with `kit::input::bytes_range_to_utf16`.
- Do not draw the end caret at `rect.x + rect.w`, which is outside the block and clipped at the viewport edge.
- Do not keep a second x computation in prepaint after the extraction. Paint, selection, caret, IME and `GeomRun` must all come from `build_row_geometry` with the same `RowXMap`.
- Do not change row count or height semantics for segments without size overrides. The existing 18 tests and media and stack tests must still pass.
- No unchecked slices built from stored offsets (`text[..]` with an anchor, span or offset). Use `str::get`.
- The split in step 1 must be a pure move. Diff it mentally: the same bodies, `pub(super)` visibility, and no logic change.

### Tests to add (display-free; in the new modules' `#[cfg(test)]` or `kit/rich_editor/*_tests.rs`; every name must sit under the `kit::rich_editor` path so the nextest filter picks it up) (input → expected)
- **Justification geometry via `build_row_geometry`**: a non-final justified row with natural stops for `"ab cd"` (each char 10 px, natural width 50), one gap, and wrap width 70. Expected: the `piece_xs` x for `c` is +20 compared with natural; the `GeomRun` rect for `cd` is +20; the `ImeRow` glyph x for `c` is +20; a selection covering `cd` starts at +20; `xmap.byte_for_x(painted x of c + 1)` is a byte of `cd`. The same row with `justify = false` gives natural positions everywhere. A gapless row also gives natural positions.
- **Marker caret, isolated (f)**: `A\u{FFFC}B` with a valid anchor at 1 and block rect `{x:0, y:20, w:300, h:100}`, Bar stroke 2. `caret_owner(1)` is `MarkerStart`, and its rect has x 0 and h 100. `caret_owner(4)` is `MarkerEnd`, and its rect has x 298, `x + w = 300`, and h 100. Both lie inside the rect. The text rows `A` and `B` get `caret_x = None` for 1 and 4 respectively.
- **Marker caret, adjacent (g)**: `A\u{FFFC}\u{FFFC}B` with anchors 1 and 4. `caret_owner(4)` is `MarkerStart` for block 2, never `MarkerEnd` for block 1. Block 1's published `ImeRow.stops` contain 1 and not 4. Block 2's contain 4 and 7. The `A` row's stops do not contain 1. `caret_owner(7)` is `MarkerEnd` for block 2 at x `rect.x + rect.w − 2`. Media hit-test helper: a point inside block 2 maps to 4, and inside block 1 maps to 1. Use the existing `byte_for_point` logic, or the pure part of it if it is extracted within `view.rs`.
- **Marker IME (h)**: `😀😀\u{FFFC}B` with an anchor at 8. Build a `SurfaceState` with a published snapshot and `ImeRow`s from the production builder. `bounds_for_utf16_range(engine, surface, live, 4..5)` returns the block rect, clipped to the viewport. Check `bytes_range_to_utf16(text, 8..11) == 4..5`. If `SurfaceState`/`EditorEngine` cannot be built without a window, assert `surface.ime_bounds(live, utf16_range_to_bytes(text, 4..5))` instead and record that in the Progress Log.
- **Size ranges, production conversion**:
  - `A猫B` at base 16 with stored spans `24 @ 0..1` and `800 @ 2..4`. `size_ranges_for_segment` yields exactly `[SizeRange { 0..1, 24.0 }]`. The fragments from `size_fragments` are `[(0..1, 24), (1..5, 16)]`, so `猫` is never 400. `row_height` for the row is ≥ the 24 px line height. `to_json` after `load_json` still writes both spans with `0..1/24` and `2..4/800`.
  - A tab case: `\tX` with span `20 @ 1..2`. The display range is `4..5` through the exact lookup.
  - Clamping through the same path: spans 0 and 800 on valid ranges give sizes 1 and 400. 14.5 is kept. A live span and the same span after a round trip yield equal `SizeRange` lists.
- **Wrapping and heights**: `wrap_breaks` with stops for `"aa bb cc"` (10 px per char, whitespace at bytes 2 and 5) at width 35 gives `[0, 3, 6, 8]`, breaking after whitespace. Row `0..3` fits as 20 px with the space hanging, and adding `bb` would need 50 px. The same holds from byte 3. At width 55 the same input gives `[0, 6, 8]`, because `aa bb` is 50 px with the trailing space hanging. Add this second assertion to pin the hanging-whitespace convention. A single 10-char word at width 35 breaks at char stops, so no row is empty. `row_height` with a 32 px fragment at base 16 and line height 20 gives 40. With no override it gives 20. A two-row segment where only row 2 has a 32 px fragment pushes 20 + 40 = 60 to the stack.
- **No-override regression**: all 18 existing tests still pass, and a segment with no size spans takes the unchanged path. Assert that `size_ranges_for_segment` returns empty.

### Verification (each must exit 0; foreground; log to `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/run4-<name>.log` by direct redirection `> log 2>&1`, then record the exit status in `run4-<name>.exit`)
1. `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise run check-gpui`
2. `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::rich_editor/)'`. The count must be ≥ 18 plus the new tests, and the log lists them.
3. `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/rich_editor.rs crates/emaki-gpui/src/kit/rich_editor/*.rs` → no diff.
4. `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`. It blocks on diagnostics in this plan's files. Diagnostics elsewhere are recorded as drift and not edited.
5. `wc -l crates/emaki-gpui/src/kit/rich_editor.rs crates/emaki-gpui/src/kit/rich_editor/*.rs` → every file < 1000.
6. `! rg -n 'text\[[^]]*anchor' crates/emaki-gpui/src/kit/rich_editor` → exit 0 (no match).
7. Mechanical checks (record the exit status of each):
   - `rg -n 'mod sized_shape;' crates/emaki-gpui/src/kit/rich_editor.rs` → exit 0. It must match, which proves registration.
   - `! rg -n '\.display\(' crates/emaki-gpui/src/kit/rich_editor/sized_shape.rs` → exit 0. There must be no match, which proves the size path never uses the flooring conversion.

### Done criteria (Step 6)
- `sized_shape` is registered and called from production prepaint. `size_ranges_for_segment` is the only spans→sizes conversion. Mixed-size rows use `wrap_breaks` and `row_height`, and the stack and heightmap get the summed heights. The store is never rewritten.
- Prepaint takes every row x from `build_row_geometry` and one `RowXMap`. No fallback to left alignment exists (`rg -n 'Justify' crates/emaki-gpui/src/kit/rich_editor/rich_text_element.rs` shows no left mapping).
- Caret ownership, inward strokes and IME stop ownership are implemented. Tests (f), (g) and (h) pass.
- Every listed test exists and passes. Verification steps 1–7 exit 0, with logs and `.exit` files under `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/run4-*`.
- Pre- and post-edit SHA-256 for every touched file is recorded in `run4-pre.sha256` and `run4-post.sha256`. No file outside `kit/rich_editor.rs` and `kit/rich_editor/` changed. The read-only `git status --porcelain` lists only those paths plus `impl-plans/active/gpui-port-13-rich-editor-part.md` (Progress Log) and the design/plan/manifest files committed before dispatch.
- The Progress Log gets one entry with the changed files, hashes, test count, log paths and exit codes, and states "tested, not proved".

### Execution hygiene
- Read each file fresh before every edit and record its pre-hash. If a hash drifts unexpectedly, stop editing that file and report it. Plan 13 runs alone in its wave, so drift means an external change. No git operations (no add, commit, stash or branch).

## Progress Log
(worker appends here)

- Partial implementation: added ordered bounded `RichHistory` and edit-push detection in `kit/rich_editor.rs` (SHA-256 `a58fb400ccbd258670cfa36851bd727be6f604b95bc2dd15a61f266c87002bde`); module cites gpui-component 0.11.0 `src/text` as a layout reference, with no adapted code. Mixed format/text ordering and push detection have one focused test.
- Scoped check-gpui, nextest (1 test), rustfmt check, and advisory clippy exited 0; complete logs are under `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/`. These checks ran on the shared tree and do not establish completion.
- Remaining: implement the pinned `RichEditorPart` and event APIs, text and IME command integration, rich formatting and element operations, persistence, media and lasso rendering, and all remaining specified regression tests. Done criteria remain open; formal review and integration remain downstream.

- Continuation: added a pure command layer, GPUI view/input adapter, media blocks, canvas change subscriptions, and history/IME/round-trip regression tests. Source hashes are in `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/continuation-final-sha256.txt`.
- Current-source scoped check-gpui, nextest (7 passed), rustfmt and advisory clippy exited 0; logs are in the plan evidence directory. The tree was shared during these checks.
- Still incomplete: rich formatting and alignment are not painted by `TextElement`; media blocks render after text rather than at anchors; lasso frames omit media geometry; insertion toolbar controls are missing. Canvas document snapshots are not part of the rich history. These require implementation and verification before the done criteria can be met.

- Second continuation: added rich span styling and center/right alignment, revision-gated media geometry and unclipped positioning, image/video file pickers, canvas/alignment toolbar actions, and canvas persistence filtered to anchored documents. Source hashes: `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/second-continuation-final-sha256.txt`.
- Scoped check-gpui, nextest (10 passed), rustfmt and advisory clippy exited 0 on the shared tree; complete logs are under the plan evidence directory. The initial clippy diagnostic in `clippy-second-01.log` was fixed and rerun successfully in `clippy-second-raw.log`.
- Still incomplete: embedded blocks are placed after their containing paragraph instead of at a mid-paragraph anchor; justify is painted as left alignment; persisted rich font sizes are not applied during shaping. These remain material rich-layout gaps; completion criteria remain open.

- Run 3 partial: added checked UTF-8 marker validation and store-order-first segmentation, and filtered invalid and duplicate media anchors before placement. These behaviors are tested, not proved. The required mid-paragraph row stacking, shared justified paint/selection/IME/lasso mapping, persisted font-size shaping, and their behavioral tests remain incomplete; completion criteria remain open.
- On the moving shared tree, scoped check-gpui, nextest (12 passed), rustfmt, advisory clippy, line count, and unchecked-anchor search each exited 0. Complete logs and source hashes are in `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/run3-*`.

- Run 3 continuation 1: prepaint now walks validated segments in document order, shapes text segments separately, publishes block rows and media rectangles at their marker positions, and maps clicks in published media to their marker. A display-free `RowXMap` implementation and arithmetic tests were added as a test-only module; it is not yet connected to rendering. The row stacking still lacks its required display-free behavioral test; marker caret behavior also needs verification. Justification painting and shared geometry, persisted font-size shaping and their tests remain incomplete. These behaviors are tested where stated, not proved.
- On the moving shared tree, check-gpui, nextest (15 passed), rustfmt, advisory clippy, line count and unchecked-anchor search exited 0. Logs and source hashes are under `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/continue1-*`. Completion criteria remain open.

- Run 3 continuation 2: production prepaint now uses `ParagraphStack` and a per-row justification map for paint fragments, selection, caret, IME and lasso geometry; pointer hit-testing reconstructs mapped stops from published IME geometry. Added a display-free stacking test and font-size clamping/persistence tests. A mixed-size shaping helper exists in `sized_shape.rs` but is not registered, compiled or connected to wrapping and rendering. Persisted font sizes therefore still do not affect shaping; production justification and marker caret need behavioral verification. Completion criteria remain open. These GPUI behaviors are tested where stated, not proved.
- On the moving shared tree, check-gpui, nextest (18 passed), rustfmt, advisory clippy, line count and unchecked-anchor search exited 0; complete logs and source hashes are under `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/continue2-final-*` and `continue2-post.sha256`.

- Run 4 partial: completed the prescribed mechanical extraction to `text_rows.rs`, registered it, and retained the existing layout behavior. Source hashes: `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/run4-pre.sha256` and `run4-post.sha256`; per-edit intentions and intermediate hashes are in the same directory. The new file did not exist before this run. These behaviors are tested, not proved.
- The split regression and final-source nextest each passed 18 tests. `run4-check`, `run4-nextest`, `run4-rustfmt`, `run4-clippy`, `run4-lines`, `run4-anchor`, and `run4-exact` logs and `.exit` files record exit 0; `run4-registration` exited 1 because `sized_shape` is not registered. The initial split compile failure and successful retry are retained in `run4-split-nextest*`.
- Still incomplete: row geometry extraction and behavioral assertions; marker caret and IME ownership; exact size-range conversion, mixed-size shaping, wrapping and heights; registration and all named new tests. Step 6 remains open; formal review and downstream plans remain pending.

- Run 4 continuation 1: registered and wired mixed-size shaping with exact UTF-8/tab boundary conversion, clamping at shape time, fragment wrapping and summed row heights; centralized row geometry for paint, selection, IME and lasso through a shared `RowXMap`; added marker caret ownership, inward end stroke, IME stop ownership and media hit tests. The store is not rewritten. These GPUI behaviors are tested, not proved.
- Changed source files: `rich_editor.rs`, `rich_editor/{caret_rules,rich_text_element,row_geometry,sized_shape,text_rows,view}.rs`. Pre-edit hashes and per-edit intentions are in `tmp/gpui-port-20261130/gpui-port-13-rich-editor-part/run4-c1-*-pre.sha256` and `run4-c1-*-intent.txt`, with earlier split hashes in `run4-pre.sha256`; new files had no pre-existing content. Final source hashes are in `run4-c1-post.sha256` in that directory.
- Final-source `run4-c1-final-{check,nextest,rustfmt,clippy,lines,anchor,registration,exact}` logs and `.exit` files all record exit 0. Nextest ran 29 tests (29 passed); `run4-c1-inventory.log` lists them. Workspace `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-13-rich-editor-part mise run verify` exited 0 with 152 tests passed (`run4-c1-workspace.log`). Prior failed attempts remain in the same directory. Step 6 implementation is ready for independent review; acceptance and downstream work remain pending.
- Final self-check refinement routes decoration x lookup through `RowGeometry`'s same row map; `row_map.rs` is also changed. Current source hashes are `run4-c1-gate-post.sha256`. Current-source `run4-c1-gate-{check,nextest,rustfmt,clippy,lines,anchor,registration,exact,workspace,inventory}` logs and exit files all record exit 0; focused nextest passed 29 and workspace verify passed 152. This supersedes the preceding final-source evidence after the refinement. Tested, not proved.
