# Drawing window layout with Gekko

## Contract for review

For every pair of binary64 inputs, preserve the result of the frozen Darwin
`emaki_drawing_window.layout_compute(w, h: f64) -> Layout` and every query
on that value. The only intended behavioral change inside the package is who
places the controls. Gekko owns line breaking, placement and vertical flow.
Emaki owns the logical size domain, control order, residual extents and hits.

Keep the entire public surface, including constants, `Ctl` order and widths,
`Box`, `Layout`, validation predicates, actions and state helpers. Preserve
`layout_hit` (including the control returned on a miss), `layout_in_canvas`,
`box_contains`, `cell_center` and `canvas_bounds`. The latter keeps its existing
optional f32 conversion even if a positive f64 extent rounds to zero in f32.
Do not round the layout to controller precision.

`host_resize_apply` in `host.odin` calls the function with logical dimensions
and dispatches its bounds. `toolbar_fill` in `toolbar.odin` paints visible cells
from that same value and clips to the bar. Host pointer handling and
`smoke.odin` use the same boxes. Cell hits precede paint clipping, so a visible
cell can be hit below a very short viewport. Leave those callers untouched.
There is no new transition, cache, renderer, Quint model or runtime Lean ABI.

## Input and failure order

1. Start with a zero result and copy both raw size components before any
   arithmetic. Return it immediately if either dimension fails `size_ok`.
   Each must be finite and in (0, 10,000,000]. Preserve signed zeros and quiet NaN
   payloads in size. Do not apply window minimums or host pixel limits here.
2. Only then construct the request below. Require diagnostic code `.None`
   before calling `layout.view`, then require exactly 21 published entries.
   On an unexpected failure return the size-only invalid value. Never consume
   partial results or retry with hand placement. Such a failure on valid input
   is an invariant violation and must fail comparison.
3. Publish a complete valid value even if all controls are invisible or the
   canvas is empty. Neither condition invalidates the layout. Invalid layouts
   have no hits or bounds. Keep `point_ok` independent of size validation.
   The host accepts finite coordinates with absolute value at most 1e7,
   including zero and negative values. Do not add a pointer filter to hits.

## Implementation map and lifetime

Change only the import and compute path in `odin/drawing_window/layout.odin`.
Add `import layout "../../vendor/gekko/layout"`. Keep any new helpers and
indices file-private. Use the public API directly, without samples, UI
nodes, a new package or a second dependency pin. Follow the Emaki tree in
`vendor/gekko/layout/design.md`, section “Independent acceptance fixtures”.

Use three disjoint local arrays of `5 + CTL_COUNT` elements of types
`layout.Node`, `layout.Work` and `layout.Result`. The backing storage costs
21 times the sum of their element sizes. Initialize unused node fields to
defaults. Use these indices in increasing order.

| Index | Parent | Node and sizing |
| --- | --- | --- |
| 0 | −1 | Auto Column, Stretch, no gap, assigned viewport |
| 1 | 0 | Auto Column, Stretch, all four insets 8, gap 6 |
| 2 | 1 | Auto Row, wrap enabled, gap 6, Start alignment |
| 3 | 1 | Status Leaf, auto width, explicit height 24 |
| 4 | 0 | Canvas Leaf, zero intrinsic size, auto axes, grow 1 |
| 5 through 20 | 2 | One Leaf per control in enum order, explicit x from `ctl_cell_width`, explicit y 30 |

The earlier-parent rule permits interleaved subtrees. All 16 leaves
participate, including those wider than the available line. Widths in order
are six 56s, three 74s, four 68s and three 54s. Use origin zero, primary X,
scale **1** and viewport dimensions `S(w), S(h)` where
`S(d) = max(1, floor(d))` in f64. Apply floor before Gekko quantizes.
Use `layout.publication_make` over the result array and one
`layout.update(request, work[:], &publication)`. All borrows end in this
call path. Return only copied values. No allocator, dynamic arrays, retained
slices, globals, device resources or per-call heap activity.

