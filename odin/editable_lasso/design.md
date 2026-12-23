# Editable lasso · proposed contract for Neon review

Design only. Approval precedes code, proofs and execution. Scope is the editable
part of the two GPUI lasso rows. Leave the inventory and immutable Document
route unchanged.

## Evidence and gap

At Rust revision `6937479572a8e8fa83aecd514469fa73a44d409d`,
`kit/lasso_surface.rs` pairs an optional revision and targets with a fallible
block read. In `code_editor.rs` and `rich_editor/view.rs`, both implementations
use live layout inputs, zero-based logical line IDs and line starts. They check
the requested revision and line bounds before returning the whole line.
Document uses a combined snapshot. Rich also fences its media rectangles by
revision. The supplied files do not establish the demo call site or the
internals of the shared Rust target builder.

`lasso_overlay.rs` mounts a full-size sibling over the surface. It subtracts
the bounds origin before rounding, tracks left drag through outside release,
focuses on down and handles Escape. It paints hit boxes at 25% opacity and
an open two-point-wide stroke at 90% opacity. Release tries immediately.
Publication can recover on a newer revision. Only next-frame callbacks spend
the two-tick budget. Missing touched text retries the entire extraction.
Generation and pending checks retire old callbacks.

Odin already has these decisions in `lasso/controller.odin` and extraction in
`lasso/extract.odin`. `document_host/publication.odin` checks lifetime, epoch,
generation, row revision, pass serial and combined revision. Its `lasso_retry`
checks lifetime and token before dispatch to document_view. The native viewer
tries publication before a prepared-frame tick. Keep that route and its
Option-drag policy. It owns a document view and cannot certify a live editor.
`lasso/layout.convert` already converts Rich targets but supplies no live check.

Workspace Code commits editor_scene geometry, then `code_draw` paints visible
engine rows in syntax fragments. Its layout fast path checks rectangles only.
Rich configures a Panel and encodes a custom paint operation. `rich_editor.view`
checks the built generation, viewport and live plan inputs. Neither pane
currently connects those draws to an editable lasso surface.

## Boundary and public use

One small `editable_lasso` package owns attachment identity, published storage,
capture and delivery. Import headless lasso and standard libraries only.
Keep projection with each painter. Workspace composes both and owns the
Gekko overlay. Rich exposes a checked Panel projection using rich_layout
and lasso/layout. Keep editor and rich_commands free of UI. Use existing
editor_scene commit/discard and engine getters. Add a typed committed geometry
query only if needed. No editor copy, parallel document host, second stroke
machine or dependency from a lower layer to workspace.

Proposed external sequence

1. Initialize the ordinary Workspace with Code and Rich specs. Call
   `attach_lasso(ws, key, sink)` for either pane. Return an opaque lifetime
   handle. Reject missing, unsupported or retiring panes. Default is disabled.
   Bind Code to that pane's actual user-editable `b.eng` and its own
   `engine_revision`, including zero. Expose that revision separately from
   the last frame so the consumer sees an edit before redraw. Bind Rich to
   its live Panel. Never
   accept a caller assertion of freshness or an arbitrary target list here.
2. After successful layout and draw, `lasso_frame(ws, handle)` returns a
   borrowed frame and stamp. `lasso_block_text(ws, stamp, id)` checks the
   same live owner again. Expose typed sample, cancel and prepared-frame
   operations shared by pane callbacks and offscreen consumers. Queries
   return absence before publication. Detach explicitly or at pane teardown.
3. Mount above editor content inside the body clip, below chrome. In enabled
   overlay mode route left down inside the content, captured moves and up
   through the existing pane offer, focus and release protocol. Preserve
   outside coordinates. Handle Escape only for an active stroke after normal
   key eligibility. Keep ordinary focus grants, Vim, IME, shortcuts, wheel,
   selection and unmounted routing intact. Never synthesize focus or edit
   the engine selection to display a hit. Blur or capture loss cancels.

## Publication invariant

A successful read or emission has one live attachment and one committed
publication. Its frame, snapshot and all touched strings belong to that
publication. A stroke's start revision is provenance only.

