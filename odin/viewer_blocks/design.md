# Rich viewer blocks

Approved by independent design review. A first slice is implemented. See
"Implementation status" at the end for what exists and what remains open.
No check has been run by the author of this slice. The coordinator owns runs.

## Baseline

At Rust revision `6937479572a8e8fa83aecd514469fa73a44d409d`,
`kit/document_view/blocks.rs` zips elements with absolute rectangles in order
and debug-checks count and IDs. One immutable document owns the cache.
Source replacement drops it. Images use paths, optional full size and an
alt-labelled fallback. Video reuses an element ID only while source and
optional poster match. Canvas lookup by canvas ID clones the stored document
including camera or creates an empty titled document. Both are read-only.
Custom routing receives host, revision, element ID, kind and payload.

`kit/media/view.rs` prefers frame, then poster, then “Video”, separately
shows unavailability and playback controls, swaps red and blue for presentation
and stops on drop. `media/mod.rs` distinguishes clean EOF from truncated
frames. `pdf_embed/renderer.rs` registers pdf-page and pdf-book, hides stale
lookups, reuses live slots and handles visibility and host release.

Today `run_viewer` binds text previews and installs a preview override.
`surface_media_draw` checks the prepared epoch, gives preview precedence,
looks up cloned rich elements by ID and derives selection from the three-byte
marker. Nil and declined handlers get clipped magenta, then selected blocks
get a black inset outline. Failure aborts encoding. These callbacks supply
no resource owner. `rich_images` uses view-local slot IDs. Its draw needs the
target texture omitted from `Block_Request`. A video bridge needs command
and settlement authority outside that callback.

## Contract

Keep public value decisions in `viewer_blocks` with no platform, IO, registry
or GPU imports. The external replay and Darwin adapter import those same
decisions. Keep concrete storage private in `document_host/native`. Add a
stable, single-owner-thread offscreen viewer owning one real Surface, its
provider context and optional resources. Borrow the rich Host, renderer,
text painter and installed provider tables through close. Keep all existing
signatures, struct layouts, nil behavior, preview precedence and settlement
paths. No window, clipboard, new decoder or second routing table.

1. Bind explicit immutable assets to a host lifetime and source epoch. Treat
   source and poster strings as exact opaque keys into supplied bytes or
   local playback sources. Never interpret document text as a path or URL.
   Copy retained keys and bytes with the owner's allocator. Borrow immutable
   diagram inputs and source factories until retirement. Install callbacks
   only for configured capabilities. No acquisition during layout.
2. Prepare in a new native adapter file without editing `layout.odin`,
   `surface.odin` or `published.odin`. Existing `surface_prepare` builds a
   text-only plan with no elements or media slots, and
   `surface_prepare_published` yields per-line text panels plus a separate
   media panel. `rich_paint.visit_panel` requires one panel because
   `Surface.painter` limits frames to one. Neither supplies fitted slots to
   a single-panel encode. The adapter instead calls `rl.build` with the host
   text, spans, blocks and the real elements, reserving media heights and
   filling `host.media_slots`. It projects the result into one combined
   `rl.View` whose single panel carries text lines and every fitted media
   slot without overlap. It commits that view through `surface_encode_view`.
   Both ordinary and decoded-video frames bind this same view. Freeze a
   bounded plan from its real elements and full slots. Pin one nonzero increasing request serial, lifetime,
   epoch, layout, target and resource generations through retirement.
   Reject duplicate IDs, mismatched geometry, foreign, nested and expired
   requests before use. Recheck authority before commit and publication,
   including frames without media. Refuse counter wrap. Never retain a
   borrowed callback, encoder, host slice or trace row.
3. For ordinary frames use `surface_encode_view` on the combined view and
   the Surface sequence protocol. Bind the pass color target privately for
   the call. For decoded video use `video_pass.Composer.encode_frame` on the
   same Surface painter and that same combined single-panel view with
   rich_paint routing. Freeze placements once. Resolve
   identically at scan and emission. Ordinary positions use the Surface
   media provider. Decoded positions use the composer's ordered matte,
   bridge draw and controls stages, finishing with the same selection
   outline. Share request validation and result handling in providers.odin.
   Composer selection means bridge admission, independent of text selection.
   Never open a nested pass or paint video over later content. Keep exactly
   one settlement owner per command.
4. Fit against the full translated slot. Intersect coverage with request
   clip, pixel clip, parent and target. Restore scissor before the next
   operation. Scrolling changes visible coverage without rescaling content.
   `.Drawn` requires successful emission. `.Unsupported` writes nothing
   before Surface fallback. Missing, unavailable, unconfigured and over-cap
   resources decline before drawing. Stale authority, reported allocation
   errors, invalid backend results and draw errors yield `.Failed`. Discard
   the whole command even after partial emission. Never retry as fallback.

