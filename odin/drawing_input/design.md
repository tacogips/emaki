# Drawing input contract

Design only for package `drawing_input`, Odin dev-2026-12 on 64-bit macOS.
The reference is `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/draw_canvas.rs`
read with `git show`. Lines 10–146 define conversion and input, 147–318
define controls, binding and preview, and 425–524 supply nine regressions.
Reviewed against [drawing](../drawing/drawing.odin), its [contract](../drawing/design.md),
[model](../drawing/drawing.qnt), [proof](../drawing/proofs/Canvas.lean)
and [replay](../drawing/replay/main.odin).

The future Gekko view translates native events, supplies logical window
coordinates and layout, routes capture outside the canvas, requests focus,
schedules frames and consumes synchronous views. It owns clipping, scaling,
grid, outlines, tessellation, paint, GPU lifetime, widgets and window hosting.
No files, callbacks, GUI imports, persistence, keyboard mapping, wheel gestures,
text creation or additional editing tools in this package. Existing Text shapes
remain selectable. The coordinator owns the independent consumer, oracle,
task registration and full suite.

## Frozen Odin surface

Declarations below omit procedure bodies and private storage. A sibling imports
`i "../drawing_input"` and `d "../drawing"`. Use the existing drawing types
directly. This is an Odin interface, with no foreign ABI.

```odin
package drawing_input

import "base:runtime"
import d "../drawing"

Bounds :: struct { origin, size: d.Pt }
Set_Bounds :: struct { bounds: d.Opt(Bounds) }
Set_Editable :: struct { editable: bool }
Set_Tool :: struct { tool: d.Draw_Tool }
Swatch :: enum u8 { Cyan, Green, Red }
Set_Color :: struct { color: Swatch }
Action :: enum u8 { Thin, Thick, Undo, Redo, Zoom_Out, Zoom_In }
Toolbar :: struct { action: Action }
Button :: enum u8 { Left, Middle }
Down :: struct { button: Button, position: d.Pt }
Move :: struct { capture: u64, position: d.Pt }
Up :: struct { button: Button, capture: u64, position: d.Pt }
Cancel :: struct {}
Focus_Lost :: struct {}
Command :: union {
    Set_Bounds, Set_Editable, Set_Tool, Set_Color, Toolbar,
    Down, Move, Up, Cancel, Focus_Lost,
}

Event :: enum u8 { Changed, Redraw, Request_Focus }
Events :: bit_set[Event; u8]
Result :: struct {
    events: Events,
    added_id: d.Opt(u64),
    err: d.Error,
}
Preview :: struct {
    kind: d.Shape_Kind,
    stroke: d.Rgba,
    fill: d.Opt(d.Rgba),
    stroke_width: f32,
}
State :: struct {
    editable: bool,
    bounds: d.Opt(Bounds),
    left, middle: u64,
    start, current: d.Pt,
    path: []d.Pt,
    previous: d.Pt,
}
Controller :: struct {
    // Internal document pointer, allocator, capture counter and state,
    // including owned point storage. Layout private.
}

init :: proc(c: ^Controller, doc: ^d.Canvas_Doc, editable: bool,
             allocator := context.allocator) -> d.Error
destroy :: proc(c: ^Controller)
dispatch :: proc(c: ^Controller, cmd: Command) -> Result
state :: proc(c: ^Controller) -> State
world :: proc(c: ^Controller, position: d.Pt) -> (point: d.Pt, ok: bool)
preview :: proc(c: ^Controller) -> (value: Preview, ok: bool)
gesture_to_shape :: proc(tool: d.Draw_Tool, start, end: d.Pt, path: []d.Pt) -> (kind: d.Shape_Kind, err: d.Error)
```

The document itself exposes tool, color, width, camera and selected ID.
Read ordered contents, next ID and stack depths via `d.shapes`,
`d.next_shape_id` and `d.history_depths`. No second copy of those fields.
`state` reports both active capture IDs after any command, including starts
and releases. Diff these against prior scalar IDs to acquire/release native
capture. Zero means inactive. An absent option, inactive scalar payload or
failed query has zero value. No event queue. Consume each result once after
dispatch returns. `Changed` is the Rust event, `Redraw` corresponds to
`cx.notify()`, and `Request_Focus` corresponds to `window.focus`.

## Ownership and binding

* Pass a zeroed controller and a live, initialized or restored document.
  Bind exclusively at stable addresses on one serialized, non-reentrant
  event stream. The caller owns the document and both reclaiming allocators
  through teardown. No external writes, replacement, shallow copies or
  direct history operations during the binding. The controller never accesses
  drawing's private store. Use a new binding for a replacement document.
