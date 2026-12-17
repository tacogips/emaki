# Staged input and discard control

An independent production-state test captures a button, stages a replacement
with a different action, and attempts a release. The staged event must return
Busy without activation or effects, and the live table, generation, capture,
and original arm must remain intact. After discard, the release activates
the original action exactly once. This covers a transaction boundary; it does
not establish production replay, painting, or the required mutation evidence.

The focused widget suite passed 60 tests (exit 0):
`.raven/widgets-tests/staged-busy.log`. The eight fail-closed gate controls
passed (exit 0): `.raven/widgets-tests/staged-busy-gate.log`. `mise run test`
exited 1 because four sprite-cache tests reported `gputest.init: Unavailable`:
`.raven/widgets-tests/staged-busy-suite.log`. The native cause is not
established. These complete foreground logs record commands and exit statuses.
The workflow transcript still shows the incomplete gate failing; no manifest
or native pass is claimed. The next node owns aggregate verification.

# Reordered replacement release control

An independent production-state test captures ID 7, swaps two controls with
identical labels, and releases over ID 8 at the captured control's former
position. Neither control may activate, and capture and the arm must clear.
A fresh gesture there must activate ID 8, action 10, at generation 2. Literal
coordinates follow the design rather than inspecting implementation boxes.
This is a focused state test, not Quint replay or a production mutation run.

The first test run found a test-only Odin redeclaration error; it was fixed.
The focused suite then passed 59 tests, exit 0:
`.raven/widgets-tests/reorder-replacement-fixed.log`. The eight existing gate
controls passed, exit 0: `.raven/widgets-tests/reorder-replacement-gate.log`.
`mise run test` exited 1 after four sprite-cache tests reported
`gputest.init: Unavailable`: `.raven/widgets-tests/reorder-replacement-fixed-suite.log`.
The underlying native initialization failure is not established. These logs
include commands and final exit statuses, and the runs used bounded foreground
commands and a private run directory.

The latest workflow transcript still records failure at the incomplete gate.
Rendering, external consumer, Lean vectors, Quint production replay, native
readback, mutations, benchmark and the complete evidence harness remain
outstanding. No manifest or native pass is claimed; the next node owns the
aggregate verification command.

# Gesture allocation control

An independent state test publishes a button, then configures its owning
allocator to reject and count every allocation during pointer movement, press,
drag out, return, and release. It checks zero allocation attempts and the
actual activation ID, action, and generation. This covers the state allocator
for one gesture; it is not a warm performance benchmark, GPU submission count,
or evidence for rendering or replay.

The focused widget suite passed 58 tests (exit 0), recorded in
`.raven/widgets-tests/gesture-allocation.log`. The eight existing gate negative
controls passed (exit 0), recorded in
`.raven/widgets-tests/gesture-allocation-gate.log`. `mise run test` exited 1
after four sprite-cache tests reported `gputest.init: Unavailable`:
`.raven/widgets-tests/gesture-allocation-suite.log`. The underlying native
initialization failure is not established. These foreground logs include the
commands and final statuses; commands were bounded to 300 seconds and used a
private run directory under the resolved build root.

The workflow transcript records aggregate verification exit 1 at the
fail-closed placeholder gate. Rendering, external consumer, executable Lean
vectors, Quint production replay, native readback, isolated mutations, and
benchmark evidence remain incomplete. No manifest or native pass is claimed;
the next node owns aggregate verification.

# Clipped release boundary

An independent production-state control presses at the inclusive left clip
edge, releases at the exclusive right clip edge, and checks that no activation
occurs even though the underlying button extends beyond the clip. A fresh
gesture inside the clip must activate the expected ID and action. This does
not establish painted clipping or the required mutation and replay evidence.

The focused widget suite passed 57 tests (exit 0), with the complete log at
`.raven/widgets-tests/clip-boundary-fixed.log`. The first run failed because
the test supplied a width where the clip requires a right coordinate; that test
defect was corrected. The gate controls passed (exit 0):
`.raven/widgets-tests/clip-gate.log`. `mise run test` exited 1 with four
sprite-cache tests reporting `gputest.init: Unavailable`:
`.raven/widgets-tests/clip-suite.log`. The native cause is not established.
The suite run preceded the test-only correction and did not reach widget tests.

The gate remains fail-closed. Rendering, external consumer, full proof and
vectors, Quint replay, native readback, mutations, benchmark and the complete
verification harness remain outstanding. The next node owns aggregate verification.

# Reorder during capture

An independent production-state test presses ID 7, swaps two controls with
duplicate labels, and publishes the reordered row. Capture and the arm must
remain with ID 7 without cancellation, while the stationary pointer no longer
hovers over it. Release at its new position activates ID 7 and action 9 once
at generation 2; a repeated release cannot activate. This does not establish
Quint replay or the required isolated production mutations.

