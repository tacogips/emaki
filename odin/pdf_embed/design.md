# Interactive PDF embeds

First proposal for Neon review. All checks below are acceptance requirements.

## One current binding

Only a visible, successfully resolved slot in the current host document may
publish pixels, take input or emit a selection. Match host incarnation and
serial, document revision, element ID, exact kind and payload bytes, source
revision and mount generation. Also match the current page, crop, layout and
interaction generation for pointer events. Never wrap or reuse a generation.
Two IDs showing the same source share content only.

At Rust revision `6937479572a8e8fa83aecd514469fa73a44d409d`,
`emaki-pdf-gpui/src/{embed,lib}.rs` exposes resolver, page and book views.
The page supplies the element ID to extraction. The book forwards visibility,
scroll queries and highlights to a child. The kit renderer keys slots by host,
revision and exact element key. Its effects test covers visibility and
retirement. The resolver test uses a stub. Neither establishes pixel or
gesture parity. Retain Odin's reviewed book crop on every selected page.

## Public composition

An external Odin panel imports `pdf_embed` by relative path. Use relative
imports for siblings and `../gekko` for Gekko through Emaki. Keep adapters
private. No application, window, path lookup, native Metal, second cache or
editor dependency. Leave `pdf_bridge` in charge of rich panel rendering.

* `init` takes stable caller storage, allocator, `element_host.Provider`,
  shared `pdf_reader.Registry` with its cache, and host GPU resources.
  Own an element_host registry with one interactive Renderer registered for
  both kinds before opening hosts. Unwind partial registration on failure.
  `open`, `report`, `set_host_visible` and `release` delegate to element_host.
  Use its admission, report transaction, visibility hooks, 16 tombstones and
  retirement order. Never mirror its document or FIFO.
* `resolve` takes element_host.Context, local index and layout. Enter through
  `render_element`. The interactive draw returns .Token only after setup.
  Return a checked opaque slot token and Page or Book
  information, or Fallback with error, reason and placeholder label. No raw
  child pointers. Mount through element_host.pdf_mount_described, which
  parses the spec once and returns the borrowed source, ID, count, range,
  kind, view, crop and source name. The name is a slice of the key payload.
  Retire through the PDF renderer callback and retain the underlying mount as
  opaque. The forwarding Provider only counts leases. A slot keeps one child
  state, Empty, Page, Reader or Catalog, published after the child is set up.
  Require text and region callbacks before interactive use.
  Preserve exact source bytes, one-based syntax, default
  reader and zero-based half-open ranges. No second acquisition for input.
* `layout`, `set_visible`, `set_tool`, `set_highlights`, `choose_page`,
  `can_scroll`, `scroll`, `down`, `move`, `up`, `cancel` and `snapshot`
  require a current token. Down returns capture identity. Move and up require
  that capture. Return consumed, dirty, focus, optional activation or owned
  selection and error. Expose page, range, view, effective visibility,
  capture and scroll availability from live state. Poll child dirty signals.
* `poll` runs on the owner thread. It drains completed Page frame GPU
  leases and uploaded textures, since Page frames carry no pdf_reader.Ticket.
  It also calls pdf_reader.registry_retire_done for Book tickets and polls
  the shared cache. Completion means the command buffer finished. Call it
  until it reports nothing pending before `destroy` or shared resource
  teardown. Teardown with pending leases is an error, never a silent free.
* `prepare`, `encode`, `submit` and `abort` operate on single-use frame
  handles in the caller's pass. Check freshness again before encoding and
  submission. Discard a stale or partially encoded batch. The host clears
  invalidated regions and presents only current completions. Already submitted
  work may retire but cannot supply a later frame. Draw fallback explicitly
  without any old image, hit region or overlay.

## Resolution and lifetime

Require the provider to bind immutable bytes to a source ID for the cache
lifetime and supply the same state and table for concurrent identical IDs.
The host reports a new document revision for remapping and supplies the
expected source revision when known. Reject mismatches, incomplete tables,
invalid count, metadata or range before publishing. Distinguish missing
context, bad spec, unavailable source, invalid source, out of range and stale
identity. Preserve host errors for cancellation, allocation and backend
failure. Reject stale requests without disturbing a newer slot.