* Init takes no ownership of existing shapes or history. Keep every document
  field. Require a valid tool, finite RGBA and width, finite camera with
  strictly positive zoom. Preserve positive zoom outside toolbar limits.
  Nil document or invalid metadata returns `.Invalid_Data` with controller
  still zero. Live owner misuse is a caller error. Start without bounds or
  capture, counter zero, empty path. Init needs no allocation.
* Dispatch copies input values. Queries never allocate or mutate. State path
  and preview points are read-only borrows valid until the next successful
  mutating dispatch or destroy. Standalone conversion borrows its supplied
  path. Drawing borrows follow drawing's structural mutation rules. Copy
  anything needed by an asynchronous frame before invalidation.
* Stop delivery and drain or discard queued commands on detach. Scope tokens
  to this binding even on address reuse. Cancel before releasing native
  capture. Destroy releases only controller storage, resets to zero and is
  repeatable on zero. The caller may then reuse or destroy the document.

## Reviewed invariants

Let S be ordered shapes, U and R snapshot stacks with top first, N the next
ID. A transition is one synchronous dispatch. Use these laws as review
criteria for every branch.

1. Left active implies editable and a non-Select tool. Start is fixed in
   world space. Current is the last accepted left sample. For Pen the path
   starts at start and ends at current, including duplicate moves. For other
   tools path is empty. Middle active implies a finite previous window point.
   Captures are independent and have distinct nonzero IDs. Neither requires
   bounds to remain present. Only a fresh down can create a capture.
2. A valid completed shape calls `d.add_shape` exactly once. Its result is
   (S ++ [new(N)], S :: U, [], N+1), leaving selection unchanged. Only this
   transition reports a present added_id. No preview, sample or cancellation
   touches the four values. An immediate undo restores S with the new list
   atop R. Redo restores that list with the same ID. Neither rewinds N.
3. Undo with U = P :: T gives (P,T,S :: R,N). Redo with R = P :: T gives
   (P,S :: U,T,N). Empty source leaves all four unchanged. Keep camera,
   toolbar metadata and even stale selection across traversal. `Changed`
   occurs iff add succeeds or history actually moves, always with Redraw.
4. While read-only, S,U,R,N, selection, tool, color and width cannot change.
   No old left continuation can commit after disable, cancel or focus loss,
   even after re-enable and a new down. Accepted pan and prior selection
   survive cancellation. A stale continuation cannot terminate newer work.
5. Any error preserves the entire pre-state including bounds, counter, both
   captures, previous point, path address and contents, document borrows,
   redo branch and preview. Return only err. A successful ignored command
   returns the zero Result. No cleanup after publication can fail.

The argument for single-edit behavior is local. Down, move and queries have
no history calls. Only matching left up reaches the add site, after all
checks and staging. Drawing deep-clones before publishing and prunes redo
only on success. The remaining operations clear the left token and report
the result without allocating. A repeated up therefore cannot add again.

## Transition and notification rules

Validate nil command and enum ranges first. Validate present bounds and
every supplied pointer position for finiteness before routing. Then apply
capture and permission guards, then compute only needed geometry. Invalid
inputs fail with `.Invalid_Data`. No hidden focus flag. The host routes
fresh downs and sends Focus_Lost on blur, Cancel for Escape or capture loss.

| Command | Effect and complete notification rule |
| --- | --- |
| Set_Bounds | Replace the optional logical canvas rectangle. Absence clears layout only. No event, as the host already handles layout. |
| Set_Editable | On value change request Redraw for the toolbar. False drops left immediately, retaining middle. Repeating the value is silent. |
| Cancel or Focus_Lost | Clear both captures and all samples. Redraw iff left was active. Idempotent and allocation-free. |
| Set_Tool, Set_Color, Thin, Thick, Undo, Redo | Ignore while read-only. Otherwise Redraw even for a repeated choice, clamped width or empty history. A different tool or either history request drops left before applying the action. Same tool, color and width preserve the drag. History calls the matching drawing operation once. |
| Zoom_Out, Zoom_In | Always enabled. Apply −0.2 or +0.2 to current zoom with `d.set_zoom`, clamp to [0.2,4], leave pan and captures alone. Redraw even at the limit. |
| Left Down | Request_Focus even if read-only, already left-captured or missing bounds. In those three cases stop there. Otherwise convert to world and Redraw. Select assigns `d.hit_test` immediately, including absence on miss, without capture. Other tools acquire left, set start = current = point and seed Pen with that one point. |
| Middle Down | If middle is idle acquire it and remember position, including without bounds or while read-only. No focus or redraw. Duplicate middle down is ignored. |
| Move | Route to middle if active, else left. Ignore zero or mismatched token. For middle apply pan and replace previous. For left without bounds ignore, otherwise convert to world, replace current and append every Pen move. Redraw on each applied move including zero displacement. |
| Middle Up | Matching nonzero token clears only middle. No final pan delta or event. |
| Left Up | Matching nonzero left token only, even during middle pan. Recheck editability. Use release world point with current bounds, else current if bounds absent (start is the initial current). Append Pen end only if different from last. Convert and commit if eligible. Clear left even on ordinary degeneracy. Redraw on completed left up, including no shape. |
| Other Up | Wrong button/token or inactive capture is silent. |

