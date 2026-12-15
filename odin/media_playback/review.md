# Media Playback Implementation & Verification Review

## Verdict

**REJECTED** (`approved: false`).

Almost every requirement, proof, native check, negative control, and prior review repair is solid and backed by a fresh, complete foreground gate run (`.raven/media-playback-check-20261216-074458-d4046379`, `GATE COMPLETE status=PASS exit=0`, `steps=52`, `failures=0`, `seed=69374795`). However, an independent line-by-line audit found **one blocking stale-worker state-corruption bug** in `odin/media_playback/session.odin` that violates the design specification, diverges from `lifecycle.qnt`, and is currently missed by both `test_threaded_recovery_scan_replace` and Quint/replay coverage.

## Blocking Findings

### 1. Stale retired recovery job corrupts `snapshot().recovery_count` of a newly issued request (`odin/media_playback/session.odin:1244-1250`)

- **Code:** In `job_advance` (`odin/media_playback/session.odin:1244-1250`):
  ```odin
  sync.mutex_lock(&impl.mu)
  impl.action = act
  impl.mode = j.drive.mode
  if j.drive.recovered {
      impl.recovery_count = 1
  }
  sync.mutex_unlock(&impl.mu)
  ```
- **Contract violation:**
  - `design.md:142`: "`last_ack`, `recovery_count` (zero or one), `request` and `outcome` describe the latest issued job until another is issued. `action` and `mode` describe active work, cleared on job release."
  - `lifecycle.qnt:71-121, 159-161`: `doPlay`/`doSeek`/`doStep`/`doBind` reset `recovery` to `0` for the newly issued request, and `doServe` for a stale active job (`a.id != x.cur`) never modifies `recovery`.
  - Task requirement: a stale worker must not mutate the state of a later request.
- **Concrete failure paths:**
  1. **Threaded execution (already occurs inside `test_threaded_recovery_scan_replace`, `barrier_test.odin:231-257`):** Request 2 (`seek_ms(2200)`) enters recovery (`j2.drive.recovered = true`, `impl.recovery_count = 1`) and blocks at slot 5. The owner issues Request 3 (`seek_ms(100)`), where `commit_job` (`session.odin:537`) resets `impl.recovery_count = 0` and advances `impl.current` to Request 3. When cancelled Request 2 unwinds through `job_advance` (`.Cancelled` -> `.Close` -> `.Done`), `j2.drive.recovered` is still `true`, so line 1247 overwrites `impl.recovery_count` back to `1`. Neither `take_work_impl` nor Request 3's normal execution resets `impl.recovery_count`, so `snapshot(&s).recovery_count` remains `1` after Request 3 completes without recovery (`test_threaded_recovery_scan_replace` did not assert `snapshot(&s).recovery_count == 0`).
  2. **Quint-to-production replay divergence:** If a trace supersedes an active recovered job before its `Finish` (e.g., `recoveryTest` through the recovered `Show(4)` — where `j.drive.recovered == true` and `s.act == .Close` — followed by `play` which resets `recovery = 0`, followed by `serve` so the stale job runs `job_advance(j, Done)`), `lifecycle.qnt` expects `recovery == 0` while `replay/main.odin:583` reads `snap.recovery_count == 1`, yielding `STATE_MISMATCH` on `field recovery: expected 0 actual 1`. The 100 random traces missed this because random replay recorded `recovery=0` (`manifest.json:195`), and `recoveryTest` never superseded a recovered job before `Finish`.
- **Required repair:**
  1. Guard the write in `odin/media_playback/session.odin:1247` with `if j.drive.recovered && impl.current == j.id { impl.recovery_count = 1 }` (`impl.mu` is already held).
  2. Add an assertion in `test_threaded_recovery_scan_replace` (`odin/media_playback/barrier_test.odin`) verifying `snapshot(&s).recovery_count == 0` once the replacement seek settles.
  3. Add a directed Quint test (in `odin/media_playback/lifecycle.qnt`, registered in `odin/media_playback/check.py` `DIRECTED_TESTS`) where a new command supersedes an active recovered job before its `Finish` and the stale job then unwinds via `serve`, proving Quint and production replay agree on `recovery == 0`.
  4. Re-run `mise exec -- python -B odin/media_playback/check.py` in the foreground so `.raven/media-playback-check.log` reflects the repaired tree.

## Non-Blocking Notes

