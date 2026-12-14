# diagram_command implementation

Package `emaki_diagram_command` (`odin/diagram_command`), Odin dev-2026-12. Port of
`.raven/emaki-baseline/crates/emaki-diagram-core/src/command.rs` and `tests/command_api.rs`
following `design.md`. Depends only on the sibling packages `diagram_edit`, `diagram`,
`diagram_io`, `diagram_catalog` and `diagram_svg`; no Metal or UI dependency.

## Verification after round 2

Run `mise run test:diagram-command` from the repository root. All 30 native
tests passed in debug, speed and assertion-disabled builds. Raven audited
60 Lean theorems. Ten deterministic Quint runs passed, and the Odin replay
matched 100 generated histories at depth up to 60 (seed 12345), with zero
leaks and zero invalid frees. These checks cover the model described below.

The SVG fixture now supplies a text rectangle so invalid label content
reaches the XML encoder. The typed apply test also injects allocation
failures while copying created IDs. A separate failed JSON response copy
is followed by redo on the same session.

## Files

| file | contents |
| --- | --- |
| `types.odin` | `Status` (native), `Error_Code` (13 wire codes, kept distinct), `Command_Error`, command and response unions, result and decoded/wire owners with `*_destroy`, status mapping from the sibling packages |
| `session.odin` | `Session` (D, U, R via `edit.Session`, borrowed catalog C, camera K, prepared scene with spatial index I), `session_init`, `from_jsonl`, `session_destroy`, `replace_catalog`, borrowed getters, `can_undo`/`can_redo`, `commit` |
| `execute.odin` | `execute` = `prepare` + `commit`; per-command preparation (apply_ops, undo, redo, camera, queries) |
| `query.odin` | list_shapes, scene_outline (Rust `total_cmp` order, `{:?}` labels), get_element detail, export_svg (via `diagram_svg`), export_jsonl (via `diagram_io`) |
| `decode.odin` | serde_json-compatible command decoding: `invalid_json`, `missing cmd`, `unknown_command`, `unknown_field` (byte order), per-op checks in order, sorted-present fields then declaration-order omissions |
| `wire.odin` | `encode_command`, `encode_response`, `encode_error`, `execute_json` (render between prepare and commit) |
| `command_test.odin` | native tests (below) |
| `Command.lean` | proved model of history, camera, reload, index coherence and preflight position |
| `command.qnt` | Quint model with `safe` invariant and nine `*_run` witnesses |
| `replay/main.odin` | ITF replay driver against real sessions |

## Contracts

* **Transaction.** `prepare` builds everything (candidate document revision, candidate scene
  and index, response, camera) and publishes nothing. `commit` performs only infallible pointer
  transfers and destruction. `execute_json` renders the final bytes between the two, so a failed
  render leaves the session untouched.
* **Mutations.** An `apply_ops` batch runs on a private `edit.Session` initialized from a copy
  of the current document through `edit.apply_batch` (ref lookup, validation, atomicity and
  count semantics are not duplicated). Its candidate revision is transplanted into the live
  session at commit; the live redo chain is freed only then. A failed batch therefore keeps
  document, undo, redo, generation, camera, index and catalog exactly as they were. An empty
  batch is not a revision.
* **Generation.** Each revision, undo, redo or catalog replacement takes the next generation;
  exhaustion (`max(u64)`) is `Status.Generation_Exhausted` with no state change. Camera
  commands never touch history or generation.
* **Catalog.** Borrowed until a successful `replace_catalog` or `session_destroy`. The
  replacement scene is built first; `edit.replace_catalog` then validates and publishes.
  Stale ports are returned as warnings and render through the centre fallback.
* **Ownership.** Results and replies are region-based, move-only and independent of the
  session, the catalog, the request text and the caller's buffers; each has a `*_destroy`.
  `session_init`, `from_jsonl` and `replace_catalog` leave a zero (destroyable) value on
  failure. Result and scratch allocators are separate and may fail independently.
* **Errors.** Native `Status` (`Out_Of_Memory`, `Capacity`, `Invalid_Input`,
  `Generation_Exhausted`, `Command_Error`, ...) is distinct from the 13 wire `Error_Code`s.
  Wire errors encode as `{candidates, code, field, message, op_index}`.

## Tests (`command_test.odin`)

Ports of the five `command_api.rs` tests (eleven-op wire round trip and execute, batch refs +
history + atomic `invalid_port` at op 1 field `to.port`, structured errors and prefixes,
catalog reload with stale port, empty fit camera), plus: malformed-wire table covering all 13
codes, op indices and fields; every reducer error code through the wire; serde error locations;
exact error and history bytes; every op field round trip (including `i64` adjustments and
explicit empty heads); duplicate keys; generation and depth exhaustion; zero ops versus empty
IDs; outline text; element and connector detail; shape summaries; exports and JSONL re-import;
result lifetime after edit, reload, session destruction and buffer poisoning; allocator-fault
sweeps (the n-th and every later allocation fails, for the session allocator and for the
result/scratch allocators) over mutations, history, camera, queries, wire encode/decode,
catalog reload and session construction, each checking unchanged state, retry success and zero
leaks with a tracking allocator.

