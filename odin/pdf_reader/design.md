# Embeddable PDF reader

Design review for Odin dev-2026-12 on macOS Metal. Only this design is delivered
in this step. The interfaces, proofs and tests below are acceptance requirements
for the port.

## Scope and evidence

Reviewed both complete sources with `git show` at
`6937479572a8e8fa83aecd514469fa73a44d409d` under
`crates/emaki-pdf-gpui/src/`. `reader_view.rs` specifies the state, input,
events, demand and draw order. `overlay.rs` specifies rectangle projection and
the open stroke. Cross-checked the local page model, coordinates and selection,
heightmap, pdf_viewport, pdf_cache core, worker and image contracts and Gekko
Metal, text and paths encoders. The diagram view provides an example of
borrowed encoder use and offscreen readback.

Keep the package, shader, tests, proofs/Reader.lean, reader.qnt and
replay/main.odin within odin/pdf_reader. Use relative imports. The host supplies
a page.Page_Source, cache, redraw scheduling, input routing and Metal pass.
No window, document parser, presentation loop, dependency edits or build task
changes. Generated artifacts belong under .raven. The coordinator owns full
suite integration.

## Reviewed state and geometry invariants

1. A live reader has one cache consumer and initially one subscription.
   Initialize Continuous, Browse, visible, zoom 100, page and scroll zero,
   no bounds, drag or highlights. Snapshot count N from the stable revision.
   Pages are absolute zero-based u32. Initial range is [0,N). For input [a,b)
   set hi=min(b,N), lo=min(a,hi). Keep page and scroll if page remains in
   range, otherwise move to lo and its line start. Empty ranges use lo as a
   sentinel, including N. Never fetch metadata for that sentinel as a current
   page, increment it, hit it, draw it or issue keys for it. All ranges are
   half-open except the viewport helper's inclusive prefetch window.
2. Build a heightmap with default 1 and N lines. For page i use base height
   600 × meta.height / meta.width, falling back to 800 for absent metadata or
   nonpositive width. Store max(base × zoom / 100 + 16, 1) as text height.
   Reject nonfinite derived geometry before publication. Use f32 in source
   order. Let S(i) be line_start(i), including S(N). Use
   pdf_viewport.page_bounds_for with horizontal scroll zero. Width is
   600 × zoom / 100, height max(text_height − 16, 1), centered in the host
   rectangle at y = view.y + (S(i) − scroll_y). The gap belongs to the slot,
   outside the painted page for ordinary positive page sizes.
3. For an empty map or nonpositive height return [0,0). Otherwise let
   y=max(scroll_y,0), t=min(y+height,total_height) and first=line_at_height(y).
   End at N if t reaches total. Otherwise take j=line_at_height(t) and end
   at j if S(j) ≥ t, else j+1. Clamp end to [first,N]. This preserves the
   last-slot result even beyond total and excludes the next slot at an exact
   boundary. Do not substitute an overscanned heightmap range. Intersect with
   [lo,hi) in Continuous. Single considers only the valid current page.
   Hidden, missing or zero-area views produce no demand or draws. Use the same
   visible candidates for hit testing, then require containment in both the
   viewport and page. A candidate can have only its gap onscreen.
4. Layout changes preserve position. Valid go-to sets page and S(page).
   Ignore invalid targets. Zoom clamps to [25,400] via pdf_viewport.clamp_zoom.
   Capture the old top slot i and offset d, rebuild, then set scroll to
   new S(i) + d × new_zoom / old_zoom. Handle N=0 without indexing. Neither
   zoom nor go-to forces a bottom clamp. The current page need not equal
   the top slot after every setter. Setters do not synthesize PageChanged.
5. For Single use [page,page+1), otherwise [lo,hi). With viewport height h
   (zero before layout), can_scroll tests scroll > S(start) for Up and
   scroll+h < S(end) for Down. Empty ranges cannot scroll. Convert vertical
   lines at 40 points per line. Positive delta means Up, otherwise Down.
   Only when allowed, consume and clamp scroll−delta between the limits from
   pdf_viewport.scroll_limits, recompute the top page and emit PageChanged
   once on change. Pass blocked wheel input to the parent. Do not substitute
   the viewport's asymmetric scrolled helper. Focused Single handles lowercase
   pageup/pagedown via key_page with upper bound hi and explicit lower bound
   lo. Jump to the new start and emit once. Preserve GPUI key propagation
   separately from whether navigation occurred. No Continuous key jumps.
