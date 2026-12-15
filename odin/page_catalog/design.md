# Page catalog geometry and interaction

Design for review before implementation. The source is the workflow snapshot at
`.raven/reference/page-catalog/{catalog_grid,catalog_view}.rs` from
`6937479572a8e8fa83aecd514469fa73a44d409d`. The first consumer is the future
native catalog. In the Rust view, render and down_row independently rebuild row
starts and bounds, up adds a saved row start, and key checks absolute focus.
Give all four paths one checked mapping and one fitted rectangle.

## Boundary and cost

Use one Odin dev-2026-12 package, `emaki:page_catalog`. Production imports only
`../page` and standard math/runtime as needed. Keep helpers private. Reuse
`page.finite_f64`, `page.finite_f32`, `page.NORM_SCALE` and
`page.norm_pt_from_local`. The inclusive window and private f32 helpers in
pdf_viewport serve a variable height map. The lasso window adapter rounds to i32
and its controller owns storage and pending extraction. Both would change this
contract. Adopt lasso's serialized ownership and revision checks here.

The host supplies metadata, viewport and input values, owns focus, clipping,
painting and downstream selection, and decides whether the pointer is hovering
for wheel dispatch. Keep native events, jobs, raster sizing, cache, database,
document providers, GPU resources, Gekko and Bukko outside. No callbacks, I/O,
allocation, document scan or precomputed row array. Layout, visible endpoints,
rectangle, hit and each transition take constant time and space apart from
caller storage. Painting iterates only the returned page span.

## Public values and queries

Names below describe the proposed public surface. Optional queries return
`(value, ok)` with zero payload on failure. Empty spans are successful values.
All ranges are half open. Page IDs, counts, columns and row endpoints are u32.
Use u64 temporaries throughout integer arithmetic.

* `Page_Range {start, end}`, `Row_Span {first, limit}`,
  `Document {revision: u64, count: u32, pages: Page_Range}`.
  `document(revision: u64, count: u32, requested: Page_Range) -> Document`
  is infallible. It sets end to min(requested.end,count)
  then start to min(requested.start,end). Reversed and past-end ranges become
  empty at end. Validate any supplied Document with start ≤ end ≤ count.
  Revision identifies the document incarnation including page ordering.
* `absolute_page(doc,index: u64)` requires index < n = end − start before
  adding start. `local_page(doc,id)` requires membership before subtraction.
  `clamp_focus(doc,id)` returns absence for empty, otherwise clamps to
  [start,end−1]. `row_pages(doc,cols,row)` returns the absolute span for one
  existing row. `pages_for_rows(doc,cols,span)` validates ordered endpoints
  ≤ rows, maps each r to start + min(n,u64(r) × cols), including empty spans.
  Reject zero cols. rows = n / cols + [n % cols ≠ 0]. Never narrow before
  clipping. Even (2³²−1)² fits u64. Never evaluate start + row × cols + cols
  in u32. Focus row is local_page / cols. Arrow navigation stays in the host.
* `Point {x,y}`, `Rect {left,top,right,bottom}`, `Grid_Metrics
  {card,gap,cols,cell_h}`, `Viewport {width,height,scroll_y}`,
  `Layout {doc,viewport,metrics,frame: u64}`. Geometry scalars are f64.
  `Hit {page: u32, rect: Rect, local: Point}` carries an absolute ID and
  fractional local coordinates. The checked query signatures are

```text
grid_metrics(width, card, gap: f64) -> (Grid_Metrics, bool)
fit_page(w, h, aspect: f64) -> (Rect, bool)
layout(doc: Document, viewport: Viewport, card, gap: f64, frame: u64) -> (Layout, bool)
visible_rows(l: Layout) -> (Row_Span, bool)
page_rect(l: Layout, id: u32, aspect: f64) -> (Rect, bool)
hit_candidate(l: Layout, p: Point) -> (u32, bool)
page_hit(l: Layout, id: u32, aspect: f64, p: Point) -> (Hit, bool)
catalog_hit(l: Layout, aspects: []f64, p: Point) -> (Hit, bool)
```

* `hit_candidate` returns the absolute page owning the viewport point's
  stride, possibly in a gutter or letterbox. Fetch just its metadata from
  the host's Page_Source. With the same immutable layout and point,
  `page_hit` recomputes the candidate, requires equality to id, then
  checks membership in the closed result of page_rect. No candidate,
  invalid input or miss returns false. The host may use the view's 0.75
  fallback for absent or malformed metadata. A bad supplied aspect makes
  that page unpaintable and unhittable.
