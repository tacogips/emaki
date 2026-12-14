# Chart geometry contract

Design for package `charts` on 64-bit macOS, Odin dev-2026-12. Reviewed against
`git show 6937479572a8e8fa83aecd514469fa73a44d409d:<path>` for
`crates/emaki-core/src/charts/{mod,scale,arc,tooltip}.rs` (including all 16 tests)
and `proofs/Emaki/Charts.lean`. Follow AGENTS.md, ODIN-MIGRATION.md and the four
core chart entries in ODIN-PARITY.md. This step delivers the design alone.

The package owns pure math, compact text formatting, measured layout and pointer
decisions. The Metal client supplies measurements, screen pixels (+x right, +y
down), visibility and current rectangles. Rendering, fonts, event state, GPUI
widgets and scrolling execution stay outside. There is no state machine or
Lean runtime dependency. The package implementer owns native tests and
`odin/charts/proofs/Charts.lean`. The coordinator owns independent pinned Rust
comparisons, task wiring, inventory updates and the full suite.

## Public interface

Import as `import c "../../odin/charts"` from a sibling oracle under tests.
Declarations omit bodies. Enum ordinals start at zero in the listed order.
All indices are zero based. A false option returns the zero payload.
Use explicit default constructors where Rust implements nonzero defaults.

