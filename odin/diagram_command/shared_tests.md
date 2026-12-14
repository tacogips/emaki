# Tests for the borrowed-session bridge

Scope: `odin/diagram_command` only. Original `tests.md` is untouched. Basis: [shared_design.md](shared_design.md), [shared_implementation.md](shared_implementation.md), [Command.lean](Command.lean).

## Verification

Independent review ran 44 native tests, 211 Rust command comparisons,
the Lean audits and both 100-trace replay suites. Use
`mise run test:diagram-shared` and `mise run parity:diagram-command`.
The command test also checks that the replay executable has no dependency
on diagram input or Metal view packages.

## Tests added (this phase): `shared_diff_test.odin`

Independent of the `shared_test.odin` rig, which was written by the implementer.

| Test | What it checks |
| --- | --- |
| `shared_differential_against_owned_path` | Runs a 20-step script (reads, unavailable undo, a three-op batch with a connector, fit, zoom_at, a failing second op, undo, redo, set_camera, both exports, delete, malformed command) through `execute_json` on an owned Session and `execute_json_borrowed` on an equal standalone edit session. After each step it compares status, reply bytes, error code, op index and message, generation, both stack depths, document equality and camera. |
| `shared_generation_boundary` | From g = max-1 one move lands on max exactly. At max, a move and an undo are refused with the snapshot unchanged (document, depths, revision pointers, camera). An empty batch and a read still succeed and keep g. |
| `shared_extreme_pan_fit_and_zoom_are_stable` | Extreme i64 pan at maximum zoom is a valid binding, keeps zoom in range and leaves history pointers alone. Large positive zoom clamps to the maximum. Zero zoom returns a command error and leaves the camera unchanged. |
| `shared_allocator_balance_and_catalog_replacement` | With the session, result and scratch allocators all tracked: non-publishing calls (reads, camera, fit, unavailable undo, exports, not-found) return the live allocation count to its entry level. Three applies followed by three undos and three redos leave the count unchanged. After `edit.replace_catalog` to a second catalog the old binding is refused and the new one accepted. The session is then handed back to its own catalog. Final teardown leaves no allocations and no bad frees. |

Existing coverage in `shared_test.odin` (alternating writers, branching, reads during a gesture, camera freshness, every guard, result lifetime, generation exhaustion, per-allocator fault sweeps, owned-path regression) was reviewed and left unchanged.

## Review findings from reading the code

- `borrowed_valid` and `execute_json_borrowed` match the design: guards run before any allocation, `out` is zeroed first, the entry scene is built with `ed.allocator`, destroyed once by `defer`, and the camera is written only through `commit`. I found no defect.
- The first-step `ed.generation == 0` guard rejects a destroyed session only because `edit.session_destroy` zeroes it. The test depends on that.
- The second `sh_rig_destroy` after an explicit `edit.session_destroy` in `shared_invalid_bindings_reject_before_work` depends on `session_destroy` accepting a zero value. I did not confirm that from the edit package.

## Unverified assumptions (could make tests fail for non-bridge reasons)

1. `edit.replace_catalog` succeeds between two bundled catalogs with the one-element document.
2. `apply_ops` with an empty list at g = max succeeds. If dispatch checks the counter first, `shared_generation_boundary` fails and either the test or the dispatch order needs a decision.
3. `zoom_at` and `set_camera` extremes return a status other than `Invalid_Input`.
4. The differential script's `scene_outline`, export and error replies are byte-identical between owned and borrowed paths. The design says they share one render path, so a difference would be a real defect.
5. The earlier assumptions about controller movement and stale release in `shared_implementation.md` still stand.

## Commands to run (repo root, foreground)

```
MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 CARGO_NET_OFFLINE=true mise run test:diagram-command
CARGO_BUILD_BUILD_DIR="$PWD/.raven/diagram-shared-session-42-build" CARGO_TARGET_DIR="$PWD/.raven/diagram-shared-session-42-cargo" mise run parity:diagram-command
.raven/raven lean prove odin/diagram_command/Shared.lean
.raven/raven quint check odin/diagram_command/shared.qnt
quint test odin/diagram_command/shared.qnt --main shared --match '_run$'
RAVEN_RUNNER=odin/diagram_command/shared_replay .raven/raven quint test odin/diagram_command/shared.qnt safe 100 60 12345
```

`mise.toml` is not edited, so the new test file is picked up by the existing package test task, but the Lean, Quint and replay artifacts are not wired in. The coordinator owns that.

## Limitations

- No Metal window, no GUI. The controller is driven with synthetic events only.
- Pointer lifetime and freed-pointer detection cannot be tested; the guards are structural.
- Fault injection for the new differential and balance tests is limited to tracking, not failure injection. Failure injection for every allocator remains in `shared_fault_sweep_*`.
