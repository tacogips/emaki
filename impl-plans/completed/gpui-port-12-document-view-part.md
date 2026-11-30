# gpui-port-12-document-view-part

- **planId**: `gpui-port-12-document-view-part` · **planPath**: `impl-plans/active/gpui-port-12-document-view-part.md`
- **Wave (continuation run 2, session-996)**: 2, together with plan 13, after plan 08's A1 split (plans 03, 07 and 09 are accepted at 3871ea2). Import media types only through `crate::kit::media::*`. Previous header: **Wave**: 2 (continuation session-995) · **dependsOn**: `gpui-port-03-core-rich-media`, `gpui-port-07-gpui-text-foundation`, `gpui-port-08-gpui-media`, `gpui-port-09-draw-canvas-part`
- **Design**: §3.1 (read-only `EditorEngine` with `readonly_rejects_user_edit`, or `RichStore`/`StreamState`), §3.7 row `DocumentViewPart`, §3.7.1 (`LassoSurface`).

## Intent & Context
Implement `kit::document_view::DocumentViewPart`, a flexible **read-only** viewer for code, Markdown, plain and rich text with image, video, canvas and custom blocks. It supports selection, copy, search highlighting and Vim/Hop navigation. It also provides **ID-addressed streaming append** for `StreamComposer` (plan 14), which must keep the scroll anchor.

## Non-goals
- No editing. No Markdown → rich conversion beyond the existing highlighter's Markdown tokens. No networking. No core edits.

## Pinned contract (plan 14 depends on the stream API)
- `pub enum DocumentSource { Text { text: String, language: LanguageId }, Rich { text: String, store: RichStore, canvases: Vec<CanvasDoc> }, Stream(StreamState) }` (Amendment A1)
- `pub struct DocumentViewPart`: implements `Render + Focusable + EventEmitter<DocumentViewEvent> + TextHost + LassoSurface`.
- `pub fn new(source: DocumentSource, media: Arc<dyn VideoFrameSource>, customs: CustomElementRegistry, window, cx) -> Self`
- `pub fn set_source(&mut self, source, cx)`
- Stream API:
  - `pub fn stream(&self) -> Option<&StreamState>`
  - `pub fn update_stream<R>(&mut self, f: impl FnOnce(&mut StreamState) -> R, cx) -> R`: re-renders entries; if the view was at the bottom it stays at the bottom, otherwise the top-visible anchor is preserved.
- Search and selection:
  - `pub fn search(&mut self, query: &str, cx) -> usize` (match count; highlights through `DecorationStore` marks)
  - `pub fn selected_text(&self) -> String`
- `pub enum DocumentViewEvent { SelectionChanged, Copied(String) }`
- Stream rendering: each entry is a block (`block_id = entry.id`). Its text is laid out through `TextElement` over a read-only `EditorEngine` whose doc is the concatenation of the entries, with a block-offset table. Streaming entries show a trailing indicator.
- Media blocks: Image → `img(..)` with a missing-asset fallback card. Video → `VideoBlockView` (plan 08). Canvas → `DrawCanvasPart::new(doc, editable = false)` (plan 09). Custom → `CustomElementRegistry::render_or_placeholder`.
- `LassoSurface`:
  - Text runs map to blocks: paragraph/line for text, entry for stream, block line for rich.
  - Media rects go into the snapshot `media` list.
  - `block_text` is revision-gated.

## File-level changes
- `crates/emaki-gpui/src/kit/document_view.rs` (split to `kit/document_view/blocks.rs` if it nears 1000 lines).

## Patterns to imitate
- `crates/emaki-gpui/src/rich_view.rs` (legacy layout of media blocks; port the layout ideas only, without `gpui_component`); `TextHost` usage per plan 07.

## Pitfalls
- Read-only: user edit events must be rejected (`EditorEngine::set_read_only(true)`); Vim insert keys are no-ops.
- Every append or source change calls `SurfaceState::invalidate()` synchronously.
- The block-offset table must be rebuilt on each stream update. Byte offsets passed to lasso targets are **block-relative**.
- Appending to a finished or unknown stream id is a no-op (core semantics).

