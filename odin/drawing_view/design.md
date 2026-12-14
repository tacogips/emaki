# Drawing canvas on macOS Metal

Design freeze for package `drawing_view`, Odin dev-2026-12 on 64-bit Darwin.
Source review on Darwin arm64, compiler dev-2026-12-nightly:709b1cf.
This is the implementation contract. Proofs, native GPU results and independent
implementation review remain acceptance gates.

## Scope and source decisions

Reviewed `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/draw_canvas.rs`
via `git show` (canvas closure and helpers through line 423), the contracts and
implementations of [drawing](../drawing/drawing.odin) and
[drawing_input](../drawing_input/input.odin), and the borrowed pass in
[diagram_view](../diagram_view/view.odin). Use the checked-in Gekko
[metal](../../vendor/gekko/metal/geometry.odin),
[paths](../../vendor/gekko/paths/encode.odin) and
[text](../../vendor/gekko/text/interleave.odin) packages directly.
Keep host layout, toolbar, focus, events, editing, persistence, window,
background clear, command submission and scheduling outside the package.
No document snapshot, scene cache, CPU canvas rasterizer, custom shader,
Gekko changes or tuning work. The required Gekko glyph bitmap upload is
the only raster preparation for text. Neon owns later optimization.

## Frozen public Odin declarations

Procedure bodies and private storage definitions omitted. Import from a
sibling as `v "../drawing_view"`. No other exported surface or foreign ABI.

```odin
#+build darwin
package drawing_view

import "base:runtime"
import d "../drawing"
import i "../drawing_input"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import MTL "vendor:darwin/Metal"

Error :: enum u8 {
    None, Bad_Input, Not_Ready, Busy, Stale, Limit, Allocation, Paths, Text, Metal,
}

Painters :: struct {
    renderer: ^metal.Renderer,
    paths_painter: ^paths.Painter,
    text_painter: ^text.Painter,
}

Prepare_Input :: struct {
    doc: ^d.Canvas_Doc,
    preview: ^i.Preview,
    camera: d.Canvas_Camera,
    viewport: metal.Rect,
    clip: metal.Rect,
    target: paths.Target,
}

Frame :: struct {
    storage: Storage,
}

Submission :: struct {
    frame: ^Frame,
    serial: u64,
}

frame_prepare :: proc(f: ^Frame, painters: Painters, input: Prepare_Input,
                      allocator := context.allocator) -> Error
frame_encode :: proc(f: ^Frame, enc: ^MTL.RenderCommandEncoder,
                     attachment: ^MTL.Texture, target: paths.Target) -> (sub: Submission, err: Error)
frame_done :: proc(sub: Submission) -> Error
frame_destroy :: proc(f: ^Frame) -> Error
```

`Storage` is package-private. Callers zero-initialize each slot, never
inspect or copy its internals and treat submissions as opaque. The allocator
parameter is a `runtime.Allocator`. Scale is supplied by the pair
`target.pixels / target.logical` independently per axis, including rounded
backing sizes. Use the same derived pair everywhere. Pass `doc.camera` for
normal display. The explicit camera wins. Viewport is the full canvas in
absolute logical target points, clip is the absolute host mask. Top left
origin, y down. Pass the address of the value from `i.preview` only on
success, otherwise nil.

## Reviewed paint invariants

1. Use the half-open intersection E of viewport, clip and logical target.
   Zero area gives successful empty work. Project world points by
   `viewport.origin + (point - camera.pan) * zoom`. Clipping never moves
   the origin. Keep absolute logical coordinates through Gekko. For quads
   use bounds plus E, for paths use E as the draw clip, for text use the
   additional box below. Respect Gekko pixel-center coverage for quads and
   sprite scissors and subpixel sample masking for paths. No output on
   pixels wholly outside E. Fractional boundary pixels may differ by mode.
2. Grid first, x outermost. Per axis let s = max(24z, 8) and r be the
   Euclidean remainder of −pan·z by s in [0,s). Emit at local r + k·s
   for integer k ≥ 0 strictly below the viewport extent, translated by
   viewport origin. Each mark is a 1.5 by 1.5 logical quad in straight
   RGBA (0.22, 0.27, 0.36, 0.45). Include marks starting before the clip
   that overlap it. No background fill.
