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
- Paint measures every item, prepares a spare fill buffer and label atlas,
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
  assumptions of the history model. Native equivalence still needs replay.

## Remaining work

The independent vector comparison, proof audit and the two isolated
mutation witnesses have passed on the host. Continue with widgets.qnt and
the Odin replay package. Include resource ownership and the gesture history
in design.md. The full dependency audit, native reference images, workload
measurements and independent review remain open. The command runner owns
the verification manifest. If a worker cannot write the host evidence
directory, leave that stage to the host runner and continue source work.
