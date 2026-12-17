# Read-only document host

The behavior map and acceptance criteria live in design.md. This file records
what the code does, the upstream limitations found, and the verification
status for the current visit. All changes below are under
`odin/document_host/` only.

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
painted on the published path. An unchanged prepare (same epoch, selection,
scroll, metrics, fit, live stamp) returns the stamp with no shaping,
measure, publish or provider work (`warm_reuses`); `lines_compared` /
`lines_shaped` / `shaped_lines` count the rest. `surface_encode_published`
binary-searches the visible window with `row_window`, refuses more than
4096 visible text lines plus one media panel with `.Limit` (retiring the
publication), and checks i32 viewport narrowing before encoding. Overlays
drawn on the same encoder after the panels: the clipped lasso polyline via
`gpu.emit_quads`, the streaming dot on the last line of a streaming entry,
and Hop labels via a Surface-owned `text.Sprite` cache (4097 entries /
16 MiB, pinned until abandonment or terminal settlement, then evictable).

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
for strictly increasing prefix lists (greatest-prefix characterization of
`floorPos`), `floorPos` monotonicity, `visible_intersection` idempotence
and translation invariance, the `windowSpec` interval property under
ordered-band monotonicity, and the combined `chooseStop` membership +
minimality spec. `proofs/Oracle.lean` emits `window`, `inter` and `stop`
vector families alongside the existing ones; `check.py` cross-checks every
family against an independent Python reference and Odin production helpers
compare in both modes.

check.py now also runs single-change mutants against the publication replay
(serial skip), the interaction replay (preferred-x goal reset) and the
native path (transparent selection backgrounds must fail the published
highlight readback), each with a clean baseline. The allocation sweep
additionally faults rich clone, configure/sample/stage/measure/publish
ordinals with the same retry-and-preserve contract. The deps gate requires
`odin/document_host/native` (and Gekko window/gpu/text) in both the native
and example closures, forbids it in the headless closures, and asserts
exact directory membership. The window smoke uses the published
prepare/encode path, routes copy/edit/text queries through the installed
Darwin view selectors with native/direct/synthetic counts reported
separately, and runs under a tracking allocator (`leaks=0 bad_frees=0`
required).

## Verification status

Pending the separate Riela verify step, which runs `check.py` in the
foreground. Unexecuted in this implementation visit (file tools only): all
groups. Report any result from that run against the fresh
`.raven/document-host-*/commands.log` it prints; an incomplete manifest
(`status: "incomplete"`) is not a pass. Per-run logs stay under the active
Raven home; see tests.md for reproduction commands.