Read only `Result.logical` and `Result.line`. Convert ticks by exact
`f64(ticks) / 256`. Use all four placed fields of each cell. Rows are one
plus the final control's line. Take status left, top and height from status,
toolbar height from the inset column's placed bottom and canvas left and top
from canvas. Require the column bottom to equal canvas top in tests. Keep
these f64 expressions in the original order.

| Output | Rule |
| --- | --- |
| Visibility | cell left + cell width ≤ raw w, regardless of h or right inset |
| Status width | max(w − 2 × MARGIN, 0) |
| Canvas width | w |
| Canvas height | max(h − toolbar_h, 0) |
| Canvas validity | h − toolbar_h > 0 and w > 0 |

Never use snapped edges, quantized residuals, f32 intermediates, or a loop
that computes row breaks or accumulates cell positions in production.
A fractional height above the toolbar can yield positive raw area even
when the placed canvas has zero height.

## Arithmetic and proof correspondence

Use one file, `tests/drawing-layout/Adapter.lean`, containing the definitions,
theorems and executable `main`. Import only standard Lean modules. The path
component with a hyphen never appears in a module import. Audit and execute
the same bytes, with `main` calling the proved definitions directly. Use exact naturals for ticks and a positive common
denominator D for raw dimensions N/D (binary64 values are dyadic). Avoid a
fixed denominator that discards immediate neighbors. Prove the following
universally, then instantiate for the control widths and limits.

* For 0 < N ≤ 10⁷D and D > 0, q = N / D by integer division satisfies
  qD ≤ N < (q+1)D. For every integer threshold T ≥ 2,
  T ≤ max(1,q) iff TD ≤ N. Show strict failure below, success at equality
  and above, and why the surrogate cannot create a fit. Show S in [1,10⁷],
  quantization of S gives 256S and conversion back is exact. The largest
  viewport is 2,560,000,000 ticks, so use i64 throughout.
* For any nonempty contiguous run let L be its width sum plus 6 per
  internal gap. Adding a nonfirst leaf fits precisely when
  256L ≤ 256 × (S(w) − 16) with saturating subtraction, equivalently
  (L+16)D ≤ N. The first item always starts a line, including overflow.
  Apply this equivalence to the same prefix at each extension. Equal
  prefix decisions give identical line starts. In the frozen f64 comparison
  the candidate right edge is integral. Near each relevant tie subtracting
  8 is exact (same or finer binary spacing), and far from the tie monotonicity
  preserves the decision. Test the machine arithmetic separately.
* Given r nonempty lines, 1 ≤ r ≤ 16, prove row height
  30r + 6(r−1), status top 8 + 36r and column bottom 40 + 36r
  from the insets, gaps and status height. Shortage never shrinks fixed
  children. The largest bottom is 616. Even an overflowing cell ends no
  farther right than 8 + 1082. All placed edges fit Gekko's 2²⁴ point
  and scale-1 pixel bounds, including canvas bottom max(S(h), bottom).
* For an integral placed right edge E prove visibility iff ED ≤ N.
  For raw height H/D and bottom B prove positivity of the truncated
  residual H − BD iff H > BD. Include equality and zero residual, and
  the analogous status clamp at width 16. Account for raw positive width
  even below one tick. The proof concerns exact decisions and arithmetic.
  IEEE rounding of residuals, Odin code, Gekko internals and host behavior
  remain native comparison obligations.

Emit keyed vectors from those Lean functions for below/equal/above fits,
visibility, row counts and vertical extents, including narrow, sub-tick,
fractional and maximum cases. Use exact representable inputs for direct
residual comparisons or round the exact difference once to binary64.
Join by case and control against actual Odin output, including the affected
cell's line or coordinates, visibility, status, toolbar, canvas and validity.
Use reachable row prefixes for observed fit checks. Test arbitrary segment
lemmas separately when a prefix is unreachable. Require exact key sets and
field equality, never just successful evaluation or matching counts.