## Resource ownership

* Prepare encoded images and posters with `rich_images.begin_view/add/reuse`.
  Assign collision-free nonzero asset ordinals within the epoch. Substitute
  the returned slot only in a local Media_Draw passed to its provider.
  Zero from add is unavailable. That API cannot distinguish decoder OOM.
  Retain warm textures, clear on replacement and destroy on close.
* Admit at most two distinct videos in document order. Cache playback
  session and `video_source.Bridge` by lifetime, epoch, element ID, source,
  poster presence and bytes, and asset revision. Reuse unchanged sessions.
  Bind only current display stamps. Route undecoded video through ordinary
  typed video dispatch for an explicit poster or fallback. Retire changed
  bridges before sessions and release source leases exactly once.
* Open one host on the supplied `element_host.Registry`. Report admitted
  custom keys including offscreen keys before rendering. Call `render_element`
  with that host, epoch, exact key and bounded full raster dimensions.
  Draw supported Token results as explicit local label sprites through
  `sprite_cache` frame pins. Draw supported Pdf RGBA results through Gekko
  images with validated crop and stride. Defer `result_destroy` on every
  result. Missing kinds, unavailable assets, invalid specs and unsupported
  tokens decline. Callback and backend faults fail. Release the registry
  host on replacement and close. The caller owns registry and renderers.
* Only supplied diagram-backed canvases use `diagram_view` prepare and
  encode with stored camera, slot origin and clip. Retire each submission
  once. Missing or other canvas subtypes decline.

Proposed ceilings per viewer are 64 planned blocks, 64 KiB retained key and
label bytes, 16 MiB encoded input, rich_images' 64 slots and 64 MiB charge,
two one-ticket bridges, 16 sprites totaling 4 MiB, four diagrams of at most
256 elements each and 16 MiB total custom raster bytes. Limit each video or
custom raster to 2048 per axis. Check products, sums and narrowing before
allocation. Reject oversized source declarations before opening owners.
Excess document positions fall back deterministically. These are admission
and retained payload limits. Measure allocator peaks and native handles
separately. No claim bounds opaque decoder or driver scratch.

Only idle owners may replace or close. While pinned return busy without
freeing anything. An external epoch change invalidates publication immediately.
Discard unsubmitted work, or drain submitted work to terminal even if stale.
Use Surface abandoned or submitted and settle, or Composer authorize,
report submission and terminal or discard, reconciling outstanding receipts
until drained. Match sprite abort, discard or completion to that phase.
Wrong serials and duplicate terminal reports release nothing. Unpin last.
Unwind partial init in reverse order to an empty retryable state. Clear
provider pointers before destroying their context. Repeated close is inert.

## Acceptance after approval

* Prove in executable Lean beside the owner that for every reachable state
  a pinned generation cannot be replaced or freed, only its matching
  discard before submission or terminal after submission releases it, and
  publication implies successful completion with unchanged authority.
  Include rejection and exhausted serial transitions, induction from empty
  and a successful publish witness. No admits or new axioms. Run the proof
  and compare evaluated vectors with public Odin decisions at zero, one,
  max−1 and max u64. No new FFI. This proves the model only.
* Independently model bind, prepare, pin, resolve, replace, invalidate,
  submit, discard, terminal and close in Quint. Record init and every
  operation and input in post-state. Check invariants and replay directed
  ITF plus fixed seeds 17, 41 and 97 through typed external callbacks.
  Compare initial and every subsequent status, route, serial, generation,
  pins, cache hit, live counts, release and publication from production
  operations using inputs alone. Require witnesses for capacity, poster
  change, busy close, stale completion, wrong and repeated release, failure
  and retry. Mutate epoch equality, poster identity, pin guard and failure
  propagation separately in isolated copies. Require the intended mismatch,
  restore byte identity and pass the same case. Compilation failure earns
  no credit. Retain seed and failing ITF, shrink and replay both versions
  before checking in a regression.
* From an importing consumer bind a real rich document with nonordinal IDs.
  Use Gekko offscreen targets and independent hand-authored rectangles and
  pixel samples at 1× and 2×. Check a multicolor encoded PNG, repeated asset,
  synthetic local RGBA video frames with distinct channels, poster and no
  poster, contextual custom token, registered PDF page with local provider,
  unsupported subtype, diagram camera and missing canvas. Assert interior,
  selection edge, clipped exterior, adjacent content and scroll-stable
  samples. Check registry mount reuse and retirement, bridge imports,
  upload counts and fallback counts. A successful callback alone proves
  no pixels. Exercise legacy nil, preview and typed handlers separately.