```odin
package charts
import "base:runtime"

Point2 :: struct { x, y: f32 }
Size2 :: struct { width, height: f32 }
Rect2 :: struct { x, y, width, height: f32 }
rect_zero :: proc() -> Rect2
rect_from_size :: proc(size: Size2) -> Rect2
left :: proc(r: Rect2) -> f32
right :: proc(r: Rect2) -> f32
top :: proc(r: Rect2) -> f32
bottom :: proc(r: Rect2) -> f32
contains :: proc(r: Rect2, point: Point2) -> bool
sanitize_non_negative :: proc(v: f64) -> f64
sanitize_non_negative_f32 :: proc(v: f32) -> f32
sanitize_percent :: proc(v: f32) -> f32
sanitize_fraction :: proc(v: f32) -> f32
format_compact_value :: proc(v: f64, dst: []u8) -> (text: string, ok: bool)

NiceScale :: struct { min, max, step: f64, ticks: []f64 }
OptionalF32 :: struct { value: f32, present: bool }
StackedBarLayoutParams :: struct {
    target_y_ticks: u64,
    bar_gap_ratio: f32,
    max_bar_width: OptionalF32,
    min_bar_width: f32,
}
GridlineLayout :: struct { value: f64, y: f32 }
BarSegment :: struct {
    series_index: int,
    value: f64,
    rect: Rect2,
    is_topmost: bool,
}
BarColumn :: struct {
    bucket_index: int,
    slot_x, slot_width, bar_x, bar_width: f32,
    total: f64,
    stack_top_y: f32,
    segments: []BarSegment,
}
StackedBarLayout :: struct {
    scale: NiceScale,
    plot_rect: Rect2,
    gridlines: []GridlineLayout,
    columns: []BarColumn,
}
LabelAnchorAlignment :: enum u8 { Left, Center, Right }
XAxisLabelPlacement :: struct {
    bucket_index: int,
    center_x, left_x, max_width: f32,
    alignment: LabelAnchorAlignment,
}
Storage :: struct {
    allocator: runtime.Allocator,
    ticks: [dynamic]f64,
    gridlines: [dynamic]GridlineLayout,
    columns: [dynamic]BarColumn,
    segments: [dynamic]BarSegment,
    labels: [dynamic]XAxisLabelPlacement,
}
Status :: enum u8 { Ok, Overflow, Allocation_Failed }
init_storage :: proc(s: ^Storage, allocator: runtime.Allocator)
destroy_storage :: proc(s: ^Storage)
default_stacked_bar_layout_params :: proc() -> StackedBarLayoutParams
nice_y_ticks :: proc(max_value: f64, target_ticks: u64, s: ^Storage) -> (NiceScale, Status)
compute_stacked_bar_layout :: proc(buckets: [][]f64, visible_series: []bool, plot_rect: Rect2, params: StackedBarLayoutParams, s: ^Storage) -> (StackedBarLayout, Status)
hit_test_bar_column :: proc(layout: ^StackedBarLayout, pos: Point2) -> (bucket_index: int, ok: bool)
compute_x_axis_labels :: proc(bucket_centers, label_widths: []f32, plot_left, plot_width, min_gap: f32, s: ^Storage) -> ([]XAxisLabelPlacement, Status)

DonutRingGeometry :: struct { center: Point2, radius, stroke_width: f32 }
CubicArcSegment :: struct { p0, c1, c2, p1: Point2 }
ArcCubics :: struct { segments: [4]CubicArcSegment, count: int }
ThresholdLevel :: enum u8 { Critical, Warning, Caution, Healthy }
ThresholdStops :: struct { critical_max, warning_max, caution_max: f32 }
compute_donut_ring_geometry :: proc(bounds: Rect2, stroke_width: f32) -> (geometry: DonutRingGeometry, ok: bool)
donut_arc_cubics :: proc(center: Point2, radius, start_angle_rad, sweep_rad: f32) -> ArcCubics
progress_to_sweep_rad :: proc(fraction: f32) -> f32
is_full_circle :: proc(fraction: f32) -> bool
default_threshold_stops :: proc() -> ThresholdStops
classify_threshold :: proc(percent: f32, stops: ThresholdStops) -> ThresholdLevel
effective_health_percent :: proc(percent: f32, invert_for_used: bool) -> f32

TooltipOverflowMode :: enum u8 { FitsInPlot, FitsInViewport, ConstrainedToViewport }
TooltipScrollMode :: enum u8 { None, RowsOnly, WholePanel }
TooltipPointerAction :: enum u8 { KeepTooltip, TrackPlot, Dismiss }
RowWidths :: struct { label, value: f32 }
TooltipContentMetrics :: struct {
    header_width: f32,
    header_lines: u64,
    row_widths: []RowWidths,
    row_lines: []u64,
    total_row_width: RowWidths,
    total_lines: u64,
    line_height, padding_x, padding_y, row_gap: f32,
    swatch_and_gap, col_gap, divider_height, anchor_gap: f32,
}
TooltipTargetWidth :: struct {
    natural_width, final_box_width, final_inner_width: f32,
    is_width_constrained: bool,
}
TooltipLayout :: struct {
    origin: Point2,
    box_size, content_size: Size2,
    overflow_mode: TooltipOverflowMode,
    scroll_mode: TooltipScrollMode,
    scroll_rows: bool,
    rows_viewport_height: OptionalF32,
}
tooltip_target_width :: proc(metrics: ^TooltipContentMetrics, viewport_size: Size2, margin: f32) -> TooltipTargetWidth
row_needs_vertical_stack :: proc(swatch_and_gap, min_label_width, col_gap, value_width, final_inner_width: f32) -> bool
estimate_wrapped_lines :: proc(text_width, wrap_width: f32) -> u64
place_floating_tooltip :: proc(anchor: Rect2, tooltip_size: Size2, bounds: Rect2, margin, gap: f32) -> Point2
compute_tooltip_layout :: proc(metrics: ^TooltipContentMetrics, anchor_in_viewport, plot_in_viewport: Rect2, viewport_size: Size2, margin: f32) -> TooltipLayout
tooltip_bridge_corridor :: proc(anchor, tooltip: Rect2) -> Rect2
resolve_tooltip_pointer :: proc(pos: Point2, plot_bounds, anchor_bounds, tooltip_bounds: Rect2) -> TooltipPointerAction
```

## Ownership and cost

All pointer arguments must be live and non-nil. Inputs are borrowed read-only
for the call and disjoint from writable buffers. Nil slices mean empty.
Initialize zero storage with an explicit allocator supporting growth and free,
then defer destruction. A zero `runtime.Allocator` (or skipping init_storage) is
a caller error: any call that must grow returns zero result and
Allocation_Failed rather than falling back to `context.allocator`. Calls that
need no growth, such as empty label input, still return Ok. Counting visible
positive segments also checks the counter against max int and returns
Overflow before incrementing. Treat fields as package-managed. Never copy a live
owner. Destroy frees each backing array once and zeros the owner. Layout and
standalone scale share ticks, so the next call to either invalidates both
views. Labels survive those calls and expire on the next label computation.
Destruction invalidates all views. Use separate owners for simultaneous
layouts. Never free a view or column sub-slice.

