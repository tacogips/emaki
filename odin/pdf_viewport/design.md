# PDF viewport design

This is the design contract for a later Odin dev-2026-12 implementation on macOS Metal. No package code or proof is delivered in this step.

## Reviewed scope and ownership

- Emaki `6937479572a8e8fa83aecd514469fa73a44d409d`, under `crates/emaki-pdf-gpui/src/`, defines the ten constants, geometry record, twelve functions and seven tests in `viewport.rs`. Include `reader_view.rs` lines 57–59 and the LOD assertion in `reader_lod_and_quad`. The helper depends only on binary32 arithmetic. Reader visibility, polygon construction and the reader's separate inline aspect calculation stay outside this port.
- Bukko `de61b84:src/ui/pdf_render.rs` supplies consumer checks for inclusive prefetch, fallback pruning, page bounds and scrollbar placement. Expose pure page bounds and a per-page pruning decision. The caller builds the heightmap, selects visible pages, plans keys, handles input, owns images and performs eviction. No cache, drawing, Metal calls, GUI objects, state machine or runtime Lean dependency.
- Use `../heightmap` as implemented in `heightmap.odin` and documented in its `design.md`. Borrow a non-nil initialized map without concurrent mutation. Caller owns storage from `heightmap.init` through `heightmap.destroy`. Never copy the map, rebuild prefixes or change its revision. Widen page indices to `uint` at query sites. Borrow slices and strings read-only for one call. Return values own no references.
- No allocator, temporary collection, sorting or retained state. One pass over visible pages, constant extra space. Map operations take a constant number of O(log(B+1)) queries for B sparse entries. All other calls take bounded work, including exact comparisons with fixed key literals.

## Coordinator interface

Proposed public declarations in package `pdf_viewport`, importing `"../heightmap"`. Pair each optional result with its trailing presence flag. On absence return a zero payload and false. For an absent input ignore the entire payload. A present zero, NaN or (0,0) remains present.

```odin
PAGE_BASE_WIDTH: f32 : 600
PAGE_GAP: f32 : 16
MIN_ZOOM: u32 : 25
MAX_ZOOM: u32 : 400
ZOOM_STEP: u32 : 25
FIT_WIDTH_HORIZONTAL_PADDING: f32 : 32
MIN_SCALE_FACTOR: f32 : 1
MAX_SCALE_FACTOR: f32 : 3
MAX_RASTER_EDGE_PX: f32 : 4096
BASE_PDF_DPI: f32 : 72

ScrollbarGeometry :: struct { thumb_top, thumb_height: f32 }
PageWindow :: struct { first, last: u32 }
Bounds :: struct { x, y, width, height: f32 }

clamp_zoom :: proc(pct: u32) -> u32
effective_render_dpi :: proc(base_dpi: f32, zoom_pct: u32, scale_factor: f32) -> f32
fit_width_zoom :: proc(viewport_w: f32) -> u32
page_lod_width :: proc(display_w, scale: f32) -> u32
retina_page_width_px :: proc(logical_w, logical_h, scale_factor: f32) -> u32
keep_window :: proc(visible_pages: []u32, page_count: u32) -> (window: PageWindow, ok: bool)
last_rendered_retain_window :: proc(keep: PageWindow, has_keep: bool) -> (window: PageWindow, ok: bool)
scroll_limits :: proc(hm: ^heightmap.Heightmap, start, end: u32, viewport_h: f32) -> (low, high: f32)
scrolled :: proc(scroll_y, delta, low, high: f32) -> f32
clamp_scroll_x :: proc(scroll_x, page_width, viewport_w: f32) -> f32
key_scroll_delta :: proc(key: string, shift: bool, viewport_h: f32) -> (delta: f32, ok: bool)
scrollbar_geometry :: proc(scroll_y, low, high, viewport_h: f32) -> (geometry: ScrollbarGeometry, ok: bool)
key_page :: proc(key: string, page, page_count: u32) -> (target: u32, ok: bool)

// Pure Bukko consumer helpers
page_bounds_for :: proc(hm: ^heightmap.Heightmap, zoom: u32, scroll_x, scroll_y: f32, page: u32, view: Bounds) -> Bounds
should_prune_last_rendered :: proc(page: u32, keep: PageWindow, has_keep: bool) -> bool
```

## Reviewed invariants

### Page arithmetic

Let M = 4294967295. Use guards or widened arithmetic before narrowing. Saturating subtraction floors at zero and saturating addition caps at M.

