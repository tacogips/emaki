# Native Emaki workspace

## Returning from implementation review

On every implementation retry, read `odin/workspace_host/review.md` before
choosing work. Check the reported files against the current checkout.
The original consumer creation and syntax repairs are complete once both
Odin checks pass. A verified command run followed by a rejected review
requires changes to address the outstanding findings, even when there is
no failing command.

For the implementation step, start with the first unresolved production
finding. Trace it from the installed hooks in `native.odin` through the
actual event or lifecycle callbacks. For capture, compare the native press
and strip observation with the decision token independently. For teardown,
follow deferred permission through the last retirement. Implement the
missing behavior before repeating control runs. Keep the frozen contract
and the scope below. Record the changed production entry points and any
remaining findings in `implementation.md`. A report, a rerun of passing
commands or a change to expected output alone cannot resolve a defect.

For the test step, exercise the changed path through its public boundary
and retain a regression that distinguishes the previous behavior. Review
must still assess every outstanding item and independent verification
must still pass. The separate verify step owns long-running controls.
If an agent cannot write to the Raven build directory, leave the controls
to that step and continue with allowed source edits and type checks.
Do not create extra scratch trees under package directories.

## Scope and acceptance

Read AGENTS.md and the Odin coding, package design, Raven Lean and Quint skills. Compare the pinned 6937479572a8e8fa83aecd514469fa73a44d409d crates/emaki-gpui/src/app.rs and demo fixtures with odin/strip_window, strip_controller, editor, editor_scene, document_view, document_host, rich_editor, rich_paint, drawing_view, diagram_presenter, diagram_view, vim_status and highlight. Use Git history as reference only. No Git mutations, vendor or workflow edits, new dependencies, network, private files or OS settings. Write under odin/workspace_host. Keep evidence under Raven home and use checkout-specific scratch. Do not edit other running workflows.

Implement the central workspace assembly and the five core panes in a single live Gekko strip window. Deliver a reusable production package and a runnable consumer, defaulting to a useful interactive workspace. Preserve the separate mac editor entry point. The strip example currently alternates simplified panes. Use actual Emaki components and production rendering, never captured screenshots or text-only stand-ins. Keep app choices in the consumer, lifecycle and input routing reusable. Use Gekko public graphics APIs. No Metal or AppKit imports outside Gekko. Prefer existing public draw operations and submission callbacks. If an essential lower API is unavailable, document the exact missing operation and minimal reproducer, do not fork a renderer.

Include Code with syntax inferred from an optional explicit UTF-8 file and Vim status, Document with scroll and selection, Rich with editing, undo and IME, Draw with pointer-driven persistent edits, and Diagram with the real demo flowchart (six elements and six connectors) and interactive navigation. Preserve --focus TITLE and deterministic fallback. Make panes discoverable and legible at narrow and wide sizes. Link actual input, capture, keyboard focus, visibility tiers, cache ownership, cancellation, in-flight retirement and shutdown. No implicit file writes. Document the extension points for Reader and Catalog sharing a source, scanned images with OCR, Stream and embedded video/PDF. These are separate integration stages and must remain open in the app.rs inventory until exercised together.

Freeze design.md, proofs/Workspace.lean and workspace.qnt on approval. Prove nontrivial executable invariants for focus and event ownership, visibility and retirement. Model races in Quint with init, step, safe and replay every transition and effect through production decisions. Test negative and allocation paths, cancellation, stale IDs, offscreen and reordered panes, resize and close with delayed GPU completion. Keep model code independent of the platform.

Follow verify.py. The same consumer must have two bounded modes in addition to normal interactive use. --offscreen executes production composition with Metal validation, checks independent frame samples for every pane at 1x/2x, clipping, interaction and focus changes, and prints WORKSPACE_HOST_CONSUMER_OK once on success. --smoke is launched by the supervisor. Open the actual window, drive real hooks for all five panes, check updates and retained state through switching, pan, blur and resize, then drain and close. Print WORKSPACE_LIVE_OK panes=5 submitted=N finished=N failed=0 released=5 exactly once with measured positive decimal counts after checking all witnesses. controls.py takes a private output directory, runs passing baselines, targeted stale-focus, wrong-visibility and early-release mutations at their exact assertions and restored passes, rejects unrelated or build failures and prints WORKSPACE_HOST_CONTROLS_OK once on success. No test imports in production. Keep evidence paths portable.
