# gpui-port-14-stream-composer

- **planId**: `gpui-port-14-stream-composer` · **planPath**: `impl-plans/active/gpui-port-14-stream-composer.md`
- **Wave (continuation run 2, session-996)**: 3, alone (plan 11 is accepted at 3871ea2). Previous header: **Wave**: 3 (continuation session-995) · **dependsOn**: `gpui-port-11-code-editor-part`, `gpui-port-12-document-view-part`, `gpui-port-13-rich-editor-part`
- **Design**: §3.7 row `StreamComposer`, §3.9 (`stream` semantics); TASK-009 native half (the WASM half is deferred).

## Intent & Context
Implement `kit::stream_composer::StreamComposer`, a composition helper for chat or log host apps. It contains no networking. It stacks a `DocumentViewPart` (history, `DocumentSource::Stream`) above a composer that is either a `CodeEditorPart` or a `RichEditorPart`. Submitting emits the text, and the host streams responses back by id.

## Non-goals
- No LLM or transport code. No persistence. No WASM. No core edits.

## Pinned contract
- `pub enum ComposerKind { Code(CodeEditorConfig), Rich }`
- `pub struct StreamComposer`: implements `Render + Focusable + EventEmitter<StreamComposerEvent>`.
- `pub fn new(kind: ComposerKind, media: Arc<dyn VideoFrameSource>, customs: CustomElementRegistry, window, cx) -> Self`
- `pub enum StreamComposerEvent { Submitted { id: u64, text: String } }`
- Host API:
  - `pub fn start_stream(&mut self, cx) -> u64`
  - `pub fn append_stream(&mut self, id: u64, chunk: &str, cx)`
  - `pub fn finish_stream(&mut self, id: u64, cx)`
  - `pub fn history(&self, cx: &App) -> StreamState` (a clone)
  - `pub fn history_view(&self) -> &Entity<DocumentViewPart>`
  - `pub fn composer_text(&self, cx: &App) -> String`
- Submit flow:
  1. On the composer's `Submitted` event, read the composer text.
  2. Mirror it into `StreamState::composer` (as one `edit_composer` replacing the whole composer) and call `submit_composer()`.
  3. If it returns `Some(id)`: clear the composer part through its API, call `DocumentViewPart::update_stream`, and emit `Submitted { id, text }`.
  4. Empty text → no-op (Lean `submitComposer` semantics).

## File-level changes
- `crates/emaki-gpui/src/kit/stream_composer.rs` only.

## Patterns to imitate
- `cx.subscribe(&entity, ...)` event wiring between entities in gpui. `DocumentViewPart::update_stream` (plan 12).

## Pitfalls
- All history mutations go through `DocumentViewPart::update_stream`, so the scroll anchor and lasso invalidation are handled there. Do not keep a second `StreamState` copy that can diverge.
- An append to an unknown or finished id is a no-op.
- Two composers in one window must be independent.

## Tests (pure orchestration helper `fn submit(state: &mut StreamState, text: &str) -> Option<u64>`) (input → expected)
- `"hi"` → `Some(0)`, one User entry, composer empty.
- `""` → `None`, state unchanged.
- `start_stream` while a user message exists, append "a", finish, append "b" → content "a".

## Verification (each must exit 0)
- `mise run check-gpui`
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::stream_composer/)'`
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings`

## Done criteria
- Pinned API present. Tests pass. The progress log has hashes.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 2)
- Preventive, for the same root cause as the plan 12/13 blocker. This plan runs alone in its wave and owns the shared, gitignored Cargo directory `target`, listed in both writePaths and artifactRoots. It may write there only through the mise and `mise x --` cargo tasks in its verification, and must not set CARGO_TARGET_DIR. This follows the accepted plan 08 precedent. No other change.

## Continuation run 3 design sync (2026-11-30, session-997)
- Design §3.7 `StreamComposer` row now matches the pinned contract above: `StreamComposerEvent::Submitted { id, text }`. Here `id` is the **user entry ID** returned by `submit_composer`, and an empty submit emits nothing. A host streams its response by calling `start_stream()` and passing the **returned stream ID**, which is distinct from the user entry ID, to `append_stream` and `finish_stream`. No scope, path or API change.
- Additional test (pure helper) → `submit("hi")` returns `Some(0)`, and a following `start_stream` returns `1`, a value different from the submitted ID. `append_stream(1, "a")` changes entry 1 only, and entry 0 keeps its text "hi".
- Every cargo, nextest and clippy command uses the shared `target/` through mise. Do not set `CARGO_TARGET_DIR`. Record log paths and exit codes in the Progress Log.

## Continuation run 4 (2026-11-30, session-998)
- Wave 2, alone. It starts only after plan 13 passes implementation review and the serial post-wave-1 `mise run verify` exits 0. Plan 12 is accepted at 4741f82 (`DocumentViewPart::update_stream`, `DocumentSource::Stream`). Today `kit/stream_composer.rs` is a 1-line stub.
- No scope, path, API or test change. Use plan 13's existing public API only: `RichEditorPart::new`, `text`, `clear`, and `RichEditorEvent::Submitted`. Do not edit `kit/rich_editor*`, `kit/document_view*`, `kit/code_editor.rs` or `kit/mod.rs`. Plan 15 owns the re-exports in `kit/mod.rs`. The module is already declared there, so `crate::kit::stream_composer::*` is reachable.
- Verification is unchanged (above). Log each command by direct redirection to `tmp/gpui-port-20261130/gpui-port-14-stream-composer/run4-<name>.log` and record its status in `run4-<name>.exit`. Add `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/stream_composer.rs` → no diff, and `wc -l crates/emaki-gpui/src/kit/stream_composer.rs` → < 1000.

## Progress Log
(worker appends here)

- 2026-11-30, continuation run 4: implemented `stream_composer.rs` with independent history/editor entities, code/rich submit subscriptions, focused editor forwarding, and ID-addressed host operations via `DocumentViewPart::update_stream`. Submit emits the user ID; the response gets its own ID. Pure orchestration tests cover empty submit, separate states, ID separation, and finished/unknown append. Two live composers in one window are structurally independent; a display-based integration test was not run. No Lean model was changed; orchestration is tested, not proved.
- Source and plan pre/post SHA-256 records: `tmp/gpui-port-20261130/gpui-port-14-stream-composer/run4-pre.sha256`, `run4-plan-pre.sha256`, `run4-post.sha256`. Per-edit intent is recorded alongside them. Plan 15 owns re-exports and demo integration; formal review remains downstream.
- Verification (all exit 0; complete `.log` and `.exit` files under `tmp/gpui-port-20261130/gpui-port-14-stream-composer/`): `mise run check-gpui` (`run4-check`); `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::stream_composer/)'` (`run4-nextest`, 2 passed); `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` (`run4-clippy`); `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/stream_composer.rs` (`run4-rustfmt`); `wc -l crates/emaki-gpui/src/kit/stream_composer.rs` (`run4-lines`, below 1000); `mise run verify` (`run4-verify`, 154 passed).
