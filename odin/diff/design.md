# Myers diff contract

Design only for package `diff` on Odin dev-2026-12, 64-bit macOS Metal.
The package is a pure sequence transformation with no renderer, file IO,
line splitting, normalization, hunk discovery or runtime proof dependency.
The coordinator owns the external Rust comparison, task wiring and full suite.

## Sources reviewed

Paths below are relative to `.raven/emaki-baseline/`.

- `crates/emaki-core/src/diff.rs` defines the ordered operation stream,
  inclusive cost bound, checked application, alignment and two unit tests.
  Its pre-step frontier copies specify which predecessor values are visible.
- `proofs/Emaki/Diff.lean` defines source and target projections, proves
  application on the projected source and proves balance and paired counts.
  It does not specify Myers selection or prove minimality.
- `crates/emaki-core/tests/lean_oracle.rs` (`diff`) and `proofs/Main.lean`
  (`runDiff`) compare one script shape and alignment. Neither exercises
  search. A skipped oracle executable provides no comparison evidence.

## Public Odin interface for the coordinator

Proposed declarations, with procedure bodies omitted. Use `base:runtime`
and `base:intrinsics`. The type parameter of `apply_diff` is explicit.

```odin
Op_Kind :: enum u8 { Equal = 0, Delete = 1, Insert = 2 }
Diff_Op :: struct($T: typeid) {
    kind: Op_Kind,
    value: T,
}
Status :: enum { Ok, Limit_Exceeded, Invalid_Script, Overflow, Allocation_Failed }
Hunk :: struct {
    a_from, a_to, b_from, b_to: u64,
}
Split_Hunk_Alignment :: struct {
    paired, removed, added, a_fillers, b_fillers: u64,
}

myers_diff :: proc(a, b: []$T, max_cost: u64,
                   allocator := context.allocator) -> (ops: []Diff_Op(T), status: Status)
    where intrinsics.type_is_comparable(T)
apply_diff :: proc($T: typeid, ops: []Diff_Op(T), a: []T,
                   allocator := context.allocator) -> (out: []T, status: Status)
    where intrinsics.type_is_comparable(T)
align_hunk :: proc(h: Hunk) -> Split_Hunk_Alignment
```

For byte slices call `ops, s := diff.myers_diff(a, b, limit, alloc)` and,
on success, `out, t := diff.apply_diff(u8, ops, a, alloc)`. Use `string`
for line elements, preserving empty lines and exact bytes. For numeric
oracle rows use `u64`. Compare tags and values in order, never raw struct
bytes. Rust `Some` maps to `.Ok` even for nil empty results. Rust `None`
maps to `.Limit_Exceeded` for search and `.Invalid_Script` for apply.
Overflow and allocation failure are distinct local errors and must fail
an ordinary comparison. Alignment is total.

Inputs are read-only borrows and may overlap. Copy T by value using Odin
assignment and compare with native equality. Require stable equivalence
for round-trip guarantees (e.g. exclude NaN). No recursive clone or destroy.
String bytes and other referenced storage must outlive every result using
them. The result arrays themselves are independent of the input containers.
The caller releases each nonempty successful slice once with
`delete(ops, alloc)` or `delete(out, alloc)` using the same live allocator.
Empty results and every error return nil. Never expose a partial result.

Use a freeing allocator that reports errors. Check the error on every
allocation including trace metadata. Translate allocator errors to
`.Allocation_Failed`. Defer cleanup immediately for each owned buffer,
including an unfinished row, and transfer ownership only once. A failed
growth retains the old owner. Release all scratch before return. Avoid
implicit appends that lose allocation errors and avoid panic-on-OOM helpers.

## Reviewed search invariants

Let n and m be the input lengths, D the minimum number of inserts plus
deletes. Equal costs zero. A replacement costs two. Search through
`L = min(max_cost, n + m)` inclusively. Reject immediately if the unsigned
length gap exceeds L. Depth zero greedily consumes the common prefix,
including when L is zero. An empty side needs only the other side's edits.
Identical inputs still emit all equals. Do not strip a common suffix or
swap inputs, since either can change which repeated value is matched.

