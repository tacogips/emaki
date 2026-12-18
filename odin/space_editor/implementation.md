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
uses the caller allocator with matching frees, including snapshot strings. The consumer host budgets
1024 spans: each visible cubic connector tessellates into 24 chords and a
chord crossing up to 4 displayed planes can split into up to 13 spans, so
its 3 live connectors need up to 936 spans (a 64-span budget correctly
reported `Full` at the first frame).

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
  (pose only; dimension changes are `Invalid`),
  `set_connectors([]Connector)`: the host-level `Connector`/`Anchor`
  types carry a `Key` (epoch + serial) on element anchors, built with
  `host_element_anchor(key, u, v)` / `host_world_anchor(p)`. Every
  element key is validated through `lookup` (both fields) before the
  list is converted into the preallocated `capacities.links`-bounded
  `[]space.Connector` scratch in `Storage` and forwarded to
  `space.set_connectors`, so a pre-load key is `Stale` even when its
  serial is live again in the new epoch. Shape is `Invalid`, stale
  keys `Stale`, duplicate ids `Duplicate`, then over-capacity `Full`,
  with nothing published on any rejection,
  `get_plane`, `body_of`, `enumerate` (ascending serial), `issued`,
  `camera`, `viewport`, `connector_count/at`, `interaction`, `document`,
  `committed_text`, `active_text`, `focus_revision`, `counts`, `capacities_of`,
  `current_epoch`, `current_token`.
- Mapping: `panel_point` = `space.to_local` minus `(left, top)` divided by
  `units`; `client_point` applies the inverse body transform then
  `space.to_client`. Body validation requires nonnegative finite insets,
  `units` in `[1e-6, 1e6]`, and each remaining extent divided by `units` in
  `[1, 1e6]` (and `< 1e7` panel points). The pose quaternion is likewise
  validated in `add`, `update` and snapshot load: components bounded by
  `1e9` with norm at least `1e-12`, so a zero quaternion is `Invalid`
  even on a billboard instead of being silently stored as identity. The `< 1e7` bound is enforced
  before f32 narrowing in `panel_point`, `client_point`, primary down,
  captured drag (mouse and touch), and every geometry corner mapping; a
  captured drag outside the domain reconciles like a failed inverse.
  Panels are configured with origin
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
  Counter exhaustion is preflighted before that release starts:
  `focus_idx` rejects `focus_rev == max(u64)` before releasing the old
  panel (and bumps the revision if the old panel was already released
  when the new focus then fails), and `blur`, `invalidate` and
  `set_visible(..., false)` preflight `gen_ok` on the panel they are
  about to release. `touch_end` preflights `rev_ok` before zeroing the
  touch/background state on the editor-lift and tap-blur paths.
- `down(client, pointer)`: rejects existing capture with `Busy` before
  picking; on a body hit it focuses, cancels any remaining preview even on a
  same-panel down, sends the panel `Down` once at the pick-derived panel
  point, and captures via `space.down` only if the panel reports dragging.
  `drag` uses the unrestricted inverse map through the captured owner (never
  repicks) and forwards outside coordinates (the panel then retains its
  out-of-clip selection); a failed inverse cancels the
  capture, invalidates the editor and bumps the revision so pre-drag
  frame tokens retire. Partial `down` failures after a completed focus
  transfer or preview cancellation bump the revision the same way.
  `up` is pointer-checked; wrong IDs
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
  routing, then background orbit; a single-finger background touch ending
  within 8 points is a tap and blurs. While a touch owns the background
  gesture, mouse `background_move`/`background_end` are `Busy` and `cancel`
  does not clear it. A second touch anywhere cancels editor
  capture before pinch and ends orbit/pan; pinch zooms by old/new separation
  (each floored at 1) then pans by midpoint delta, rolling the camera back
  on failure with finger positions staged until both succeed. Further touches are ignored including moves and ends;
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
rejected before work: every mutating operation preflights `rev_ok`
(revision below max), `set_focus_panel` rejects focus-revision
exhaustion, and generation headroom is preflighted (32 below max u64)
for all participating panels — including the previously focused panel
being released — before multi-step changes. Each panel's last-damage
revision is stamped by `bump_rev` at the revision of the edit that
damaged it, so panels damaged in sequence between frames keep distinct
descending priorities.