A rejected report leaves the old document intact. An accepted revision
invalidates all old tokens, captures, demand, highlights and results before
new resolution, even for identical keys or failed replacement. On same-revision
deletion hide and invalidate immediately. Undo may reuse a mount with fresh
interaction identity. Never cache a failed provisional mount. A failed redraw
can retry on a valid lease but yields no usable previous frame. A changed
source requires a fresh binding.

Serialize operations on the owner thread. Reject reentry during callbacks.
Borrow arguments for the call. Copy retained keys and highlight rectangles
with the owning allocator. Stage fallible updates and fail closed on a failed
visibility transition. Provider state outlives the registry. Workers require
thread-safe sources and storage. Release partial handles once even on error.
On retirement invalidate first, cancel capture, withdraw demand, unsubscribe
and release the reader or close the catalog before retiring the PDF mount.
Keep source state through the last cache consumer barrier. Hold upload and
frame leases through GPU retirement. Drain completions before destroying
shared resources. `destroy` closes remaining hosts before renderer teardown.
Check all size products, index conversions and allocation failures.

## Page interaction and paint

Delegate page pixels to the mounted PDF draw callback with local index zero.
Use full raster dimensions, the reviewed viewport limits and
page.norm_rect_to_px floor and ceil edges. Fit the returned crop in the
slot. Keep the full fitted content rectangle separate from its visible clip.
Upload the owned RGBA through Gekko images and destroy the host result once
copied. Paint only matching absolute-page highlights in order using the
same transform and clip. Empty updates clear them. Reuse reader color and
rectangle conventions. Never stretch the clipped fragment to fill the slot.

Only primary down inside visible content starts capture. Reject padding,
nonfinite samples and nonpositive or nonfinite geometry. Browse bubbles.
For each axis subtract the content origin and use page.norm_pt_from_local
with the uncut extent. For its clamped integer q and normalized crop [a,b]
return `a + floor(q * (b - a) / 10000)` in widened arithmetic. Default to
[0,10000]. This deliberately uses page's binary32 quantization before crop
scaling. Map highlights inversely after intersection with the crop.

Clamp captured motion and outside release to the crop. Include the final
sample. Text_Drag uses pdf_reader.drag_rect_polygon from anchor and latest
point. Lasso keeps ordered points. Cancel on tool, geometry, page or binding
change, hide, lost capture, invalid sample or allocation failure. Clear
capture before extraction. Ignore duplicate and stale releases.

For a valid polygon borrow the actual absolute page's text layer and image
regions, call page.select_lasso with source ID, absolute page and present
element ID, then release both leases on every path. Preserve absent text,
sentence expansion, image hits and crop fallback. Invalid polygons and
resource errors emit nothing. Return at most one page.Selection_Extracted
per capture on the requested allocator. Caller runs page.selection_destroy.
Only the gesture and fallback box must lie inside the crop. Whole hit images
and expanded sentence rectangles can extend beyond it. Clip their paint.

## Book interaction and paint

Mount exactly one stable pdf_reader.Reader or catalog_view.Owner and Handle.
Use reader_init, reader_set_range, reader_set_bounds and reader_prepare or
catalog_view.init, set_range, set_viewport and prepare. Use the corresponding
ticket or frame lifecycle. Share pdf_cache and registry polling. Delegate
layout and scrolling to the child. No synthetic page list or scroll counter.

Delegate tool and gestures. `set_tool` maps to pdf_reader tool setting or
catalog_view.set_mode. `down`, `move`, `up` and `cancel` map to the reader
pointer calls or catalog_view.pointer_down, pointer_move, pointer_up and
cancel. Selections come from pdf_reader.reader_selection or
catalog_view.extract. Both hardcode embed_id nil and set source_rev to the
child's source ID. The adapter must therefore overwrite embed_id with the
slot's element ID and source_rev with the original source ID on every emitted
selection, then keep ownership with the caller. Test that no derived crop ID
escapes.

