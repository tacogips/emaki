# Media Playback Implementation & Verification Review

## Verdict

**APPROVED** (`approved: true`).

The blocking stale-recovery attribution defect from the prior review has been cleanly fixed, verified by both threaded race testing and Quint-to-production replay, and backed by a fresh, complete foreground gate run (`.raven/media-playback-check-20261216-080304-4f55d1e5`, `GATE COMPLETE status=PASS exit=0`, `steps=52`, `failures=0`, `seed=69374795`, `558.9s`).

## Resolution of Prior Blocking Finding

1. **Stale retired recovery job corrupting `snapshot().recovery_count` (`odin/media_playback/session.odin:1244-1250`):**
   - **Fix verified:** `job_advance` now guards the recovery attribution write under `impl.mu` with `if j.drive.recovered && impl.current == j.id { impl.recovery_count = 1 }`. A retired/superseded job unwinding through `.Cancelled` -> `.Close` -> `.Done` can no longer overwrite `impl.recovery_count` for a newer request.
   - **Threaded test verified:** `test_threaded_recovery_scan_replace` (`odin/media_playback/barrier_test.odin:250`) now explicitly asserts `snapshot(&s).recovery_count == 0` after the replacement seek settles.
   - **Quint + production replay verified:** `lifecycle.qnt:332-334` adds `recoverySupersededTest` (registered in `check.py:78` `DIRECTED_TESTS`, producing `directed_recoverySupersededTest_6.itf.json`). Audited the generated trace steps 12–19: job 3 enters recovery (`recovery=1` at step 15), `play` issues job 4 resetting `recovery=0` at step 16, stale job 3 is served and unwound at step 17 (`accepted=false`, `active.id=0`, `recovery=0`), and job 4 runs to `Playing` with `recovery=0` at step 19, matching production `replay-none` and `replay-speed` with `leaks=0 bad_frees=0`.

## Scope, Diff & Freshness Audit

- **Workspace scope:** Inspected all modified files against baseline. No files under `odin/` outside `odin/media_playback/` and no files under `vendor/` were modified (`mise.toml` carries only the baseline `verify:media-playback` task hook).
- **Freshness:** All source and test edits under `odin/media_playback/` completed on or before `2026-12-16T08:02:55`, strictly before the fresh gate run started at `2026-12-16T08:03:04` (`.raven/media-playback-check-20261216-080304-4f55d1e5`).
- **Isolation & pinned toolchain:** Verified in `manifest.json`: `Odin dev-2026-12`, `Quint 0.35.0`, `Lean 4.36.0`, `Python 3.13.18`; preinstalled Rust evaluator (`v0.8.0`) copied into isolated run `HOME` with zero fetches/downloads; hashed build root placed inside the private run directory (`build-root/app-cb628070032e`); no scratch written under real `HOME`.

## Verified Passing Evidence (`.raven/media-playback-check-20261216-080304-4f55d1e5`)

Audited `.raven/media-playback-check.log` and `.raven/media-playback-check-20261216-080304-4f55d1e5/{gate.log,manifest.json,negative-control.patch,stale-control.patch,logs/*}`:

