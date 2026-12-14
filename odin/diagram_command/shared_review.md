# Borrowed-Session Bridge Review — Round 2 (`odin/diagram_command`)

## Verdict: **APPROVED**

The Round 1 **Medium** packaging/dependency blocker and the Round 1 actionable **Low** findings (package-private dispatch types/accessors, strict camera clamp/failure assertions, strict `Status.Out_Of_Memory` fault-sweep assertions, and verification headers) have all been verified as resolved against the sources and build artifacts.

Every independent verification check passes with **exit 0**:
- `mise run test:diagram-shared` passes end-to-end (`73.95s`), covering all **44/44** native Odin tests, the headless dependency gate (`check_headless.py`), `Command.lean` (60 theorems), `command.qnt` (check + 10/10 witnesses + 100 replay traces, `leaks=0 bad_frees=0`), `Shared.lean` (49 theorems), and `shared.qnt` (check + 100 replay traces, `leaks=0 bad_frees=0`).
- `mise run parity:diagram-command` passes separately (**211/211** Rust replies matched in both `-o:none` and `-o:speed`).
- Actual Odin JSON dependency exports for both `odin/diagram_command/replay` (`.raven/command-deps.json`) and `tests/diagram_edit_oracle/command` (`.raven/oracle-command-deps.json`) confirm that `shared_test.odin`, `shared_diff_test.odin`, `diagram_input`, `diagram_view`, `diagram_presenter`, `diagram_window`, `metalview`, and `mac` are completely absent from non-test headless builds while all 14 shared tests remain active under `odin test`.
- Native tests pass across `default`, `-o:speed`, `-disable-assert`, and single-threaded memory-tracked builds with **`0B` leaked and 0 bad frees** on every test (including **409,401** tracked allocations across the tightened `Status.Out_Of_Memory` fault sweeps).

No code, test, proof, Quint, original report, or `mise.toml` files were modified during this review; only `odin/diagram_command/shared_review.md` and foreground verification logs/artifacts under `.raven/` were written.

---

## Round 1 Findings Recheck

| Round 1 Finding | Status | Round 2 Verification Evidence |
| --- | --- | --- |
| **Blocker 1 [Medium]**: `shared_test.odin` and `shared_diff_test.odin` omitted `#+test`, leaking `diagram_input` into non-test Darwin builds | **Resolved** | `#+test` added to `odin/diagram_command/shared_test.odin:2` and `odin/diagram_command/shared_diff_test.odin:2`. Coordinator added JSON dependency export + `tests/diagram_edit_oracle/check_headless.py` gate in `mise.toml:293-294`. Independent audit (`.raven/logs/shared-review-r2-deps-audit.log`) of both `.raven/command-deps.json` and `.raven/oracle-command-deps.json` confirms zero `shared_test.odin`/`shared_diff_test.odin` and zero GUI/window packages in non-test builds, while `odin test` executes all **44/44** tests. |
| **Obs 1 [Low]**: Dead failure-path check in `shared_extreme_pan_fit_and_zoom_are_stable` | **Resolved** | `odin/diagram_command/shared_diff_test.odin:152-160` now explicitly asserts `zoom: 1e12` returns `Status.Ok` clamped to `dg.MAX_ZOOM`, and `zoom: 0` returns `Status.Command_Error` leaving `r.cam == before`. Passes in all 4 test configurations. |
| **Obs 2 [Low]**: Loose `status != .Ok` assertion in `sh_sweep` fault-injection tests | **Resolved** | `odin/diagram_command/shared_test.odin:551` tightened to `testing.expect_value(t, status, Status.Out_Of_Memory, loc)` across all 4 allocator modes and all 14 commands (including error-path sweeps). Passes across 409,401 allocations with 0 leaks / 0 bad frees. |
| **Obs 4 [Low]**: `Call`, `call_owned`, and `call_ed` were package-exported | **Resolved** | `odin/diagram_command/session.odin:163-181` marks `Call`, `call_owned`, and `call_ed` `@(private = "package")`. All package checks (`-vet`), test builds, and both replay drivers compile cleanly. |
| **Obs 5 [Low]**: Stale verification headers in `shared_implementation.md` and `shared_tests.md` (plus minor prose/replay/model notes) | **Headers Resolved** *(minor prose notes remain, non-blocking)* | Top `## Verification` sections in `shared_implementation.md:5-11` and `shared_tests.md:5-11` updated accurately. Minor non-blocking follow-up prose/model notes are retained below. |
| **Obs 3 [Low]**: Minor acceptance-matrix corner cases not directly exercised on `execute_json_borrowed` | **Open (Non-Blocking)** | Core invariants, guards, and fault paths are verified; optional coverage additions remain listed as non-blocking below. |