Issue tokens from a single checked u64 successor per accepted capture.
Refuse exhaustion with `.Overflow` before mutation. Never reset the counter
on cancel. Stamp moves at event receipt with the then-priority token and ups
with the corresponding button's token. Never retag queued continuations.
Deliver commands in order. A failed up remains retryable with its original
token. If the physical gesture is over and retry is unwanted, send Cancel
immediately. Never synthesize a successful release from an error.

Use Cyan (136,192,208), Green (163,190,140) and Red (191,97,106) with
alpha 255, each channel converted by runtime f32 division by 255. Thin
and Thick add −1 or +1 then clamp to [1,20]. Use the live style at preview
and release. The zoom and width steps are additive with f32 rounding on
each command.

### Coordinates, geometry and preview

Bounds origin is the canvas top left after toolbar layout. Require positive
size and finite, strictly increasing far edges after addition. The host
hit-routes presses. No containment test or clamping on received samples.
Subtract origin once per axis then call `d.screen_to_world` (local / zoom +
pan). Missing bounds or failed arithmetic gives false from world. Dispatch
distinguishes missing layout from numeric failure. For pan compute each
delta = position − previous, quotient = delta / zoom and new pan = old pan
− quotient. Stage both axes before assigning either. Keep all arithmetic
in f32 in this order. Reject nonfinite operands, intermediates and results,
including overflow before a clamp. Never use the fallback endpoint after
a failed numeric transform. Existing world samples stay fixed across layout,
pan and zoom changes.

Standalone gesture_to_shape validates tool, finite endpoints and every
supplied point. Return nil with `.Invalid_Data` on invalid geometry and
nil with `.None` for ordinary ineligibility. Apply the same rules internally
to already validated samples without rescanning the path on each query.

| Tool | Eligible shape |
| --- | --- |
| Select | None. Hit testing uses the last inclusive world box at pad zero, regardless of fill, stroke or ID order. Respect drawing's skipped boxes and present ID zero. |
| Pen | Freehand with exactly the supplied ordered path if length ≥ 2. No distance threshold, simplification or inferred samples. |
| Rect, Ellipse | Corresponding kind with a = start and b = end iff both coordinates differ. Normalize only in bounding box queries. |
| Line, Arrow | Corresponding ordered endpoints even when coincident. |

Preview uses start and current during left capture only. Return false for
ineligible shapes. Use active RGB with alpha replaced by 0.85, absent fill
and raw world stroke width. No synthetic ID. The view applies zoom. On add,
use the original active stroke and drawing's width floor of 1. Only Rect
and Ellipse get present fill with active RGB and alpha replaced by 0.18,
including Ellipse despite the reference paint path. No alpha multiplication.

### Storage and failure protocol

Use a reusable owned buffer with separate used count. Check count increment,
capacity and byte products against max(int) before arithmetic. Grow from
8 by doubling, saturating at max(int) / size_of(d.Pt), refusing larger
requests with `.Overflow`. Allocate a replacement, copy the used prefix,
then swap and free only after success. Use the supplied allocator and
propagate `.Out_Of_Memory`. Never resize a live borrow speculatively.

On up needing a new endpoint, pass a candidate slice to drawing. Use spare
unpublished capacity or a staged larger buffer. Keep original count,
pointer and current unchanged until add succeeds. On error free only staged
storage and propagate drawing's error, including `.Id_Exhausted`. On success
retain reusable capacity and reset logical length. No allocation for empty
completion, cancellation, history, state or preview. Growth copies a
geometric sum of prefixes below twice the final point count for ordinary
doubling. One final validation/clone is linear. Thus n accepted samples
including a preview query at each move cost O(n) path work and O(n) space,
excluding caller traversal, failed retries and drawing's own history costs.