The focused widget suite passed 56 tests (exit 0):
`.raven/widgets-tests/reorder-control.log`. The eight fail-closed gate
controls passed (exit 0): `.raven/widgets-tests/reorder-gate.log`.
`mise run test` exited 1 after four sprite-cache tests reported
`gputest.init: Unavailable`: `.raven/widgets-tests/reorder-suite.log`.
The cause of native initialization failure is not established. The complete
foreground logs include commands and final statuses; runs used bounded timeouts
and a private temporary directory under the resolved build root.

The workflow transcript `.raven/widgets-workflow.log` records aggregate
verification exit 1 at the incomplete gate. Rendering, external consumer,
Quint and production replay, executable Lean vectors, native readback,
mutations and benchmark evidence remain incomplete. No manifest or native
pass is claimed. The next node owns aggregate verification.

# Removal and reinsertion during capture

An independent state test captures ID 7, publishes an empty row, then
reintroduces the same ID and action. The orphan release must not activate;
a fresh press and release must activate once with generation 3. This covers
production state and Gekko input for this sequence, not Quint replay, painting,
or the required isolated stale-activation mutation.

The focused widget suite passed 55 tests (exit 0):
`.raven/widgets-tests/remove-reinsert.log`. The eight existing fail-closed gate
controls passed (exit 0): `.raven/widgets-tests/remove-reinsert-gate.log`.
`mise run test` exited 1 after four sprite-cache tests reported
`gputest.init: Unavailable`: `.raven/widgets-tests/remove-reinsert-suite.log`.
The underlying native initialization failure is not established. Each log
records the command and final status; runs were foreground and bounded, with
a private temporary directory under the resolved build root.

The latest `.raven/widgets-workflow.log` records aggregate verification exit 1
at the incomplete gate. Painting, external consumer, Quint and production
replay, executable Lean vectors, native readback, required mutations and
benchmark evidence remain incomplete. No manifest or native pass is claimed;
the next node owns aggregate verification.

# Captured gesture rollback control

An independent allocation-failure sweep stages a replacement with a changed
action while the original button is captured. Each failed stage must preserve
the live generation, focus, capture, arm, action, hover and pressed state. A
release then activates the original ID and action exactly once; teardown checks
tracked allocations and invalid frees. The first successful stage is discarded
and subjected to the same gesture checks. This tests staging rollback, not
commit failure, production replay, rendering or the specified mutations.

The focused widget suite passed 53 tests (exit 0):
`.raven/widgets-tests/captured-rollback.log`. The eight fail-closed gate
controls passed (exit 0): `.raven/widgets-tests/captured-rollback-gate.log`.
`mise run test` exited 1 because four sprite-cache tests reported
`gputest.init: Unavailable`; the underlying initialization failure is not
established: `.raven/widgets-tests/captured-rollback-suite.log`. These are
complete foreground logs with command, working directory and final status;
commands had 300-second bounds and used a private run directory.

The workflow transcript `.raven/widgets-workflow.log` records the prior
aggregate check failing at the placeholder gate. Painting, external consumer,
Quint and production replay, executable Lean vectors, native readback,
mutations, benchmarks and other required evidence remain incomplete. The
gate remains fail-closed; no manifest or native pass is claimed. The next node
owns aggregate verification.

# Published-table replacement failure sweep

An independent same-package test publishes an initial table, then sweeps
allocation failure ordinals while staging a larger replacement. Each failure
must leave the original ID, action, count and generation intact, clear staging,
and permit a successful retry and publication. Teardown checks tracked blocks
and invalid frees. The sweep ends at the first successful staging attempt. It
does not exercise capture or commit failure, and does not establish the
required production mutation witnesses.

The focused widget suite passed 48 tests (exit 0):
`.raven/widgets-tests/replacement-sweep-current.log`. The eight existing
fail-closed gate controls passed (exit 0):
`.raven/widgets-tests/replacement-gate-current.log`. `mise run test` exited 1
after four sprite-cache tests reported `gputest.init: Unavailable`:
`.raven/widgets-tests/replacement-suite-current.log`. The underlying native
initialization failure is not established. All three logs contain the command,
working directory and final exit status; runs were foreground and bounded, with
a private temporary directory under the resolved build root.

The workflow transcript `.raven/widgets-workflow.log` records the last
aggregate gate failure. Input, painting, Quint replay and required verification
evidence remain incomplete. The gate remains fail-closed; no manifest or
native pass is claimed. The next workflow node owns aggregate verification.

# Staging allocation failure sweep

An independent same-package test sweeps each allocation ordinal on a fresh
State until staging succeeds, including failures after the initial box
allocation. Each failure must return Allocation, leave no staged table and
preserve generation zero; a retry must succeed. Closing the staged owner must
leave no tracked allocations or invalid frees. This covers initial staging and
cleanup only: publication, an existing live scene, event routing and rendering
are not implemented and therefore are not covered by this sweep.

The focused widget suite passed 46 tests (exit 0), recorded in
`.raven/widgets-tests/stage-sweep.log`. The eight fail-closed gate controls
passed (exit 0), recorded in `.raven/widgets-tests/stage-sweep-gate.log`.
`mise run test` exited 1: four sprite-cache tests reported `gputest.init:
Unavailable`; the underlying renderer failure is not established. The
complete transcript and final status are in
`.raven/widgets-tests/stage-sweep-suite.log`. Commands ran in the foreground
with 300-second timeouts and a private run directory.