Require these declarations in namespace `Adapter`. In addition to Raven's
module audit, have check.py append independent, fully typed Lean
`example` checks and `#print axioms` for each name to a private copy and
compile with warnings fatal. Each example must apply the named theorem
at the required general type, with no extra assumptions. Verify theorem
declarations and reject missing results, vacuous statements and placeholders.

| Required theorem | Obligation and corresponding native check |
| --- | --- |
| `floor_bounds` | Division sandwich and surrogate range for valid inputs, including sub-tick and maximum vectors |
| `threshold_iff` | For every integer T ≥ 2, S ≥ T iff N ≥ TD, tested on both sides and at equality |
| `ticks_exact` | Nearest-tick conversion of S equals 256S and divides back to S, checked through logical origins and spans |
| `fit_iff` | For positive L on an occupied line, saturated inner tick fit iff N ≥ (L+16)D, checked by line changes and cell positions |
| `flow_edges` | For 1…16 rows, derive row extent, status top and toolbar bottom from the tree, checked against status and canvas origins |
| `edge_bounds` | Bound cell, column and growing canvas endpoints within scale-1 precision under the stated run, row and viewport bounds, checked at extreme dimensions |
| `visible_iff` | Logical right tick edge 256E fits the raw width iff ED ≤ N, checked against visibility even on overflowing lines |
| `residual_iff` | For any integral cutoff B, truncated numerator is zero iff H ≤ BD and positive iff H > BD, instantiated at 16 and each toolbar bottom for status and canvas |

## Independent comparison and test matrix

Preserve the original bytes in `tests/drawing-layout/fixture/layout.odin`
before editing production. Both inspected sources had SHA-256
`9c4afd0da02cd25f626dd9283e78ebcbb919d0cba8cf3dd6eb4e02cf3c9cd354`.
Check this literal digest before staging. Keep the checked-in fixture
byte-for-byte unchanged. Odin dev-2026-12 requires unique package names
even with import aliases. For a single comparison driver, write a private
`<run>/mirror/fixture/layout.odin` changing only line 2 from
`package emaki_drawing_window` to `package emaki_drawing_window_ref`.
Require the original declaration at that line, preserve line endings and
verify the staged bytes before each build by reversing that one change
and requiring byte equality with the hash-checked fixture. Record both
digests. Symlink sibling `mirror/drawing` and `mirror/drawing_input` to
the same checkout packages used by production. Import this reference
alongside exactly one production variant per build. Compare fields by value
and enum ordinal across distinct types. Never source expected values from
current layout, git history, an existing .raven tree or shared placement
helpers. Generate stimuli from independent constants. Compare raw f64 bits
including invalid sizes, every cell and flag, rows, all status and canvas
fields, toolbar, both validity flags, centers and optional bounds. No epsilon.

For **every** width and height threshold T below, generate centers
`T + δ` for δ in {0, ±1/256, ±1/512, ±0.5, ±0.25}. For each center
include its immediate binary64 predecessor, the center itself and its
immediate successor. Keep coverage by threshold and offset even when
inputs coincide. The half-tick ties catch rounding before floor, especially
just below a fit. The half- and quarter-point ties exercise pixel rounding
at scales 1 and 2. All decisions still use logical inputs.

| Group | Required observations |
| --- | --- |
| Dense sweep | Every integer width 1 through 1200 and quarter offsets 0, .25, .5, .75 at heights 1, 240 and 720. Include 1100×720 (one row, top 76) and 360×240 (four rows, top 184, height 56). |
| Width decisions | Enumerate all 136 contiguous runs, 104 distinct L values. Probe L+16 for fit and L+8 for visibility, including singletons, and width 16 for status. Use the full offset and neighbor set for each. Include 1098, 61/62, 63/64, 71/72, 75/76 and 81/82. Check the full resulting layout even when the run is unreachable. |
| Height decisions | Cross directed widths with the full offset and neighbor set at every 40+36r for r=1…16. Record reachable rows and both sides of each actual canvas start. |
| Domain | Vary each axis independently and together. Include ±0, negatives, quiet NaNs with distinct signs and payloads, ±infinity, smallest positive subnormal, 1e−6, neighbors and ties at 1/512, 1/256, 1, 2²³, 2²³+1 and 1e7, plus huge finite invalid values. Check 1e−6×720 has a valid canvas. |
| Hits | Compare both implementations on identical points from frozen boxes. For every cell, including invisible ones, and canvas, probe centers, corners, each edge and its adjacent f64s with the other axis inside, gaps, status, empty and clipped cases. Use computed x+w and y+h. Require inclusion at left/top and exclusion at right/bottom for nonempty visible boxes. Compare both hit results and `point_ok` on each axis at ±1e7 and neighbors, signed zero, nonfinite and out-of-range coordinates. |
| Display | Exercise real headless resize at both scales with matching pixel counts. Include default, narrow and 360×240 windows, fit and visibility probes near 1098 and 1090, and heights around the corresponding canvas starts. Compare each scale to the frozen logical result and to the other scale. |

