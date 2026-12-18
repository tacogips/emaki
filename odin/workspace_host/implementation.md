# Workspace host implementation status

Configuration validation now rejects an empty pane list before allocating, as
required by the frozen public contract. The allocation rollback tests retry
with their original nonempty configurations, and the destroy-busy test uses
an owned pane. These changes have not been compiled or executed. The latest
verification still stops at the missing consumer directory; this change does
not resolve that failure. Its dependency check exited 2, and the overall
verifier exit status was not recorded in the complete log at
`~/.builds/raven/emaki-3a6fb8a01c60403a/workspace-host-verify.log`.

The portable `decision` package contains the focus, capture, visibility and
two-slot retirement transitions. The Darwin package has partial Code,
Document, Rich and Draw adapters and shared pane geometry. Workspace
initialization now unwinds owned strings and previously initialized pane
boxes on failure, clears the workspace for retry, and uses fixed storage for
initial title selection. The caller must keep the workspace and its allocator
alive at a stable address until detached and destroyed.

This implementation is incomplete. In particular, the Diagram adapter,
window attachment and native input/IME lifecycle, runnable consumer,
offscreen and live drivers, differential vectors, Quint replay and executable
mutation controls are not present. Existing adapters and routing have not
been compiled or validated; their presence does not establish the design's
rendering, input, retirement or shutdown guarantees. Reader and Catalog's
shared source, scanned images and OCR, Stream, and embedded video/PDF remain
open integration stages.

The portable decision transitions reject invalid visibility tiers, cap ticket
serials at the largest value representable by the signed `int` finish argument,
count retirement without signed integer conversion, and skip absent keys in
fallback selection. A boundary test covers issuance and retirement of the last
representable ticket. Drawable metrics reject either zero pixel axis, matching
the existing independent boundary vectors. These edits have not been executed.

Focus now verifies the controller snapshot after selecting the column and
stack member, and returns Stale if it cannot confirm the requested pane.
Focus notifications come from the host focus callback, using the observer's
own context, rather than being emitted a second time by the focus command.
Repeated gain callbacks are suppressed until a loss has been observed.
These changes are uncompiled and require verification alongside the missing
native lifecycle.

The design review records a prior successful Lean audit and Quint check for
the frozen contract. Those results cover the mathematical contract and model,
not these native adapters. This implement step did not execute commands, as
required by the workflow. The latest separate verification log is
`~/.builds/raven/emaki-3a6fb8a01c60403a/workspace-host-verify.log`.
Its Lean audit and Quint check exited 0; the dependency check exited 2 because
`odin/workspace_host/consumer` is missing. The separate verification step must run all
checks in `.riela/workflows/workspace-host/verify.py`, along with `mise run
test`; all are pending. The required live and offscreen gates cannot pass
until the missing consumer and lifecycle are implemented.

The pane destroy callback now rejects a callback whose host ID does not match
the current box. A regression case checks that a stale ID leaves the box and
destroy count untouched. This change is uncompiled and its test is pending.
The latest verification log ends at the dependency failure (command exit 2);
it does not record the overall verifier exit status. No new commands were run
in this file-edit-only step.

Focus lookup no longer aliases a stable key to a positional index, and focus
rejects closed panes or an inconsistent host attachment instead of selecting
them as pre-attach panes. A regression case covers the stale index and closed
pane. This change and its test have not been executed.

Title lookup now excludes closed, destroyed and inconsistent pane boxes from
its pre-attachment rows. A regression case covers fallback after a close and
the empty result after the last close. Attached display-order lookup after
reordering remains unimplemented. This change and its test are unexecuted.
