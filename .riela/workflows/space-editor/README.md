# Editing documents on projected planes

Use the Odin coding, package design, Raven Lean and Quint skills. Work only
under `odin/space_editor`. Store generated evidence in Raven home. Keep the
checkout and submodules intact. No git writes, network, new dependencies,
GPU APIs, browser surfaces or platform bindings. Build against the pinned
Odin toolchain and real `odin/space` and `odin/rich_editor` packages.

## User outcome

Edit two overlapping documents, switch focus while composing text, move
the camera, collapse a mind-map branch, save, reopen and continue editing.
Use the historical behavior in revision 6937479, design-docs/specs/design-space.md,
design-docs/user-qa/space-qa.md and completed space plans 06–10. Read
odin/space/design.md, its consumer, and rich_editor input, composition,
layout and lifecycle code. Map requirements to public Odin operations.
The current delivery is the editor host and a real executable consumer.
Describe the remaining AppKit window and Gekko texture pass integration
explicitly. This check cannot establish live keyboard or GPU presentation.

## Required behavior

- Bind live plane handles to real editable panels with explicit ownership,
  bounded storage, error paths and destruction. Reject stale handles after
  reuse. Keep application graph semantics out of Gekko. Do not duplicate
  camera, hit ordering, shaping, composition or undo logic.
- Dispatch through the foremost eligible plane. Convert client to panel
  coordinates with body insets, scale and scrolling exactly once. Route
  captured drags outside bounds through the unrestricted inverse map.
  Transform all caret, selection and IME rectangle corners back to client
  space. Reject invalid geometry and stale frames. Cancel capture and
  reconcile marked text on blur, invalidation, removal and close.
- Exercise focused wheel, background pan and orbit, second touch cancelling
  capture before pinch, and ignored extra touches. Interrupt a camera
  flight with direct manipulation. Recompute visible editor priorities
  after focus, text edits and resize without retaining expired frame borrows.
- Provide a small mind-map consumer with collapse, move and relink,
  deterministic ordering, undo and redo, and save/load by stable serial.
  Persist text and read-only state. Validate before replacing any live scene.
  Reject malformed snapshots, duplicate links, cycles and capacity errors
  without publishing partial changes. Test clean and failed teardown.

## Evidence and review

Astra writes design.md, proofs/SpaceEditor.lean and editor.qnt first.
A failed proof or rejected review goes to design-revision (gemini-4-neon on
antigravity-agent), and the result passes the proof command and review again.
Prove substantive ownership and coordinate or snapshot invariants. State
the mathematical domain and check the numerical implementation against
independent evaluated vectors. Model focus, capture, removal, reuse,
composition and restore with reachable races and rejection paths. No sorry,
custom axioms, hardcoded output or duplicated production decisions in replay.
Neon audits the design, Lean and Quint before implementation. A changed
contract requires a new proof gate and design review.

Ember writes production Odin, consumer/main.odin, replay/main.odin,
controls.py and implementation.md. A separate Ember step writes tests
and tests.md. Follow the adjacent space package for the replay interface.
Use relative package imports in the replay. The workflow runs verify.py
in the repository root. It checks both compilation modes, dependency edges,
100 Quint traces and controls. The consumer must check actual production
effects, including text, selection, saved state and recovery, before printing
SPACE_EDITOR_CONSUMER_OK on its own line. Exit nonzero on any failure.
controls.py receives one fresh output directory. Require directed witnesses,
independent vectors, allocation failures, and rejection of a corrupted replay
at its intended field. Demonstrate a correct baseline, a targeted mutation
that fails for the intended reason, and the restored baseline. Preserve
full subprocess logs. Print SPACE_EDITOR_CONTROLS_OK only after all checks.

Inspect .raven/space-editor-verify.log on retries. Neon reviews the actual
diff, consumer, proof correspondence and fresh evidence. Require explicit
approval. Keep review.md and reports free of machine-specific paths.
