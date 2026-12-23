# Workspace input integration

Design approved and merged into the workspace host. All acceptance items remain
open until verification and integration review record evidence.

## Invariant

Each input has at most one accepting owner and one effect. A captured event
stays with its live registration through unwind. Focus returning to the same
title or key cannot revive a revoked callback. Drawing, queries and selection
use the same visible text and published geometry. A refusal leaves bytes,
directed selection, history and other panes unchanged. Cancellation releases
capture and provisional state without committing an edit.

## Ownership and integration obligations

- [ ] Extend the consumer parser, option tests and startup together. Keep
  `video_option`, add `images_switch` and retain the unrelated usage errors.
  Accept one valid UTF-8 `--images DIR` independently of FILE, Vim, focus,
  video and `--`. Reject missing, empty, repeated and switch-like values
  with status 2. Keep video restrictions for smoke and offscreen Reader or
  Catalog. Open explicit scans before other sources or windows, fail with
  status 1 on open error and close last on every exit.
- [ ] Slice the five base specs to their actual count, append the adjacent
  PDF Reader and Catalog when available, then Scans once. Check eight unique
  kinds at capacity. Video stays on Rich. Pass every accepted source through
  the same configuration in each mode, including mixed offscreen capture.
  Preserve exact focus, Canvas alias, unknown-title fallback and PDF failure
  policy. Never let a driver silently discard a requested source.
- [ ] In `pane.odin` keep separate stable Code and Rich boxes, each with
  its own optional lasso. The workspace borrows the consumer's sources.
  Reader and Catalog share one Book. Scans owns independent page, selection,
  cancellation and frame debt. In `schedule.odin` include either busy Book
  alongside video, detach, wheel and existing wake demand. Service both,
  drain leases before close and release each resource once on partial init,
  removal, replacement or shutdown.
- [ ] One native text client binds focused Code or Rich. Pin the exact
  session across interpretation and conversion. Revoke on owner loss, defer
  rollback and detach until pins drain, destroy before bridge retirement
  and free only after permission and zero debt. Preserve Rich video cleanup,
  Code blur and Hop cancellation. Blur or lost capture cancels strokes.
  Detach invalidates borrowed frames and pending requests before reuse.
- [ ] While marked, give native interpretation first refusal including
  Escape and suppress menu equivalents and duplicate key or text insertion.
  Otherwise preserve native menu, Vim, Hop, readline, shortcuts and direct
  text routing. Interpret unhandled writable input once after revalidation.
  An enabled lasso consumes its stroke without moving editor selection.
  Eligible Escape cancels an active stroke. Roll back Code preview before
  independent editor selection or edits. Verify this order in `events.odin`.
- [ ] In `code.odin` use the visible engine for adapter build and commit,
  rows, tokens, selection, caret and every clipped lasso slice. Match lasso
  stamps to that engine, invalidate on projection switches even at equal
  revisions and synchronize both viewport heights and scroll. Publish only
  from successful paint. Check Rich layout and overlay order in `draw.odin`.
  Preserve ordinary selection, undo, Draw strokes and Diagram cancellation.
- [ ] Audit `workspace.odin` publication and `native.odin` resize, marked
  arbitration and teardown. A metrics revision change alone invalidates
  admission immediately. Camera motion can change placement without a
  metrics change. Require matching full metrics, hit generation, registration,
  placement, clip and committed layout. Reconcile layout generation on
  valid geometry reuse as well as rebuild. Never bless stale geometry during
  service. Resume only after matching publication.

## Acceptance evidence

- [ ] Keep `resize_revision` unchanged. Increment only the published
  metrics revision in a copy, call `workspace_resize` and require
  `queries_miss()` before redraw. Restore the fixture window metrics and
  require recovery after publication. Separately scroll the strip camera,
  change bounds, scale and clip, then check stale refusal and fresh screen
  rects, inverse hits and lasso targets at nonzero origin.
- [ ] Drive installed selectors in a never-shown fixture. For `A😀éZ`
  map UTF-16 offsets 0,1,3,4,5,6 to bytes 0,1,5,6,8,9. Reject split
  scalars, malformed ranges and overflow. Check all six queries, repeated
  marks, explicit replacement, empty mark, unmark, one net commit, directed
  undo and redo, and cancellation with redo intact. Count menu, key and
  text deliveries. Switch Code to Rich and back in both orders during
  callbacks, close while pinned and reject late edits after replacement.
- [ ] Exercise the linked offscreen consumer at both scales with private
  files and synthetic local events. Cover each startup mode's configuration,
  both option orders, focus before driver actions, video plus scans, PDF
  plus scans and the full workspace. Observe independent pixels, OCR,
  page clamps, selection and idle drain. Interleave Document, Diagram,
  Draw, Rich video and Code edits with lasso pending, timeout, blur,
  detach and reattach. Assert one settlement and no stale delivery.
  Use no foreground window, system input, live paths or external services.
- [ ] Create images in reverse order and expect `10.JPG`, `2.png`,
  `A.b.JpEg`, `a.WEBP` by raw bytes. Skip nested, special and symlink
  entries. Check symlink refusal for sidecars and video, shared stems,
  missing versus invalid OCR, one warning per bad path, empty directories,
  corrupt images, allocation failure and complete cleanup.
- [ ] Retain every transferred file and named test. Review all automatic
  merges against production call sites. Preserve checked inventory rows
  and record unsupported behavior as open. Keep dependencies, tasks,
  proofs, ITF and Typst fixtures unchanged. Lean covers local bounds,
  ordering and ownership lemmas. Quint and deterministic seeded replay
  compare every observable from initialization through each transition.
  Require refusal mutants to fail. Native ordering, pixels and resource
  release need the real fixtures above.
- [ ] Riela records independent review, source checks, compilation and
  complete log paths with final exit statuses for `verify:editable-lasso`,
  `verify:scan-reader`, `verify:code-ime` and `test:workspace-host`.
  Missing or incomplete evidence remains open.

## Known gaps

- A mixed offscreen run starts one workspace for video and scans, then captures
  scans again in a workspace without the movie. No single capture compares both
  pixel results. The mixed consumer case belongs to `verify:workspace-video`,
  which is outside the four required tasks.
- Scans has no Command-digit shortcut or chrome digit when it is the eighth
  pane. `--focus Scans` and strip focus commands still reach it.
- The lasso and IME regression in `tests/code_ime` covers stamps, selection and
  composition on the Code pane. It does not paint a marked lasso projection.
- `tests/editable_lasso/workspace` moves focus from an open Code or Rich stroke
  to Draw and detaches an open stroke. No test does the same with a pending
  stroke, or with Document, Diagram or video.
