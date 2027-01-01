# Read-only document host

The behavior map and acceptance criteria live in design.md. This file records
what the code does, the upstream limitations found, and the verification
status for the current visit. This visit edits only `odin/document_host/`.
Scope note: commit `e4d3359` (an earlier visit) also modified
`odin/document_view/snapshot.odin` (+10 lines, `stroke_segment`) outside
that boundary; that change predates this visit and is recorded here rather
than described as in-scope.

## Architecture

The headless `Host` owns source identity, selection, capture and navigation
through a private `document_view.View`. `Snapshot` exposes directed byte
endpoints and the retained preferred x. The interaction replay converts the
Quint scalar indices to UTF-8 offsets before comparing every projected field.

Publication: `sample`/`stage_rows`/`measure`/`publish` implement the ticket
protocol. Admission is the proved `admit` helper in geometry.odin, called by
`ticket_current_locked`; visible row/slot windows in `publish` use the proved
binary-search `row_window`; media stacking in `build_media_locked` uses the
proved `stack_step`. Measurement may leave staged rows reusable by a fresh
ticket; a stale publication cannot replace a current stamp. The publication
replay checks liveness through Host queries and observes real source
versions, stroke state and selection.

Native: `native.Surface` owns per-line `rich_layout` plans and the
`rich_paint` painter, borrows media providers for a frame, and routes
pointer/key input through the Host. `surface_prepare_published` shapes each
logical line separately, stages rows through the Host ticket protocol and
publishes one text+media geometry. Per-line plans are reused when an exact
shape key (owned display bytes, rebased spans/marks/blocks, width) matches exactly;
selection backgrounds are rebuilt per line into owned background slices and
painted on the published path, merging only touching/overlapping visual
intervals so disjoint bidi selection pieces never paint over the glyphs
between them. Glyphless whitespace (spaces/tabs) falls back to the
positive intervals between neighbouring bracketing position stops
(positions are visual-x ordered) whose byte intervals overlap the
selection, so whitespace-only selections paint instead of collapsing
to dropped zero-width points. An unchanged prepare (same epoch, source version, model
generation, selection, scroll, metrics, fit, live stamp) returns the stamp
with no shaping, measure, publish or provider work (`warm_reuses`). A
scroll-only or selection-only change republishes through
`surface_prepare_warm`, gated on the current `host.row_ticket` still
matching the ticket the retained index was published under: retained
shapes and the Host's active measured index are reused with no per-line
compare/shape/stage/measure, only the visible window (found by binary
search over the retained line tops and snapped slot tops) is projected,
elements are reused from a cache sorted once per (source epoch, DV
version), and `fast_reuses` counts these. If `host.search`,
`host.invalidate` or `host.invalidate_rows` retired the Host index
behind the Surface's back, the ticket no longer matches (and
`host.media_slots` reports none), so warm prepare declines with
`handled=false` and the cold path restages from the retained shapes
instead of failing with `.Layout`; owned media lists are only swapped
into the Surface after `host.publish` succeeds, and marker splits
binary-search the first candidate element instead of scanning every
earlier element per run. A scale-only or width-only resize
retires the old Host stamp immediately in `surface_resize` via
`host.configure` (advancing the geometry epoch / row_revision) and
takes the cold path; a scale-only change reuses the retained logical
plans by exact shape key with no reshaping (`shaped_lines` unchanged).
`lines_compared` / `lines_shaped` / `shaped_lines` count the cold path.
In the Host, `publish` finds its visible row and slot windows by binary
search directly over the stored rows and snapped slot bands
(`row_window_rows`/`slot_window_rows` in `publication.odin`) instead of
copying every band into a temporary slice. Media stacks snap
once at `ceil(slot top - scroll)` (`media_geo` in `native/published.odin`,
mirrored in `publication.odin` validation, hit search and bounds), so a
fractional scroll cannot widen the clip a point beyond the raw slot.
`surface_encode_published` binary-searches the visible window over the
retained tops (no O(N) band slice), refuses more than 4096 visible text
lines plus one media panel with `.Limit` (retiring the publication), and
checks i32 viewport narrowing before encoding. Overlays are preflighted
before any encoder opens (`surface_overlay_prepare`: sprite
rasterize/upload/pin/evict for the streaming dot and Hop labels, lasso
quad batching; refusal returns `.Limit` before `gpu.begin_clear`), then
emitted inside the overlay pass: the clipped lasso polyline via
`gpu.emit_quads`, the streaming dot over the visible window only, and Hop
labels in reverse rank order (nearest painted last) via a Surface-owned
`text.Sprite` cache (4097 entries / 16 MiB, pinned until abandonment or
terminal settlement, then evictable).

