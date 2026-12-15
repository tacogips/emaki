# strip_window test report

## Coordinator verification on macOS

- `MTL_DEBUG_LAYER=1 mise run test:strip-window` passed 35 tests in both default and optimized builds, including 1x and 2x GPU readback.
- `mise run verify:strip-window` passed 9 driver tests, 11 named traces and 100 generated traces with no leaks or invalid frees. The Lean audit checked 155 theorems. Quint found no violation in 1,000 samples of up to 60 steps with seed 12345.
- `mise run smoke:strip-window` passed 14 checks on a real Metal window with editor and drawing panes. The run completed all 35 submissions with no abandoned work or live slots. Frame counts vary with timing.

The replay uses pixel-only changes for descriptor suspension. The separate
`logical_resume_invalidates_geometry_and_requests_a_frame` test checks logical
bounds changes, which also invalidate measured content. These checks cover
the host and lifecycle. The controller has a separate review and verification suite.


Every check the previous step marked "unchecked" is still unchecked: `proofs/Window.lean`,
`window.qnt`, the replay tests, `gpu_test.odin` pixel probes and the `--smoke` run.

## What was added: `independent_test.odin`

All tests are headless and use the fakes from `testsupport_test.odin`. No AppKit, no device.

| Test | Kind | Evidence |
| --- | --- | --- |
| `lifecycle_differential_against_shadow_ledger` | differential | 300 seeds × 80 steps of random `lc_*` operations. A shadow ledger kept only from return values and before/after copies checks created/released, ack, monotone demand and incarnation counter, fresh incarnation above all earlier ones, exact abandon counts, idempotent reconcile, stale and duplicate completion leaving the state byte-identical, no return to Live, and `lc_invariants` after every step. |
| `closed_lifecycle_refuses_every_admission` | boundary | After close nothing is admitted and state is unchanged. The frame in flight still retires, then drain and teardown succeed once. |
| `lifecycle_counters_fail_without_wrapping` | boundary | `demand`, `gen`, `dsc` and `next_inc` at `max(u64)` fail the host without wrapping. Zero epoch is refused. |
| `lifecycle_rejects_out_of_range_and_stale_stamps` | boundary | Encode without or after a stale stamp, out-of-range slot indexes, cancel without retry fails the host. |
| `suspended_drawing_waits_for_a_valid_resize` | boundary | Zero extent requests no paint. The first valid size requests exactly once. |
| `text_cache_keys_hits_and_pins` | boundary | Key components (text, size, color, per-axis scale) each give a distinct entry. A hit returns the same stable address. Over-unpin and bad slots are ignored. Japanese text is used. |
| `text_cache_pinned_entries_are_never_evicted` | boundary | Pinned entries return `Busy` and the rejected sprite is destroyed at once. Eviction is LRU among unpinned entries. |
| `text_cache_byte_limits_and_backend_failure` | boundary | Hard limit gives `Limit`, the byte budget gives `Busy`, backend refusal gives `Failed`, invalid slot is refused. Byte totals stay exact. |
| `text_cache_init_rejects_bad_configuration` | boundary | Bad limits and missing procedures are refused. Reinit of a live cache is refused. Destroy twice is harmless. |
| `text_cache_allocation_failure_leaks_nothing` | allocation | The n-th allocation after construction fails for n = 0..11. Every failure returns `Allocation` with no entry, zero bytes, zero pins and `made == destroyed`. |
| `warm_cache_and_pins_across_two_slots` | integration | A warm frame shapes nothing. Two frames in flight pin independently and release in either order. A scale change is a new key. Obligations balance. |
| `destroy_releases_every_child_and_sprite_exactly_once` | integration | Every child is destroyed once, every sprite is destroyed, a second teardown and a late completion do nothing. |
| `many_idle_ticks_with_resize_and_blur_request_no_extra_paint` | integration | Blur and refocus coalesce to at most one display request. 5000 ticks and timers add none. |

Existing `host_test.odin`, `accounting_test.odin`, `gpu_test.odin` and `replay/replay_test.odin`
were read but not changed.

## Assumptions to confirm on first run

* The two integration tests that count cache hits and misses assume that `canvas_text` and
  the compose headers go through `tc_get` in `host_begin_attempt` (seen in `canvas.odin:147`)
  and that `host_complete` unpins (seen in `compose.odin:183`). A failure in
  `warm_cache_and_pins_across_two_slots` is more likely a wrong assumption about metric
  handling in `host_resize` than a production bug.
* `destroy_releases_every_child_and_sprite_exactly_once` assumes `host_destroy` destroys the
  text cache so that `made == destroyed`.
* If `lc_invariants` fails in the differential test, read the printed seed, step and op first.
  The driver only issues operations through the public `lc_*` procedures and never leaves a
  slot `Reserved`, so a failure points at the lifecycle or at an invariant that is too strict.
* The pre-existing note from the previous step still applies: `host_test.odin` uses `Host` and
  `Counters` field names written from memory, and `gpu_test.odin` assumes 320-point columns,
  an 8-point gap and a 24-point header.

## Not covered

* GPU pixels, native hooks, Metal validation and the `--smoke` run need a graphical Mac and
  belong to the coordinator.
* Lean and Quint are not re-run. The lifecycle differential test is the independent check on
  `lc_*` that does not depend on `window.qnt`.
* Allocation failure is injected only in the text cache. Host initialization already has
  `init_unwinds_at_every_allocation`.
* No fuzzing of the strip controller itself, which has its own package tests.

## Commands to run (repository root)

Focused, in order. Record the exit status and the full log path of each.

```sh
mkdir -p .raven/strip-window-tests
mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window \
  -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  -out:.raven/strip-window-tests/none 2>&1 | tee .raven/strip-window-tests/none.log
mise exec -- odin test odin/strip_window -vet -vet-packages:emaki_strip_window \
  -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true \
  -out:.raven/strip-window-tests/speed 2>&1 | tee .raven/strip-window-tests/speed.log
# One test while fixing: add -define:ODIN_TEST_NAMES=emaki_strip_window.lifecycle_differential_against_shadow_ledger
```

The full handoff block, with the run-name correction from `implementation.md`, is in
`design.md` under "Coordinator verification handoff".
