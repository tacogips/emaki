# gpui-port-07-gpui-text-foundation

- **planId**: `gpui-port-07-gpui-text-foundation` · **planPath**: `impl-plans/active/gpui-port-07-gpui-text-foundation.md`
- **Wave**: 1 (continuation session-995, **resume**) · **dependsOn**: none pending (accepted: `gpui-port-02-core-lasso-stream`, `gpui-port-04-gpui-kit-skeleton`). Resume from the Progress Log "Incomplete" list under Amendment A1 and its S3 clarification. Already-landed `layout.rs`, `lasso_surface.rs`, `custom_element.rs` and the UTF-16/IME helpers in `input.rs` keep their public signatures, because plans 10–13 depend on them, and `replace_text_in_range`/`replace_and_mark_text_in_range` must keep passing `record_history = true` (plan 13 relies on it).
- **Design**: §3.1 (core is the state owner), §3.2 (visible-first highlight refresh), §3.3 (UTF-16 only at the IME boundary), §3.6 (`LassoSurface`), §3.7 (`TextElement`, `kit::input`, `CustomElementRenderer`), §3.7.1 (the entire `LayoutSnapshot` contract and spike (b) assertions 1–8).

## Intent & Context
Build the shared text infrastructure that every text part (plans 11–13) composes:
- pure, display-free layout and freshness types,
- the `LassoSurface` trait,
- a gpui `TextElement` that shapes, paints and publishes snapshots,
- IME/keyboard helpers,
- the custom-element renderer trait.

This replaces `gpui_component::input::Editor` with code we own.

## Non-goals
- No concrete parts (plans 11–13), no overlay (plan 10), no `gpui-component` use, no Tree-sitter. Core changes are limited to the additive `EditorEngine` methods listed below (IME glue plus the Amendment A1 highlighter status/catch-up methods).

## Pinned contracts
**`kit/layout.rs` (pure Rust, no gpui types, so it is unit-testable):**
- `pub struct IRect { pub x: i32, pub y: i32, pub w: i32, pub h: i32 }` with `intersect`, `is_empty`, `to_hit_box() -> emaki_core::lasso::HitBox`.
- `pub struct GeomRun { pub byte_range: Range<usize>, pub rect: IRect, pub composing: bool }`
- `pub struct VisualRow { pub line: usize, pub wrap_index: u32, pub byte_range: Range<usize>, pub rect: IRect, pub runs: Vec<GeomRun> }`
- `#[derive(PartialEq, Clone)] pub struct LayoutInputs { pub doc_version: u64, pub scroll_y: i32, pub viewport: IRect, pub wrap_width: i32, pub fold_version: u64, pub font_key: u64, pub ime_marked_range: Option<Range<usize>> }`
- `pub struct LayoutSnapshot { pub revision: u64, pub inputs: LayoutInputs, pub text_origin_x: i32, pub rows: Vec<VisualRow>, pub media: Vec<(u64, IRect)> }`
- `pub fn split_runs(text: &str, byte_offset: usize, run_boundaries: &[usize]) -> Vec<Range<usize>>`: word or maximal whitespace-free runs, split at Unicode whitespace and at highlight-run boundaries. Tab bytes belong to no run.
- `pub fn clip_rows(rows: Vec<VisualRow>, viewport: IRect) -> Vec<VisualRow>`: drops runs that are fully outside and intersects rects that are partly outside, keeping the full `byte_range`.
- `pub fn snapshot_to_targets(snap: &LayoutSnapshot, block_of: impl Fn(usize) -> (u64, usize)) -> Vec<LassoTarget>`: `block_of(line)` → `(block_id, block_start_byte)`. Non-composing runs → `TextSpan` with block-relative bytes. `media` → `MediaElement`.
- `pub struct SurfaceState { snapshot: Option<LayoutSnapshot>, valid: bool, next_revision: u64 }` with:
  - `invalidate(&mut self)`: called synchronously from every layout-input mutation.
  - `publish(&mut self, inputs, text_origin_x, rows, media) -> u64`: assigns a new revision and sets valid.
  - `frame(&self, live: &LayoutInputs, block_of) -> Option<LassoFrame>`: `None` unless valid **and** `snapshot.inputs == *live`.
  - `is_current(&self, revision: u64, live: &LayoutInputs) -> bool`
  - `snapshot(&self) -> Option<&LayoutSnapshot>` (used for hit-testing and IME bounds).

**`kit/lasso_surface.rs`:**
- `pub struct LassoFrame { pub revision: u64, pub targets: Vec<emaki_core::lasso::LassoTarget> }`
- `pub trait LassoSurface { fn lasso_frame(&self, cx: &gpui::App) -> Option<LassoFrame>; fn block_text(&self, block_id: u64, revision: u64, cx: &gpui::App) -> Option<String>; }`
  - This is the only attachment contract (PDF and carousel hosts implement it later).

