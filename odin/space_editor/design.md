# Editing projected documents

## Boundary and precedent

At 6937479, design-docs/specs/design-space.md §§5–11 and
design-docs/user-qa/space-qa.md choose real editors, default billboards,
one displayed stack even at intersections, and application-owned movement.
Keep that division from src/space/space.ts. Map completed plans as follows.

| Historical plan | Odin delivery |
| --- | --- |
| 06 space core | Host binds editors, maps bodies and routes input. Delegate scene geometry, picking, clipping and serials to ../space as in its design and consumer. |
| 07 packaging | Opt-in sibling of board. One Darwin editor package with private helpers, separate consumer and replay importers. |
| 08 example | Application Map over the host, deterministic placement, cubic links, collapse and stable saves. Allow multiline documents and explicit moves. Omit browser shortcuts, toolbar, grid and layout tween. |
| 09 e2e, 10 README | Executable public API scenario below and explicit native follow-up. A headless check cannot certify live typing or rendering. |

Use relative imports for space, rich_editor, rich_commands for read-only
committed text and range types, and existing layout/typography value types
where needed, plus base/core. Only replay imports Raven's quint-odin.
rich_editor already depends transitively on Gekko and Darwin. Add no direct
platform or GPU calls. Keep graph policy in the application layer under
consumer/ (or a sibling map package for shared tests). Test sources use
#+test. No new dependencies or runtime Lean binding.

## Ownership and public operations

All operations take a stable owner pointer and return Status, with values
before Status for queries. Use a single owner thread and reject reentry
including callbacks. Host is a noncopyable shell with a pointer to a fixed
allocation containing scene, scratch, bindings, and working arrays. Each
occupied binding has exactly one stable rich_editor.Panel in place and
one live space.Handle. No foreign adapters or observers attach in this
delivery. Never expose mutable owner pointers. Inputs borrowed for the call
must remain valid and independent of mutated storage. Style backing data
must outlive the host. All owned storage uses the supplied allocator with
matching frees, including snapshot strings. Panel edit history and layout
use that allocator and its budget. Scratch and slots never grow.

* init(host, allocator, capacities, camera, viewport, style) starts epoch
  and revision at 1. Capacities bound planes, links and span scratch.
  Check nonnegative counts, byte products and index conversions before
  allocation. Unwind in reverse order on failure, leaving zero safe to close.
  Key = (epoch, positive u64 serial), scoped to this host lifetime.
  Every lookup checks both fields against live state. Only successful load
  advances epoch. Never wrap counters or recycle a removed serial in epoch.
* add(plane, body, utf8, read_only) returns Key. Validate body and text,
  reserve a free binding, init with nil rich store, configure and lay out
  unfocused before space.add. Destroy staged panel on any error. Publish
  by storing the returned serial without further fallible work. remove(key)
  reconciles input first, drops incident links via space.remove and frees
  the panel. set_visible(key,bool) preserves panel history. update(key,plane)
  changes pose with dimensions fixed. set_connectors(list) validates current
  keys before converting to space connectors. Expose get, enumerate,
  issued, camera, viewport, connector, interaction and document queries.
  Return values including focus, capture, pointer, panel focused/dragging,
  marked range, selection, scroll, generation and read-only flag. Text
  borrows (committed via rich_commands.text on panel.cmds, active via panel
  state) expire on next host mutation or close. Copy before retaining.
* close cancels gestures and flight, discards previews and destroys every
  panel before scratch, scene and storage. Zero after success, repeat safe.
  Busy during active work leaves everything owned for retry. Preflight
  quiescence before removal, swap or teardown. With no adapters, observers
  or callbacks running, rich_editor.destroy cannot return Busy. Never free
  backing memory beneath an unreleased panel. If cancellation cannot run
  at generation exhaustion, destroy still discards preview on final close.
* frame(host, caller_buffers) copies space.frame records, paint, spans and
  a work list into caller storage before any mutation or scratch reuse.
  Return a token (epoch, revision). A failed frame publishes no counts.
  Validate token before consuming geometry or dispatching frame-based
  input. Increment revision on any effective change including focus,
  preview, edits, scroll, resize and gestures, even on panel error with
  effects. Reject exhausted counters before work. Never cache scratch
  slices across pick, failed frame, mutation or destruction. Rebuild
  priorities each frame from displayed paint only, focused first, then
  changed panels by descending last damage revision, then front to back.
  Include current generation and space raster_scale. Keep paint unchanged.
  Host work ordering is independent of future texture settling and budgets.

## Mapping and input