## Exact commands to run (coordinator)

```
mise exec -- odin test odin/diagram_command -vet -out:.raven/diagram-command-tests
.raven/raven lean prove odin/diagram_command/Command.lean
.raven/raven quint check odin/diagram_command/command.qnt
mise exec -- quint test odin/diagram_command/command.qnt --match '_run$'
mise exec -- quint run odin/diagram_command/command.qnt --invariant safe --max-steps 12 --max-samples 200 --out-itf '.raven/diagram-command-traces-31/trace_{seed}.itf.json'
mise exec -- odin build odin/diagram_command/replay -vet -out:.raven/diagram-command-replay
# run the replay on the traces (see odin/diagram_edit/implementation.md for the exact invocation
# of the quint-odin driver CLI), then:
mise run test
```

Use a fresh `.raven/diagram-command-traces-31` directory. The replay compares every model
variable after every step; a divergence names the trace, step and field.

## Review notes

* Lean `Command.lean` states `reach_coh`: on every state reachable through any sequence of
  successful commands the index equals the builder applied to the current catalog and document.
  It also proves failure atomicity, batch/undo/redo/reload effects, camera independence and
  `firstBad_spec` (least invalid position). `Reach` omits failed commands because they publish
  the original state (`publish_error`).
* The Quint `batch` entry `0` (not a negative number) is the failing operation, so witnesses
  and replay agree; `bad_idx` is `nth(i) <= 0`.
* Not modelled in Lean or Quint: the ten reducer operations, geometry, floating point,
  ownership and allocator behaviour. Those are covered by native tests only.

## Round 2 (review.md findings 1-5)

1. **Wire parity.** `wire.odin` `m_scene_routing` writes `"avoid"` only when present (nested
   `skip_serializing_if`). Regression: `scene_routing_avoid_is_skipped_when_absent` in
   `command_round2_test.odin` (absent and present avoid, decode/encode stability, absent
   add_element ref is null).
2. **Native tests.** The six failing tests are repaired in `command_test.odin`:
   * `wire_ops_round_trip_and_execute` checks `"x":null` (update_element has no `x`);
   * `batch_ref_history_and_atomic_error` second round adds a move before undo, so
     `abcdef-one` exists while redo is pending and op 1 fails with `invalid_port`;
   * `outline_text_is_exact` uses four rows at one `y` including `-0.0` versus `0.0`;
   * the port fixture is `x:1000,y:2000` (hundredths, so the world position is `(10, 20)`);
   * `exports_follow_the_current_snapshot` uses label key `main` and a connector label;
   * camera sweeps run under every mode, with `expect_faults = false` for `.Session`
     (camera commands allocate nothing from the session allocator).
3. **Lean.** `Command.lean:390` no longer uses `List.mem_cons_self`. New theorems:
   `undo_done_shape`, `redo_done_shape`, `redo_after_undo` (document, both stacks, catalog,
   camera, index restored; generation +2), and `canUndo` / `canRedo` with `batch_flags`,
   `undo_flags`, `redo_flags`, `reload_flags`, `camera_flags`.
4. **Replay.** `#partial switch`; catalog 1 port is `x:10000,y:5000` (hundredths); undo and
   redo run through `execute_json`; batch, history and camera replies are parsed and compared
   (flags, touched, changed, panX, error code); reload warnings are compared; every
   `Result` is destroyed. `command.qnt` gained `warnings` (1 only after a reload to catalog 2)
   with property `warnings_ok`.
5. **Coverage.** Tautology removed: the catalog-reload test compares the resolved endpoint
   before and after ((10,20) then (50,50)) and checks the new shape name, category, effective
   style and SVG fill. The fit test adds a far connector. `Sweep_Mode` gained `.Result` and
   `.Scratch`; `sweep` asserts the seeded redo chain survives every failure. New tests:
   `exact_wire_replies`, `fault_sweep_encoders_and_session_init`,
   `split_allocator_faults_keep_redo_usable`.

Also from the low observations: `prepare_history` guards the opposite stack depth with
`.Capacity`; `replace_catalog` reports `Generation_Exhausted` before building a scene.
Not done: colliding-extras detail, rotated spanned ports, `Polar_Handle` summaries, UTF-8
prefix boundaries in outline, Rust differential parity.

Coordinator changes to shared APIs, tests and shortest-number formatting were not touched.