For a cropped book the children record gesture points in crop-relative
[0,10000] space. Map every polygon point back to full-page normalized
coordinates with the same `a + floor(q * (b - a) / 10000)` rule. Extract with
page.select_lasso against the original Page_Source and absolute page, never
by forwarding full-page text layers to the child. Returned rectangles, image
hits and fallback crop_rect are then full-page, with original identity.

Validate local index before page_catalog.absolute_page. For a Reader use
reader_go_to_page and confirm snapshot focus. Catalog_view has no direct
go-to-page. `choose_page` validates the index against [lo, hi), records the
target absolute page in slot state and, when effectively visible with a
positive viewport layout, drives catalog_view.key navigation until
snapshot.focus equals the target, else it fails with a layout error and keeps
the old target. When hidden or not yet laid out, the target is kept and
re-applied once visibility and layout become active, before the first
prepare. Hidden or unlaid-out calls return Deferred, never a false focus
claim. Forward catalog activation as an absolute page. Reject out-of-range
choices unchanged. Forward can_scroll and wheel in both directions. Bubble
outward motion at either end and both directions when content fits. Effective
visibility is host visible AND admitted AND slot visible. Hide cancels
capture, suppresses input and withdraws demand. Show resumes the chosen page.
Forward copied highlights to both children and invalidate paint on change.

For a cropped book adapt the leased Page_Source at the child boundary.
Preserve absolute indices, adjust displayed metadata and project highlights
into crop space. Reuse the page crop math on each requested page
with checked full dimensions. Fit the outward-rounded result to the exact
child raster size. Keep worker calls independent of mutable host state.
The provider contract has no crop ID field. Accept a host identity callback
at init for derived sources. Require a stable, collision-free ID per source
revision and crop, shared adapter state for equal IDs and disjoint IDs for
originals. Reject conflicts before registration.
The shared adapter is refcounted, keyed by derived source ID and owns
immutable state, namely the leased Page_Source and the crop. It is
independent of any slot's opaque element_host mount and its [lo, hi) range,
because pdf_draw_element is bound to one slot's range with local indices and
its Pdf_Slot is freed on retirement. The adapter renders requested absolute
pages itself with page.page_source_render and page.norm_rect_to_px, so slots
with equal crop and different ranges, such as pages 1-2 and 3-4, share one
adapter without out-of-range or wrong-page draws. Each slot holds one
reference. The last release waits for the final pdf_cache consumer barrier
before freeing, so retiring the first slot never frees state a worker uses
for the second. Test both orders of retirement.
Never alias full-page pixels. Report original source identity externally.
Test simultaneous full and cropped views. Do not silently ignore a crop.

## Proof and replay gates

* Lean beside the package proves for 0 ≤ a < b ≤ 10000 and 0 ≤ q ≤ 10000
  endpoint equality, monotonicity, containment and product ≤ 100000000.
  Prove ordered drag corners and nonempty accepted polygon extrema remain
  inside both axes, positive fallback area for nonzero signed area, and
  lo + i < hi ≤ u32 max for i < hi − lo. No admits, sorry or new axioms.
  Compare executable Lean vectors against public Odin outcomes at endpoints,
  offsets, reversed drags, tiny crops and integer limits. Test float rounding,
  clipping and actual extraction separately. These are outside the theorem.
* Quint models admission and interaction interleavings across two slots,
  revisions, failures, capture, hide/show, undo, page choice, delayed frame
  completion and release. Assert current-only publication, bounded points,
  single emission and balanced retirement. Record init then each operation
  and all inputs. Check invariants and replay directed and fixed seeded ITF
  through an importing Odin driver. Apply inputs only. Compare initialization
  and every step including identity, fallback, capture, selection, visibility,
  page, scroll, frame eligibility and live leases. Require nonempty traces,
  action coverage and exact step counts. Save seed and shrink divergences.
  Replay minimized regressions before and after repair under tests/pdf_embed.

