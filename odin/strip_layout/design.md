# Headless carousel display layout

Design for Odin dev-2026-12 on macOS. This is a source review and acceptance plan. Implementation, proofs and executable checks are pending.

## Scope and sources

One production package, `odin/strip_layout`, computes display values for a caller that owns a public [strip](../strip/design.md) reducer. Its only dependencies are Odin base/core and `../strip`. Keep buffer management and numeric helpers private. The external consumer tests and Raven executable import the public package. No Gekko, Metal calls, GPUI, gesture dependency, event listeners, clocks, scheduling, rendering, I/O or Raven in production. The coordinator owns the independent Rust oracle, task integration and full suite.

Reviewed [package boundaries](../../ODIN-PACKAGES.md), [strip implementation](../strip/implementation.md), `strip.odin`, `geometry.odin`, the [gesture contract](../strip_gesture/design.md) and [replay driver](../strip/replay/main.odin). The reference directory is `.raven/strip-reference/crates/emaki-gpui/src/kit/carousel_strip/`.

| Source | Contract taken from the caller |
| --- | --- |
| `stack.rs`, `view.rs` add, remove, apply, move and render | Key weights, bounds and transitions by pane ID. Capture the right head before consume. Retarget from current interpolated bounds even with a stationary camera. |
| `spring.rs`, `view.rs` dispatch and measurement | Separate continuous visual motion from the reducer target. First measurement can jump. Subsequent measurements refocus and retarget. |
| `overview.rs`, `view.rs` entry, scroll, exit and render, `gesture/placement.rs` | Resolve widths at normal viewport size. Scale only x and width. Keep the independent fractional overview position through drawing and click exit. |
| `tiers.rs`, `view.rs` notify, scroll and commit, `view/pan.rs`, `input.rs` | Classify at the visual interval, notify by ID, snap at a supplied visual or projected position and distinguish normal and overview wheel routing. |

## Public surface and ownership

Names describe proposed operations. All indexes are zero-based. Use strip IDs and commands directly. Zero and maximum u64 are valid IDs. Use explicit presence for optional results. A single serialized caller owns the live strip, weight records, camera, overview position, animation history, elapsed time, scratch and outputs.

* Expose `stack_heights`, `drag_divider`, `join_weight`, `interpolate_rect`, `transition_set`, camera set/retarget/step/settled, overview geometry/clamp/initial/exit helpers, `column_tiers`, `tier_changes`, `snap_target` and `wheel_axis` independently. The same kernels serve a combined `frame` operation. A caller should never have to compose several strip walks to draw one frame.
* `frame` takes a borrowed live strip, normal viewport width V, full height, visual camera, overview position, overscan radius, ID weights, prior display history, a layout-change flag and elapsed transition time. Read mode and focus from `snapshot`. Supply optional projected snap position separately. Step the spring explicitly. Neither a frame nor an input helper applies commands.
* Return counted slices of columns in strip order, visible indexes, panes in stack order with ID, focus, tier, target and sampled display rectangles, mounted headers and dividers, sorted changes and next history. Include total width, effective interval, scale, snap choice and animation activity. Coordinates are local to the strip. The caller adds window origin. Keep target bounds for offscreen panes too.
* Provide checked storage requirements from capacity bounds for columns C, panes P, longest stack K, prior panes and supplied weights. Include both history banks, staging outputs, ID indexes, radix scratch and stack work. One column slot per column, one row per pane, at most P changes and P transitions, C headers and P−C dividers. Check all sums, byte products and native index conversions before use. Empty input needs no element slots. A sizing query must not require a second strip walk each tick.
* Allocate or grow outside animation. Caller frees with its own allocator after last use. Borrow inputs and disjoint writable slices for the call only. Results last until that bank is reused or released. Swap banks only on success. Copy retained values, never retain reducer cursors, pointers into reducer storage or replay rows. Every successful `strip.apply` or release expires cursors. No concurrent mutation. Reset by dropping counts and camera state. No package teardown or hidden allocator.
* Distinguish success (including empty and unchanged), invalid strip, invalid input including duplicate keys, insufficient capacity, size overflow and unrepresentable arithmetic. Return no published rows on error. Leave previous bank, weights, camera and reducer untouched. Scratch and inactive staging may be dirty. Validate before committing scalar updates. Require disjoint banks and reject overlapping writable ranges. Retry with fresh capacity without consuming a pending change or restarting time. Caller allocation failure preserves the live bank.