1. Empty input or count n = 0 gives no keep window. Otherwise set m = n−1. After each nonempty prefix, track the minimum a and maximum b of its indices individually capped at m. Extending the prefix by one capped value preserves the extrema by min and max. This equals capping the Rust extrema after scanning. Return inclusive [sat_sub(a,1), min(m,sat_add(b,1))]. Every capped page and each valid immediate neighbor lies inside. Gaps remain included. Bukko requests visible pages in input order, then missing indices in ascending window order. Capping here does not validate the caller's visible list.
2. Retention maps presence unchanged and expands both endpoints independently to [sat_sub(first,2), sat_add(last,2)]. Apply no document cap or endpoint reordering, even for arbitrary reversed inputs. Prune iff retention is absent or the page lies strictly outside either endpoint. The predicate takes the original keep window, expanding once. Filtering ascending keys preserves eviction order.
3. Exact lowercase `pageup` succeeds iff page > 0 and returns page−1 regardless of count. `pagedown` succeeds iff page < M and page+1 < count. Return that successor. All other keys yield absence. Only claim both directions stay in range when the starting page is valid.

### Binary32 evaluation

Evaluate each operation in f32 in the order below. Disable reassociation, fast math and multiply-add contraction. Preserve subnormals, signed zero and overflow. Rust min/max select the numeric operand for a single NaN. Match the pinned target for equal signed-zero ties. Clamp uses ordered comparisons and preserves an unordered input. Float-to-u32 casts truncate toward zero with NaN and negatives mapped to zero and positive overflow saturated to M. Guard unsafe conversions explicitly.

- Clamp integer zoom inclusively to [25,400]. For DPI and Retina only, finite scale clamps to [1,3], otherwise use 1 even for positive infinity. DPI uses finite positive base or 72, then `(base * (f32(clamp_zoom(zoom_pct)) / 100)) * scale`. Overflow may produce infinity.
- Fit returns 100 for any nonfinite width. Otherwise compute `round((max(viewport_w - 32, 1) / 600) * 100)` with halfway cases away from zero. Clamp to [0,400], cast to u32, then clamp zoom.
- Raw LOD casts `clamp(ceil(display_w * scale), 1, 4096)`. Leave raw inputs unchanged. NaN product yields 0. Retina sanitizes each dimension independently to finite max(value,1) or 1 for nonfinite. For resulting w,h compute `cap = 4096 * min(w / h, 1)`. Return `max(1, min(page_lod_width(w, scale), u32(max(cap, 1))))`. Truncate the cap. The width floor can prevent an extreme portrait aspect from satisfying a geometric long-edge bound.
- Define S(i) by `heightmap.line_start(hm, uint(i))`. For half-open [start,end), return `low = S(start)`, `high = max(S(end) - viewport_h, low)`. Keep raw viewport height, reversed ranges and extrapolated indices. The real map uses default text height outside the count and includes all earlier sparse corrections in S.
- Bukko stores the gap in each slot. Use `w = (600 * f32(zoom)) / 100` without zoom normalization, `h = max(heightmap.text_height(hm, uint(page)) - 16, 1)`, `top = S(page) - scroll_y`. Return `((view.x + (view.width - w) / 2) - clamp_scroll_x(scroll_x, w, view.width), view.y + top, w, h)`. Use slot start even with above spacing. View height does not clip the page.
- Horizontal limit is `max((page_width - viewport_w) / 2, 0)`. Return positive zero for zero limit, otherwise clamp x to ±limit. For y and delta d > 0 return `max(y - d, low)`. Otherwise return `max(min(y - d, high), y)`. Downward movement cannot reverse an overshoot for ordered finite inputs. Upward movement may remain above high.
- Key step is `max(viewport_h * 0.85, 80)`. Page keys give positive step for `pageup`, negative for `pagedown`. `space` gives negative step unless shifted. `up` and `down` give +80 and −80. Ignore shift except for space. Unknown strings yield absence.
- Let span = high−low and v = viewport_h. Return absence exactly when span ≤ 0 or v ≤ 0. NaN fails those comparisons. Otherwise compute track = max(v−8,1), height = clamp((v/(span+v))*track,min(24,track),track), progress = clamp((scroll_y−low)/span,0,1). Return (4 + progress*(track−height), height). For ordinary finite geometry the thumb fits the padded track. A tiny viewport can have zero travel.

## Raven proof obligations