The latest `.raven/widgets-workflow.log` records aggregate verification exit
1 at the incomplete gate. Production publication, input, painting, Quint
replay, native evidence, mutation witnesses and benchmark remain missing.
The gate has not been weakened and no manifest or native pass is claimed.
The next workflow node owns aggregate verification.

# Fractional box membership oracle

An independent integer-tick point-membership oracle checks both boxes from a
two-item row over fractional origins and clip boundaries, including one-tick
slivers, touching edges, the inter-button gap, and the viewport. It compares
the helper's visible bounds with membership in the independently calculated
box, clip and viewport. This covers the private box builder only; it does not
exercise production staging, input, painting or the required production
mutation witnesses.

The focused widget suite passed 44 tests (exit 0):
`.raven/widgets-tests/widget-oracle-fractional.log`. The eight existing
fail-closed gate controls passed (exit 0):
`.raven/widgets-tests/widget-gate-fractional.log`. `mise run test` exited 1:
four sprite-cache tests reported `gputest.init: Unavailable`; the underlying
renderer failure is not established. The complete transcript and final status
are in `.raven/widgets-tests/widget-suite-fractional.log`. Commands ran in the
foreground with 300-second timeouts and a private run directory.

The production feature, Quint replay, native readback, required mutation
checks, benchmark and other verification stages remain incomplete. The gate
remains fail-closed and no manifest or native pass is claimed. The next node
owns aggregate verification.

# Box builder independent control

The private box builder is checked at an exact half-open clipping boundary,
with duplicate Japanese labels, distinct IDs and actions, and a selected
item. The test verifies copied values remain unchanged after the caller edits
the items, and that duplicate-ID and invalid-metric failures leave output
storage unchanged. This covers preliminary box construction only, not
transactional staging, production input, or painting.

The focused widget suite passed 43 tests (exit 0):
`.raven/widgets-tests/box-independent-current.log`. The eight fail-closed
gate controls passed (exit 0): `.raven/widgets-tests/box-gate-current.log`.
`mise run test` exited 1 after four sprite-cache tests reported
`gputest.init: Unavailable`; its complete transcript and final status are in
`.raven/widgets-tests/box-suite-current.log`. The underlying native failure
is not established. Commands ran in the foreground with 300-second timeouts
and a private run directory. The previous workflow transcript records the
aggregate gate failing for missing evidence. The gate remains fail-closed;
production replay, native rendering, mutations, benchmarks and other required
stages are not complete, and no manifest or native pass is claimed.

# Validation allocation control

Successful validation of Japanese duplicate labels with distinct IDs, and
rejection of a duplicate ID, run with a counting allocator that fails every
allocation request. Both results are checked and the allocator observed zero
attempts. This covers validation only, not event handling or the required warm
benchmark and GPU submission counts. The focused widget run passed 41 tests
(exit 0): `.raven/widgets-tests/validation-allocation-current.log`.

The eight existing fail-closed gate controls passed (exit 0):
`.raven/widgets-tests/allocation-gate-current.log`. `mise run test` exited 1:
four sprite-cache tests reported `gputest.init: Unavailable`; the underlying
initialization failure is not established. Complete output and status are in
`.raven/widgets-tests/allocation-suite-current.log`. The gate remains incomplete,
and production replay, native readback, mutation and benchmark evidence remain
missing. The next node owns aggregate verification.

# Two-byte UTF-8 control

An independent byte-classification oracle checks all 65,536 two-byte labels,
including shortest-form UTF-8, malformed continuations, the NEL hard break,
ASCII hard breaks and error precedence. This covers the standalone input
validator only; it does not exercise text shaping or production controls.
The focused widget run passed 40 tests (exit 0):
`.raven/widgets-tests/two-byte.log`. The eight existing fail-closed gate
controls passed (exit 0): `.raven/widgets-tests/two-byte-gate.log`.

`mise run test` exited 1 after four sprite-cache tests reported `gputest.init:
Unavailable`; the cause is not established. The complete foreground transcript
and final status are in `.raven/widgets-tests/two-byte-suite.log`. Commands used
300-second timeouts and a private run directory under the resolved build root.
The gate remains incomplete and cannot write a manifest; production staging,
painting, replay, native readback, mutations and benchmark evidence are absent.
The next workflow node owns aggregate verification.

# Single-byte UTF-8 control

An independent classification checks all 256 possible single-byte labels:
ASCII is accepted except the four ASCII hard breaks, and every byte with the
high bit set is rejected as incomplete or invalid UTF-8. This exercises the
standalone input validator, not text shaping or production widget rendering.
The focused widget suite passed 39 tests (exit 0):
`.raven/widgets-tests/single-byte.log`. The eight existing gate controls passed
(exit 0): `.raven/widgets-tests/single-byte-gate.log`.

