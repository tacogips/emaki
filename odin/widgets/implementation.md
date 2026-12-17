# Emaki widget implementation

The state and paint paths are implemented. The current consumer uses both.
For exact commands and lifetime rules see [paint/README.md](paint/README.md).
Keep this handoff current by replacing obsolete findings. Store invocation
logs under the configured Raven home rather than copying logs or absolute
machine paths into tracked documents.

## Ownership and behavior

- State stages an independent scene and publishes through Gekko. A delivered
  Down arms a button. A positional Up only emits the previously recorded
  action for a matching captured, enabled and visible owner that was picked.
  Replacing that action during publication cancels the old gesture.
- Paint shares adjacent equal shaped lines and measures every item, prepares a spare fill buffer and label atlas,
  then publishes. It keeps live data available through preparation failures.
  A ticket protects the encoded slot until the host retires it. Input can
  update the pointer and capture during this interval. The next encode
  compares final hot and pressed owners to the last upload and reuses
  both fill and label data when the visible interaction state is unchanged.
- The example exercises separate Select controls and compares the two toolbar
  regions before and after Pen selection and Play/Pause changes.
- The Lean definitions in proofs/Verified.lean include geometry, checked row
  prefixes, retained gesture eligibility, action replacement and unique
  activation serials. Gekko capture delivery and hit testing are explicit
  assumptions of the history model. The Quint replay exercises production
  state transitions and compares the resulting observations.

## Verification and remaining work

The previous review verified the geometry and history proofs, Quint replay,
consumer, native readback, mutation controls and benchmark on the prior checkout.
The current changes add an atlas overflow case after a successful upload and
hook-only encode failure controls. These changes still need focused hardware
execution and fresh coordinator verification; previous evidence does not cover
them. The hook gate requires at least 15 paint tests.

The invariant for encode failures is that failure before pinning leaves no
ticket and permits retry, while failure after pinning returns the ticket and
keeps the slot protected until retirement. The overflow case must preserve the
published frame after partial preparation of the spare slot.

Current gap: execute the new hardware controls and resolve any failures. Next
check: run the hook-enabled paint tests and external consumer tests on a host
with writable configured Odin and Raven roots, then hand the unchanged checkout
to the coordinator for fresh verification.
