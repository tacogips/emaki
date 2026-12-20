# Embedded drawing canvas

Design contract for package `drawing`, Odin dev-2026-12 on 64-bit macOS.
This stage delivers the design only. The package will run headlessly in
the Metal application and in tests.

## Scope and source review

Under `.raven/emaki-baseline`, use `crates/emaki-core/src/canvas.rs` for
runtime behavior, `palette.rs` in that directory for channel conversion,
`rich/persist_canvas.rs` for the interchange boundary and
`proofs/Emaki/Canvas.lean` for the mathematical model. The Rust file's
intro mentions SVG but defines no exporter. The port covers every type,
operation and test defined there. Rendering, gestures, SVG, JSON, media
attachment, Bukko, diagram, CLI and host integration belong elsewhere.
Production uses the pure history_cursor.seek operation and Odin standard packages. Follow the ownership and
color conventions of `../rich/rich.odin` without importing rich.

## Frozen public API

Import as `import d "../drawing"` from a sibling package. The following
are declarations for callers, with bodies and owner internals omitted.
Use `import "base:runtime"` for explicit allocators. No caller depends on
the size or layout of private storage.

```odin
Rgba :: [4]f32
Opt :: struct($T: typeid) { present: bool, value: T }
Pt :: struct { x, y: f32 }
BBox :: struct { min_x, min_y, max_x, max_y: f32 }
Draw_Tool :: enum u8 { Select, Pen, Rect, Ellipse, Line, Arrow }
Freehand :: struct { points: []Pt }
Rect :: struct { a, b: Pt }
Ellipse :: struct { a, b: Pt }
Line :: struct { a, b: Pt }
Arrow :: struct { a, b: Pt }
Text :: struct { origin: Pt, w, h: f32, label: string }
Shape_Kind :: union { Freehand, Rect, Ellipse, Line, Arrow, Text }
Shape :: struct {
    id: u64,
    kind: Shape_Kind,
    stroke: Rgba,
    fill: Opt(Rgba),
    stroke_width: f32,
}
Canvas_Camera :: struct { pan_x, pan_y, zoom: f32 }
Canvas_Doc :: struct {
    id: u64,
    title: string,
    tool: Draw_Tool,
    active_color: Rgba,
    stroke_width: f32,
    camera: Canvas_Camera,
    selected_id: Opt(u64),
    // Internal allocator, ordered shapes, history and next ID omitted.
}
Error :: enum u8 {
    None, Duplicate_Id, Id_Exhausted, Invalid_Utf8, Invalid_Data,
    Overflow, Out_Of_Memory,
}

canvas_init :: proc(c: ^Canvas_Doc, id: u64, title: string,
                    allocator := context.allocator) -> Error
canvas_restore :: proc(c: ^Canvas_Doc, id: u64, title: string,
                       camera: Canvas_Camera, items: []Shape,
                       allocator := context.allocator) -> (err: Error, duplicate_id: u64)
canvas_destroy :: proc(c: ^Canvas_Doc)
shapes :: proc(c: ^Canvas_Doc) -> []Shape
next_shape_id :: proc(c: ^Canvas_Doc) -> u64
history_depths :: proc(c: ^Canvas_Doc) -> (undo_count, redo_count: int)

add_shape :: proc(c: ^Canvas_Doc, kind: Shape_Kind, fill: Opt(Rgba)) -> (id: u64, err: Error)
delete_shape :: proc(c: ^Canvas_Doc, id: u64) -> (changed: bool, err: Error)
clear :: proc(c: ^Canvas_Doc) -> (changed: bool, err: Error)
undo :: proc(c: ^Canvas_Doc) -> bool
redo :: proc(c: ^Canvas_Doc) -> bool
hit_test :: proc(c: ^Canvas_Doc, pt: Pt) -> Opt(u64)

bbox_from_corners :: proc(a, b: Pt) -> (box: BBox, ok: bool)
bbox_contains :: proc(box: BBox, p: Pt, pad: f32) -> bool
bbox :: proc(kind: Shape_Kind) -> (box: BBox, ok: bool)
camera_default :: proc() -> Canvas_Camera
set_zoom :: proc(camera: ^Canvas_Camera, zoom: f32) -> Error
world_to_screen :: proc(camera: Canvas_Camera, p: Pt) -> (out: Pt, ok: bool)
screen_to_world :: proc(camera: Canvas_Camera, p: Pt) -> (out: Pt, ok: bool)
```