1. At depth d keep only slots j from 0 through d in ascending order.
   Mathematically k = 2j − d = x − y, with j deletions and d − j
   insertions. Store unsigned (x,y) endpoints to avoid evaluating signed k.
   Row zero starts at (0,0) before extending matches.
2. At d > 0, insertion comes from row d−1 slot j and advances y.
   Deletion comes from slot j−1 and advances x. Force insertion at j=0,
   deletion at j=d. Inside, choose insertion exactly when
   `previous[j-1].x < previous[j].x`. Equal predecessor x chooses deletion.
   If the two *advanced* x values tie, insertion wins. This selects the
   furthest candidate on that diagonal. Extend both coordinates together
   while in bounds and equal. Preserve the Rust recurrence even for states
   past one edge, with no out-of-bounds reads or clamping.
3. A completed row stores the furthest endpoints after that extension.
   It is exactly the active parity of Rust's snapshot before the next
   depth. Keep completed rows immutable. Stop on the first x ≥ n and y ≥ m.
   A path overshooting an edge could drop a surplus edit and finish earlier,
   so the first finish is exact. Exhaustion through L means D > L.
4. From the winning endpoint use the same rule on row d−1. Retreat over
   matching pairs while both coordinates exceed the predecessor, recording
   Equal from a. If x now equals predecessor x, decrement y and record
   Insert from b, otherwise decrement x and record Delete from a. Restore
   the predecessor slot. Each step removes one edit and its trailing matches.
   Finish the initial matches. Reverse once or fill the result backwards.
   The source projection is a, the target projection is b, and cost is d.
   For example `ab → ba` gives Delete(a), Equal(b), Insert(a).

Allocate rows only as reached, each of width d+1, with metadata growing
on demand. Through depth r this uses O((r+1)²) scratch and search takes
O((n+m+1)(r+1)) time. No reservation proportional to L on a shallow
search. Compute lengths and cap in u64 before any narrowing. Two valid
nonnegative macOS slice lengths sum to at most 2⁶⁴−2. Guard increments,
growth, row widths, coordinate advances, counts and byte sizes before
arithmetic or conversion. Convert a coordinate to int only after checking
against its slice length. Check count ≤ max(int) and, for nonzero element
size, count ≤ max(int) / size before allocation. Return `.Overflow` for
unrepresentable required sizes. Calculate script length as n plus winning
insertions, avoiding n+m+d. Never convert the raw budget to int.

## Application and split panes

Project source by omitting inserts and target by omitting deletes. Validate
before allocating. After each prefix the cursor equals the source projection
length and that projection equals the consumed input. Equal and Delete
require an available matching item and consume one. Insert consumes none.
Reject unknown tags, mismatch, exhaustion or leftover input. Count Equal
and Insert, then copy exactly those operation payloads in order. Thus success
requires the entire projected source and yields exactly the projected target.

For half-open ranges let A and B be their lengths, independently zero when
end ≤ start. Branch before subtracting unsigned endpoints. Set p = min(A,B)
and return (p, A−p, B−p, B−p, A−p) in declaration order. At most one excess
is positive. Both padded heights equal max(A,B), even for reversed ranges
and maximum u64. No signed casts or addition of the two lengths.

## Proof and model obligations

- In `proofs/Diff.lean` use core Lean, lists, decidable equality and Nat
  counts. Prove checked application returns some b iff source and target
  projections equal a and b respectively, and rejection iff source differs.
  Prove projection and cost laws for concatenation. Define reconstruction
  from an initial equal run and successive single edits with equal runs.
  By induction prove the reconstructed script projects to both accumulated
  sequences and costs exactly the number of steps. Connect the backward
  accumulator to this forward order by a reverse/append lemma.
- Prove the interior predecessor rule yields max(left.x+1,right.x) with
  the stated equality cases, valid boundary slot indices, and preservation
  of the diagonal by a matching run. Prove the length-gap cost lower bound
  and n+m = 2·equals + cost for reconstructed scripts. Prove both pane
  heights equal the maximum, paired decompositions and filler identities.
  Audit theorem axioms, with no admits, sorry or new axioms. These local
  lemmas leave global shortest-path optimality, machine arithmetic and
  allocator behavior to independent checks.