**`kit/input.rs` (pure helpers, plus a thin gpui glue section):**
- `pub fn utf16_to_byte(text: &str, u16_offset: usize) -> usize` and `pub fn byte_to_utf16(text: &str, byte: usize) -> usize` (clamp to bounds and snap to char boundaries).
- `pub fn utf16_range_to_bytes(text, Range<usize>) -> Range<usize>`, plus the inverse.
- `pub enum EditCommand { Insert(String), Backspace, Delete, Left{extend: bool}, Right{..}, Up{..}, Down{..}, Home{..}, End{..}, SelectAll, Undo, Redo, Copy, Cut, Paste, Format, Escape, VimKey{key: String, ctrl: bool} }`
- `pub fn map_keystroke(key: &str, modifiers: KeyMods, vim_enabled: bool, allows_text_input: bool) -> Option<EditCommand>`, where `KeyMods { cmd, ctrl, alt, shift: bool }` is a local struct so that it can be tested without gpui. `Cmd+Shift+F` → `Format`.
- `pub fn apply_command(engine: &mut EditorEngine, cmd: &EditCommand) -> bool`: every mutation goes through `EditorEngine` APIs that record history.
- The `EntityInputHandler` glue is written as reusable free functions or a helper struct that parts call from their own `impl EntityInputHandler`:
  - `text_for_range`, `selected_text_range`, `marked_text_range`, `replace_text_in_range`, `replace_and_mark_text_in_range`, `unmark_text`, `bounds_for_range`.
  - `bounds_for_range` uses the `LayoutSnapshot`.
  - Marked text uses `EditorEngine::{composition, set_composition}`.

**`kit/text_element.rs`:**
- `pub struct TextElement` implementing gpui `Element` (follow `gpui-pre-0.3.14/examples/input.rs`).
- Prepaint: compute the visible line range from `Heightmap` and scroll, shape each visible line with highlight runs from `EditorEngine::tokens_for_lines` coloured by `emaki_core::palette`, wrap to `wrap_width`, build `VisualRow`s/`GeomRun`s from the shaped glyph x-positions, `clip_rows`, then `SurfaceState::publish`.
- Paint: selection rects, text, cursor (shape from `EditorEngine::cursor_shape`), decorations, and an optional gutter of width `text_origin_x`.
- If the highlighter result was approximate (§3.2), request another frame (`window.request_animation_frame()` or `cx.notify()` from the owning entity) after calling `catch_up`.
- Constructor data: `TextElement::new(owner: Entity<impl TextHost>)`, where `pub trait TextHost: 'static { fn engine(&self) -> &EditorEngine; fn engine_mut(&mut self) -> &mut EditorEngine; fn surface(&self) -> &SurfaceState; fn surface_mut(&mut self) -> &mut SurfaceState; fn gutter(&self) -> bool; fn wrap(&self) -> bool; }`.

**`kit/custom_element.rs`:**
- `pub trait CustomElementRenderer: 'static { fn render(&self, kind: &str, payload: &str, window: &mut Window, cx: &mut App) -> AnyElement; }`
- `#[derive(Clone, Default)] pub struct CustomElementRegistry` (map `kind` → `Rc<dyn CustomElementRenderer>`; a cheap clone that is shared by plans 12–14) with `register` and `render_or_placeholder`.

**`crates/emaki-core/src/editor.rs` (sharedPath, additive only):**
- Add only what the IME glue needs, for example `pub fn replace_range(&mut self, range: Range, text: &str, event: UserEvent) -> bool` (one undo entry) and `pub fn line_text(&self, line: usize) -> &str` if it is missing. Each addition gets a unit test. Do not change existing signatures.
- **Amendment A1 (2026-11-30, operator):** additionally authorized for `TextElement`: `pub fn highlight_is_approximate(&self) -> bool` (reads `IncrementalHighlighter::approximate`) and `pub fn catch_up_highlight(&mut self) -> bool` (calls `IncrementalHighlighter::catch_up(&self.doc)`). Still additive only, no existing signature changes.
  - **A1 boolean semantics (clarified after design review S3-P07-A1-RETURN).** The two booleans have opposite polarity and come from different calls:
    - `catch_up_highlight()` returns `true` when catch-up has reached its target (no work remains) and `false` while work remains. It is the **negation** of `IncrementalHighlighter::catch_up`, which returns `cursor < target`, i.e. "work remains" (`crates/emaki-core/src/highlight.rs`, `catch_up`). The highlighter API stays unchanged.
    - `highlight_is_approximate()` reports the `approximate` flag set by the **last** `tokens_for_lines` call. `catch_up` does not update it. It therefore turns `false` only after the visible tokens are requested again.
  - **Caller loop (`TextElement`, design §3.2 step 3).** Each frame: request visible tokens. If `highlight_is_approximate()` is true, call `catch_up_highlight()`, then `cx.notify()` so the next frame re-requests visible tokens. The re-request is mandatory whenever catch-up made progress, including the call that returns `true`. Stop scheduling extra frames only when a fresh visible-token request reports `highlight_is_approximate() == false`.
  - **A1 tests (separate assertions, in `editor.rs`):** (1) on a fresh engine, `highlight_is_approximate()` is `false`; (2) after an offscreen multiline edit (e.g. inserting `/*` far above the viewport), requesting visible tokens beyond the per-frame budget yields `highlight_is_approximate() == true`, and `catch_up_highlight()` returns `false` while work remains; (3) repeated `catch_up_highlight()` eventually returns `true`, and after that a fresh visible-token request reports `highlight_is_approximate() == false`, with tokens equal to full tokenisation of the document.

