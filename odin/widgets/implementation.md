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
  refreshes dirty fills while reusing labels.
- The example exercises separate Select controls and compares the two toolbar
  regions before and after Pen selection and Play/Pause changes.
- The Lean definitions in proofs/Verified.lean include geometry, checked row
  prefixes, retained gesture eligibility, action replacement and unique
  activation serials. Gekko capture delivery and hit testing are explicit
  assumptions of the history model. Native equivalence still needs replay.

## Remaining work

Implement the executable Lean oracle, compare the production Odin results
by key, and implement the Quint model with production replay as specified
in design.md. Use the existing Widgets.Row and Widgets.History definitions.
Complete the missing native, mutation and benchmark evidence in check.py.
Do not infer completion from isolated rendering or the axiom audit.