Count visible positive entries while scanning totals. Check element counts
and byte products against max int before allocation. Reserve each array in
bulk before filling, especially the single flat segment array before slicing
it per column. Reuse capacity across calls. Return zero result and Overflow
or Allocation_Failed on storage errors, invalidating the affected views but
leaving the owner reusable and destructible. Invalid numeric inputs are
ordinary Ok outcomes. No per-bucket or per-point allocations. Layout time is
linear in buckets, values and ticks. Labels, hits and tooltip measurement are
linear scans with constant scratch. Other operations use bounded local space.
Only the first count cubics are observable. Formatting borrows dst for the
returned string, writes no terminator and returns empty/false without partial
writes if too short. A 320-byte destination covers every f64 including MAX.
No implicit heap or temporary allocator for bounded results.

## Reviewed executable invariants

### Scalars and formatting

Preserve Rust arithmetic order, conversions and precision in both builds.
No fast math, reassociation, fused multiply-add contraction or widening f32
subexpressions. Round typed constants and intermediate results as in Rust,
including 4/3 in arc math. Match same-target math functions, Rust min/max
(single NaN selects the other operand), clamp and saturating float-to-u64
casts. Preserve overflow, subnormal and signed-zero behavior. Do not apply
extra finiteness filters to computed edges, totals, centers or outputs.

Zero initializes geometry. From-size copies dimensions at the origin. Edges
are x, x+width, y, y+height. Valid rectangles require four finite fields and
positive dimensions. Contains requires a valid rectangle and finite point,
with both ends included on both axes. Both nonnegative sanitizers retain
only finite positives, otherwise return +0. Percent and fraction then cap
at 100 and 1 respectively, including +infinity mapping to zero first.

Format sanitized f64 in fixed decimal, round nearest ties to even. Zero gives
"0". Below .01 use four decimals, below 10 two, below 1000 zero. Otherwise
choose the largest applicable divisor 1e3/K, 1e6/M, 1e9/B before rounding.
Use two decimals below scaled 10, one below 100 and zero thereafter. Strip
fractional trailing zeros and dangling dot, append suffix without a space.
Never promote a rounded result to another tier or emit exponent notation.

### Scale, columns and labels

* Sanitize maximum and substitute 1 for zero. Divide by
  `f64(clamp(target,2,12)-1)`. For raw step r use `e=floor(log10(r))`,
  `m=pow(10,e)`, falling back to 1 for nonfinite e or nonpositive/nonfinite
  m. Pick factor 1, 2, 5 or 10 by first inclusive upper cut 1, 2, 5 on r/m.
  Step is factor times m, falling back to effective maximum M if invalid.
  Start n at unsigned `max(ceil(M/step),1)`. If step*n is nonfinite reset
  step and max to M and n to 1. Otherwise while max < M increment n
  saturating and recompute step*n, taking M and breaking on overflow without
  resetting step or n. Emit n+1 ticks with min and first tick +0, interior
  `f64(i)*step` (canonicalize zero), last exactly max. Target is a hint.
* Defaults are 4, .28, Some(44), 2 in field order. Preserve plot verbatim.
  Invalid plot gives scale for zero and empty gridlines and columns. A valid
  plot always gets one gridline per tick even without buckets. Sum sanitized
  visible f64 values in source order per bucket, missing flags mean visible.
  Scale the largest sum, even if it overflowed. For both grid and stack use
  `bottom - f32(ratio)*height` with f64 ratio clamped value/scale.max in
  [0,1], or zero for nonfinite value or nonpositive scale.max.