Use `d.Pt{x, y}` for Rust's constructor and `d.Pt{}` for the origin.
Each corner variant is a separate struct type for union dispatch.
An absent option is zeroed, and its value is ignored. Present ID zero and
present transparent black are distinct from absence. Return zero payloads
on failed queries or edits. Only `.Duplicate_Id` gives meaning to
`duplicate_id`. A no-op edit returns false and `.None`.

### Persistence handshake

Decode into temporary borrowed records. Pass a zeroed owner to init or
restore. On success the caller owns the result and can immediately release
all decoder storage. On error the output stays zero. For replacement,
build a fresh owner first, then destroy the old one, transfer the new one
and zero the moved source. Destroy is safe on zero and resets the owner.
A live owner must never be shallow-copied into another live owner.

| Wire field | Drawing value |
| --- | --- |
| id, title, camera, shapes | `c.id`, `c.title`, `c.camera`, `d.shapes(&c)` in increasing z-order |
| panX, panY, zoom | `pan_x, pan_y, zoom` |
| id, kind, stroke, fill, strokeWidth | `Shape.id, kind, stroke, fill, stroke_width`. Null fill is absent |
| r, g, b, a | indices 0 through 3, straight f32 channels |
| kind.kind = freehand | `Freehand.points` in original order, including empty |
| rect, ellipse, line, arrow | corresponding variant with original `a, b`, each with `x, y` |
| text | `Text.origin, w, h, label` |

The codec handles required fields, unknown tags, numeric syntax, finite
f32 decoding and Rust's zero fallback for nonfinite encoding. Keep IDs as
unsigned decimal integers through the codec. Translate duplicate and
exhaustion to `invalid canvas: DuplicateId(N)` and
`invalid canvas: IdSpaceExhausted` at offset zero. Only the four document
fields in the first row persist. The rich media reference is separate.

## Reviewed invariants and transitions

1. **Identity.** Let M = 2^64 − 1. Each reachable ordered shape list has
   distinct IDs strictly below the current next ID. New documents start
   at 1. Restore accepts any document ID and shape ID zero. Scan IDs in
   input order and report the first repeated occurrence, even after M.
   Use checked temporary storage, for example sort (ID, original index)
   pairs and take the least second index across groups. After uniqueness,
   reject maximum M with `.Id_Exhausted`. Otherwise next is max + 1,
   or 1 for empty. Never reorder the input. Next = M is a valid exhausted
   state. Add fails before increment at M, so the last issuable ID is
   M − 1. This defines Rust's unchecked overflow edge consistently across
   builds. Only successful add advances next. A restore starts a new
   lifetime and can reuse IDs absent from the saved list.
2. **Defaults.** Init sets the supplied ID and title, Pen, RGBA
   (136,192,208,255) divided componentwise by 255 in f32, width 2.5,
   camera (0,0,1), no selection, empty shapes and empty stacks. Restore
   starts from these defaults and installs the exact supplied camera,
   ordered shapes and computed next ID. Preserve stored widths, colors
   and dimensions verbatim for finite inputs, even outside UI ranges.
3. **Metadata.** Callers may assign tool, active color, width, camera and
   selection directly between calls. Keep ID and owned title read-only.
   No metadata change creates history. Selection can be stale, including
   after undo. Undo and redo never repair it.

Let S be the current ordered list, U and R the logical stacks with top
first. Each successful edit below replaces (S,U,R) with (S′,S::U,[]).
No-op and failure preserve all three, next, selection and existing borrows.