Plan a standalone `proofs/Viewport.lean` following the heightmap package convention. Use Nat with explicit u32 bounds, saturating operators, Option and a list model. No sorry, admits, new axioms or native exports.

- Prove the prefix extrema invariant by induction, absence equivalence, ordered keep endpoints below n, coverage and tight clipped one-page expansion. Prove retention saturation and containment for ordered inputs. Do not assume retention ends below n.
- Prove pruning equivalent to complement of inclusive retained membership, including absence. Prove stable filtering partitions the original keys by occurrence and preserves ascending order in both outputs.
- Prove checked navigation success conditions and conditional target bounds, integer zoom bounds and the Retina integer result in [1,4096] given a truncated cap in that interval. For exact ordered arithmetic prove high ≥ low, downward monotonicity and centered horizontal bounds for a fitting page or clamped overflow. State the finite, nonnegative size assumptions explicitly. Lean does not establish IEEE behavior, map representation, memory safety or Odin equivalence.

## Acceptance matrix

Replay every assertion in each named viewport test. The examples below identify checkpoints and additional differential cases. Compare flags, integers and field order exactly. Compare non-NaN f32 results by bits including zero signs and infinities, NaNs by classification. Use the same input bits in both builds and the pinned Rust reference.

| Rust case or consumer | Required checks |
| --- | --- |
| zoom_is_clamped_and_keys_step_pages | 0, 100, 999 and both clamp edges, first/last, empty count, unknown key, pageup(1,0) present zero, pagedown(M,M) absent |
| effective_render_dpi_scales_and_clamps | 72 at 150% and 2 gives 216, invalid bases, zoom extremes, scale below/above limits, ±infinity, NaN, least subnormal and largest finite base |
| fit_width_zoom_computes_and_clamps_correctly | 632 → 100, 932 → 150, tiny and huge widths, all nonfinite widths, 635 → 101 and adjacent f32 values |
| reader_lod_and_quad and retina_page_width_clamps_scale_and_max_edge | Raw (3000,2) → 4096, fractional ceil, zero times infinity → 0, overflow, portrait 2400×3200 at 2 → 3072, landscape cap, fractional cap, extreme ratios and independently invalid dimensions |
| keep_window_and_eviction_bounds | Empty, count 0/1/M, both edges, out-of-range only, duplicates, unsorted [6,2,6] at 10 → [1,7], absent and reversed retention, saturation near M |
| Bukko pruning | Keys 0…8 and keep [3,5] prune 0 then 8. Absent keep prunes all 0…3. Check present [0,0] retains 0…2. Shared image draining belongs to the cache owner. |
| scrolling_respects_limits | Real map H=100, N=4, v=150 gives (0,250) and (200,200) for [0,4) and [2,3). From 300, −40 stays 300 and +40 gives 260. Include empty, reversed and extrapolated ranges, negative v, NaN delta and signed zeros. |
| Bukko page_bounds_for | H=100, N=4, text override 216 on page 0, above spacing 5 on page 1. View (10,20,500,600), zoom 100, scroll (90,16), page 1 gives (−90,220,600,84). Check gap floor, fit centering, zero zoom, missing page and unchanged revision. |
| horizontal_scroll_and_scrollbar_geometry | Both x limits, fit reset with NaN x, all keys with both shifts, step floor, invalid span/height, tiny track, overshoot, NaN presence. For low=200, high=1400, v=600 check low/mid/high against Bukko inverse within 0.01. |
| Borrowing and cost | Run repeated queries with allocation tracking after fixture construction. Require zero allocations, unchanged slices and map contents, no leaks after teardown. Exercise a sparse map and large count without enumerating the window. |

## Verification handoff

From the repository root after implementation, run in the foreground with the pinned tools. Capture complete stdout and stderr under the indicated paths and record each terminal exit status separately. Require exit 0 and complete logs for each check.

```sh
.raven/raven lean prove odin/pdf_viewport/proofs/Viewport.lean >.raven/pdf-viewport-lean.log 2>&1
mise exec -- odin test odin/pdf_viewport -vet -debug -o:none -out:.raven/pdf-viewport-debug >.raven/pdf-viewport-debug.log 2>&1
mise exec -- odin test odin/pdf_viewport -vet -o:speed -out:.raven/pdf-viewport-speed >.raven/pdf-viewport-speed.log 2>&1
```

All three checks are unrun in this design step. No exit statuses or verification logs exist yet. Coordinator owns the differential harness, task integration and full `mise run test`. Keep generated evidence and binaries under `.raven`.
