# Headless strip gestures

Design for Odin dev-2026-12 on macOS. This is a source review and acceptance plan. Implementation and verification are pending.

## Scope and ownership

Reviewed against AGENTS.md, ODIN-PACKAGES.md, odin/strip/design.md and the archived Rust tree under `.raven/strip-reference/crates/emaki-gpui/src/kit/`. The module list in `carousel_strip/gesture.rs` defines the scope. Port the public behavior of `gesture/machine.rs` and `gesture/placement.rs` and cover both sibling tests.rs files. Use `carousel_strip.rs`, `view/pan.rs`, `view.rs`, `stack.rs`, `overview.rs` and `tiers.rs` to interpret inputs and outputs.

* One production package owns pure placement queries, trigger predicates, physical up ownership, drag transitions, sample history and glide math. Use Odin base/core only. Keep storage helpers private. The external replay executable imports this package and vendor/raven/quint-odin, following odin/format/replay. No window, Metal, Gekko, clock, I/O, Raven or strip dependency in production.
* The host serializes events, supplies elapsed seconds and frame deltas, and owns button tracking, hitbox visibility, ordered rendered rectangles, layout epoch, actual event copies and replay suppression. It applies visual updates, commits cameras, selects columns and schedules frames. Leave strip state, tier policy, layout, interpolation, springs, wheel routing and event dispatch outside this package. The coordinator owns independent Rust comparison, task integration and the full suite.
* Caller-owned drag and up-owner values have independent lifetimes. Initialize the drag with a threshold. Resetting the drag does not reset the up-owner. Store positions, axis, snapshots, optional buttons, optional u64 pane IDs, u64 epochs, outcomes and glide by value. Zero and maximum IDs are valid. Borrow trigger, sample and rectangle slices for one call only. No allocation, temporary allocator, retained slice or teardown on the event path. Expose read-only value observations for tests and replay, including logical sample order and active glide data.

## Reviewed transition invariants

The trigger is present exactly in Pending and Panning. A live glide exists exactly in Gliding. Idle has neither. A claimed physical up can survive any phase change. Pass leaves the event available to the caller. None requests no effect and can accompany a state change.

1. Match the first configured Left, Right or Middle button with exactly equal alt, shift, control and platform bits. An absent button never matches. Eligibility requires no other button down, no chrome hit and no active gesture. Claim additionally requires over-strip, off-chrome and a match. The default examples are bare Right and Alt+Left. Keep these predicates separately callable.
2. On physical down first clear stale ownership for that same button. An over-strip down interrupts a glide before eligibility is evaluated, even on chrome. An off-strip down leaves it running. A different or unsupported down during Pending or Panning cancels anywhere, without reclaiming that event. Same-trigger observation passes. Begin itself only checks Idle and valid inputs. It saves the press and trigger, clears history and returns Claim in Pending. Busy begin passes.
3. Claim records one owned button. Only a matching physical up consumes it once. Replayed, absent and other ups leave ownership intact. A no-button move clears it and the host cancels a held drag. Cancellation or deactivation alone must leave the eventual physical up consumable. Ignore synthetic events during replay.
4. Move outside Pending/Panning passes. Pending waits with None until Euclidean distance from the original press is **at least** the threshold, including vertical displacement. Use the same test on release even without a move. At crossing latch the then-current visual camera, scale and nonnegative maximum, with original press x as anchor. Ignore later axis changes. Compute `raw = anchor_cam + (anchor_x - x) * scale`, clamp to [0,max], and reset both anchors to current x and clamped camera only on overshoot. Thus reversing by one pixel immediately moves away from a bound. Each panning move samples and emits SetVisual even at a bound.
5. Idle release returns None. Otherwise compare optional button to trigger first. Mismatch passes even for outside up. Matching outside up cancels before displacement or snap. A remaining Gliding release with absent button returns None. Below threshold return to Idle with ReplayClick iff valid, otherwise DropClick. Once crossed, never replay even if the pointer returns to the press.
6. Estimate velocity from moves, then apply the release x to get the final camera without sampling it. Clear the trigger. Free with zero speed settles there in Idle. Free with nonzero speed starts Gliding at that camera and returns StartGlide. SnapToColumn always returns CommitSnap with clamped projected rest in Idle. The host requests Free in overview. Normal snap uses the projection to choose the nearest column center to the projected viewport center.
7. Cancel and deactivate clear history, trigger and glide, enter Idle and return Settle at the last panning camera or current glide position, otherwise None. Never project on interruption. Wheel abandonment takes a live glide once, returning its current position in Idle without Settle. Otherwise return absent without mutation. The host ignores wheel during a held drag.

## Motion and numeric domain

Use f32 coordinates, cameras, speeds and seconds with Rust operation order on ordinary inputs. Normal scale is 1. For overview zoom z percent use 100/z camera units per pointer pixel. The host supplies max as strip width minus visible extent floored at zero, using the normal viewport or the expanded overview extent from strip geometry.