- **`odin/media_playback/formats.md:6-8` stale status header:** Still states that the later review repairs "have not been rerun yet" and cites an older 111-check run (`media-playback-check-20261216-065002-38fc1396`) despite `implementation.md:34` claiming stale status texts in `formats.md` were rewritten and the fresh run passing 121 native smoke checks. Update it when applying the fix above.
- **`.raven/media-playback-check.log` sparse NUL gap under stdout redirection:** Because the `verify` harness redirects `check.py` stdout to `.raven/media-playback-check.log` while `check.py:136` also truncates and overwrites `STATUS_LOG` via `write_text()`, the harness's trailing `exit 0` lands past the truncated end and inserts 9,943 NUL bytes (causing binary-file detection in text readers). Checking whether fd 1 already refers to `STATUS_LOG` (`os.fstat(1)` vs `STATUS_LOG.stat()`) or avoiding truncation when stdout is `STATUS_LOG` would keep the top-level log pure UTF-8 text.
- **Minor hygiene in `session.odin`:**
  - `pause` (`session.odin:723-728`) leaves `impl.step_unacked` set when retiring a pending `Step` (harmless because `restore_loading` only acts while `view.state == .Loading`, which `pause` has already exited, but clearing `impl.step_unacked = false` in `pause` / `retire_now` is cleaner).
  - `apply_finish` empty-EOF OOM (`session.odin:1034-1037`) does not assign `impl.outcome = out` (unlike `apply_finish` `.Failed` OOM at line 1048 and `apply_probe` OOM at line 951).
- **Darwin provider non-blocking notes carried forward:** `avfoundation/objc.odin` and `fixture_gen/objc.odin` rely on arm64 `objc_msgSend` struct-return ABI without `#assert(ODIN_ARCH == .arm64)`; `is_regular_file` uses `fileExistsAtPath:isDirectory:` rather than `S_ISREG`.

## Verified Passing Evidence (Fresh Gate Run)

Inspected all files under `odin/media_playback/`, verified zero changes under `odin/` outside `odin/media_playback/` and zero changes under `vendor/`, confirmed every file under `odin/media_playback/` predates the gate start (`<= 2026-12-16T07:32:08` vs gate start `2026-12-16T07:44:58`), and audited `.raven/media-playback-check-20261216-074458-d4046379/{gate.log,manifest.json,negative-control.patch,stale-control.patch,logs/*}`:

- **Gate completion:** `52/52` steps recorded `exit == expected_exit` and `complete_log == true` (`failures=0`, `seed=69374795`).
- **Lean proofs & oracle vectors:** `.raven/raven lean prove` + independent pinned `lean 4.36.0` axiom audit passed for all `41/41` declared theorems (only `propext`, `Classical.choice`, `Quot.sound`; no `sorry`/`admit`/extra axioms); `2020/2020` unique tagged vectors matched production `arithmetic.odin`, `scheduler.odin`, and `odin/rich/playback.odin` in both `-debug -o:none` and `-o:speed`.
- **Odin test suites:** `56/56` parent tests and `12/12` adapter tests passed in both `-vet -debug -o:none` and `-vet -o:speed` with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and zero leaks/bad frees; all `*_test.odin` files carry `#+test`.
- **Package boundaries & linkage:** `static-audit` (`23` imports, `0` problems); `deps.py --forbid-tests-under odin` confirmed exact directory sets for parent, consumer, adapter, native smoke, and fixture_gen; `otool -L` confirmed headless `consumer` links only `libSystem.B.dylib` and `native_smoke` links only Apple system frameworks (`AVFoundation`, `CoreMedia`, `CoreVideo`, `CoreFoundation`, `Foundation`, `libobjc`, `libSystem`).
- **Consumer & native smoke:** `consumer` passed in both modes (`CONSUMER OK frames=5 releases=5`); `native_smoke` passed `121` checks in both modes on synthetic `AVAssetWriter` clips with independent pixel/timestamp oracle, VFR seeks, rotations 90/180/270, padded rows, scaling, error cases, real cancellation barrier, end-to-end `Session` smoke, and balanced native handles.
- **Quint & replay:** Offline preinstalled Rust evaluator (`v0.8.0`) reused with zero downloads; `16/16` directed tests, `1/1` checked-in regression (`tests/late-release-before-show.itf.json`), and `100/100` seeded random traces (`4000` transitions, `Playing=39`) replayed in both modes with `leaks=0 bad_frees=0`.
- **Negative controls:** Both isolated mutants (`negative-control.patch` lookahead-EOF drop on `directed_lateEofTest_6.itf.json`, diverging at `step 10 action serveLate kind STATE_MISMATCH` with `field look: expected show:4 actual release:4`; and `stale-control.patch` publication identity guard removal failing `test_stale_publication_rejected` and `test_stage_barriers_replace_and_pause`) passed pristine, failed with exact predicted diagnostics on mutant, and passed restored in both `-o:none` and `-o:speed`.
