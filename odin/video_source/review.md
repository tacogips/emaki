# Video Source Implementation & Verification Review

## Verdict

**APPROVED** (`approved: true`).

All five blocking findings from the prior review have been resolved in the implementation and independently verified in the fresh attempt 31 verification run (video-source-workflow.log, `.raven/video-source.pv8n7ful`, and `.raven/media-playback-check-20261216-152955-0d16c095`). Zero source files under `odin/video_source` or `odin/media_playback` are newer than the fresh manifest.

---

## Independent Audit of Fresh Evidence

Audited video-source-workflow.log, manifest.json, all ten stage logs under `.raven/video-source.pv8n7ful/`, the helper artifacts (`.raven/video-vectors.nnmirkyh`, `.raven/video-lifecycle.6blata3t`, `.raven/video-controls.rv1r8aan`, `.raven/video-deps.1jrcahxi`), and `.raven/media-playback-check-20261216-152955-0d16c095`.

- **Workflow & Manifest (`video-source-workflow.log`, `manifest.json`)**:
  - `mise run build:port-raven` exited 0.
  - `mise exec -- python -B odin/video_source/check.py` exited 0 and populated `.raven/video-source.pv8n7ful/manifest.json` with `"complete": true`, `"failures": []`, `"skipped": []`, and exact stage keys `lean`, `vectors`, `quint`, `replay`, `debug`, `speed`, `deps`, `native`, `mutations`, `benchmark` mapping to distinct nonempty relative `.log` files.
  - `mise run verify:media-playback` exited 0 (`steps=52 failures=0 seed=69374795 vector_rows=2020 theorems=41 directed=17 random=100`).
- **Lean & Vectors (`lean.log`, `vectors.log`)**:
  - `lean.log` records self-contained JSON execution records (`argv`, `cwd`, integer `exit: 0`, positive `duration_ns`) and complete outputs for `odin version` (`dev-2026-12-nightly:709b1cf`), `lean --version` (`4.36.0`), `.raven/raven lean prove odin/video_source/proofs/Verified.lean`, and `lean -DwarningAsError=true -o .../Verified.olean odin/video_source/proofs/Verified.lean`.
  - All 26 named theorems audited against `[propext, Classical.choice, Quot.sound]` only (no `sorry`/`admit`/extra axioms); 11,328 keyed vectors across 8 families (`route`, `poll`, `cancel`, `receipt`, `preflight`, `refs`, `payload`, `opacity`) matched in both `-o:none` and `-o:speed`; `verify_vectors_test.py` rejected all 9 negative controls.
- **Quint & Replay (`quint.log`, `replay.log`)**:
  - Quint `0.35.0` typecheck, 4 directed tests (`repeatedTest`, `discardTest`, `reverseTest`, `reuseTest`), 200 Rust-backend random traces (seeds `69374795` and `69374796`, depth 40, invariant `safe`, no downloads), and `tests/paused-end.itf.json` — 205 traces, 8,296 states, 31 directed observations — replayed cleanly against compiled Odin in both `-o:none` and `-o:speed` with `leaks=0 bad_frees=0`, plus 3 malformed-trace controls and full `pending-retirement` shrink/replay control (`step 7 action pending kind STATE_MISMATCH`, `field v.outstanding: expected 1 actual 0`, clean restore).
- **Isolated Mutations (`mutations.log`)**:
  - `verify_lifecycle_test.py` (6 tests) and `verify_mutations_test.py` (6 tests) passed.
  - All four isolated single-decision mutations passed baseline → exact expected discrepancy → restored baseline with saved diffs (`surface`: `Software`→`Native`, `seek`: `Empty`→`OK`, `pending`: `1`→`0` standalone and in Quint replay + shrink, `refs`: `2`→`1`).
- **Dependency Boundaries (`deps.log`)**:
  - `deps.py` (`bridge`, `smoke`, `consumer`) and `verify_deps.py` (9 compiler closures including `odin/video_source/consumer`, bridge direct imports & foreign bindings limited to `CoreVideo.framework` and `CoreFoundation.framework` with 4 symbols, `otool -L` system-only linkage) passed cleanly. No Metal imports, GPU FFI, `avfoundation`, `gputest`, or `fixture_gen` leaks in `odin/video_source` or `odin/video_source/consumer`.