## Reviewed invariants

### Horizontal geometry and cost

Let M be u64 max. Saturate coordinate addition at M and subtraction at zero except for explicitly signed differences. Use one `strip.scan_columns` cursor at V and advance with `cursor_next`. For each span save index, left L, clipped right R, resolved width W and pane range. Use `column_at` once and `pane_at` once per pane. Derive total S from the last R plus gap, saturated, or zero when empty. The trailing gap counts. Never inspect strip representation or call `col_left`, `column_bounds`, `find_pane`, `strip_width` or a second visibility cursor in this loop or elsewhere in the same frame.

Resolve each column exactly once. Accumulate snap candidates during traversal. When S is needed to clamp the camera, finalize intervals against stored spans. Store the first and last active index and expand that range once by the clipped radius. Active indexes are contiguous because positive widths and increasing prefixes precede any collapsed tail. A gap-only view has no active or overscan columns. Use bounded linear work over staged rows for projection, stacking, ID joins and emission. No repeated prefix sums, nested neighborhood walks, list membership per column or ID search per pane.

Use fixed-width radix passes on caller-owned index slices and linear merges by unsigned ID. Scatter back by saved row index for display order. Reuse sorted history. Reject duplicate IDs within any keyed input, allow arbitrary order and missing weights. Total work is linear in columns, panes, supplied weights and prior rows, including all-visible frames and a single deep stack. Fixed passes over scratch do not revisit the strip. No allocator or temporary allocator calls during animation, including change frames.

### Stack, drag and join

For n panes and stack height H, return empty for n=0. Otherwise available height A is `max(0,H−4(n−1))`. At frame level H is `max(0,full_height−24)`. Start y at 24 and advance by each height plus 4. Dividers stay 4 even when they alone exceed H. No trailing divider.

* If A < 80n, share A equally. Otherwise use nonnegative effective weights `max(0,w)`. If all vanish share equally. Else solve `sum(max(80,λwᵢ)) = A` for nonnegative λ. Heights sum to A within rounding, respect the feasible minimum and preserve proportionality among unclamped panes. At equality all heights are 80.
* Avoid repeatedly removing low panes. Radix-order positive finite weights descending, retaining indexes. For a leading group of k reserve 80 for each remaining pane and divide the residual proportionally across that group. Include the next pane while its share at the current scale exceeds 80. Adding it lowers the scale but leaves that pane at least 80, since the group gains its reserved 80. Once the next fails, every smaller weight fails. Scatter heights to original order. Normalize by the largest weight and widen sums and products.
* Drag uses the **current resolved heights**. Return unchanged weights when n < 2, k ≥ n−1 or pair height T < 160. Check before adding one to k. Otherwise F = clamp(height[k]+dy,80,T−80). For the original signed pair sum B return B·F/T and B minus that first result. Preserve every other weight. Only the height solver clips negative weights. The pair sum is conserved within rounding. A further minimum clamp during relayout can change the requested split.
* Join returns the arithmetic mean of stored destination weights, or 1 for empty. A missing weight defaults to 1. Before `Consume_Right_Into_Focused` stage that mean for pane zero of the immediate right column, regardless of its active index. Commit only after a successful move. A blocked consume or allocation failure leaves weights unchanged. Expel and reorder carry weights by ID. On close forget that identity in weights, tiers, bounds and active transitions before allowing reuse.

### Transitions and drawing

Keep geometry in normal strip coordinates independent of camera and zoom. This is equivalent to converting both old bounds and both endpoints into the new horizontal basis on mode change. Compare canonical target rectangles exactly. Camera motion and zoom alone create no pane transitions.

1. On `Layout_Changed`, sample existing transitions at their current elapsed time before replacing them. Otherwise use prior target bounds as origins. Form exactly the ascending-ID intersection of previous and next keys with unequal rectangles, each carrying its own from and to. Omit new, removed and unchanged panes. Start at zero elapsed only for a nonempty set. First frame has no origins.
2. For t = clamp(elapsed_ms/180,0,1), use `e = 1−(1−t)³` and interpolate each component with e. Return endpoints exactly. Clear transitions at 180 ms. A frame without a layout event continues the old clock and refreshes target bounds. Divider edits directly update weights without manufacturing a reducer event. Retain the reference's running interpolation until completion or a new layout event.
3. Project sampled x by subtracting the continuous camera then scaling. Scale width only horizontally. Mount Active and Overscan columns. Header y=0 and height=24 use the first sampled pane's x and width. Each nonfinal pane supplies its divider at sampled y+height with sampled x and width. Mark only the focused column's active pane focused. Report animation while a transition is live or the spring is unsettled.

