# pdfstrip-06-kit-hooks

- **planId**: `pdfstrip-06-kit-hooks` · **planPath**: `impl-plans/active/pdfstrip-06-kit-hooks.md` · **Wave** 2 · **dependsOn**: `pdfstrip-01-workspace-scaffold`
- **Design**: design-pdf-viewer.md §12.0 (Markdown adapter + fence rule + bare target), §12.2 (renderer context, host lifecycle, state identity, tests a–l); design-carousel-strip.md §8 (`RichEditorPart::insert_text`).

## Intent & Context
Add the **additive, compatible** kit hooks that PDF embeds need, without any PDF dependency:
- a lifecycle notification that is separate from render dispatch;
- `document_rev`;
- the Markdown → Rich adapter;
- the pure `HostEmbeds<S>` bookkeeping that plan 14 drives;
- `insert_text` for demo routing.

## Non-goals
- Do not change existing `render` / `render_or_placeholder` behaviour or signatures.
- No emaki-core changes.
- No PDF rendering (plan 14).
- No `kit/mod.rs` edits (plan 15).

## File-level changes and pinned contract (plan 14 depends on it)
- `crates/emaki-gpui/src/kit/custom_element.rs`:
  - `pub struct CustomElementCtx { pub host: EntityId, pub document_rev: u64, pub element_id: u64 }`
  - `pub struct HostDocument { pub host: EntityId, pub document_rev: u64, pub live: Vec<EmbedKey> }`, re-using `EmbedKey` from `pdf_embed::host_embeds`.
  - Defaulted trait methods `render_element(&self, ctx, kind, payload, window, cx) -> AnyElement { self.render(kind, payload, window, cx) }`, `host_document(&self, _doc: &HostDocument, _cx: &mut App) {}` and `release_host(&self, _host: EntityId, _cx: &mut App) {}`.
  - Registry additions:
    - `render_element_or_placeholder(ctx, kind, payload, window, cx)`: a kind lookup, exactly like `render_or_placeholder`.
    - `notify_host_document(&self, doc, cx)` and `release_host(&self, host, cx)`: each distinct renderer is called once.
    - `fn distinct_renderers(&self) -> Vec<Rc<dyn CustomElementRenderer>>`: deduplicated with `Rc::ptr_eq`, `pub(crate)` for tests.
- `crates/emaki-gpui/src/kit/document_view.rs`:
  - Add a `document_rev: u64` field.
  - Bump it in `set_source`.
  - Call `notify_host_document` at the end of `new` and of `set_source`. `live` lists every `MediaKind::Custom` in a Rich store, and is empty for Text/Stream.
  - In `new`, register `cx.on_release(…release_host…).detach()`.
