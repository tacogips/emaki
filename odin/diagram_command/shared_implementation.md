# Borrowed-session bridge: implementation

Scope: `odin/diagram_command` only, following [shared_design.md](shared_design.md). The original `design.md`, `implementation.md`, `review.md` and `tests.md` are untouched. No `mise.toml`, git, network, dependency or GUI changes.

## Verification

Independent review ran 44 native tests, 211 Rust command comparisons,
the Lean audits and both 100-trace replay suites. Use
`mise run test:diagram-shared` and `mise run parity:diagram-command`.
The command test also checks that the replay executable has no dependency
on diagram input or Metal view packages.

Run from the repository root, in the foreground, with a complete log under `.raven/logs`:

```sh
mise exec -- odin check odin/diagram_command -vet -no-entry-point
mise exec -- odin check odin/diagram_command/shared_replay -vet -vet-packages:main,emaki_diagram_command
mise run test:diagram-command          # existing tests, Command.lean, command.qnt and its replay
mise run parity:diagram-command        # export CARGO_TARGET_DIR / CARGO_BUILD_BUILD_DIR under .raven if the lock fails
# new artifacts, not wired into mise.toml (the coordinator owns that file):
.raven/raven lean prove odin/diagram_command/Shared.lean
.raven/raven quint check odin/diagram_command/shared.qnt
quint test odin/diagram_command/shared.qnt --main shared --match '_run$'
RAVEN_RUNNER=odin/diagram_command/shared_replay .raven/raven quint test odin/diagram_command/shared.qnt safe 100 60 12345
```

`odin test odin/diagram_command` already picks up `shared_test.odin`. It is `#+build darwin` because it imports `diagram_input`.

## Code changes

**`session.odin`**
- New private `Call { ed, catalog, camera, scene, allocator }`: the resolved state of one dispatch.
- `call_owned(^Session)` points every field into the owned session, with `scene` = the cached scene.
- `call_ed` is the single accessor for the edit session.
- `commit` and `swap_scene` now take `^Call`; their bodies are otherwise unchanged. Apply, undo, redo and camera publication still use only pointer transfers.
- `Session`, `session_init`, `from_jsonl`, `session_destroy`, `replace_catalog`, the getters and every signature are unchanged.

**`execute.odin`, `query.odin`**
- Every `prepare_*` takes `^Call` instead of `^Session`. All edit access goes through `call_ed`, and zoom_at reads `s.camera^`.
- `execute` keeps its signature and builds a `Call` on the stack via `call_owned`. The owned path adds no scene build, allocation or document copy.

**`wire.odin`**
- `execute_json` initialises `out`, builds the owned `Call` and delegates to the file-private `execute_json_call`. That proc holds the unchanged decode → prepare → render → commit sequence.
- New `execute_json_borrowed(ed, camera, catalog, text, out, result_allocator, scratch_allocator := context.allocator)`:
  - nil `out` returns with no work. Otherwise `out` is zeroed first.
  - `borrowed_valid` runs before any allocation, scene build or decoding. It rejects:
    - nil `ed`, `camera` or `catalog`
    - nil current revision, zero generation, or nil session allocator
    - nil result or scratch allocator
    - `ed.catalog != cat.view(catalog)`, so equal contents at another address fail
    - metadata and shape counts that differ
    - camera zoom outside `dg.MIN_ZOOM..dg.MAX_ZOOM`
  - Rejection returns `Invalid_Input`. Any pan, including the full `i64` range, is accepted.
  - It builds a fresh default scene for the current revision with `ed.allocator`. Failure is returned as a native status before decoding.
  - It runs `execute_json_call` with `Call{ed, catalog, camera, &local_scene, ed.allocator}`. The camera is written only by `commit`, after rendering succeeds.
  - A `defer` destroys whichever local scene remains. A successful publication swaps the scene and `swap_scene` destroys the retired entry scene. The bridge never destroys, copies or moves `ed`, installs a catalog, or retains text, scene or pointers.