* `catalog_hit` is a convenience wrapper for existing arrays. Require
  len(aspects) = n, indexed by **local** index after bounds and int
  representability checks. Borrow for the call only, inspect just the
  candidate and delegate to page_hit. No retained layout or aspect pointers.
* `to_norm(local: Point) -> (page.Norm_Pt, bool)` validates finite fractions, clamps to [0,1], converts
  once to f32 and calls `page.norm_pt_from_local(x,y,1,1)`. This floors each
  binary32 product by 10000 after unit division and clamps to 0..10000.
  Top left is (0,0). Keep this exact order, including endpoint 10000.
* `wheel_consumes(offset_y,max_offset_y,delta_y: f64) -> bool` uses the
  view's **signed** offset, equal to −scroll_y at the adapter. Require all
  finite and max_offset_y > 0. Consume iff (delta_y > 0 and offset_y < 0)
  or (delta_y < 0 and −offset_y < max_offset_y). Preserve strict comparisons
  even during finite overscroll. Zero including negative zero bubbles.

## One coordinate system

Use viewport-local logical pixels, x right and y down. Host subtracts the
viewport origin once in matching units, divides device distances by the same
finite positive scale for input and layout, and scales returned edges once for
paint. No row-origin adjustment, raster rounding or second scroll subtraction.
Compare events in this fixed viewport coordinate system throughout a stroke.

1. For grid_metrics require finite width, card and gap, 0 < width ≤
   B = 2⁵² logical pixels. Clamp card to [120,360] and gap to at least zero.
   cell_h = (card × 4) / 3, dx = card + gap, dy = cell_h + gap.
   Require finite intermediates, dx ≥ card, dy ≥ cell_h and dy ≤ B.
   For q = floor((width + gap) / dx) require 0 ≤ q < 2³² before
   conversion. Set cols = max(1,q) and require cols × dx ≤ B.
   These are the complete metrics guards. For layout also require a valid
   document, finite scroll_y and height, height ≥ 0. Clamp scroll_y to
   at least zero and require finite scroll_y + height ≤ B and rows × dy
   ≤ B. Zero height yields no rows or hits. Frame and revision accept
   all u64 values. Revalidate public records on entry by recomputing
   canonical metrics and viewport and requiring exact equality.
   The extent bounds keep origin spacing errors well below the minimum
   cell dimension of 120. For each queried cell require finite edges
   ox < right ≤ nx and oy < bottom ≤ ny as defined below. This needs
   no iteration and permits subpixel positive gaps to round away.
2. fit_page returns cell-local edges. Require positive finite w,h,aspect.
   Compare aspect with w/h (an infinite ratio selects height, zero selects
   width). Fit by width for aspect ≥ w/h, yielding (w,min(h,w/aspect)),
   otherwise by height yielding (min(w,h × aspect),h). Center by half the
   leftover per axis, pin full dimensions to [0,extent] and cap far edges
   at the extent. Reject zero fitted dimensions, nonfinite output or
   left ≥ right or top ≥ bottom.

   page_rect requires membership. For local i set c = i % cols, r = i / cols.
   Define X(j) = f64(j) × dx and Y(j) = (f64(j) × dy) − scroll_y with
   separate rounding at each operation, no fused multiply-subtract.
   (ox,oy) = (X(c),Y(r)), (nx,ny) = (X(c+1),Y(r+1)). When gap == 0
   the cell's right and bottom **are nx and ny**. For positive gap use
   min(ox + card,nx) and min(oy + cell_h,ny). Translate fitted local
   edges once and intersect with this cell. On a full axis assign the
   cell endpoints directly, skipping translation of the far edge.
   After translation and intersection require all four edges finite and
   rect.left < rect.right and rect.top < rect.bottom. Otherwise fail
   before any division. Use this full rectangle before viewport clipping
   for paint, hit and capture. Never infer dimensions from thumbnail pixels.