* Sample a nonreused lifetime, invalidation epoch, source revision, layout
  generation and pass serial. Include actual scroll, heightmap revision,
  font/shaper and style inputs, gutter, wrapping, bounds, clip, logical and
  pixel extents and scale. For Rich require Panel currentness including
  marked text, selection, media and viewport. Distinguish layout damage
  from caret blink. Compare exact values, never a hash alone.
* Revoke before source replacement, layout invalidation, metrics change,
  suspension or destruction. Recheck live inputs on every read and attempt,
  including edits without resize. A changed input returning to its old value
  cannot resurrect a stamp. Reattachment gets a fresh lifetime even at the
  same address and revision. Reject late draws and discarded stages.
* Stage targets and complete block descriptors together. Revalidate after
  preparation and commit by swap only on success. Issue a checked monotone
  surface revision for both lasso.Frame and Snapshot, distinct from the
  editor revision. Missing layout differs from a valid empty projection.
  Reuse unchanged publications. No layout, tokenization, conversion or full
  text scan on query, move, retry or unchanged redraw.
* Code takes row index, byte base, top and height from `engine_visible_rows`.
  Record the exact text slices, origins and advances used by `canvas_text`,
  including syntax gaps and plain fallback. Use the same Gekko shaped line
  stops within each slice for cluster boxes. Never infer x from byte count,
  measure every prefix or select an entire row for a partial hit. Exclude
  line numbers, caret and status. Fail publication on missing measurements.
* Rich uses `View.visible`, `View.media` and complete logical line bases
  from the matching text. Use `snapshot_to_targets` then `lasso/layout.convert`.
  Preserve visual order, repeated line IDs across wraps, non-composing runs
  and media IDs in their own namespace. Subtract line start exactly once.
  Reject invalid spans before saturating conversion. Return full line text
  without its terminator even when only a continuation is visible. Check
  oversized and out-of-range IDs before indexing. Use the live line index
  for valid offscreen reads.
* Work in logical body-local points. Intersect painted content with the
  actual pane clip, drop empty intersections and preserve the source bytes
  of partially clipped runs. Round signed samples after subtracting origin.
  Reject nonfinite or unrepresentable coordinates. Translate back once and
  let Gekko scale once. Draw clipped translucent `lasso.overlaps` hits and
  the open stroke after content, including after Rich custom encoding.
  Cache preview by publication and point generation. Clear on retirement.

## Settlement and ownership

Use one serialized non-reentrant owner. Forward to `controller_start/move/release`,
`controller_publish/tick` and `controller_escape`. Give the controller both
current borrows or absence. On a valid release try now. While Pending accept
only the live lifetime and stroke token. Coalesce publication by stamp and
arm at most one next-frame request tagged with a unique sequence. Consume
it once on a successfully prepared subsequent frame. Try fresh publication
first. On success disarm before delivery. A still-pending tick gets its final
chance on tick two, then Stale_Layout. Failed preparation spends no tick.
No timer loop, recursive redraw, duplicate extraction of known missing data
or wake after settlement. Ignore retired work before touching source memory.

Exactly one terminal event per accepted stroke. Invalid polygons cancel.
Replacing Pending reports the core's old-token cancellation. Reject duplicate
down during capture since raw controller replacement of Drawing is silent.
Cancel active work before detach, replacement or shutdown. Hard errors stay
errors. After core rollback the host cancels any surviving stroke once and
releases capture. A failed start creates no stroke. Preserve old ownership
on failed replacement. The sink borrows the event during delivery only.
Destroy emitted selection once afterwards. Consumers copy retained results.
Never access the system clipboard.

Use the pane allocator and deferred cleanup. Own converted arrays and any
copied line storage. Borrow engine and plan slices only under a current
synchronous read. Public borrows expire at the next mutation or detach.
Keep draw resources pinned through command completion or abort. Unwind
partial preparation and free retired buffers once. Check u64 increments,
byte arithmetic and allocation products before narrowing. Fail closed on
exhaustion. Proposed bounds are 65,536 points and 65,536 visible targets
per attachment with 16 MiB projection storage. Reject overflow without
truncating. Measure cold and warm allocations and projection counts with
consumer allocators and real draw calls.

## Acceptance gate after approval