- `crates/emaki-gpui/src/kit/document_view/blocks.rs`: call `render_element_or_placeholder` with `CustomElementCtx { host, document_rev, element_id }`. Pass `host` and `rev` in from the caller.
- `crates/emaki-gpui/src/kit/rich_editor/view.rs`:
  - Add a `document_rev` field, bumped only by a **successful** `load_json`. `clear` must not bump it.
  - Notify in `new`, after a successful `load_json`, and inside `changed(true, …)`, which covers edit, clear, undo and redo.
  - Register a detached on_release.
  - Add `pub fn insert_text(&mut self, text: &str, cx)`: insert at the caret through the existing command/edit path (imitate `clear`'s `self.commands.edit(...)` call) and then call `changed`.
  - The file is 686 lines. Keep it under 1000; move helpers into `rich_editor/` siblings you own only if needed (here only `blocks.rs` is owned).
- `crates/emaki-gpui/src/kit/rich_editor/blocks.rs`: use `render_element_or_placeholder` with ctx.
- `crates/emaki-gpui/src/kit/pdf_embed/markdown.rs`: `pub fn markdown_document(markdown: &str) -> DocumentSource`, following design §12.0:
  - Fence rule: a line whose `trim_start()` starts with "```" toggles the fence (same as `emaki-core/src/highlight/markdown.rs:tokenize_markdown_line`).
  - A whole-line `![[target]]` outside a fence, with `.pdf` in the target (case-insensitive), becomes a Custom element. The kind comes from the fragment key: `page=` gives `pdf-page` 600×420; `pages=` or no fragment gives `pdf-book` 600×480.
  - Insert the element with `RichStore::insert_element(doc, pos, ElementDisplay::Block, MediaKind::Custom{..}, ElementMetrics::clamped(..))`. Build the `Document` text with `U+FFFC` replacing the directive line's content.
  - With no directive, return `DocumentSource::Text { text, language: LanguageId::Markdown }` byte-identical to the input.
- `crates/emaki-gpui/src/kit/pdf_embed/host_embeds.rs` (pure, generic, no gpui types):
  - `#[derive(Clone, Debug, PartialEq, Eq, Hash)] pub struct EmbedKey { pub element_id: u64, pub kind: String, pub payload: String }`
  - `pub const TOMBSTONE_LIMIT: usize = 16;`
  - `pub enum EmbedEffect { Retire(EmbedKey), Hide(EmbedKey), Show(EmbedKey) }`
  - `pub enum Lookup { Live, MayCreate, Stale }`
  - `pub struct HostEmbeds<S>` with:
    - `new()`
    - `host_document(&mut self, rev: u64, live: &[EmbedKey]) -> Vec<(EmbedEffect, Option<S>)>`, where retired states are returned owned so the caller can drop them
    - `lookup(&self, rev, key) -> Lookup`
    - `insert(&mut self, key, state: S)`
    - `get_mut(&mut self, key) -> Option<&mut S>` (searches live and tombstones)
    - `set_visible(&mut self, visible: bool) -> Vec<EmbedKey>` (the live keys to forward)
    - `visible() -> bool` (default true)
    - `release(&mut self) -> Vec<S>`
  - Semantics are design §12.2 reconciliation (1)–(3) plus first mount:
    - `MayCreate` when the key is currently reported for that rev, or its id has never been reported.
    - `Stale` when `rev` is older than the stored rev.
    - Tombstone → `Hide`; revival → `Show` only if visible.
    - Tombstones over the limit → `Retire`.

## Pitfalls
- Never forward `render_element` to renderers of other kinds.
- `notify_host_document` must run even when `live` is empty (replacement with Text, deletion of the last anchor).
- `clear` is an undoable deletion and keeps the rev.
- `on_release` gives only `&mut App`.
- `Subscription`s from `on_release` must be `.detach()`ed. Storing them on the entity itself is wrong.
- The Markdown adapter must not touch fenced lines and must not validate payloads (validation happens in plan 14's renderer).

## Tests (`input → expected`)
- `HostEmbeds` (pure):
  - (a) rev 1 `{1,a.pdf}`, then rev 2 `{1,b.pdf}` → `Retire` for a, and `lookup` gives `MayCreate` for b
  - (b) delete → `Hide`; undo → `Show`, with the same state returned by `get_mut`
  - (c) undo of an insert, then a different payload with the same id → `MayCreate` for the new key; the old one is tombstoned
  - (e) `release` → all states
  - (f) 17 deletions → 1 `Retire`
  - (g) last-anchor delete with `live=[]` → `Hide`
  - (h) new rev with `live=[]` → `Retire` for all
  - (i) clear → both `Hide`; undo → both `Show`
  - (k) a reported key → `MayCreate`; after insert → `Live`
  - (l) `set_visible(false)`, then revive → no `Show`; `set_visible(true)` → the key is listed
- Registry (j): a renderer registered for both pdf kinds plus a `"chart"` renderer → `distinct_renderers().len() == 2`, and the kind lookup returns only the matching renderer.
- `markdown_document`:
  - fenced-only directive → Text, byte-identical
  - fenced and outside → exactly 1 element (the outside line)
  - `![[x.pdf]]` → `pdf-book` with payload `x.pdf`
  - `![[x.pdf#page=2]]` → `pdf-page`
  - no directives → `Text` with `LanguageId::Markdown`

## Acceptance Criteria
1. `mise run check-gpui` exits 0.
2. `mise x -- cargo nextest run -p emaki-gpui host_embeds markdown custom_element` passes. The existing emaki-gpui tests still pass: `mise x -- cargo nextest run -p emaki-gpui` exits 0.
3. Existing callers of `render_or_placeholder` and `CustomElementRenderer::render` compile without changes.
4. `rich_editor/view.rs` and `document_view.rs` are under 1000 lines.

## Verification
These are the commands above. Record the exit codes and test counts.

## Progress log
`impl-plans/progress/pdfstrip-06-kit-hooks.md`

## Implementation status

Implemented kit hooks and plan-local tests. GPUI checks pass; formal review and serial workspace reconciliation remain pending. See the progress log for current evidence.