3. Iterate `d.shapes(doc)` once in increasing z order for emission. A
   validation pass may precede it. No sort by ID, color or pipeline.
   Source-over in submission order with straight RGBA supplied to Gekko.
   Preserve present fill alpha. A rectangle alone uses its optional fill
   quad before the closed outline through normalized corners. The reference
   ignores ellipse fill. Stroke using `paths.stroke_style(max(1,width*z))`
   in points, solid butt caps and miter joins. Never multiply alpha twice.
4. Freehand is one ordered open polyline, empty below two points. A line
   is one segment. Arrow adds two separate subpaths from b to
   `b - 10*(cos(a±0.45),sin(a±0.45))` in world units where a is atan2
   of the endpoint delta. Keep all three in one stroke. Define zero delta
   angle as zero. Ellipse uses midpoint, each absolute half-axis floored
   at one world unit, and 28 equal angular segments starting at +x,
   returning to the start as in the open Rust path. Preserve repeated
   points for Gekko's degeneracy handling. Skip zero-area fills.
5. Immediately after the shape whose exact u64 ID matches a present
   `doc.selected_id`, outline its available `d.bbox` expanded by four
   world units each side, width 1.5 logical points, (235,203,139,255)/255.
   No match or unavailable box gives no outline. Later shapes can cover
   it. Preview is last, with its supplied stroke and width, no fill or
   selection. The controller already sets alpha to 0.85. Cancellation
   removes preview on the next preparation. Never consult live controller
   state during encoding.
6. Persisted Text extends the empty Rust arm. For positive w,h project
   origin and far corner, intersect that box with E explicitly and skip
   empty intersections. Ignore fill. Use stroke RGBA, system UI family
   (empty Gekko family with Core Text fallback), 14z point size, 18z
   line height, left aligned at projected origin.x. Split at
   `text.is_hard_break`, consuming CRLF once. Blank lines advance. No
   wrapping, truncation or ellipsis. Shape whole visible lines with
   `text.line_init`, place with `text.baseline_y` using line metrics and
   each successive top, then `text.rasterize` and `text.upload`. Preserve
   UTF-8 byte lengths including embedded NUL. No character-by-character
   placement. Use `text.Draw.clip` for the intersection even when the
   baseline lies outside it. Empty labels or nonpositive boxes have no
   ink. Selection remains governed by the document bbox.

## Finite domain and proof obligations

Require a live initialized document and valid borrowed memory, never
inspect its private store. Validate the full input before publishing,
including hidden shapes, all points, present colors and preview. Ignore
absent option payloads. Nil required pointers, nil shape tags, malformed
UTF-8, channels outside [0,1], nonfinite scalars, negative viewport or
clip sizes, nonpositive target dimensions or zoom are Bad_Input.
Restored finite negative stroke widths still take the reference floor.
Accept controller previews only (gesture kind, absent fill). Validate
consumed values independently of restore and controller checks.

Use bit tests before arithmetic for NaNs, infinities and subnormals.
Reject nonzero subnormal input components as Bad_Input, including zoom
and target extents, consistently in debug and speed builds. Signed zero
is zero. Promote f32 operands before sums, differences and products.
Use checked f64 intermediates and reject nonfinite, subnormal nonzero
or collapsed required positive spans as Limit before narrowing. Never
convert an unchecked float to an integer or feed a huge argument to
trigonometry, remainder, Core Text or Metal.

Inclusive application ceilings, exceeded as Limit without partial paint:

- Physical axes 1…16384, scale 1/8…8, zoom 1/1024…256. Validate
  logical axes in [1/8,131072] before division. Bound absolute viewport
  and clip components and far edges, pan, world components and text
  far edges by 2^24 before projection. Bound projected path points,
  text placement and effective stroke width to 65536 physical pixels
  in magnitude per axis before Gekko preparation. Respect stricter
  painter limits including expanded joins. Reject unsupported crossing
  geometry intact. Clamping endpoints would invent strokes at the clip.