| Operation | Result |
| --- | --- |
| Add | Append the issued ID with cloned kind, current color, supplied fill and max(width,1). Leave selection alone. Tool does not restrict kind |
| Delete existing | Remove exactly that ID, preserve survivor order, clear selection only on an exact match |
| Clear nonempty | Empty S and clear any selection |
| Delete missing, clear empty | No-op, even with stale selection or pending redo |
| Undo with U = P::Us | (P,Us,S::R), true |
| Redo with R = N::Rs | (N,S::U,Rs), true |
| Empty source stack | No-op, false |

### Ownership and failure atomicity

Use a single edit sequence and cursor. Entries before the cursor are
applied. Later entries are redoable. Retain the original insertion or
removal index. An applied add or undone delete owns no payload in its
entry. The opposite state holds the removed shape. Transfer payloads
between entry and list, shifting headers in order and clearing vacated
slots. Keep list capacity on removal so reversing it never allocates.
A clear swaps the whole list with an empty buffer in its entry. Swap
back on reversal, retaining even the empty side's capacity for replay.
These inverses reconstruct S exactly because intervening edits unwind
first. Discard only owned payloads and buffers when pruning a redo suffix.
No full snapshot clone per edit and no history limit.

Store the allocator for the owner's lifetime. Require a free-capable
allocator that outlives the owner and serialized, non-reentrant use.
Deep-copy title, every label and every point slice independently, including
aliased inputs and inputs borrowed from this document. Preserve UTF-8
bytes including embedded NUL. Reject malformed strings with
`.Invalid_Utf8`. Views and their nested data are read-only borrows through
the next successful structural mutation or destruction.

Check ID constraints first, then validate retained values, then prepare
the commit. Check count, growth and byte arithmetic before allocation
(`.Overflow`). Report allocator failure as `.Out_Of_Memory`, including
during ID checks. Stage payloads and any larger list and history buffers
off-owner. Copied headers during growth borrow old payloads until commit.
On rollback free staged buffers and newly owned children only. Never
resize a live buffer before another fallible operation. Once preparation
succeeds, transfer ownership, prune redo, apply the edit and publish
counters without further failure points. Destroy walks current shapes and
both sides of history exactly once.

### Geometry and numeric boundary

* Use f32 throughout, with the original operation order. Reject a nil
  kind and any nonfinite stored coordinate, text width or height, present
  color channel, stroke width or camera component with `.Invalid_Data`
  at restore. Add checks the new kind, fill, active color and width.
  This deliberately narrows raw Rust inputs to the finite wire domain.
* For corners use per-axis min/max. Freehand folds from the first point,
  with no box for empty. Text runs directly from origin to origin plus
  (w,h). Keep finite negative dimensions for Rust compatibility, including
  inverted extents. Do not normalize text. Zero extents can hit. Finite
  fields whose sum overflows remain serializable but have no usable box.
  Invalid geometry or nonfinite derived bounds return false from box
  queries. Containment uses inclusive comparisons against min − pad and
  max + pad. Negative pad shrinks. Reject nonfinite inputs or padded
  results. Hit testing scans last to first at zero pad in world space,
  skipping absent boxes. Width, fill, precise outlines and camera play
  no role.
* Only set_zoom clamps to [0.2,4]. Reject NaN and either infinity with
  `.Invalid_Data` and leave the camera unchanged. Preserve finite restored
  zoom including negative and ±0. For each axis project (p − pan) × zoom
  and invert s / zoom + pan. Forward zero zoom is defined for finite
  intermediates. Inverse zero zoom fails. Return zero and false on
  nonfinite inputs, intermediates or results. Never silently substitute
  a default camera.

## Verification contract

In `proofs/Canvas.lean` retain the Emaki.Canvas definitions and prove
corner, fold, point-list and kind box well-formedness, percent clamp
bounds and camera well-formedness, hit membership, add/undo/redo and
delete/undo with redo invalidation. Preserve the integer hundredth-pixel
projections. Add a last-containing-shape result, fresh-ID preservation
across reachable snapshots, clear reversal and no-op laws. Guard the
baseline's unconditional delete with membership at the runtime boundary.
Its text theorem assumes natural dimensions and its width predicate
applies to newly added shapes. Neither is a universal restore guarantee.
No admits, sorry or extra axioms. This is a proof of the abstract model.
Floating-point behavior, allocation and correspondence require tests.