`mise run test` exited 1 because four sprite-cache tests reported
`gputest.init: Unavailable`: `.raven/widgets-tests/single-byte-suite.log`.
The underlying native initialization failure remains unidentified. These are
complete foreground logs with final statuses. The production implementation and
required replay, native, mutation and benchmark evidence remain incomplete;
the gate cannot issue a manifest. Aggregate verification belongs to the next
workflow node.

# Row ordering control

The preliminary layout validator is checked with all six permutations of
three rows and their corresponding metrics. A one-tick move across the first
row's right edge changes the expected result from overlap to touching; the
result must be independent of row order. This is a helper test, not production
staging or a production mutation witness.

The focused widget suite passed 38 tests (exit 0):
`.raven/widgets-tests/order-control.log`. The eight existing gate controls
passed (exit 0): `.raven/widgets-tests/order-gate.log`. `mise run test`
failed (exit 1) with four sprite-cache tests reporting `gputest.init:
Unavailable`: `.raven/widgets-tests/order-suite.log`. The underlying renderer
initialization failure is not established. Logs contain command output and
final exit status; runs were foreground and bounded, using a private temporary
directory under the resolved `/private/tmp/widgets-odin-builds` root.

The gate remains a fail-closed placeholder: production staging, input,
painting, replay, native readback, mutation and benchmark evidence remain
missing. No manifest or native pass is claimed. Aggregate verification is
reserved for the next workflow node.

# Non-adjacent row and flattened-metric control

A new independent boundary case checks two non-adjacent visible rows with a
clipped, two-item row between them. Distinct metrics exercise flattened metric
offsets: touching at x=20 succeeds, moving one tick inward reports overlap,
and clipping that tick restores separation. This covers the preliminary
layout validator, not production staging or the required production mutations.

The focused widget suite passed 37 tests (exit 0):
`.raven/widgets-tests/offset-control.log`. The eight fail-closed gate controls
passed (exit 0): `.raven/widgets-tests/offset-gate.log`. `mise run test`
failed (exit 1), with four sprite-cache tests reporting `gputest.init:
Unavailable`: `.raven/widgets-tests/offset-suite.log`. The underlying GPU
initialization failure is not identified. Logs contain complete output and
final status; commands ran in the foreground with 300-second timeouts and a
private temporary directory under the resolved build root.

The gate remains a fail-closed placeholder. Production transactions, input,
painting, Quint replay, proof-to-production comparisons, native readback,
production mutation witnesses, and benchmark evidence remain incomplete. No
manifest or native pass is claimed. The next workflow node owns aggregate
verification.

# Metric storage and error precedence control

The preliminary layout validator is checked for a nil-backed, nonempty metric
slice even when row geometry would overflow. The same row with a bad metric
must report `Invalid_Metric`, and with a valid metric must report `Range`;
empty rows with nil metrics must succeed. This covers the private helper only,
not production staging. The focused widget run passed 36 tests (exit 0):
`.raven/widgets-tests/metric-precedence.log`. Eight fail-closed gate controls
passed (exit 0): `.raven/widgets-tests/metric-precedence-gate.log`.

`mise run test` failed (exit 1): four sprite-cache tests reported
`gputest.init: Unavailable`; the underlying native failure is unidentified.
The full transcript and final status are in
`.raven/widgets-tests/metric-precedence-suite.log`. Each command ran in the
foreground with a 300-second timeout and private temporary directory. The
default build root was not writable, so the root was resolved using
`ODIN_BUILD_ROOT=/private/tmp/widgets-odin-builds`.

The production controls, replay, native readback, mutation witnesses and
remaining evidence are incomplete. The gate remains fail-closed without a
manifest; aggregate verification is reserved for the next workflow node.

# Fractional row overlap control

The layout validator now has an independent one-tick boundary control for
fractional row origins and clip edges, with an empty intervening row and
different metrics. It distinguishes touching edges from a one-tick overlap
and exercises metric offsets across the empty row. This tests the private
validator only, not production staging, input, or painting.

The focused widget tests passed (34 tests, exit 0):
`.raven/widgets-tests/fractional-overlap.log`. The gate controls passed (8
tests, exit 0): `.raven/widgets-tests/fractional-gate.log`. The required
`mise run test` failed (exit 1) because four sprite-cache tests reported
`gputest.init: Unavailable`: `.raven/widgets-tests/suite-fractional-overlap.log`.
The underlying initialization failure remains unidentified. All logs include
the final status; commands ran in the foreground with bounded timeouts and a
private temporary directory.

The gate remains an incomplete fail-closed placeholder. Production replay,
native rendering, production mutation witnesses, benchmark evidence, and
other required stages are missing. No manifest or native pass is claimed;
aggregate verification is reserved for the next workflow node.

# Visible row overlap point oracle

An independent point-membership oracle checks the preliminary layout validator
for integral row origins, clip edges, viewport clipping, empty clips, and
half-open touching boundaries. Each row has a zero-sized metric and therefore
a 16 by 8 point padded envelope. This tests the private validator only; it
does not establish staging, hit testing, or painting behavior.

