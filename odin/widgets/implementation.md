# Implementation status

The independent gesture decision model now includes accepted presses, releases
and cancellation. Lean proves that from an empty arm, activations cannot
outnumber accepted presses; the more general bound allows one initial arm.
The proof and axiom audit passed (exit 0), with complete transcript
`.raven/widgets-implementation/gesture-bound-proof-final.log`. This does not
prove Gekko delivery or relate production State to the model; production replay
and the other missing implementation and evidence remain outstanding.

`mise run test` exited 1: four sprite-cache tests reported `gputest.init:
Unavailable`. The complete foreground transcript and final status are in
`.raven/widgets-implementation/suite-gesture-bound.log`; the cause of native
initialization failure is not established. The workflow gate remains
fail-closed and no passing manifest or native widget pass is claimed.

Latest verification: the foreground widget gate exited 1 without a manifest;
its complete log is `.raven/widgets-implementation/gate-current.log`. The
required `mise run test` also exited 1: four sprite-cache tests reported
`gputest.init: Unavailable`. Its complete log is
`.raven/widgets-implementation/suite-current-foreground.log`. The underlying
native initialization failure is not established by that output. No feature
implementation changes were made in this attempt. Rendering, the external
consumer, complete Lean vectors and gesture proof, Quint model and production
replay, and the remaining verification evidence are still outstanding.

Latest inspection: no implementation changes were made in this turn. The
approved rendering layer, external consumer, executable Lean vectors, Quint
model and production replay, and verification evidence are still incomplete.
The workflow verification remains fail-closed. A fresh `mise run test` exited
1 after four sprite-cache tests reported `gputest.init: Unavailable`; the
complete foreground transcript and exit status are in
`.raven/widgets-implementation/suite-agent-current.log`. The log does not
establish the cause of the native initialization failure.

Added a gesture regression covering leave and reentry while captured, then
deactivation and an orphan release. The focused widget suite passed 54 tests
(exit 0); see `.raven/widgets-implementation/leave-reentry-test.log`. The
required `mise run test` failed (exit 1) because four sprite-cache tests
reported `gputest.init: Unavailable`; see
`.raven/widgets-implementation/suite-leave-reentry.log`. The cause of that
native fixture failure is not established. Painting, the external consumer,
Quint model and replay, executable Lean vectors, and the verification evidence
remain incomplete. No native pass or manifest is claimed.

The state regression suite now checks that a captured nonfinite release
delivers Cancel, retains focus, clears pointer and hover across a subsequent
publication, and cannot activate on an orphan release. The focused widget
suite passed 52 tests (exit 0), recorded in
`.raven/widgets-implementation/nonfinite-release-test-fixed.log`. The full
`mise run test` exited 1: four sprite-cache tests reported
`gputest.init: Unavailable`; see
`.raven/widgets-implementation/suite-nonfinite-release-fixed.log`. The cause
of GPU unavailability is not established. Painting, the external consumer,
Quint model and production replay, executable Lean vectors, and the required
verification evidence remain incomplete; no manifest or native pass is claimed.

State now routes input through Gekko, tracks pointer, hover and an armed action,
and reconciles capture after publication. A release activates only when its
armed owner remains eligible under Gekko's current pick; action changes cancel
capture after commit. A focused drag-out, drag-back and action-change test is
included. The focused suite passed 49 tests (exit 0), with the complete log at
`.raven/widgets-implementation/state-event.log`. `mise run test` exited 1:
four sprite-cache tests reported `gputest.init: Unavailable`; the complete
log is `.raven/widgets-implementation/suite-event.log`. The native cause is
not established. Painting, the external consumer, Quint model and production
replay, executable Lean vectors, and the required verification evidence remain
incomplete. No verification manifest or native widget pass is claimed.

