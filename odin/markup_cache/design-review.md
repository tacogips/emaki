# Design Review: `odin/markup_cache` (Revision 2)

## Verdict

**APPROVED (`approved: true`)**

Independently re-reviewed `odin/markup_cache/design.md` (Revision 2) against:
- Prior blocking findings in Revision 1 `design-review.md`
- Rust reference sources `.raven/markup-reference/src/typeset/{cache.rs,cache/tests.rs,typeset.rs}` and `.raven/markup-reference/src/tests.rs`
- Production `odin/markup/{markup.odin,render.odin,emit.odin,render_test.odin,consumer/main.odin,replay/main.odin,check.py}`
- Repository contracts (`AGENTS.md`, `ODIN-PACKAGES.md`, `.agents/skills/odin-package-design/{SKILL.md,scripts/deps.py}`, `vendor/raven/quint-odin/{driver.odin,shrink.py}`, `scripts/odin_paths.py`)
- Direct foreground probe of the Revision 2 staged replay/deps/`shrink.py` flow on pinned macOS arm64 tools

---

## Resolution of Revision 1 Blocking Findings

1. **In-package `#+test` replay/oracle separation, `-vet`, isolated controls, and `shrink.py` (`design.md` lines 82–86):** **Resolved.**
   - Self-contained unit/concurrency tests live at package root (`odin/markup_cache/*_test.odin`, marked `#+test`), keeping plain `odin test odin/markup_cache -vet` free of vacuous tests and unused-import `-vet` failures.
   - Replay and oracle adapters live under `tests/replay/` and `tests/oracle/` and are staged into a fresh `R/odin/markup_cache` alongside copied sibling `R/odin/markup` production sources (and similarly under `controls/<case>/`), with `-collection:emaki=R/odin` and replay-only `-collection:raven=<abs>/vendor/raven`.
   - Each variant builds once via `odin build ... -build-mode:test -vet -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, reads a single path from `CACHE_ITF` / `CACHE_VECTORS`, and runs `shrink.py` through a foreground wrapper (`CACHE_ITF="$1" exec BIN`) with no per-probe recompilation. Directly verified end-to-end below.

2. **Quint liveness after `close`/`drain` and capacity parameterization (`design.md` lines 90–96):** **Resolved.**
   - `close` is enabled only while open; remaining live actors drain through wake, late completion, delivery, and release until empty, after which only `destroy_and_reinit` is enabled to call production `destroy` + `init` and reinstall model limits. This guarantees fixed-step liveness without deadlocks or vacuous stuttering.
   - Capacity parameterization is committed cleanly: production `init` fixes `(32, 8388608, 16777216)`, while replay installs `(2, 18, 27)` with charges `0` (negative), `9` (minimum valid Odin PNG: 8-byte signature + 1 marker byte), `18` (byte-cap eviction trigger at count 1 < 2), and `19` (oversized bypass > 18), using real `markup.render` payloads. `Busy` at 128 and `u64` epoch exhaustion are explicitly scoped to native tests.

3. **Public API, `init`/`destroy` contracts, stale 64 MiB PNG avoidance, and dummy unwind accounting (`design.md` lines 25, 28, 42, 44, 60, 124):** **Resolved.**
   - `init(nil, a)` -> `.Closed`, live owner -> `.Busy` unchanged, `a.procedure == nil` -> `.Out_Of_Memory` without calling `new`, and allocator error or `st == nil` (even with `.None`) -> `.Out_Of_Memory` leaving handle zero.
   - `destroy :: proc(c: ^Cache) -> Failure` returns `.None` on nil/zero and `.Busy` without closing or freeing if any registered operation, active reservation, or non-index pin remains.
   - Post-host-return lock recheck skips `markup.render` PNG validation/copying when the slot is already cancelled or closed, eliminating stale 64 MiB copies.
   - Transport-error unwind via dummy `.Unsupported` explicitly accounts for the header + nonempty fallback buffer allocations in peak memory and OOM sweep sweeps without modifying `odin/markup/render.odin`.

4. **Stale-publication mutation control reachability and mandatory ThreadSanitizer (`design.md` lines 58, 125, 138):** **Resolved.**
   - Leader commit uses one unified guard expression `can_commit := !st.closed && slot.epoch == st.epoch && slot.decision == .Pending`; Control #5 replaces the entire RHS with `true` on a staged 9-byte candidate invalidated after host recheck, directly triggering a replay ready-count mismatch (`expected 0, actual 1`).
   - `-sanitize:thread` is mandatory on macOS arm64 in `check.py` with both the intentionally racing barrier control (nonzero + `ThreadSanitizer: data race`) and the synchronized twin + full package suite (exit `0`).

---

## Non-Blocking Implementation Notes

1. **`CACHE_ITF` lifetime across `quint_odin.run_step`:** `vendor/raven/quint-odin/driver.odin:200` runs `defer free_all(context.temp_allocator)` at the end of every step. In `tests/replay/`, allocate the `CACHE_ITF` path with `context.allocator` (with `defer delete(path)`), **not** `context.temp_allocator`; otherwise `f.path` is overwritten before `q.print_failure` runs on step >= 1 (observed during the Revision 2 probe before fixing the probe to use `context.allocator`).
2. **Python interpreter for `shrink.py`:** `vendor/raven/quint-odin/shrink.py:32` calls `sys.set_int_max_str_digits(0)` (Python 3.11+). Invoke shrinking through `.raven/raven quint shrink` or `mise exec -- python -B`, never macOS system `/usr/bin/python3`.
3. **Unchanged unexecuted-check status:** Implementation, Lean proofs, Quint simulation/replay, native tests, TSan, mutation controls, `odin/markup/check.py`, and `mise run test` remain unexecuted at this design stage and are honestly recorded in `design.md`.

---

## Independent Verification Evidence

- Revision 1 toolchain/API/TSan probe log (exit **`0`**): [verify.log](../../.raven/markup-cache-design-review.UyAomAy5/verify.log)
- Revision 2 staged replay/`deps.py`/`shrink.py` foreground probe exited **`0`**; complete log: [verify.log](../../.raven/markup-cache-design-review-r2.bvO05EO8/verify.log) (scratch created under `scripts/odin_paths.py` and cleaned on exit):
  - `deps.py R/odin/markup_cache --collection emaki=R/odin --forbid-tests-under R/odin --require R/odin/markup --forbid odin/markup --forbid vendor/raven --forbid vendor/gekko`: exit `0`, closure `{R/odin/markup, R/odin/markup_cache}`.
  - `odin build R/odin/markup_cache -build-mode:test -vet -collection:emaki=... -collection:raven=... -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: exit `0`.
  - Prebuilt replay binary via foreground `CACHE_ITF="$1" exec BIN` wrapper: green trace exited `0` (0 leaks); failing 3-state trace exited `1` emitting exact `<path> step 1 action step kind STATE_MISMATCH` on stderr (0 leaks).
  - `mise exec -- python -B vendor/raven/quint-odin/shrink.py`: exit `0`, shrank 3-state failing trace to minimal 2-state prefix (`First failing step 1`, `Failure: action step kind STATE_MISMATCH`) with no recompilation.
