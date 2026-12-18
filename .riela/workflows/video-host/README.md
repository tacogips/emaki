# Playing inline movies in the live Emaki editor

Start from cf39bf5. Use odin-coding, odin-package-design, raven-lean and
raven-quint. Use pinned dependencies, no network or git writes. Keep
generated artifacts in Raven home. Never change the verifier, workflow,
submodules, existing tests or test thresholds. Do not launch windows
outside supervised tests. No platform code, raw Metal handles, extra
decoder, CPU readback in production, duplicate renderer or new dependency.

## Observable outcome

Opening an ordinary rich editor window with a video attachment must show
the moving movie in its text slot. Use the existing editor_video attachment,
transport controls, clock and AVFoundation decode. Currently draw_video in
odin/editor_video/paint.odin paints a thumbnail and controls, while the
ordered composer in odin/video_pass has a separate opt-in consumer.
Wire real playback into the native host, including play, pause, seek,
scroll clipping, editor focus, undo, redo, removal and safe window close.
Keep the normal text and image path functional. No browser. Audio is outside
this visual change. Do not claim a working window from a standalone Movie
or region demo. Keep app code independent of vendor internals.

## Ownership and scope

Read odin/video_pass/{design,implementation}.md and editor/binding.odin,
odin/editor_video/{design.md,bindings.odin,region.odin,paint.odin},
odin/rich_editor/{draw,window,panel}.odin, rich_paint and the actual Gekko
window frame, commit and settlement hooks. Check the real ordering and
reentrancy of callbacks. Design a narrow, opt-in, acyclic host seam.
Production code belongs in odin/video_host. The implementation step may
also extend odin/rich_editor and odin/editor_video with the smallest
necessary hooks and adapt odin/video_pass/editor. Do not fork lower-level
logic or change the reviewed pass protocol. All other steps write only
under odin/video_host. Keep existing consumer behavior and evidence valid.
If the pinned framework cannot express a required lifecycle fact, record
the precise missing hook in design.md and fail design review. Never infer
submission from a draw callback returning true.

Reuse resident frames. Resolve each visible movie once before pass entry.
Keep text, fallback media, matte, decoded pixels, poster and controls in
order on the same command and encoder. No decoder work or acquisition
inside the pass. No per-frame pixel copies. Never keep borrowed handles.
Carry the exact frame, surface identity, host lifetime, batch token and
layout and damage generations through precommit, submission, terminal
completion and abandonment. Handle rejection and partial errors after
ownership transfer, stale callbacks, delayed completion, lost tokens,
failed GPU commands and teardown. Retire once. Only publish current,
terminal, successful placements. Preserve finite reading credits and
release order. No forced release of unproven work, no hangs or busy waits.

## Acceptance

Astra writes design.md, proofs/VideoHost.lean and host.qnt first. Neon
reviews all three against the real callers and the exact ownership rules.
Prove nontrivial safety properties for publication and exclusive retirement,
including stale identities and non-success outcomes. Model actual reachable
failure interleavings in Quint with invariant safe. No sorry or extra axioms.
Changed contracts need fresh proof and review.

Ember implements, then a separate Ember step writes independent tests.
Supply implementation.md, tests.md, consumer/main.odin, replay/main.odin
and controls.py. Read verify.py. Use relative imports for Raven replay.
Replay every step against real production decisions and compare observable
state, including refusals. Do not copy the transition function into replay.
The command runs 100 traces, both compiler modes, baseline suites and a
consumer with Metal API Validation. Fail on any diagnostic or missing case.

Exercise the production host path with a generated H.264 movie, actual
decode, real GPU disposition and independent pixel readback. Use the
existing fixture generator and study video_pass/editor/movie_test.odin.
Verify two distinct frame times including seek, clipping, occlusion,
fallback paint, repeated placements, controls, edits in flight, stale
settlement and drained close. Include a bounded native-window smoke using
the same integration as the public API. Exit nonzero on a discrepancy.
Print VIDEO_HOST_CONSUMER_OK alone only after all checks.

controls.py receives a fresh evidence directory. Record complete logs,
directed reachable witnesses, independently evaluated Lean vectors and
actual Odin comparisons. Reject a corrupted trace for the expected field.
Require clean baseline, targeted failing mutation and restored baseline
for stale publication and double retirement. Never count build errors,
unrelated failures or timeouts as successful controls. Print
VIDEO_HOST_CONTROLS_OK alone only after success. Neon audits the full
change against cf39bf5, including all production hooks, evidence and logs.
Read .raven/video-host-verify.log and review.md on retries.

### Supervised acceptance protocol

The coordinator runs the consumer without arguments for the offscreen
oracle and again with `--live` in a separate process with a 60-second
deadline. Implement both modes in consumer. Normal mode retains the
VIDEO_HOST_CONSUMER_OK contract above. The live invocation must use
video_host.run_window, a real panel and the generated local movie. No
activation override, desktop capture, global input or user files. Use the
reviewed service callback for control hits and close. The live mode must
fail on any missing condition, including a missing focus/input path,
fallback-only frames, service failure, timeout, unreleased loans or a
failed window result. Use real terminal published Display_Stamp.slot
values from two distinct decoded times on the same attachment. Finish
retirement and detach, then print exactly one evidence line of this form
with actual unsigned decimal values replacing the placeholders.

    VIDEO_HOST_WINDOW_OK first=<slot> second=<slot> submitted=<count> finished=<count> failed=0 detached=1

The submission count must be at least two and all commands must finish.
Keep other diagnostics separate. Only the supervised verifier may open a
window. Offscreen evidence by itself cannot satisfy live acceptance.