3. Reject points outside [0,width) × [0,height) for hits. Estimate column
   and row by flooring x/dx and (y + scroll_y)/dy. Check finite and range
   before casting. Correct a rounded quotient against the actual adjacent
   translated stride origins (at most one step per axis under the precision
   guard, allow the one-past candidate). Use [origin,next) ownership, so a
   shared zero-gap seam belongs to the next cell as in Rust. Reject excess
   columns, rows and partial-row holes before indexing. Inside that cell
   include both fitted edges as Rust does, rejecting gutters and letterboxes.
   Compute fractions from returned edges, pin exact endpoints and clamp.
   For captured motion compare to edges before subtracting to handle extreme
   finite points. Browse release uses the saved closed rectangle, including
   its far edge, with no new cell lookup.
4. For positive height and n, let a and b be the floor of scroll_y/dy
   and ceiling of (scroll_y + height)/dy, respectively, each clipped
   to [0,rows] **before** integer conversion. Compare with adjacent painted
   row origins to settle rounding ties (first row whose next origin > 0,
   first origin ≥ height, using rows as sentinel). Return
   [a − min(1,a), b + min(1,rows − b)). Include stride gaps and the trailing
   row gap. Preserve the last overscan row even beyond content. Zero height
   or empty document returns [0,0). Negative height is invalid. Derive page
   demand with pages_for_rows, without adding overscan twice.

The f64 geometry, safe fit branch and edge correction deliberately improve
binary32 precision at large rows and fractional boundaries. Record any
boundary differences against f32 explicitly. Viewport clipping of down,
finite checks, invalid layout rejection and checked range arithmetic also
tighten the reference. In particular grid_metrics rejects width ≤ 0
where Rust forces one column. to_norm rejects either nonfinite coordinate
instead of silently mapping an invalid axis to zero. Keep the original constants, ordinary fit and hit
results, selection ordering and wheel direction.

## Gesture contract

Use a serialized, non-reentrant owner at a stable address. Mode is Browse
(default) or Select. Start with Gesture{} and keep fields opaque by contract.

```text
gesture_init(g: ^Gesture, mode: Mode, doc: Document, storage: []page.Norm_Pt) -> bool
gesture_state(g: ^Gesture) -> (State, bool)
set_document(g: ^Gesture, doc: Document) -> Outcome
set_mode(g: ^Gesture, mode: Mode) -> Outcome
on_escape(g: ^Gesture) -> Outcome
on_down(g: ^Gesture, l: Layout, aspects: []f64, p: Point) -> Outcome
on_down_aspect(g: ^Gesture, l: Layout, p: Point, aspect: f64) -> Outcome
on_move(g: ^Gesture, serial: u64, p: Point) -> Outcome
on_up(g: ^Gesture, serial: u64, p: Point, current_frame: u64) -> Outcome
on_key_enter(g: ^Gesture, doc: Document, focused_page: u32) -> Outcome
```

gesture_init accepts zero state or a bound owner with self == g. Reject nil,
a copied live owner (non-nil self ≠ g), invalid mode or malformed document
with false before changing any state, borrow or storage. Success binds self,
mode, document and exclusive fixed storage of capacity len(storage), even
zero. It resets capture, logical length and last_serial to zero without
writing samples. Reinitialize only after draining events and borrows since
serials restart. The loan lasts until successful reinit or owner retirement.
No deallocator. Never move or copy a bound owner.

Every transition first checks g != nil and g.self == g. Nil, uninitialized
and copied owners return Invalid/Uninitialized without reading other inputs
or touching storage. gesture_state returns (State{},false) in these cases.
Otherwise it returns mode, doc, last_serial: u64, capacity: int, active: bool,
capture (serial: u64, page: u32, rect: Rect, frame: u64, zeroed when idle)
and points: []page.Norm_Pt for the active prefix. Idle has no samples.

Outcome holds kind, page: u32, points: []page.Norm_Pt, serial: u64 and
reason: Reason. Only Activate and Lasso_Done carry a page. Only Lasso_Done
lends all completed points. Preview and completed slices are read-only
until the next mutating operation or owner retirement. Copy before retaining.
Unused fields are zero/nil. No deduplication or polygon validation.