Platform text queries use UTF-16. Gekko owns the GPU implementation; a
failed provider aborts the frame and an abandoned sequence must be settled
before teardown. The Darwin client converts panel rects/points through
view bounds, `isFlipped`, `convertRect:toView:nil`,
`convertRectToScreen:` (and their inverses), routes Cmd/Shift/Ctrl/Alt
modifiers and arrow shortcuts, consumes Escape only when focused, and
forwards unknown modified shortcuts to the next responder instead of
`interpretKeyEvents:`. `surface_pointer` Shift-click extends text selection
from the drag anchor and media selection to the far marker edge.

Rich staging on `bind` validates spans (strictly increasing scalar
endpoints in range, finite present colors/highlights, finite positive
present font sizes) and blocks (strictly increasing in-range lines, known
alignment, finite indent/spacing/background) before any DV commit, then
deep-copies presentation rows with `store_restore` so caller playback state
is not cloned (videos get default playback from the rich package itself).

## Upstream reproductions (executable)

1. **Gekko IME session mutates before notification.**
   `native/client_test.odin` initializes a Gekko IME session with `"ab"`,
   selection 0, calls `ime.insert_text(&sess, "x", {0, 0})`, and observes
   `ime.session_read(&sess).text == "xab"`. No changed hook can veto the
   mutation, because it already happened inside `insert_text`. The
   read-only installer in `native/client.odin` is used instead of
   attaching that editable session.
2. **`RL.layout_block` uses viewport width for block width.**
   `native/surface_test.odin` builds one block element of width 20 in a
   200-point viewport through `rich_layout.build` and observes a raw media
   rect width of 200 (`build.odin` passes `b.viewport.w` to `push_block`).
   The Host therefore never relies on `RL.layout_block` to fit-to-width;
   fitted media comes from `fit_slot` in the Host index.

## Proofs, vectors, replay, mutants

`proofs/Verified.lean` now also proves the `fitH` proportional-error bound
(`q*w ≤ h*w' < (q+1)*w`), `fitH` exactness at `w' = w`, `filter_eq_take`
for strictly increasing prefix lists, the greatest-prefix characterization
of `floorPos` (`floorPos_take_eq_filter`: the taken prefix of length
`floorPos + 1` is exactly the units at most the request, with
`floorPos_take_spec`/`floorPos_roundtrip_take` for membership and
boundary round-trips), `floorPos` monotonicity, `visible_intersection` idempotence
and translation invariance, the `windowSpec` interval property under
ordered-band monotonicity, and the combined `chooseStop` membership +
minimality spec. `proofs/Oracle.lean` emits `window`, `inter` and `stop`
vector families alongside the existing ones; `check.py` cross-checks every
family against an independent Python reference and Odin production helpers
compare in both modes.

