# odin/strip_layout tests and verification

## Status

| Check | Status |
| --- | --- |
| Round 1 matrix | Passed: `.raven/co-layout-verify2.log` (coordinator run) |
| Round 2 | `mise run test:strip-layout` passed, exit 0: `.raven/co-layout-r2b.log`. 45 consumer tests in both modes, parity, 61 Lean theorems, Quint, replay. Reviewer recheck: `review-r2.md` (all automated checks passed; its findings are what round 3 addresses). |
| Coordinator additions after the round 2 review | `H = 164` drag boundary, overflow tests, temp-allocator guard in the Rust parity harness. Preserved. |
| Round 3 | **Partly verified, not complete.** Neither the implementer nor the tester could run `odin`, `mise`, `raven` or `quint` (approval refused), so nothing was re-run by them. Evidence is the finished coordinator log `.raven/co-layout-r3.log` (`Finished in 329.07s`, no failure lines, but no exit code recorded). Parity matched 512 stacks and 3072 spring ticks. The Quint typecheck and all 11 named runs passed, including `keyedTest`, `interruptTest` and `tierChangeTest`. The replay driver's 6 tests passed. 11 ITF and 100 Raven traces replayed with `leaks=0 bad_frees=0`. The 1000 x 60 Quint run found no violation. **55 consumer tests passed in both the `-o:none` and `-o:speed` passes** (45 earlier + 10 new). **Not verified:** that log's Lean step reports `61 theorems`, so it ran before `Layout.lean` was extended (last modified after the Lean step). The new theorems (`scan_ge`, `scan_first_later`, `grow`, `group_floor`, `group_share`) have not been checked by anyone. Round 3 is complete only when a fresh `mise run test:strip-layout` log exits 0 and reports more than 61 theorems. |

## Commands (repository root, foreground, keep each log)

```sh
d=$(mktemp -d .raven/strip-layout.XXXXXXXX)
p=odin/strip_layout
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" "$p" --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture
mise exec -- python "$deps" "$p/consumer" --require "$p" --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture
mise exec -- odin check "$p" -no-entry-point -vet
mise exec -- odin test "$p/consumer" -vet -o:none  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/consumer-none"
mise exec -- odin test "$p/consumer" -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/consumer-speed"
mise exec -- odin test "$p/replay" -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
mise exec -- .raven/raven lean prove "$p/proofs/Layout.lean"
mise run test:strip-layout
```

`mise run test:strip-layout` also runs `parity:strip-layout` and
`verify:strip-layout` (Lean, Quint check, all `*Test` runs with ITF export, the
replay of every exported trace, rejection of `tests/altered-divider.itf.json`,
100 seeded Raven traces and a 1000 x 60 Quint run). Its existence check still
lists only the original eight run names; the three new runs are replayed through
the `*Test.itf.json` glob. `mise.toml` is not edited here.

## Coverage

Consumer tests (`consumer/consumer_test.odin`, `consumer/round3_test.odin`,
public API only): weighted stacks (table, independent freeze solver,
nonfinite, `H = 164`, huge pair weights), drag dividers (also through the view),
join and consume, keyed transitions with interruption, camera spring (stepping,
retargeting, exactness above 2^53), overview geometry, exit, wheel and scroll,
tiers and tier changes, snap, positions, capacity short-by-one, poisoned
outputs, allocation counting, and allocation-failure injection.

Round 3 additions:

| Test | Covers |
| --- | --- |
| `test_transition_set_accepts_any_order_with_scratch` | shuffled sides, one-sided scratch, extreme IDs, duplicates (adjacent and non-adjacent), short scratch, short `out` leaves `out` untouched, nonfinite rect |
| `test_tier_changes_any_order_and_atomic_failure` | same for `tier_changes`, plus invalid tag |
| `test_keyed_kernels_reject_overlapping_writable_slices` | `out` against either input, scratch against input, `out` and itself, for both keyed kernels; aliasing `prev` with `next` stays valid |
| `test_drag_divider_rejects_overlap_on_unchanged_paths` | `n == 1`, `k >= n - 1`, shifted overlaps, empty weights |
| `test_overview_geometry_rejects_overlapping_outputs` | `columns` against `visible`, nothing written |
| `test_close_and_reuse_through_dispatch_forgets_history_and_transition` | `Pane_Removed -> layout_forget`, transition removal loop, ID reuse |
| `test_layout_init_rejects_allocator_without_free` | allocator reporting features without `.Free` |
| `test_snap_target_with_tiny_fraction` | `0 < frac < 2^-54` key normalization and tie rule |
| `test_gap_only_interval_has_no_active_columns` | `gap > 0`, interval inside and straddling the gap |
| `test_frame_display_is_exact_above_2_pow_53` | display x of -1.25 from exact whole-part differences |
| `test_frames_drags_and_interruptions_do_not_allocate` (extended) | counts `context.temp_allocator` as well; also runs both keyed kernels with scratch in the loop |

Quint/Raven (`layout.qnt`, `replay/`): `tset`, `tkeys`, `interrupt`, `tierchg`
ops with named runs `keyedTest`, `interruptTest`, `tierChangeTest`, replayed
through the real package; `replay_test.odin` mutates one expected value per new
op and the status-2 row.

Lean (`proofs/Layout.lean`): `scan_ge`, `scan_first_later`, `floor_grow`,
`grow_floor`, `grow_sum_pos`, `floor_init`, `floor_share`, `group_floor`,
`group_share` on top of the earlier 61 theorems.

Expected values were derived by hand from the contracts; a failure may be a
wrong expectation, so check the arithmetic before changing production code.

Note on exit saturation: `p + D <= S - (E - D) < S <= MAX_COORD`, so the
`MAX_COORD` saturation branch of `overview_exit` cannot be reached from a
reducer-built limit and has no test; it remains as a guard.

## Additional consumer coverage

The coordinator ran the 61 consumer tests under both default and optimized Odin
builds with memory tracking. [identity_test.odin](consumer/identity_test.odin)
checks donor selection when a different pane is active, expel and swap
weight identity, switching to overview during a join, sampled header and
divider geometry, odd exit offsets with a trailing gap, saturated spans,
and shallow copies and released handles at the public layout boundary.
The 1,024-column case exercises the full interval, the last visible column,
the largest overscan radius and a highly skewed stack.

## Remaining limits

The stress test checks results at scale. It does not measure asymptotic
complexity. The Quint model does not cover the overview frame, mode
switches or the reducer. Those cases use consumer and Rust comparison tests.
