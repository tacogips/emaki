# Widget verification

The runner reports missing Lean output, missing vector outputs and its Lean
dependency, and a missing mutation witness explicitly even when their commands
exit zero. The successful-command stand-in control exercises these failures
through the actual runner and confirms that no manifest is written.

The coordinator ran the following focused checks on the Metal host.
Reproduce them on the current checkout for fresh workflow evidence.
Keep per-run logs in the configured Raven output directory. Record only
new findings here, superseding stale status notes.

- State passed 60 tests and paint passed 10 tests in debug mode.
- The external example passed with unoptimized and optimized code. Its
  readback comparison checks that switching tools leaves playback unchanged
  and changing playback leaves the tool row unchanged.
- The independent external frame test passed in debug and optimized modes
  with Metal API validation and memory tracking. It checks 1x and 2x clipped
  fills and Japanese labels, overlap rejection, post-stage atlas overflow,
  target mismatch, busy updates and close, stale and double retirement.
- Raven accepted the combined Verified.lean proof with an axiom audit of
  182 theorems. The imported Oracle.lean passed its definition audit.
- Lean generated 1,584 keyed cases. Both Odin build modes matched admission,
  box geometry, pixel edges, capture eligibility and activation results.
  Only the input columns are sent to Odin.
- Two mutation controls passed clean and restored checks and detected
  precisely the expected changes at edge step 3 and staleRelease step 4.
- The second external Metal test checks empty and subpixel clips, padding,
  half-opacity fills and glyphs on opaque black at both scales. A hover
  followed by leave before submission reuses the previous fill buffer.
  A retained hover requires one upload and changes the readback.
- The third Metal test compares a reused label with an independent rendering
  of just that row. It covers Japanese, smaller and larger crops, disabled
  labels, changed content and empty intervening rows at both scales.
- The dedicated partial-initialization test checks the three native acquisition
  failures, cleanup counts and successful retries with hooks enabled.
- The verification runner passed 35 failure and evidence controls.
- tests/dependencies.py checks all three compiler closures, negative probes
  and linked external clients. tests/benchmark/main.odin checks actual draws
  for twelve workloads and reports timing samples and allocation deltas.
  The repeated A workload exercises adjacent label reuse. Distinct labels
  do not share shaped lines. These timings exclude native allocation counts.

Keep the Quint, replay and independent native reference stages open until
their required evidence is available. Run the full gate with fresh logs.
