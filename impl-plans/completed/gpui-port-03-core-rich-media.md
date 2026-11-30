# gpui-port-03-core-rich-media

- **planId**: `gpui-port-03-core-rich-media` · **planPath**: `impl-plans/active/gpui-port-03-core-rich-media.md`
- **Wave**: 1 · **dependsOn**: none · **Continuation (session-995) wave 1: review-only**. See "Continuation session-995 scope" below.
- **Design**: §3.5 (Video core model `MediaPlayback`: slot-authoritative, `last_slot` estimate/exact, transitions; `emaki-doc-v1` persistence), §3.7 (custom elements), §2 matrix row Rich (round trip is tested only).

## Intent & Context
`emaki-core::rich` needs three additions:
- the pure **video playback state machine** that the GPUI media provider (plan 08) drives,
- a **custom element** media kind for host-defined elements,
- the zero-dependency **`emaki-doc-v1` JSON envelope** codec.

Existing state: `crates/emaki-core/src/rich.rs` (311 lines) has `MediaKind::{Image, Video{src, poster, duration_ms, playing, position_ms}, Canvas}`, `RichStore::{toggle_video_playback, seek_video}`. The legacy GPUI view `crates/emaki-gpui/src/rich_view.rs` matches on `MediaKind`, and it must keep compiling until plan 15 deletes it.

## Non-goals
- No ffmpeg or process code (plan 08). No GPUI code beyond the single compile-fix arm described below. No Lean changes. Do not change the existing `MediaKind::Video` fields or the existing `RichStore` method signatures.

## File-level changes and pinned contracts
1. `crates/emaki-core/src/rich.rs`: declare `mod playback; mod persist;` and re-export `pub use playback::{MediaPlayback, PlaybackState};` and `pub use persist::{DocEnvelope, PersistError, from_json, to_json};`. Add `MediaKind::Custom { kind: String, payload: String }`. Update every internal `match` accordingly.
   - Add the side table `RichStore` → `playback: BTreeMap<u64, MediaPlayback>` with `pub fn playback(&self, id: u64) -> Option<&MediaPlayback>` and `pub fn playback_mut(&mut self, id: u64) -> Option<&mut MediaPlayback>`.
   - `insert_element` for a `Video` creates an `Unloaded` entry. Element removal through `map_through_edit` drops it.
   - Keep `toggle_video_playback`/`seek_video` working with their current semantics (the legacy view uses them).
2. New `crates/emaki-core/src/rich/playback.rs`. **Pinned API, used by plans 08, 12 and 13:**
   - `pub enum PlaybackState { Unloaded, Loading, Ready, Playing, Paused, Ended, Unavailable(String) }`
   - `pub struct MediaPlayback { pub state: PlaybackState, pub position_slot: u64, pub rate: u32, pub last_slot: u64, pub last_slot_exact: bool, pub duration_ms: u64 }`
   - `pub fn position_ms(&self) -> u64` = `position_slot * 1000 / rate` (floor; 0 if rate == 0). This is derived only and never converted back into a slot.
   - `pub fn slot_for_ms(&self, t_ms: u64) -> u64` = `min(floor(t*rate/1000), last_slot)`.
   - Transitions:
     - `loaded(&mut self, duration_ms: u64, rate: u32)`: sets `last_slot = max(0, ceil(duration_ms*rate/1000) - 1)`, `last_slot_exact = false`, state `Ready`.
     - `play()`: from Ready or Paused → Playing; from Ended → Playing with `position_slot = 0`.
     - `pause()`: Playing → Paused.
     - `seek(t_ms) -> u64`: sets `position_slot = slot_for_ms(t)` and returns the slot. The state is unchanged except Ended → Paused.
     - `begin_loading()`: → Loading, keeping the slot.
     - `presented(slot: u64)`: sets `position_slot`. Loading → back to the state before loading (store `resume_state`).
     - `stream_ended(last_presented: Option<u64>)`: Some(s) → Ended, `position_slot = s`, `last_slot = s`, `last_slot_exact = true`; None → `Unavailable("no video frames")`.
     - `failed(reason: String)`: → Unavailable.
   - `pub fn controls_enabled(&self) -> bool`: false for Unloaded, Loading and Unavailable.