`geometry(key, token, selection_out, marked_out)` and
`ime_bounds(key, token, range)` reject obsolete tokens with `Stale_Frame`,
ensure layout, consume the current view synchronously, clip every
caret/selection/marked rectangle to panel bounds (retaining zero-width
visible carets), and map TL, TR, BR, BL separately through the inverse body
transform and `space.to_client`, returning each quad plus coordinate
extrema. Geometry uses the pick-derived local point for primary down/wheel,
and layout rows already account for scroll (rows are built at
`viewport.y - scroll_y`), so scroll is never added to events or subtracted
again from bounds. Absent fragments (including a range starting beyond
the active text, which the underlying query would clamp to an end caret),
singular inverses and depth rejections
report `Miss`; a hidden plane reports `Hidden` from both queries,
checked immediately after fetching the plane so it outranks absent or
scrolled-off fragments and out-of-range `Miss` results; a
non-nil selection/marked buffer too small for the visible rects reports
`Full` instead of truncating (a nil buffer declines that output). No
two-corner shortcut or partial quad is returned.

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
applies staged, prevalidated updates: every graph edit (collapse, move,
relink, undo, redo) stages the candidate records and validates them —
the full batch revision budget (`len(nodes) + 2` increments: one update
plus a `set_visible` per node plus `set_connectors`, preflighted as
`revision <= max(u64) - (len(nodes) + 2)` so a failure cannot strand
live planes moved with no revision left to roll back), generation
budgets, derived visibility and the complete connector list against a
disposable scene holding the candidate centres — before any live panel
is touched, rolling node and plane back together on failure; `map_add`
preflights its 3-increment batch budget, the `issued == max(u64)` wrap
guard, and the candidate link count against host capacity before
publishing, and publishes the new plane already hidden when its parent
chain is collapsed, so a `Full`/`Exhausted` add leaves the issued
high-water and redo stack intact. Derived connectors are converted to
current-epoch host `Connector` keys before `set_connectors`.
Snapshot validation scratch allocates from the target map's
allocator, never the borrowed snapshot's. History is bounded (full rejects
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
Every query status must be `Ok` for live keys; unique panel
focused/dragging/marked ownership is checked across all live panels
(dual owners diverge rather than overwrite), and active text must be
`"m"` exactly while a panel holds the marked preview, committed text
otherwise. Unused fields must be zero, repeated init is rejected, and no
expected field drives dispatch.

## Consumer and controls evidence

`consumer/main.odin` edits two overlapping documents (beta asserted as
the foremost plane in the overlap, front drag selection,
marked preview discarded on focus switch, commit and undo/redo on the
second), verifies wheel scroll versus zoom, both background gestures, both
touch orders with an ignored third finger — the editor-first touch must
capture beta under its pointer before the second touch cancels capture,
with no skip path — an interrupted flight, resize,
fresh work priorities and stale-geometry refusal, branch collapse/expand
with text history intact, move/relink with graph undo/redo, read-only
denial, rejection of duplicate, cyclic, dangling, malformed-version and
over-capacity candidates (the over-capacity case against a populated
smaller host/map) with unchanged live state, then save/reopen with
old keys stale, camera/links/visibility/text/read-only restored, continued
editing, and clean plus `Busy`-refused teardown. It exits nonzero on any
mismatch before printing `SPACE_EDITOR_CONSUMER_OK` alone on its line.

`controls.py` runs the three directed Quint tests through replay, rejects
tampered traces at the corrupted `st.marked` and `st.epoch` fields, a
malformed trace, a non-zero unused action field (asserting
`ACTION_REJECTED` at the tampered focus step), a repeated init (asserting
`step 1 action init kind ACTION_REJECTED`) and an empty trace (asserting
`step 0 action - kind BAD_TRACE`), and compares the design numerical
witnesses — computed
independently in Python with homogeneous 4x4 plane/projection matrices
including fractional-divide perspective and a tilted perspective quad
whose extrema fall on opposite corners (defeating a two-corner shortcut):
orthographic `(330,260) -> (20,16)`, outside `(-80/3,16)`, resized
`(210,500)`, the `+90` degree Z-rotation perimeter quad, and the
perspective `(270,230)` — against an isolated-mirror Odin harness within
`1e-7`. The harness also drives `frame` + `ime_bounds` on the tilted
perspective plane and emits the production quad corners with their
recovered panel rectangle corners; Python re-projects all four corners
independently, checks the panel rectangle is axis-aligned, compares
every corner and the four-corner `min`/`max` extrema, and proves a
TL/BR shortcut could not reproduce those extrema. It runs the directed
coordinate/allocation-sweep/busy-teardown tests, and demonstrates the
omitted-left-inset mutation failing the intended coordinate assertion
between two passing baselines. Full subprocess logs are preserved in the
evidence directory; `SPACE_EDITOR_CONTROLS_OK` prints only on complete
success. The vector harness emits every coordinate at `%.10f` precision
and formats corner names with `fmt.tprintf`; the mutation mirror also
mirrors the top-level `tests` tree that transitive test files import.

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