- Per preparation allow 65536 shapes including preview, 262144 grid
  candidates, 1048576 input points across freehands, 1048576 expanded
  commands, 65536 commands per path, 4096 path draws, 1 MiB total
  label bytes, 4096 text lines including blanks, 4096 sprites and
  256 MiB retained path buffer lengths plus sprite texel bytes.
  Check lengths before traversal, count temporary work too, enforce
  Gekko bitmap and path budgets and validate aggregate path sample
  work across spans. Check sums by remaining capacity and products
  by division before allocation, append, indexing or narrowing.
  Charge newly prepared resources before adoption and unwind excess.
  These bound application payload, excluding native driver overhead.

In `Paint.lean` use exact signed integer ticks with a common positive
denominator for logical quantities. Prove intersection membership iff
membership in all inputs, empty/disjoint cases, and that mapping clipped
edges by clamped ceil(edge·N/L − 1/2) yields ordered endpoints in [0,N]
with exactly the covered centers. Include the nested text intersection.

For each nonempty local clipped axis [l,h), prove Euclidean phase range
for negative and positive pans. A dot of width d=1.5 intersects iff
`l-d < r+k*s < h` for k ≥ 0. Prove the complete index interval from
`max(0, floor((l-d-r)/s)+1)` up to exclusive
`max(0, ceil((h-r)/s))`, count at most
`ceil((h-l+d)/s)`, and safe bounded Cartesian product after the
division guard. In Odin normalize signed remainder, conservatively
expand the candidate interval by one index on each side (bounded below
by zero), recheck strict overlap and viewport extent, and iterate by
integer count. Charge the padded product. No repeated float stepping.
Prove the padded count bound too. No sorry, admits or added axioms.
These are mathematical proofs, with rounding, guard correspondence,
native memory and shader behavior checked separately by tests.

## Ownership, failure and replay

Each caller-owned stable Frame has one serialized owner. Keep renderer,
both initialized painters bound to it, their device and the supplied
allocator alive and unchanged through slot destruction or replacement.
Document, preview, slices and strings expire for this package at prepare
return. Build a private candidate with owned quads, stable individually
allocated paths.Prepared and text.Sprite records, draws pointing only
to those records, and an ordered list of typed ranges. Coalesce adjacent
like operations only. Release temporary lines, bitmaps and command
scratch on every exit. Use checked allocation and defer cleanup through
each ownership transfer. Release sprites and prepared buffers exactly
once before freeing their records and arrays with the originating allocator.

| Operation | Permitted transition and observable result |
| --- | --- |
| Prepare in Empty or Ready | Stage and validate, atomically replace old payload on success, enter Ready even for empty output. On failure preserve prior state, payload and serial. |
| Encode in Empty | Not_Ready, zero submission. |
| Encode in Ready | Preflight failure preserves Ready with zero submission. Empty work succeeds untouched with zero submission. Otherwise reserve next nonzero u64 serial before setters, enter Held and return the slot and serial. Reject exhaustion as Limit before mutation. |
| Prepare, encode or destroy in Held | Busy, no changes or setters. |
| Done | Only the matching Held ticket returns to Ready. Zero, duplicate or stale ticket gives Stale with no change. |
| Destroy in Ready or Empty | Release payload, return Empty, idempotent. Preserve serial across reuse of live slot storage. Nil destroy succeeds. |

Never reset a live slot by assignment. Tickets expire with slot storage.
A successful encode with a ticket pins all resources until the host
observes terminal command-buffer completion (including GPU error), or
irrevocably discards the unsubmitted buffer, then calls done on the
serialized owner. Never call done just because encoding ended or the
gesture was cancelled. Unexpected errors after setters return the live
ticket with the error. Discard that buffer and retire the ticket. No
rollback of recorded Metal commands. Separate slots support overlap.

Before any setter check renderer and painter readiness, exact prepared
target match (Stale on mismatch), device identities, nonnil encoder,
attachment dimensions and format, range partitions, quad validity,
`paths.validate_draws` and `text.validate_draws` over complete arrays.
Host guarantees that the supplied texture is the active single-sample
2D BGRA8Unorm color attachment at level zero, full viewport and default
raster state. An encoder cannot attest attachment identity. Use
`metal.emit_quads`, `paths.emit_paths` and `text.emit_draws` on that same
borrowed encoder. Establish full scissor before quads and restore full
scissor on every touched exit. Leave bindings dirty. No retain, pass
creation, end, commit, wait, readback or application allocation in encode.
Map readiness, allocation, size and Metal failures to corresponding
errors, other Gekko failures to Paths or Text. No silent skips on failure.

