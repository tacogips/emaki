# Widget verification

The runner reports missing Lean output, missing vector outputs and its Lean
dependency, and a missing mutation witness explicitly even when their commands
exit zero. The successful-command stand-in control exercises these failures
through the actual runner and confirms that no manifest is written.

The coordinator ran the following focused checks on the Metal host.
Reproduce them on the current checkout for fresh workflow evidence.
Keep per-run logs in the configured Raven output directory. Record only
new findings here, superseding stale status notes.

- State passed 60 tests and paint passed 9 tests in debug mode.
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
- The verification runner passed 34 failure and evidence controls.

The complete workflow remains open. Run check.py with an empty evidence
directory under Raven and inspect the per-stage command logs. Keep missing
Quint, replay, dependency, GPU and benchmark evidence explicit.