* Force corrupt image, unknown path and URL keys with zero implicit opens,
  failing renderer after earlier draws, source change with reused IDs,
  pinned replacement, abandoned and failed commands, delayed completion
  and close. Assert no failed publication and successful retry. Sweep
  allocation refusals, exact limits and one over. Repeat 100 warm paints
  and replacement cycles. Record allocation deltas, peaks, live handles
  and balanced releases through close. Require no leaks or growing debt.
* Add only `verify:viewer-blocks` to mise.toml. Run pinned checked debug
  and speed tests with vet and bad-memory failure, external consumer,
  proof, model, replay and controls. Check direct Darwin imports and
  compiler closures with package-design helpers. Forbid native/Gekko in
  decisions and replay, require actual owners in native composition and
  exclude test sources, gputest and fixtures from production. Inspect linked
  dependencies. Use AGENTS private temp setup before HOME changes and
  Raven-managed output for binaries and traces. Coordinator owns
  `git diff --check HEAD` and `mise run --jobs 1 verify:viewer-blocks`.
  Record final statuses and complete log paths. Integrated suite is separate.

Open Rust outcomes include arbitrary path loading, exact image sizing and
fallback text, interactive playback, external process recovery, general
CanvasDoc rendering and empty canvas creation, PDF book navigation,
highlights, visibility UI and GPUI parity. Single-panel offscreen coverage
does not establish window or multipanel behavior. Evidence below is
written but unrun until the coordinator reports it.

## Implementation status

Written in this slice, none of it observed passing by its author.

* `lease.odin` holds the pin, serial, epoch and generation decisions, the
  admission arithmetic and the resource to outcome mapping. It has no
  platform, IO or GPU imports.
* `proofs/Lease.lean` proves the invariant, frozen pinned authority, release
  only from a pin, publication soundness, serial and generation exhaustion and a
  publish witness. It covers the model and the four boundary vectors only.
* `lease.qnt` models bind, observe, pin, submit, discard, terminal and close.
  `replay/` drives the production decisions from ITF inputs alone and compares
  every state and result field. `mutate.py` builds four isolated mutants.
* `document_host/native/blocks.odin` adds `Block_Owner` for encoded images.
  It copies explicit assets, prepares them through `rich_images`, pins one
  lease per encoded command and installs the typed image provider only after
  the first asset. `providers.odin` gained one `media_context.draw` field so a
  provider can reach the target texture. No existing signature changed.
* `blocks_test.odin` and `tests/viewer_blocks` check a real PNG on a headless
  Gekko target at 1x and 2x, missing and corrupt keys, busy close, stale
  publication, abandonment, a forced draw failure with retry, and 100 warm
  paints. The consumer test checks the public API without a GPU.

* Retry after review. `owner_prepare` now fetches and validates the rich
  elements, rejecting duplicate IDs, before it binds the lease, so a failure
  leaves authority untouched. `owner_encode` refuses with `.Layout` when the
  built generation or asset revision is behind. A test covers the encode
  refusal. No test builds a document with duplicate IDs yet.

## Gaps against this design

The review of the retry still holds. This slice remains images only. The
items below are not implemented and no test exercises them.

* No owner or test exists for video caching and posters, custom tokens and
  PDF pages through `element_host`, or diagram canvases. The pixel tests for
  those kinds, selection edges, clipped exterior and scroll samples, the
  allocation refusal sweeps, the 64 slot boundary and the 100 replacement
  cycles with peak accounting are not written.

* Decoded video, custom tokens, PDF pages and diagram canvases have no owner.
  Those kinds keep the Surface fallback. `outcome_for` and the lease already
  apply to them but nothing calls them.
* The combined single-panel view and `video_pass.Composer` path are not built.
  The owner uses `surface_encode_published`, so media still draws through the
  separate media panel.
* Window polling does not release the owner pin. Only the explicit
  submitted, abandoned and settle calls do.
* The Quint model has no poster identity, capacity or cache state, and no
  counter at its maximum. Exhaustion is covered by Lean and Odin vectors only.
  The Lean vectors are copied by hand into the Odin tests.
* Allocation refusal sweeps, selection edge, clipped exterior and scroll
  samples, and peak or handle accounting are not written. Memory checks rely
  on the test runner's bad-memory failure.
* The draw failure test injects a bad slot from inside the package. The
  encoded size cap and key cap are checked, the 64 slot cap is not.
* Rust outcomes that remain open are the ones listed above plus everything the
  design already named as open.