The focused widget run passed 33 tests (exit 0):
`.raven/widgets-tests/layout-overlap-point-current.log`. The eight existing
gate controls passed (exit 0): `.raven/widgets-tests/gate-overlap-point-current.log`.
`mise run test` failed (exit 1) on four sprite-cache tests reporting
`gputest.init: Unavailable`: `.raven/widgets-tests/suite-overlap-point-current.log`.
All logs include complete output and final status. Runs were foreground, bounded,
and used a private temporary directory under the resolved build root.

The production transactions, painting, Quint replay, production mutation
witnesses, hardware readback, and other evidence remain incomplete. The gate
still fails closed and cannot write a manifest. Aggregate verification is
reserved for the next workflow node.

# Pixel-center oracle negative control

At both supported scales, a pixel center exactly on an interval's upper edge
is excluded by the independent half-open inequality and by the implemented
pixel conversion; an inclusive-upper-edge alternative includes it. This is
a sensitivity check for the standalone geometry oracle, not an isolated
production hit-edge mutation or a rendering test.

The focused widget run passed 30 tests (exit 0):
`.raven/widgets-tests/pixel-oracle-negative-control.log`. The eight gate
controls passed (exit 0): `.raven/widgets-tests/gate-oracle-negative-control.log`.
`mise run test` failed (exit 1) on four sprite-cache tests reporting
`gputest.init: Unavailable`: `.raven/widgets-tests/suite-oracle-negative-control.log`.
The logs include complete output and final statuses. The native initialization
cause remains unknown. The production widgets, replay, native evidence,
production mutations and other required stages remain incomplete; the gate
remains fail-closed and the aggregate verification is reserved for the next node.

# Quarter-tick row-envelope oracle

An independent integer oracle enumerates row lengths zero through three and
quarter-tick advance and height inputs, checking padding, gaps, rounding and
maximum height. The focused Odin run passed 69 tests (exit 0), including
imported packages: `.raven/widgets-tests/row-quarter-oracle.log`. The eight
existing gate controls passed (exit 0):
`.raven/widgets-tests/gate-quarter-oracle.log`.

`mise run test` exited 1 because four sprite-cache tests reported
`gputest.init: Unavailable`: `.raven/widgets-tests/suite-quarter-oracle.log`.
The native initialization cause remains unidentified. Each log contains the
final status; runs used bounded foreground processes and a private temporary
directory. This oracle exercises only the standalone helper, not production
layout, Gekko replay, required mutation witnesses or native painting. The
verification gate remains incomplete and fail-closed; no manifest was written.
The aggregate verification belongs to the next workflow node.

# Evidence directory read failure control

The incomplete gate now reports an evidence-directory inspection error and
returns failure if directory enumeration raises an OS error. An independent
negative control injects a permission error and confirms the directory remains
empty. All eight gate controls passed (exit 0):
`.raven/widgets-tests/gate-read-failure.log`.

`mise run test` exited 1: four sprite-cache tests reported
`gputest.init: Unavailable`. The complete foreground transcript and final
status are in `.raven/widgets-tests/suite-gate-read-failure.log`. The
underlying native failure remains unidentified. The production paths and
required replay, mutation, native, and benchmark evidence remain incomplete;
the gate cannot issue a manifest. The aggregate verification is reserved for
the next workflow node.

# Latest intersection membership control

An independent pointwise oracle exhaustively compares the half-open intersection
helper with membership in both inputs over small integer bounds, including
reversed and empty rectangles. It also checks commutativity and canonical empty
output. The focused widget run passed 28 tests (exit 0):
`.raven/widgets-tests/intersection-membership.log`. Seven existing gate controls
passed (exit 0): `.raven/widgets-tests/intersection-gate.log`.

`mise run test` exited 1 at sprite-cache: four tests reported
`gputest.init: Unavailable`; the underlying initialization failure remains
unidentified. Complete output and exit status are in
`.raven/widgets-tests/suite-intersection-membership.log`. Runs used bounded
foreground processes and a private temporary directory. This helper is not
connected to production staging or painting; this test does not supply the
required production mutation, replay, native or benchmark evidence. The
verification node owns the aggregate command, and the placeholder gate remains
fail-closed with no passing manifest.

# Latest lifecycle fault control

An independent allocator fault control rejects the first initialization allocation,
checks that the handle remains uninitialized and reusable, then retries and closes
twice while checking tracked allocations and invalid frees. This covers initial
state ownership only; it does not exercise staged transactions or GPU resources.
The focused widget run passed 26 tests (exit 0):
`.raven/widgets-tests/lifecycle-fault.log`. The existing gate controls passed
(exit 0): `.raven/widgets-tests/lifecycle-gate-controls.log`.

`mise run test` exited 1 with four sprite-cache tests reporting
`gputest.init: Unavailable`: `.raven/widgets-tests/suite-lifecycle-fault.log`.
The underlying native initialization failure is not identified. All three
commands ran in the foreground with bounded timeouts; logs include final status.
The aggregate verification remains reserved for the next node. The gate remains
fail-closed, and the production state, rendering, replay, mutation and native
evidence required by the design are incomplete. No manifest or native pass is
claimed.

