# gpui-port-05-core-protocol

- **planId**: `gpui-port-05-core-protocol` · **planPath**: `impl-plans/active/gpui-port-05-core-protocol.md`
- **Wave**: 1 (continuation session-995) · **dependsOn**: none pending. Accepted dependency: `gpui-port-02-core-lasso-stream`. It builds on the frozen public API of `gpui-port-03-core-rich-media` as landed at 3b54ea2; plan 03 is review-only this run and must not change that API.
- **Design**: §3.1 (protocol is the lossless boundary; native parts are not required to use it), §3.9 (protocol), §2 (Protocol row: `wire_eq_direct` is proved generically; the concrete codec is tested only). Lean: `proofs/Emaki/Protocol.lean` (`Backend`, `WireCodec`, `runDirect`, `runViaWire`).

## Intent & Context
Implement `crates/emaki-core/src/protocol.rs`, currently a placeholder created by plan 02. It is a deterministic backend over the editor, rich, canvas, stream and lasso operations that the kit parts use, with a zero-dependency line-oriented wire codec. Rust instantiates the Lean premise `decode ∘ encode = some` as a property test and checks `run_via_wire == run_direct`.

## Non-goals
- No WASM, no networking, no serde. Parts are not rewired to use the protocol (design §3.1). No Lean changes.

## Pinned contracts
- `pub enum FrontendCommand` (closed):
  - Editor: `InsertText(String)`, `DeleteBackward`, `DeleteForward`, `SetSelection { anchor: usize, head: usize }`, `Undo`, `Redo`, `ScrollTo(i64)` (px)
  - Rich: `InsertElement { anchor: usize, media: MediaKindWire }`, `SeekVideo { id: u64, t_ms: u64 }`
  - Canvas: `CanvasAddRect { x0: i32, y0: i32, x1: i32, y1: i32 }`, `CanvasDelete(u64)`, `CanvasUndo`, `CanvasRedo`
  - Stream: `ComposerInsert(String)`, `Submit`, `StartStream`, `AppendStream { id: u64, chunk: String }`, `FinishStream(u64)`, `NavigateHistory(usize)`
  - Lasso: `LassoSelect { poly: Vec<SurfacePt>, targets: Vec<LassoTarget> }`

  Use the existing core APIs to execute each one. `MediaKindWire` is a small local enum mirroring `MediaKind`'s Image, Video and Custom variants with only the string/number fields.
- `pub struct BackendEngine { editor: EditorEngine, rich: RichStore, canvas: CanvasDoc, stream: StreamState, last_selection: Option<SelectionExtracted> }` with `pub fn new(initial_text: &str) -> Self`.
- `pub enum StatePatch { None, DocChanged { revision: u64 }, SelectionChanged, StreamChanged, CanvasChanged, LassoSelected }`
- `pub fn dispatch(&mut self, cmd: FrontendCommand) -> StatePatch`. It is deterministic and never panics. A rejected op gives `StatePatch::None`.
- `pub struct RenderFrame { pub text: String, pub selection: (usize, usize), pub revision: u64, pub stream_entries: Vec<(u64, String, bool)>, pub canvas_shape_ids: Vec<u64>, pub last_selection_text: Option<String> }` (`PartialEq`, `Debug`) and `pub fn snapshot(&self) -> RenderFrame`.
- Wire codec:
  - `pub fn encode(cmd: &FrontendCommand) -> String` and `pub fn decode(line: &str) -> Option<FrontendCommand>`.
  - One command per line: a tag, then fields separated by single spaces.
  - Strings are escaped `\\`→`\\\\`, space→`\\s`, newline→`\\n`, CR→`\\r`, tab→`\\t`, so an encoded command never contains a raw space inside a field or a newline.
  - Lists are written as a count followed by their elements.
- `pub fn run_direct(engine: &mut BackendEngine, cmds: &[FrontendCommand]) -> Vec<StatePatch>` and `pub fn run_via_wire(engine: &mut BackendEngine, cmds: &[FrontendCommand]) -> Option<Vec<StatePatch>>`. The second encodes each command and decodes it before dispatch; it returns `None` if any decode fails.

## File-level changes
- `crates/emaki-core/src/protocol.rs` only. If it would exceed ~800 lines, split it into `protocol/wire.rs` (a codec submodule declared from `protocol.rs`).

