# Spatial scene migration

Work only under `odin/space`. Follow AGENTS.md and the Odin package, Lean
and Quint skills. No edits to workflow files, global tasks, git, submodules
or unrelated sources. Keep all generated files in Raven home. The command
nodes run from the checkout root. Never embed a machine-specific path.

Read `git show 6937479:design-docs/specs/design-space.md`, the matching
`design-docs/user-qa/space-qa.md`, completed space plans 01–10, the source
and tests under `src/space` and `test/space` at that revision. Document the
functional mapping and changed assumptions in design.md so implementation
workers can proceed with file access alone. These are behavior references.
Use native Odin APIs and explicit ownership. No browser, Rust, JS runtime,
platform imports, GPU calls, nested vendor trees or new dependencies.

## Delivery sequence

1. This workflow delivers the portable geometry and interaction model plus
   an executable Odin consumer. Provide camera orbit, pan and zoom, world
   projection, client ray and plane-local inverse mapping, fixed and
   billboard planes, near/far rejection, viewport culling, scale for raster
   selection, stable identity, and explicit snapshot ownership. Handle
   invalid geometry, nonfinite values, singular transforms, edge-on planes,
   viewport resize, behind-camera rays and stale or removed handles.
2. Emit a deterministic paint permutation. Compare actual overlap depth at
   the projected overlap centroid, with documented tie and cycle handling.
   Reverse that same order for picking, respecting visibility and bounds.
   Include a witness where sorting by centre depth gives the wrong pick.
   Resolve world and element anchors, straight and cubic connectors, clipping
   and depth visibility against intervening planes. Keep visibility changes,
   connector cleanup, focus and pointer ownership consistent across edits.
   Avoid per-frame heap churn with caller scratch or reusable buffers.
3. A follow-up native host must bind to real editable planes using Emaki,
   transform caret, selection and IME coordinates, route gestures, persist
   snapshots and exercise the mind-map scenario, resizing and teardown on
   macOS. The Gekko follow-up owns the Metal pass, alpha and depth handling,
   pixel readbacks and bounded GPU resource lifetime. Document those
   interfaces now. Neither follow-up is satisfied by this portable gate.

## Reviewed contract and evidence

Astra writes design.md and executable proofs before any Odin implementation.
A failed proof or rejected review goes to design-revision (gemini-4-neon on
antigravity-agent), and the result passes the proof command and review again.
Model the actual ordering and pick algorithms in proofs/Space.lean. Prove
termination/progress on cycles, permutation with no duplicates and foremost
eligible hit agreement. Include nontrivial evaluated examples for overlap,
ties, cycles, and hidden elements. State all abstractions, including real
versus floating-point behavior. No sorry, custom axioms, tautological
restatements or disconnected toy models. Model scene transitions including
visibility, remove/reuse, focus, capture and cancellation in scene.qnt with
init, step, safe, and named runs ending in Test. Neon must check the proof
audit, semantic correspondence and design, recording an explicit decision
in design-review.md. After approval those three inputs are frozen. Escalate
a flawed contract to the coordinator for a new design review.

Ember implements this as a library and standalone consumer. Provide tests
in the package itself. Include independent reference calculations, seeded
round trips, permutation and occlusion checks, malformed inputs, capacity,
allocation failure and stable repeated-frame allocation counts. Check
Lean-derived vectors against Odin. The consumer must exercise the public
API without private seams, fail on mismatch and print SPACE_CONSUMER_OK
only after success. Replay under replay/ compares the real production
state after every transition using the pinned Raven Quint Odin library.
Accept ITF filenames as arguments, reject malformed and divergent traces,
print "Replayed N traces" with the actual count on success.

Write controls.py taking one fresh evidence directory argument, run with
mise exec -- python -B. In that directory only, run the named directed
Quint tests, replay every witness, reject a tampered trace with the intended
field mismatch, compare independent vectors, and run baseline, semantic
mutation and restored tests for ordering, picking and clipping. Reject
compile errors and unrelated failures. Print SPACE_CONTROLS_OK only after
all checks. Use the project toolchain from the checkout. Use Quint with
--backend rust. Never import or execute historical application code.

The coordinator runs the aggregate suite before integration. For this
workflow inspect .raven/space-core-verify.log and its fresh evidence folder.
Neon independently checks source, tests and evidence against the design,
rejecting missing transitions, weak checks and any bypass. A failed command
returns to implementation. A rejected design returns to design. An explicit
positive review is required after a fresh successful run.
