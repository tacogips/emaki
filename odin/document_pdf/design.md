# Mounted PDF document panel

Status: the focused `verify:document-pdf` gate was independently accepted in
the separate checkout, including both optimization modes and real Metal
readback. It is now joined to `[tasks.test]` but has not yet run as part of
the integrated full suite. Open gaps recorded below remain open, this is not a
claim of parity with the Rust reference, and nothing here claims live editor
interaction. All checks below remain acceptance criteria.

## One displayed generation

A PDF pixel, pointer capture or selection must belong to the same visible
document publication as the surrounding text. Accept only an exact match of
panel lifetime, monotone generation, native Host stamp, embed host and
revision, element ID, kind and payload bytes, source revision, mount token,
layout and interaction state. Include target dimensions, scale, pan and clip.
Recheck live state before borrowing geometry, encoding, submitting, exposing
a completed target and dispatching input. Never wrap counters. Restoring
old bytes or dimensions cannot revive a receipt. No current frame means no
PDF input. Clear damaged output and request redraw on invalidation.

At Rust commit `6937479572a8e8fa83aecd514469fa73a44d409d`, kit
`document_view.rs` stacks media below measured line text and subtracts scroll.
`pdf_embed/renderer.rs` reports live keys and propagates visibility and
release. `emaki-pdf-gpui/src/embed.rs` maps page input through the crop and
forwards book visibility. These are separate reference behaviors. They
do not establish a composited Odin frame.

## Production path

Expose a stable, single-owner Darwin Panel in `emaki:document_pdf` with
open, replace Markdown, configure, draw, pointer, wheel, visibility, poll
and close operations. Compose `document_host.Host` and its native Surface
with `pdf_embed.Embeds`. Use the existing Surface custom provider hook plus the three small hooks
listed under Required minimal hooks.
Keep document_view private to Host and PDF dependencies outside the generic
host. The caller supplies a renderer, text painter, source provider, cache
and reader registry through final drain. Reject reentry. Use the caller's
allocator for owned copies and unwind partial initialization in reverse.

1. Parse with `element_host.markdown_init`. Bind `markdown_source` to Host
   and report every anchored PDF key from `markdown_elements` to one open
   embed host, including offscreen keys and the empty set. Preserve literal
   and fenced text. Copy retained bytes before destroying Markdown.
   Stage and validate before commit. Preserve the old pair on rejected
   staging. If only one owner commits, suppress publication and input until
   both agree. Retry from owned input. Treat edits and undo as replacement
   snapshots with fresh panel generations. Reuse within a report revision
   only for proven stable identities and exact keys. Advance revision on
   reparsed ambiguous IDs, feed change or resource remap, even at the same
   path. Bind immutable source IDs to bytes and check expected revisions.
2. After anchor settlement use `surface_prepare_published` and
   `surface_published_panels`. Join raw and clipped media by unique ID.
   Translate the full pane-local slot by panel origin once. Scroll is
   already applied. Intersect its translated published clip with pane,
   ancestor and target. Pass the full logical slot and positive half-open
   intersection to embed layout. Use actual drawable ratios for pixels.
   Reject nonfinite values, overflow and inconsistent pairs. Hide slots
   leaving view. Resolve and prepare visible page and book handles before
   opening the encoder. Keep crop, reader and catalog behavior in pdf_embed.
3. Call `surface_encode_published` on a cleared private target. In
   `Providers.custom` check lifetime, source epoch, key, slot, clip and
   target against preflight. Call `pdf_embed.encode` exactly once per ready
   slot with the supplied encoder and same color target. Return Drawn on
   success. Return Unsupported for diagnosed missing, corrupt or out-of-range
   resources so native paint draws its clipped placeholder without a PDF hit.
   Reject stale, duplicate, missing or failed draws as a whole. Never retain
   callback borrows. No separate rasterizer or PDF overlay window.
4. Route down through current Surface media hit and visible clip before text.
   Pass target logical points to the embed. Bind consumed gestures to its
   capture and panel generation through move and up, including outside up.
   Bubble unconsumed input to Surface. Forward book wheel while scrollable,
   then pan the document. Preserve capture across its own valid repaint.
   Cancel on replacement, geometry change, hide, lost focus or release.
   Reject late events even after another down. Transfer a successful owned
   selection once with ID, source and absolute page intact. Caller destroys
   it. Propagate child damage and readiness through poll.

## Required minimal hooks

Current local contracts do not carry what the steps above need, so three
focused hooks are part of this change. Each keeps its existing behavior for
callers that pass defaults, and each gets its own regression test.

1. Native panel frame in `odin/document_host/native`. Today
   `surface_published_panels` fixes the text x origin at 0 and the media origin
   at {0, 0}. `surface_encode_published` takes no origin or clip. The panel
   encoder clips every panel to the full target. Add an optional panel origin
   and an optional pane and ancestor clip, passed through
   `surface_encode_published`, `surface_published_panels` and
   `encode_document_panels`. Text, placeholders, media requests and the
   custom provider slot and clip then share one translated and clipped frame
   and agree with preflight. Forward pointer events by subtracting the same
   panel origin before they reach Surface. A zero origin with no clip must
   reproduce the present output byte for byte.