In `drawing.qnt` define `init`, `step`, `safe` and the named runs below.
Use bounded integer fixtures for all variants, colors, selection, camera
and probes. Model snapshots independently of edit storage. Check unique
IDs below next in every snapshot, fresh issuance, exact stack and
selection changes, unchanged state on rejection and the last matching
hit. Record op (initially "init") and every input in each resulting row.
Use small exact coordinates and zoom choices for projections. Exercise
full u64 limits natively.

In `replay/main.odin` import drawing from `".."` and q from
`"../../../vendor/raven/quint-odin"`. Accept multiple ITF paths, start a
fresh owner per trace and dispatch only decoded inputs to production
procedures. Reject malformed rows and unknown operations. Compare init
and every step against actual status, IDs, ordered shape contents, metadata,
next, depths, probes and camera results. To check modeled stack contents,
replay the input prefix on a second owner and walk undo and redo from
the boundary. Copy any retained row data. Report path, step and field
on mismatch and exit nonzero.

## Acceptance matrix

| Check | Required observations |
| --- | --- |
| `restore_run` and Rust `canvas_restore_ids` | Empty → 1, [3,7] → 8, unsorted and zero IDs, [M,3,3] duplicate 3, multiple duplicate groups, M alone rejected, M−2 → issue M−1 then fail unchanged even after undo |
| `bounds_run` and Rust `hit_test_excludes_outside_bbox` | Rect 0..10 hits (10,5), misses (12,5). All corners, just outside, negative pad, reversed endpoints, degenerate line, ellipse corner, arrow, empty/single/multi freehand, zero and inverted text |
| `overlap_run` and Rust `canvas_add_hit_test_and_undo_redo` | Rect 10..100 × 10..60 hits (50,30), misses (200,200), undo empty, redo one. Overlap with lower numeric ID on top, skip empty stroke, reveal lower hit after delete |
| `history_run` | Delete middle, clear, full unwind and replay, empty stacks, stale and matching selection, missing delete and empty clear preserve redo, branch after undo, metadata changes survive traversal |
| `camera_run` | Default, signed pan, exact endpoints, clamp both sides, fractional conversions, restored zero and negative zoom. Compare f32 operations against Rust, use tolerance only for nonexact round trips |
| Native numeric cases | ±0, subnormals, largest finite, NaN and ±infinity in each field, overflow in text sums, padding and transforms. Check documented failure policy separately from Rust |
| Persistence and differential fixtures | All six tags, all tools, exact default channels, absent vs transparent fill, width floor vs restored negative width, non-ASCII and NUL text, IDs above 2^53. Compare public values after every common-domain operation, probe history via traversal |
| Memory and failure injection | Poison source storage, add from a live view, invalid UTF-8, nil union, successive clears and redo pruning. Fail every allocation in init, restore, growth and branching edits. Check pointers, contents, counters, both history paths and leak freedom. Undo/redo work with allocation disabled |

### Future foreground checks

From the repository root in the existing mise environment, with the
coordinator's Raven executable present, run each check to completion.
Use a fresh trace directory and retain complete stdout, stderr, command,
seed and final exit status per check under `.raven`. A partial log cannot
establish success.

```sh
.raven/raven lean prove odin/drawing/proofs/Canvas.lean
.raven/raven quint check odin/drawing/drawing.qnt
traces=$(mktemp -d .raven/drawing.XXXXXXXX)
quint test odin/drawing/drawing.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
odin test odin/drawing -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-debug
odin test odin/drawing -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-speed
odin build odin/drawing/replay -debug -vet -out:.raven/drawing-replay-debug
.raven/drawing-replay-debug "$traces"/*_run.itf.json
odin build odin/drawing/replay -o:speed -vet -out:.raven/drawing-replay-speed
.raven/drawing-replay-speed "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/drawing/replay .raven/raven quint test odin/drawing/drawing.qnt safe 100 60 12345
```

Keep generated binaries, logs and ITF under `.raven`. Retain failing
seeds and minimize reproducible traces there. Coordinator owns differential
integration, task registration and `mise run test`. No checks above are
claimed as completed by this design.