### Spring and numeric policy

Use finite f64 local values and widened arithmetic for ordinary Rust f32 inputs. Preserve integer world coordinates through subtraction. Represent continuous positions with an exact wide signed whole part and a bounded fraction, or equivalent anchored offsets. A single absolute float loses adjacent pixels even in f64 above 2^53. Keep pane IDs and integer target coordinates exact, separate from fractional display values. Interpolate relative to a nearby origin, with exact integer endpoints. Check bounds before narrowing or converting to unsigned. Saturate bounded projections, reject unrepresentable unbounded results. Reject NaN and either infinity in consumed weights, rectangles, motion, times, camera state and wheel inputs before publication. Never return success with nonfinite output. Use overflow-safe means, ratios and convex interpolation even when an intermediate sum or difference would overflow.

Set-position sets position and target together and zeroes velocity. Retarget changes only the target, including mid-flight reversals. For seconds h = clamp(dt,0,1/30), use old values throughout.

    d = position − target
    b = velocity + 28d
    a = exp(−28h)
    position' = target + (d + bh)a
    velocity' = (velocity − 28bh)a

At zero h preserve the input before the settlement check. Test strict distance < 0.5 and absolute speed < 5 together. When settled assign the exact target and zero velocity. Avoid cancellation for small h by evaluating displacement locally. No unconditional monotonicity after retarget with velocity. No progress guarantee at zero dt. Automatic targets come from the reducer without an added manual cap. On viewport change the consumer reapplies focus at V, jumps on first measurement, then retargets on subsequent changes.

### Overview, visibility, snap and wheel

* Use `strip.overview_extent(V,z)` with reducer zoom clamped to [20,100], exact widened product before division and saturation. Let E be that extent, s=z/100 and D=floor(max(0,E−V)/2). Initial position is clamp(camera_x−D,0,max(0,S−E)). Clamp independent overview motion to that same interval. This follows the public reducer for out-of-domain zoom and huge V. The standalone geometry query accepts an explicit integer origin O, including for inspection outside the scroll range.
* At O=floor(overview position), report all columns as ((L−O)s,Ws), plus ordered visible indexes. For drawing subtract the remaining fraction times s. Normal display uses L minus continuous visual position and W. Visibility uses rounded nonnegative visual position in Normal (half up), floor in Overview, and saturated end at start plus V or E. Require start < end, L < R, L < end and start < R. Preserve W for display even when R clips. A collapsed tail cannot be Active.
* Exit from overview captures the clamped continuous position plus D, saturated at M including its fraction. Return `strip.cmd_toggle_overview(45)` then `strip.cmd_focus_column(i)`. Consumer applies each separately at V, checks both results, sets spring position to the captured start and retargets to the final normal camera. Never derive a focus target in scaled units. Returning a plan has no reducer side effects.
* Active overrides Overscan. Other columns within the requested index distance of any active column are Overscan, all others Offscreen. Propagate to every pane. Emit sorted (ID,new tier) for new or changed IDs only, including first observation as Offscreen. Removed IDs emit nothing. An identical second frame emits nothing.
* Snap minimizes distance from visual position + V/2 to L + W/2 over all columns, first index on ties, zero on empty. Use resolved width as in Rust. Compare doubled centers in widened signed integer arithmetic with the fractional remainder retained, including for projected positions. Never round to the visibility camera first. A free commit uses rounded nonnegative saturated `Set_Camera_X`. A snap commit uses `Focus_Column`.
* Normal wheel picks dx only if |dx| > |dy|. Otherwise pick dy with Shift or return absent. Overview takes the dominant axis with dy winning ties regardless of Shift. Preserve a selected zero distinctly from absent. Multiply lines by 40 once, pixels by 1. Inversion negates the chosen delta. Normal subtracts it then clamps to [0,max(0,S−V)] and sets position. Overview subtracts delta/s then floors the nonnegative result and clamps to its range, matching the wheel caller. Fractional overview positions supplied through other paths remain continuous. No debounce or event handling here.

