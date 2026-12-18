# diagram_edit implementation record

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Package `emaki_diagram_edit` (Odin dev-2026-12, macOS Metal). Design: [design.md](design.md).
Rust baseline: `.raven/emaki-baseline/crates/emaki-diagram-core/src/{reducer,model,command}.rs`.

**Status after round 2: round-1 code was independently compiled and run by the R1 review
(24/24 tests, Lean 239 declarations/108 theorems, Quint 100/100 traces; see `review.md`). The
round-2 changes listed next were written without a shell and have NOT been compiled or run.**
The shell refused `odin`, `mise`, `python3` and compound commands in this round
("requires approval"). Exact commands to verify are in [Verification status](#verification-status).

## Round 2 changes (R1 findings 1-4)

| Finding | Change | Status |
| --- | --- | --- |
| 1 High: style resolution, `default_scene_id` | New `style.odin`: `doc_default_scene_id` (first scene id or `"main"`), `doc_resolve_style(d, shape_defaults, class, inline, out, allocator)` with owning `Style_Result` / `style_result_destroy`. Follows `extends` through the first class per id, stops at absent/missing/repeated ids (per-index visited set, no depth cap), overlays root ancestor to class then inline, every present `Maybe` field replaces (explicit zero/empty is present), `extra` maps merge by key in ascending order with the later layer winning, result deep-copied into its own region, scratch region freed, allocation failure frees everything and reports `ok = false`. | unverified |
| 2 High: `check.py` replay build | `replay-build` now uses `-vet -vet-packages:main,emaki_diagram_edit` (vendored `quint-odin` is not ours to vet); new `quint-witnesses` step runs the 9 deterministic `_run$` witnesses. | unverified (R1 verified the same flag manually) |
| 3 Medium: result state on OOM | `result_reset` (`session.odin`) keeps `can_undo`, `can_redo`, `undo_depth`, `redo_depth` and `generation` and clears only the diagnostic, `created`, `touched` and `ok`; the failure becomes `Out_Of_Memory`. | unverified |
| 4 Medium: fixtures and matrix | New `round2_test.odin` (below). | unverified |

`round2_test.odin` tests: `default_scene_id_matches_rust`, `style_inheritance_and_cycle_matches_rust`
(model.rs `model_style_inheritance_and_cycle`), `style_resolution_layers_presence_and_extra`,
`style_chain_has_no_depth_cap_and_terminates_on_cycles` (700 classes, closed loop),
`style_resolution_allocation_faults_are_clean`, `result_state_is_exact_on_result_allocator_errors`
(fail-at-N on the result allocator for an ambiguous-prefix failure and a creating batch, checks
generation/depths/can_* and leak-freedom), `wire_ops_round_trip_and_execute` (command_api.rs 11 ops,
all ten tags, `touched == 11`, three created ids, `undo_depth == 1`), `update_connector_partial_updates_keep_the_rest`
(stale endpoints after catalog replacement), `detach_spanned_port_with_flip_rotation_guides_and_adjustments`
(four flip/rotation/adjustment cases against an independently computed world point, tolerance 1e-2),
`preflight_and_validation_negatives`, `upsert_keeps_class_extra_and_scene_meta_on_sceneless_import`,
`resolve_id_kinds_and_short_exact_ids`, `undo_redo_report_generation_exhaustion_without_changing_state`,
`marquee_z_order_and_hidden_locked_with_prepared_scene`.
Expected values in these tests come from the Rust sources and from independent arithmetic, not
from running the Odin code; a first-compile failure or a wrong expectation (for example the exact
`field` strings or `touched` accounting) is possible and must be triaged against Rust.

Not done: Lean `undoH`/`redoH` still do not model the `maxGen` guard (review note 3); `resolve_id`/`short_ids`
still ignore `s.chunk_size` (note 1). The public API used by `diagram_view`, `diagram_io` and
`tests/diagram_edit_oracle` is unchanged; only `style.odin` symbols were added.
Coordinator checks to run: `mise run test:diagram-edit` and `mise run parity:diagram-edit`
(the oracle compares all ten operations; round 2 does not change reducer behavior, only `result_reset`).

## Files (all under `odin/diagram_edit`)

| File | Contents |
| --- | --- |
| `region.odin` | Chunked bump allocator (`Region`) over an explicit backing allocator: `region_init`, `region_allocator`, `region_free`. The chunk size is per region, never global. |
| `model.odin` | Owning full `Doc` (elements, connectors, styles, scenes, unknown records, extra payloads), deep copy, structural equality, canonical-form validation. |
| `ops.odin` | The ten `Reducer_Op` variants, `known_op_fields` (Rust field tables), `Error_Code`, `Failure`, `Reducer_Error` (op index, field, message, candidates). |
| `ids.odin` | Identity: batch ref > exact id > prefix (min 6 bytes), sorted deduped candidates, UTF-8-safe shortest display prefixes. |
| `project.odin` | Lossless projection `Doc` → borrowed `dg.Diagram_Doc` (shares adjustments, waypoints, arrowheads). |
| `reducer.odin` | Private work context, `preflight`, one `op_*` per variant, style cycle check, `reduce`. |
| `session.odin` | `Session`: current/undo/redo revisions, checked `u64` generation, `apply_batch`, `apply_batch_if_current`, `undo`, `redo`, `clear_history`, `snapshot`, `resolve_id`, `short_ids`, `replace_catalog`. |
| `reducer_test.odin`, `fault_test.odin` | Core tests, a 2600-comparison seeded oracle, allocation-fault sweeps. |
| `Reducer.lean` | Lean 4 proofs (core only): prefix resolution, display prefixes, batch atomicity, first-failure index, history. |
| `reducer.qnt` | Bounded Quint history model, invariant `safe`, deterministic runs per branch. |
| `replay/main.odin` | Replays ITF traces against a real `Session` (walks the real revision chains). |
| `check.py` | Foreground runner; one log per step under `.raven`. |

## API contract for clients

- **Lifetime.** `session_init` deep-copies the document; the caller's `Doc` and the borrowed
  `dg.Shape_Catalog` need only outlive the call/the catalog's use. Every allocation uses the
  allocator passed to `session_init`; `Batch_Result` owns a region on its own allocator and is
  freed with `batch_result_destroy`. `session_destroy` frees all revisions.
- **Transactions.** A batch runs on a private copy; preflight and preparation (new `Revision`
  plus result) happen before the commit, which is only pointer transfers and a checked
  generation increment. Any failure leaves document, stacks and generation unchanged.
  Failures: `Reducer` (with op index/candidates), `Out_Of_Memory`, `Generation_Exhausted`,
  `Geometry`, `Invalid_Input`, `Stale_Generation`.
- **Persistence clients.** Unknown fields and records are kept as `Extra_Entry`/`Unknown_Record`
  byte payloads and survive every op and snapshot, so a later JSONL reader/writer round-trips
  them. No parser or serializer is included.
- **Gesture clients.** Read `generation` when a gesture starts; `apply_batch_if_current`
  rejects with `Stale_Generation` if anything committed meanwhile. `Snapshot` borrows the live
  session and is invalid after the next successful mutation.
- **History.** A nonempty successful batch adds one undo entry and clears redo; an empty or
  failed batch changes nothing. Undo/redo issue a fresh generation and allocate nothing.
  `clear_history` empties both stacks and keeps the generation.

## Deviations and decisions

- Work borrows from the published revision (copy-on-write at the element level) instead of
  cloning the whole document per batch; the published revision is never written.
- Style cycles use an O(n²) three-colour walk (a 300-class chain stays fast).
- Detach resolves endpoints with `dg.resolve_endpoint` on a projection of the work document;
  stale ports are tolerated as in Rust.

## Assumptions versus verification evidence

Design assumptions (not proven by the tests or proofs):

1. Element and connector ids are unique (`doc_validate` enforces it at the boundary; `display_resolves`
   in Lean assumes `Nodup`).
2. `bnd` (UTF-8 boundary test) and the per-operation `step`/`freeze` functions are abstract in
   Lean; the proofs are about the fold, publication and history structure, not each op's body.
3. The Lean batch theorems assume `h.gen < maxGen` for success; the exhausted case is a separate
   theorem (`apply_gen_error`).
4. The Quint model uses one integer document and bounded depth/generation.

Verification evidence (all pending, nothing has run): Odin tests, the Lean proofs and the Quint
run/replay listed below. No file claims a passing result.

## Verification status

Not run. Commands (from the repository root, in the foreground):

```
odin test odin/diagram_edit -vet -out:.raven/diagram-edit-tests
.raven/raven lean prove odin/diagram_edit/Reducer.lean
.raven/raven quint check odin/diagram_edit/reducer.qnt
RAVEN_RUNNER=odin/diagram_edit/replay .raven/raven quint test odin/diagram_edit/reducer.qnt safe 100 60 12345
python odin/diagram_edit/check.py      # all steps, logs in .raven/diagram-edit-<step>.log
```

Most likely first failures to expect: Odin type/vet errors in the tests (union and `Maybe`
literal conversions, shadowing), Lean `simp` normal-form differences, Quint operator names
(`indices`, `foldl`). A check counts only when its log ends with `exit status: 0`.
`mise.toml` is untouched; the coordinator owns `mise run test`.
