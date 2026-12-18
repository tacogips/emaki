# Implementation: `odin/space_editor`

Production host for editing documents on projected planes, built against the
real `odin/space` scene and `odin/rich_editor` panels. `design.md`,
`proofs/SpaceEditor.lean` and `editor.qnt` are unchanged; this note records
how the approved contract is realized, and what remains outside this gate.

## Files

| File | Role |
| --- | --- |
| `space_editor.odin` | Host/Storage ownership, lifecycle, binding add/remove, body validation, coordinate mapping, public queries |
| `input.odin` | Focus/capture reconciliation, pointer and keyboard/IME input, wheel, camera ops, flight, background and touch gestures |
| `frame.odin` | frame() publication with work priorities, geometry() caret/selection/marked quads, ime_bounds() |
| `snapshot.odin` | Version-1 host Snapshot save/load with staged candidate storage |
| `map.odin` | Application mind-map layer: rooted tree, collapse/move/relink, derived visibility/connectors, bounded graph undo/redo, validated map save/load |
| `consumer/main.odin` | Executable public-API scenario; prints `SPACE_EDITOR_CONSUMER_OK` only after every effect checks |
| `replay/main.odin` | Quint ITF replay of `editor.qnt` through the public API |
| `controls.py` | Directed Quint + replay, tampered-trace rejection, independent vectors on an isolated mirror, left-inset mutation baseline/failure/restore |
| `space_editor_test.odin` | `#+test` suite (also see `tests.md`) |

All production sources carry `#+build darwin`. Relative imports only; no new
dependencies, no direct platform or GPU calls (`odin/space`, `odin/rich_editor`,
`odin/rich_commands`, `odin/rich_layout`, `odin/typography`, base/core, and
Gekko gpu/window value types). Only `replay/` imports `vendor/raven/quint-odin`.

## Ownership

`Host` is a noncopyable shell (`st: ^Storage`, `busy: int`) pointing at one
heap `Storage` holding the `space.Scene`, `space.Scratch`, the fixed
`[]Binding` array and transient gesture/flight state. Each occupied binding
owns exactly one `rich_editor.Panel` in place (stable because the binding
array never grows or moves) and one live `space.Handle`. Every mutating
operation runs under a `enter`/`leave` busy guard, so reentry (including from
callbacks) returns `Busy`. `init` validates style, capacities and allocation
sizes, then builds storage in order and unwinds in reverse on failure,
leaving the zero host safe to close. `close` refuses with `Busy` while the
host is busy or any panel is busy/adapted/media-attached, leaving everything
owned for retry; otherwise it cancels gestures/flight and destroys panels,
then scratch, scene, bindings and storage, and zeroes the host (repeat close
is `Ok`). Text borrows from queries expire on the next host mutation; style
backing data (for example a named font) must outlive the host. All storage
uses the caller allocator with matching frees, including snapshot strings.

`Key` is `(epoch, serial)`; the epoch starts at 1 and only a successful
`load` advances it, so pre-load keys are stale afterwards and serials are
never recycled within an epoch.

## Operations

Values come before `Status` on every query. Status precedence is `Closed`,
then `Busy`, then `Stale` (epoch/serial mismatch, including zero), `Hidden`,
`Unfocused`, `Read_Only`, `Wrong_Pointer`, `Stale_Frame`, `Miss`, then the
preserved `space` statuses (`Duplicate`, `Full`, `Exhausted`,
`Out_Of_Memory`); panel `Allocation` maps to `Out_Of_Memory`, `Overflow` to
`Exhausted`, and other panel errors to `Panel_Error` with the original
`rich_editor.Error` retained in `panel_error`.

- `init(host, allocator, capacities, camera, viewport, style)`, `close`.
- `add(plane, body, utf8, read_only) -> Key`: validates UTF-8 and body,
  reserves a free binding, stages the panel (init with nil rich store,
  configure unfocused, layout), publishes via `space.add` and stores the
  serial with no further fallible work; staged panels are destroyed on error.
- `remove`, `set_visible` (reconciles input before hiding), `update`
  (pose only; dimension changes are `Invalid`), `set_connectors`,
  `get_plane`, `body_of`, `enumerate` (ascending serial), `issued`,
  `camera`, `viewport`, `connector_count/at`, `interaction`, `document`,
  `committed_text`, `active_text`, `focus_revision`, `counts`, `capacities_of`,
  `current_epoch`, `current_token`.
- Mapping: `panel_point` = `space.to_local` minus `(left, top)` divided by
  `units`; `client_point` applies the inverse body transform then
  `space.to_client`. Body validation requires nonnegative finite insets,
  `units` in `[1e-6, 1e6]`, and each remaining extent divided by `units` in
  `[1, 1e6]` (and `< 1e7` panel points). Panels are configured with origin
  zero, bounds = clip = panel size, gutter disabled, metrics scale 1 and
  positive ceil pixel sizes. All planes are bound and opaque; the foremost
  hit owns its body, padding returns `Miss` without clicking through, and
  read-only panels stay selectable.

## Input routing