## Acceptance matrix

Use an importing test package under `consumer/` with a non-test frame consumer visible to the dependency checker to construct real strips through `init`, command constructors and `apply`, then release them. Exercise the combined frame and standalone operations through public declarations. Compare IDs, counts, order, statuses, commands, integer geometry and endpoints exactly. For ordinary finite Rust comparisons start with absolute tolerance 0.001 plus 0.00001 times the magnitude for local float values. Compare small differences near huge origins in local units. Never use tolerance to decide membership, equality of keys or snap ties. Keep intentional numeric corrections separate from ordinary parity.

| Evidence | Required observations |
| --- | --- |
| Weighted stacks | Empty, singleton, negative H, too many dividers, zero and mixed signed weights, equality at 80n, several successive clamps. H=500 and [1,1] gives [248,248]. H=308 and [1,2,7] gives [80,80,140]. H=158 and two panes gives [77,77]. Compare seeded cases with an independent iterative freeze-and-redistribute solver. |
| Drag and join | At H=500 drag [1,1] by +100 then relayout to [348,148]. Huge positive and negative deltas pin opposite edges at 80. Check T just below and at 160, maximum k, zero pair sum, untouched third weight and repeated incremental drags. Join [] gives 1 and [1,3] gives 2. Consume from a multi-pane donor with a different active pane. Check failed consume, expel, swap, close and ID reuse. |
| Identity and interpolation | Shuffle IDs including 0 and M independently in both sets. Same ID with changed height at fixed camera transitions. New, deleted and unchanged rows do not. At 90 ms progress is 7/8 and 100→48 gives 54.5. Interrupt there and assert the new origin is 54.5. Test negative time, exact end, late sample, mode switch mid-flight, camera-only update and a second unchanged frame. |
| Consumer drawing | Build a stacked column with full height 524. Assert header at 0, panes at 24 and 276, divider at 272, focus follows active pane and offscreen columns retain targets without mounting. Check header and divider against sampled pane geometry during reorder and overview. |
| Camera | From rest 0→2000 step 30 times at 1/60, check bounded monotone motion and exact settlement. Reverse while moving, preserve velocity on retarget, then cycle 0.008, 0.033 and 0.1 seconds. Compare position and velocity to the closed form. Test strict thresholds on both sides, negative and zero dt, long-frame cap, set-position 25, first measurement and resize. |
| Overview and exit | V=1200, 45%, full-width proportion gives E=2666 and width 540. Three width-600 columns with gap zero, Never, initial focus zero and click two give start 733, final target 600 and normal visible [1,2]. Assert command order, mode, focus and both results. Include odd D numerator, fractional origin, negative screen x, short content, trailing gap, far clamp, zoom 0/20/100/150, V=0 and V=M. |
| Tiers and differences | Three width-600 columns, V=600, camera zero, radius one give Active, Overscan, Offscreen. With radius zero move to 600 and check only changed pane IDs, once. Include every pane in a stack, reordered IDs, deleted and newly offscreen panes, gap-only intervals, exact touches, radius M, fractional round versus floor, empty and collapsed spans. |
| Snap and wheel | Same geometry at camera 650 picks one. Camera 300 ties and picks zero, 300.25 picks one. Test empty, odd widths, projected rest, clipped centers and free commit. Check both signs, Shift, dominant x, ties, selected zero, absence, line versus pixel and inversion. (0,1) without Shift is absent in Normal, Shift lines give 40. In overview at 50%, +40 moves position 100 to 20. |
| Numeric corrections | Exercise NaN and both infinities in each consumed scalar and retained record. Check no publication. Test large finite pair products, equal huge weights, opposite-sign endpoints, tiny dt, saturated gap, widened extent and exit addition. Around 2^24, 2^53 and M use adjacent integer lefts with fractional cameras. Verify one-pixel snap discrimination, local offsets, exact spring target after settling and no wrap at M. |
| Storage and cost | Test nil/released strip, duplicate keys, aliased banks, each slice one slot short, exact fit, overflow in sizing, failed reserve and retry with identical prior history. Poison unused tails. Track normal and temporary allocators during repeated complete frames, drags and interruptions. Require zero calls. Count one scan and C width resolutions, P pane reads and bounded scratch work on large all-visible, last-visible, deep skewed stack and huge-radius cases. Verify dependencies from both production and consumer. |
| Independent comparison | Coordinator compares ordinary finite examples and seeded sequences with archived Rust. Include shuffled map insertion order, interrupted animations and changes at a stationary reducer camera. Record any divergence with inputs and local values. |

