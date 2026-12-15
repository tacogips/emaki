# odin/strip implementation notes

Package `emaki_strip`: headless carousel strip reducer and integer geometry for
Odin dev-2026-12 (macOS). Design contract: [design.md](design.md). Nothing in
this package touches Gekko, GPUI, Metal, windows, gestures, timers or files.
Imports are `base:runtime` and `core:mem` only.

| File | Purpose |
| --- | --- |
| `strip.odin` | Types, lifecycle, queries, storage helpers, reducer `apply` |
| `geometry.odin` | Saturating geometry, camera target, cursors, overview helpers |
| `*_test.odin` | Unit, allocation-failure and differential tests (in-package) |
| `proofs/Strip.lean` | Lean proofs of the mathematical functions |
| `strip.qnt` | Quint model: `safe` invariant, runs named `*Test` |
| `replay/` | `package main` ITF replay through the public API, plus its tests |
| `tests/*.itf.json` | Hand-reduced good trace and a retained altered-expectation trace |

## Public API

All indexes are zero-based. IDs, widths, gap, minimum, viewport, coordinates and
absolute indexes are `u64`; ratio terms and zoom are `u32`; steps are `i64`.

* Lifecycle: `init(&s, Config{min_width, gap, center}, allocator) -> Status`,
  `release(&s)`. `init` allocates nothing and rejects (without acquiring
  ownership) a live slot (`Invalid_State`), zero `min_width`, unknown center mode,
  nil allocator, or an allocator whose reported features lack `Free`
  (`Invalid_Input`). A live slot records itself in `owner`; a shallow copy fails
  that check and is rejected by every procedure, and `release` on a copy only
  clears the copy. `release` is safe on nil, zero, released and failed-init slots.
* Reducer: `apply(&s, Command, viewport) -> Result{status, count, events[5]}`.
  Build commands with `cmd_*`. Events are inline values; only `events[:count]`
  matter (`result_events`). Non-`Ok` statuses (`Invalid_State`, `Invalid_Input`,
  `Duplicate_Pane`, `Capacity_Overflow`, `Out_Of_Memory`) leave the strip, all
  backing addresses and all cursors untouched and report zero events.
* Queries (no allocation): `snapshot`, `column_at`, `pane_at`, `find_pane`,
  `focused_bounds`. Missing data is explicit (`ok == false`).
* Geometry: `resolve_width`, `column_width`, `strip_width`, `col_left`,
  `col_right`, `column_bounds`, `target_camera_x`.
* Traversal: `scan_columns` (every column, with running coordinates) and
  `visible_columns(s, viewport, start, end)` (nonempty intersections with
  `[start,end)`, requires `start < end`). `cursor_next` yields
  `Column_Span{index, left, right, width}`; one prefix, one width resolution per
  visited column (`cursor.resolved`), O(1) space. A cursor expires at the next
  successful `apply` or `release` (the strip's `epoch` changes) and then reports
  exhaustion.
* Overview helpers (the position itself is consumer state):
  `overview_extent`, `overview_clamp_position`, `overview_initial_position`,
  `overview_range`. Exit with `ToggleOverview` then `FocusColumn(clicked)`.

Event order is fixed: `Layout_Changed`, `Focus_Changed`, `Camera_Target`,
`Mode_Changed`, `Pane_Removed`, each at most once, derived from the committed
difference (stored values, not effective pixels).

## Intentional differences from the Rust reference and archived Lean

1. `InsertColumnAfter` of an existing ID is `Duplicate_Pane` (Rust inserts a
   second copy). `OpenAdjacent` is the reuse path.
2. Consuming from a donor stack keeps the donor's surviving active pane
   (`[B,C,D]`, C active, consume B leaves C active; Rust/Lean clamp the old
   index and select D). Same "successor, then predecessor" rule for closes and
   focus repair.
3. Closing the last pane and any command on an empty strip reset the camera to
   zero (Rust left a stale camera).
4. All coordinates saturate at `u64` max; ratio widths use an exact `u128`
   product and saturate after the division; cross-product preset recognition is
   widened (no `u64`/`usize` overflow); signed steps use `i128`, never negation.
5. `visible_columns` rejects empty/reversed intervals and never reports a
   collapsed `[x,x)` span, including a saturated tail at `[MAX,MAX)`.
6. Rejected commands skip the camera and event phases entirely.
7. Camera targeting never wraps: `camera + viewport` saturates.

Unchanged on purpose: trailing gap is part of `strip_width`; empty strip
preserves center mode, mode, gap and minimum; `ConsumeRight` keeps destination
width and maximize; `ExpelActive` gives the new column the source's stored width
and clears maximize; `SetCameraX` and `ToggleOverview` do not retarget.

## Ownership and allocation

Storage is a contiguous `[]Stack` outer buffer (capacity = slice length, live
count `ncols`), each `Stack` owning one `[]u64` ID buffer. Growth is
geometric (min 4), checked against `limit_columns`/`limit_stack`
(native maxima, lowered by tests) before allocating.

Transactions: fresh insert, absent `OpenAdjacent` and expel stage the singleton
ID buffer and, when full, a larger outer buffer (`stage_insert`), then edit and
`commit_insert`, which cannot fail. Consume stages destination growth before
touching the donor. On failure only staged blocks are freed; live pointers,
capacities and values are untouched. Closes, shrinks, swaps, focus and mode
commands never call the allocator. Reads, cursors and events never allocate.

## Verification

Run `mise run test:strip` from the checkout root. It includes the archived
Rust comparison and the Raven gates. The coordinator matched 4,480 Rust
transitions at both optimization levels. All six named scenarios and 100
seeded traces replayed through the public Odin API with no tracked leaks
or bad frees. The Lean audit checked 102 theorems. These results cover
the headless reducer and geometry. Pointer handling and rendering have
separate integration tests to pass.

## Coverage split

* Odin tests: all 14 commands (table over three center modes, empty and
  singleton strips), exact event sequences, duplicates/OpenAdjacent, extreme i64
  and u64 inputs, preset cycle, widths/targets/saturation, consumer sequences,
  overview helpers, traversal and resolution counts, allocator traffic, failure
  injection per allocation ordinal (pre/post state, backing addresses,
  outstanding blocks, cursor continuation, retry), capacity overflow, release
  after partial failure, retained results, invalid input; plus a 420-sequence
  differential test against an independent `u128` model.
* Lean (`proofs/Strip.lean`): saturated prefix monotonicity/separation/plateau,
  ratio floor bounds and `u128` fit, fitting-target containment for every mode,
  clamped signed shifts including i64 extremes, active/focus repair, and scan
  membership equals nonempty intersection. Mathematical functions only; native
  memory and source correspondence are not proved.
* Quint: all 14 actions over bounded values and changing viewports; `safe`;
  runs `duplicateTest`, `donorTest`, `closeLastTest`, `overviewTest`,
  `resizeTest`, `eventsTest`. Full-width arithmetic and allocator injection stay
  native.
* Replay: fresh strip per trace, inputs only from `op`, `inp` and the init
  configuration; status, events, state and geometry are read back through the
  public API. Retained altered trace must fail with a `st.cam` diff.