check.py now also runs single-change mutants against the publication replay
(serial skip), the interaction replay (preferred-x goal reset) and the
native path (transparent selection backgrounds must fail the published
highlight readback), each with a clean baseline. The test visit added three
geometry mutants killed by the oracle vectors (fit minimum-one height,
row_window touching bottom edge, visible_intersection touching edge) and
empty-list Lean boundary theorems (`floorPos_nil`, `chooseStop_nil`,
`filter_eq_nil_of_all_gt`); see tests.md. A later test visit added four
more vector-killed mutants (`checked_end_boundary_strict`,
`fit_upscale_allowed`, `window_touching_top_included`,
`stop_byte_tie_inverted`), six Lean boundary theorems
(`floorPos_singleton_zero`, `floorPos_pair_middle`, `chooseStop_singleton`,
`fitW_no_fit`, `checkedEnd_zero_length`, `capCount_absorbs_at_cap`), and
reducer-level Vim phase pins (Pending_G/Reject_Motion/Reject_G/
Reject_Argument, Ctrl clearing, cap absorption) beside the existing
count oracle; see tests.md. Pending the separate verify step. The allocation sweep
additionally faults rich clone, lasso start/move/release,
configure/sample/stage/measure/publish ordinals with the same
retry-and-preserve contract, and the native surface test faults every
recoverable `rich_layout` build ordinal and rebuilds cleanly. The deps gate requires
`odin/document_host/native` (and Gekko window/gpu/text) in both the native
and example closures, forbids it in the headless closures, and asserts
exact directory membership. The window smoke uses the published
prepare/encode path, routes copy/edit/text queries through the installed
Darwin view selectors with native/direct/synthetic counts reported
separately, and runs under a tracking allocator (`leaks=0 bad_frees=0`
required).

## Verification status

Pending the separate Riela verify step. The previously cited run
(`.raven/document-host-7x74pjer/commands.log`, exit 0) is superseded: its
transcript started before the `5c36cea` edits landed, so `HEAD`'s
`check.py`, `example` and `deps` never executed against that tree
(split-brain log, review.md finding 1). No pass is claimed here; the
fresh `.raven/document-host-*/commands.log` and final exit code from the
verify run that follows these edits are authoritative. This visit used
file reading/editing tools only, so every command result below is
unexecuted until that run. Repairs in this visit: snapped media bases
(fractional scroll), overlay preflight before any encoder opens with
`.Limit` refusal, Hop labels nearest-last, warm scroll/selection/scale
fast path projecting only the visible window, encode/overlay binary
search instead of O(N) band walks, per-interval bidi selection
backgrounds, exact `deps` directory memberships plus recursive
direct-import scans (gputest/smoke forbids retained for native and
example), and an explicit post-conversion registration recheck in
`imp_client_character_index` (in addition to the existing
`client_geometry_current` stamp recheck). This visit additionally
repairs the warm-prepare ticket gate (search/invalidate/
invalidate_rows fall back to cold instead of failing `.Layout`),
scale-only resize retirement via `host.configure` in
`surface_resize`, glyphless-whitespace selection intervals, and the
O(N)/O(M) publish/warm scans (direct binary searches plus a
once-per-epoch sorted-elements cache); see tests.md. All results
remain pending the separate verify step.

The finite window probe republishes the selection before asking AppKit
for geometry. Intersecting the requested bytes with the first visual row
once preserves the logical UTF-16 range across multiple glyphs and visual
reordering. The probe requires location 0 and length 3 for こんに. Its
watchdog is joined and destroyed before allocator accounting.

The debug window run observed eight native calls, nine independent edit
rejections, two resizes, three completed GPU submissions and zero leaks
or invalid frees. The client test drains deferred releases while the
responder chain and counter are alive. Run the native tests on the main
thread. The full verification and independent review remain pending.

### Visible row interval

The public Band query, installed Stored_Row query, and cold native Row projection
use the same generic binary search in geometry.odin. Cold publication iterates
the half-open interval directly and writes at the row index minus its start.
It allocates neither a copy of all bands nor a list of visible indices.
Media slots retain their separate scroll-dependent pixel snapping.


## Pipe tables and editor geometry

`cells.odin` validates byte and stop partitions and uses column x, then visual-line y, for hits. Up and down preserve the preferred x across visual lines and logical rows. The native cold and warm paths publish the same logical band and the clipped runs of its visible cell lines.