The State now publishes a staged Gekko scene and transfers its copied box
table only after a successful commit. The previous table remains alive during
effect delivery, and close releases the live table. A focused transaction and
allocation-cleanup test is included; all 47 widget tests passed (exit 0), in
`.raven/widgets-implementation/publication-test.log`. This is only a partial
publication foundation: input, capture reconciliation and repicking, painting,
Quint replay and the required verification evidence remain incomplete. The
full `mise run test` exited 1 because four sprite-cache tests reported
`gputest.init: Unavailable`; the complete transcript and exit status are in
`.raven/widgets-implementation/suite-publication.log`. No native widget pass
or verification manifest is claimed.

The device-free State now stages copied layout boxes and a Gekko scene, and
supports staged inspection and discard. Failed allocations and scene builds
leave no outstanding stage; close discards an outstanding stage. The focused
suite passed 45 tests (exit 0), including allocation failure and cleanup,
in `.raven/widgets-implementation/stage-final.log`. `mise run test` exited 1
because four sprite-cache tests reported `gputest.init: Unavailable`; the
complete transcript is `.raven/widgets-implementation/suite-stage.log`.
Publication, input, painting, the Quint model and replay, and the required
verification evidence remain incomplete. No native pass or manifest is claimed.

The latest full suite run exited 1: four sprite-cache tests could not initialize
the GPU fixture (`gputest.init: Unavailable`). Its complete transcript and exit
status are in `.raven/widgets-implementation/suite-current.log`. The latest
workflow verification remains unsuccessful because the implementation and
required evidence are incomplete; the gate has not been relaxed.

Added a private allocation-free box builder that copies validated row and metric
values into caller-owned boxes, retaining hidden controls and clipping visible
bounds without reflow. It is not yet connected to State staging or painting.
The focused widget suite passed 42 tests (exit 0), recorded in
`.raven/widgets-implementation/box-build.log`. `mise run test` exited 1:
four sprite-cache tests reported `gputest.init: Unavailable`; the complete log
is `.raven/widgets-implementation/suite-box-build.log`. The production feature,
Quint replay, native evidence and verification manifest remain incomplete.

Latest attempt: the approved production implementation and verification remain
incomplete; no manifest was produced. `mise run test` exited 1 after four
sprite-cache tests reported `gputest.init: Unavailable`. The complete transcript
and final status are in `.raven/widgets-implementation/suite-implementation-attempt.log`.
This does not establish the underlying GPU initialization failure or a native
widget pass.

Current session: the verification-node transcript still ends with exit 1 at
the incomplete widget gate. No production implementation or manifest was
added. `mise run test` also exited 1: four sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground log and exit status are
in `.raven/widgets-implementation/suite-current-session.log`. This result does
not identify why the renderer was unavailable or establish a native pass.

Current verification: `mise run test` exited 1; four sprite-cache tests
reported `gputest.init: Unavailable`. The complete foreground transcript and
exit status are in `.raven/widgets-implementation/suite-current-verification.log`.
The latest workflow verification also exited 1 because the implementation and
evidence are incomplete. No new implementation or passing manifest was
produced in this attempt.

Latest retry: the verification transcript still reports the fail-closed gate,
and production staging, input, painting, Quint replay and the required evidence
remain unimplemented. No implementation changes or manifest were produced in
this retry. `mise run test` exited 1 with four sprite-cache tests reporting
`gputest.init: Unavailable`; the complete foreground transcript and final
status are in `.raven/widgets-implementation/suite-latest-retry.log`. The
fixture maps both renderer initialization errors and a nonready renderer to
that status, so the underlying native cause is not established by this log.

Latest audit: the verification transcript still reports the incomplete widget
gate, and the production transaction, painting, Quint model, replay, and
evidence remain outstanding. No implementation change or passing manifest was
produced in this audit. `mise run test` exited 1: four sprite-cache tests
reported `gputest.init: Unavailable`. The complete transcript and final status
are in `.raven/widgets-implementation/suite-current-audit.log`.