- **Gate completion:** `52/52` steps recorded `exit == expected_exit` and `complete_log == true` (`status=PASS`, `failures=[]`, `seed=69374795`).
- **Lean proofs, axioms & oracle vectors:** `.raven/raven lean prove` and independent `lean -o Verified.olean` audited all `41/41` declared theorems (only `propext`, `Classical.choice`, `Quot.sound`; zero `sorry`/`admit`/extra axioms). `Oracle.lean` emitted `2020` unique tagged vectors across all 12 operation groups, all `2020/2020` matched production `arithmetic.odin`, `scheduler.odin`, and `odin/rich/playback.odin` in both `-debug -o:none` and `-o:speed`.
- **Odin unit, concurrency & barrier tests:** `56/56` parent tests and `12/12` adapter tests passed in both `-vet -debug -o:none` and `-vet -o:speed` with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and zero leaks/bad frees. All `*_test.odin` files carry `#+test`.
- **Package boundaries & native linkage:** `static-audit` (`23` imports, `0` problems); `deps.py --forbid-tests-under odin` confirmed exact repository directory sets for `parent`, `consumer`, `adapter`, `native`, and `fixture`; `otool -L` confirmed headless `consumer-none` links only `/usr/lib/libSystem.B.dylib` and `native_smoke-none` links only Apple system frameworks (`Foundation`, `CoreFoundation`, `libobjc`, `AVFoundation`, `CoreMedia`, `CoreVideo`, `libSystem`).
- **External consumer:** Built and executed in both modes (`CONSUMER OK frames=5 releases=5`), exercising real `rich.Rich_Store`, `rich.Text_Buffer`, distinct `rich.Video` rows, relocation/removal, explicit acquire/release, `cancel`, `dispose` + immediate store destruction, and off-thread `join_destroy` with balanced leases/streams.
- **Native AVFoundation smoke:** Built and executed in both modes (`121` named checks passing in both `-o:none` and `-o:speed`) on run-generated synthetic `AVAssetWriter` clips with an independent pixel/timestamp oracle covering 10 Hz playback, seeks 5/6/9, past-end EOF, overestimated duration, 50x30 scaling, 3 Hz resume, VFR `[0,140,900]` + seek 1, VFR `[0,100,900]` + seek 5, rotations 90/180/270, padded rows, missing/corrupt/URL rejection, real cancellation barrier + fresh playback, end-to-end `Session` smoke, and native handle balance.
- **Quint & production replay:** `quint typecheck`, `17/17` directed tests (including `recoverySupersededTest`), `1/1` checked-in regression (`tests/late-release-before-show.itf.json`), and `100/100` seeded random traces (`4000` transitions, `Playing=39`, `stale=87`, `duplicate=569`, `late_drop=1`) replayed cleanly in both `-o:none` and `-o:speed` with `leaks=0 bad_frees=0`.
- **Isolated negative controls (both modes):**
  - Lookahead-EOF mutant (`negative-control.patch` on `scheduler.odin:289`): pristine passed -> mutant diverged at `step 10 action serveLate kind STATE_MISMATCH` with `field look: expected show:4 actual release:4` (exit 1, distinct binary SHA-256) -> restored passed in both `-o:none` and `-o:speed`.
  - Stale-publication mutant (`stale-control.patch` on `session.odin:886`): pristine passed (`56/56`) -> mutant failed `test_stage_barriers_replace_and_pause` and `test_stale_publication_rejected` (exit 1) -> restored passed (`56/56`) in both `-o:none` and `-o:speed`.

## Non-Blocking Notes

- **Doc status banners:** `odin/media_playback/formats.md:6-8` still cites an older 111-check run (`media-playback-check-20261216-065002-38fc1396`), and `implementation.md` / `tests.md` note pre-verification "pending" status from the file-only edit step (now superseded by `.raven/media-playback-check-20261216-080304-4f55d1e5`).
- **Top-level status log truncation under redirection:** Because the verify harness redirects `check.py` stdout to `.raven/media-playback-check.log` while `check.py:137` overwrites the same file via `write_text()`, the trailing `exit 0` written at the prior stdout offset leaves a sparse NUL gap (the full UTF-8 log and manifest live cleanly under `.raven/media-playback-check-20261216-080304-4f55d1e5/`).
- **Minor hygiene carried forward:** `pause` (`session.odin:723-728`) leaves `impl.step_unacked` set (harmless since `restore_loading` only acts in `.Loading`); `apply_finish` empty-EOF OOM (`session.odin:1034-1037`) does not assign `impl.outcome = out`; `avfoundation/objc.odin` and `fixture_gen/objc.odin` rely on arm64 `objc_msgSend` struct-return ABI without `#assert(ODIN_ARCH == .arm64)`; `is_regular_file` uses `fileExistsAtPath:isDirectory:` rather than `S_ISREG`.