6. Left down requests focus even in Browse. For TextDrag or Lasso a page hit
   starts [p,p] on that page, consumes input and invalidates. Captured moves
   map against the original page using page.norm_pt_from_local, including
   clamping outside. TextDrag replaces the endpoint. Its polygon is min/min,
   max/min, max/max, min/max. Lasso appends samples in order. Up or up-out
   takes the drag once, using the last sample. Consume and invalidate even
   on a degenerate polygon. Every tool assignment cancels. As an embedding
   safeguard cancel on hide, release or exclusion of the anchor by a range
   change. Never start input while hidden or released.
7. Preview and final extraction call page.select_lasso with the same polygon,
   optional text layer, image regions, source_rev=source ID, abs_page=anchor,
   absent embed_id. Release both source leases on every path. Destroy the
   independent preview after projecting sentence_rects. Emit SelectionExtracted
   exactly once on successful up with ok=true, including a valid empty hit.
   Invalid polygons and resource failures emit nothing. Return focus, consumed,
   invalidation and an optional owned event to the host. Move the selection
   into the event and require event destruction via page.selection_destroy.

## Cache ownership and notification

Use a stable, noncopyable Reader and a shared owner-thread subscription registry
per Page_Bitmap_Cache. The host drives registry poll while work may complete,
including when no reader is painting. The cache has no observer API. Call
cache_poll once per tick and fan out processed progress to all subscribed
readers, even when a batch also reports an error. Coalesce redraws using dirty
flags. Return errors to the host. Never poll independently per reader and lose
another reader's wakeup. Use removable identity tokens with generation checks
for delayed delivery. Unsubscribe is idempotent and suppresses subsequent
cache notifications without releasing the consumer. Hiding retains subscription.
No callbacks while iterating mutable storage or inside cache_flush.

The host owns the cache, its thread-safe allocator and the borrowed source
state/table. All live registrations for one ID must share that state/table.
Allow metadata and rendering on the worker concurrently with owner reads.
Keep the source alive through the last cache_release_consumer barrier. The
reader owns its map, drag storage, deep copy of highlight records and nested
rectangles, subscription and consumer. Reserve and validate before publishing
init or replacement state. If subscription fails after cache_register, release
the consumer and unwind all allocations. On release invalidate the token first,
stop input and redraw delivery, release the consumer once, free local storage
and leave an inert handle. Flush queued drops through the host's shared sink.
Only the owner shuts down the shared cache after consumers are gone.

For each visible page request Thumbnail width 120 and Page width
min(pdf_viewport.page_lod_width(w,scale), trunc(max(cap,1))), where cap is
4096 × w / h for h>w and 4096 otherwise. Use actual positive finite device
scale. The reader multiplies before dividing, unlike retina_page_width_px.
Use the complete (source_id,page,lod,width_px) key. The one-pixel floor can
exceed the ideal portrait edge limit. Handle rejection as unavailable.

The pinned reader requests visible pairs only. For the requested prefetch,
append missing immediate neighbors from pdf_viewport.keep_window clipped to
[lo,hi), both LODs, once each, in ascending order after visible pairs.
Apply to Single too. Never paint or hit a prefetched neighbor. Do not assume
worker priority from list order since the cache sorts jobs. Replace demand
with cache_request on each preparation, including empty sets. On hide call
cache_set_visible(false) and immediately request empty. Show restores visibility
and schedules fresh preparation. Visibility alone starts no jobs.

On a request error discard the unpublished frame and report the error.
Demand replacement may already have succeeded before dispatch failed.
Reconcile with the next complete request. Do not promise rollback of cache
recency, jobs or deferrals. Avoid retry loops on Deferred. Reader-owned
fallible changes stage a replacement, free partial results on error and retain
the previous valid value. Up always ends capture. Check counts, byte products,
float conversions and page successors before arithmetic. The batch heightmap constructor must report allocation failure and leave the previous map live.
Exercise failures at the temporary height, sparse entry and prefix allocations.

## Metal frame contract

Borrow a ready vendor/gekko/metal renderer, text and paths painters on the
cache device. Use the Gekko image painter for cache images. Keep leases through retirement and mark only pixel-visible keys after successful encoding.
Prepare all resources before encoding. Validate matching device, single-sample
BGRA8Unorm attachment, logical and pixel extents, finite scale and clip.
The host owns the active encoder, full-target viewport, command buffer and
submission. No reader clear, endEncoding, commit, wait, present or readback.
Rebind each pipeline's inputs and restore the agreed full scissor after each
restricted span. The host rebinds its own pipeline after the call.