space owns all camera math, world scale, frustum tests and paint order.
Use its f64 domain (absolute inputs ≤ 1e9, dimensions, distance, scale and
near ≥ 1e-6, far > near, FOV 1..170 degrees, scaled sides 1e-6..1e9).
Reject nonfinite inputs, products, differences and projected outputs.
Body has nonnegative left/top/right/bottom plane-local insets and uniform
local units per panel point b in [1e-6,1e6]. Require each remaining extent
divided by b in [1,1e6]. Configure rich_editor with origin zero, bounds and
clip equal to this panel size, gutter disabled, metrics scale 1 and positive
ceil pixel sizes. Validate style and metrics. Use f64 until layout's f32
boundary, reject absolute panel coordinates ≥ 1e7 before narrowing.
DPI and raster recommendation never enter input math.

* panel_point(key,client) calls space.to_local then subtracts (left,top)
  and divides by b. client_point(key,panel) applies the inverse then
  space.to_client. Client includes viewport origin. For primary down and
  wheel use current space.pick and its returned local directly. All planes
  are bound and opaque. The foremost hit owns its chrome too. Require
  half-open body membership for editor input, return Miss on padding
  without clicking through. Read-only panels remain selectable.
* geometry(key,token,output) ensures rich_editor.layout and consumes a
  current view synchronously. Clip each row.caret, selection and marked
  rectangle to panel bounds, retaining zero-width visible carets.
  ime_bounds(key,token,UTF16_range) uses bounds_for_range for the first
  visible fragment. Map TL, TR, BR, BL separately and return each quad
  and coordinate extrema. No two-corner shortcut or partial quad. Return
  Miss for absent fragments, singular inverse or depth rejection. Layout
  builds rows at viewport.y minus scroll_y and dispatch hits that same
  plan. Never add scroll to events or subtract it again from bounds.
  Finish pending reveal/layout before issuing a frame token for geometry.
* focus(key), blur(), invalidate(key), cancel(), down(client,pointer),
  drag(client,pointer), up(pointer) wrap space interaction and actual
  panel configure/dispatch. At most one focused panel. Capture implies
  focus on that panel and positive matching pointer. Mark implies focus.
  Same focus is idempotent. Before switching, blur, invalidation, hide,
  removal or close, release affected drag with panel Up and space.cancel,
  send Cancel to any active preview while focused, then configure
  unfocused and space.blur. This explicitly discards provisional text
  before configure could accept it. Invalidate also dispatches Invalidate.
  Culling alone preserves focus. A failed captured inverse cancels capture
  and invalidates the affected editor. Explicit pointer cancel alone
  releases drag while preserving focus and composition.
* Down rejects existing capture before pick. On body hit focus, cancel
  any remaining preview even on same-panel down, send Down once focused,
  and capture via space.down only if panel state reports dragging.
  A non-drag hit keeps focus only. Matching drag uses unrestricted
  panel_point even outside viewport and plane, never repicks. Forward
  actual outside coordinates. dispatch may retain selection outside clip.
  Matching up sends Up and space.up. Wrong IDs leave capture untouched.
* input(key,event) validates live focused target, UTF-8 and range ordering,
  then delegates Insert, Select, Key, Mark, Commit, Cancel and Unmark to
  rich_editor.dispatch. Reject forged pointer/scroll events here. Plain
  text persistence excludes embedded elements and formatting commands.
  Read-only permits Select, pointer selection and scrolling, rejects all
  keys and text transactions conservatively. Use command-Z and shifted
  command-Z for panel undo/redo. No shadow IME or edit history.
  Native queued input must carry its originating key and focus revision
  and be dropped after a focus change.
* wheel(client,dy,precise,modified) sends Scroll unchanged only over the
  focused body without Ctrl/Command. Else space.zoom by exp(0.002 d)
  where d is client wheel delta positive down (line units ×16). Normalize
  platform sign at adapter entry, panel dy positive up, so d = -dy for
  precise input. Reject exponents outside [-13,13] before exp.
* background_begin/move/end use pointer identity and validated client
  deltas. Primary on empty viewport orbits by 0.25 degrees per pixel,
  Shift or secondary pans via space.pan, middle pans even over a body.
  Background tap within 8 points blurs. touch_begin/move/end track two
  distinct positive IDs and positions. First follows editor or background
  routing. Second anywhere cancels editor capture before pinch, ends
  orbit/pan and consumes both touches. Zoom by old/new separation
  (floor each at 1), then pan by midpoint delta. Roll camera back if
  pan fails. Ignore further touch streams including moves and ends,
  never promote them. After either participant lifts consume the survivor
  until lift without tap or selection. No simultaneous mouse takeover.