| Kind and source | serial | Reason (complete enum across rows) |
| --- | --- | --- |
| None on successful down | newly issued serial | None |
| All other None, including move and outside Browse up | 0 | None |
| Activate on Browse up or Lasso_Done | captured serial | None |
| Activate on Enter | 0 | None |
| Cancelled by Escape, document setter, mode setter or Browse frame mismatch respectively | retired serial | Escape, Document_Changed, Mode_Changed, Stale_Frame |
| Overflow on down | 0 | Serial_Exhausted before Storage_Full |
| Overflow on matching move or up | retired serial | Storage_Full |
| Invalid owner, setter or down | 0 | Uninitialized, Bad_Document, Bad_Mode, Bad_Layout, Document_Mismatch, Bad_Aspect_Count or Bad_Point as below |
| Invalid matching move or up | retired serial | Bad_Point |

After the owner check, use the first applicable rule in each row.

| Operation | Ordered behavior |
| --- | --- |
| `set_document(g,doc)`, `set_mode(g,mode)` | Reject malformed document with Bad_Document or unknown mode with Bad_Mode. Invalid setter leaves everything unchanged. Every accepted call disarms even on equal values, then installs the value. Return Cancelled if active, else None. Preserve serial counter. |
| `on_escape(g)` | Clear active capture once with Cancelled, otherwise None. Use on lost capture or hide too. |
| Both down forms | Always retire the previous capture first. Return Invalid for malformed layout (Bad_Layout), valid layout with different doc (Document_Mismatch), wrong array length on slice path (Bad_Aspect_Count), then nonfinite point (Bad_Point), in that order. Ordinary miss including unusable aspect returns None idle. On a hit check serial exhaustion then Select capacity, issue serial only on success. Save hit page, frame and rectangle. Select writes the normalized down sample. Browse uses no slots. Replacement emits no separate cancellation. |
| `on_move(g,serial,p)`, `on_up(g,serial,p,current_frame)` | Idle or wrong serial returns None unchanged before inspecting p. Matching nonfinite point terminates with Invalid. Browse move does nothing. Browse up clears and cancels if frame changed, else activates only inside saved bounds, otherwise None. Select appends one clamped point against the original rect even across scroll, reflow or other pages. Up appends release then clears and yields Lasso_Done. |
| `on_key_enter(g,doc,focused_page)` | Ignore mismatched document, out-of-range focus or Select, returning None unchanged. Valid Browse Enter retires any press and activates that absolute page once. A later up cannot activate it again. |

For on_down_aspect supply the aspect of hit_candidate under unchanged
layout and point. Always dispatch the down, even on no candidate (pass 0,
ignored). Both paths recompute the candidate and share page_hit and the
same transition. Enter treats even a malformed doc as a mismatch.
Check capacity before every write including release. A full Select buffer on down, move or
up returns Overflow, clears capture and logical length, and publishes nothing.
Already written bytes may remain. No partial write on error, no implicit
growth, and no later completion of a failed stroke. Exact fill succeeds.
Never wrap or recycle serials within a binding. Exhaustion leaves down disarmed. Host routes
ordered downs with current layout, tags subsequent events with their original
serial and changes document revision on replacement even for equal counts.
Update frame whenever hit geometry changes including scroll or aspects. Do
not reuse revisions or frame IDs with outstanding events. Document and mode
changes must be delivered before more input. These rules, replacement on
miss, token checks, frame cancellation for Browse and consumption by Enter
close stale activation paths in the original split view and gesture state.

## Implementation and test map

All paths below are relative to `odin/page_catalog/`. Review the invariants
above first. Implement range and grid queries in `range.odin` and `grid.odin`,
then transitions in `gesture.odin`. Put `#+test` before the package declaration
of every test-only Odin unit, including helpers. Keep replay and comparison
executables in separate entry directories, never imported by the library.
Use an external import smoke test for the public contract and check compiler
sources with the package design helper `deps.py odin/page_catalog --require
odin/page --forbid-tests-under odin --forbid vendor/gekko --forbid vendor/raven`.
Also inspect the complete list against the production allowlist, excluding
replay, oracle and test sources even if filenames lack a test suffix.

