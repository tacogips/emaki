# Drawing input test record

Package `drawing_input`, Odin dev-2026-12, 64-bit macOS.

## Status

Round 1: all 37 tests (32 in `input_test.odin`, 5 in `differential_test.odin`)
passed under `-debug -vet`, `-o:speed -vet` and `-disable-assert` with strict
memory tracking, as recorded in `review.md`.

Round 2 added four tests to `input_test.odin` (below) and tightened
`differential_test.odin`; they were **not compiled or run** because the shell
refused every `odin` command in that turn. Expected total once they compile:
41 tests. Run the commands at the end and read the totals from the log.

| Round 2 test | Case from design.md |
| --- | --- |
| `select_hits_restored_zero_id_text_empty_path_and_ellipse_corner` | `tools_run`: restored overlap, top ID 0, Text, empty Freehand, inclusive Ellipse corner, miss clears, no token |
| `nonopaque_style_preview_fill_and_stroke_alpha` | `toolbar_run`: initial alpha 0.5, preview alpha 0.85, committed fill 0.18, committed stroke keeps 0.5 |
| `middle_before_left_then_left_resumes_after_middle_release` | `capture_run`: opposite acquisition order, ignored left move during pan, resume after middle up (also `order_run` in Quint) |
| `cancel_after_allocation_failure_with_allocations_disabled` | native memory: Cancel after a failed growth succeeds with every allocation failing, old token stale, fresh gesture works |

`differential_test.odin`: the allocation sweep now asserts that at least three
runs injected a failure (the review measured n = 1, 2, 3), the unused `tok_idx`
and `failed` discards are gone, and the oracle's Pen buffer now fails loudly
(`ensure`) instead of truncating.

## Added in this task: `differential_test.odin`

It reuses only the `Rig`, `Snap`, `same`, `Fail_Alloc` and helper procedures
of `input_test.odin` (same package). It was desk-checked only.

| Test | What it checks |
| --- | --- |
| `differential_against_naive_rust_oracle` | Eight fixed seeds, up to 400 random commands each (tool, down, live and stale moves and ups, undo, redo, cancel, focus loss, editability). A separate naive oracle in the test file (fixed arrays, no reuse of production code) gives expected events, added ID, left token, Pen path, ordered shape list (kind and points), stack depths and next ID after every command. Common domain: bounds at origin, zoom 1, pan 0, integer points, no Select. |
| `boundary_nonfinite_positions_per_axis_keep_gesture_retryable` | NaN and ±inf on each axis for Move, Up and middle Down give `.Invalid_Data`, no events, no ID, an unchanged snapshot. The original release then commits once and a repeated release is silent. |
| `boundary_degenerate_and_overflowing_bounds_are_rejected` | Zero, negative, NaN, infinite and overflowing sizes or origins, and a far edge that rounds to the origin. Each leaves the state unchanged. Clearing bounds is silent. |
| `boundary_conversion_matches_independent_formula` | Camera pan (3, −5), zoom 2, origin (100, 50). Compares `world` with `local / zoom + pan` written separately, including the fractional (112.5, 42) → (9.25, −9) fixture and points outside the bounds. |
| `allocation_sweep_over_whole_pen_gesture` | One failing allocator for controller and document. For n = 1..40, fail the n-th allocation during Down, 20 moves and Up over an existing redo branch. A failed command must return `.Out_Of_Memory`, no events and an identical snapshot. The identical command is then retried. Final result: one shape of 22 points, undo depth 1, redo depth 0. |

## Existing coverage (`input_test.odin`, not re-run)

The nine Rust regressions, capture and permission safety, token exhaustion,
numeric guards, targeted allocation failures, drawing-internal allocation
failures and the 100,000-move linear-storage test. See `implementation.md`.

## Known limits of the new tests

* The oracle shares the same author's reading of the design, so it is
  independent of the code but not of the interpretation. The coordinator's
  oracle against the Rust binary remains the real differential.
* The differential avoids Select, middle capture, bounds changes and zoom, which
  `input_test.odin` and the Quint runs cover.
* The sweep counts allocations from a point after setup. It does not prove each
  allocation site was reached; it relies on the 40-step range spanning the Pen
  growth at point 9 and the document clone and list growth during Up.
* A failed Move in the sweep is retried with the allocator healthy, so retry
  with the allocator still failing is covered only by `input_test.odin`.
* Compile errors are likely in the first run (union switches, compound
  literals in `for` headers, `#partial switch &v`). Repair them in scope.

## Exact commands to run (foreground, from the repository root)

```sh
mkdir -p .raven
odin test odin/drawing_input -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-debug
odin test odin/drawing_input -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-speed
```

Run only the new tests with
`-define:ODIN_TEST_NAMES=drawing_input.differential_against_naive_rust_oracle,drawing_input.allocation_sweep_over_whole_pen_gesture,drawing_input.boundary_nonfinite_positions_per_axis_keep_gesture_retryable,drawing_input.boundary_degenerate_and_overflowing_bounds_are_rejected,drawing_input.boundary_conversion_matches_independent_formula`.
The Lean, Quint and replay commands are listed in `implementation.md` and
`design.md`. Capture full output, seed and exit status under `.raven`; an
incomplete log is not a pass.