- **Debug, Speed & Fault-Injection Coverage (`debug.log`, `speed.log`)**:
  - `check_test.py` passed 21 gate tests (including Lean record type/value validation, lifecycle markers, disabled-counter smoke builds, Metal validation enforcement, and bad-memory rejection).
  - Package tests passed with `-define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in both `-o:none` and `-o:speed`:
    - `odin/video_source` (counters enabled & disabled, `MTL_DEBUG_LAYER=1`): 2/2 tests (`test_creator_and_callback_ownership` covering all 4 CV creation outcomes + cross-thread release + zero-counter disabled check; `test_bridge_refusal_and_retry` covering fail-on-Nth `Control`, `Scratch`, `Acquire`, `Draw`, `Cancel` with real `Ready` debt retry and balanced drain).
    - `odin/video_source/consumer`: 2/2 tests (`test_refused_cleanup_never_publishes`, `test_unavailable_renderer`) plus standalone `consumer` executable (`PASS external consumer rollback and retry`).
    - `odin/video_source/decisions`: 7/7 tests.
    - `odin/media_playback/avfoundation`: 26/26 tests (including `test_decoder_failure_recovery` covering 11 `Decoder_Fault` seams — `Settings` `.Open`, `State`/`Shared`/`Backing`/`Pixels` `.Allocation`, `Read` with held sample, `Retain` after real retain with rollback, `Lock`/`Base`/`Convert`/`Unlock` after actual unlock — plus cancellation before and after preparation, and `test_image_ownership` verifying bounded CV identity table deduplication and overflow/mismatch checks). Also passed all 26 tests under `verify:media-playback` with default counters off and 10 threads.
  - `bridge_smoke` passed in both `-o:none` and `-o:speed` with counters disabled (`uploads=0 locks=0 events=0`, verifying zero counters/events) and counters enabled (`MTL_DEBUG_LAYER=1`, guards with wrong thread, copied bridge, double init, stale generation, reinit, `gt.stage_bgra` `.Bad_Input` rejection, pre-commit host refusal, uncommitted poll + discard, clean reuse, plus synthetic and decoded direct/software/repeat runs).
- **Native Hardware Acceptance (`native.log`)**:
  - Real `MTL_DEBUG_LAYER=1` (`MTLDebugDevice` / `MTLDebugCommandBuffer`, `Metal API Validation Enabled`, no validation errors) across all 12 AVC cases / 96 readbacks in both debug and speed:
    - Direct `320×192` + alternate Direct + `318×192` padded Direct (`pitch=1280 > 1272`), all with `direct=8 copy=0 upload=0 locks=0 rgba=0 scratch=0 cv=737472`.
    - Measured fallback cases (`318×192→160×96`, `320×192→176×88`, rotations 90°/180°/270° with and without resize, `Software` control), all with positive `locks`, `row_copies`, `upload`, and deduplicated `cv=491648`.
    - Deduplicated CV storage peak and event cursor invariance across `vs.encode` / `vs.poll` verified in [storage.odin](validation/storage.odin).
    - Threaded playback verified: lifetime proof (`BeforeAcquire`/`AfterAcquire`/`ConsumerDrop`, provider release before pool retirement), active playback pause → worker/reader close (`live_readers == 0`, `SampleIn == SampleOut`, `native_balance() == 1`) → reacquire and render (`PASS active pause, worker closed, reacquired`), 8-slot playback with 4 repeats, pool full + reverse retirement + discard, burst seek/rebind A→B→A→B, held frame across disposal with `.Disposed` zero-GPU veto, independent pool readback, and public `pb` `.Input`/`.Full`/`.Target`/`.Device` rejections (`PASS disposed veto, held pixels, input/full/target/unbound device`).
- **Benchmark (`benchmark.log`)**:
  - 1280×720 upright AVC on Apple M4, 5 alternating pairs × 60 measured frames after 10 warmup frames (600 timed + 140 validated frames).
  - `Prefer_Native` vs `Software`: median end-to-end `0.912 ms` vs `8.090 ms` (`6.620×` median paired ratio, `457.96` vs `70.53` fps), encode `0.061 ms` vs `3.305 ms` (`60.684×`), decode `0.078 ms` vs `1.460 ms` (`4.305×`), completion `0.679 ms` vs `0.960 ms` (`3.953×`), **0/5 regressions across every stage**.
  - Peak logical storage: `Prefer_Native` `rgba=0`, `scratch=0`, `upload=0`, `cv=11,059,392` bytes; `Software` `rgba=7,372,800`, `scratch=3,686,400`, `upload=3,686,400`, `cv=7,372,928` bytes; all end at `0`; device memory returns to `1,212,416` bytes after every round.
  - `report_test.py` passed baseline and all 10 negative controls (including rejecting `cv=0` on `Software`).
- **Regression Gate (`verify:media-playback`)**:
  - 52/52 steps passed; `media_playback` 59/59 tests and `avfoundation` 26/26 tests in both `-o:none` and `-o:speed`; `stale_control` mutant failed exactly `test_stage_barriers_replace_and_pause` and `test_stale_publication_rejected` in both builds; exact `STALE_OLD` substring preserved in [session.odin](../media_playback/session.odin#L940).

---

## Resolution of Prior Findings

1. **Fault-injection seams, real `pb` errors, bridge guards & host `gt` faults**: Resolved in [odin/media_playback/avfoundation/faults.odin](../media_playback/avfoundation/faults.odin), [faults_test.odin](../media_playback/avfoundation/faults_test.odin), [odin/video_source/faults.odin](faults.odin), [faults_test.odin](faults_test.odin), [guards.odin](bridge_smoke/guards.odin), and [paused.odin](native/paused.odin). Single-GPU `.Device` testing via unbound `gpu.Renderer` is accurately scoped in [implementation.md](implementation.md#L23-L25).
2. **Counter & CV storage accounting**: Resolved in [provider.odin](../media_playback/avfoundation/provider.odin#L529), [storage.odin](../media_playback/avfoundation/storage.odin), [counters.odin](../media_playback/avfoundation/counters.odin), [counters_test.odin](../media_playback/avfoundation/counters_test.odin), [validation/storage.odin](validation/storage.odin), and [validation/manual.odin](validation/manual.odin).
3. **Disabled-counters verification & `check_test.py`**: Resolved in [check.py](check.py) (both `-o:none` and `-o:speed` disabled-counter `odin test` and `bridge_smoke` runs, explicit `-define:PIXEL_BUFFER_COUNTERS=true`, and 21 passing `check_test.py` tests).
4. **Native acceptance lifecycle scenarios & external public consumer**: Resolved in [paused.odin](native/paused.odin), [threaded.odin](native/threaded.odin), and [odin/video_source/consumer/](consumer/main.odin) (audited in `deps.py` and `verify_deps.py`).
5. **Documentation accuracy & self-contained `lean.log` records**: Resolved in [implementation.md](implementation.md), [tests.md](tests.md), [verify_vectors.py](verify_vectors.py), and [check.py](check.py).

*(Non-blocking note: the final two lines of [tests.md](tests.md#L39-L40) were written prior to attempt 31 and conservatively note that the latest native lifecycle changes await the next verification run; that verification run has now completed and been independently audited here.)*
