# Reader Guard Implementation & Verification Review

## Verdict

**APPROVED.**

All four blocking defects and both non-blocking items from the prior review have been resolved and verified against the frozen contract (`design.md`, `proofs/ReaderGuard.lean`, `interrupt.qnt`), the fresh verification log (`.raven/reader-interrupt-verify.log`), the controls sub-logs, the unchanged `verify:media-playback` gate, and independent static, cross-target, and downstream review checks.

This work is a verified mitigation for the demonstrated cross-thread overlap window (`cancelReading` racing `copyNextSampleBuffer`) and redundant native cancellations. It does not claim to prove the exact root cause of the two reported Apple silicon crashes, and no passing run is treated as a crash reproduction.

---

## Scope, Contract & Freshness Audit

- **Git scope:** All working-tree edits and untracked files are confined to `odin/media_playback/` (baseline `5719027`, workflow commits `71a0c07` and `03820e6`). No Git writes, network access, external media, or vendor changes exist.
- **Contract immutability:** SHA-256 digests match `.raven/reader-interrupt-contract.json` exactly:
  - `odin/media_playback/reader_guard/design.md`: `072c11125c28912190398ba20407d522b1edfb0af75c49d5acdd907a47e5a3c8`
  - `odin/media_playback/reader_guard/proofs/ReaderGuard.lean`: `2ac47d05552401666f51061c840d6c9e4b7c80a0dae7d558124fd216a4a848b2`
  - `odin/media_playback/reader_guard/interrupt.qnt`: `d4355856c0d77cb23ec9f43d0dc0f74c1d0feeaf382edec60d34505f9b6e4fef`
- **Log freshness:** Every modified and untracked file under `odin/media_playback/` has mtime `<= 2026-12-18 17:23:27`. The fresh verification run completed at `2026-12-18 17:49:51` (`verify.py` also checked input snapshot immutability before and after execution).
- **Evidence isolation:** All traces, compiled artifacts, fixtures, and logs reside under `.raven` (`.raven/`) and checkout-hashed scratch (`scripts/odin_paths.py`).

---

## Resolution of Prior Review Findings

1. **Sample accounting under `VIDEO_SOURCE_COUNTERS=true` (fixed & verified):**
   - `odin/media_playback/avfoundation/provider.odin:778` now records `when COUNTERS { if sample != nil { sample_event(st, sample, .SampleIn) } }` immediately after `own_obj(send(st.output, "copyNextSampleBuffer"))`, and the late `.SampleIn` in `process_fetched` was removed.
   - `controls.py` stage `consumer-counters` (`.raven/reader-interrupt.9n4r97gu/controls/consumer-counters.log`, exit 0) runs the real Darwin consumer with `-define:VIDEO_SOURCE_COUNTERS=true`, observes `cancelled_samples > 0` in both `Software` and `Prefer_Native` modes, and passes `storage_errors == 0`, `event_overflow == 0`, `live_readers == 0`, `ins > 0 && ins == outs`, and all detailed ownership counter checks (`READER_GUARD_CONSUMER_OK seeks=100 reads=770 overlap=0 leaked=0`).
2. **Isolated mutation controls in `controls.py` (fixed & verified):**
   - All three isolated mirror mutations now target production guard/adapter paths and execute Darwin `avfoundation` tests with `-vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`:
     - `foreign-admission`: disables the foreign-thread owner check in `provider.odin:573` (`stream_close`), verified against `avfoundation.test_adapter_foreign_and_mismatched` — baseline exit 0, mutant exit 1 (`foreign next and close diagnosed`), restored exit 0.
     - `in-read-cancellation`: allows `.Close -> (.Closing, .Drain)` during `.Reading` in `reader_guard.odin:69`, exercised through production `avfoundation.stream_close` -> `destroy_after_drain` in `avfoundation.test_adapter_active_read_exclusion` (synthetic reader without native handles, avoiding unsafe live `cancelReading` crashes) — baseline exit 0, mutant exit 1 (`active read excludes teardown`), restored exit 0.
     - `missed-release`: suppresses the winning callback reference drop in `provider.odin:319` (`cell_release`), exercised through real `register_interrupt`/`cancel_latch`/`service_claim` in `avfoundation.test_adapter_signal_release` — baseline exit 0, mutant exit 1 (`callback releases its cell reference`), restored exit 0.
   - No mutant crashed, timed out, or failed compilation; mirror SHA-256 parity with production is checked before and after each mutation.
3. **Production adapter branch coverage & truthful `tests.md` (fixed & verified):**
   - `Decoder_Fault.Cell` was added to `odin/media_playback/avfoundation/faults.odin`, wired at `provider.odin:461`, and exercised in `faults_test.odin:102` with `check_drain`.
   - `faults_test.odin:126-144` tests `register_interrupt == .Protocol` -> `rollback_started` with `diag.starts == 1 && diag.closes == 1` and `check_drain`.
   - `odin/media_playback/avfoundation/guard_adapter_test.odin` covers mismatched-token `stream_next`, foreign-thread `stream_next` and `stream_close` with the matching token (`wrong_thread == 2`, `overlap == 2`, untouched state), active-read `stream_close` exclusion, and `cell_signal`/`cell_release` callback drop accounting.
   - `controls.py` runs the full 29-test `avfoundation` suite under both `VIDEO_SOURCE_COUNTERS=false` and `VIDEO_SOURCE_COUNTERS=true` (both exit 0, zero memory errors).