| Test group | Required observations |
| --- | --- |
| `grid_hit_and_fit` | (1000,120,8) gives 7 columns. (124,80) misses with eight aspects 0.75. (60,80) hits page 0 at (0.5,0.5) with one. (60,5) misses square. Fit 120×160 at 2 gives origin (0,50), size 120×60. |
| `browse_and_select_routing` | (300,120,8), two 0.75 pages. Down at (60,80) returns None, up activates 0, Enter activates 1. Select from same point through (180,80) and release there yields page 0 and [(5000,5000),(10000,5000),(10000,5000)]. Enter ignored, Escape cancels next press, up inert. |
| `catalog_rows_and_normalization` | Width/card 120, gap 0, ten pages, height 160. Scroll 0,480,1440 yields [0,2), [2,5), [8,10). Unit endpoints map to 0 and 10000. Card 50 becomes 120. |
| View wheel tests | (offset,max,delta) of (0,500,40), (0,500,−40), (−500,500,−40), (−200,500,40), (−100,0,−40), (−200,500,0) yield false,true,false,true,false,false respectively. Add opposite directions, overscroll, negative maximum and nonfinite fields. |
| Mapping and visibility | Empty, reversed, clipped, singleton, nonzero start crossing rows, partial last row, exact multiples, narrow viewport, zero height, negative and past-end scroll, last gutter, invalid span, bad columns, max u32 count/start boundary, huge u64 index. Compare small cases to explicit row enumeration and compare lazy and slice paths on small ranges with large start. |
| Floating geometry | Both clamps, negative gap, wide/tall fits, fractional scroll and card, 1.25× and 1.5× device round trips, centers and adjacent representable values on either side of seams, gutters, clip and letterbox edges. Include huge finite intermediates, degenerate extents, NaN and ±infinity per field, invalid aspect isolation, mismatched slices and forged metrics. Compare f32 bit neighbors of k/10000, signed zero, subnormals and endpoint clamps to independently tabulated binary32 results. |
| Owner and precedence | Exercise every entry on nil, zero and copied owners, failed init during capture with unchanged prefix, reinit reset versus setter preservation, invalid layout plus wrong length, mismatched doc plus NaN, stale serial plus NaN, serial exhaustion plus zero capacity. Assert exact serial and reason after every call. |
| Gesture safety | Browse outside and back, different frame, Select across relayout, exact normalized prefix after each event, repeated up/Escape, hit and miss replacement, stale serial during new capture, invalid setters, Enter during capture, empty and stale focus, same-sized new document, range and mode reset, invalid point before full buffer, capacities 0/1/exact/one short, serial limit, recovery after failure. Check guard words and untouched tail, no writes on invalid or stale events, no allocator calls on the hot path. |

Keep original named cases individually traceable. Record ordinary parity and
intentional corrections in separate result groups, with inputs and expected
outputs. Require these additional public API regressions.

* With count = end = 2³²−1, start = 0, card = width = 120, gap = 0,
  height = 160 and scroll_y = (count−1) × 160 in f64, check (60,80)
  resolves via hit_candidate, page_hit, on_down_aspect and Browse up
  to count−1 with aspect 0.75. Reject a neighboring supplied ID. Use no
  aspect array. Also replace a press via a lazy miss.
* At card 121, gap 0, scroll_y 1000.3, one column, height 200 and
  aspect 0.75, require row 6 bottom == row 7 top == Y(7). At x = 60
  the predecessor of Y(7) hits row 6, Y(7) and its successor hit row 7.
  Repeat for adjacent columns with fractional card width and for the
  last visible seam in a one-column document of 2³²−1 pages. Test
  offsets near 2⁵² separately with positive gaps large enough to reach
  that extent within the row count.
* For a 120 × 160 cell, aspect 1e16 and scroll_y = 1e12, require a
  positive local fit but rejected page_rect on row zero after translation.
  Test both axes for collapse and ensure no invalid capture is created.

## Proof and executable correspondence

Keep `proofs/Verified.lean` strictly pure. Use Nat for page and visibility
arithmetic and Int for normalization, with explicit validity flags for
checked operations. No IO, main, #eval, sorry, admits, new axioms or code
substitutions. Require the proof and axiom audit to pass via
`.raven/raven lean prove odin/page_catalog/proofs/Verified.lean`.
Use the following correspondence, with M = 2³²−1.

* Visibility maps n, c > 0 to R = ceil(n/c). Prove R ≤ n, coverage
  n ≤ R × c and minimality for R > 0. For 0 ≤ a ≤ b ≤ R prove the expanded
  endpoints enclose [a,b), are ordered within [0,R] and have length ≤
  b − a + 2. Include the explicit empty branch. Instantiate a,b from
  clipped integer floor/ceil for positive stride and integer scroll/height.
  Prove page endpoint clipping is monotone and bounded by n. In Odin factor
  the same expansion after the float-to-row calculation. Compare both
  visible_rows and pages_for_rows for exactly representable integral layouts.