## File-level changes
- `kit/layout.rs`, `kit/lasso_surface.rs`, `kit/input.rs`, `kit/text_element.rs`, `kit/custom_element.rs` (replacing the plan-04 placeholders), plus additive `editor.rs` methods.

## Patterns to imitate
- `.mise/cache/cargo/registry/src/index.crates.io-1949cf8c6b5b557f/gpui-pre-0.3.14/examples/input.rs` (Element + EntityInputHandler), `text_layout.rs`, `text_wrapper.rs`.
- Zed `crates/editor/src/element.rs` layout/paint split (approach only).
- `gpui-base-0.11.0/src/input/editor/display_map` wrap mapping (approach only).
- Cite each reference in module docs. Copy no code verbatim. If any snippet is adapted, list it in the progress log so that plan 15 can record it in `THIRD_PARTY_NOTICES.md`.

## Pitfalls
- `invalidate()` must be called **synchronously** inside every mutating handler, before returning: edit, IME update/commit, scroll, resize, fold toggle, font change. The `LayoutInputs` equality is only the backstop.
- Gutter pixels never belong to a run: rects are offset by `text_origin_x`.
- UTF-16 conversion happens only in `input.rs`. Everything else is UTF-8 bytes on char boundaries.
- Do not hold an `EditorEngine` borrow across gpui callbacks; read the data, drop the borrow, then shape.
- Lines outside the viewport are not shaped (visible-first), but the highlighter state is still advanced through `catch_up` (§3.2).
- No `unsafe`, no `unwrap` on user input.

## Tests (pure; no display) (input → expected)
- Spike (b) 1: hand-built rows with fixed advance width for a CJK+emoji line containing a tab, gutter 40 px, wrapped into 2 rows. Lasso polygon around a row-2 word (via `emaki_core::lasso::select`) → exactly that word's byte range.
- 2: row 1 partly above the viewport → `clip_rows` keeps only the visible runs and their rects are intersected.
- 3: a polygon over the gutter → no targets.
- 4: a replacement snapshot published before release → `frame()` returns the new revision's targets.
- 5: a composing run → excluded from targets.
- 6: `invalidate()` then `frame()` → `None`; after `publish`, a new revision with updated byte offsets.
- 7: `is_current(old_revision)` → false.
- 8: `snapshot.inputs != live` with `valid == true` → `frame()` is `None` (the backstop).
- UTF-16: `"a😀b"`, where u16 offset 3 → byte 5. A mid-surrogate offset snaps to a boundary.
- `map_keystroke`: `Cmd+Shift+F` → Format. A printable char with vim normal mode → VimKey.
- `apply_command(Undo)` after `Insert` restores the text.

## Verification (each must exit 0)
- `mise run check-gpui`
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::(layout|input)/)'` → all listed tests pass.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/layout.rs crates/emaki-gpui/src/kit/lasso_surface.rs crates/emaki-gpui/src/kit/input.rs crates/emaki-gpui/src/kit/text_element.rs crates/emaki-gpui/src/kit/custom_element.rs crates/emaki-core/src/editor.rs` → no diff (blocking).
- `mise run check` and `mise x -- cargo nextest run -p emaki-core -E 'test(/editor/)'` → the additive `editor.rs` methods compile and their tests pass (blocking).
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → **advisory**. It blocks only on diagnostics in this plan's own writePaths/sharedPaths. Diagnostics in other files are recorded in the Progress Log as sibling drift and are not edited. The serial post-wave gate (overview Execution Protocol item 8) enforces the crate-wide result.