### Proof and state coverage

* In `proofs/Layout.lean` prove mathematical contracts without sorry, admits or new axioms. Prove equal-share conservation, feasible floor and conservation for a clamped partition with explicit sum and threshold hypotheses, drag bounds and pair conservation, cubic endpoints and monotonicity on [0,1], overview clamp and saturated exit bounds, equivalence of contiguous active-range expansion to distance from a visible index, and first-minimum snap selection using doubled centers. Distinguish conditional partition lemmas from correctness of the native solver. These theorems do not verify IEEE arithmetic, exp, allocation, ABI or Odin correspondence.
* In `layout.qnt` define `init`, `step` and independent `safe`. Begin with op="init". Store every action and all its inputs in the post-state, including configuration at init. Use small ordered stacks, bounded unique IDs, integral or exactly scaled weights, viewport, zoom, visual position, previous tiers, bounds, transition endpoints, elapsed time and explicit outputs. Choose divisible examples for exact geometry. Model spring set, retarget and zero-time settlement exactly. For positive-time samples use independently calculated bounded reference cases with specified rounding, leaving general exponential integration to native tests.
* Check conservation and locality of drag, keyed join and transition membership, continuity at interruption, camera target and velocity preservation on retarget, interval membership, tier precedence, sorted unique deltas, snap tie priority, wheel presence and exit order against pre-state witnesses. Require reachable named runs `stackTest`, `dragJoinTest`, `transitionTest`, `cameraTest`, `overviewExitTest`, `tiersTest`, `snapWheelTest` and `failureTest`. Include nontrivial changed outputs and repeated no-change steps.
* Build `replay/` as package main using `../../../vendor/raven/quint-odin`, `..` and `../../strip`. Follow `odin/strip/replay` with typed `q.Driver` callbacks, strict field and range decoding, `q.run_cli` and cleanup on success, reset, rejection and mismatch. Initialize a fresh strip and caller buffers per trace. Drive only from decoded op and inputs. Compare every modeled observable at init and each step, including presence, lengths, ordered IDs, status, actual reducer observations, weights, rectangles, transitions, camera values, interval, tiers, diffs, snap, wheel and exit plan. Never copy expected values into actuals or use a witness to steer execution.
* Require a good trace to pass, then mutate one expected value at a time in init and later rows across each output family. Assert State_Mismatch at the intended step with the exact field and expected/actual difference. Also reject unknown actions, missing fields, wrong types and invalid indexes where forbidden. Verify cleanup under tracking allocators. Keep generated ITF under `.raven`. For a genuine regression shrink the failure against the runner, confirm failure before and success after correction and retain the minimized case under `tests/`.

## Planned foreground checks

Run from the repository root after implementation with the provisioned offline tools. Use a fresh directory for each run. Capture each command's complete stdout and stderr in a separate log under that directory and record command, terminal exit status and full log path. Record failing seed and ITF path. Poll any yielded session to terminal exit. Missing, partial or stale logs cannot establish success. Check each named trace exists before replay. The coordinator runs the Rust comparison and `mise run test`.

```sh
d=$(mktemp -d .raven/strip-layout.XXXXXXXX)
p=odin/strip_layout
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" "$p" --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture
mise exec -- python "$deps" "$p/consumer" --require "$p" --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture
mise exec -- odin test "$p" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/layout-tests"
mise exec -- odin test "$p/consumer" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/consumer-tests"
mise exec -- .raven/raven lean prove "$p/proofs/Layout.lean"
mise exec -- .raven/raven quint check "$p/layout.qnt"
mise exec -- quint test "$p/layout.qnt" --match 'Test$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
for name in stack dragJoin transition camera overviewExit tiers snapWheel failure; do
  test -s "$d/${name}Test.itf.json" || exit 1
done
mise exec -- odin test "$p/replay" -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
mise exec -- odin build "$p/replay" -vet -vet-packages:main -out:"$d/replay"
"$d/replay" "$d"/*Test.itf.json
RAVEN_RUNNER="$p/replay" mise exec -- .raven/raven quint test "$p/layout.qnt" safe 100 60 12345
mise exec -- quint run "$p/layout.qnt" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript --verbosity=1
```
