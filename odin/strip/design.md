# Headless carousel strip

Design contract for Odin dev-2026-12 on macOS. This document specifies future implementation and acceptance checks. It makes no claim that those checks have run.

## Boundary and evidence

One production package, `odin/strip`, owns ordered columns, pane IDs, selection, integer horizontal geometry and command reduction. Use only Odin core/base facilities. Keep representation and mutation helpers private. A separate `replay/` executable imports the public package and the existing Raven Quint driver. Keep Gekko, GPUI, Metal, windows, timers, gestures, file I/O and trace decoding out of production. The coordinator owns the independent Rust comparison, task integration and full suite.

Reviewed against the archived sources under `.raven/strip-reference` and the repository package contract in `ODIN-PACKAGES.md`.

* `crates/emaki-core/src/strip.rs`, its inline tests and `strip/{geometry,command_tests}.rs` define the command table, event comparisons, preset cycle, camera modes and half-open edges. Preserve the trailing gap in strip width. Both manual pan and overview use that extent.
* `proofs/Emaki/CarouselStrip.lean` supplies natural-number geometry, structural well-formedness and recenter lemmas. Its unrestricted insertion, strict prefix growth and unbounded sums need stronger preconditions or revised conclusions here. It does not specify event order or allocator behavior.
* In `crates/emaki-gpui/src/kit/carousel_strip/`, `view.rs` keys entries and weights by ID, highlights the active pane, uses the first right pane for join weight, advances layout epoch on any event and separately marks layout on LayoutChanged. The host must publish associated registry and weight edits only after success. It owns pane resources and ID generation. `input.rs` maps actions to commands. `view/pan.rs` commits manual camera positions separately from focus snapping.
* `tiers.rs` needs ordered intersections at the visual camera. `overview.rs` resolves widths at the normal viewport and changes the queried interval. `stack.rs` owns vertical weights and transitions. Leave tier policy, snapping, floating transforms, animation and overview pan position with consumers. Supply coordinates during traversal so consumers can avoid repeated prefix queries.

## Public contract and reviewed invariants

Proposed names describe the API surface. All indexes are zero-based. Use a tagged command and tagged event payloads. Pane IDs, fixed widths, gap, minimum, viewport, coordinates and absolute focus requests are u64. Ratio terms and zoom inputs are u32. Steps are i64. Use checked conversion to native indexes only after range checks.

* `init(&state, config, allocator) -> Status` accepts a zero or released slot, a live allocator supporting free, positive minimum, gap and initial center mode (default Never). Reject invalid configuration without acquiring ownership. Start empty, Normal, with focus index and camera zero. A live slot has one serialized owner. Never shallow-copy it or initialize over live storage.
* `apply(&state, command, viewport) -> Result` takes value inputs. Result contains status and an inline array of five events with count. Only the counted prefix is meaningful. No event borrows storage. Results survive later edits and release. Distinguish success including no change, invalid state/input, duplicate pane, capacity overflow and allocation failure. Reject invalid tags before mutation.
* `snapshot` returns scalar configuration, mode, camera, column count and focus including optional pane. `column_at` returns stored width, maximize bit, active index and pane count. `pane_at` and `find_pane` return ID and location respectively. Use explicit presence for missing data, including bad indexes. ID zero and maximum u64 are valid. Expose no mutable backing arrays. Geometry procedures below use the same read-only state. Invalid or released handles report failure.
* `release(&state)` frees all owned storage using the original allocator and clears the slot. Safe on zero, failed initialization and repeated release. The allocator outlives the state. No cleanup is required for scalar observations or results. Borrowed traversal cursors expire at the next successful apply or release.
* Every live column has at least one pane and an in-range active index. Every ID occurs once globally. A nonempty strip focuses an existing column and exactly its active pane. Empty means focus index zero, absent pane and camera zero. Mode is Normal or Overview with zoom in [20,100]. Emptying preserves center mode, strip mode, gap and minimum.
* Only fresh insertion adds an ID. Only successful close removes one. Moves conserve IDs and preserve relative order of unaffected panes. Removing position j from a surviving stack with active a leaves `min(a - int(j < a), new_count - 1)`. This preserves any surviving active identity and otherwise picks the successor, then predecessor. Apply the same rule to focused column removal. These rules establish bounds by construction, including deletion of the last element via the separate empty case.

