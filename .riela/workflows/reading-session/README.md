# Finite sessions for read-only native panels

Read AGENTS.md and the Odin coding, package design, Lean and Quint skills.
Read odin/rich_editor/{reading,window,frame}.odin, the associated tests
and the Gekko window lifecycle. Work only in odin/rich_editor and
tests/reading_session. No vendor edits, new dependencies, workflow edits,
commit or push. Use checkout-specific scratch as in AGENTS.md and Raven
home for evidence. Review all prior findings and logs on retries.

A reader embedded in a desktop application must be able to advance to
the next section after a frame has actually completed, then close safely
and return control to the caller. Supply a small public Odin API supporting
a finite sequence of Reading_Key actions and an explicit close after the
last settled frame. Preserve the interactive run_reader path. Keep document
types, chapter policies, CLI options and file handling outside Emaki.
Prefer a separate reading_session.odin with minimal hooks into existing
host paths. Never expose Metal, GPU resources or mutable Host internals.

Use the same production window, read-only key handler, damage tracking
and settlement paths as ordinary reading. Distinguish submitted, completed,
failed and abandoned frames. A wakeup, a queued draw or a stale completion
cannot satisfy the next presentation. Coalesce redraws correctly. Handle
no-op keys, actual panel replacement, resize and early user close. No busy
waits, simulated frame counters or sleeps as evidence. Bound action count
and wall time. Specify handling of focus loss and user input. Fail closed
on insufficient evidence, timeout, handler failure, device errors or
unsafe teardown. Report success separately from safety to release. Respect
panel ownership and callback reentrancy. Do not introduce polling, new
allocations per frame or behavior changes in uninstrumented readers.

Design and prove relevant progress accounting and stale-event safety in
tests/reading_session/Session.lean. Exercise differential vectors against
the real Odin decisions. Model the protocol in Quint including abort,
failure and out-of-order events. Replay named and random traces using the
Rust evaluator (--backend rust) against production transitions. Require
a passing pristine run, one exact mutation failure, then restored success.

Write tests/reading_session/check.py. It runs from the repository root
via mise exec -- python -B after building Raven. Run debug and speed tests
with allocation tracking, compile a public external consumer, run real
Darwin windows with Metal validation and a bounded watchdog, replace
Japanese text through the production Reading_Handler, verify exact action
order and settled frames before return, run another window, test failure
and cleanup, and exercise ordinary key mapping. Never skip unavailable
native checks. Log commands and exit codes. Keep pending evidence explicit.
Implement the next unfinished requirement on each retry.

Write manifest.json under READING_SESSION_EVIDENCE only on success.
Set complete true, failures and skipped to empty arrays and stages to a
mapping with exactly lean, vectors, quint, replay, debug, speed, consumer,
native, mutations. Each value names a distinct nonempty relative log.
Inspect .raven/reading-session-check.log on retry. Separate regression
commands run the existing rich editor and package checks.

Protect the live checkout and its nested repositories. Never remove or replace
the workspace, .git, .riela, .raven, or vendor directories. Do not use recursive
cleanup on paths derived from the working directory. For cleanup use only a
private temporary directory created for that invocation under the hashed Odin
build root. Preserve prior run logs. If the checkout is incomplete, stop and
report the missing paths without attempting checkout repair.

### Focus ownership

Gekko fronts the window at startup. Until the first effective focus event,
wait with the original deadline running. Never call AppKit activation or
window ordering from the session timer, service, or callbacks. A focus
loss after activation must still interrupt the session. Keep the test
launcher's single handoff and reject evidence obtained by repeated
activation, simulated focus, or retrying until a foreground run passes.

### Verification execution

The verify command node executes the full gate after the agent steps.
Do not duplicate full builds or launch native windows inside a sandbox.
Use previous verification logs for diagnosis. Never override Raven home
or create fallback binaries, logs or test directories in the source tree.
Only a fresh command-node run and the reviewer's approval can pass a change.
