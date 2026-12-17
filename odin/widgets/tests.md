# Widget verification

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
  182 theorems. This is evidence for the model, not a production replay.

Some isolated agent processes report no Metal device. Run the native checks
in the Riela verification node on the host as in paint/README.md. A missing
device must still fail the native stage. Continue independent proof, model,
oracle and replay work when a focused agent process lacks GPU access.

The complete workflow gate has not passed. Keep missing stages explicit
until their checks run successfully. See design.md for the full matrix,
including allocation, mutations, benchmark and replay requirements.