- `focus`, `blur`, `invalidate`, `cancel`: before any focus switch, blur,
  invalidation, hide, removal or close, the affected panel is released in
  order — panel `Up`, `space.cancel`, `Cancel` while focused (discarding the
  IME preview before configure could accept it), configure unfocused,
  `space.blur`. `cancel` alone releases capture while preserving focus and
  composition. Culling alone (frame classification) never changes focus.
- `down(client, pointer)`: rejects existing capture with `Busy` before
  picking; on a body hit it focuses, cancels any remaining preview even on a
  same-panel down, sends the panel `Down` once at the pick-derived panel
  point, and captures via `space.down` only if the panel reports dragging.
  `drag` uses the unrestricted inverse map through the captured owner (never
  repicks) and forwards outside coordinates; a failed inverse cancels the
  capture and invalidates the editor. `up` is pointer-checked; wrong IDs
  leave capture untouched. Dispatch failures propagate with actual
  focus/capture reconciled and no dependent action attempted.
- `input(key, event)` / `input_tagged(key, focus_rev, event)`: only
  `Insert, Select, Key, Mark, Commit, Cancel, Unmark` are accepted (pointer
  and scroll kinds are rejected here as forged shapes). UTF-8 and range
  ordering are validated; precedence is Stale, Hidden, Unfocused, then
  Read_Only, under which `Select` and `Cancel` remain allowed and all keys
  and text transactions are denied. Tagged input whose focus revision is no
  longer current is dropped as `Unfocused`. `panel_history(key, redo)` spells
  command-Z / shifted command-Z through the same path. No shadow IME or
  second edit history exists: committed text is `rich_commands.text` on
  `panel.cmds`, active text is the preview while composing.
- `wheel(client, dy, precise, modified)`: plain wheel over the focused body
  sends `Scroll` unchanged to that panel; anything else zooms by
  `exp(0.002 * d)` with `d = -dy` (precise) or `-dy * 16` (line units),
  rejecting exponents outside `[-13, 13]` before `math.exp`.
- `background_begin/move/end`: primary orbit at 0.25 degrees per pixel,
  shift/secondary pan via `space.pan`, middle-button pan anywhere
  (`Pan_Anywhere`), and a tap within 8 points blurs. Pointer identity is
  checked on move/end.
- `touch_begin/move/end`: two tracked slots. The first touch follows editor
  routing, then background orbit. A second touch anywhere cancels editor
  capture before pinch and ends orbit/pan; pinch zooms by old/new separation
  (each floored at 1) then pans by midpoint delta, rolling the camera back
  if the pan fails. Further touches are ignored including moves and ends;
  after either participant lifts, the survivor is consumed until lift with
  no tap, orbit or selection. Duplicate active IDs are `Invalid`.
- `set_camera`, `resize`, `orbit`, `pan`, `zoom` delegate to `space`.
  `fly_to`/`tick` interpolate target, pitch, near/far and FOV linearly, yaw
  by the shortest wrap, distance log-linearly, under cubic ease in/out
  (`4t^3`, then `1 - 4(1-t)^3`); projection switches at flight start, zero
  duration completes immediately, endpoints and monotone elapsed
  `[0, 1e9]` are validated, and direct manipulation, replacement flight,
  load and close stop the flight so later idle ticks cannot overwrite a
  gesture.

## Frame, geometry, IME bounds

`frame(host, records, paint, spans, work)` finishes pending panel layout
first, copies `space.frame` records/paint/spans into caller buffers before
any scratch reuse, rebuilds work priorities from displayed paint only
(focused first, then changed panels by descending last damage revision,
then front-to-back, each item carrying generation and `raster_scale`), and
issues a fresh `Token{epoch, revision}`. A failed frame publishes no
counts. Any effective change (focus, preview, edits, scroll, resize,
gestures, frame) increments the revision, and exhausted counters are
rejected before work; generation headroom is preflighted (32 below max u64)
for participating panels before multi-step changes.

`geometry(key, token, selection_out, marked_out)` and
`ime_bounds(key, token, range)` reject obsolete tokens with `Stale_Frame`,
ensure layout, consume the current view synchronously, clip every
caret/selection/marked rectangle to panel bounds (retaining zero-width
visible carets), and map TL, TR, BR, BL separately through the inverse body
transform and `space.to_client`, returning each quad plus coordinate
extrema. Geometry uses the pick-derived local point for primary down/wheel,
and layout rows already account for scroll (rows are built at
`viewport.y - scroll_y`), so scroll is never added to events or subtracted
again from bounds. Absent fragments, singular inverses and depth rejections
report `Miss`; no two-corner shortcut or partial quad is returned.

## Snapshot and mind map

`save(allocator) -> Snapshot` returns an independent version-1 snapshot:
the `space.snapshot` plus one owned `(serial, body, committed UTF-8,
read_only)` row per plane including hidden ones, in ascending serial order.
Preview, selection, scroll, history, gestures and viewport are transient.
`snapshot_destroy` frees partial and complete owners. `load` validates
magic/version before `space.restore`, then capacities, UTF-8, bodies and
the exactly-one-row-per-serial join in both directions; it restores into
fresh storage with the current viewport, builds and lays out all panels by
serial, and only then swaps the storage pointer, advances the epoch, clears
transient ownership and retires the old storage without moving panels.
Failures dispose the candidate only, leaving the live scene intact.