3. New `crates/emaki-core/src/rich/persist.rs`: a hand-written JSON writer plus a recursive-descent reader (zero dependencies). The pinned envelope (field order fixed on write; the reader accepts any order and ignores unknown keys):
   ```json
   {"format":"emaki-doc-v1","docFormat":"plain|markdown|rich|code","language":"rust|...","text":"...",
    "spans":[{"from":0,"to":3,"bold":true,...}],"blocks":[{"line":0,"align":"left",...}],
    "elements":[{"id":1,"anchor":5,"display":"block","metrics":{...},"media":{"kind":"image","src":"..","alt":".."}}],
    "canvases":[{"id":7,"title":"..","camera":{...},"shapes":[...]}]}
   ```
   - `pub struct DocEnvelope { pub doc_format: String, pub language: Option<String>, pub text: String, pub store: RichStore, pub canvases: Vec<crate::canvas::CanvasDoc> }`
   - `pub fn to_json(env: &DocEnvelope) -> String` and `pub fn from_json(s: &str) -> Result<DocEnvelope, PersistError>`.
   - `PersistError { pub offset: usize, pub message: String }`.
   - Canvas serialisation reads `CanvasDoc` through its public API. Deserialisation rebuilds canvases **only** through the additive `CanvasDoc::restore` described in the Amendment below (superseding the earlier "do not edit canvas.rs" rule).
4. `crates/emaki-gpui/src/rich_view.rs` (sharedPath): **only** add the `MediaKind::Custom { .. }` arm(s) needed for exhaustive matches, rendering a plain placeholder `div()` with the `kind` text. No other edits.

## Patterns to imitate
- `crates/emaki-core/src/rich.rs:ElementMetrics::clamped` and `BlockLayout::clamped` style; tests in the `rich.rs` tests module.

## Pitfalls
- JSON strings: escape `"` `\\` control chars and handle `\uXXXX` including surrogate pairs on read. Text containing `U+FFFC` must round-trip byte-exactly.
- Floats (metrics, canvas points): write with Rust `{}` formatting of `f32`/`f64`, which round-trips. Reject NaN/inf on write by clamping to 0, and document this.
- `ceil(duration_ms*rate/1000)` must use integer arithmetic (`(d*r + 999)/1000`) in `u64`. A duration of 0 → `last_slot = 0`.
- The `rate == 0` guard everywhere; never divide by zero.
- Do not break `seek_video`/`toggle_video_playback` behaviour; there are existing tests and the legacy view.

## Tests (input → expected)
- `loaded(1000, 10)` → `last_slot == 9`. `seek(1000)` → 9. `seek(550)` → 5. `loaded(1001, 10)` → `last_slot == 10` (an estimate, exact = false).
- R=3: `presented(1)` → `position_ms() == 333`. Pause, then resume through `play()` → `position_slot` is still 1 (never reconstructed from ms).
- `stream_ended(Some(9))` → Ended, `last_slot == 9`, exact. `play()` from Ended → slot 0, Playing. `stream_ended(None)` → `Unavailable("no video frames")`.
- `controls_enabled` is false in Loading and Unavailable.
- Persist: an envelope with a CJK/emoji/`U+FFFC` text, an image, a video, a custom element and a canvas with 2 shapes → `from_json(to_json(x)) == x` (derive or implement `PartialEq` where needed). Malformed JSON → `Err` with the offset. An unknown key is ignored. A wrong `format` value → `Err`.

## Verification (each must exit 0)
- `mise run check`
- `mise x -- rustfmt --edition 2024 --check crates/emaki-core/src/rich.rs crates/emaki-core/src/rich/*.rs crates/emaki-gpui/src/rich_view.rs` → no diff (blocking).
- `mise x -- cargo nextest run -p emaki-core -E 'test(/rich/)'` → pass (blocking).
- `mise run clippy-core` → **advisory**. It blocks only on diagnostics in this plan's own paths. Other files' diagnostics are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide `verify:fast`.
- `mise run check-gpui` → the legacy `rich_view.rs` still compiles with the new variant.
- `wc -l crates/emaki-core/src/rich.rs crates/emaki-core/src/rich/*.rs` → each < 1000.

## Done criteria
- The pinned API exists. Tests pass. The `rich_view.rs` diff is limited to `Custom` arms. The `canvas.rs` diff is limited to the additive restore API, accessors and tests from the Amendment. The progress log has hashes and references the amendment.

## Amendment 2026-11-30 (integration-paths-outside-writePaths / blocked-wave-scope-or-contract, round 1)
- **Trigger**: integration-review finding `SR1-P03-CANVAS` (high). `CanvasDoc` keeps `shapes` and `next_shape_id` private (`crates/emaki-core/src/canvas.rs:163,166`), so persisted shape IDs cannot be restored. Evidence: `tmp/gpui-port-20261130/gpui-port-03-core-rich-media/canvas-prerequisite.log`.
- **Scope decision**: `crates/emaki-core/src/canvas.rs` is added to this plan's ownership for additive changes only. It was in sharedPaths in round 1 and moved to **writePaths** in round 2. There is no clash: plan 06 (the only other canvas.rs owner) depends on this plan, and plan 09 only reads canvas.rs.
- **Additive contract (pinned)**:
  - `pub fn restore(id: u64, title: String, camera: CanvasCamera, shapes: Vec<Shape>) -> Result<CanvasDoc, RestoreError>`
  - `pub struct RestoreError { pub duplicate_id: u64 }` (`Debug`, `PartialEq`)
  - Duplicate shape IDs → `Err` (Canvas.lean `UniqueIds`).
  - `next_shape_id = max(shape ids) + 1`, or 1 when `shapes` is empty.
  - Undo/redo stacks are empty after restore.
  - Add read accessors (`id()`, `title()`, `camera()`) only if they are missing, and only as needed for serialisation.