For each candidate in ascending order intersect page, reader, inherited clip
and target. Skip empty intersections. Use half-open pixel-center coverage for
hard clips with signed clamping before unsigned scissor conversion. Pass the
effective clip to Gekko primitives as well. Preserve the unclipped page origin
and UV domain. Scale logical coordinates exactly once.

1. Paint opaque 0.9 gray paper with metal.emit_quads. Probe cache_get for
   full first, thumbnail only on a non-Ready result. A resource error aborts.
   Sample image_texture directly as top-left RGBA8Unorm with linear clamp
   and source-over blending. If neither is ready paint the decimal page+1
   label in 0.3 gray at (+8,+8), size 16, line height 20 using Gekko text
   sprites. No label over a thumbnail.
2. Paint matching highlights in input order, including on placeholders.
   Project well-formed Norm_Rect edges with page.norm_rect_to_px on truncated
   logical page dimensions ≥1, then translate by the fractional page origin.
   Quantize each valid straight RGBA component by truncating 255 × component
   before blending. Reject invalid replacements atomically.
3. Paint selected sentence rectangles in HSLA(0.58,0.8,0.5,0.3), then the
   polygon in the same hue at alpha 0.9 with paths.prepare and paths.emit_paths.
   Use floating page dimensions times (coordinate / 10000) for points.
   Stroke at 2 logical points, skipping zero-length segments. Do not append
   a closing edge, even for TextDrag. Selection itself uses closed geometry.

Each Ready lookup transfers exactly one Image_Lease into a frame ticket.
Copying a handle does not retain. Store the borrowed texture only under that
lease. Hold prepared paths, sprites, pipeline resources and leases independently
of reader storage. After successful encoding mark only actually drawn keys
via cache_mark_painted while still resident, then cache_flush once for the
shared pass. Serialize lookup through marking against cache mutations.
An abandoned preparation releases everything immediately. An encode failure
after partial commands requires discarding the buffer before aborting the
ticket. A submitted ticket remains live through terminal command-buffer
completion, including GPU errors, eviction, hide and reader release. Return
completion to the owner thread and retire exactly once. Keep host painters,
device resources and image allocator alive through the last retirement.
Never use commit, cache flush or reader destruction as a completion signal.

## Verification obligations

**Lean.** In proofs/Reader.lean use bounded Nat pages and ordered exact
coordinates with strictly increasing slot starts. Prove range normalization,
sentinel exclusion, checked successor/predecessor safety and visible bounds
0 ≤ first ≤ end ≤ N. For positive height and y below total prove membership
iff S(i)<t and y<S(i+1), then intersect with the active range. Prove the
past-end special case separately. Prove ordered scroll limits and clamp
containment, centered bounds, drag extrema independent of endpoint order,
floor/ceiling projection containment and minimum one unit for a positive
normalized span on a positive integer extent, and clipping containment.
No sorry, admits or new axioms. Exercise f32 rounding, collapsed prefixes,
ABI limits and native pixels separately. These theorems do not verify Metal.

**Quint.** reader.qnt records op="init" and every operation's inputs in the
post-state. Use small exact slot sizes and zoom/offset combinations representable
by production f32. Model bounds, range, layout, go-to, zoom, wheel, key,
tool, down/move/up-out, visibility, prepare, progress, unsubscribe, release,
abort and completion. Track published demand separately from desired pages.
Define safe independently of the code. Require ordered bounded ranges, valid
page or sentinel, bounded zoom and points, valid drag ownership, no hidden
active demand, no notification after unsubscribe, at most one release,
no consumer/subscription/drag after release and outstanding leases conserved
until abort or completion. Allow completion after release. Compare transient
outputs as well as persistent state.

Require boundary_run, single_run, zoom_run, text_run, lasso_run,
hide_show_run, unsubscribe_run and release_inflight_run. replay/main.odin
must dispatch decoded inputs into the real production reader transitions,
subscription registry and ticket accounting. Use deterministic fixtures for
external inputs. Compare initialization and every step including page, scroll,
bounds, tool, points, event payload, propagation, dirty state, demand, tokens,
release counts and live tickets. Never seed actual state from expected outputs.
Copy retained ITF data, fail on unknown operations or mismatches and report
seed, trace and step. Mutate an expected event and a release observable to
confirm rejection. Shrink deterministic failures and replay before and after
repair. Bounded exploration does not establish worker or GPU correctness.

