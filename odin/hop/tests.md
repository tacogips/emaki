# odin/hop test status

## Execution status

- **Round 1** (independently run by the reviewer, see `review.md`): 41/41 Odin tests passed
  with `-vet`, bad-memory failure, `MTL_DEBUG_LAYER=1`, `-disable-assert` and `-o:speed`;
  Lean axiom audit passed; Quint check, 22/22 named cases and 1000x60 invariant run
  passed; 22 fresh ITF traces and 100x60 seeded traces replayed; the checked-in negative
  trace was rejected as required.
**Round 2 passed** the independent review in `review-r2.md` and the
coordinator's `mise run verify:hop`. Both builds matched 4,099 Rust queries
and passed 52 native tests with Metal validation. Raven audited 103 theorem
declarations. Quint passed 22 named runs and 1,000 simulations. The production
replay passed the named cases, the regression and 100 seeded traces.

## Coverage by layer

| Layer | Files |
| --- | --- |
| Labels | `labels_test.odin`: independent depth and decode for every count 0..4096 at radix 2 and the default radix, prefix freedom, key validation, truncation |
| Scan | `scan_test.odin`, `differential_test.odin`: Unicode boundaries, CRLF, ties, hidden anchors, cap, allocation failure, brute-force differential |
| Session | `session_test.odin`: transitions, zero-allocation narrowing, failing allocators |
| Interval equivalence (new) | `interval_test.odin`: for 3 alphabets (`abc`, `01`, `éñü`) and counts 2..82, every typed prefix of length 1..d-1 is compared with a brute-force filter of the full codes (live count, rank order, exact owner bytes, suffix = code tail of length d-u >= 1, missing prefix => Miss); a completed code jumps to its owner inside the document; `label_encode` with no keys; `scan_targets(nil)`; `Choosing` drops the scan filter pointer |
| Controller and Metal | `controller_test.odin`, `metal_harness_test.odin`: editor integration and pixel readback at 1x and 2x |
| Round 2 Metal and controller (new) | `overlay_metal_test.odin`: viewport/logical/clip invalidation across `prepare` (feed, sync, encode, Await_Query); heightmap block gap; overlapping badges with nearest-wins across flushes (A vs truncated B); badge-only control with custom style and multibyte keys; allocation sweep through every overlay allocation; distinct `.Allocation` from `controller_init` |
| Replay | `replay/replay_test.odin` and `tests/*.itf.json`, including a deliberately altered row that must fail |
| Proof and model | `proofs/Verified.lean`, `session.qnt` (22 named runs, `safe` invariant) |

The Metal tests need a macOS GPU host. Without one they are unverified, not passing.

## Known limitations

- The Metal test predicts badge regions from the view's own row line, not from an
  independent CPU renderer; the overlap and control tests compare real frames against each
  other, which is independent of the prediction.
- The replay `key_id` returns -2 for non-key scalars. No fixture reaches it.
- Lean additions are unchecked until `raven lean prove` is run.

## Commands to run (repo root, foreground, log each under `.raven`)

```sh
mise exec -- odin check odin/hop -vet -no-entry-point
mise exec -- odin test odin/hop -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/hop-tests
MTL_DEBUG_LAYER=1 mise exec -- odin test odin/hop -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/hop-tests-mtldbg
mise exec -- odin test odin/hop -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/hop-tests-speed
mise exec -- .raven/raven lean prove odin/hop/proofs/Verified.lean
mise exec -- .raven/raven quint check odin/hop/session.qnt
mise exec -- quint test odin/hop/session.qnt --backend typescript --out-itf '.raven/hop-session-{test}.itf.json'
mise exec -- quint run odin/hop/session.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345
mise exec -- odin build odin/hop/replay -vet -vet-packages:main,hop -out:.raven/hop-replay
mise exec -- odin test odin/hop/replay -vet -vet-packages:main -out:.raven/hop-replay-tests
.raven/hop-replay .raven/hop-session-*.itf.json odin/hop/tests/jump-immediate.itf.json odin/hop/tests/docFourCTest.itf.json
RAVEN_RUNNER=odin/hop/replay mise exec -- .raven/raven quint test odin/hop/session.qnt safe 100 60 12345
```

Expect first-compile fixes in the Round 2 files (vet shadowing, small API mismatches, a
Lean lemma name). Fix them within `odin/hop`.