The preliminary layout validator now rejects a nonempty metric slice with nil
backing storage as `Invalid_Count` before reading it. A regression test covers
that malformed input. The focused widget suite passed 35 tests (exit 0), in
`.raven/widgets-implementation/metric-storage-regression.log`. `mise run test`
failed (exit 1) at four sprite-cache tests because `gputest.init` returned
`Unavailable`; the complete log is
`.raven/widgets-implementation/suite-metric-storage-regression.log`. This
validation remains unconnected to production staging. The feature and required
verification evidence remain incomplete; the gate still fails closed.

Current verification: `mise run test` exited 1; four sprite-cache tests
reported `gputest.init: Unavailable`. The complete transcript and final exit
status are in `.raven/widgets-implementation/suite-current-turn.log`. The
workflow gate remains incomplete: production staging, publication, input and
painting, the Quint model and replay, and the required native and other
evidence have not been implemented. No manifest or passing verification is
claimed.

Latest inspection: the verification node's `.raven/widgets-workflow.log` exits
1 because the feature and its required evidence are incomplete. A fresh
`mise run test` also exited 1: four sprite-cache tests reported
`gputest.init: Unavailable`. Its complete transcript and exit status are in
`.raven/widgets-implementation/suite-current-agent.log`. No production widget
implementation or verification manifest was added in this inspection.

Fresh baseline: `mise run test` exited 1; four sprite-cache tests could not initialize the GPU fixture (`gputest.init: Unavailable`). The complete transcript and exit status are in `.raven/widgets-implementation/suite-current-retry.log`. The widget implementation and required verification remain incomplete; no manifest or native pass is claimed.

Latest retry: `mise run test` exited 1 because four sprite-cache tests could
not initialize the GPU fixture (`gputest.init: Unavailable`). The complete
transcript and exit status are in `.raven/widgets-implementation/suite-current.log`.
The latest workflow verification log still reports the intentionally
fail-closed widget gate; no fresh manifest or native widget pass was produced.
The production implementation, Quint model, replay and remaining evidence are
not complete.

Added a private half-open tick-bounds intersection helper. It returns canonical
zero bounds for empty intersections, including touching edges; focused widget
tests passed (exit 0), recorded in
`.raven/widgets-implementation/intersection-test.log`. It is not yet connected
to staging or painting. `mise run test` failed (exit 1) because four sprite-cache
tests reported `gputest.init: Unavailable`; the complete transcript is
`.raven/widgets-implementation/suite-intersection.log`. The required production
implementation, replay and hardware verification remain incomplete.

Added the initial State lifecycle in `state.odin`: allocator validation,
allocation and initialization of a Gekko window, inspection of an empty live
window, effect collection on close, and terminal/idempotent close. The handle
owns its allocation and the allocator must outlive it. This is only a lifecycle
foundation: staging, publication, input and the remainder of the snapshot are
not implemented, and it does not establish gesture or resource invariants.
The focused package tests passed (exit 0), with complete transcript
`.raven/widgets-implementation/lifecycle.log`. `mise run test` failed (exit 1)
in four sprite-cache tests reporting `gputest.init: Unavailable`; complete
transcript `.raven/widgets-implementation/suite-lifecycle.log`. No native
pass or verification manifest is claimed.

The Lean model now proves the two-dimensional pixel-box membership equivalence
with target bounds and scaled pixel-center inequalities. The proof and axiom
audit passed (exit 0), logged at
`.raven/widgets-implementation/pixel-box-center-passed.log`. This result is
independent of production and does not supply the missing executable vectors.
`mise run test` failed (exit 1): four sprite-cache tests reported
`gputest.init: Unavailable`; the complete log is
`.raven/widgets-implementation/suite-pixel-box-center.log`. The production
implementation and verification stages described below remain incomplete.