## Acceptance matrix

| Gate | Stimulus and required evidence |
| --- | --- |
| Rust helper parity | Four slots of 100 at (y,h)=(0,100),(150,100),(350,100) give [0,1), [1,3), [3,4). Change to 200 and check (200,100) gives [1,2). Check zoom 10→25, 999→400, LOD (3000,2)→4096, reversed (8,9) to (2,3) corners and [1,2]² on 120² at (10,20) gives a 1×1 highlight there. |
| Navigation | Empty document, reversed and oversized ranges, last-page sentinel, mixed metadata and fallback, exact boundaries and adjacent floats, gap hits, resize, anchor zoom, oversized viewport, line/pixel wheel, blocked bubbling and Single key limits. Assert exact event sequence and silent setters. |
| Selection | Browse focus, both windings, repeated points, reverse text drag, outside move/up, tool cancellation, empty and image-only hits, UTF-8 text, sentence expansion and source revision. Check owned event after source leases expire and highlight copy after caller mutation. |
| Real cache | Implement a deterministic page.Page_Source_Table with stable ID, distinct page aspects, text, image regions, synchronized render gates, cancellation and logged width/height. Return real allocated RGBA bitmaps with asymmetric colored quadrants and width-specific centers. Verify visible and neighbor keys, portrait cap, replacement, deduplication, pressure, deferred lookup, hide/show and two consumers sharing one source. |
| Offscreen Metal at **both 1× and 2×** | Run the production prepare/encode path and device-backed cache on a sentinel-cleared BGRA target. Gate worker results to observe numbered paper, thumbnail alone, then full. Poll with bounded deadlines. Verify actual requests, uploads, painted keys and drops. Commit, wait for successful completion, blit/read with correct row stride and compare independent BGRA samples for page identity, orientation, scale, unshifted clipped UVs and label ink. Missing Metal or a timeout is an unmet gate. |
| Overlay pixels at both scales | Nonzero embed origin, partial top and side clips, two pages and gap, parent clip, thin highlight, overlapping translucent colors, live sentence preview and open stroke. Check interiors within two channel levels, stroke footprint away from joins, unchanged exterior sentinel and a following host draw for scissor restoration. |
| Lifetime | Poll once for two subscribers. Remove one twice, deliver stale progress, release during blocked render and verify last-source barrier. With a submitted ticket held behind a GPU gate, evict and flush, destroy reader, verify lease still live, unblock, check readback, then retire. Test two tickets completing independently, discarded encoding and terminal error cleanup. |
| Rollback and allocation | Fail each recoverable allocation during init, subscription, rebuild staging, highlight copy, drag growth, selection, demand, frame and ticket preparation. Inject source, upload and pipeline errors. Assert no partial publication, phantom events, lost leases or orphan consumers. Count source releases and GPU owners. Use thread-safe tracking across worker shutdown and final retirement, zero leaks and invalid frees in debug and speed builds. |
| Formal and replay | Lean proofs, Quint check, every named fixed trace replayed, seeded exploration of safe, production replay and negative mutation controls must all pass separately. |

## Planned foreground checks

Run from repository root in the configured mise environment once implemented.
Use a fresh .raven output directory per run. Record complete stdout/stderr,
final exit status, seed and trace paths for each check. Verify every named
fixed trace exists before accepting replay. The coordinator runs `mise run test`.

```sh
set -eu
out=$(mktemp -d .raven/pdf-reader.XXXXXXXX)
.raven/raven lean prove odin/pdf_reader/proofs/Reader.lean
.raven/raven quint check odin/pdf_reader/reader.qnt
odin build odin/pdf_reader/replay -vet -vet-packages:main -out:"$out/replay"
quint test odin/pdf_reader/reader.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$out/{test}.itf.json"
for name in boundary single zoom text lasso hide_show unsubscribe release_inflight
do
  test -s "$out/${name}_run.itf.json"
done
"$out/replay" "$out"/*_run.itf.json
RAVEN_RUNNER=odin/pdf_reader/replay .raven/raven quint test odin/pdf_reader/reader.qnt safe 100 60 12345
quint run odin/pdf_reader/reader.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
odin test odin/pdf_reader -vet -debug -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/debug"
odin test odin/pdf_reader -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$out/speed"
```
