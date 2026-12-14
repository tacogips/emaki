# Paragraph fitting contract

Design only for package `justify`, Odin dev-2026-12 on 64-bit macOS.
Metal clients supply measurements. This package performs no shaping, rendering,
I/O or persistent state transitions. Use Odin base/core only. No Rust, Lean
runtime, bindings or Quint model. The coordinator owns the independent
`tests/justify_oracle`, task wiring, parity inventory and full suite.

Reviewed via `git show` at Emaki `6937479572a8e8fa83aecd514469fa73a44d409d`
under `crates/emaki-core/src/`. The interface and measurements follow
`justify.rs`, fitting and search follow `justify/solve.rs`, ragged wrapping
follows `justify/pretty.rs`, and the first six acceptance rows follow
`justify/tests.rs`. See also AGENTS.md, ODIN-MIGRATION.md, ODIN-PARITY.md
and THIRD_PARTY_NOTICES.md. Carry this attribution into the source headers.

> Adapted from Anomaly's Rune (https://github.com/anomalyco/rune, MIT,
> Copyright Anomaly), rune-justify (Knuth-Plass style total fit) and
> rune-text/src/layout/pretty.rs (CSS text-wrap: pretty, inspired by
> Chromium's ScoreLineBreaker), via Emaki emaki-core::justify.

## Frozen public Odin declarations

Import with `import j "../../odin/justify"` from the coordinator's oracle.
Procedure bodies are omitted. Only the package manages Paragraph fields.

```odin
package justify

import "base:runtime"

Status :: enum u8 {
    Ok, Measure, Line_Count, Policy, Space, Invalid_Input, Overflow, Allocation_Failed,
}
Mode :: enum u8 { Balanced, Strict }
Ending :: enum u8 { Soft, Fit }
Line_Count_Kind :: enum u8 { None, Exactly, Ragged }
Line_Count :: struct {
    kind: Line_Count_Kind,
    count: u64,
}
Options :: struct {
    stretch, shrink: f64,
    mode: Mode,
    tracking, compression_penalty, emergency_stretch: f64,
    hanging, opening, protrusion, adjacent_penalty, last_line: f64,
    ending: Ending,
    widow_penalty: f64,
    lines: Line_Count,
}
Pretty_Options :: struct {
    max_tail_lines: u64,
    orphan_penalty, last_line_multiplier, short_last_fraction: f64,
}
Measure :: #type proc(text: string, data: rawptr) -> f64
Paragraph :: struct {
    allocator: runtime.Allocator,
    space: f64,
    n: int,
    pending_gap, has_protrusions: bool,
    gap_sum, opportunity_sum: f64,
    storage: [][9]f64,
}
Line :: struct {
    start, end: int,
    width, natural, word_spacing, tracking, hanging, opening, residual: f64,
    relaxed: bool,
    cost: f64,
    last: bool,
    fitness: u8,
}
Layout :: struct {
    lines: []Line,
    cost: f64,
    candidates: u64,
}
Break :: struct { start, end: int }

default_options :: proc() -> Options
word_spacing_only :: proc() -> Options
default_pretty_options :: proc() -> Pretty_Options
is_hanging_punctuation :: proc(c: rune) -> bool
is_opening_quote :: proc(c: rune) -> bool
init :: proc(p: ^Paragraph, space: f64, allocator: runtime.Allocator)
from_text :: proc(p: ^Paragraph, text: string, measure: Measure, data: rawptr, allocator: runtime.Allocator) -> Status
destroy :: proc(p: ^Paragraph)
push_word :: proc(p: ^Paragraph, width, characters: f64, inner: u64) -> Status
push_gap :: proc(p: ^Paragraph, width: f64, opportunities: u64) -> Status
set_start_hang :: proc(p: ^Paragraph, i: int, opening: f64) -> Status
set_end_hang :: proc(p: ^Paragraph, i: int, hang: f64) -> Status
set_protrusions :: proc(p: ^Paragraph, start, end: []f64) -> Status
set_space :: proc(p: ^Paragraph, space: f64)
space :: proc(p: ^Paragraph) -> f64
word_count :: proc(p: ^Paragraph) -> int
is_empty :: proc(p: ^Paragraph) -> bool
natural :: proc(p: ^Paragraph, start, end: int) -> f64
opportunities :: proc(p: ^Paragraph, start, end: int) -> f64
set_width :: proc(line: Line, p: ^Paragraph) -> f64
solve :: proc(p: ^Paragraph, measure: []f64, o: Options, allocator: runtime.Allocator) -> (layout: Layout, status: Status)
pretty_breaks :: proc(p: ^Paragraph, max_width: f64, o: Pretty_Options, allocator: runtime.Allocator) -> (ranges: []Break, status: Status)
```

Enum values start at zero in declaration order. Use the constructors for defaults.
In field order `default_options()` gives
`{0.6, 0.25, .Balanced, 0.3, 2, 0.15, 1, 0.3, 1, 100, 0.33, .Fit, 300, {.None, 0}}`.
Word spacing only changes tracking to 0, hanging to 0.5, opening and
protrusion to 0 and ending to Soft. Pretty defaults are
`{4, 10000, 4, 1.0/3.0}`. Ignore count outside Exactly.

## Ownership and measurement invariants

- Use non-nil pointers, valid enum tags and live freeing allocators that report
  failure. Start with a zero Paragraph. Init needs no allocation. Init and
  from_text may replace an initialized owner, releasing old storage on success.
  Build from_text in a temporary owner. Destroy frees with the stored allocator
  and zeros the owner, safe twice. Never shallow-copy a live owner.
- Borrow text, measurement context, widths and optical arrays for the call.
  The callback is synchronous and must leave the owner alone. Copy both
  protrusion arrays after checking both lengths. Inputs must be independent
  of private storage. Results own exact-length slices independent of p.
  Release nonempty successes once via `delete(layout.lines, alloc)` or
  `delete(ranges, alloc)` with the result allocator. Empty slices are nil.
  All errors return zero results and preserve existing owners, including
  pending gaps. Callback side effects are outside the transaction.
- Check every allocation and defer cleanup before the next failure point.
  Grow storage geometrically by allocate/copy/commit/free. Check additions,
  products, growth, byte sizes, strides, index bounds and candidate increments
  before overflow. Bound int lengths and byte counts by max(int), counters by
  max(u64). Prove flattened offsets in range from checked dimensions.
  Compare or clamp u64 counts before narrowing. Return Overflow for arithmetic
  failure and Allocation_Failed for allocator errors. Neither triggers fallback.
- Each active row i holds W[i+1], C[i+1], I[i+1], G[i], O[i], end hang,
  start hang, start protrusion and end protrusion. W,C,I start at implicit
  +0 and accumulate width, characters and f64(inner). G,O are sums of gaps
  and f64(opportunities) before word i, initially +0. Add in input order.
  A gap updates both running sums and sets pending until the next word.
  Require word (gap word)* or empty. Reject leading, doubled or unfinished
  gaps at the appropriate operation, missing gaps, invalid setter indices,
  wrong optical lengths, nil callbacks and invalid UTF-8 with Invalid_Input.
  A complete paragraph can receive protrusions. Treat that as finalizing
  word membership, rejecting further appends to avoid stale optical lengths.
  These structural checks cover inputs outside the well-formed Rust protocol.
  Changing space leaves measured gaps unchanged. Preserve raw numeric inputs.
- Scalar range queries require `0 <= a < b <= n` on the matching paragraph.
  Use `((W[b]-W[a])+G[b-1])-G[a]` for natural,
  `((O[b-1]-O[a])+I[b])-I[a]` for opportunities g and
  `(C[b]-C[a])+f64(b-a-1)` for characters c. Drawn width is
  `(line.natural + line.word_spacing*g) + line.tracking*c`.
- Measure one ASCII space first, even for empty text. Split on bytes
  09, 0A, 0C, 0D, 20 hex only. Collapse runs, omit empties, insert one
  measured gap with one opportunity. Measure each word, count Unicode
  scalars, inner zero. Then measure the whole nonempty trailing run from
  `.,;:!?…’”'"、。` and then the first scalar if in `“‘"'«‹「『`.
  Take each measurement's Rust min with word width independently, even
  for overlapping runs. Other hangs default to +0.

## Total fit reviewed against solve.rs

For complete paragraphs validate in order, even when empty. Measure requires
at least one width and every width finite and positive. Line_Count rejects
Exactly(0). Policy rejects any nonfinite or negative numeric option and
values above one for shrink, last_line, hanging, opening or protrusion only.
Space requires finite positive space for nonempty input. Empty success has
zero cost and candidates. No extra numeric validation on word metrics.

Use binary64 throughout, left associative within precedence, no fused
multiply-add, reassociation, fast math or algebraic cancellation. Match
Rust min/max including one NaN, comparisons and signed zero. Cube is
`(x*x)*x`. In the following formulas w is the current measure, P the
space, N natural, g and c as above. Unqualified policy names refer to o.

1. H is max(end hang times hanging, supplied end protrusion or zero times
   protrusion strength). A is supplied start protrusion times strength
   whenever present, otherwise start hang times opening. Compute
   `T=(w+H)+A`. Use d=+0 on a last line with N<=T, else T-N.
2. `B=(g*P)*(stretch if d>=0 else shrink)`, `D=c*tracking`, `K=B+D`.
   r is min(abs(d)/K,1) if K!=0 else 0. s is 1 for positive d, -1
   for negative d, otherwise 0. Spacing is `s*r*B/g` for g>0 else 0,
   tracking `s*r*tracking`, residual R=`d-s*r*K`. Classify d/K before
   finishing, using 0 for zero capacity and zero delta, otherwise s times
   infinity at zero capacity. First matching test wins in order
   `< -0.5, <= 0.5, <= 1, otherwise` giving classes 0 through 3.
3. Emergency with d>0 uses strain
   `100*cube(d/max(P,K+min(w*emergency_stretch,g*P)))`.
   Otherwise Balanced uses `100*cube(r+abs(R)/max(max(K,g*P),P))`,
   Strict uses `cube(r)*100`. Only a last line starting after zero pays
   ending E. With `m=max(last_line*w-N,0)`, Soft uses
   `widow_penalty*((m/w)*(m/w))` and Fit uses
   `(widow_penalty/300)*min(100*cube(m/max(P,g*P*stretch+D)),10000)`.
4. Finish only Balanced with g!=0 and R!=0. New spacing is
   `max(-P*shrink,spacing+R/g)`. Subtract the old spacing to get adjustment.
   Relaxed iff abs(adjustment)>1e-9. Subtract adjustment*g from R and snap
   to +0 only for abs(R)<1e-9. Otherwise retain original fields, relaxed false.
5. Overflow price F(x) is `1e6+x*x*1e4` for Balanced and
   `1e4+x*x*100` for Strict. Failure is zero unless abs(final R)>0.01,
   then use F(final R) in selected mode for negative R and Strict otherwise.
   Cost is `((1+strain*(compression_penalty if d<0 else 1))+failure)+E`.
   On ordinary Balanced with positive emergency_stretch replace by +infinity
   when `d>K*1.2599210498948732+0.01` or abs(final R)>0.01.

### Search, pruning and reconstruction

Greedy starts with one word even when oversized and extends while the
next natural span fits (<=). Width at line l repeats the last measure
after exhaustion. Ragged targets this greedy height. Exactly targets k.
None or k>n uses unconstrained search.

- Fitting uses f=4 fitness slots if adjacent_penalty!=0 else 1. For target
  k>0 use L=k+1 rows, open rows [0,k), final row k. Otherwise L is measure
  length, all rows open and final. S=L*f. Slot `i*S+l*f+h` means prefix i,
  next width row l, previous class h. Seed row zero at prefix zero with
  class 1 if f=4 else 0 and cost zero. Initialize other costs to +infinity,
  predecessor slots to zero. Allocate (n+1)*S cells and n+1 reachable indices.
- Visit ends 1 through n, reachable starts newest first, open rows ascending.
  Source reachability is any cost != +infinity in that row. Fit once per
  such row and count it even if rejected. Destination row min(l+1,L-1),
  class fitted fitness or zero when collapsed. Scan source classes ascending.
  Compare `(source_cost+line.cost)+jump_price` using strict < only.
  Jump price is adjacent_penalty for noninitial lines with absolute signed
  class difference >1, zero otherwise. Append each reachable end once.
- Preserve the exact early exit because it affects candidates. Require
  `width-spaces*P*shrink >= chars*tracking` for every individual word
  and gap using prefix differences, inner counts for words and one character
  per gap. After a fitted start use the **last** fitted row's scratch line.
  Bound is `((R+(widest-w))+max_opening)-A` with widest over all measures
  and max_opening over the same opening rule folded from zero. Tight is
  max from zero of class-zero costs at this end for rows min(1,L-1)
  through min(L-1,end). Stop earlier starts only with the above monotonicity,
  bound < -0.01 and either ordinary Balanced with positive emergency_stretch
  or `1+F(bound)>=tight` in the selected mode.
- If no final slot differs from +infinity, retry once in emergency mode
  even for Strict. Reset costs and reachable list, retain predecessors
  and cumulative candidates. Choose the first cheapest final slot in flat
  order by strict <. Even if both passes fail, Rust selects the first final
  slot with infinite cost and follows stored predecessors. Preserve this
  extreme numeric behavior. No greedy substitution here.
- Follow predecessors until prefix zero. Each stored edge comes from
  a strictly smaller prefix, including the default zero predecessor.
  Count then fill backwards, refitting with the source width and final
  pass flag. Add the jump to the reconstructed line cost when applicable.
  Report the stored terminal total directly. Summing reconstructed costs
  can round differently. Reconstruction adds no candidates.

## Pretty wrapping reviewed against pretty.rs

Empty returns nil. Nonpositive or nonfinite width returns one range per
word. Otherwise build greedy ranges at constant width. No solve validation
or pretty policy sanitization. Keep greedy if height h<2, max_tail_lines<2,
last has multiple words, or its width >= width*short_last_fraction.
Let t=min(h,max_tail_lines), a the start of greedy line h-t and m=n-a.
Keep greedy if m<=t.

Allocate (t+1)*(m+1) costs and predecessors with stride m+1. Seed only
(0,0) at zero, others +infinity. For row l in [0,t), scan starts s from l
to m-1 with finite base, ascending. On last row try only e=m. Otherwise
try s+1 through m-(t-1-l) inclusive. Evaluate natural w at [a+s,a+e).
Break the end loop on w>width with more than one word. Square
max(width-w,0). On last row multiply by last_line_multiplier then add
orphan_penalty for a singleton with w<width*short_last_fraction. On other
rows add orphan_penalty if a+e=n-1. Finally add `1e12+over*over` if
overwide, over=w-width. Update (l+1,e) only for strictly smaller base
plus line cost. Keep greedy on nonfinite terminal. Otherwise follow
exactly t predecessors backwards, translate by a and replace only the
tail. No extra comparison to greedy. Prefix and total height are invariant.

## Lean obligations for proofs/Justify.lean

Use executable pure definitions and induction with Lean core/Std. Audit
theorems with #print axioms and Raven. No sorry, admits or new axioms.

- Model greedy extension and the outer loop. Prove for start<n the chosen
  end lies in [start+1,n], including failed first extension. Induct on
  n-start for termination and contiguous nonempty coverage.
- Model flattened solve slots with S>0. Derive strict prefix decrease from
  the update rule source start<end and bounded row/class offsets. Prove
  reverse traversal reaches zero within n steps and reversing yields an
  ordered partition of [0,n). For layered pretty updates prove reachable
  (l,e) reconstructs exactly l edges from (0,0). Prove translation and
  prefix splice preserve coverage and greedy count.
- Model unreachable as none and finite scores by ordered ranks, assuming
  every eligible accumulated score is finite and comparison preserves
  order and equality. Supply rounded transition scores explicitly.
  Induct over the actual ordered incoming relaxations to show the winner
  is a member, minimal and earliest among equals, absent iff no eligible
  proposal. Lift to the DP by prefix or row induction using already
  selected predecessor scores and to the ordered terminal scan.
- Prove ordinary success keeps its winner, absence selects emergency,
  and failed pretty selection or any bypass returns the original greedy
  partition. Cover both-pass absence separately with the default terminal
  index. Scope minimum claims to visited transitions. Pruning equivalence,
  floating-point evaluation, exceptional scores, memory safety and Odin
  correspondence require separate review and executable tests.

## Acceptance matrix

Use ten pixels per Unicode scalar for original text cases. Preserve original
assertions and compare full oracle outputs in both builds.

| Case | Required observation |
| --- | --- |
| Empty, space 10, measure 200 | Empty layout |
| Invalid inputs on hello world | Empty, zero or NaN widths give Measure, Exactly(0) gives Line_Count, shrink 1.5 gives Policy, hello measured at zero gives Space |
| Full “In olden times” fixture verbatim from tests.rs, word spacing only, 320 | At least four contiguous lines from zero to n, only last flagged, last spacing zero, earlier spacing >= -P*shrink-1e-6 |
| alpha beta. gamma delta, 105 | Positive second word hang, positive first line credit with preset, zero with hanging disabled |
| aaaaaa bbbbbb cccccc go, 210 | Exactly [0,1), [1,4), no lone orphan |
| hello world today, 120 | Unchanged [0,2), [2,3) |
| Validation cross-product | Precedence, invalid later widths, ±infinity, NaN, ±0, each numeric policy below zero and above one, empty with invalid space, Exactly(max u64) |
| Measurements | Callback order, all punctuation and quote members, VT and NBSP, CJK, combining scalars, repeated separators, empty text, manual inner spaces, zero/multiple opportunities, changed space, optical overrides including zero, cancellation-sensitive prefixes |
| Solve differential | Both presets, both modes and endings, repeated/varying widths, all targets, ties, jumps and collapsed fitness, threshold neighbors, overwide singletons, ordinary and emergency passes, infinite terminal, monotone pruning enabled and disabled |
| Pretty differential | Invalid widths, one line, t=0/1/2/4/max, frozen prefix, m=t, threshold equality, both orphan charges, overwide singleton, equal scores, nonfinite terminal fallback |
| Transaction failures | Fail each allocation ordinal independently through first success for construction, replacement, growth, solve and pretty including reconstruction. Check prior bytes and pending state, retry, nil error slices, no leaks or wrong frees, independent allocators and repeated destroy |
| Checked limits | Exercise private sizing and increment helpers at exact limits and one past without giant allocations, invalid builder sequences and setters, owned results after paragraph destruction |
| Proof and builds | Audit assumptions and correspondence, pass vet, memory checks and optimized speed tests, compare deterministic small exhaustive and seeded cases against pinned Rust |

Compare status by name (Rust LineCount maps to Line_Count), ordered half-open
indices, every Line field, set_width, Layout cost and candidates, and all
pretty pairs. Exchange f64 by bits including signed zero, compare NaNs by
classification. Local resource errors fail normal oracle cases. Record
seeds and minimize mismatches before adding permanent regression cases.

### Verification plan

From repository root, run in the foreground after implementation. Capture
complete stdout and stderr under `.raven/` and record each path and final
exit status. A missing or incomplete log cannot establish a pass.

```sh
mise exec -- odin check odin/justify -no-entry-point -vet >.raven/justify-check.log 2>&1
mise exec -- odin test odin/justify -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-test >.raven/justify-test.log 2>&1
mise exec -- odin test odin/justify -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-speed >.raven/justify-speed.log 2>&1
mise exec -- .raven/raven lean prove odin/justify/proofs/Justify.lean >.raven/justify-proof.log 2>&1
```

Design stage status is unrun for all four commands. No package code or
proof exists yet. The coordinator runs the independent comparison and
`mise run test` after integration.
