# Document-surface lasso: tests

## Verification

The coordinator ran `mise run test:lasso`. Both builds passed 44 core
and 12 layout tests, and matched Rust on 8,192 polygons and 4,520 UTF-8
ranges. The final-tick allocation sweep tracks both the adapter and
controller, including retained pending points. Two replay tests checked
success and detection of corrupted state. Raven audited 138 theorem
declarations. Quint passed ten fixed runs, 100 generated replays and
1,000 simulations.

Round 2 additions:

| Test | Covers |
| --- | --- |
| `layout: tick_budget_through_the_adapter` | tick 1 emit, tick 2 emit, two unavailable ticks then one `Stale_Layout` then silence, missing block spends the budget, emit once |
| `layout: tick_hard_errors_and_oom_keep_the_budget` | OOM at every allocation index of the final tick, invalid UTF-8 as a hard error, budget unchanged, clean retry, zero live bytes |
| `layout: obsolete_and_duplicate_inputs_allocate_nothing` | Idle and stale-token tick/publish, duplicate release; fail-at-1 allocator sees zero allocations |
| `layout: unready_sources_are_not_converted` | crossed revisions, absent frame, absent snapshot and short polygon never allocate; a coherent pair still does |
| `layout: corrupt_target_kind_is_invalid_data` | out-of-range `Segment_Kind` is `.Invalid_Data`, nothing leaked |
| `extraction_matches_reference_hits` (extended) | distinct text block ids and their first-hit order against an independent reference |
| `corrupt_kind_is_invalid_data_atomically` | hit target with a corrupt kind fails atomically; the same value on a non-hit target is never read |
| `long_adversarial_scans_are_linear_and_terminate` (extended) | `expand_sentence` and `overlaps` perform zero allocations, malformed input included |
| `failed_replacement_of_pending_is_atomic` | OOM and token exhaustion on replacing a Pending stroke: no `Stale_Layout` event, stroke intact, tick count kept, still emits once |
| `selection_outlives_controller_and_inputs` | controller destroyed and source text overwritten and freed before the emitted Selection is read, then destroyed idempotently |

## Existing coverage (written with the implementation)

| File | Covers |
| --- | --- |
| `geometry_test.odin` | Rust cases, short polygons, exhaustive signed grid against inclusive interval intersection, touch cases, closing edge, bow tie, reversed raw boxes, odd negative centers, i32 range, mutation witnesses |
| `sentence_test.odin` | Rust cases, EOF and empty input, whitespace preservation, malformed UTF-8, all byte pairs against a boundary-list reference, long adversarial linear scans |
| `extract_test.odin` | Interleaved blocks 9,2,9, media order and duplicates, crop, reversed and nested spans, empty groups, no-hit, atomic failure, every allocation index, input mutation after success, huge offsets |
| `controller_test.odin` | Immediate emit, no frame, revision 0, tick budget, publish not spending a tick, mismatch for every read, missing block then changed ranges, Escape and replacement per phase, invalid polygons, token exhaustion, allocation sweeps, hard errors keeping Pending, destroy of a live controller |
| `layout/adapter_test.odin` | Real `snapshot_to_targets` output: conversion fidelity, underflow saturation, arbitrary ids, invalid line, controller across revisions, wrapped Japanese rows, missing and invalid blocks, allocation sweeps |
| `replay/replay_test.odin` | A passing ITF trace and an altered-selection trace that must fail comparison |

## Added in this pass: `differential_test.odin`

Independent of production code: the reference clips each polygon edge against
the box with exact Liang-Barsky fractions (i64), tests boundary membership by
clipping against a point box and counts even-odd crossings by
cross-multiplication. It shares no code with `geometry.odin`.

* `random_shapes_match_independent_clipping_reference`: 6000 seeded random
  polygons (3 to 6 samples, coordinates in [-5,5], self-intersection and
  duplicates allowed) against random ordered boxes. Each case is re-run through
  `overlaps` under six exact transforms (identity, shifts of +/-2e9, scale
  4e8, scale 4e8 with a shift, mirrored scale -4e8). The answer must not
  change, so a narrowed difference or product (i32/i64 wrap) fails. Also
  asserts the generator yields both outcomes in volume.
* `limit_corner_polygons_touch_exactly`: the triangle on the extreme i32
  corners; points on, one step off and beyond the long diagonal; a box
  spanning the whole i32 range; collinear touch at a last sample.
* `extraction_matches_reference_hits`: 600 random target soups through
  `extract`; hit membership, order, media ids, crop and text presence must
  match the reference (round 2 added distinct text ids in first-hit order).

`-strict-style` is not used for `odin/lasso/layout`: it fails in the
pre-existing upstream packages `odin/justify/pretty.odin` and
`vendor/gekko/text/line.odin`, not in lasso. `mise.toml` runs layout without it.

Fixed seeds make failures reproducible. To minimize a failure, print the case
index and shape, then copy it into `geometry_test.odin` as a fixed case.

## Commands to run

From the repository root (the coordinator owns the full suite and
`tests/lasso_oracle`):

```
odin test odin/lasso -vet -strict-style -define:ODIN_TEST_THREADS=1
odin test odin/lasso/layout -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/lasso-layout-test
odin test odin/lasso/replay -vet -vet-packages:main -out:.raven/lasso-replay-test
odin test odin/lasso -o:speed -vet -strict-style
.raven/raven lean prove odin/lasso/proofs/Lasso.lean
.raven/raven quint check odin/lasso/session.qnt
```

Then `quint test odin/lasso/session.qnt --match '_run$' --out-itf ...` into
`.raven`, replay the traces through `odin/lasso/replay`, and run
`.agents/skills/odin-package-design/scripts/deps.py` for the boundary checks
(parent and replay must not reach `rich_layout`; layout must). Use `mise run
test` for the full task. Exact flags may differ from `mise.toml`; prefer the
task definitions there.

## Limitations

* The differential reference covers overlap geometry and extraction hits, not
  sentence text; sentence behavior relies on the existing byte-pair sweep.
* Variant shifts keep every coordinate inside i32, so the test does not itself
  reach `D` = 2^32-1 differences between samples. `limit_corner_polygons_touch_exactly`
  and `full_i32_range_does_not_wrap` do.

## Lean oracle row mapping

`lean_family_test.odin` runs all 28 boundary pairs of the Rust text used by the lasso family of `crates/emaki-core/tests/lean_oracle/stream_lasso.rs` against hand derived scalar spans. The predicate injection of `filter_hits_with` has no Odin counterpart. Nothing in this section was run when it was written.