* set_camera, resize, pan, orbit and zoom delegate to space. fly_to(camera,
  duration_ms) and tick(elapsed_ms) use finite [0,1e9] monotone elapsed
  time since start, immediate for zero duration. Validate endpoints,
  switch projection at start, interpolate target, pitch, near/far and FOV
  linearly, shortest wrapped yaw and log distance with cubic ease in/out
  (4t³ through half, 1−4(1−t)³ thereafter). Exact target at completion.
  Direct manipulation, replacement flight, load and close stop flight.
  Later idle ticks cannot overwrite a gesture.

## Failures and transactions

Use Closed then Busy for owner/lifecycle, Invalid for malformed tags,
numbers, zero pointer, UTF-8 or structure, Stale for epoch/serial mismatch
(including zero), Hidden for explicitly hidden targets of interaction,
Stale_Frame for obsolete token, Unfocused for late input, Read_Only for
denied edits, Wrong_Pointer for unmatched up/drag, Miss for geometric
absence. Check target before focus before write permission. Preserve space
Duplicate, Full, Exhausted and Out_Of_Memory, mapping panel Allocation to
Out_Of_Memory and Overflow to Exhausted. Retain other panel errors as
Panel_Error with original cause. No silent fallback or truncated results.
Validation and staging failures leave live state intact. Preflight generation
headroom for all participating panels before multi-step changes (reserve
at least 32 below max u64 for short sequences, respecting panel's 16 guard).
On dispatch failure propagate Result flags, reconcile actual preview,
selection and focus, release failed new capture, keep any completed focus
transfer and invalidate affected geometry. Never promise rollback of an
edit the panel already accepted. No dependent action after failed dispatch.

save(allocator) returns independent version-1 Snapshot with space.snapshot
and one owned (serial, body, committed UTF-8, read_only) per plane including
hidden ones. Preview, selection, scroll, history, gestures and viewport are
transient. snapshot_destroy frees partial and complete owners. load(snapshot)
borrows a well-formed memory object, validates version, capacities, UTF-8,
body and exactly one row per serial in both directions. Use space.restore
into fresh storage with current viewport for camera, geometry, unique IDs,
issued high water and link endpoints. Build and lay out all new panels by
serial, never array index. On failure dispose candidate only. On success
swap the storage pointer, advance epoch, clear transient ownership, retire
old storage without moving panels. Preserve saved issued for future adds.

Map operations collapse, move, relink, undo, redo, save and load use a
bounded rooted tree. Store parent serial (zero for sole root), collapsed
flag and explicit centre per serial. Traverse children by ascending serial.
Seed root at origin, successive levels +320 in X with siblings distributed
on a radius 140 circle in YZ. Moves set absolute centres. Derive visibility
from strict ancestors and one cubic per visible child in serial order,
ID = child serial, anchors parent (1,.5) to child (0,.5), both tangents
(Δx/2,0,0). Collapse hides descendants in place. Stage candidate records,
visibility and complete link list, validate with disposable scene before
applying prevalidated infallible updates to live panels. Preflight capacity,
generation and revision budgets for the whole batch. Record bounded before
and after graph values only, clear redo on new edit, reject full history
before mutation. Graph undo never replaces text. Save graph plus Host
snapshot. Before either publishes, check version, one node per plane,
one root, valid parents, no self/duplicate edges or IDs, all parent walks
reach root within node count, matching centres, visibility and exact derived
connectors (including endpoints, ordering and style). Reject cycles and
inconsistent redundant data as Invalid, duplicates as Duplicate. Clear graph
history only on successful replacement. This is owned in-memory save/load.
File encoding and durable storage belong to the embedding application.

## Executable contracts and verification plan

proofs/SpaceEditor.lean imports Std only. Natural numbers abstract checked
serials and pointer IDs within one epoch. Session stores focus as the
implicit capture and mark owner. Valid assumes idle has neither and active
focus belongs to the live list. remove uses blur and filters the live list.
removal_valid and routed_live feed no_late_drag for arbitrary matched or
unmatched IDs. Compare removal_vector with reuseTest before reuse. once
filters keys for a singleton. aligned checks both sides of the union and
feeds unique_join, used by reject_missing to prove publish retains the old
list on a missing document. Match join_vectors against real loads including
shuffled [3,1], duplicate [1,1] and surplus [1,3,3] for planes [1,3].
Theorems concern ownership and the serial join only. They assume no wrap
and prove neither Odin memory behavior, graph validity nor floating math.

For editor.qnt replay use two visible editable 200×100 billboards, unit
scale, centres (−150,0,0) and (150,0,0), zero insets, b=1, capacity two,
no links, Helvetica 16/20, orthographic 800×600 at origin, distance 300,
FOV 90, near 10, far 100000, zero target and angles. Save independent
initial fixture with both texts "a". Only right is removable in the model.
Decode op,id,arg alone. down id 1/2 selects fixed client (255,260) or
(555,260) inside first text row, even after right disappears. arg is
pointer 1 or 2 for down/up. For focus, remove, mark and commit use id
as serial with current actual epoch. Mark "m" or Commit "x" with explicit
UTF-16 replacement [0,1). add creates right with "a". restore loads initial
fixture, badRestore loads a copy with invalid version. cancel is capture
cancel. Unused fields zero. Compare lower camel status and every st field
at init and after each step through public queries, including real committed
left/right strings, epoch, issued, right serial or zero, scene interaction,
unique panel focus/drag and actual marked owner. Check active text "m"
when marked. No expected field drives dispatch. Reject malformed, empty,
unknown, repeated-init and divergent ITF with path, step and field. Follow
../space/replay for multiple filenames, borrowed rows and success count.
The bounded model omits gestures, allocation faults, graph and geometry.

Independent numerical witnesses for native controls:

* Same camera with viewport origin (50,20), plane centre zero, size
  200×120, scale 2, left/top 10/6, right/bottom 10/6, b=1.5. F=300,
  midpoint (450,320). Client (330,260) gives local (40,30), panel (20,16).
  With scroll 12 a document y of 28 appears at 16. Outside client
  (190,260) gives panel (−80/3,16). Resize height to 1200 with distance
  fixed and panel (20,16) maps to (210,500).
* Original height, fixed +90° Z rotation. Panel rectangle (20,16) to
  (30,20) maps in perimeter order to (390,440), (390,410), (402,410),
  (402,440). Also test perspective with identity orientation and centre
  z=100. Depth 200 gives (270,230) for (20,16). Compare f64 within
  1e-7 points for these fixtures, layout within 1e-3. Add independent
  homogeneous matrix calculations for tilted perspective with extrema
  on opposite corners, plus actual scrolled selection, caret and IME
  fragments. Exercise NaN, infinity, tiny bodies, edge-on rejection,
  clipping, stale tokens, outside drags and overlap with misleading depth.

Riela command node owns proof audit and Quint check, with complete exit
records in .raven/space-editor-prove.log. Require explicit Neon approval
of the same three files before implementation. Repeat both gates after
contract edits. Later verify.py checks compiler closure, vet none/speed,
bad-memory detection, seed 12345, consumer and 100 safe traces of 60 steps.
Keep complete logs and exit codes in .raven/space-editor-verify.log and
its fresh evidence directory. Missing output or early termination fails.
controls.py must run all three directed Test witnesses and real replay,
corrupt a marked-owner field and require the precise divergence, run
independent vectors and sweep allocation failures through init, add,
layout, save and staged load with leak checks and successful retries.
Exercise Busy teardown then successful close and repeated close. Require
a compiling isolated mutation (omit left inset) to fail the intended
coordinate assertion between two passing baselines. Preserve seeds,
traces and full subprocess logs. Print SPACE_EDITOR_CONTROLS_OK only on
complete success. Minimize replay regressions for tests/. Coordinator
owns aggregate mise run test and final review.

## Consumer and native handoff

consumer/main.odin must use public operations to edit two overlapping
documents. Check front selection offsets, drag and release, marked preview,
switch focus and verify original committed text, commit and undo/redo on
the second. Verify wheel scroll versus zoom, both background gestures,
both touch orders and ignored third finger, interrupted flight, resize,
fresh priorities and stale geometry refusal. Collapse a branch containing
the focused node, expand with text history intact, move, relink, undo and
redo. Save including a read-only node. Reject duplicate, cyclic, dangling,
over-capacity and malformed candidates with unchanged live state. Reopen,
reject old keys, check camera, links, visibility, text and read-only denial,
continue editing and verify cleanup. Exit nonzero on any mismatch before
printing SPACE_EDITOR_CONSUMER_OK alone on its line.

Future AppKit integration must translate screen and window points including
Y direction, track native capture loss, synchronize the focused UTF-16 input
client, invalidate candidate bounds after camera/layout changes and detach
before release. Exercise keyboard, accessibility, cancellation and IME on
device. Future Gekko pass consumes copied work, settles raster updates,
composites premultiplied textures in paint order, defines transparent margin
coverage and depth-only plane prepass for depth-tested connectors without
depth writes. Bound texture residency, retire submitted pins on completion,
abort abandoned frames, drain before teardown and test resize, device loss
and overlap pixel readbacks. Neither live input nor GPU presentation is
established by this gate.