- **Forbidden**: changing any existing `CanvasDoc`/`Shape`/`CanvasCamera` signature or behaviour; making `shapes`/`next_shape_id` public fields; editing `lib.rs`; narrowing the round-trip test to non-ID data.
- **Added tests**:
  - Restore with duplicate IDs → `Err`.
  - Restore of shapes with IDs {3,7}, then `add_shape` → ID 8.
  - Restore of empty shapes, then `add_shape` → ID 1.
  - `from_json(to_json(env))` with a canvas whose shapes have IDs {3,7} (after deletions) → equal IDs, shapes, camera and title.
- **Added verification**:
  - `mise x -- rustfmt --edition 2024 --check crates/emaki-core/src/canvas.rs`
  - `mise x -- cargo nextest run -p emaki-core -E 'test(/rich|canvas/)'` → all pass, including the existing canvas tests.

## Amendment 2026-11-30 (integration-paths-outside-writePaths, round 2)
- **Trigger**: dispatch-plans (checkpoint `eeee8ce`, amendmentRound 1) still reports `crates/emaki-core/src/canvas.rs` as outside manifest **writePaths**, because round 1 listed it only in sharedPaths.
- **Decision**: move `crates/emaki-core/src/canvas.rs` from this plan's sharedPaths to its **writePaths**. The round-1 additive contract, forbidden changes, tests and verification are unchanged.
- **Ownership ordering**: plan 06 keeps canvas.rs in its sharedPaths for parity fixes only. Plan 06 dependsOn this plan, so the two never write in the same wave. Plan 09 only reads canvas.rs.

## Continuation session-995 scope (review-only, wave 1)
- **Intent**: the implementation landed at 3b54ea2 and passes the combined gate. This run only does a test-integrity / adversarial self-audit of the tests listed in "Tests (input → expected)" above and in the Amendments, then fixes the findings. The independent Opus review then records the decision.
- **Frozen contract (invariant)**: do not change any public item in `crates/emaki-core/src/rich.rs`, `rich/*.rs` or `canvas.rs`: `MediaPlayback`, `PlaybackState`, `DocEnvelope`, `to_json`, `from_json`, `PersistError`, `MediaKind::Custom`, `CanvasDoc::restore`, `RestoreError`. Plans 05, 08, 12 and 13 build against them in this same run. Fixes are limited to test code, plus minimal behaviour fixes when a strengthened test exposes a real defect against design §3.5. Record such a fix explicitly in the Progress Log.
- **Audit checklist** (record each item as `pass`/`fixed: <what>` in the Progress Log):
  1. Every bullet in "Tests (input → expected)" and the Amendment restore cases (duplicate IDs → `Err(DuplicateId)`, {3,7} then `add_shape` → 8, empty then `add_shape` → 1, `u64::MAX` → `IdSpaceExhausted`) maps to a named `#[test]`. List the names.
  2. Each test asserts the concrete expected value (slot numbers, `last_slot_exact`, `Err` variant and offset, IDs), not just `is_ok()`, `!is_empty()` or a value compared with itself. A round-trip test must compare the full structure (`PartialEq`) **and** at least one hand-written expected JSON fragment (e.g. `"format":"emaki-doc-v1"`), so an encoder/decoder pair that is symmetric but wrong cannot pass.
  3. Negative cases are present: malformed JSON → `Err` with the byte offset, wrong `format` → `Err`, unknown key ignored, and `controls_enabled == false` in `Loading` and `Unavailable`.
  4. No test is `#[ignore]`d and no test is cfg-gated away.
- **Non-goals**: no new features, no refactors, no edits to `rich_view.rs` beyond the existing `Custom` arm, no edits outside writePaths.
- **Verification (each must exit 0; save complete logs under `tmp/gpui-port-20261130/gpui-port-03-core-rich-media/s995-*.log`)**: `mise run check`; `mise x -- cargo nextest run -p emaki-core -E 'test(/rich|canvas/)'` (record the pass count, which must be ≥ the pre-audit count); `mise x -- rustfmt --edition 2024 --check crates/emaki-core/src/rich.rs crates/emaki-core/src/rich/*.rs crates/emaki-core/src/canvas.rs`; `mise run check-gpui`; `git diff --stat -- crates/emaki-core/src/rich.rs crates/emaki-core/src/rich crates/emaki-core/src/canvas.rs`, which must show only test-module or recorded-fix hunks.
- **Done**: the checklist is recorded with test names, all commands exit 0, there are no public-signature changes, and pre/post hashes are logged.