## Patterns to imitate
- `crates/emaki-core/src/editor.rs:EditorEngine::insert_text`/`undo` usage; Lean `runDirect`/`runViaWire` shape in `proofs/Emaki/Protocol.lean`.

## Pitfalls
- Decoding untrusted input: wrong arity, a non-numeric field, an unknown tag or a bad escape → `None`, never a panic.
- Strings may contain `U+FFFC`, emoji, `\\s` literally, or be empty. Represent the empty string distinctly, for example a lone `\\e` token, and document the choice.
- Do not edit `lib.rs`. Plan 02 already declared `pub mod protocol;`. Re-exports, if any are wanted, are added by plan 15.

## Tests (input → expected)
- A round trip for every variant: `decode(&encode(c)) == Some(c)` (derive `PartialEq`).
- A fixed-seed xorshift generator of 500 random commands (random Unicode strings including space, newline, backslash and `U+FFFC`) → round trip holds for all of them. Starting from equal engines, `run_via_wire` returns the same patches as `run_direct`, and the final `snapshot()` values are equal.
- `decode("Bogus 1")`, `decode("InsertText")` and `decode("SetSelection a b")` → `None`.
- A stream scenario: StartStream, AppendStream(id, "hi"), Submit with an empty composer → snapshot entries match the expected values.

## Verification (each must exit 0)
- `mise run check`
- `mise x -- rustfmt --edition 2024 --check crates/emaki-core/src/protocol.rs` (plus any `protocol/*.rs`) → no diff (blocking).
- `mise x -- cargo nextest run -p emaki-core -E 'test(/protocol/)'` → pass (blocking).
- `mise run clippy-core` → **advisory**. It blocks only on diagnostics in this plan's own writePaths. Other files' diagnostics are recorded as sibling drift and are not edited. The serial post-wave gate enforces the crate-wide result.

## Done criteria
- Pinned API present. Property tests pass with 500 generated commands. No panics on malformed input. The progress log has hashes.

## Progress Log
(worker appends here)

- 2026-11-30: Implemented the pinned backend, wire codec, and protocol tests. Empty wire strings use `\e`; malformed tokens and arity are rejected. Lean proves generic equivalence; the concrete Rust codec is tested, not proved.
- Final source SHA-256: `protocol.rs` `82046566396496c1d6c89d6a3ce82172db40b2c921fe191ccee896319ff5cff6`; `protocol/wire.rs` `0789705de5a2feaeb28d7a461599a6acf0b08115132940b7241bb3ca96bf34ed`; `protocol/tests.rs` `74cb962d7ea7c53e1b7828f8193fa591d08875458721e36b42cde12baf388121`.
- On the shared moving tree: `mise run check`, scoped rustfmt check, protocol nextest (5 passed), `mise run verify:fast` (37 passed), and `mise run verify` (53 passed) exited 0. Full logs and per-edit intentions are under `tmp/gpui-port-20261130/gpui-port-05-core-protocol/`. Independent review and the serial post-wave gate remain downstream.
- 2026-11-30 integration repair `IR-W1-P05-RICH-HISTORY-ALIGN`: pair rich snapshots with successful nonempty editor history transactions, including identical replacements; map anchors only when text changes. Regression failed before the fix (1 failed, exit 100, `repair-negative2.log`) and passed afterward (6 protocol tests). Direct and wire paths agree through both undo operations.
- Repair SHA-256 before → after: `protocol.rs` `82046566396496c1d6c89d6a3ce82172db40b2c921fe191ccee896319ff5cff6` → `7a955fa5997e9672cc2fe7d174fadc5a0bfe092b6049cc00fabb18998ab60ee9`; `protocol/tests.rs` `74cb962d7ea7c53e1b7828f8193fa591d08875458721e36b42cde12baf388121` → `356f7f3778d10da64562a9ff63c51240ca975c56309911929e9116c9ac03b341`; `protocol/wire.rs` unchanged `0789705de5a2feaeb28d7a461599a6acf0b08115132940b7241bb3ca96bf34ed`; `editor.rs` unchanged `dfcaa210f037c1282f8e83b87d1676cfa30f4b99609ef1a88d56a38ecae199fe`.
- Fresh moving-tree verification: `mise run check`, scoped rustfmt, protocol nextest (6/6), `mise run verify:fast` (38/38) and `mise run verify` (64/64) passed; complete `repair-*.log` files and edit intentions are in `tmp/gpui-port-20261130/gpui-port-05-core-protocol/`. Independent re-review and serial integration remain downstream.