Corrected coordinate tick rounding immediately below a half-tick boundary:
the helper now compares the scaled coordinate to the midpoint without an
intermediate addition that can round up. A regression test covers the
predecessor of the positive half-tick. The focused widget tests passed
(exit 0), logged at `.raven/widgets-implementation/tick-rounding.log`.
`mise run test` failed (exit 1) because four sprite-cache tests reported
`gputest.init: Unavailable`; the complete log is
`.raven/widgets-implementation/suite-tick-rounding.log`. This helper remains
unconnected to production layout, and the implementation and verification
requirements below remain incomplete.

Added a private, allocation-free row-envelope calculation using the approved
tick rounding, padding and gap rules. It checks metric validity before
derived range errors within the row and preserves empty-row geometry. This
helper is not yet connected to State, scene publication or painting. Focused
widget tests passed (exit 0), with the complete transcript at
`.raven/widgets-implementation/row-envelope-test.log`. `mise run test`
failed (exit 1): four sprite-cache tests could not initialize the GPU fixture
(`gputest.init: Unavailable`); the complete transcript is
`.raven/widgets-implementation/suite-row-envelope.log`. The implementation,
Quint model, replay, hardware evidence and verification gate remain incomplete.

Added private helpers for bounded 1/64-point coordinate and metric
quantization, and for checking that Gekko's origin-plus-extent rectangle
preserves tick endpoints. These helpers are not yet connected to layout or
scene publication. `mise run test` failed (exit 1) because four sprite-cache
tests reported `gputest.init: Unavailable`; the complete transcript is
`.raven/widgets-implementation/suite-layout-geometry.log`. Focused widget
tests passed (exit 0), recorded in
`.raven/widgets-implementation/layout-geometry-final.log`. The full implementation,
proof-to-production comparisons and verification gate remain incomplete.

The Lean geometry model now lifts the clamped one-dimensional edge result to
two-dimensional pixel boxes: separation on any logical axis implies that the
converted boxes cannot share a pixel, including collapsed boxes. The proof and
axiom audit passed (exit 0); the complete transcript is
`.raven/widgets-implementation/pixel-box-proof.log`. This theorem does not
establish that production rendering uses those boxes. `mise run test` failed
(exit 1) at four sprite-cache tests because `gputest.init` returned
`Unavailable`; the complete transcript is
`.raven/widgets-implementation/suite-pixel-box.log`. The implementation and
verification gate remain incomplete; no native pass is claimed.

The independent Lean geometry model now proves that any number of intervening
nonnegative button widths and gaps cannot make a later button overlap an
earlier half-open interval. The proof and axiom audit passed (exit 0), with
the complete transcript in `.raven/widgets-implementation/row-proof.log`.
This lemma does not connect the model to production layout, which remains
unimplemented. `mise run test` failed (exit 1) because four sprite-cache tests
reported `gputest.init: Unavailable`; the complete transcript is
`.raven/widgets-implementation/suite-row-proof.log`. The verification gate
remains incomplete and fail-closed.

Incomplete. The shared public types, constructors, and allocation-free input validation have been started in `widgets.odin`. `proofs/Verified.lean` proves integer half-open rectangle intersection, upper-edge exclusion, and separation facts independently of production code. Its axiom audit passed; it does not yet prove pixel conversion, row layout, or gesture safety, and has no executable oracle. State transactions, Gekko input and scene integration, painting, the external example, the remaining Lean and Quint contracts, replay, and the verification harness remain to be implemented. The approved design and verification conditions remain unchanged. No full verification or hardware evidence is claimed.

The independent geometry proof also establishes inclusion of the lower corner of a positive rectangle and separation of two adjacent button intervals with a nonnegative gap, for arbitrary integer origins and widths. These local facts do not establish the required row-fold theorem or connect the proof to production behavior.

The proof now additionally defines the signed, unclamped pixel edge and proves its pixel-center equivalence, monotonicity for nonnegative scales, and interval equivalence. The proof and axiom audit passed; see `.raven/widgets-implementation/pixel-proof.log`. Clamping, pixel-box separation, and a comparison with production conversion remain outstanding, so this is not complete pixel conversion evidence.