2. Color target on the media request. `rich_paint.Media_Draw` already holds
   `target` as a gpu texture, but `Block_Request` in
   `document_host/native/providers.odin` drops it. Add `target: ^gpu.Texture`
   to `Block_Request`, filled from `media.target` in `surface_media_draw`.
   `Providers.custom` can then compare the live color target with preflight
   and pass it to `pdf_embed.encode`. Existing providers ignore the field.
3. Host target frame for catalog slots in `odin/pdf_embed`. Catalog layout
   currently synthesizes the target logical size as the slot far corner and
   derives pixels from one scalar scale. The encoder ignores caller
   parameters for catalog slots and the reader rejects an extent that differs
   from the target pixels. Let catalog layout and prepare accept the host
   target logical size, pixel size and clip, as the reader frame parameters
   already express. The pane stays the slot rectangle, so the catalog viewport
   and reader frame encode match the host target for any slot placement,
   surrounding text, padding and non-uniform drawable ratio. Absent
   parameters keep the present synthesized behavior. Page slots already take
   caller parameters and are unchanged.

Tests cover a nonzero origin with an ancestor clip, a custom provider that
asserts the received target, and a catalog slot placed away from the target
corner at 1x and 2x. Hook edits stay inside `odin/document_host/native` and
`odin/pdf_embed`, with no new imports between them.

## Submission and retirement

Discard a failed or stale uncommitted command before aborting outstanding
handles and abandoning its Surface sequence. Submit PDF handles before
command commit, mark the Surface submitted after commit and settle it on
terminal status. Serialize final validation through commit. If a later
registration fails after one succeeds, commit the private target solely
to drain registered work. Retain all remaining encoded resources through
completion before aborting unsubmitted handles. Never display that target.
Only a successful current completion may replace the displayed frame.

Hide invalidates immediately and forwards host visibility. Show requires
fresh layout and draw. Release closes admission first, cancels capture and
releases the embed host once. Poll through pending page textures, child
tickets, cache work and native settlement. Busy close retains owners for
retry. Destroy dependents before providers and shared resources.

## Acceptance plan

* Prove in `proofs/Verified.lean` that translation commutes with intersection,
  inverse translation takes every admitted point into the original full
  slot, and strict generation advance or terminal release excludes every
  prior receipt. Use exact half-open coordinates and checked counter bounds.
  No admits or new axioms. Compare boundary vectors with production Odin,
  including empty clips, negative origins, shared edges and exhaustion.
  Floating conversion and GPU completion remain native checks.
* Model two slots, replacement, deletion, undo, remap, pan, scale, capture,
  hide/show, prepare, encode, submit, failure, delayed completion and release
  in Quint. Require current-only output, at most one terminal gesture,
  no resurrection and balanced retirement after drain. Record operation
  and inputs in each post-state. Replay bounded and seeded ITF from init
  through public production Panel transitions in a separate consumer.
  Compare actual stamps, keys, visibility, capture, effects, errors, pending
  counts and drops after every step. Require witnesses for each transition
  and stale interleaving. Reject changed expected observables and compiled
  mutations removing freshness, shifting origin or skipping release with
  the intended mismatch. Build failures do not count. Preserve seeds and
  minimize reproducible regressions.
* Run a non-test public consumer and offscreen Gekko tests through the real
  panel. Generate private multipage PDFs with known text and distinct color
  regions, write and reopen files from disk through a restricted provider
  using `pdf_source.open_bytes`. Read back the final host target after
  bounded readiness waits. Check surrounding text ink, page crop, reader
  and catalog content, clip guards and selection ink at 1× and 2×. Check
  nonzero origin, narrow fit, fractional scroll, pan and book navigation.
  Assert extracted text, ID and page, edge misses and text handoff.
* Compare pixels before and after edit, delete, undo, same-path changed
  bytes, fallback, recovery, hide/show and release followed by a cleared
  host redraw. Require old color absence and new expected samples. Delay
  up and completion across changes. Refuse stale encode and submit. Inject
  allocation, upload and second-slot failure. Release during loading and
  in flight. Count actual acquisitions, drops, pins and settlements through
  zero pending, zero leaks and zero bad frees.
* After approval add only `verify:document-pdf` and a short package note.
  Vet production, replay and consumer. Run affected Odin tests in debug and
  `-o:speed` with bad-memory failure enabled. Check direct imports and
  compiler closures with package-design helpers. Require native Surface,
  document_view, element_host and pdf_embed in the panel consumer. Exclude
  fixtures, test sources, app entries and direct backend access from
  production. Keep headless owners free of native and PDF embed imports.

The coordinator owns `git diff --check HEAD` and
`mise run --jobs 1 verify:document-pdf` once in the foreground. Use pinned
mise tools, isolated temporary directories per AGENTS and fresh `.raven`
outputs. Record final statuses and complete log paths. Missing witnesses,
skipped GPU checks or incomplete logs fail acceptance. Leave aggregates
unchanged. This scope covers a read-only native panel receiving snapshots.
Live editor history, window presentation and interactive parity remain open.