---

## Independent Verification Evidence (Round 2)

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 CARGO_NET_OFFLINE=true`, through terminal exit, with complete combined logs stored under `.raven/logs/`:

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Package static check (`-vet`) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 mise exec -- odin check odin/diagram_command -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/logs/shared-review-r2-odin-check.log` |
| Command replay static check (`-vet`) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 mise exec -- odin check odin/diagram_command/replay -vet -vet-packages:main,emaki_diagram_command` | `0` | Clean (0 errors, 0 warnings) | `.raven/logs/shared-review-r2-cmd-replay-check.log` |
| Shared replay static check (`-vet`) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 mise exec -- odin check odin/diagram_command/shared_replay -vet -vet-packages:main,emaki_diagram_command` | `0` | Clean (0 errors, 0 warnings) | `.raven/logs/shared-review-r2-replay-check.log` |
| Full shared task (`mise run test:diagram-shared`) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 CARGO_NET_OFFLINE=true mise run test:diagram-shared` | `0` | Passed in `73.95s`: **44/44** native tests (`714.485ms`), headless deps export + `check_headless.py`, `Command.lean` (`172 decls, 60 theorems`), `command.qnt` check + **10/10** witnesses + **100** replay traces (`leaks=0 bad_frees=0`), `Shared.lean` (`135 decls, 49 theorems`), `shared.qnt` check + **100** replay traces (`leaks=0 bad_frees=0`) | `.raven/logs/shared-review-r2-test-diagram-shared.log` |
| Build dependency export audit | `odin build tests/diagram_edit_oracle/command -vet -out:.raven/oracle-command-headless -export-dependencies:json -export-dependencies-file:.raven/oracle-command-deps.json` + `check_headless.py` + JSON audit of `.raven/command-deps.json` & `.raven/oracle-command-deps.json` | `0` | Both headless builds depend only on `diagram`, `diagram_catalog`, `diagram_command`, `diagram_edit`, `diagram_io`, `diagram_svg` (+ `quint-odin`/`replay` or `command`). Neither includes `shared_test.odin`, `shared_diff_test.odin`, `diagram_input`, `diagram_view`, `diagram_presenter`, `diagram_window`, `metalview`, or `mac`. | `.raven/logs/shared-review-r2-deps-audit.log` |
| Shared Quint witnesses (`shared.qnt`) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 mise exec -- quint test odin/diagram_command/shared.qnt --main shared --match '_run$'` | `0` | **7/7 passing** (`936ms`) | `.raven/logs/shared-review-r2-quint-witnesses.log` |
| Native tests (`-o:speed`) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 mise exec -- odin test odin/diagram_command -vet -o:speed -out:.raven/diagram-command-shared-r2-speed` | `0` | **44/44 passed** (`527.388ms`), 0 leaks, 0 bad frees | `.raven/logs/shared-review-r2-odin-matrix.log` |
| Native tests (`-disable-assert`) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 mise exec -- odin test odin/diagram_command -vet -disable-assert -out:.raven/diagram-command-shared-r2-noassert` | `0` | **44/44 passed** (`1.764582s`), 0 leaks, 0 bad frees | `.raven/logs/shared-review-r2-odin-matrix.log` |
| Memory-tracked tests (1 thread) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 mise exec -- odin test odin/diagram_command -vet -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/diagram-command-shared-r2-mem` | `0` | **44/44 passed** (`3.121381s`), `< 0B>` leaked on every test (`188468/188468` in `shared_fault_sweep_mutations`, `220933/220933` in `shared_fault_sweep_queries`) | `.raven/logs/shared-review-r2-odin-matrix.log` |
| Shared replay build (`-vet`) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 mise exec -- odin build odin/diagram_command/shared_replay -vet -vet-packages:main,emaki_diagram_command -out:.raven/diagram-command-shared-r2-replay` | `0` | Clean (0 errors, 0 warnings) | `.raven/logs/shared-review-r2-odin-matrix.log` |
| Rust command parity (`parity:diagram-command`, separate) | `MISE_OFFLINE=1 MISE_AUTO_INSTALL=0 CARGO_NET_OFFLINE=true CARGO_BUILD_BUILD_DIR="$PWD/.raven/diagram-shared-session-47-build" CARGO_TARGET_DIR="$PWD/.raven/diagram-shared-session-47-cargo" mise run parity:diagram-command` | `0` | **211/211** Rust command replies matched in both `-o:none` and `-o:speed` | `.raven/logs/shared-review-r2-parity.log` |

