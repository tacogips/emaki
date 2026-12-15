# Review, Round 3: `odin/chart_view/replay` and `tests.md`

- **Scope:** Round 3 changes in `odin/chart_view/replay/` (`main.odin`, `replay_test.odin`, `replay_regress_test.odin`) and `odin/chart_view/tests.md` targeting `R2-H1`, `R2-M1`, `R2-L1`, and `R2-L2` from `review-r2.md`. Original reviews (`review.md`, `review-r2.md`) and out-of-scope packages were preserved untouched.
- **Verdict:** **REJECT (CHANGES REQUESTED)**
  - `odin/chart_view/replay` **fails to compile** (`main.odin:481:12`: `Cannot index a constant 'SERIES_LABELS' with a variable index`), blocking `deps.py`, `odin build`, `odin test` (debug and `-o:speed`), named ITF replay, and random `raven quint test` replay.
  - Code audit of the new `replay_regress_test.odin` also found a **guaranteed runtime leak-check failure** (`defer delete(recorded)` runs after `len(track.allocation_map) == 0`) and a **false-positive pre-state regression** (`leave` leaves `s.c.offset = 10.5` in the post-state too, so `s.bad` hides whether `s.step_bad` was checked).
  - `R2-L2` (`tests.md` status) remains open until verification passes.

---

## Independent verification results

All checks were run sequentially in the foreground from the repository root with complete logs under `/Users/taco/gits/tacogips/emaki/.raven/chart-view-review-r3.WoGGdzzD` (index: `status.tsv`) and isolated scratch under `python3 -B scripts/odin_paths.py` (cleaned up on exit). No code, tests, `tests.md`, `mise.toml`, original reviews, or git state were modified.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| `replay` deps | `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/replay --require odin/chart_view/interaction --require vendor/raven/quint-odin --forbid vendor/gekko` | `1` | Compile error at `main.odin(481:12)` (`.raven/chart-view-review-r3.WoGGdzzD/deps-replay.log`) |
| `replay` build (debug) | `mise exec -- odin build odin/chart_view/replay -vet -vet-packages:main -out:.raven/chart-view-review-r3.WoGGdzzD/replay` | `1` | Compile error at `main.odin(481:12)` (`.raven/chart-view-review-r3.WoGGdzzD/replay-build.log`) |
| `replay` build (`-o:speed`) | `mise exec -- odin build odin/chart_view/replay -vet -vet-packages:main -o:speed -out:.raven/chart-view-review-r3.WoGGdzzD/replay-speed-bin` | `1` | Compile error at `main.odin(481:12)` (`.raven/chart-view-review-r3.WoGGdzzD/replay-build-speed.log`) |
| `replay` test (debug) | `mise exec -- odin test odin/chart_view/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-view-review-r3.WoGGdzzD/replay-test` | `1` | Compile error at `main.odin(481:12)` (`.raven/chart-view-review-r3.WoGGdzzD/replay-test.log`) |
| `replay` test (`-o:speed`) | `mise exec -- odin test odin/chart_view/replay -vet -vet-packages:main -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/chart-view-review-r3.WoGGdzzD/replay-speed` | `1` | Compile error at `main.odin(481:12)` (`.raven/chart-view-review-r3.WoGGdzzD/replay-speed.log`) |
| Named / random ITF replay | `quint test` + `replay` binary / `raven quint test` | Blocked | Cannot run until `odin/chart_view/replay` compiles (R3-B1) |

*(Note: an earlier run at `.raven/chart-view-review-r3.dHd5jTl4` also caught a duplicate `labels = labels =` syntax error at `replay_test.odin:90`, which was already fixed in the workspace before the `WoGGdzzD` run above. In the current files, `main.odin(481:12)` is the sole remaining compile error; `TooltipScrollMode.None` in `replay_regress_test.odin:110` matches `odin/charts/tooltip.odin:12` and type-checked cleanly.)*

---

## Disposition of Round 2 findings (`review-r2.md`)

| ID | Round 3 Status | Independent Verification Notes |
| --- | --- | --- |
| **R2-H1** | **BLOCKED ON VERIFICATION** | `replay_test.odin:90` now constructs `Labels{n = MAX_LABELS + 1}` directly; `replay_test.odin:663` now mutates nested `hov.extra` so the row passes `q.parse_trace` and hits `require_exact_fields` (`.Decode`); `replay_regress_test.odin:132-140` tests parser rejection of undeclared top-level fields separately. Logic looks sound, but execution is blocked by R3-B1. |
| **R2-M1** | **OPEN** | Production fix in `main.odin` (`State.step_bad`, `note_bad`/`clear_bad`/`keep_bad` ownership transfer, removing `State.mode` cache and calling `observed_mode(s)` inside `snapshot`) looks sound and leak-free on inspection. Blocked by R3-B1 and two defects in the new pre-state regression test (R3-H1, R3-M1). |
| **R2-L1** | **OPEN (COMPILE ERROR)** | `Data_Build.names` was replaced with `SERIES_LABELS :: [10]string{...}`, which does not compile when indexed with a runtime variable (R3-B1). Removal of the `-o:speed` stack-escape warning is unconfirmed. |
| **R2-L2** | **OPEN** | `tests.md` still marks Round 2 (`tests.md:29`) and Round 3 (`tests.md:40-66`) as not run (R3-L1). |