* Use a 16-entry inline ring with head in [0,16) and count in [0,16]. Before each append retain samples with `t - sample.t <= 0.100`, then evict the oldest if still full. For ordered times expired entries form a prefix. For finite out-of-order times preserve Rust's stable filter with a bounded scan. No pruning on release. A fresh begin cannot inherit velocity.
* The standalone estimator uses supplied first and last samples. Return zero for fewer than two, nonpositive span or release pause strictly greater than 0.050. Clamp signed camera difference divided by elapsed time to ±8000, then zero magnitudes strictly below 50. Equal timestamps can occur. Keep the exact f32 comparisons at both time edges.
* For bounds [lo,hi], rest is `clamp(p + v/4, lo, hi)`. A stopped standalone glide returns no further settlement. For live velocity use `d = exp(-4 * clamp(dt, 0, 1/30))`, `p' = p + v*(1-d)/4` and `v' = v*d`. Strict overshoot clamps and stops. At zero velocity or remaining travel `abs(v')/4 < 0.25`, project the remaining displacement once, zero velocity and return the final position. Otherwise retain continuous position and speed. The machine emits SetVisual on continuing frames, Settle once on completion and None without a glide. Exact arithmetic preserves p + v/4 before clipping. No per-frame integer rounding or unconditional progress claim for zero dt.

### Invalid data and overflow policy

Rust specifies threshold normalization to max(0,t) for finite t and 4 otherwise. Floor finite negative axis maxima at zero. The following defensive rules extend the reference where invalid data could poison state or panic.

* Reject a nonfinite press with Pass. Ignore an invalid move with None during a held drag. Cancel a matching release with invalid coordinates or invalid required crossing axis so ownership cannot get stuck. Validate only consumed axis fields, requiring finite camera, positive finite scale and finite max. A nonfinite sample time clears history and skips sampling while preserving valid positional motion. Invalid estimator inputs or release time yield zero speed. Treat nonfinite frame dt as zero. Reject malformed standalone glides with nonfinite fields, reversed bounds or out-of-range start before stepping.
* Use overflow-safe hypot and widen exceptional differences, products, time spans, quotients and projections to f64 before clamping and narrowing. Preserve signed saturation for extreme finite speed and reanchor on true overshoot. Reject unrepresentable unbounded transform results explicitly with a failure flag. No NaN or infinity may enter retained state or successful outputs. Check tags, counts and conversions before indexing. Wrap ring indices modulo 16, never increment an unbounded sequence counter.
* Reject zero zoom for overview transforms, nonfinite geometry and invalid snapshots. Empty or reversed rectangles never hit. Compute overflowed far edges in widened arithmetic. Fail closed for malformed replay geometry. Compare epochs as values without arithmetic. The host must invalidate outstanding presses before epoch reuse.

## Placement and replay identity

Use screen coordinates for hit testing, including the strip origin. Normal display x is basis x minus visual camera. Overview basis x adds `f32(integer_camera) * (f32(z)/100)` to geometry x. Display subtracts the continuous overview position times that same factor. Convert basis by multiplying x and width by destination scale divided by source scale, with Normal scale 1. Preserve y and height and return identical valid bases unchanged.

Pane hits use the first ordered containing rectangle. Chrome uses any hit. Left/top are inclusive and right/bottom exclusive. Rendered panes may extend beyond the strip. Keep the raw pane query independent of clipping. The composed headless decision requires a visible over-strip press and both points inside the half-open viewport at origin, intersected with any supplied host clip. Outside up takes the cancellation path even if the same pane extends under the pointer.

Capture mode including zoom, exact camera, viewport dimensions, origin, epoch, optional hit ID and animation flag at press. Start moved=false. On each observation OR the old flag with transition active, spring unsettled, gliding, changed epoch or changed origin relative to press. Returning to the old placement cannot clear it.

For the Rust validity predicate require unchanged mode, viewport, origin, epoch and camera, no animation at press, no sticky movement and a present press target. Re-hit **both** positions against the release-time ordered rendered rectangles. Both must resolve to the press ID. The release snapshot's cached target and animation bit are not independent tests in placement.rs. Derive current hits from geometry and feed animation changes through movement tracking. The host replays the original down and matching up only on ReplayClick, then discards saved events.

## Acceptance matrix