* Slot width S is plot.width/f32(bucket count) when nonempty. Clamp finite
  gap ratio to [0,.8], else use .28. Raise S*(1-gap) to sanitized minimum,
  cap by a present finite positive maximum, then cap by S. Slot x is
  `plot.x + f32(i)*S`, bar x is `slot_x + (S-bar_width)*.5`. Keep every
  column. For each visible positive sanitized value retain original index,
  compute bottom before cumulative addition and top after, height
  max(bottom-top,0). Keep zero-height segments. Only the last emitted
  segment is topmost. Return cumulative total and last top or plot bottom.
* Miss outside contains or without columns. Scan in supplied order for
  `slot_x <= x < slot_x + slot_width`, returning stored bucket_index even
  over gaps between bars and empty stacks. On no match inside the plot use
  the final bucket, including the right edge and floating-point slot cracks.
* Labels require finite plot left and finite positive width. Iterate centers
  unsorted in input order. Skip nonfinite centers and absent or sanitized
  zero widths. Cap width w to plot width. Compute `raw=center-w*.5`,
  `hi=max((plot_left+plot_width)-w,plot_left)`. Clamp raw to [plot_left,hi].
  Align Left for raw below, Right for raw above, otherwise Center including
  equality. Reject only if left < previous accepted right + sanitized gap.
  Retain original center and index. Only acceptance updates right to left+w.

### Rings and health

Require valid bounds. For side=min(width,height) take finite stroke or 1,
then min(max(stroke,1),side*.48), which can be below 1. Radius is
(side-effective_stroke)*.5. Require both results finite positive. Center
is origin plus dimensions times .5. Sanitize progress as fraction before
multiplying by f32 TAU or testing >= 1-1e-4.

Nonfinite arc inputs or nonpositive sweep or radius yield count zero.
Otherwise cap sweep at TAU, count=clamp(ceil(sweep/FRAC_PI_2),1,4),
d=sweep/f32(count), k=(4/3)*tan(d*.25). For each i compute
a=start+f32(i)*d and b=a+d independently of previous endpoints.
Use f32 sin_cos, clockwise from noon. For t=a,b take
P(t)=(cx+radius*sin(t),cy-radius*cos(t)) and
T(t)=((radius*k)*cos(t),(radius*k)*sin(t)). Emit P(a), P(a)+T(a),
P(b)-T(b), P(b) in field order. Do not snap seams or normalize angles.

Default stops are (15,35,65). Replace each nonfinite stop by its own
default, clamp finite stops to [0,100], then apply running maximum in order.
First inclusive upper match of sanitized percent gives Critical, Warning,
Caution, else Healthy. Effective health returns sanitized p or, for used,
clamp(100-p,0,100). Never quantize production input to basis points.

### Tooltip decisions

Sanitize each input length, gap, padding, margin and dimension separately
with the f32 nonnegative sanitizer. Placement coordinates keep finite
negatives and replace nonfinite values by zero. Use left-associated sums.

1. Natural width is max(header, largest row or zero, total) + 2*padding_x.
   Row width is swatch_and_gap + label + col_gap + value. Total omits
   swatch_and_gap. Available dimensions are max(dimension-2*margin,0).
   Take min(natural, viewport available width) for final box width,
   max(final_box_width-2*padding_x,1) for inner width. Constrained iff
   natural > final box width. Stack iff row sum using minimum label width
   exceeds sanitized inner width. Wrapping returns 1 for invalid/nonpositive
   inputs or nonfinite ceil(text/wrap) or ceil <= 1, else saturating u64 ceil.
2. Caller supplies post-wrap counts. Floor each count at one, use one for
   missing rows and ignore extras. With N=row_widths length, L=line_height,
   G=row_gap, H=header_lines*L+G, F=divider_height+total_lines*L, rows
   are zero if empty, else f32(sum row lines)*L+f32(N-1)*G. Sum counts
   as 64-bit usize before conversion (release wrap modulo 2^64 on overflow,
   Rust checked overflow panics, compare that case only with release).
   Content size is natural width by 2*padding_y+H+rows+F.
