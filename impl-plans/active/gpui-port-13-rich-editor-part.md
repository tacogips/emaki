# gpui-port-13-rich-editor-part

- **planId**: `gpui-port-13-rich-editor-part` · **planPath**: `impl-plans/active/gpui-port-13-rich-editor-part.md`
- **Wave**: 3 · **dependsOn**: `gpui-port-03-core-rich-media`, `gpui-port-07-gpui-text-foundation`, `gpui-port-08-gpui-media`, `gpui-port-09-draw-canvas-part`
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
- **Undo/redo**: `EditorEngine` history restores the text. The `RichStore` must stay consistent: keep a parallel snapshot stack of `RichStore` keyed by `EditorEngine::revision()` (push on each recorded edit; restore on undo/redo). Document the approach in the module docs.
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
- The `RichStore` snapshot stack must be bounded the same way as history (drop the oldest together with history trimming) to avoid unbounded growth.
- Do not mutate `RichStore` without the paired `EditorEngine` edit (keep them in sync).

## Tests (pure, through a non-window command layer) (input → expected)
- "Hello\nWorld", select across both lines, delete → elements anchored inside are removed. Undo → the text and elements are restored (spike c).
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

## Progress Log
(worker appends here)
