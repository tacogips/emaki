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
  assumptions of the history model. Native equivalence still needs replay.

## Verification and remaining work

The executable harnesses live under tests/ as required by design.md.
The vector comparison, proof audit, isolated mutation witnesses, linked
consumer probes, dependency closures and benchmark have passed on the host.
Each verification run must still create fresh evidence.

The Quint model records the operation and its arguments at every step.
The replay driver feeds only those arguments into the production state.
It checks ordered effects, activations, table ownership and allocator health
after each operation. The native reference test measures its own lines,
computes rounded coverage and composites glyph pixels on black independently
of the production draw list. Run check.py on a Metal host with a fresh
RIELA_WIDGET_EVIDENCE directory under the configured Raven home.
