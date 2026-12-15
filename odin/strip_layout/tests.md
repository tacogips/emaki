# odin/strip_layout tests and verification

## Status

| Check | Status |
| --- | --- |
| Round 1 matrix (deps, `odin check -vet`, 35 consumer tests at `-o:none` and `-o:speed`, Lean 61 theorems, Quint check and 8 named runs, 8 ITF replays, 100 Raven traces, replay unit tests) | Passed before round 2: `.raven/co-layout-verify2.log` (coordinator run) |
| Round 2 | `mise run test:strip-layout` passed, exit 0, local log `.raven/co-layout-r2b.log`. Both modes passed 45 native tests. The driver passed six tests, eight named replays and 100 generated replays. |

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
mise run test:strip-layout
```

`mise run test:strip-layout` also runs the Lean, Quint and ITF replay steps
(`parity:strip-layout`, `verify:strip-layout`). Do not edit `mise.toml` here.

## Coverage

Consumer tests (`consumer/consumer_test.odin`, public API only): weighted stacks
(table, independent freeze solver, nonfinite), drag dividers (including through
the view), join and consume, keyed transitions with interruption, camera spring
(stepping, retargeting, exactness above 2^53), overview geometry, exit, wheel
and scroll, tiers and tier changes, snap, positions, capacity short-by-one,
poisoned outputs, allocation counting, and allocation-failure injection.

New in round 2: `test_camera_nil_zero_dt_and_position_limit`,
`test_interpolate_rect_never_leaves_its_endpoints`,
`test_wheel_axis_rejects_invalid_mode_tag`,
`test_overview_scroll_saturates_on_overflowing_delta`,
`test_exit_keeps_nonzero_fraction_when_not_clamped`, `test_frame_snap_choice`,
`test_layout_forget_prevents_reuse_inheriting_history`,
`test_writable_overlap_is_rejected_before_any_write`,
`test_layout_copy_is_not_freed_twice`,
`test_view_drag_divider_reports_missing_column`.

Expected values were derived by hand from the contracts (for example the
`3 << 97` midpoint and the 833 exit start); a failure may be a wrong
expectation, so check the arithmetic before changing production code.

Note on exit saturation: `p + D <= S - (E - D) < S <= MAX_COORD`, so the
`MAX_COORD` saturation branch of `overview_exit` cannot be reached from a
reducer-built limit and has no test; it remains as a guard.

## Still uncovered (review finding 2, not done in round 2)

* Multi-pane donor consume with `active_pane != 0`; expel/swap weight identity;
  mode switch during a running transition; header and divider geometry during
  reorder and overview; odd `D`, trailing gap and `V = MAX_COORD` in overview
  and exit; gap-only interval and saturated spans in tiers; `frame` display
  near `2^53` and `MAX_COORD`; released `Strip` handles; large-scale linear
  cost tests.
* Quint/replay do not model `frame`, keyed `transition_set`, interruption
  continuity or `tier_changes`; they remain kernel-only (coordinator sign-off
  needed, see implementation.md).
* `proofs/Layout.lean`: no general first-minimum `scan_first` theorem and no
  multi-pane unclamped-group floor lemma.