## Required regressions

| Public scenario | Independent observation |
| --- | --- |
| Real temporary multipage PDF via pdf_source.open_bytes and page_source | Decode distinct text and asymmetric colored regions on first and later pages. Compare interior pixels, dimensions and absolute indices against fixture constants. Include a source CropBox and an off-center embed crop. |
| Page down, reverse drag, lasso, outside up, Browse, tool switch, cancel, hide/show, resize and degenerate input | Assert exact points, text and ranges, image versus fallback box, source, absolute page and embed ID. Destroy results after release. Check no late or duplicate selection. |
| Shared source, two IDs and two hosts | Different crops, tools, highlights and visibility stay independent. Mutate caller buffers. Release one while the other still draws and selects. |
| Reader and catalog, default and restricted ranges, cropped book | Exercise real navigation, activation, wheel at top, middle, bottom and fitting viewport, hide and resume, highlight replacement and clearing. Read back decoded content and clipped overlay pixels at 1x and 2x through Gekko offscreen targets. Wait for ready images, never accept labels alone. |
| Missing, malformed, invalid lease, stale resolver, swapped payload, newer revision during drag or pending draw | Verify exact fallback or stale error, cleared old pixels, no stale provider input or event, then successful retry with distinct content. Include same-key replacement and delayed up after a new down. |
| Two cropped book slots with equal crop and ranges 1-2 and 3-4, retired in both orders, plus gestures on a cropped book | Pages outside the first range draw correctly, no use after free on workers, selections carry slot element ID and original source, rectangles are full-page. |
| Catalog choose_page while hidden, unlaid out, then shown, and Page frame submit then poll | Deferred result then focus on the chosen page after show. Page textures released only after poll reports completion. |
| Failed acquire, cancellation, allocation sweep, failed upload, eviction, release while loading or submitted | Count every acquire/drop, subscription, consumer, pending frame and allocation through drain. Check rollback and zero leaks or bad frees. |

Keep existing host tests such as `book_crop_is_applied_to_each_selected_page`,
reader `test_text_drag_selection`, catalog `test_wheel_bubbles_at_both_ends`
and bridge `independent_stale_retry_preserves_failure` as separate baselines.
They do not exercise the new public composition.

Require a clean baseline, then one isolated mutation per control. Remove
crop origin, omit embed ID, accept stale up, reuse old revision pixels,
skip catalog highlights, consume an outward wheel and omit lease release.
Require respectively the named point, selection identity, event count,
readback pixel, overlay pixel, consumed flag and drop count mismatches.
Corrupt one replay expectation and require its exact step and field.
Compilation errors, unrelated failures, crashes and timeouts never qualify.
Restore clean copies, compare bytes and rerun each affected positive check.

## Verification handoff

After acceptance add only an isolated `verify:pdf-embed` gate depending on
`build:port-raven` with `.raven/raven builds run` as in adjacent tasks.
Use pinned mise tools. Build and run a separate non-test Odin consumer in
tests/pdf_embed against public imports from open through release. Vet package,
consumer and replay. Use the package-design deps.py compiler closure checks
for production and consumer, require the actual host and view packages,
exclude test sources, fixtures from production and app entry points.
Audit direct imports separately for native Metal and private access.
Run debug and `-o:speed` tests with `-vet` and
`-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and tracking allocators.
Require all named cases, proofs, replay, controls and offscreen readbacks.
Missing tools, skipped device checks or incomplete logs fail the gate.

Resolve `root=$(python3 -B scripts/odin_paths.py)` before HOME changes.
Use `mktemp -d "$root/run.XXXXXXXX"` for TMPDIR, TMP and TEMP and clean only
that run on exit. Keep fixtures, mutations, traces, binaries and complete
logs in a fresh .raven subtree. No windows, active app or live data.
Coordinator runs these foreground checks once and records each final exit
status and full log path. Leave aggregate wiring to integration.

```sh
git diff --check HEAD
mise run --jobs 1 verify:pdf-embed
mise run --jobs 1 test:pdf-window
```
