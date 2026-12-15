# odin/strip_gesture implementation

Headless port of `.raven/strip-reference/crates/emaki-gpui/src/kit/carousel_strip/gesture/{machine,placement}.rs`.
Design: `design.md`. No window wiring. `odin/strip` is unchanged. The coordinator wires the gates in `mise.toml`.

## Verification

Run `mise run test:gesture` from the checkout root. The replay package test
needs `-vet-packages:main`:
`odin test odin/strip_gesture/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
Round 1 verified 53 native tests (23 `gesture_test.odin`, 10
`placement_test.odin`, 20 `independent_test.odin`) in both builds and seven
replay tests.
Round 2 aligned the host down order (see `tests.md`) in the model, replay driver
and independent tests; production `gesture.odin` was already correct and is
unchanged. The second run passed the same checks, including the new cancellation cases.
Both builds matched
7,232 Rust pan transitions and 16,384 click decisions. Raven audited 80
Lean theorems. Eleven named traces and 100 generated traces replayed
without tracked leaks or bad frees. The 1,000-sample simulation passed.
A camera mutation and a snap-position mutation each failed at the
intended field.

The velocity regression samples at 0, 102, 204 and 307 ticks. A delta of
102 remains inside the window and 103 expires. The reverse snap projects
from 365 to 45. A separate case projects past the left edge and clamps to zero.

## Files

| File | Role |
| --- | --- |
| `gesture.odin` | Package `emaki_strip_gesture`: the machine (`Drag_Pan`, `Up_Ownership`, `Outcome`, `Glide`) |
| `placement.odin` | Hit tests, basis transforms, snapshots, `click_still_valid`, `click_replay_decision`, `placement_moved_step` |
| `independent_test.odin` | 22 spec-derived differential, boundary, host-sequence and allocation tests |
| `gesture_test.odin`, `placement_test.odin` | Ports of the Rust tests plus ring, glide edge, robustness, random-invariant and zero-allocation tests |
| `proofs/Gesture.lean` | Lean 4 core, no Mathlib |
| `gesture.qnt` | Quint model with `safe`, `init`, `step` and named `Test` runs |
| `replay/main.odin` | Raven ITF replay driver that calls only the public production procs |
| `replay/replay_test.odin` | Good trace, altered trace, unknown op, illegal sequence, range and malformed-row checks |
| `tests/cancel-no-reclaim.itf.json` | Pending Right drag cancelled by Alt+Left. See `tests.md` for the 55 native and eight replay test results. |
| `tests/basic.itf.json`, `tests/altered-camera.itf.json` | Hand-written traces. The altered one expects `st.cam` 215 and gets 210 at step 2 |

## Behaviour

- **Ring**: a fixed inline array of 16 samples (`head` in [0,16), `count` in [0,16]). It allocates nothing
  on the event path, and a tracking-allocator test checks that. Retention is a stable filter on
  `t - sample.t <= 0.100`.
- **Phases**: Idle, Pending, Panning, Gliding. The trigger exists exactly in Pending and Panning, and the
  glide exactly in Gliding. `Up_Ownership` is independent of the drag, so a consumed release is claimed once.
- **Numerics**: f32 in Rust operation order. Only overflow cases are redone in f64. Velocity is clamped
  to ±8000 and zeroed below 50. The pause limit is 0.050 s. Glide decay is `exp(-4*clamp(dt,0,1/30))`.
  The glide settles when `|vel|/4 < 0.25`, and bounds clamp it.
- **Invalid data**: `begin` passes on a nonfinite press. An invalid move returns `None`. A matching
  release with an invalid position, release mode or crossing axis cancels. A nonfinite sample time clears
  history, and a nonfinite `dt` counts as 0.
- **Placement**: half-open rect tests, with far edges widened to f64 on overflow. Basis conversions return
  `(value, ok)`. A replayed click is revalidated by re-hitting both positions and checking both snapshots.
  Movement is sticky, and clipping composes with it.

## Model units

Quint uses 1/1024 s ticks and whole-pixel positions, so replay compares exact f32 values.
- The 0.1 s window is 102.4 ticks, so 102 is retained and 103 expires.
- The 0.05 s pause is 51.2 ticks, so 51 is fresh and 52 is stale.
- Velocity histories are limited to exact f32 quotients. The `up` action is disabled otherwise.
- Glide ticks use `dt` in {0, 40}, and 40 overshoots a bound. Fractional `exp` decay is covered by native tests only.
- Lean scales positions by 4 so the glide law is linear and `omega` proves it. The decay bound is a hypothesis.

## Deviations from the Rust reference

- Defensive policies for nonfinite and overflow inputs (above) are explicit instead of relying on IEEE propagation.
- `Up_Ownership` is a separate value in the package, not a field of the drag.
- Observation procs (`drag_phase`, `drag_sample`, `drag_glide`, `up_owned`, …) exist so the replay and tests
  can read state without package-private access.