3. Test both content dimensions inclusively against plot available size
   first, then viewport available size. On fit use content as box and place
   in that tier's bounds, even if the plot exceeds the viewport. Otherwise
   constrain to final box width and min(content height, available viewport
   height), place within viewport at origin (0,0). Use anchor_gap throughout.
   Fits and width-only constraints give None and absent rows height.
   For constrained height overflow compute I=max(box height-2*padding_y,0)
   and P=H+F. If P+(N>0 ? L : 0) <= I use RowsOnly with Some(I-P), else
   WholePanel with Some(I). Both set scroll_rows, even with zero height.
4. Prefer right x=ax+aw+gap. Flip to ax-gap-tw only if right x + tw >
   bx+bw-margin. Clamp chosen x and anchor y separately to
   [origin+margin,max(origin+extent-margin-tooltip_extent,origin+margin)].
   Anchor height is unused. Oversize pins to the lower limit.
5. Invalid anchor or tooltip yields zero corridor. Test strict separation
   in order right, left, below, above. Span the gap between facing edges
   and the full min-to-max union on the perpendicular axis. Horizontal
   wins diagonals. With no strict gap return zero. Nonfinite pointer
   dismisses. Inclusive tooltip or corridor hit keeps, then inclusive plot
   hit tracks, else dismiss. Anchor alone has no special priority.

## Raven proof obligations and correspondence

Port the original namespace Emaki.Charts, definitions, helper lemmas and
all seven public theorems to `proofs/Charts.lean` relative to this package.
Audit theorem dependencies with `#print axioms` and Raven. No sorry, admit
or new axioms. Link each theorem to the named Odin branch in source comments
and test both sides on shared exact-domain witnesses.

| Lean statement | Executable decision and hypothesis |
| --- | --- |
| normalizeStops_wf | classify_threshold's clamp and prefix maxima give ordered bounds at most 10000 basis points after stop fallback |
| classifyThreshold_monotone | First inclusive match has nondecreasing enum rank for ordered sanitized percentages and fixed stops |
| effectiveHealth_bounds | effective_health_percent selects clamped input or complement, both at most 10000 in the Nat model |
| placeTooltip_in_bounds | place_floating_tooltip right/flip and two clamps preserve all four margins for nonnegative margin and each extent plus twice margin fitting its bound |
| selectVisibleLabels_non_overlapping | compute_x_axis_labels accepts equality in canPlace, carries previous right through skips and separates consecutive accepted labels by the supplied gap |
| selectVisibleLabels_sorted | Strictly increasing source indices below n imply adjacent increasing output indices below n via source membership, with n the center count |
| selectVisibleLabels_in_bounds | placeOne rejects nonpositive widths, caps and clamps so each selected interval has positive width and lies inside plot |

For threshold witnesses use integer percentages times 100 in Lean, test
fractional thresholds separately against Rust. For placement use sanitized
integer pixels, for labels double integral coordinates and lengths so half
width division is exact, preserving original indices through filtering.
Require all intermediate operations exact in f32 for these comparisons.
Retain placeOne_spec, head gap, auxiliary adjacency, source membership,
pairwise order and pairwise-to-adjacent arguments. These are mathematical
proofs conditional on the mapping. IEEE rounding, invalid data, allocation,
transcendentals, formatting, scroll modes and routing need native and oracle
tests. No proof of compiled Odin equivalence is assumed.

## Acceptance matrix

Port every assertion under the following Rust test names (common prefix
`charts_` omitted). Preserve original fixtures and tolerances. Additional
cases in each row exercise decisions beyond the baseline.