4. **Consumer assertions and diagnostics (fixed & verified):**
   - `consumer/main.odin:67-71, 292` strictly enforces `f.kind == .RGBA` in `Software` mode and `f.kind == .Native && f.native.handle != nil && f.native.surface` with `diag.retains > 0` in `Prefer_Native` mode.
   - `observed.odin:76-90` (`observe_stack`) and `provider.odin:776` measure actual Darwin worker stack size and minimum remaining stack space near `copyNextSampleBuffer` (`bytes=8384512`, `minimum_remaining=8376367..8381128`), checked in `consumer/main.odin:306-309`.
   - `consumer/main.odin:256-263` waits for `diag.stop_published` during dispose-in-read before resuming the hook.
   - `consumer/main.odin:310-322` verifies all detailed `av.counters()` and balanced `SampleIn`/`SampleOut` events when `VIDEO_SOURCE_COUNTERS=true`.
5. **Replay fidelity (fixed & verified):**
   - `replay/main.odin:476-480` checks `mp.cancel_counts(s.token)` against `(e.signals, e.drops)` once `s.token_s == "drained"`.
   - `replay/main.odin:433` captures `s.final_handle = cell_handle_of(s.cell)` before freeing `s.cell`.
   - `replay/main.odin` uses atomic increments/loads for `counts.callbacks`, `counts.drops`, and `counts.frees`.

---

## Verification Evidence Summary

### Fresh Workflow Verification Logs

- **Proof gate log:** `.raven/reader-interrupt-prove.log` — exit 0.
- **Full verification log:** `.raven/reader-interrupt-verify.log` — exit 0 across every stage:
  - `.raven/raven lean prove odin/media_playback/reader_guard/proofs/ReaderGuard.lean`: `axiom audit ok` (217 declarations, 75 theorems, only `propext`/`Classical.choice`/`Quot.sound`), exit 0.
  - `.raven/raven quint check odin/media_playback/reader_guard/interrupt.qnt`: exit 0.
  - `deps.py` consumer closure (`--require odin/media_playback/avfoundation --require odin/media_playback --forbid-tests-under odin/media_playback`): exit 0.
  - `odin test odin/media_playback/reader_guard` (`-vet`, `-define:ODIN_TEST_RANDOM_SEED=12345`, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`): 41/41 tests passed in `-o:none` and `-o:speed`, exit 0.
  - `odin test odin/media_playback` (`-vet`, `-define:ODIN_TEST_INLINE=true`, `-define:ODIN_TEST_THREADS=1`, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`): 59/59 tests passed in `-o:none` and `-o:speed`, exit 0.
  - `odin run odin/media_playback/reader_guard/consumer`: `READER_GUARD_CONSUMER_OK seeks=100 reads=774 overlap=0 leaked=0` in both `-o:none` and `-o:speed`, exit 0.
  - `.raven/raven quint test odin/media_playback/reader_guard/interrupt.qnt safe 100 60 12345` (`RAVEN_RUNNER=odin/media_playback/reader_guard/replay`): `Replayed 100 traces`, exit 0.
  - `python -B odin/media_playback/reader_guard/controls.py .../controls`: `READER_GUARD_CONTROLS_OK` (all 17 sub-stages verified, including Lean oracle 320/6 vectors + tampered mismatch, enabled-counter consumer, adapter suites with counters false/true, and 3 isolated baseline/mutant/restored controls), exit 0.
  - `mise run verify:media-playback` (`.raven/media-playback-check-20261218-173058-374b9d9a/gate.log`): `GATE COMPLETE status=PASS`, 52/52 steps, 0 failures, `vector_rows=2020` (`VECTORS OK rows=2020 unique=2020` in both modes), `NATIVE SMOKE OK checks=125` in both modes, negative and stale controls passed, exit 0.

### Independent Review Checks

- `.agents/skills/odin-package-design/scripts/darwin_imports.py odin`: 603 production files clean, exit 0.
- `.agents/skills/odin-package-design/scripts/deps.py odin/media_playback/reader_guard/replay --require odin/media_playback --forbid odin/media_playback/avfoundation`: exit 0 (guard and replay remain portable and independent of `avfoundation`).
- Cross-target `odin check -vet` (`linux_amd64` and `windows_amd64`) on `odin/media_playback` and `odin/media_playback/reader_guard/replay`: exit 0.
- `odin check -vet -warnings-as-errors` on `odin/media_playback/avfoundation` and `odin/media_playback/reader_guard/consumer` under both `VIDEO_SOURCE_COUNTERS=false` and `VIDEO_SOURCE_COUNTERS=true`: exit 0.
- Downstream caller checks (`odin check -no-entry-point -vet` on `odin/video_source`, `odin/video_pass`, `odin/video_pass/editor`, `odin/editor_video`) and inline `odin test odin/video_pass/editor -vet -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: 3/3 tests passed (`editor_movie_play_seek_and_retire`, `editor_text_image_video_ordered`, `editor_generation_and_damage`), exit 0.

---

## Non-Blocking Notes

- `implementation.md` and `tests.md` were authored during the file-only implement/test steps prior to the passing verification run, so their final sections note post-edit verification as pending the separate verify step; this review records the final passing verification logs and exit statuses above.
- Full repository `mise run test` (covering ~80 unrelated repository tasks beyond `verify:media-playback`) is outside `verify.py`; all `media_playback` gates, `reader_guard` checks, cross-target builds, and downstream `video_pass/editor` tests passed.
