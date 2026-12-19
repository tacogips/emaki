# Editable PDF window design review

**Decision. Approved for implementation.**

The revised design resolves both findings from the previous review. The production bridge gathers visible demands before provider work, and checked editor preparation consumes a current layout. Steps 5 and 6 now require a fresh layout and ordered demand comparison after provider callbacks, before opening a rich frame. Exact key, page and raster dimensions govern reuse. A same-key scroll that exposes a PDF discards the first candidate and gets one owner-service retry. The projected Quint cases cover that retry, exhaustion and simultaneous GPU failure. The Lean predicate checks demand equality and GPU precedence. See `odin/pdf_bridge/bridge.odin:497` and `odin/rich_editor/frame.odin:29`.

The offscreen boundary is feasible with the current Gekko pin. `window.run` accepts the backend; `window_frame_cycle` calls attach, publishes the submission count and invokes commit, or abandons without advancing the count. Gekko checks terminal accounting before host close and releases the renderer afterward. The fixture exposes separate command capture, nonblocking commit, wait and discard operations. The design uses those operations and leaves editor pin settlement to the ordinary host completion path. See `vendor/gekko/window/appkit.odin:143`, `vendor/gekko/window/session.odin:609`, `vendor/gekko/window/session.odin:702` and `vendor/gekko/gputest/command.odin:285`.

The generic editor boundary, one-slot admission, requested-epoch acknowledgment check and post-barrier settlement debt give the window explicit resource owners and failure dispositions. The plan covers partial init, missing resources, source replacement, failed GPU work and close. For the completion cases, check the incarnation captured for the completion event against the current reservation. The current callback writes to reusable slot storage, so reading the slot's current incarnation alone cannot exercise duplicate rejection. In the terminal-error fixture, verify the error reaches editor settlement as well as Gekko accounting, with publication tied to actual Metal termination.

## Verification evidence

The independent foreground chain exited 0. Lean, Quint typechecking, all 12 directed Quint cases and the existing Odin consumer compile check passed. The TypeScript simulation reported no violation for 500 samples of up to 40 steps with seed 12345. The active and configured Raven paths both resolved to `/Volumes/Samsung SSD/builds/raven/emaki-ee57fe2815397044`. Review used read access to that target and a private scratch directory under `/private/tmp`. Mise reported a cache write warning. [Complete verification log](design-demand-review-checks.log)

The focused mise task, production replay, Metal acceptance run and full regression suite are implementation-stage gates.