## Reduction

Apply the local effect below, then the camera rule, then derive events from the committed difference. Missing targets and blocked edges are successful local no-ops. They still participate in recentering. Rejected commands skip all three phases.

| Command | Local effect |
| --- | --- |
| InsertColumnAfter(p,w) | Reject any existing p. Insert a fresh unmaximized singleton with width w immediately after focus, or at zero when empty. Focus it. |
| ClosePane(p) | Remove p wherever found, repair that stack or remove its empty column and repair focus. A missing ID removes nothing. |
| FocusStep(d) | Clamp the mathematical sum of focus and d to the column range. |
| FocusColumn(i) | Clamp i to the final column. Preserve each stack's active index. |
| FocusPaneStep(d) | Clamp the active index plus d within the focused stack. |
| SwapColumns(right) | Exchange the focused column with its immediate neighbor in that direction. Follow the entire focused stack. |
| CycleWidthPreset | Cycle 1/3 → 1/2 → 2/3 → 1/1 → 1/3. Recognize equivalent ratios by widened cross products with nonzero denominator. Fixed, invalid denominator and other ratios start at 1/3. Clear maximize. |
| ToggleMaximize | Flip only the focused maximize bit. Keep the stored specification. |
| ConsumeRightIntoFocused | Move the first pane of the immediate right stack to the focused tail and activate it. Repair the donor or delete it. Retain destination width and maximize. |
| ExpelActiveFromFocused | Require at least two panes. Remove the active pane, repair the source, then focus a new singleton on the right with the source's stored width and maximize off. Preserve source maximize. |
| SetCenterMode(m) | Store m and use it immediately for targeting. |
| ToggleOverview(z) | Enter with z clamped to [20,100], or exit to Normal ignoring z. Preserve camera and focus. |
| SetCameraX(x) | Set camera to min(x, strip_width − viewport) with subtraction floored at zero. Preserve focus even offscreen. |
| OpenAdjacent(p,w) | For an existing ID focus its column and activate p without moving it or changing width. Otherwise perform fresh insertion. |

Skip index arithmetic on empty input. Compute relative moves in i128, clamp, then narrow. Never negate i64 minimum. For every successful command except ToggleOverview and SetCameraX, recompute the target from post-edit geometry and the previous camera, even in Overview. This includes FocusColumn at its current index after a viewport change. Empty always resets camera to zero.

Emit each applicable event exactly once in this order. Compare stored values, independent of effective pixel equality.

1. **LayoutChanged** if column sequence, pane order, active indexes, stored specs or maximize flags differ.
2. **FocusChanged(col, optional pane)** if the index or selected ID changed. A moved focus can keep the same ID. Closing the last pane reports (0, absent).
3. **CameraTarget(x)** if camera changed.
4. **ModeChanged(mode)** if strip mode changed. Changing center policy alone has no dedicated event.
5. **PaneRemoved(p)** only on an actual close, including an unfocused one.

Capture the old focus tuple, camera and mode by value. Derive layout and removal from actual edits, including active-only changes. No full-state clone, heap event list or callback during commit.

## Geometry and intentional differences

Let M = 2^64 − 1, V = viewport, m = minimum and G = gap. Use saturating coordinate addition and subtraction throughout. Saturate after exact multiplication and division for ratios.