# Latest gate command-line controls

Added a subprocess control for the actual `check.py` entry point. It verifies
that an empty evidence directory yields a nonzero process status and remains
empty, and that a pre-existing manifest is rejected and preserved. The seven
gate controls passed (exit 0): `.raven/widgets-tests/gate-cli-controls.log`.
These controls do not implement the required production mutation witnesses or
validate a passing evidence manifest. The gate remains an incomplete,
fail-closed placeholder.

`mise run test` exited 1 at sprite-cache: four tests reported
`gputest.init: Unavailable`; the underlying initialization failure remains
unidentified. Complete output and final status are in
`.raven/widgets-tests/suite-gate-cli.log`. Both commands ran in the foreground
with bounded timeouts and a private temporary directory. The aggregate
verification remains reserved for the next node, and no native pass or
manifest is claimed.

# Latest independent pixel-box checks

Added a two-dimensional comparison of converted pixel-box membership against
independent scaled pixel-center inequalities at both supported scales, with
empty, clipped, touching and fractional boundaries. A separate assertion checks
that horizontally separated intervals remain separated after conversion. These
exercise the private geometry helper, not production painting or the Lean oracle.

The focused widget run passed 24 tests (exit 0):
`.raven/widgets-tests/pixel-box-independent.log`. The six existing fail-closed
gate controls passed (exit 0): `.raven/widgets-tests/gate-controls-pixel-box.log`.
They are not the required production mutation witnesses. `mise run test` failed
(exit 1) because four sprite-cache tests reported `gputest.init: Unavailable`:
`.raven/widgets-tests/suite-pixel-box-independent.log`. Commands ran in the
foreground with 300-second timeouts and a private run directory. The full
verification command remains reserved for the next node. The gate is still a
fail-closed placeholder; production state and painting, vectors, Quint replay,
native evidence, mutation comparisons and benchmark evidence remain missing.
No manifest or native pass is claimed.

# Earlier independent signed rounding checks

Added cases immediately below, at, and immediately above positive and
negative half-tick ties, including -1.5 ticks. These check the standalone
coordinate helper against the approved ties-toward-positive-infinity rule;
they do not establish production layout behavior.

The focused widget run passed 23 tests (exit 0):
`.raven/widgets-tests/signed-ties.log`. The six fail-closed gate controls
passed (exit 0): `.raven/widgets-tests/gate-controls-signed-ties.log`.
These controls do not exercise the required production mutations.
`mise run test` failed (exit 1): four sprite-cache tests reported
`gputest.init: Unavailable`; complete log:
`.raven/widgets-tests/suite-signed-ties.log`. Commands ran in the foreground
with 300-second timeouts and a private run directory under the resolved build
root. The verification command is reserved for the next node. The gate is
still an incomplete fail-closed placeholder and cannot produce a manifest;
production state, painting, replay, native evidence, mutation comparisons and
benchmark evidence remain missing.

# Earlier independent row-envelope checks

Added cases for exact upper endpoint limits and one-tick overflow on each
axis, empty rows at domain extremes, origin and metric error precedence,
fractional metric rounding, padding, gaps, maximum height and reordered
metrics. These exercise the private helper only, not published layout.

The focused widget run passed 21 tests (exit 0):
`.raven/widgets-tests/row-boundaries-final.log`. The six fail-closed gate
controls passed (exit 0): `.raven/widgets-tests/gate-controls-row-final.log`.
They are not the required hit-edge and stale-activation mutations.

`mise run test` failed (exit 1) at the sprite-cache task: four tests reported
`gputest.init: Unavailable`. Complete log:
`.raven/widgets-tests/suite-row-boundaries.log`. All commands ran in the
foreground with 300-second timeouts and a private run directory under the
resolved build root. The verification command remains reserved for the next
node. The gate remains a fail-closed placeholder; production state, painting,
replay, native checks, mutation comparisons and benchmark evidence are missing.
No manifest or native pass is claimed.

# Earlier independent geometry checks

Added checks for nearest-tick coordinate rounding across negative and positive
values, including ties, upward metric rounding, domain rejection, and exact
rectangle endpoints for empty, fractional, negative and extreme coordinates.
These exercise the standalone helpers, not widget layout or rendering.

The focused widget run passed all 18 tests (exit 0):
`.raven/widgets-tests/layout-independent-latest.log`. The six existing
fail-closed gate controls passed (exit 0):
`.raven/widgets-tests/gate-controls-latest.log`. These controls are not the
required production hit-edge and stale-activation mutations.

`mise run test` failed (exit 1): four sprite-cache native tests reported
`gputest.init: Unavailable`; complete log:
`.raven/widgets-tests/suite-layout-independent.log`. The commands were run in
the foreground with 300-second timeouts and a private run directory under the
resolved build root. The aggregate verification is reserved for the next node.
No manifest or native pass is claimed; the missing production implementation,
replay, mutation comparisons, and other evidence remain blockers.

# Test status

