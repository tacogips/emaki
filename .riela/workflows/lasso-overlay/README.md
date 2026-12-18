# Reusable freehand selection overlay

Work only under odin/lasso_overlay. Use Odin dev-2026-12 and the checkout's
pinned Gekko and Raven. Keep artifacts under Raven home. Read AGENTS.md,
the Odin coding and package design skills, and the Raven Lean and Quint skills.
The coordinator owns commits, app integration and reruns. Never edit other
packages, dependencies, tool settings, workflow files or the evidence gates.

## Historical behavior and current code

Read the following at commit 6937479572a8e8fa83aecd514469fa73a44d409d using git show
during design and review. Record the cases in design.md so file-only workers
can implement from the approved contract.

- crates/emaki-gpui/src/kit/lasso_overlay.rs and lasso_surface.rs
- impl-plans/completed/gpui-port-10-lasso-overlay.md
- crates/emaki-core/src/lasso.rs and crates/emaki-core/tests/lean_oracle/stream_lasso.rs

Inspect odin/lasso, its layout adapter, odin/rich_layout, odin/document_view,
odin/document_host/lasso.odin and odin/document_host/native/overlay.odin.
Identify existing behavior and reuse it. Preserve capability without porting
the GPUI signatures. The document host already paints stroke segments but
lacks the generic live hit preview. Design a reusable overlay with a concrete
rich layout consumer that works outside that host. Explain how the document
host can adopt its rendering without a second input state machine.

## Deliverable

- Use the existing lasso controller and lasso/layout adapter. Accept borrowed
  revisioned layout targets and snapshot data, finite viewport transforms,
  down/move/up, Escape, replacement, delayed publication and distinct frame
  ticks. Keep pointer ownership and cancellation explicit. Reject stale tokens
  across reuse. After release retry for at most two actual frames. Duplicate
  callbacks and early publications never spend or reset that deadline.
  Emit exactly once with geometry and text from the same revision. Document
  who destroys the selection. No retained borrowed pointers beyond their lifetime.
- Draw an open freehand stroke and translucent hit boxes from the current
  polygon using core hit semantics. Preserve order, clipping and logical size
  under translations and Retina scale. Preview never commits selection or
  exposes stale hits. Bound work and memory, reuse storage, reject overflow
  and allocation failure without publishing partial geometry. Include a path
  for an external controller's stroke so existing hosts need no duplicate state.
  Encode through vendor/gekko/gpu only for GPU operations in production.
  Keep shader, Metal and AppKit implementation in Gekko. No raw handles,
  copied shaders, private imports or new third-party dependencies.
- Prove the new invariants in proofs/LassoOverlay.lean and model real
  transitions in overlay.qnt with invariant safe. Include pending publication,
  missed snapshots, duplicate tick, replacement and terminal silence. Connect
  Lean vectors to executable Odin decisions. Use public operations for the
  replay and compare model outputs and state at every step. Test directed
  boundary cases separately from randomized replay. A model that merely
  restates inputs cannot establish these properties.
- Test both debug and speed with independent assertions for preview, exact
  selection, clipped and degenerate geometry, large coordinates, malformed
  input, failure atomicity, allocator ownership and resource teardown.
  The external consumer under consumer/ imports emaki:lasso_overlay, exercises
  real rich layout text and a mixed target frame through the layout adapter,
  and reads back actual rendered stroke, preview, outside and cleared pixels
  at 1x and 2x using Gekko's public test facilities with Metal validation.
  Print LASSO_OVERLAY_CONSUMER_OK once only after all checks pass.
- controls.py receives a fresh directory as its only argument. Keep private
  copies there. Require successful baseline and restored runs around mutations
  of deadline, revision handling and preview geometry. Require each altered
  run to fail at its exact witness. Compiler, environment and harness failures
  never qualify. Print LASSO_OVERLAY_CONTROLS_OK only after all checks pass.
  Use the checked-in verifier as the authoritative command list. Do not use
  machine paths. On retries inspect .raven/lasso-overlay-verify.log and review.md.
  Review must examine fresh native evidence, traces and the actual diff.