## Progress Log
(worker appends here)

- Redispatch (round 2 amendment, `SR1-P03-CANVAS`): added `CanvasDoc::restore` with duplicate-ID tests and allocation tests, playback transitions and video side table, and Custom placeholder arm. Pre/post hashes: `tmp/gpui-port-20261130/gpui-port-03-core-rich-media/redispatch-{pre,post}-hashes.txt`. Focused rich/canvas tests: 5 passed. JSON codec, round-trip test, and persistence APIs remain **incomplete**; finding is not yet resolved. `u64::MAX` as a restored shape ID cannot satisfy the specified max+1 allocation in `u64`; current saturating calculation needs a contract decision or safe handling before completion. See redispatch logs in the same evidence directory. Formal reviews and integration remain downstream.

- SR2 redispatch (`SR2-P03-U64MAX`): integration review resolved the restore contract as `RestoreError::{DuplicateId(u64), IdSpaceExhausted}`; `checked_add` rejects `u64::MAX`. The existing {3,7}, duplicate and empty tests remain, with a MAX case added. Pre/post source hashes: `tmp/gpui-port-20261130/gpui-port-03-core-rich-media/sr2-{pre,post}-hashes.txt`. Scoped nextest passed 5/5; `mise run check`, `check-gpui`, rustfmt and `verify:fast` passed. Workspace `verify` failed on sibling `crates/emaki-gpui/src/kit/layout.rs:84` clippy `collapsible_if`. The persistence codec and its required tests remain incomplete; SR2 is only partially addressed. Codec round-trip is tested-only, not Lean-proved. Formal reviews remain downstream.

- Continuation 1 (`SR2-P03-U64MAX`): implemented the zero-dependency `emaki-doc-v1` codec and exports in `rich/persist.rs`, `rich/json.rs`, and `rich/persist_canvas.rs`; canvases are rebuilt through `CanvasDoc::restore`. The round-trip test covers CJK, emoji, U+FFFC, image/video/custom media, styles and canvas IDs {3,7}; parser tests cover surrogate pairs and malformed syntax. Legacy video toggle/seek and canvas ID exhaustion are exercised. `continuation1-nextest.log`: 8/8; `continuation1-verify-fast.log`: 31/31. Check, scoped rustfmt and check-gpui passed. Workspace `continuation1-verify.log` still fails on sibling `crates/emaki-gpui/src/kit/layout.rs:84` clippy; serial integration must resolve and rerun it. Persistence is tested, not Lean-proved. Formal review remains downstream. Pre/post hashes: `continuation1-pre-hashes.txt` and `continuation1-post-hashes.txt` in this plan's evidence directory.

- 2026-11-30 operator reconciliation after session-994: the sibling `kit/layout.rs:84` clippy diagnostic was fixed by plan 07 continuation 1. The combined working tree now passes `mise run verify` (fmt-check, workspace clippy -D warnings, 33/33 nextest) and `mise run formal:verify`. This plan's implementation is complete; only its formal test-integrity/adversarial review remains.

- Session-995 review-only self-audit: (1) pass: `rich_playback_transitions`, `persist_round_trip_rich_and_canvas`, and `canvas_restore_ids` cover the listed playback, persistence, duplicate, {3,7}, empty and MAX cases. (2) fixed: added explicit Ended/slot/restart assertions, literal JSON format and custom-kind fragments, and exact malformed-input offset; round trip compares the entire envelope. (3) pass: `persist_round_trip_rich_and_canvas` checks malformed JSON, wrong format and ignored unknown keys; `rich_playback_transitions` checks disabled Loading and Unavailable controls. (4) pass: no ignored or conditionally gated individual tests. `json_surrogate_and_escaped_strings` and `json_rejects_invalid_syntax_with_offsets` cover parser edge cases. Focused suite 8/8, matching the pre-audit count. Check and scoped rustfmt passed; check-gpui, verify:fast and verify encountered concurrent sibling `protocol.rs` work (missing `protocol/wire.rs`, invalid `UserEvent::Input`). Rerun those gates after sibling reconciliation. Logs and pre/post hashes: `tmp/gpui-port-20261130/gpui-port-03-core-rich-media/s995-*`. No public signatures changed; persistence is tested, not Lean-proved. Independent review remains downstream.

- Session-995 continuation 1: the sibling protocol obstruction cleared. `mise run check-gpui` passed; `mise run verify:fast` passed 36/36 tests; `mise run verify` passed 52/52 tests; focused rich/canvas nextest passed 8/8. Complete logs and source hashes are in `tmp/gpui-port-20261130/gpui-port-03-core-rich-media/s995-cont1-*`. Independent reviews remain downstream.
