# Bridge verification

Run from the checkout root with initialized submodules on macOS.

```sh
mise exec -- python -B .riela/workflows/pdf-bridge/test_verify.py
mise exec -- python -B .riela/workflows/pdf-bridge/routes.py
mise exec -- python -B .riela/workflows/pdf-bridge/verify.py --prove
mise exec -- python -B .riela/workflows/pdf-bridge/verify.py
```

The first two commands exercise admission and mocked workflow transitions.
The proof command records the contract only after Lean and Quint succeed.
The final command compares the live contract to that record, checks package
boundaries, runs both build modes and the native consumer under Metal
validation, replays 100 traces and tests the mutation controls. Review the
verification log under the Raven build directory for each checkout.

The source branch passed 46 package cases in each mode and both consumers.
Repeat these checks after changing the Gekko pin. Page and host tests also
cover a real two-page PDF rendered with a crop at both display scales.
The host integration checks pixel regions and native handle balance.
These tests do not certify all providers or replace implementation review.

## Editable PDF window

Run `mise run test:pdf-window` on macOS. The owner can retry one stale
preparation after cancelling its reservation. Only a proven submission
restores that allowance. A second consecutive rejection stops the window
with `.Stale`. The caller must still check the separate quarantine result.

The Lean proof covers arbitrary sequences without confirmation. Quint
traces exercise both confirmation paths, abandoned frames and exhaustion
against the Odin slot operations. The Metal consumer scripts the display
loop and uses the actual service timer for the retry. It checks PDF color,
changed text pixels, submitted command counts and balanced provider leases
after both normal and rejected draws. The test does not exercise physical
keyboard input or desktop compositing.

The publication test checks the document revision, active and requested
source epochs and ordered keys before publishing the painter handle. Lean
proves that a mismatch prevents publication. Quint replays key changes and
revision changes at constant source epoch through the Odin predicate and
slot cancellation path. The Metal fixture also invalidates a real encoded
handle at the last host check. It requires zero submissions, retained damage,
one timer wake and a successful replacement frame.

The editable window fixture selects the first letter by pointer drag,
replaces the selection through the host's bound text session and moves
the viewport eight points in each direction. It compares unselected glyph
pixels before and after the edit and again after returning to the original
scroll position. The PDF must follow the viewport without changing lease,
raster, upload or release counts. These checks run with a scripted display
loop and real Metal command buffers.