## Tests (pure helpers) (input → expected)
- Block offset table: entries ["ab", "😀c"] → block 2 starts at byte 3 (with a "\n" separator). `block_of(line)` maps correctly.
- `update_stream` (append to entry 1) at the bottom → stays at the bottom. Not at the bottom → the anchor line is unchanged (test the pure anchor helper).
- `search("a")` on "aXa" → 2.
- `block_text` with a stale revision → `None`.

## Verification (each must exit 0)
- `mise run check-gpui`
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::document_view/)'`
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/document_view.rs` (plus any `kit/document_view/*.rs`) → no diff (blocking).
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → **advisory**. It blocks only on diagnostics in this plan's own writePaths. Other files' diagnostics are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide result.

## Done criteria
- Pinned API present. Tests pass. No `gpui_component`. The progress log has hashes.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 2)
- Blocker: the Cargo build output had no authorized location (artifactRoots was empty, and target/ is outside this plan's writePaths).
- Decision: this plan owns the scratch directory `tmp/cargo-target/gpui-port-12-document-view-part`, listed in both writePaths and artifactRoots. It is gitignored under `tmp/`. Run **every** cargo, nextest and clippy command with `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-12-document-view-part` as a prefix. For example: `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-12-document-view-part mise run check-gpui` and `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-12-document-view-part mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::document_view/)'`. rustfmt needs no prefix.
- Do not write to the repository `target/`, because the same-wave plan 13 also builds and serial reconciliation owns `target/`. Do not edit mise.toml. The first build in the scratch directory may take longer; sccache serves the cached dependencies.
- Scope, contract, tests and done criteria are unchanged. Plan 08 is accepted, so `crate::kit::media::*` (VideoBlockView, VideoFrameSource) is available.

## Continuation run 3 design sync (2026-11-30, session-997)
Source of truth: design-docs/specs/design-gpui-port.md §3.7.2 "Canvas delivery". This restates operator Amendment A1 (recorded below in the Progress Log) as an executable contract. writePaths, artifactRoots and the scratch `CARGO_TARGET_DIR` are unchanged.
- **Contract**:
  - `DocumentSource::Rich { text: String, store: RichStore, canvases: Vec<CanvasDoc> }`.
  - `impl From<DocEnvelope> for DocumentSource` in `kit/document_view.rs`. It moves `DocEnvelope`'s text, store and canvases into `Rich`. Check the actual field names in `crates/emaki-core/src/rich/persist.rs` before writing it.
  - A `MediaKind::Canvas { canvas_id, title }` element resolves to the `CanvasDoc` whose id equals `canvas_id`. If none matches, use `CanvasDoc::new(canvas_id, title)`.
  - Render the canvas through `DrawCanvasPart::new(doc, false, cx)` (read-only; `crates/emaki-gpui/src/kit/draw_canvas.rs:58`).
- **Imitate**: `crates/emaki-gpui/src/kit/rich_editor/blocks.rs` (canvas resolution and fallback). Do not edit that file, because plan 13 owns it. Copy the resolution logic into `kit/document_view.rs` or `kit/document_view/` instead.
- **Pitfalls**:
  - Do not edit `kit/rich_editor/**` (plan 13), `kit/layout.rs` or `crates/emaki-core/**`.
  - Do not make the canvas editable.
  - Match canvases by `CanvasDoc` id, not by position in the list.
  - The rich layout rules plan 13 adds (anchors, justify, font size) are **not** required here. Keep whatever rich layout this plan already has, and note any visual difference in the Progress Log for integration review.
- **Tests (display-free)**:
  - Resolver given `canvases = [CanvasDoc::new(7, "a")]` with some modification (for example a camera change or a shape), and an element `Canvas { canvas_id: 7, title: "x" }` → returns the supplied doc (id 7, modification kept).
  - Element `Canvas { canvas_id: 9, title: "missing" }` → returns a fallback with id 9, title "missing" and no shapes.
  - `DocumentSource::from(envelope)` → `Rich` whose `canvases.len()` equals the envelope's.
  - Read-only: an edit action through the resolver path is rejected. Reuse the `accepts_action(false, Edit) == false` semantics, or assert `editable == false` on the constructed part input.
- **Verification** (exit 0; record log paths and exit codes):
  - `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-12-document-view-part mise run check-gpui`
  - `CARGO_TARGET_DIR=tmp/cargo-target/gpui-port-12-document-view-part mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::document_view/)'`
  - `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/document_view.rs` (plus any `kit/document_view/*.rs`)
  - `wc -l` of the plan's files → each < 1000.
- **Done**: the pinned API, including A1, is present. The tests above and the plan's existing tests pass. Only plan 12 paths were modified (pre/post SHA-256 in `tmp/gpui-port-20261130/gpui-port-12-document-view-part/`).
- **Hygiene**: read each file fresh before editing. If a hash drifts, stop and report it for serial reconciliation. No git operations.

## Progress Log
(worker appends here)

- 2026-11-30 operator Amendment A1 (canvas delivery contract): `DocumentSource::Rich` carries `canvases: Vec<CanvasDoc>` exactly like `DocEnvelope.canvases` (add `impl From<DocEnvelope> for DocumentSource` in `document_view.rs`). `MediaKind::Canvas { canvas_id, title }` resolves by `CanvasDoc` id; a missing id falls back to `CanvasDoc::new(canvas_id, title)`, mirroring plan 13 `rich_editor/blocks.rs`. Canvases render through a read-only (non-editable) `DrawCanvasPart`. All changes stay inside plan 12's existing writePaths; add tests for resolved and missing canvas ids.

- 2026-11-30 implementation partial: added `DocumentSource` with the A1 canvas payload and `From<DocEnvelope>`, with a conversion test. Source SHA-256: `a5fce580088ea93fd8222224708678ababff609738221fef60c47c44eaac26b1`. `DocumentViewPart`, event, streaming, search, selection, media rendering and lasso behavior remain unimplemented; all associated acceptance tests remain outstanding. Plan 13's rich layout rules are not part of this plan and visual differences require integration review. Formal review and integration remain downstream.

- 2026-11-30 continuation 1: implemented the viewer API, read-only interaction, stream indexing and anchoring, search, canvas resolution, media presentation, and revision-gated lasso targets. Focused nextest: 8 passed; isolated check, rustfmt, line count and advisory clippy passed (logs in `tmp/gpui-port-20261130/gpui-port-12-document-view-part/`). SHA-256: `document_view.rs` 0cfb4977e30203038f84b6ca9c99c74994e7bbffaa89066c44df1e57a6e83990; `blocks.rs` b0fabf8f54b4b40f72dda9dbdb0735ac0fa198e7f0a6b501b7f8bb3be3ce389f; `interaction.rs` 474ca8820d2ab0005aa4fae463df1bcdfc2d99d0844a3925ea9f2ea5ca89f2d5; `model.rs` 315365b88ab43611936cb0fe43078e992d54c438f7ef0a447c0b10c1e0c07ac9. Media targets are currently derived when the lasso frame is requested rather than included in the published `LayoutSnapshot.media`; the plan's explicit snapshot requirement remains outstanding. Rich layout differs from plan 13 and needs integration review. Formal review remains downstream.

- 2026-11-30 continuation 2: supersedes the preceding snapshot gap. A combined lasso `LayoutSnapshot` now publishes the rendered media rectangles clipped to the viewport after text prepaint, retaining the text surface's IME geometry and requiring both revisions to be current. Stream anchors preserve entry identity and are reapplied after shaping; supported rich span styles map to decorations. Thirteen focused tests passed; isolated check, rustfmt, line count and advisory clippy passed (logs in the plan evidence directory). Current SHA-256 hashes are recorded in `tmp/gpui-port-20261130/gpui-port-12-document-view-part/post-sha256-cont2.txt`. Rich layout differences remain for integration review; formal review and final workflow gates are downstream. These GPUI behaviors are tested, not Lean-proved.