* `resolve_width` returns max(m, fixed) or max(m, min(M, floor(V × numerator / denominator))). A zero denominator uses V. Compute the product in u128. `col_width` for a maximized column is max(m,V).
* `col_left(0) = 0`. At each valid i, `col_right(i) = sat(col_left(i) + col_width(i))` and `col_left(i+1) = sat(col_right(i) + G)`. `strip_width` is the final prefix including G, zero for empty. For i at or beyond count both endpoint queries return that prefix, as in Rust. Column metadata still reports missing. Prefixes are monotone and can plateau at M. Report the resolved width separately from the clipped span.
* `target_camera_x(mode,L,R,V,X)` uses w = max(0,R − L). If w ≥ V return L, including V = 0. Otherwise overflow means L < X or R > sat(X + V). Always returns max(0,L − floor((V − w)/2)). OnOverflow uses this centered value only on overflow, otherwise X. Never returns L for left overflow, R − V for right overflow and X otherwise. Automatic targets have no additional manual scroll cap. A fitting span must satisfy target ≤ L and R ≤ sat(target + V). This containment says nothing about a positive intersection for empty spans.
* `visible_columns(state,V,start,end)` initializes a cursor. `next` yields index, L, R and resolved width for each nonempty intersection in order. Require start < end, L < R, L < end and start < R. Carry one prefix, resolve each visited width once, stop at L ≥ end or exhaustion. O(n) worst case, O(1) space. Provide the same forward scan unfiltered for all-column geometry, including saturated tails. Random endpoint lookup may scan a prefix. Never use it per row. Compute focused bounds together in one pass.
* Overview uses the same V for layout. For zoom z in [20,100], expose extent E = min(M, floor(100 × V / z)) using u128. Clamp a separate overview position to max(0, strip_width − E). Initialize it from max(0, camera − floor(max(0,E − V)/2)) then clamp. Query [position, sat(position + E)). Exit by ToggleOverview then FocusColumn(clicked), two separate results.

Deliberate corrections to the reference are duplicate insert rejection (use OpenAdjacent for reuse), zeroing stale camera on final close, preserving the donor's surviving active ID on consume, exact widened products and saturated coordinates, and rejecting empty or reversed visibility intervals. For example, consuming B from [B,C,D] with C active leaves C active at zero. Rust and the archived Lean definition clamp the old index to one and select D. A saturated tail [M,M) cannot contribute visible pixels. These differences need explicit tests separate from ordinary parity.

## Transaction and allocation plan

Use a contiguous column buffer owning one contiguous ID buffer per stack. Track live lengths separately from capacity. Check length increments, growth and byte-size products against native limits before allocating. Scan for duplicate or existing IDs before growth. No auxiliary index is required. Reads, cursor construction and iteration, non-growing changes and event construction require zero allocations, including temporary allocator calls.

For insert, absent OpenAdjacent and expel, stage singleton storage and any larger outer buffer before editing live state. For consume, stage destination growth before removing the donor head. Use fresh buffers for fallible growth, with deferred cleanup until transfer. Staged copies of existing stack descriptors borrow their inner allocations until commit. On failure free only new storage, preserve every live pointer, capacity, value and cursor, and return no events. Avoid reallocating live storage followed by another fallible step.

After the last possible failure, transfer ownership once, shift overlapping ranges safely, clear vacated descriptor slots, free superseded outer storage without freeing transferred stacks and retire removed stacks exactly once. Reacquire indexes after relocation. Close and shrinking edits need no allocation. Commit camera and event values without further fallible work. Release walks only live owners. Individual edits cost at most linear time in columns plus panes.

## Acceptance matrix