### Actual Exported Headless Build Dependencies

From `.raven/command-deps.json` (`odin/diagram_command/replay`, produced during `mise run test:diagram-shared`) and `.raven/oracle-command-deps.json` (`tests/diagram_edit_oracle/command`):
- **Workspace packages (`.raven/command-deps.json`)**: `diagram`, `diagram_catalog`, `diagram_command`, `diagram_edit`, `diagram_io`, `diagram_svg`, `quint-odin`, `replay`.
- **Workspace packages (`.raven/oracle-command-deps.json`)**: `command`, `diagram`, `diagram_catalog`, `diagram_command`, `diagram_edit`, `diagram_io`, `diagram_svg`.
- **`odin/diagram_command` files compiled into non-test builds**: `decode.odin`, `execute.odin`, `query.odin`, `session.odin`, `types.odin`, `wire.odin` (plus the pre-existing `command_test.odin` and `command_round2_test.odin`, which have no GUI/window imports). Both `shared_test.odin` and `shared_diff_test.odin` are excluded by `#+test`.

---

## Parity, Invariant, Proof, and Ownership Assessment

- **API and owned hot path**: `Session` layout, `session_init`, `from_jsonl`, `session_destroy`, `replace_catalog`, getters, `execute`, and `execute_json` are unchanged. `Call`, `call_owned`, and `call_ed` are `@(private = "package")` (`session.odin:163-181`). Owned calls construct a stack `Call` pointing to `&s.scene` with zero extra allocations or scene builds (`shared_owned_path_keeps_its_cached_scene` and `211/211` Rust parity replies in `-o:none` and `-o:speed`). Original reports (`design.md`, `implementation.md`, `tests.md`, `review.md`), `Command.lean`, and `command.qnt` remain intact.
- **Borrowed-bridge guards and ownership (`wire.odin:757-815`, `session.odin:163-223`)**:
  - `out == nil` returns immediately without work; otherwise `out` is zeroed first.
  - `borrowed_valid` checks nil pointers, nil `ed.current`, zero generation, nil session/result/scratch allocator procedures, exact catalog view identity (`ed.catalog == cat.view(catalog)`), equal metadata/shape counts, and inclusive `dg.MIN_ZOOM..dg.MAX_ZOOM` before any allocation, scene build, or decode, accepting full `i64` pan and matching empty catalogs.
  - Entry builds a fresh default scene from `ed.current` and `cat.view(catalog)` using `ed.allocator`, propagates entry failures before decoding, and destroys whichever local scene remains via `defer dg.scene_destroy(&scene)`.
  - `commit` transfers `p.tmp.current` into `ed.current`, swaps and destroys the retired entry scene via `swap_scene` before `edit.free_chain(ed.allocator, dead)` and `edit.session_destroy(tmp)`, and writes `s.camera^` only on `.Camera` success after rendering succeeds. No `edit.Session` is copied, moved, or destroyed; no JSONL replay occurs; no stale scene, catalog, or request buffer is retained.
  - Single internal edit accessor `call_ed` is used across `prepare_apply`, `prepare_history`, `commit`, `prepare_outline`, `prepare_detail`, `prepare_export_svg`, and `prepare_export_jsonl`.
  - Per-allocator fault sweeps across all 4 modes (`.Session`, `.Result`, `.Scratch`, `.Call`) and 14 commands enforce exact `Status.Out_Of_Memory` on every injected fault, unchanged revision pointers/stacks/generation/document/camera, successful retry, and 0 leaks / 0 bad frees across 409,401 allocations.