## Behaviour notes

- Memory use is the entry scene plus at most one candidate scene, independent of history depth.
- Failure ordering is unchanged: the pending scene is discarded before the private revision, and the live session, camera and history are untouched until `commit`.
- Host contract (from the design): serialize calls with input events, use an edit session that no command `Session` owns, and end scene borrows before replacing the catalog. Freed pointers cannot be detected.
- The entry scene is a fresh build of `ed.current`, so direct controller edits between calls are seen by fit, queries and exports.
- `Command_Error` payloads and result bytes are owned by the result allocator and survive teardown. `json_result_destroy` is safe on every status and repeatable.

## Proofs and models

- `Shared.lean` is self-contained and in namespace `Emaki.DiagramShared`. It does not import `Command.lean`, because I could not check whether `raven lean prove` resolves cross-file imports. It restates the transition laws on the smaller observable state `X`. There is no `sorry`, `admit` or axiom, but it has not been checked by Lean. Proved:
  - `project_enrich`, `entry_coherent`, `entry_after_input`, `entry_ignores_history`
  - `borrowed_failure`, `borrowed_success`, `borrowed_lift`, `liftE_coh`, `liftE_project`
  - `batchX_ok`, `batch_failure_atomic`
  - `undoX_done_shape`, `redoX_done_shape`, `undoX_gen_fresh`, `redoX_gen_fresh`
  - `redo_after_undo`, `undo_after_batch`
  - the flag theorems and `camera_only`
- `shared.qnt` (module `shared`, invariant `safe`) models the JSON writer and the controller alternating on one history, with gesture capture. It covers stale release, the failure kinds (rejected batch, wrong catalog, failed publication) and reads after direct edits. There are seven deterministic `_run` witnesses.
- `shared_replay/main.odin` is the ITF driver:
  - It takes only `(op, input)` from a trace and builds a real bundled-catalog session, camera and bound `diagram_input` controller.
  - It dispatches through real controller events and `execute_json_borrowed`.
  - It compares real document x, both chains, generation, camera, history flags, JSON reply flags, the read observation and catalog identity. It captures the pre-state from the real session and derives `changed` from the real generation.
  - It does not compare gesture variables (`gs`, `cap`, `dx`). It also does not compare the `ok` field for controller ops, because a stale release's status is not modelled; their effects are checked through the document, history and generation.
  - Known assumptions to confirm on the first run: the controller moves by the exact pointer delta, `Pointer_Up` after a JSON edit commits nothing, and a failing result allocator yields `Out_Of_Memory` at the final byte copy.

## Tests added (`shared_test.odin`, Darwin only)

- `shared_alternating_writers`: the exact g = 1…7 sequence from the design, with a read during the preview.
- `shared_branching_discards_redo_only_on_success`: failed batches keep redo; successful JSON and controller branches discard it once.
- `shared_reads_and_interrupted_gesture`: reads during preview leave the gesture usable; a JSON edit mid-drag makes the release stale.
- `shared_camera_and_fresh_scene`: a drag at zoom 2 with an external camera, `zoom_at`, and fit after controller move, undo, delete and empty content.
- `shared_invalid_bindings_reject_before_work`: ten guard cases, nil `out`, zero generation, zoom extremes and a destroyed session, with zero allocations on rejection.
- `shared_results_outlive_inputs_session_and_catalog`
- `shared_exhausted_generation_changes_nothing`
- `shared_fault_sweep_mutations` and `shared_fault_sweep_queries`: fail every allocation in turn for session, result, scratch and combined allocators. They require native failure, an unchanged session (documents, pointers, depths, generation, camera), a successful retry and balanced frees.
- `shared_owned_path_keeps_its_cached_scene`: no extra allocation or scene identity change on the owned path.

## Known gaps

- Everything above is unverified (see the status section).
- The new Lean, Quint and replay artifacts are not in `mise.toml` and must be added by the coordinator.
- `shared_tests.md` and `shared_review.md` belong to later phases and were not written.