* Build a separate importing consumer under `tests/editable_lasso`. Exercise
  both mounts through public workspace layout, input, paint and teardown
   APIs with real offscreen Gekko attachments at 1× and 2×. Route through
   the same `component_pointer`, `code_draw` and `rich_encode_proc` paths.
   If a public entry is missing, expose the shared production operation,
   keeping physical capture authorization in the host. Use typed calls
  only. Require completed commands and texture readback. Compare baseline,
  drawing, pending and cleared pixels at independently calculated interior,
  border and outside probes. Check stroke width, origin, clip, hit fill,
  media and absence of a closing diagonal. Reject blank or skipped runs.
  Repeat with the overlay disabled and with an immutable Document sibling.
  Verify independent stamps and unchanged document selection and retry.
* Hand-author expectations from literal UTF-8 and independently observed
  painter positions, never adapter output. In `前\nAé猫. Next.` line 1
  starts at byte 4 and 猫 occupies local [3,6), global [7,10).
  Include combining marks, emoji, unequal line heights, syntax boundaries,
  scroll, a wrapped continuation with visual index different from line ID,
  marked text, a partially hidden run, fully hidden text and clipped media
  with an ID also used by text. Compare ordered boxes, bytes, full block
  reads, sentence ranges, joined text, media and crop. Check empty hits.
* Edit each live owner via normal input between down and up at unchanged
  bounds. Assert old frame and text unavailable, release Pending, then
  fresh layout emits the changed selection once. Test edit in Pending,
  missing touched block, mixed revisions, stale commit, same-revision
  replacement, scale round trip, missing layout, blur and teardown.
  Cover success on each tick, two misses, repeated publication, duplicate
  tick, late callback against a reused token, Escape and invalid polygons.
  Assert capture, damage, wake count, unchanged ordinary keys and focus,
  no geometry rebuild on retries and no allocation leaks. Fault each owned
  allocation, abort a draw and exercise bounds at and beyond limits.
* In `odin/editable_lasso/proofs/Verified.lean` define an independent
  presence and identity predicate. Prove the executable UInt64 guard accepts
  iff both publications exist and live, frame and text identities agree.
  Derive rejection under any single differing component and non-revival
  under checked epoch advance. No admits or new axioms. Prove with Raven,
  export a scalar `raven_` guard, inspect generated bindings and compare
  native calls after one initialization with production decisions at zero,
  one, maximum and mismatches. This proves the guard only.
* Model attachment, publication, revocation and callback delivery in Quint.
  Record init and every operation with all inputs. Assert coherent emission,
  unique settlement per lifetime/token, bounded ticks and retired stuttering.
  Check with Raven, require named directed ITFs for the races above and
  replay seeded runs (12345, 100 traces × 60 steps maximum). A separate
  Odin driver applies decoded inputs only through public production calls.
  Compare presence, stamp, text, phase, token, ticks, wake, result payload
  and cumulative deliveries initially and after every action. Use the
  public attachment operations with real owner mutations and frame commits.
  Never construct actual responses from model fields. Require
  nonzero coverage per branch. Mutate isolated copies to omit revision and
  lifetime checks, count publication as tick and duplicate delivery. Require
  the intended first observable mismatch for each, restore and replay green.
  Compilation failure is insufficient. Keep seed and failing ITF, shrink
  deterministic failures and check in only confirmed minimal regressions.
* Add only `verify:editable-lasso` to mise.toml. Follow `verify:packages`
  and `test:lasso` with pinned Raven preparation, private builds run,
  checkout root resolved before HOME changes, isolated TMPDIR/TMP/TEMP,
  generated binaries and traces under .raven and cleanup limited to this
  run. Check direct Darwin imports, compiler closures with deps.py and
  linked dependencies. Require lasso in the adapter, forbid Gekko and
  rich_layout there and in core. Require editor and Gekko UI in editor_scene,
  forbid Metal and window there. Require both actual bindings in the linked
  consumer. Exclude tests from production closures. Run affected headless
  and offscreen tests with vet, bad-memory failures, both debug -o:none
  and -o:speed. Run consumer binaries in both modes.

Coordinator owns `git diff --check HEAD` and
`mise run --jobs 1 verify:editable-lasso`. Require complete logs, paths and
exit statuses. No commands, proof results, implementation or runtime coverage
are claimed here. Separate integration adds the aggregate dependency and
runs the full suite. Review evidence before changing either inventory row.