Keep Darwin `#+test` siblings self-contained so plain `odin test
odin/drawing_window` can compile them without fixture imports, extra
`-collection:` flags or a pre-existing .raven tree. Assert the explicit
default and narrow geometry above, scale-independent logical equality
after `host_resize`, and `metrics_ok` limits (pixel axes 1…16384 and
pixel/logical ratios 0.125…8 inclusive). Include the allocation test below.
Use a direct public Gekko control on each axis at scale 2. Require success
at 2²³ and `.Precision_Range` with unchanged publication at 2²³+1 and 1e7.
Check direct quantization below and at 1/512 (zero and one tick). Require
Emaki to retain valid raw sizes in all these cases through `layout_compute`.

Only the external comparison driver imports the staged fixture. Use
`host_make_demo`, defer `host_free` on success, copy `HEADLESS_METRICS`,
set logical dimensions, scale and rounded pixel counts and require valid
metrics. The demo starts at 1100×720 at scale 1. For each size run scale 2
then scale 1, so even the first default case changes the scale. In both
test suites require `!metrics_same(h.metrics, m)` before each counted
`host_resize(nil, h, m)`. Changing only the revision skips layout.
Require `!h.failed`, `h.have_metrics`, matching metrics including revision
and a `layout_rev` increment of exactly one. In the driver compare stored
layout, hits and bounds to the fixture at both scales. Keep out-of-range
host sizes in the direct API suite.
Never open a window or device or pass display scale to production layout.

## Verification and evidence

The implementation entry point from the checkout root is
`mise exec -- python -B tests/drawing-layout/check.py`. Keep new tests in
`odin/drawing_window/layout_gekko*_test.odin` and all other support under
`tests/drawing-layout/`. This document specifies acceptance, with no test
pass claimed.

1. Create a unique run directory under .raven. Set ODIN_BUILD_ROOT beneath
   it, resolve `python3 -B scripts/odin_paths.py` before changing HOME and
   make a private run.XXXXXXXX there for TMPDIR, TMP and TEMP. Clean only
   that temporary directory. Keep logs, binaries, proof products, vectors
   and isolated copies under the unique run. Use foreground processes and
   wait for terminal status. Avoid shared output names and installation.
2. Check the fixture, exact direct import, public update call and use of
   published results. Build the production package with `odin build
   odin/drawing_window -build-mode:obj -out:<run>/entry.o
   -export-dependencies:json -export-dependencies-file:<run>/deps.json`.
   Parse and canonicalize `source_files` (the package helper prints only
   directories). Require the actual `vendor/gekko/layout/layout.odin` and
   production `odin/drawing_window/layout.odin`. Apply the equivalent of
   `--forbid-tests-under odin/drawing_window` to reject local `*_test.odin`
   and verify every new sibling carries `#+test` before its package line.
   Reject sources beneath `vendor/gekko/layout/scene`, `vendor/gekko/layout/bench`,
   `vendor/gekko/layout/replay`, `vendor/gekko/ui`, `vendor/gekko/gputest`
   and `tests/`. Pinned Odin dev-2026-12 can include untagged upstream
   `odin/drawing_input/{differential,input}_test.odin` and
   `vendor/gekko/layout/{independent,layout,oracle,support}_test.odin`.
   Other untagged tests occur under `vendor/gekko/{gpu,metal,paths,window}`.
   Record those upstream sources separately. They are outside the local
   test exclusion and edit scope. Keep the forbidden subtree checks intact.