The independent pixel interval test now compares half-open membership with
integer pixel-center inequalities at both scales, including empty intervals,
ties, and both boundaries of targets of widths 1, 8 and 16384. The targeted
widget run passed 14 tests (exit 0): `.raven/widgets-tests/pixel-interval-final.log`.
An initial run failed on test syntax, which was corrected; its complete log is
`.raven/widgets-tests/pixel-interval-independent.log`. The gate negative controls
passed (exit 0): `.raven/widgets-tests/gate-controls-interval.log`.

`mise run test` failed (exit 1) at sprite-cache: four native tests reported
`gputest.init: Unavailable`; `.raven/widgets-tests/suite-interval.log` contains
the complete output. The suite ran while the test syntax was corrected and
stopped before the widget tests. These foreground commands used bounded
timeouts and a private run directory under the resolved build root. This test
checks the helper only, not production painting or the required mutation
witnesses. The verification command remains reserved for the next node; the
gate remains incomplete and no manifest was written.

The gate controls now also reject hidden partial evidence and dangling symlinks,
preserve existing content, and confirm that repeated attempts with an empty
directory cannot produce a manifest. All six in-process controls passed (exit
0); complete log: `.raven/widgets-tests/gate-controls-hidden.log`. These do
not invoke the reserved verification command or exercise production mutations.

`mise run test` failed (exit 1) at the sprite-cache task: four tests could not
initialize the GPU fixture (`gputest.init: Unavailable`), so the full suite and
native widget evidence are not established. Complete log:
`.raven/widgets-tests/suite-gate-controls.log`. Both runs were foreground,
bounded, and used a private temporary directory under the resolved build root.
The production state, painting and required replay, mutation, hardware and
benchmark stages remain absent; `check.py` still fails closed without a
manifest, and aggregate verification remains reserved for the next node.

The latest independent validation test checks that validation preserves caller-owned
item and row values and detects a duplicate ID across an intervening empty row,
including a disabled item. The targeted run passed all 11 tests (exit 0):
`.raven/widgets-tests/validation-ownership.log`. The four existing fail-closed
gate controls passed (exit 0): `.raven/widgets-tests/gate-controls-ownership.log`.
These are validation and gate controls only; they do not establish allocation
counts, frame ownership, or the required production mutations.

`mise run test` exited 1 at the sprite-cache task: four tests reported
`gputest.init: Unavailable`; `.raven/widgets-tests/suite-ownership.log` contains
the complete output and exit status. The suite did not establish a native pass.
The commands ran in the foreground with 300-second timeouts and a private run
directory resolved via `scripts/odin_paths.py`. The aggregate verification was
not invoked here. The harness remains an incomplete fail-closed placeholder, and
the missing production stages listed below remain blockers.

The implementation and independent verification remain incomplete. This is not approval for the workflow gate.

The latest gate controls check that an incomplete gate reports every missing stage and leaves an empty evidence directory untouched, and that a pre-existing purported passing manifest is neither accepted nor overwritten. These are in-process negative controls, not production mutations. Four gate tests passed (exit 0): `.raven/widgets-tests/gate-controls-preservation.log`. The targeted widget validation run passed all 10 tests (exit 0): `.raven/widgets-tests/validation-preservation.log`. `mise run test` failed (exit 1): four sprite-cache tests could not initialize the GPU fixture (`Unavailable`); the complete transcript is `.raven/widgets-tests/suite-preservation.log`. The suite stopped at that task. Runs were foreground, bounded and used a private temporary directory; logs record command and final status. The aggregate verification command remains reserved for the next node, and the gate still cannot produce a manifest.

`validation_test.odin` checks implemented input validation: duplicate labels with distinct IDs, cross-row duplicate and zero IDs, validation precedence, viewport and coordinate boundaries, empty rows and clips, valid Japanese and replacement characters, malformed UTF-8, all specified hard breaks, and NaN and infinity for viewport, origin and clip. It also checks constructor and disabled-copy values. The expected results follow the design contract. These tests do not exercise rendering, input capture, ownership, or external clients.

A foreground targeted run of `mise exec -- odin test odin/widgets` completed with exit status 0: `.raven/widgets-tests/validation-independent-rerun.log`. An initial run failed due to a syntax error in the new test, corrected before the passing run: `.raven/widgets-tests/validation-independent.log`. Logs contain the command, working directory, output and final status. Runs used a private temporary directory under the path resolved by `scripts/odin_paths.py`, with `ODIN_BUILD_ROOT=/private/tmp`. Xcode reported cache and file event warnings.

`check_test.py` independently checks that missing, relative, nonexistent, file, nonempty and symlink evidence paths are rejected, and that even an empty directory cannot receive a manifest from the incomplete gate. It invokes `main` in process, not the verification command. Its final foreground run passed (exit 0): `.raven/widgets-tests/gate-controls-final.log`. These are gate negative controls, not the required production hit-edge and stale-activation mutations.

`mise run test` failed (exit 1) in the sprite-cache task: four native tests reported `gputest.init: Unavailable`. Complete log: `.raven/widgets-tests/suite.log`. It ran while the test syntax correction was being made and stopped before establishing a complete suite result. A native hardware pass cannot be inferred.