| Area | Required evidence |
| --- | --- |
| Gates and ownership | Exhaust Boolean gates and modifier bits, empty triggers, unsupported button, configured Middle and busy begin. Right drag then Left down inside/outside settles once. Test both up orders, wrong up with outside flag, replay guard, repeated same down, no-button move and fresh claim after deactivation. |
| Crossing and cancellation | Threshold 4 at camera 200 gives replay at 3.9, settle 196 at 4 and 194 at 6 on release alone. Check invalid click, snap 196, vertical and 3-4-5 equality, zero threshold, crossing then returning, outside Pending vs Panning, repeated cancel and deactivate in all phases. |
| Tracking | At 500, ±100 gives 400/600. Overshoot then reverse yields 1 or 1199 at max 1200. Forty quarter steps from 123 yield 133. Move −2 then −10 with crossing camera 300 gives 310. Vary later axes. At 45%, −45 and −90 from 100 give 200 and 300 then Free settles at 500. |
| History | Compare logical ring to stable list retention through multiple wraps, equal and reversed times, expiry at and just beyond 100 ms, pause at and beyond 50 ms, zero/one sample, signed speeds just below and at 50 and beyond 8000. Use different slopes to expose wrong oldest sample. |
| Release and wheel | Moves 200→220 over 20 ms and release at 25 ms project to 470. For three 600-wide columns and viewport 600 this selects index 1 versus 0 at 220. Test both projection bounds. Moves ending at 220 then release at 225 start glide at 225. Wheel returns 225 once, or the updated fractional position after a tick. Check interruption inside/outside and no later stale settle. |
| Glide | From 200 at 100 expect monotone approach to 225 within 0.5 over 1000 frames at 60 Hz with one settlement. Mirror negative motion, nonzero lower bound, 1199 at 8000, exact bound vs overshoot, travel at and below 0.25, negative/zero/capped dt and split vs combined uncapped steps. Check bounded finite outputs on every frame. |
| Transforms | Check quarter-pixel normal and static/interpolated overview movement across integer camera boundaries within 1e−4. At 45%, 1100×600 horizontal origin/width becomes 495×270, display at 267 gives 374.85. Round-trip, convert to 50%, preserve vertical fields and verify full width 1200 becomes 540. |
| Identity and clipping | Overlap order, empty list, all four edges, nonzero origin, partial and fully clipped panes, chrome, ID zero/max, absent target, changed hit at either point, transition boundary 412.8 replacing 600 at x=500. Vary each snapshot field independently, stale release cache, each sticky cause and move-away-and-back. |
| Robustness and cost | Inject NaN, both infinities, extreme opposing finite coordinates, tiny positive spans, zero zoom, maximum u64 camera, invalid bounds and overflowing transforms. Assert the stated failure behavior, recovery on next claim and zero allocator calls including temporary allocations across long event sequences. |

## Verification design

In `proofs/Gesture.lean` prove clamp containment and immediate reversal after rebasing for positive scale and an in-range reverse displacement. Prove the speed filter returns zero or magnitude in [50,8000]. Over exact rationals with decay factor in [0,1], prove conservation of projected rest before clipping, monotone travel toward rest and equality of clamped rest after directional overshoot. Prove that sticky movement remains true under any suffix and that a valid replay implies both first hits have the same present ID. Use explicit hypotheses and no sorry, admits or new axioms. Native tests cover floating rounding, exp, storage and implementation correspondence.

In `gesture.qnt` define init, step and independent safe over bounded buttons, phases, owner, placement, motion and outcomes. Record op (initially "init") and every input in each post-state. Check trigger and glide equivalences, bounded motion/history, ownership consumption, sticky movement, replay prerequisites, interruption and single settlement using pre-state witnesses. Use small exactly representable coordinates and times for threshold and velocity cases. Exercise real glide ticks with bounded fixtures whose expected positions and speeds have unambiguous rounded units, plus exact zero-dt and bound hits. Keep full precision checks in native tests. Include named runs ownershipTest, eligibilityTest, replayClipTest, stickyTest, thresholdTest, cancelTest, scaleTest, velocityTest, snapTest, wheelTest and glideTest.

In `replay/` use Raven's Odin driver with a fresh state per trace. Validate exact row schema, types, ranges, tags, option presence, list lengths, canonical unused fields, initial row and legal action sequence. Reject unknown operations, missing or extra fields and malformed rows. Drive public procedures solely from decoded inputs and retained actual state. Compare init and every post-state including recorded inputs, previous-state witnesses, phase, trigger, owned up, gate and hit results, movement, click validity, logical samples, camera, glide, outcome tag and payload, consumption and wheel presence/value wherever modeled. Use fixed documented units for quantized observations. Never populate actuals from expectations. Borrow decoded data only for the row and clean up on every exit. Require failure on a mutated expectation and on malformed input. Retain failing seed and trace under .raven and minimize reproducible failures before promoting a regression.

### Planned foreground commands

Run from the repository root after implementation. Record each command, terminal exit status and complete log path under .raven. Incomplete logs cannot establish success. Only the coordinator runs the independent comparison and `mise run test`.

```sh
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_gesture --forbid vendor/gekko
mise exec -- odin test odin/strip_gesture -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-gesture-tests
mise exec -- .raven/raven lean prove odin/strip_gesture/proofs/Gesture.lean
mise exec -- .raven/raven quint check odin/strip_gesture/gesture.qnt
mise exec -- quint test odin/strip_gesture/gesture.qnt --main gesture --match 'Test$'
mise exec -- odin build odin/strip_gesture/replay -vet -vet-packages:main -out:.raven/strip-gesture-replay
RAVEN_RUNNER=odin/strip_gesture/replay mise exec -- .raven/raven quint test odin/strip_gesture/gesture.qnt safe 100 60 12345
mise run test
```
