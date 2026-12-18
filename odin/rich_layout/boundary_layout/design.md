# Collect legal offsets once, measure styled rows as before

## Invariant

For every successfully prepared segment the paired lattice arrays contain exactly
the old uniform line's logical UTF-16 stops, in order, paired with the byte
offsets of the corresponding scalar prefixes in the **original display
segment**. This is the input to native_segment_begin after tab expansion and
before hard control replacement. Document coordinates still come from the
planner's expansion and source maps. Both arrays start at zero, strictly
increase together and end at their respective lengths. Empty text has one
pair (0,0). No visual ordering or monotonic x is assumed.

The pinned vendor/gekko/text/boundaries/design.md and its approved review
give the provider contract. In line.odin, build_stops calls native_boundaries
and caret_stop_units and stores each surviving unit unchanged. boundaries.odin
uses the same segmentation and filter. Given stable CF segmentation on the
same native string and success on both paths, this gives sequence equality.
Uniform x values, glyphs and fonts are never consumed here. Failures exclusive
to creating that discarded font or CTLine disappear with the operation.

## Production change after approval

Keep the Darwin rich_layout package, existing gt import and framework boundary.
No new public layout API, app logic, Metal, dependency or local grapheme rules.
Only replace the disposable line block in native.odin and extend Native_Probe
in cache.odin. Preserve these steps in order.

1. Release old segment handles. Build both scalar tables on validated display
   UTF-8, check run coverage with checked addition and fragment partition,
   clear lattice scratch and keep the empty fast path. Preserve the existing
   replacement of LF, VT, FF, CR, NEL, LS and PS by U+200B in native_text.
2. For nonempty input preserve line_init's pre-text checks on nf.base_size
   (finite, positive, at most gt.MAX_FONT_SIZE), then resolved nf.family
   (at most gt.MAX_FAMILY_BYTES, strict UTF-8). Return Invalid_Data, Overflow
   and Invalid_Utf8 respectively. Exercise exact limits and one over, including
   competing errors. Keep family picking, fallback and styled font resolution.
3. Count one actual boundary attempt immediately at gt.caret_boundaries(native_text,
   nf.allocator). Borrow native_text synchronously. On error no slice is owned.
   Use gekko_error unchanged. Allocation maps to Out_Of_Memory, Too_Large to
   Overflow, Invalid_UTF8 to Invalid_Utf8, Bad_Size, Bad_Input and Hard_Break
   to Invalid_Data, and inconsistent ranges or native failures to Native.
   The inclusive 2^24 Gekko byte limit applies after replacement. On success
   defer delete of the entire original slice with nf.allocator in a small scope
   ending before attributed layout. Count the actual release there. Never retain
   the slice in scratch or cache. Keep line_init counting only real line calls.
4. Require nonempty output, exact endpoints and strict order. Check each signed
   int against zero and total16 before uint conversion. Use unit_to_byte on
   the original tables and require byte_to_unit of the result to equal the
   input. Reject malformed output as Native. Push copied units and bytes,
   returning Out_Of_Memory on either failure. Partial scratch is inaccessible
   to consumers on error and cleared before reuse. Darwin int and CF.Index are
   signed 64-bit. Valid original unit totals never exceed original byte length.
   Keep checked growth and CF length checks. Never use replacement byte offsets.
5. Keep cf_text, apply_fonts, tracking, CTTypesetter, native_logical_stops,
   native_suggest_breaks and native_row intact. The styled full and range lines
   still supply metrics, run faces, clusters, advances and both CT offsets at
   every included lattice unit, including the existing secondary threshold.
   Preserve RTL logical accumulation, break snapping, row ownership and queries.

seg_prepare measures only misses and bypasses. capture_shape clones complete
tables, stops and row and retains handles. restore_shape copies back and
replays faces. A warm shape hit does zero boundary work even on a width
change. A warm layout hit also avoids new row shaping. Preserve ticket release
and candidate discard in seg_end. Failed measurement cannot publish a shape.
Cache-only capture or admission failure may bypass successfully. Completed
shapes can survive a later layout failure. build_with swaps only a complete
stage, preserving the prior plan and its borrows on any error.

## Proof and executable correspondence

BoundaryLayout.lean models a validated segment as a list of Unicode scalars.
For any prefix p, total bytes p and total units p are the two build_prefix
entries at its length. replacement proves equality of the native and original
unit totals for **every** prefix, including controls. For example the prefix
"a LF" has two original bytes and four native bytes, both with two units.

cut consumes each complete width that fits. This specifies count_le minus
one on the zero-based prefix table, including clamping at the end. Positive
widths, split_cut, shift and exact_cut give a prefix and exact recovery at
each scalar edge. round_trips proves both directions. project performs the
same inverse check as the lattice loop. scalar_alignment characterizes success
in both directions by an original prefix witness. endpoints includes empty,
interior rejects a surrogate midpoint and beyond rejects overrun. monotone
covers the flooring lookup on all naturals. strict gives strictly increasing
bytes for any increasing pair of accepted units, hence for every selected
subsequence. Gekko may omit scalar edges inside graphemes.