* Define canonical range, checked translation and inverse. Prove success
  iff i < end − start for canonical ranges, start ≤ result < end ≤ count
  ≤ M, and inverse recovers i. Prove rejection outside, including empty.
  Show endpoint products ≤ M² and clipped addition ≤ M. Compare range,
  success flags, payloads, inverse and last partial span to actual queries.
* For z : Int define sat(z) = max 0 (min 10000 z). Prove
  0 ≤ sat(z) ≤ 10000, identity inside, z < 0 implies zero and
  z > 10000 implies 10000. Lift to both components. Evaluate
  sat(⌊k × 10000 / 1024⌋) with signed floor division for k : Int
  in {−1024,−1}, 0..1024 and {1025,2048}. Exercise both axes,
  including mixed signs. Compare against production to_norm(k/1024)
  componentwise. Inside the unit interval the numerator fits 24 bits,
  so binary32 scaling is exact. Outside, Odin clamps before scaling.
  Require witnesses for both saturation branches and the interior.
  The theorem covers integer normalization only. Test nonfinite rejection,
  IEEE rounding, conversions and fitting separately in native code.

After audit, compile the identical hashed source into an empty per-run
directory and run a separate `proofs/Oracle.lean` importing Verified.
Use absolute run paths and replace inherited LEAN_PATH for both commands.

```sh
LEAN_PATH="$run/olean" lean --root=odin/page_catalog/proofs -DwarningAsError=true -o "$run/olean/Verified.olean" odin/page_catalog/proofs/Verified.lean
LEAN_PATH="$run/olean" lean --run odin/page_catalog/proofs/Oracle.lean
```

Oracle handles IO only and calls the proved definitions on a versioned
deterministic case list. Run an independent Odin consumer of the production
functions on identical inputs. No production FFI dependency.
Emit keyed rows with inputs, branch flags and every output. Include zero,
one, both sides of each stride, last page, partial rows, nonzero bases,
M−1, M, one-past and max u64 indices, plus the normalization set above.
Require exact key set, cardinality, order, types and values against the input
manifest before accepting equality. Disallow duplicate IDs, skipped cases,
empty output and diagnostics mixed into data. Separate native float tests
cover rounding and rejection outside the exact subset.

## Model and replay

`gesture.qnt` models a finite catalog independently with two documents,
a nonzero base, empty and partial ranges, two frames with different rects,
small capacities and concrete point fixtures (inside, edge, outside, gutter
and invalid tag). Use simple integer rectangles and exact fractions. Record
op = "init" initially, then operation and every input in the post-state.
Keep Escape enabled even when idle to avoid deadlock.
Include replacement, stale serial, Enter, resets and failure actions. Track
mode, document, issued serial, capture identity and rectangle, sample list,
capacity, outcome including full released list and reason, and terminal
history. Invariant safe requires in-range immutable capture, bounded samples,
idle empty prefix, matching down and release for completion, no duplicate
pointer terminal result, no activation from stale or cancelled presses, and
no partial emission after overflow. Enter is independently focus-gated.

`replay/main.odin` uses pinned vendor/raven/quint-odin typed decoding like
lasso/replay. Decode only action inputs to construct fixtures and invoke the
public operations. Initialize fresh for each trace. Compare every observable
after init and each step, including actual points, frame and saved bounds.
Copy retained rows before the decoder arena expires. Reject unknown tags,
missing fields, skipped steps and init-only traces. Count witnesses only
after matching actual results. Require named directed paths for active None,
Browse release and Enter activation separately, cross-page Lasso_Done with
release, Escape, mode/document/frame cancellation, replacement and stale up,
Invalid, and storage overflow independently at down, move and up with inert
later release. Exercise serial exhaustion by a native limit fixture. Require
real random transitions and record their separate coverage. Sampling is
bounded evidence, not a proof of all event histories.

## Verification gate for implementation

From repository root run `mise run build:port-raven`, then
`mise exec -- python -B odin/page_catalog/check.py`. The future checker must
run in the foreground and fail closed. Also run `mise run test` at integration
and report its result separately. Both mise tasks belong to the outer
workflow. check.py is package-scoped and must neither rebuild .raven/raven
nor run repository-wide tests. This design step adds no executable code.