## Done criteria
- Pinned API present. The 8 spike assertions plus the UTF-16 and keystroke tests pass. Every file < 1000 lines. The progress log has hashes and the list of references.

## Progress Log
(worker appends here)

- Partial implementation: pure layout types, clipping, target projection, surface freshness, `LassoSurface`, UTF-16 conversion helpers and custom renderer registry. No snippets adapted. References: design §3.6–3.7.1; gpui-base 0.11.0 `input/editor/display_map` (wrap mapping); gpui-pre 0.3.14 `examples/input.rs` (IME boundary). Source hashes: `tmp/gpui-port-20261130/gpui-port-07-gpui-text-foundation/{pre-hashes,post-hashes-final}.txt`.
- Incomplete: `TextElement`/`TextHost`, command mapping/application and IME glue, editor additions and tests, and spike (b) assertions 1–8. Existing focused GPUI test covers only UTF-16; it does not establish the missing acceptance criteria. Review and integration are pending.
- Partial-tree checks: `check-gpui`, focused GPUI nextest (1 passed), rustfmt, `check`, focused core editor nextest (1 passed) exit 0; complete logs are under the plan evidence directory. These checks do not verify the missing functionality.

- Continuation 1: added initial command mapping/application and UTF-16 IME helper functions in `kit/input.rs`; these are incomplete pending surface invalidation, clipboard handling, geometry accuracy and behavioral tests. Fixed a layout clippy diagnostic. `continuation-final-hashes.txt` and `c1-*.log` record current source and checks; focused GPUI nextest still runs only one test.
- Blocked contract: `TextElement` must detect approximate highlighting and call `catch_up`, but `EditorEngine.highlighter` is private and its public API exposes neither status nor catch-up. This plan restricts additive `editor.rs` methods to IME needs. Resume after a plan amendment authorizes additive highlighter status/catch-up methods (with tests), then implement TextElement, complete IME and command semantics, and run spike assertions 1–8 and all required gates. References: `crates/emaki-core/src/editor.rs`, `crates/emaki-core/src/highlight.rs`, design §3.2 and §3.7.1. No Zed code adapted.

- 2026-11-30 operator: Amendment A1 authorizes additive `EditorEngine::highlight_is_approximate` / `catch_up_highlight` (see editor.rs section). Resume: implement TextElement/TextHost, complete IME and command semantics, spike (b) assertions 1-8, and all gates.

- A1 continuation: added the additive highlighter methods and a convergence test, `TextHost`, focused geometry/input tests, and clearing an empty IME composition. References are listed in `text_element.rs`; no snippets adapted. Source hashes: `tmp/gpui-port-20261130/gpui-port-07-gpui-text-foundation/a1-final-hashes.txt`.
- Still incomplete: `TextElement` layout, wrapping, painting, snapshot publication and highlight refresh; input surface invalidation, clipboard and precise IME geometry; and the exact spike (b) selection assertion (the added test checks the target bytes but `select` expands hits to sentences). The required focused tests and checks pass on the moving shared tree, but do not establish those missing contracts. Logs are in the plan evidence directory. Formal review and serial integration remain pending.

- Continuation 2: implemented `TextElement` visible shaping, wrapping, tab mapping, token/decor styles, selection/cursor/gutter paint, clipped snapshot publication, wrap-height updates and highlight catch-up refresh. Added clipboard and IME surface-invalidation adapters, stale-checked IME bounds, and exact lasso extraction and text mapping tests. IME bounds are conservative to the containing run/row because snapshots contain word rectangles; offscreen wrap heights remain estimated until measured. References are cited in module docs; no snippets adapted. Source hashes: `tmp/gpui-port-20261130/gpui-port-07-gpui-text-foundation/c2-final-hashes.txt`.
- Moving-tree checks: `check-gpui`, scoped rustfmt, `check`, GPUI layout/input nextest (7 passed), text-element nextest (3 passed), core editor nextest (2 passed), and GPUI clippy all exited 0; logs use the `c2-final-` prefix in the evidence directory. The serial post-wave gate and formal reviews remain downstream.

- Continuation 3: precise IME UTF-16 bounds now use shaped character and whitespace geometry stored alongside the current surface snapshot, with revision, composition and clipping checks. Snapshot-only `bounds_for_range` remains a conservative compatibility helper; hosts should use `bounds_for_utf16_range`. Preserved wrap-height estimates on document edits to avoid scroll jumps. Added display-free geometry, staleness and wrap-height tests. Current hashes and moving-tree logs use the `c3-final-` prefix in the evidence directory. `check-gpui`, scoped rustfmt, `check`, GPUI layout/input nextest (8 passed), text-element nextest (4 passed), core editor nextest (2 passed), and GPUI clippy exited 0. Formal review and serial integration remain downstream.