The map layer (`map_init`, `map_add`, `map_collapse`, `map_move`,
`map_relink`, `map_undo`, `map_redo`, `map_node`, `map_count`, `map_save`,
`map_load`, `map_destroy`, `map_snapshot_destroy`) stores parent serial
(zero for the sole root), collapsed flag and explicit centre per serial,
traverses children by ascending serial, seeds the root at the origin,
places successive levels at `+320` in X with siblings on a radius-140
circle in YZ at the golden angle, derives visibility from strict ancestors
and one cubic connector per visible child (ID = child serial, anchors
parent `(1, .5)` to child `(0, .5)`, both tangents `(dx/2, 0, 0)`), and
applies staged, prevalidated updates. History is bounded (full rejects
before mutation), cleared redo on new edits, and never replaces text.
`map_load` validates version, one node per plane, one root, valid parents,
no self/duplicate edges or IDs, parent walks reaching the root within the
node count, matching centres, derived visibility and the exact derived
connector list (endpoints, tangents, order, style) before publishing;
duplicates are `Duplicate`, other inconsistencies `Invalid`, and history
clears only on successful replacement. Saving is owned in-memory only;
file encoding belongs to the embedding application.

## Proof and replay correspondence

`proofs/SpaceEditor.lean` proves removal validity, live routing and
`no_late_drag` for arbitrary pointer IDs (mirrored by `release_binding` +
`remove` and the reuse assertions in the consumer/test suite), and the
two-sided unique serial join (`unique_join`, `reject_missing`, with the
shuffled/duplicate/surplus `join_vectors`) mirrored by the snapshot/map
validation in `validate_snapshot_docs`/`validate_map_snapshot`. The theorems
assume no counter wrap and cover ownership and the serial join only, not
Odin memory behaviour, graph validity or floating math.

`replay/main.odin` decodes only `op/id/arg` from `editor.qnt` traces against
the design fixture (two 200x100 billboards at x = -150/150, zero insets,
unit scale, capacity 2 planes / 0 links, Helvetica 16/20, orthographic
800x600, distance 300, FOV 90), drives the public API (`down` at the fixed
clients (255,260)/(555,260); `mark`/`commit` with explicit UTF-16 `[0,1)`
replacement; `restore` from the saved initial fixture and `badRestore` with
an invalid-version copy), and compares lower-camel status plus every `st`
field — epoch, issued, right serial or zero, focus, owner, pointer, marked
owner, and the real committed left/right strings — through public queries.
Unused fields must be zero, repeated init is rejected, and no expected
field drives dispatch.

## Consumer and controls evidence

`consumer/main.odin` edits two overlapping documents (front drag selection,
marked preview discarded on focus switch, commit and undo/redo on the
second), verifies wheel scroll versus zoom, both background gestures, both
touch orders with an ignored third finger, an interrupted flight, resize,
fresh work priorities and stale-geometry refusal, branch collapse/expand
with text history intact, move/relink with graph undo/redo, read-only
denial, rejection of duplicate, cyclic, dangling, malformed-version and
over-capacity candidates with unchanged live state, then save/reopen with
old keys stale, camera/links/visibility/text/read-only restored, continued
editing, and clean plus `Busy`-refused teardown. It exits nonzero on any
mismatch before printing `SPACE_EDITOR_CONSUMER_OK` alone on its line.

`controls.py` runs the three directed Quint tests through replay, rejects
tampered traces at the corrupted `st.marked` and `st.epoch` fields and a
malformed trace, compares the design numerical witnesses (orthographic
`(330,260) -> (20,16)`, outside `(-80/3,16)`, resized `(210,500)`, the
`+90` degree Z-rotation perimeter quad, and the perspective `(270,230)`)
against an isolated-mirror Odin harness within `1e-7`, runs the directed
coordinate/allocation-sweep/busy-teardown tests, and demonstrates the
omitted-left-inset mutation failing the intended coordinate assertion
between two passing baselines. Full subprocess logs are preserved in the
evidence directory; `SPACE_EDITOR_CONTROLS_OK` prints only on complete
success.

## Native handoff (not established by this gate)

This delivery is headless: it cannot establish live keyboard or GPU
presentation. The remaining integration is explicit:

- AppKit window adapter: translate screen/window points including Y
  direction, track native capture loss, synchronize the focused UTF-16
  input client (queued input must carry its key and focus revision and be
  dropped after a focus change — see `input_tagged`), invalidate candidate
  bounds after camera/layout changes, and detach before release. Exercise
  keyboard, accessibility, cancellation and IME on device.
- Gekko texture pass: consume copied `frame` work, settle raster updates,
  composite premultiplied textures in paint order, define transparent
  margin coverage and a depth-only plane prepass for depth-tested
  connectors without depth writes. Bound texture residency, retire
  submitted pins on completion, abort abandoned frames, drain before
  teardown, and test resize, device loss and overlap pixel readbacks.

Neither live input nor GPU presentation is claimed by the consumer,
replay or controls evidence.