| Evidence | Cases and required observations |
| --- | --- |
| Public reducer and Rust comparison | Recreate the three-center command table and seeded sequences through public calls. Coordinator compares all 320 × 14 independent rows from `tests/strip_oracle/reference.rs`, including ordered events, endpoints and visible membership. Check stored specs, optional ID zero and redesign cases independently of that encoding. |
| Exact event sequences | First insert ID 0 into a fitting viewport gives LayoutChanged then FocusChanged(0,present 0). Active step within stack gives layout then focus. Swap follows ID but changes index. Close the focused second of two width-100 singletons at V=100, gap zero, Never, X=100 gives layout, focus on first, camera 0, removal. Test unfocused close, missing close, repeated focus, camera-only recenter, mode-only toggle and silent policy change. |
| Structure and selection | All commands on empty and singleton, both swap edges, min/max i64 in both dimensions from interior, maximum absolute index, duplicate across stacks after manual pan, existing inactive OpenAdjacent, missing insert, close before/at/after active and focus, last close with nonzero camera, donor [B,C,D], expel first/middle/last while maximized. Verify full order, conservation, uniqueness and repaired identities after every step. |
| Width and camera | Zero V, minimum one and M, fixed zero and M, denominator zero, equivalent ratios, maximum u32 terms, M × 2 / 2 = M, M × 2 / 3 = 12297829382473034410, oversized quotient, gap M, clipped and collapsed columns, camera + V overflow, odd centering, exact fit and oversize. For [300,400), V=200, X=0 expect 200/250/250 for Never/Always/OnOverflow. |
| Consumer sequences | Four half-width columns, minimum one, gap 8, V=1 give X=27. Refocus current at 1200 then 800 and check containment. Three width-600 columns at V=1200, gap zero, Never, focus zero, enter 45%, exit then focus two gives X=600 and visible [1,2]. Cover zoom 0/20/100/150, maximum V, independent manual pan and content shorter than extent. |
| Traversal and cost | Width 100, gap 10, two columns give total 220. [100,110) yields none, [0,110) only zero, [110,210) only one. Test interior empty, reversed, exact touches and exhausted cursor. Compare with independent interval filter. Count width resolutions on large all-visible and late-start scans, at most one per visited column. Count allocator calls for reads, events and non-growing commands. |
| Ownership and failure | Fail each allocation ordinal for fresh insert, absent open, outer growth on expel and destination growth on consume. Compare pre/post state, backing addresses, outstanding blocks, cursor continuation and zero events. Retry successfully. Test checked capacity exhaustion, invalid config, release after partial failure, repeated release, reuse and retained results. Require clean tracking allocator teardown. |
| Lean | In `proofs/Strip.lean` prove saturated prefix monotonicity and separation, exact ratio bounds with widened product, fitting target containment for all modes, clamped signed shifts and surviving active-index repair. Prove scan membership equivalent to nonempty intersection for valid indexes. Use explicit domain hypotheses, no admits, sorry or new axioms. These proofs concern mathematical functions. Native memory and implementation correspondence require tests. |
| Quint and ITF | In `strip.qnt` model all 14 actions over bounded IDs, stacks, widths and changing viewports. Record op and every input in post-state starting with init. Define `safe` independently over uniqueness, bounds, empty normalization, zoom, pane conservation by operation, event order/payloads and conditional camera containment. Include named runs `duplicateTest`, `donorTest`, `closeLastTest`, `overviewTest`, `resizeTest` and `eventsTest`. Exercise all commands across runs. Keep full-width arithmetic and allocator injection in native tests. |
| External replay | Fresh production state per trace. Decode only inputs to drive init/apply. Compare status, complete ordered columns and IDs, stored widths, active indexes, maximize flags, configuration, focus presence and ID, camera, mode, geometry, visible order and exact event sequence at init and every post-state. Never seed actuals from expected outputs. Reject malformed steps. Release on reset, mismatch and exit. Copy any retained ITF data before row expiry. Verify a deliberately corrupted expectation fails. |

## Planned foreground verification

From the checkout root with the provisioned toolchain, after implementation. The coordinator runs the independent comparison and `mise run test`. Keep generated traces, binaries and logs under `.raven`. Record the command, terminal exit status, full log path and any failing seed and ITF path per check. Incomplete logs cannot establish success.

```sh
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip --forbid vendor/gekko
mise exec -- odin test odin/strip -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-tests
mise exec -- .raven/raven lean prove odin/strip/proofs/Strip.lean
mise exec -- .raven/raven quint check odin/strip/strip.qnt
mise exec -- quint test odin/strip/strip.qnt --main strip --match 'Test$'
mise exec -- odin build odin/strip/replay -vet -vet-packages:main -out:.raven/strip-replay
RAVEN_RUNNER=odin/strip/replay mise exec -- .raven/raven quint test odin/strip/strip.qnt safe 100 60 12345
```
