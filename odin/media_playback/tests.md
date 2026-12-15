# Media playback test evidence

## Status: NOTHING EXECUTED — all checks unverified

In the test node every command that runs a tool (`mise exec`, `odin`, `python3`, `quint`, `lean`) was refused for approval. No test, proof, replay, native smoke or negative control has run, and `.raven/media-playback-check.log` did not exist. This file records a static review of the gate and the changes made to it. It contains no pass claims.

## Second independent attempt (this node)

Attempted `mise exec -- python3 -B odin/media_playback/check.py` and a bare `python3 -B -c "print(1)"` in the foreground. Both were refused with "This command requires approval". `odin`, `mise`, `python3` all resolve on PATH, so this is a permission refusal, not a missing tool. Nothing was executed, `.raven/media-playback-check.log` still holds the earlier FAIL run (seed 69374795, 38 steps, 99 failures, caused by compile errors) and no newer log exists. No pass is claimed.

Static findings from re-reading `check.py` (lines 380-740) against `session.odin:884` and `session_test.odin:252`:
- **`stale-control` likely reports "mutant not caught".** The mutant removes the identity guard `request_gen != 0 && event.id == impl.current && active && active_id == impl.current`. `test_stale_publication_rejected` pauses at the first show, which clears `impl.action`. The Show branch then fails on `impl.action.kind == .Show` and the `sequence` check, even without the identity guard. So the test probably passes against the mutant. The gate would then correctly fail. Needed fix: add a test that delivers a Show event with a wrong `id` while `action`, `kind` and `sequence` all still match, and that asserts rejection and release. Do this before touching the mutation.
- **Count mismatch risk.** `odin_test` requires `Finished N tests` to equal the declared count in the source. `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `-vet` flags are applied in both modes. Not checked against real output.
- **Native and consumer checks are aggregate only.** The gate asserts `checks>=40` and `frames>0`. It does not assert that the named seek, failure and cancellation checks ran. A native smoke that skips the failure case but reaches 40 checks would pass.
- **No minimized regression traces** exist in `tests/` yet, and `quint` output regexes (`✓|ok`, `N passing`) are unverified against the pinned version.

## Reproduce

From the repository root, in the foreground:

    mise exec -- python -B odin/media_playback/check.py

Pass means `.raven/media-playback-check.log` ends with `GATE COMPLETE status=PASS`. The manifest in `.raven/media-playback-check-<stamp>-<id>/manifest.json` lists argv, statuses, seed (69374795), counts, log paths and replay commands. The coordinator then runs `mise run test`.

## Static review of check.py

Sound as written:
- Fails on a missing tool or version, an incomplete log, a nonzero exit, a count mismatch (ran vs declared tests), duplicate test names, missing required tests, missing vectors, and non-exact trace counts.
- Lean forbidden constructs and the axiom allow-list are enforced.
- Scratch lives in the private run directory and the hashed build root; HOME is redirected.
- The Lean tool name (`github:leanprover/lean4`) matches `mise.toml`.

## Changes made to the gate (no production code touched)

1. **Stale-publication negative control** (`Gate.stale_control`). The task asks for both a stale-publication and a dropped-final-frame defect. Only the second existed (lookahead EOF mutant replayed through the Quint trace). The new control works in an isolated copy:
   - Pristine `session.odin` is built and tested in `none` and `speed` modes.
   - The guard `impl.current.request_gen != 0 && event.id == impl.current && impl.active && impl.active_id == impl.current &&` is removed from the publication validity check (`session.odin`, around line 884).
   - The mutant parent suite must exit 1 and name `test_stale_publication_rejected`.
   - The file is then restored and rebuilt. The patch is saved as `stale-control.patch` in the run directory.
2. **Native smoke floor.** `NATIVE SMOKE OK checks=N` now requires N >= 40. The previous gate accepted any N > 0. The smoke source has about 45 `check(` sites, so the floor catches an early or partial exit that still prints OK.

## Risks I could not resolve without running

- **The stale mutant may survive.** `Before_Show` pause clears the action, so the retained `kind`/`action` and `sequence` checks may already reject the stale event. If so, `stale-control` fails with "mutant not caught". That is a real signal: either strengthen `test_stale_publication_rejected` to cover the identity guard alone, or choose a different mutation. It is not a flake. Do not weaken the gate.
- The `Finished` sentinel in the mutant check assumes the Odin test runner prints `Finished N tests` even when tests fail. If a build error prevents that, the gate fails with "mutant did not build and run", which is the correct outcome.
- The negative-control text patch for the lookahead branch depends on exact tab formatting of `scheduler.odin`. It fails closed ("not found exactly once") if the text drifts.
- The Quint and Odin output-format regexes in `check.py` (`✓|ok`, `N passing`, `No violation found`, `Finished N tests`, `VECTORS OK rows=`) are guesses against pinned tool versions. Any mismatch fails the gate. Fix the regex against the real output, not the check.
- Gaps already listed in `implementation.md` remain unexercised: the `[21,0,9]` recovery-with-cache case, the `join_destroy` unlock-then-free window, and no run evidence for threaded stress and allocator-failure sweeps.
- Gate gaps not yet closed:
  - Native smoke and consumer only print aggregate counts. Named checks (seek, failure, cancel) are not individually asserted by the gate.
  - There are no minimized regression traces under `tests/` yet. `tests/README.md` is the only file there.

## Next steps for the command node

1. Run the gate. Repair compile, proof and test failures in production code, since the code was written without a compiler.
2. If `stale-control` reports the mutant survived, add an identity-only stale-publication test before changing the gate.
3. Copy any minimized failing trace into `odin/media_playback/tests/*.itf.json`. The gate replays them automatically.