### Deliberate differences from Rust

* GPUI supplies routed events and hides edit controls. Explicit permission
  guards, tokens, duplicate-down suppression and cancellation cover queued
  events, missing ups and stale releases in a separate view. Rust permits
  replacing a live press and changing tools under it. Dropping left on a
  tool switch or history command prevents reinterpreting points or applying
  a draft to a different revision. Preserve Rust's simultaneous pan priority.
* Notify on editability changes and removal of a draft so the host can
  invalidate cached controls and previews. No notification for pan capture
  alone. Keep the Rust missing-bounds fallback for a valid release.
* Reject malformed layout, nonpositive bound camera zoom and nonfinite math
  to protect inversion and pan. Drawing can still restore such finite zoom
  values independently. Errors suppress all effects, even focus, for atomic
  retry. Rust has no recoverable allocation or exhaustion contract here.
* Rust seeds a vector even for corner tools and clones Pen for preview.
  Only Pen needs point storage. Borrowing and checked growth preserve visible
  geometry and avoid quadratic work. Document borrowing retains the host's
  existing history and avoids transferring a live Odin owner.

## Verification contract for implementation

### Proof obligations

In `proofs/Input.lean` define a pure transition on editable state, both
tokens, issuance counter, validated point lists, tool and snapshot history.
Define conversion by cases and prove Pen eligibility and order, endpoint
append iff distinct from last, corner eligibility and endpoint preservation.
Prove by induction that moves preserve the first sample and maintain the
last sample invariant. Prove token uniqueness and monotonicity, stale up
identity, cancellation safety across re-enable and fresh acquisition,
read-only preservation, navigation history identity, and rejection identity.
Prove a successful release pushes exactly once, invalidates redo, clears
left and emits Changed, then undo and redo restore the corresponding lists.
Use checked successor and atomic drawing operations as explicit hypotheses.
Prove the geometric copy bound for doubling before saturation. No sorry,
admits or new axioms. Theorems concern abstract transitions. Native tests
cover f32, actual ownership, allocation failure and correspondence.

### Model and replay

In `input.qnt` define init, step, invariant safe and the named runs below.
Use bounded points, integer width tenths, palette and alpha tags, ordered
lists and independent full snapshot stacks. Use exact projection fixtures
(e.g. unit zoom and integer pan), with isolated zoom steps from known
values for exact expected f32 decoding. Keep accumulated rounding and
extreme values in native tests. Include no bounds, zero and stale tokens,
overlapping buttons, failed geometry, misses and empty histories in step.
Record op = "init" initially, then op and all command inputs in each
post-state, including position, token, button, option presence and choice.
Retain pre-state witnesses to check transition laws. Check safe independently
against the five invariants, including ID freshness in every snapshot,
event equivalences, capture routing and ordered path/preview agreement.
Report named runs and sampled steps separately from theorem coverage.

In `replay/main.odin` import input from `".."`, drawing from `"../../drawing"`
and q from `"../../../vendor/raven/quint-odin"`. Follow drawing's typed
`q.Driver` and `os.exit(q.run_cli(driver))` for multiple ITF paths and
tracking of leaks and bad frees. Start each trace with a real fresh document
(id 7, title "q", editable true) and controller. Decode only explicit inputs
for dispatch, never substitute expected tokens, output geometry or state.
Reject unknown operations, invalid encodings and narrowing overflow.
Compare initialization and every row including errors, events, added ID,
all State fields, preview presence, tag, endpoints, points and style,
document identity, metadata, camera, selection, ordered complete shapes,
next ID, stack depths, world and hit probes and previous witnesses.
Rebuild prefixes independently on a second binding, detach it and traverse
drawing history in both directions to compare snapshot contents. Never
disturb the primary owner. Copy retained row data out of step scratch.
Clean up on every path, controller before document. Fail with path, step
and field on mismatch and nonzero status on malformed input or memory error.

### Acceptance matrix

Use A = (0,0), B = (10,5), C = (4,3). For common-domain sequences compare
against the pinned Rust behavior after **each** command, including no-ops,
focus/notify/Changed, style, camera, shape order and history. The independent
consumer can initialize via drawing, bind once and observe through only
the frozen surface. Compare f32 operations exactly except where noted.
Test the stated deviations independently of Rust.

