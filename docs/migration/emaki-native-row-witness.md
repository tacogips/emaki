# Combined Emaki release · native row witnesses

Design for review. The reported 129-test run failed at
`sized_native_test.odin` lines 470 and 522. Both expectations conflict with
the source contracts below. No production discrepancy found for these inputs.

## What the sources establish

Rust references use the handoff index pin
`6937479572a8e8fa83aecd514469fa73a44d409d` and line numbers in
`ODIN-HANDOFF-richgeometry-1.md`. Odin references are under `odin/rich_layout`.

* Rust `layout.rs` (98–153) and `rows.odin` (343–369) close a source run
  before whitespace or an explicit cut. Only non-whitespace opens a run.
  Rust `row_geometry.rs` (530–613) and `geometry.odin` (215–221, 319–383)
  flag an existing run for a present, valid mark when
  `mark.start < run.end && run.start < mark.end`. Touching fails. A mark
  does not itself split a word. Targets omit composing runs (`clip.odin`,
  91–125). Stops and glyphs iterate source boundaries independently.
* Rust `text_rows.rs` (1117–1155, 1303–1321) expands to the next four-column
  stop and maps source ranges to display spans. Odin `build.odin` passes
  composition to geometry and emits marked rectangles separately (980–1006,
  1205–1227). Thus a marked tab retains its entire advance.
* Rust `sized_shape.rs` (828–840) keeps base height without size overrides.
  For plain left-aligned unwrapped text, `build.odin` (264–279, 425–430,
  773–795, 958–992) uses viewport width, x = viewport.x and initial
  y = viewport.y − scroll_y. Rebuilding at (left,10) with zero scroll
  puts line one at y=10 and line two at the exclusive bottom 30. It also
  moves the first glyph to left. This explains the single visible row.
* Rust `layout.rs` (117–135, 238–283), Odin `build.odin` finalization and
  `clip.odin` (45–86, 130–185) intersect rows and runs independently,
  retaining positive areas. IME takes the first visible matching row,
  clips its y extent and clamps the union of overlapping glyph edges to
  the viewport horizontally. A touching IME edge can have zero width.

These rules agree with Rust's shared-map, wrapped clipping and IME tests
(647–677, 316–436), Odin `layout_contract_test.odin` (27–140),
`regression_test.odin` (435–485), `independent_test.odin` (202–212)
and `design.md` (337–360). Native offsets still require execution.

## Acceptance after approval

Keep both test names and annotations. Use `native_test.odin`'s
`test_options(2000, false)` (16 pt, height H=20, width W=400 from viewport).
For each ASCII display string obtain its own `ct_witness_offsets` array D,
check success and length including the end. With input x=0 define
`X(i) = floor_at(0,D[i])`. A run spanning display indices i..j has
x=X(i) and width `max(1,floor(D[j]−D[i]))`. IME floors each edge separately.

### marked_tab_span_matches_direct_coretext_offsets

Build `a\tb` marked [1,2). Require one row and six offsets for `a   b`.
Source boundaries 0,1,2,3 map to display 0,1,4,5. Require exactly four
ordered IME stops with those source offsets and X values, and three glyphs
with consecutive source ranges and both corresponding X edges. Require one
marked rectangle at y=0 of height H with left D[1], right D[4] and positive
width D[4]−D[1], each float comparison within 0.05 pt.

Require exactly two runs [0,1) and [2,3), with the above boxes at y=0,
height H. Both flags must be false. Rebuild the same text marking [2,3)
alone. Require the same two exact boxes and flags false, true, hence exactly
one composing `b` at X(4) with positive width from D[5]−D[4]. Check targets
with block start zero in both cases, exactly `a,b` then only `a`, including
bytes and boxes. Neither case may produce a tab run or target.

### partially_clipped_lines_match_direct_coretext_edges

Build `ab\ncd\nef` once with viewport (0,0,W,H) and scroll H/2. Require
three raw rows at y=−10,10,30, each W by H. Require exactly lines 0 and 1
visible, with source ranges [0,2), [3,5). Their vertical spans are
[0,10) and [10,20) by max of tops and min of bottoms. Require full visible
row width W at x=0 and exactly one non-composing run per visible row with
matching bytes, same clipped y and height, and x and width from that
line's own direct offsets for `ab` or `cd` (indices 0..2).

Pass all three **raw** visual rows to `clip_rows` with a separate window
(L,0,4,H), L=X(1) of `ab`. Keep the page fixed. Require the same two
identities and vertical spans, row x=L and width 4. For each line let
A be its predicted run x and B=A+predicted width. Require one surviving
run with unchanged bytes and flag, x=max(A,L), width=min(B,L+4)−x > 0,
and exact clipped y and height. Query `ime_bounds` on all raw IME rows
for each visible range. Require success with x=max(X(0),L),
width=min(X(2),L+4)−x > 0 and the independently calculated vertical span.
Also check the wide viewport for the full IME edges and require [6,8)
to miss in both windows. Never use production intersection, actual rows,
runs or IME results to compute expectations.

## Review and verification

Limit later edits to these two bodies in `sized_native_test.odin`. Preserve
the prefix byte-for-byte, including the stale preceding comment. Explain
the correction inside the test. Keep production, gates and parity unchanged.
Fail before returning on setup, count or measurement errors. Finish using
borrowed views before rebuilding. Destroy owned clipped rows with
`visual_rows_destroy`, free targets and offset arrays, and defer plan and
workspace cleanup. Never free borrowed slices.

Coordinator checks scope and diff, then runs the named pair with bad-memory
failure enabled in both `none` and `speed`. Require “Finished 2 tests in”
in each complete log. Require both `test:rich-layout` and `verify:text-cache`
to finish with full coverage against the reported 129-test baseline for
the latter. Record each exit status and complete log path. Reject missing,
skipped or truncated results. Report any production disagreement separately.