| Test | Required observations |
| --- | --- |
| rect2_geometry_and_contains | (10,20,100,50) includes opposite corners, rejects 9.99 and NaN. Check all edges, zero, from-size, invalid dimensions and overflowing edges |
| sanitizers_guard_non_finite_and_bounds | Both precisions, negative zero to +0, infinities, NaN, subnormals and cap neighbors |
| format_compact_value_cases | 0, 0.5, 42, 1.25K, 3.5M, 2.1B and bad values. Probe .01, 10, suffix and precision boundaries, ties, 999.9, MAX and short buffers |
| nice_y_ticks_edge_and_scale_cases | Bad maxima at target 4 give max 1. Check .003, 1, 7, 42, 1234567, targets 0/1/50, positive first zero, increasing finite ticks, coverage, factor boundaries, underflow and MAX |
| stacked_bar_layout_cases | Valid empty grid, centered 44 in 200, adjoining 10+20 segments within 1e-4, hidden 90 rescales, empty slots, 150 dense columns and invalid plot. Add ragged rows, short flags, conflicting caps, NaN gap, overflowing sums and collapsed heights |
| hit_test_bar_column_boundaries | Plot (10,20,120,80), x=10/49.9/50/130 gives 0/0/1/2. Check outside each side, nonfinite, empty, exact y edges, cracks and overlapping custom slots |
| x_axis_labels_compact_and_roomy_regressions | Five centers over 100 with 56/6 keep only 0 Left, 14/4 keep all Center. Over 340 keep all 56/6. Check 120 capped to 80, skip zero, missing widths, Right, exact gap, reversed centers |
| donut_ring_geometry_guards_and_stroke_clamp | Invalid bounds, 100×80 at (10,20) centers (60,60), stroke 60 capped to 80*.48. Include tiny side and nonfinite stroke |
| donut_arc_cubics_counts_and_radial_accuracy | Quarter steps 0..4, progress 1.5, negative and NaN, full midpoint error < .001*radius. Check threshold neighbors, invalid parameters, huge start and all controls |
| threshold_classification_and_health_inversion | At and just above 15/35/65, 0/100, bad inputs, (50,20,10), mixed nonfinite stops, 80→20 and inverted NaN→100 |
| place_floating_tooltip_right_flip_and_clamp | Right x=66, flipped x=154, y=132. Include exact fit, top clamp, negative origins, oversize and invalid fields |
| tooltip_layout_fits_in_plot_and_fits_in_viewport | Two rows fit plot, nine with 160 header escape 120×158 plot into 480×360 with margin 8. Check plot-first priority and equality |
| tooltip_layout_width_induced_wrapping_rows_only_regression | Five rows [1,1,3,1,1] yield height 163, box 104×142 and RowsOnly 93. Check width-only overflow separately |
| tooltip_layout_pinned_overflow_whole_panel_regression | Eight footer lines give WholePanel 126 and scroll_rows. Check exact pinned cutoff and Some(0) |
| tooltip_layout_tall_12_series_rows_only_and_helpers | Twelve rows scroll, stack at 60 but not 40 with inner 84, 150/80 wraps to 2. Check empty rows, mismatched counts, minimum inner 1, overflow and invalid ratios |
| resolve_tooltip_pointer_and_bridge_corridor_all_directions | Bridge [110,126] beats plot, tooltip keeps, plot tracks, outside/NaN dismiss. Check left/below/above, overlap, touching, diagonal, invalid bounds and inclusive corners |

Compare field-by-field including lengths, order, option presence, enum rank,
string bytes and float bits (NaNs by class). Feed raw float bits through
the independent oracle to retain signed zero and infinities. Investigate
same-host libm discrepancies separately from geometric tolerance assertions.
Run the same corpus in checked and speed builds. Track allocations on cold
and repeated dense layouts and labels, require zero growth within warmed
capacity, verify failure cleanup at each reserve and independent owner
lifetimes. Measure repeated large ragged layouts, label selection, last-slot
hits and tooltip rows in speed mode with consumed results and recorded sizes.
Report timings and allocation counts separately from proof coverage.

## Verification handoff

Design only. No native package, tests or Lean file delivered in this step.
After implementation run from repository root in the foreground with the
existing toolchain and Raven binary. Capture each exit status beside its
complete log path. An interrupted or partial log cannot pass.

```sh
mkdir -p .raven
mise exec -- odin test odin/charts -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/charts-test >.raven/charts-test.log 2>&1
mise exec -- odin test odin/charts -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/charts-speed >.raven/charts-speed.log 2>&1
mise exec -- .raven/raven lean prove odin/charts/proofs/Charts.lean >.raven/charts-proof.log 2>&1
```

Coordinator runs the independent oracle and `mise run test` after integration.
Keep generated binaries, logs and samples under .raven.