The latest `mise run test` exited 1: four sprite-cache native tests could not initialize Gekko's GPU fixture (`Unavailable`). The complete transcript is `.raven/widgets-implementation/suite-pixel-proof.log`. The required native widget checks have not been implemented or passed.

The independent geometry proof now also proves clamped pixel-interval membership, monotonicity, and separation on one axis for nonnegative scale and target extent. The Lean proof and axiom audit passed (exit 0) in `.raven/widgets-implementation/clamped-proof-passing.log`. This is a mathematical result only: production conversion, the row proof, and the oracle remain absent. A fresh `mise run test` exited 1 because four sprite-cache tests could not initialize the GPU fixture; the complete transcript is `.raven/widgets-implementation/suite-clamped-proof.log`.

The independent Lean model now also proves that a release consumes its arm, that activation requires the same armed and picked ID with all eligibility flags set, and that a second release cannot activate without rearming. The proof and axiom audit passed (exit 0), with complete log `.raven/widgets-implementation/gesture-proof-final.log`. This isolated decision model does not prove Gekko event delivery or its connection to production, which is still missing. The required `mise run test` again exited 1: four sprite-cache tests reported `gputest.init: Unavailable`. The complete log is `.raven/widgets-implementation/suite-gesture-proof.log`. The verification gate remains incomplete and fail-closed.

The signed pixel-edge conversion is now implemented as a private, standalone
helper in `pixel_geometry.odin`. It uses arithmetic floor division so negative
edges obey the approved pixel-center rule. Independent membership checks cover
both scales, clipping, negative coordinates, half-pixel boundaries and domain
extremes. The helper is not yet connected to the separate paint package and
does not constitute rendering or Lean-to-Odin vector evidence. The targeted
widget tests passed (exit 0): `.raven/widgets-implementation/pixel-geometry-test.log`.
The required `mise run test` failed (exit 1): four sprite-cache tests reported
`gputest.init: Unavailable`; complete output and status are in
`.raven/widgets-implementation/suite-pixel-geometry.log`. The verification
harness remains fail-closed and the missing implementation and evidence listed
above remain outstanding.

Added a private, allocation-free preliminary layout validator that checks the
flattened metric count, validates all metrics before row range checks, and
rejects overlaps between clipped visible row envelopes after range checks. It
assumes the public input validation has already succeeded and is not yet wired
into staging. Focused widget tests passed (exit 0), with the complete transcript
in `.raven/widgets-implementation/layout-validation-current.log`. The required
`mise run test` failed (exit 1): four sprite-cache tests reported
`gputest.init: Unavailable`; the complete transcript is
`.raven/widgets-implementation/suite-layout-validation-current.log`. The
production transaction, painting, Quint model, replay, and required evidence
remain incomplete; the verification gate remains fail-closed.
The independent release decision now also proves its converse for a matching,
eligible arm: it returns that identifier. The proof and axiom audit passed
(exit 0), with complete output in `.raven/widgets-implementation/eligible-proof.log`.
This is a local decision theorem, not the required trace-inductive gesture
proof or a comparison with production. `mise run test` exited 1 because four
sprite-cache tests reported `gputest.init: Unavailable`; its complete output
is `.raven/widgets-implementation/eligible-suite.log`. The renderer, external
consumer, full proof and vectors, Quint replay, mutation checks, hardware and
benchmark evidence, and verification harness remain incomplete. The gate
continues to fail closed.

The independent release decision model now proves that any finite sequence of
releases without a new press emits at most once. This does not establish the
required full gesture-history invariant or connect the model to production.
The Lean proof and axiom audit passed (exit 0), with complete log
`.raven/widgets-implementation/release-run-proof.log`. The required
`mise run test` exited 1 because four sprite-cache tests reported
`gputest.init: Unavailable`; complete log
`.raven/widgets-implementation/release-run-suite.log`. The rendering,
external consumer, Quint replay, vectors and verification gate remain
incomplete; no hardware pass or manifest is claimed.

