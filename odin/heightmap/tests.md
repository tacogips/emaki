# Heightmap verification

Run `mise run test:heightmap` from Emaki with submodules initialized.
The coordinator verified the following checks on Odin dev-2026-12.

- All 23 Odin tests passed with memory tracking. They include a dense integer reference, multi-entry comparisons and floating-point edge cases.
- Raven audited the natural-number model in `proofs/Heightmap.lean`. The proof covers the model, including inverse lookup and visible-range bounds. It does not establish equivalence for binary32 arithmetic.
- The separate executable in `tests/heightmap_oracle` recreates the Rust xorshift64 sequence. All seven outputs on each of 220 rows matched the executed Lean model. Generated inputs and comparison files are in `.raven/heightmap-oracle`.

The Rust source for the sequence is `crates/emaki-core/tests/lean_oracle/history_heightmap.rs` at the migration baseline.

## Regression coverage

- `test_no_dead_capacity`: exact capacity after batch setters, shrink and clear.
- `test_duplicate_summation_order`: non-associative f32 duplicates (2^24 + 1 + 1)
  and mixed rejected text heights, last valid wins.
- `test_reinit_after_destroy_and_clone_reuse`: clone and init after destroy under
  a tracking allocator (leaks and bad frees must be zero).
- `test_nonfinite_and_signed_zero_queries`: `-0`, `-Inf`, NaN and `+Inf` scroll and
  viewport inputs for `line_at_height`, `clamp_scroll`, `max_scroll`, `visible_range`.
- `test_non_dyadic_and_extrapolation`: H = 18.3 and lines past the end.
- `test_shrink_without_drops_bumps_revision`: shrinking with no dropped entry.
- `test_epsilon_neighbors_below`: `1 - EPSILON` ignored, `1 - 1.5 * EPSILON` accepted.

- `test_opposite_infinite_height_terms` verifies that finite inputs can overflow
  in opposite directions, yielding a NaN total and zero scroll limit.
- `tests/heightmap_guards` checks zero and NaN line heights, reinitialization,
  self-clone and live clone destinations in isolated processes with assertions disabled.

## Local evidence

The following checks exited with status 0. Logs are generated locally.

| Check | Log |
| --- | --- |
| Odin package check with vet | `.raven/height-vet.log` |
| Optimized tests | `.raven/height-speed.log` |
| Tests with assertions disabled | `.raven/height-noassert.log` |
| Default tests, guards, Raven audit and Lean comparison | `.raven/emaki-integrated.log` |