1. Preserve HOME throughout. Set ODIN_BUILD_ROOT under .raven before
   resolving `root=$(python3 -B scripts/odin_paths.py)`. Preflight the pinned
   Raven binary and executable `$HOME/.quint/rust-evaluator-v0.8.0/quint_evaluator`
   before invoking Quint. Fail offline on absence, download attempts or
   backend fallback. Create a private
   `mktemp -d "$root/run.XXXXXXXX"` for TMPDIR, TMP and TEMP. Clean only that
   run's temporary directory. Keep durable evidence, binaries, Lean products
   and traces in fresh exclusive directories under .raven. Record tool
   versions, pinned Raven path and digest, source and corpus hashes, cwd,
   commands, relevant environment, seeds, limits and full log paths.
2. Require Odin dev-2026-12. Run the import checks and use `-vet` on
   package checks, builds, external consumer, Odin oracle, replay and tests,
   including staged builds. Inspect consumer linkage with `otool -L` on
   macOS for unexpected native libraries. Run `odin test odin/page_catalog`
   in debug (`-debug -o:none`) and speed (`-o:speed`), both with
   `-define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
   Forbid `-disable-assert` and `-no-bounds-check` in both configurations.
   Require expected tests executed, tracking active and no leaks or bad
   frees. Use a counting allocator around warmed repeated operations to
   detect even freed allocations. Run proof, audit, evaluated comparison and float tests.
3. With `RAVEN_RUNNER=odin/page_catalog/replay`, use pinned `.raven/raven
   quint check odin/page_catalog/gesture.qnt` and `quint replay` via that binary for all directed ITFs
   produced by `quint test odin/page_catalog/gesture.qnt --backend rust
   --match 'Test$' --max-samples=1 --seed=12345 --out-itf='<run>/{test}.itf.json'`.
   Use `.raven/raven quint test odin/page_catalog/gesture.qnt safe 100 40
   12346` for random generation and replay. The pinned wrapper uses Rust
   and prints a fresh ITF directory. Record it and validate exact trace
   counts, step totals, model invariants and positive witness counts.
   Raven builds its own runner without -vet. Additionally build replay
   explicitly with -vet and rerun all directed and random ITFs through
   that binary, requiring identical step results. On semantic mismatch
   require status 1 and stderr `<path> step <n> action <name> [kind <KIND>]`
   plus field, expected and actual values for shrink and diagnosis.
   Fail on fallback, absent backend or missing directed names. Preserve
   failing trace and seed, shrink deterministic divergences with the same
   runner and verify failure then repair before promoting a minimized
   regression under `odin/page_catalog/tests/`.
4. Only after the complete clean baseline passes, stage isolated copies
   under .raven. Reproduce the clean result in the staging layout first.
   For each clean or mutated stage S copy the package to
   `S/odin/page_catalog` including oracle and replay subdirectories.
   Link `S/odin/page` and `S/vendor/raven` to their original directories
   for read-only use. Thus production resolves `../page`, staged consumers
   resolve `..` and replay resolves `../../../vendor/raven/quint-odin`.
   Point any emaki collection at S/odin and RAVEN_RUNNER at the staged
   replay directory. Keep proof inputs and expected results fixed.
   For each binary used as mutant evidence export compiler dependencies
   with `-export-dependencies:json -export-dependencies-file:<fresh-path>`. Verify
   canonical source paths and hashes include the staged changed file,
   exclude original page_catalog and other stages, and match the planned
   single change. Use the directly built and inspected vetted runner for
   replay controls against baseline ITFs.
   Apply one checked edit at a time, e.g. omit upper overscan, omit range
   base, change the normalization endpoint, skip release or silently finish
   a full stroke. Rebuild successfully and require the preselected input,
   field, expected and changed actual value at the intended row or replay
   step. For comparison mutants require complete successful producer runs
   and the precise semantic diff. For replay require the designated mismatch
   exit and diagnostic after a matching prefix. Reject unchanged mutants,
   crashes, timeouts, missing rows, parse/build failures, generic nonzero
   status, unrelated differences or absent witnesses. Rerun clean checks.
5. Capture complete stdout and stderr and wait through terminal exit for
   each process. Record numeric exit status, full log path and completion
   marker per stage and for the overall run. Publish success only after all
   required records validate. Never reuse prior output as evidence. On retry
   read existing review findings and `.raven/page-catalog-check.log` first.
   Report denied or incomplete stages as unverified.