| Named run or native focus | Required cases and observations |
| --- | --- |
| `corners_run` | Rust `rectangle_bounds_normalize_both_drag_directions` and `zero_size_rect_and_ellipse_are_rejected`. A→B and B→A retain endpoints and equal box. Both tools reject A→A and either equal axis. Check preview then different up, fill and no-op redo retention. |
| `pen_run` | Rust `pen_requires_two_points` and `pen_preserves_points_in_order`. Empty/single paths absent, [A,C,B] exact. Down A/up A empty, A/up B two samples, move A twice retained, equal up suppressed, distinct up appended. Preview disappears after completion. |
| `tools_run` | Rust `line_and_arrow_preserve_endpoints` and `select_creates_no_shape`. A→B and A→A for both. Select hits on down, clears on miss, no capture. Restore overlapping shapes including top ID zero, Text, empty path and ellipse corner. Check inclusive edges and stale selection after undo. |
| `history_run` | Rust `one_gesture_is_one_undo_and_redo`. Rect A→B adds one, undo empty, second undo silent except Redraw, redo same shape. Repeat for long Pen. Branch after undo, verify next ID, redo pruning, unavailable redo and unchanged metadata. |
| `readonly_run` | Rust `read_only_rejects_edits_but_accepts_pan_and_zoom`. Disable mid-Pen, re-enable then late up. Block Select, every style/tool and history action. Focus-only left press. Pan and zoom still work, including pan across disable. |
| `camera_run` | Rust `camera_round_trip_with_pan_and_zoom`. Pan (3,−5), zoom 2, local (12.5,−8) gives world (9.25,−9), round trip error below 1e−6. Origin (100,50) uses window (112.5,42). Pan displacement (6,−4) yields (0,−3). Check bounds changes, absent down, absent move/up fallback, outside release, zoom during drag and both clamps. |
| `toolbar_run` | All six tool choices, three exact swatches, fractional default width, repeated ±1 to both limits, repeat same choice, no Changed. Change style during capture, verify preview alpha 0.85, committed fill alpha 0.18 and original stroke even with initial nonopaque color. |
| `capture_run` | Both button orders, pan priority, left up during pan, resumed drawing after middle up, duplicate downs, mismatched and repeated ups. Cancel, focus loss, tool switch and history during drag. Deliver old move/up after new capture. Check exact events and retained camera/selection. |
| Native numeric and lifetime | NaN and ±infinity per coordinate and style component, zero/negative zoom, subnormal division, collapsed/overflowing bounds, subtraction, quotient, pan and world addition overflow on either axis. Invalid tags, exhausted token, count and byte limits, restored ID max(u64)−1. Check zero effects and retry/cancel. Destroy twice, rebind and poison released scratch. |
| Native memory and complexity | Fail each allocation at Pen down, move growth, distinct up at capacity, drawing clone, list and edit growth, including a redo branch. Compare prior pointers, path, preview, tokens, next ID, complete history and results. Retry identical up exactly once or cancel with allocations disabled. Reuse path after commit and verify old stroke through undo/redo. Track allocations and copied points at doubling boundaries through 100,000 moves with preview each time. Require logarithmic growth allocations, linear copies, zero leaks and bad frees. |

### Future foreground checks

Design review only. No implementation checks have run. After implementation
use the repository mise environment from the root with coordinator-built
Raven. Run each command in the foreground, capturing complete stdout and
stderr, command, seed where relevant, final exit status and log path under
`.raven`. Require all named traces before replay. Incomplete logs do not pass.

```sh
.raven/raven lean prove odin/drawing_input/proofs/Input.lean
.raven/raven quint check odin/drawing_input/input.qnt
odin test odin/drawing_input -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-debug
odin test odin/drawing_input -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-input-speed
odin build odin/drawing_input/replay -debug -vet -vet-packages:main -out:.raven/drawing-input-replay-debug
odin build odin/drawing_input/replay -o:speed -vet -vet-packages:main -out:.raven/drawing-input-replay-speed
traces=$(mktemp -d .raven/drawing-input.XXXXXXXX)
quint test odin/drawing_input/input.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
.raven/drawing-input-replay-debug "$traces"/*_run.itf.json
.raven/drawing-input-replay-speed "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/drawing_input/replay .raven/raven quint test odin/drawing_input/input.qnt safe 100 60 12345
```

Preserve failing seeds and minimize reproducible ITF failures under
`.raven`. Replay before and after correction. Coordinator runs the
independent comparison and `mise run test` after task integration.
