# Drawing Fixture Migration — Implementation Review (Round 2)

## Verdict

**APPROVED** (`approved: true`).

Both blocking findings and all three non-blocking notes from Round 1 have been cleanly resolved, all six harness files are free of native Metal/Objective-C leaks and satisfy the reviewed `gputest` lifecycle, Lean readback, and Quint transition contracts, and the current post-edit verification log (`.raven/drawing-fixtures-check.log`, completed `2026-12-15 23:33:18`) plus independent review spot checks pass with exit 0.

## Audit Basis

- Workspace diff against `HEAD` (`1d7e746`; identical to Retry 2 basis `ccc40e6` across all six owned files and `vendor/gekko`) across the six owned files:
  - `odin/drawing_view/acceptance_test.odin`
  - `odin/drawing_view/bench_interleave/main.odin`
  - `odin/drawing_view/harness_test.odin`
  - `odin/drawing_view/interleave_test.odin`
  - `odin/drawing_window/gpu_test.odin`
  - `tests/drawing_roundtrip/main.odin`
- Scope check: `git status --short` confirms no writes to git, `vendor/`, production sources, sibling tests, models, gate scripts, inventory, `mise.toml`, or workflows; only the six owned harness files and `tests/drawing-fixtures/` changed.
- Approved design and design review: `tests/drawing-fixtures/design.md`, `tests/drawing-fixtures/design-review.md`.
- Implementation and test records: `tests/drawing-fixtures/implementation.md`, `tests/drawing-fixtures/tests.md`.
- Pinned Gekko APIs and formal specs: `vendor/gekko/gputest/{types,fixture,command,sample,upload,observe,design.md,Readback.lean,lifecycle.qnt}`, `vendor/gekko/gputest/lifecycle/lifecycle.odin`, and `vendor/gekko/gpu/pass.odin` (Gekko `7c92b72`, including `6ad2288` `.Array_2D`).
- Current post-edit verification log: `.raven/drawing-fixtures-check.log` (ran `2026-12-15 23:17:07` through `23:33:18`, after all Retry 2 source edits finished at `23:15:32` and doc updates at `23:16:05`):
  1. `mise run test:drawing-view` — **exit 0** (`drawing_roundtrip` 1x/2x debug and `-o:speed`, 57 `drawing_view` tests debug and `-o:speed` with Metal API Validation and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `Paint.lean`, `Interleave.lean`, `frame.qnt`, 3 replay traces debug+speed, 100 Quint traces with `leaks=0 bad_frees=0`).
  2. `mise run test:drawing-window` — **exit 0** (`build:drawing-window`, `Window.lean`, 91 `drawing_window` tests default and `-o:speed` with Metal API Validation and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `window.qnt`, 13 replay tests, 14 traces + tamper checks, 100 replay traces with `leaks=0 bad_frees=0`, 1000 Quint runs).
  3. `mise exec -- python -B tests/drawing_bench/check.py --mode verify --scale both --warmup 1 --pairs 2 --scroll-cycles 1` — **exit 0** (all 8 cases × 2 scales = 16 `[BGRA=OK]` comparisons, `post(B/C)=0/0`).
  4. `mise exec -- odin test odin/drawing_window -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true ...` — **exit 0** (91 tests).
  5. `Remaining native references []`.