Model this lifecycle in `frame.qnt` with a pure production reducer shared
by the native adapter and `replay`. Use two slots, bounded serial ceiling
for exhaustion, symbolic payload identities and injected outcomes.
Record init and each operation with all inputs including ticket, slot,
empty work and failure stage. Invariant `safe` requires unique live
tickets, immutable held payloads, no release while held, monotone serials,
atomic rejection and balanced ownership. Exercise invalid operations,
replacement, late failure, abandonment and out-of-order completions.
Replay Raven ITF from init comparing both phases, payloads, serials,
returned ticket, error and release counts after every step. Drive only
from decoded inputs. Retain seed and failing trace under .raven, shrink
and replay before and after repair. Check in only minimized regressions
under package tests. Replay covers transitions, never actual GPU completion.

## Native acceptance matrix

Adapt [the diagram harness](../diagram_view/harness_test.odin) and
[Gekko GPU fixtures](../../vendor/gekko/paths/gpu_test.odin) locally.
Run every pixel row at 1x and 2x on real Metal with private BGRA8Unorm,
sentinel clear, aligned shared blit rows, terminal success check and
BGRA decoding. Missing GPU or incomplete readback fails. Compare interior
source-over channels within two byte levels, outside sentinels exactly,
and edge coverage by regions independent of production planning.

| Gate | Required observations |
| --- | --- |
| Grid and mask | Nonzero origin, signed pan, minimum spacing, fractional phase, partial first dot, strict last edge, empty and disjoint clips. Verify dot color and untouched gaps. |
| Geometry | Reversed translucent rectangle, closed border, unfilled ellipse with supplied fill, freehand bends, width floor, line, both arrow wings and zoom-dependent lengths. |
| Order | Reverse overlapping translucent shapes with nonmonotone IDs. Sample fill over stroke and stroke over fill, text between paths, grid under fill, selection covered by later shape, last preview over both. |
| Selection and cancellation | High u64 ID, absent and stale selection, four-world-unit gap and constant outline width. Real controller down/move/preview then Cancel and Focus_Lost. Next frame loses preview only. |
| Labels | Restore Latin and Japanese, mixed scripts, hard breaks, NUL, empty and narrow boxes. Compare ink masks against independently positioned Gekko line draws, check distinct Japanese glyphs and zero spill on all sides. Follow text with a distant quad to catch leaked scissors. |
| Lifetime | Mutate or destroy document and controller after prepare. Repeat encode after done, alternate slots and sizes, complete in reverse, discard before submit, reject busy and stale tickets. Check identical readbacks and balanced allocations. |
| Failure | Inject allocator failure at each stage, path and sprite limits, invalid late draw, stale target, nil or unready inputs and wrong attachment. Verify preserved prior image, untouched encoder on preflight failure, cleanup, retry and late-error retirement. |
| Numeric and model | Debug and speed boundary tests for signed zeros, subnormals, NaN, infinities, largest finite values, tiny divisors, huge crossing segments, derived overflow, exact caps and one over. Compare bounded grid with small exhaustive enumeration and fractional scale cases. Require Lean and ITF gates separately. |

Planned foreground commands from repository root after implementation,
using the coordinator's existing toolchain and Raven binary:

```sh
odin test odin/drawing_view -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-debug
odin test odin/drawing_view -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-speed
.raven/raven lean prove odin/drawing_view/Paint.lean
.raven/raven quint check odin/drawing_view/frame.qnt
RAVEN_RUNNER=odin/drawing_view/replay .raven/raven quint test odin/drawing_view/frame.qnt safe 100 60 12345
```

Keep generated outputs under .raven. Record complete log paths, final
exit statuses, seed, compiler and native device with implementation
review. Coordinator owns integration and `mise run test`.