- In `diff.qnt` initialize `op = "init"` and record action and all inputs
  in each post-state. Generate bounded repeated-symbol sources and scripts,
  including valid projections, mutated values, truncated and extra sources,
  plus search budgets and hunk endpoints. Define `safe` from filtered
  projections, independent bounded minimum cost (e.g. enumerate common
  subsequences), and pane equations. Include explicit rejection witnesses.
  In `replay/main.odin` dispatch decoded inputs only. Invoke actual apply
  on supplied scripts even when invalid, apply actual search results, and
  check acceptance, full output, cost, projections and all alignment fields
  after initialization and each action. Check exact tags for supplied
  fixtures. Never derive actual results from expected fields. Release results
  each step and retain no borrowed trace data. Report sampled coverage
  separately from proofs and Rust parity.

## Acceptance matrix

| Area | Cases | Required evidence |
| --- | --- | --- |
| Rust unit examples | Lines [a,b,c,d] → [a,x,c,y,d] at 16 and hunk (2,7,2,4) | Apply yields target, alignment (2,3,0,0,3) |
| Exhaustive minimum | Every ordered pair of binary words of lengths 0 through 5 (3,969 pairs), budgets 0 through n+m and max u64 | Independent prefix DP with insertion/deletion cost one and zero only for matching diagonal, no substitution. Success iff budget ≥ optimum, exact cost, both projections and checked round trip |
| Ordered Rust comparison | Same pairs, all-equal runs, alternating repeats, ab → ba, aa → a, a → aa, single replacement, long prefix/suffix, unequal lengths | Coordinator compares every tag and payload including equals, success and failure at D−1 when possible, D and D+1. Replacement deletes before inserting |
| Element coverage | NUL and 255 bytes, empty and repeated strings, distinct buffers with equal UTF-8 content, CRLF, comparable structs, large u64 values | Value equality, correct payload provenance and no mutation |
| Checked apply | Empty/empty, inserts only, deletes only, interleaving, wrong Equal or Delete, missing input, trailing input, bad final op after valid prefix | Compare against independent projections, exact output or nil invalid result |
| Lean oracle | Reproduce all 204 Rust rows, seed 0x0123456789abcdef, wrapping xorshift 13 left, 7 right, 17 left each iteration including zero case. Use shifts 0,8,16,24 modulo 30, force first vector zero, replace fourth by first on even indices | For (a,b,c,h) compare five alignment fields then apply [Equal(a),Delete(b),Insert(c)] to [h,b]. Expect 0 if h differs from a, otherwise 1 2 a c |
| Numeric boundaries | Reversed, empty, equal, nested and asymmetric ranges at 0, 2⁶³ and max u64. Huge budgets on empty, identical, one-edit inputs | Exact fields and balance, no wrap, bounded scratch independent of cap. Exercise size guards with synthetic counts without forging slices |
| Ownership | Tracking allocator and fail each allocation in turn for search, backtracking and application, including metadata growth, limit misses and invalid scripts | No leaks, invalid frees or partial outputs. Check error class and successful reuse after failure |
| Formal and replay | Core Lean audit, Quint safe, replay successful and rejected applications and limit misses | Record theorem names, seed, bounds, trace and action counts, zero divergences. Minimize reproducible failures before retaining regression fixtures under tests |

Future package checks include `mise exec -- odin check odin/diff -no-entry-point`
and `mise exec -- odin test odin/diff -out:.raven/diff-tests`. Keep generated
outputs under `.raven`. Record command, terminal exit status and complete log
path per check. The coordinator runs the differential and `mise run test`
after integration. This design records acceptance criteria only.

## Design review evidence

The foreground `python3 -B -` review exited 0. It checked document scope
and a temporary in-memory transcription of the Rust recurrence. It did
not execute Rust or Odin, or check minimality. The complete output is
embedded here in `odin/diff/design.md` to keep the review to one file.

```text
Design scope, required names, whitespace, tie examples and 3969 baseline-transcription endpoint/projection checks passed.
```