`check.py` is a deliberately failing placeholder: it validates the evidence directory and never writes a manifest. The workflow reserves its invocation for the verification node, so this node has not run it. It is not the required verification harness. Replace it with real stage execution and evidence before expecting a pass; do not remove the fail-closed behavior until all stages are implemented.

Missing: the remaining independent Lean proofs and keyed vectors, Quint model and production replay, debug and speed external consumers, dependency checks, native Metal readback and pixel assertions, transactional fault tests, hit-edge and stale-activation mutation controls with clean/restored comparisons, and allocation/submission benchmarks. No production mutation control or native hardware verification has been run. The workflow's aggregate verification has not been run. No fresh manifest or passing evidence is claimed.

The expanded Lean geometry proof and its axiom audit passed (exit 0): `.raven/widgets-tests/proof-adjacent-final.log`. A fresh `mise run test` failed (exit 1): `.raven/widgets-tests/suite-implementation.log`. Four sprite-cache native tests reported `gputest.init: Unavailable`; the suite stopped at that task. These logs include their command and final exit status.

The test node added independent validation cases for duplicate IDs on disabled, fully clipped items, scalar scan order when a hard break and malformed UTF-8 occur together, and row-major precedence between an earlier invalid label and a later duplicate. The targeted Odin test passed (exit 0): `.raven/widgets-tests/validation-scan-final.log`. The existing gate negative controls passed (exit 0): `.raven/widgets-tests/gate-controls-scan-final.log`. The required `mise run test` failed (exit 1): `.raven/widgets-tests/suite-test-node.log`; four sprite-cache native tests reported `gputest.init: Unavailable`, so the remaining suite was not established. Each log records the command, working directory and final exit status.

These additional validation cases do not supply the missing production gesture, hit-edge or stale-activation mutation evidence. The verification harness remains a fail-closed placeholder, and the workflow verification command was not run by this node.

The latest independent additions cover valid UTF-8 scalar boundaries and malformed overlong, surrogate, out-of-range, continuation and truncated sequences, plus first-failure precedence across rows. The targeted Odin tests passed (exit 0): `.raven/widgets-tests/validation-boundary-final.log`. The gate negative controls passed (exit 0): `.raven/widgets-tests/gate-controls-boundary-final.log`. `mise run test` failed (exit 1): `.raven/widgets-tests/suite-boundary-final.log`; four sprite-cache native tests reported `gputest.init: Unavailable`, and the suite stopped there. These foreground runs used a private directory under the path resolved by `scripts/odin_paths.py` with `ODIN_BUILD_ROOT=/private/tmp`; logs record the command, working directory, absolute log path and final status.

The new tests cover only the implemented validation contract. They do not establish the required hit-edge or stale-activation mutations, native rendering, production replay, or a complete evidence harness. `check.py` remains fail-closed and the aggregate verification command was not invoked here.

The latest independent validation cases cover inclusive clip-extent and scaled-viewport limits, over-limit horizontal and vertical clip extents, empty clips, and zero-ID/duplicate-ID/invalid-text precedence. `mise exec -- odin test odin/widgets` passed (exit 0), with the complete transcript in `.raven/widgets-tests/validation-extent.log`. The existing gate negative controls passed (exit 0), with transcript `.raven/widgets-tests/gate-controls-extent.log`. These controls do not substitute for the required production mutations.

The required `mise run test` failed (exit 1): four sprite-cache tests could not initialize the GPU fixture (`Unavailable`); see `.raven/widgets-tests/suite-extent.log`. Commands ran in the foreground with bounded timeouts and a private run directory. No aggregate verification was invoked and no manifest was written. State, painting, executable proof vectors, Quint replay, hardware readback, mutation comparisons, and benchmark evidence remain missing; the fail-closed placeholder is not a complete verification harness.
# Independent event controls

Two same-package tests exercise the production State through Gekko. Literal
coordinates derived from the specified padding and metric check the excluded
right edge, an outside release, and an orphan second release. A separate
gesture disables and re-enables the captured ID, checks that the old arm is
not revived, and verifies that a fresh gesture activates at generation 3.
These tests do not constitute the required isolated production mutations or
the Quint replay; they also do not exercise painting or native readback.

The focused widget suite passed 51 tests, exit 0:
`.raven/widgets-tests/event-independent-final.log`. Eight fail-closed gate
controls passed, exit 0: `.raven/widgets-tests/event-gate.log`. The required
`mise run test` exited 1 after four sprite-cache tests reported
`gputest.init: Unavailable`: `.raven/widgets-tests/event-suite-final.log`.
The underlying initialization failure is not established. These are complete
foreground logs with final statuses and bounded timeouts; temporary files
used a private run directory under the resolved build root.

The last aggregate transcript, `.raven/widgets-workflow.log`, exits 1 at the
incomplete gate. Painting, the external consumer, Quint and replay, executable
Lean vectors, isolated mutations, benchmark and native evidence remain
missing. `check.py` remains fail-closed and no manifest or native pass is
claimed. Aggregate verification belongs to the next workflow node.