- Independent review spot checks (all completed to terminal exit 0, temporary `.raven` scratch cleaned up):
  - `python3 -B tests/gpu_boundary.py` (exit 0; 0 references in all six owned files) and `python3 -B tests/gekko_boundary.py` (exit 0).
  - Direct token audit across all six owned files: zero `vendor:darwin/Metal`, `gekko/metal`, `MTL.*`, `ObjectiveC`, selectors, proxy classes, native casts, `->` calls, or manual `NS.AutoreleasePool.alloc()->init()`/`drain`. Remaining `NS.scoped_autoreleasepool()` blocks are strictly lexical around external painter/encode work, never spanning `gt.begin..gt.close` or `gt.init..gt.destroy`.
  - `deps.py` on `odin/drawing_view` and `odin/drawing_window` with `--require vendor/gekko --forbid vendor/gekko/gputest --forbid tests/render_frame --forbid-tests-under <pkg>` (exit 0 for both; zero `gputest`, `render_frame`, or drawing test sources in production builds, including `odin/drawing_window/app`).
  - `tests/drawing_bench/check.py --mode bench` across full (`visible-rects` at 1x/2x `--start ba`), ready (`ready-reencode-visible` at 1x `--start ab`), and `scroll` (at 1x `--scroll-cycles 1 --start ab`) with `--warmup 1 --pairs 2 --csv ...` (exit 0; valid GPU intervals, zero `PREP(ms)` in ready mode, 32 measured scroll positions, AB/BA alternation, and expected CSV headers and row counts verified).

## Resolution of Round 1 Findings

1. **Blocking Finding 1 (`odin/drawing_view/interleave_test.odin`) — Resolved:**
   - `interleave_text_cull_preserves_limits_invalid_tails_and_special_lines` (`interleave_test.odin:727-749`) now calls `render_observed` directly for both the before and after invalid-tail renders, retaining `obs_before` and `obs_after`, and asserts `expect_drawn(t, obs_before, ...)`, `expect_drawn(t, obs_after, ...)`, and `expect_same_counts(t, obs_after, obs_before, ...)` alongside `expect_bgra_identical`.
   - The discarding `render_bgra` wrapper and the unused `f: ^Frame` parameter on `obs_abandon` (`interleave_test.odin:70`) were removed.
2. **Blocking Finding 2 (`tests/drawing-fixtures/implementation.md` and `tests.md`) — Resolved:**
   - Removed the stale Retry 1 failure sections, the false `"stays untagged"` claim for `harness_test.odin` (`harness_test.odin:1` has `#+test`), the outdated `45b6f69` basis, and the dangling `"one exception"` text.
   - Both documents accurately reflect the final Retry 2 code and honestly mark Retry 2 edits as unverified by the worker due to shell permissions, handing off rerun verification to the coordinator per the workflow protocol. That rerun has now completed and passed in `.raven/drawing-fixtures-check.log` (`2026-12-15 23:33:18`, all exit 0).
3. **Round 1 Non-Blocking Notes — Resolved:**
   - `measure_memory` (`bench_interleave/main.odin:994-1008`) now checks `pcode != u8(base.Error.None)` and fails with the formatted prepare error after destroying `rf`.
   - `run_parity_one` (`bench_interleave/main.odin:903-908`) sets named return `ok = false` in its deferred `rf_destroy` loop if teardown is refused.

## Verified Passing Areas

- **Coverage parity (39/39 acceptance matrix rows):** Identical `@(test)` names and assertions against `HEAD` in `acceptance_test.odin` (13, including real `.Array_2D` attachment rejection), `interleave_test.odin` (9, including `[256]gt.Event` exact sprite-capacity event prefix, coalescing pairs, before/after invalid-tail pair, and empty/omitted-only `{opens=1, ends=1}` checks), `drawing_window/gpu_test.odin` (8, including observed zero-count wrong-attachment rejection and reverse defer destruction ordering), `tests/drawing_roundtrip/main.odin` (1), and `bench_interleave/main.odin` (8 workloads with unchanged PRNG, FNV-1a hashing, scene builders, CLI, statistics, and CSV schema).
- **Lifecycle, ownership, and memory discipline:** Stable caller-owned `gt.Fixture`, `gt.Color`, `gt.Diagnostic_Pass`, and `gt.Command` addresses on the creating thread; reverse unwind on setup failure and teardown; `.Pending` loop in `wait_terminal`; `gt.discard` before ticket retirement on every pre-submit failure; `gt.close` on terminal status; explicit ownership and deletion of `gt.take_bgra` and `gt.device_name` slices separate from borrowed handles; zero synthetic counts.