Lean assumes valid decoding and mathematical naturals. It does not verify
Odin's search, signed guards, allocator, provider, cache or Core Text. In a
fresh check.py run evaluate BoundaryLayout.vectors with the pinned Lean,
encode inputs losslessly as bytes or scalar numbers and distinguish none
from some 0. Match every input, row length and result in order for units
0 through native total plus one against the real production prefix and
checked projection used by the loop. Feed synthetic units directly to that
check so even scalar edges omitted by Gekko are exercised. Separately test
negative, missing endpoints, duplicates and reversed units. Reject stale,
empty, extra or truncated evidence.

## Finite replay

mapping.qnt fixes one admitted unwrapped segment "a😀b", stable options,
ample cache and a fresh workspace and empty plan per trace. Only op and
failAlloc drive the runner. Compare init and every post-state. invalidate
calls workspace_cache_clear while preserving the plan. build calls
build_commands. Arm the workspace allocator to reject the first allocation
inside boundary extraction only, using the boundary attempt counter delta
to identify entry. Disarm after the action even on a hit. A hit cannot
trigger this fault. A cold fault leaves no entry and retry measures again.

Read error from the call, cached from actual cache residency (zero visible
after clear or cold failure, positive after admission), hit from shape hit
delta and calls, lines and released from boundary attempt, uniform line and
slice deletion deltas. planBytes is the sorted primary position offsets of
the published row, retaining multiplicity, or [] for no live plan. Validate
one row and the fixture's UTF-16 positions [0,1,3,4] on success. Use a
test-only bridge to private probes if needed. Never fill outputs from ITF.
Check the previous plan's complete contents and borrowed addresses on failure
because rebuilding identical offsets could conceal replacement. Destroy all
state on divergence and trace end. Run retryTest and replay safe through
production for 100 traces of 60 steps, seed 12345. Corrupt one observable
in a valid trace and require rejection at that field and step. Minimize any
real divergence and retain the regression under tests/rich_layout_integration.

## Independent acceptance gates

* Build the old gt.line_init oracle on independently prepared native text
  with the same resolved family and size. Destroy each line. Walk original
  UTF-8 scalars independently to associate each line_stops unit with its
  original byte prefix. Compare counts and every pair against production,
  including empty, Japanese, decomposed marks, supplementary emoji, modifiers,
  flags, ZWJ, mixed bidi, NUL, all seven controls and adjacent controls.
  Exercise controls directly at segment level even when paragraph splitting
  would remove them. Include tabs, style and size fragments, tracking, fallback,
  narrow wraps and shared row ends in planner tests.
* Compare complete output with a test-only isolated baseline using native.odin
  from 91708e1 and otherwise identical pins. Check every row, break, glyph,
  face, advance, metric, piece, decoration, selection and marked rect, primary
  and secondary position, cursor affinity and IME mapping. Query hit_test at
  each position, ties, adjacent midpoints, both sides of wraps and outside
  rows. Compare old and new results even where coincident x prevents identity.
  Require nonvacuous bidi secondary and wrap cases. Cover public build,
  cold and warm build_commands, width and style changes and clear. Preserve
  existing rich-layout and Rust oracle suites and their assertions.
* Sweep allocation and resize failures through first success with bounded
  per-case lifetimes. Include control growth, provider temporaries, returned
  slice, both pushes, styled work and cache storage. Check error class, no
  partial publication, input stability, exact frees, CF ledger balance after
  teardown, no leaks or bad frees and successful retry. Check real counters
  on cold, warm, empty and error paths. Guard the call path against hidden
  uniform shaping and require styled full and wrapped range work to remain.
* Between two clean passes mutate only an isolated production projection,
  for example use the unit as byte offset after inverse validation. Require
  compilation success and a specific wrong byte for 日 at unit 1 (1 versus
  3) in the vector comparison. A crash, timeout or unrelated failure fails
  the control. Restore and verify source identity.
* Use fresh Raven evidence and paired optimized binaries on the same machine,
  fonts, toolchain and pins. Measure the isolated first pass through lattice
  completion, cold end-to-end wrapped layouts on long ASCII and Japanese,
  and a separately primed warm cache control. Keep setup equivalent, consume
  outputs, warm each path separately and alternate order for at least 11
  pairs per corpus and mode. Reset cold state each trial. Require equal
  semantic output on every pair outside timing. Save raw durations, order,
  batch sizes, corpus sizes, probes, median, nearest-rank p95 and ratios.
  Require zero disposable lines and lower first-pass median on both corpora.
  Report any end-to-end regression even if the first pass wins.

The prove gate stamps these three files. Preserve their hashes through
implementation and test retries. Record commands, final exits and complete
logs relative to Raven home in implementation.md and tests.md. The final
verify.py gate requires unchanged inputs, audited proof, model typecheck,
test:rich-layout, production replay and fresh check.py evidence. Emit
BOUNDARY_LAYOUT_OK exactly once only after all check.py checks pass.