3. Build `odin build vendor/raven/cli -out:<run>/raven`. Use absolute run
   paths. From the checkout root resolve `lean_root` with
   `mise where github:leanprover/lean4`. Require a successful lookup and
   an executable `<lean_root>/bin/lean`. Prepend `<lean_root>/bin` to
   `PATH` and set `RAVEN_TOOL_LEAN=<lean_root>/bin/lean` for all proof,
   audit and vector processes. Log the absolute compiler path and
   `<lean_root>/bin/lean --version` output and require version 4.36.0
   before proceeding. Bare `lean` under mise can resolve to Homebrew's
   elan shim. Stage a digest-checked copy of Adapter.lean in
   the run directory and link its `lean-odin` directory to the checkout's
   audit tools. Run from that private working directory so the auditor's
   relative `.raven/audit` stays private too. Set `RAVEN_LEAN_SRC=.`,
   `RAVEN_LEAN_OLEAN=<run>/olean` and `LEAN_PATH` to that private output.
   Require `<run>/raven lean prove Adapter.lean` including fatal warnings
   and `lean-odin/audit_axioms.py axioms` kernel replay. Reject unsafe
   declarations, code replacement attributes (`implemented_by`, `extern`,
   `csimp`) and axioms beyond `propext`, `Classical.choice`, `Quot.sound`.
   Compile the appended checks with `<lean_root>/bin/lean -DwarningAsError=true Checked.lean`,
   then execute the unchanged file with
   `<lean_root>/bin/lean -DwarningAsError=true --run Adapter.lean`.
4. Run native `odin test odin/drawing_window` twice, once with `-debug`
   and once with `-o:speed`. Give each a unique `-out` and pass `-vet`,
   `-define:ODIN_TEST_TRACK_MEMORY=true`,
   `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and
   `-define:ODIN_TEST_NAMES=<qualified_csv>` as compiler arguments in
   both modes. Use a fixed nonempty allowlist of fully qualified names
   covering the new tests and existing headless layout and resize cases.
   Pass `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true` in both modes.
   Require the reported `[emaki_drawing_window.<name>]` test names to
   match the distinct allowlist exactly and the `Finished N tests` count
   to equal its length, with all tests successful. Reject any
   `No test found for the name:` diagnostic even on exit 0. Unfiltered tests include
   `gpu_test.odin`, which opens a device. Exclude that path and the
   GPU-dependent aggregate `mise run test` from this headless check.
   Measure repeated compute calls with counting allocators for both
   context allocators, outside setup and assertions. Require zero allocation
   and resize requests, including balanced temporary allocations.
5. Run the complete frozen comparison and Lean join. After all healthy
   checks, compile and pass a clean isolated copy with the same comparison
   driver. Use a dedicated `math.floor(w)` site distinct from `math.floor(h)`
   in production. In a second copy require exactly one match for the former
   and replace it with `math.ceil(w)`. Verify that single source difference.
   Require compilation success and a specific semantic mismatch at the
   predecessor of 1098 with h=720. The frozen Save wraps to (8,44) on
   row two, while the mutant keeps it on row one. Run that witness first.
   Require the designated mismatch record and expected comparison failure
   status. A crash, timeout, missing match, unrelated failure or survivor
   fails the check. Never mutate working files.
6. Record commands, final exit statuses, complete log paths, source hashes,
   selected tests, mode, allocation counts, case and hit counts by group,
   scale, threshold coverage, theorem audit, vector counts and mutant witness.
   Report first disagreement with inputs, field, index, expected and actual
   values. Require complete end markers and independently expected case
   sets, rejecting empty, missing, duplicate, skipped or truncated output.
   Fail closed on any unexpected command error or absent proof, comparison
   or log. Record blocked checks as unverified.