---

## Actionable findings (Round 3)

### Blocker

1. **R3-B1 — Compile error: indexing constant array `SERIES_LABELS` with a runtime index (`odin/chart_view/replay/main.odin:467, 481`)**
   - **Detail:** `SERIES_LABELS :: [10]string{"S0", ..., "S9"}` is a compile-time constant. Indexing it at `main.odin:481` (`label := SERIES_LABELS[labels.ids[i]]`) fails with:
     `Error: Cannot index a constant 'SERIES_LABELS' with a variable index`.
   - **Fix:** Change line 467 to a read-only package-level variable:
     ```odin
     @(rodata)
     SERIES_LABELS := [10]string{"S0", "S1", "S2", "S3", "S4", "S5", "S6", "S7", "S8", "S9"}
     ```
     (Do not copy it into a stack local inside `build_data`.) Then run `odin build` and `odin test` under both debug and `-o:speed` with `-vet -vet-packages:main` to confirm the compile error and the R2-L1 stack-escape warning are both gone.

### High

2. **R3-H1 — Guaranteed leak-check failure in `test_pre_state_fault_survives_compare_and_compare_is_idempotent` (`odin/chart_view/replay/replay_regress_test.odin:42-43, 58-60`)**
   - **Detail:** Line 27 installs `mem.tracking_allocator(&track)` as `context.allocator`. Line 42 allocates `recorded := strings.clone(s.step_bad[0])` through that tracking allocator and schedules `defer delete(recorded)` on line 43. Line 59 then asserts `len(track.allocation_map) == 0` **before** the deferred `delete(recorded)` executes at procedure exit, which will fail the test with `1 leaked allocations`.
   - **Fix:** Explicitly `delete(recorded)` before line 59 (or allocate `recorded` with `context.temp_allocator`).

### Medium

3. **R3-M1 — Pre-state regression test does not isolate a pre-state-only fault (`odin/chart_view/replay/replay_regress_test.odin:31-56`)**
   - **Detail:** Line 31 comments that only the pre-state sees `s.c.offset = 10.5`, then runs `act(t, &s, "leave")`. However, `chart_dispatch(c, Leave{})` (`interaction/input.odin:22-25`) does not touch `c.offset` or set `c.dirty`, and `chart_prepare` (`interaction/layout.odin:34`) returns immediately when `!c.dirty && c.scene.valid`. Thus `s.c.offset` is still `10.5` in the post-state when `compare` runs `snapshot(s)`. `s.bad` therefore emits the exact same `"offset=10.5 is not a whole point"` message as `s.step_bad` (and `e` is `{action = Action{op = "leave"}}` with zeroed `st`/`pre`, producing unrelated diffs). As written, `has_observation(diffs[:], recorded)` would pass even if `s.step_bad` were completely removed.
   - **Fix:** Run a step that restores `c.offset` to a valid whole point (e.g., `act(t, &s, "start")` or `act(t, &s, "latest")`), construct `e` with matching `st = snap_of(t, &s)`, `pre = s.pre`, and `cons = s.cons`, and assert `len(s.bad) == 0` and `len(diffs) == 1` after both the first and second `compare` calls so that `s.step_bad` is proven to be the sole reason `compare` fails.

### Low

4. **R3-L1 — Update `odin/chart_view/tests.md` after verification passes and clean up `.raven/r3_patch.py`**
   - **Detail:** `tests.md:29` still says `## Round 2 additions (not yet run: see review-r2.md)` and `tests.md:40-66` records Round 3 as not run (and line 49 describes the `leave` step from R3-M1). `.raven/r3_patch.py` is an unused scratch script left behind from Round 3 editing.
   - **Fix:** Once R3-B1, R3-H1, and R3-M1 are fixed and all Round 3 commands pass (21/21 unit tests in debug and `-o:speed` with 0 warnings, `deps.py`, 10 named ITF traces, 100×60 random `raven quint test` traces with `leaks=0 bad_frees=0`), update both the Round 2 and Round 3 sections of `odin/chart_view/tests.md` to reflect the verified results and remove `.raven/r3_patch.py`.