- **Formal proof and model correspondence**:
  - `Shared.lean` passes `.raven/raven lean prove` (`135 declarations, 49 theorems, only propext/Classical.choice/Quot.sound`, zero `sorry`/`admit`/custom axioms).
  - `shared.qnt` typechecks cleanly, passes all 7 deterministic `_run` witnesses, and satisfies invariant `safe` across 100 traces × 60 steps at seed 12345.
  - `shared_replay/main.odin` decodes only `(op, input)`, drives real `diagram_input` events and `execute_json_borrowed` on a real standalone `edit.Session` with bundled catalog, exercises real late-publication OOM (`j_oom`) and wrong-catalog identity rejection (`j_badcat`), and replays all 100 traces with `leaks=0 bad_frees=0`.

---

## Non-Blocking Observations (Low / Informational)

1. **[Low] Minor acceptance-matrix test corners not directly exercised on `execute_json_borrowed`**
   - **Locations**: `odin/diagram_command/shared_test.odin`, `odin/diagram_command/shared_diff_test.odin`.
   - **Observation**: Optional follow-up coverage for future passes: mismatched `len(catalog.meta) != len(catalog.dg_catalog.shapes)`, matching empty catalog (`0` shapes / `0` meta), nil `ed.allocator.procedure` on an initialized session, `Ambiguous_Id` `candidates` survival across teardown, zero-touch nonempty batch (`move_elements` with `ids: []`), stack depth overflow (`undo_len == max(int)` / `redo_len == max(int)`), real controller `Wheel_Zoom`/`Pinch_Zoom` → `controller_camera` → borrowed `zoom_at`/`fit_to_content`, and reads with connectors/labels and pending redo after a direct controller edit.

2. **[Low] Residual pre-verification prose and minor task/replay notes**
   - **Locations**: `odin/diagram_command/shared_implementation.md:68,95-99`, `odin/diagram_command/shared_tests.md:15,32-38,51`, `odin/diagram_command/shared_diff_test.odin:3-4`, `mise.toml:318-324`, `odin/diagram_command/shared_replay/main.odin:329-333`, `odin/diagram_command/Shared.lean:89-91`.
   - **Observation**:
     - Lower sections of `shared_implementation.md` (line 68 `"it has not been checked by Lean"`, lines 95-99 `## Known gaps`) and `shared_tests.md` (line 15 `"Independent of the shared_test.odin rig"` matching `shared_diff_test.odin:3-4`, lines 32-38 `"Unverified assumptions"`, line 51 `"mise.toml is not edited"`) still carry pre-verification phase wording despite the updated `## Verification` headers.
     - `mise.toml:318-324` (`test:diagram-shared`) runs `Shared.lean`, `shared.qnt` check, and 100-trace replay, and could optionally include `quint test odin/diagram_command/shared.qnt --main shared --match '_run$'` (independently verified **7/7 passing** here) to mirror `test:diagram-command`.
     - `shared_replay/main.odin:329-333` (`j_cam` not calling `inp.controller_set_camera`) and `Shared.lean:89-91` (`enrich` total, with invalid-binding/entry-OOM failure preservation established natively) remain minor non-blocking notes as in Round 1.
