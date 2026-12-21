# Implementation Review (Loop 8): `odin/diagram_watch`

**Verdict:** **APPROVED** (`approved: true`)

## Scope and Verification Evidence Inspected

Reviewed the implementation, formal proofs, state-machine models, replay runners, tests, and verification logs across:
- `odin/diagram_watch/` (`admission.odin`, `quota.odin`, `reader.odin`, `reader_darwin.odin`, `watcher.odin`, `Watch.lean`, `watch.qnt`, `replay/main.odin`, `check.py`, `smoke.py`, `admission_test.odin`, `vectors_test.odin`, `watch_test.odin`, `file_test.odin`, `fault_test.odin`, `design.md`, `design-review.md`, `implementation.md`, `tests.md`, and Loop 7 `review-loop.md`)
- `odin/diagram_catalog/` (`merge.odin`, `merge_test.odin`)
- `odin/diagram_edit/` (`compat.odin`, `region.odin`, `compat_test.odin`, `compat_more_test.odin`)
- `odin/diagram_window/` (`watch.odin`, `host.odin`, `draw.odin`, `run.odin`, `smoke.odin`, `Window.lean`, `window.qnt`, `replay/main.odin`, `watch_test.odin`, `watch_more_test.odin`, `watch_lifecycle_test.odin`, `tests/reload-empty-undo.itf.json`)
- Reference Rust source (`6937479572a8e8fa83aecd514469fa73a44d409d`) at `.raven/diagram-watch-reference/crates/emaki-gpui/src/kit/diagram_canvas/watcher.rs`
- Fresh foreground verification logs strictly newer than all source edits (latest source edit `2026-12-15 18:53` `Watch.lean`; verify run `2026-12-15 19:05–19:12`):
  - `.raven/diagram-watch-check.log` (exit `0`): 31 native `odin/diagram_watch` tests (`-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) + all 28 `check.py` steps
  - `.raven/diagram-watch-summary.log` (`failed: none`, all 28 steps `accepted=True`):
    - `odin-check`: exit `0`
    - `test-catalog`: 39/39 tests passed, exit `0`, memory tracking clean
    - `test-edit`: 49/49 tests passed, exit `0`, memory tracking clean
    - `test-watch`: 31/31 tests passed (including `production_matches_the_lean_boundary_vectors`), exit `0`, memory tracking clean
    - `test-window`: 163/163 tests passed, exit `0`, memory tracking clean
    - `build-cli`: exit `0`
    - `lean`: `.raven/raven lean prove odin/diagram_watch/Watch.lean` — 383 declarations, 174 theorems, only `propext`/`Classical.choice`/`Quot.sound`, exit `0`
    - `lean-vectors`: 48 boundary vectors token-for-token identical across `Watch.lean` and `vectors_test.odin` (`charge: 15`, `due: 9`, `size: 9`, `succ: 3`, `within: 12`), exit `0`
    - `lean-window`: `.raven/raven lean prove odin/diagram_window/Window.lean` — 324 declarations, 203 theorems, only `propext`/`Classical.choice`/`Quot.sound`, exit `0`
    - `quint-check` & `quint-check-window`: exit `0`
    - `quint-witnesses`: 12/12 deterministic `watch.qnt` runs passing (`--backend rust`), exit `0`
    - `quint-witnesses-window`: 14/14 deterministic `window.qnt` runs passing (including `reload_pending_frame_run`), exit `0`
    - `quint-run-window`: 1000 samples × 60 steps, 0 violations, exit `0`
    - `window-replay-build`, `window-directed` (`Replayed 15 traces (window) leaks=0 bad_frees=0`), `window-replay` (`Replayed 100 traces (window) leaks=0 bad_frees=0`): all exit `0`
    - `quint-run`: 1000 samples × 60 steps (50 exported traces), 0 violations, exit `0`
    - `replay-build` & `replay` (`Replayed 62 traces (watch) leaks=0 bad_frees=0`): exit `0`
    - All 5 negative controls exit `1` with `STATE_MISMATCH` on the intended step and field:
      - `publication`: step 10 action `poll` (commit) — `field st.pub0: expected 1 actual 2`
      - `epoch`: step 10 action `poll` (commit) — `field catalog epoch advanced on commit: expected true actual false`
      - `authority`: step 11 action `edit` (read-only document) — `field st.gen: expected 1 actual 2`
      - `parses`: step 9 action `poll` (admitted poll) — `field st.parses: expected 1 actual 2`
      - `quota`: step 10 action `poll` (commit, real `watch.Quota` 84+16=100 boundary probe) — `field quota exact fit accepted: expected true actual false`
    - `deps-watch` (forbids `vendor/gekko`, imports only `diagram`/`diagram_catalog`/`diagram_edit`/`diagram_watch`), `deps-cli` (requires `odin/diagram_watch` and `vendor/gekko/metal`, forbids test files under `odin`): exit `0`
    - `builtin-assets`: `odin/diagram_catalog/assets/flowchart.shapes.jsonl` 11687 bytes matching Rust baseline SHA-256 `71ce59e6...`, exit `0`
- Confirmed `mise.toml` and out-of-scope workflows/packages are untouched.

---

## Resolution of Loop 7 Blocking Findings

1. **Window Quint prior-state reload ghosts and pending-frame witness — Resolved.**
   - `odin/diagram_window/window.qnt:64-69, 115-120, 368-373, 526-531` adds `pphase`, `pw`, `pundo`, `predo`, `pclean`, and `pbaseline` ghosts populated from the pre-step state in `post`, and enforces in `safe` that `op == "reload"` preserves `w`, `undo`, `redo`, `clean`, and `baseline` and takes effect only from a live prior state (`st.pphase == 1`, which implies `!failed` via `safe:515`) with `st.gen == st.pg + 1`.
   - `odin/diagram_window/window.qnt:564-573` adds deterministic witness `reload_pending_frame_run`, running `reloadAct` with a submitted GPU frame in flight (`ss == 3`, `created > released`) and verifying the older completion acknowledges only its own serial (`ack == 1 < demand == 2`, `req` retained, `created == released`).
   - `odin/diagram_window/replay/main.odin:182-195, 328-335, 780-787` captures all prior-state ghosts from actual pre-step host snapshots and compares all of them across 15 directed traces and 100 random traces with zero leaks or bad frees.

2. **`Watch.lean` proof obligations and Lean-vs-Odin boundary vector verification — Resolved.**
   - `odin/diagram_watch/Watch.lean` now proves `size_admit_iff` (`lines 443-451`), `alignOk` and `align_bit_trick` (`lines 454-461`), `chargeFor` (`chargeFor_spec`, `chargeFor_complete`, `chargeFor_worst_case`, `chargeFor_pad`, `lines 465-528`), `reloadW` bounded at `W - 1 = 2^64 - 1` (`reloadW_bounded`, `reloadW_refuses_at_max`, `lines 333-349`), quota with explicit reservations `R`/`RStep`/`RReach` (`rinv_reach`, `alloc_failure_rollback`, `resize_peak_held`, `resize_failure_preserves`, `lines 354-436`), and extended ownership `P`/`PStep`/`PReach` with `stage`, `obs` aliasing active/proposal records, and timer reachability (`pinv_reach`, `timer_precludes_free`, `active_never_freed`, `observe_aliases_active`, `lines 638-749`), all audited axiom-free (174 theorems).
   - `odin/diagram_watch/Watch.lean:538-634`, `odin/diagram_watch/vectors_test.odin`, and `odin/diagram_watch/check.py` (`lean-vectors` step) verify 48 boundary vectors (`within`, `due`, `succ`, `size`, `charge`) both by `decide` in Lean and against production Odin, alongside `admission_test.odin` covering exact quota, one byte over, peak-held resize refusal, rollback, and free to zero.

3. **`watch.qnt`, `odin/diagram_watch/replay/main.odin`, and negative controls — Resolved.**
   - `odin/diagram_watch/watch.qnt` now models exact retained-record accounting (`seen0`/`seen1`, `sp0`/`sp1`, stopping at the first malformed source), duplicate-id conflict caching (`dupv`, `dk0`, `dk1`), Pass-2 instability (`poll` mode `2`), `edit`/`undo`/`redo` with read-only enforcement and history depths, `destroy`/`reopen`, and 12 deterministic `*_run` witnesses.
   - `odin/diagram_watch/replay/main.odin` compares all decoded observables including `seen*`, `sp*`, `dupv`, `dk*`, `last`, `pending`, `ro`, `hist`, `redoN`, `edits`, `timer_needed`, `lc_invariants`, `host_single_authority`, catalog epoch monotonicity, quota bounds, and exact parse counts (removing the `+ 2 * bad` relaxation).
   - All five negative controls fire at their intended steps and fields (`publication`, `epoch`, `quota` at commit; `authority` on a read-only `edit`; `parses` on an admitted `poll`).

---

## Parity, Concurrency, Safety & Leak Assessment

- **Rust parity & documented differences:** Preserves bundled-first order, byte-identical 11-shape `flowchart.shapes.jsonl`, physical JSONL lines, byte-sorted IDs, and the Rust watcher reload/recover sequence while enforcing transactional startup/reload, exact-byte content identity, cross-source duplicate rejection (including builtin collisions), and full undo/redo compatibility checks as specified in `design.md`.
- **Concurrency, reentrancy & teardown:** Single main-thread host serialization via `host_enter`/`host_leave`; zero AppKit calls inside the guard; queued resizes, focus loss, title updates, close requests, and redraws unwind cleanly with single wake suppression; zero library polling in `host_draw`/`drain_slots`/`reconcile_now`; teardown stops admission (`host_watch_stop`) and invalidates the retained `NS.Timer` before draining/freeing owners, pinning storage on close-drain timeout.
- **Memory & descriptor safety:** Bounded per-file (1 MiB), aggregate (4 MiB), quota (128 MiB), read-call (64/file/pass), and diagnostic (512 B UTF-8) limits; exact `open`/`close` parity and zero leaks/bad frees across all 282 native tests (`catalog`, `edit`, `watch`, `window`) and 177 replayed traces.
- **Coordinator `--smoke` protocol:** Supports one `--smoke` among 1–16 `--library PATH` pairs, emits `smoke-loaded`, `smoke-ready`, and `smoke-reloaded` JSON lines, verifies 5 frames including a nonempty reload frame stamped with target `(generation, catalog_epoch)`, keeps `h.io_calls == 0`, and builds cleanly in `build-cli`.

---

## Rust `watcher.rs` mapping (recorded evidence, not a reviewer verdict)

- `watch_test.odin` `rust_sequence_initial_update_invalid_restore` replays the Rust `diagram_canvas_watcher_reload_and_recover` sequence with an initial load of bundled plus external shapes, an unchanged poll, an updated file, an invalid file that keeps the previous catalog, and a restored file that publishes again.
- `file_test.odin` `real_files_edit_replace_delete_and_restore_through_the_watcher` drives the same outcomes through real files and descriptors.
- Rust publishes a catalog only when the error list is empty. Odin publishes only a fully verified proposal and keeps the active catalog on every rejection.
- Documented differences. Identity is the exact bytes instead of length, modification time and FNV hash. Duplicate ids across sources are rejected. Reads are bounded and polling runs on the host timer instead of a GPUI task.
- The `verify:diagram-watch` run reported exit 0 in the coordinator log.

## Non-Blocking Notes (No Repair Required for Approval)

- `odin/diagram_watch/implementation.md:100-105, 177-182, 224` and `odin/diagram_watch/tests.md:26` still contain pre-verify "not yet run" headers from when command execution was unavailable; the subsequent `verify` run (`19:05–19:12`) verified all of those edits (`failed: none`).
- `odin/diagram_watch/watcher.odin:392, 623` checks `w.stopped` around the pass rather than inside each per-path iteration; safe under main-thread execution and guarded before commit, though an early in-loop check is marginally cleaner for multi-source test hooks.
- `odin/diagram_watch/reader_darwin.odin:82-98`: `Fs_Op` and `Fs_Hook` could be `@(private = "package")` if tighter encapsulation is desired later.
- Ensure untracked test files (`odin/diagram_catalog/merge_test.odin`, `odin/diagram_edit/compat_more_test.odin`, `odin/diagram_watch/fault_test.odin`, `odin/diagram_watch/vectors_test.odin`, `odin/diagram_window/watch_more_test.odin`, `odin/diagram_window/watch_lifecycle_test.odin`) are included at coordinator integration.
