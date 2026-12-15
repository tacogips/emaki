# Bento grid design

## Scope and review basis

This is a design contract for Odin dev-2026-12. Acceptance is pending implementation. The reference is `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/bento_grid.rs`. Its three tests exercise normalization, drops with visibility and row classification. The kit re-exports the types. The reference contains no responsive geometry or keyboard controller. The policies below for those features are new.

Keep one headless package in `odin/bento_grid`. It owns ordering, projection, logical geometry, hit testing and interaction. Expose stable IDs, counted rows, operations, outcomes and frame views. Keep storage helpers private. Use Odin base/core only. A later Gekko adapter owns panel content, labels, measurement, focus routing, capture, event translation, logical-to-device conversion, clipping, theme, chip and skeleton painting and Metal resources. It feeds logical points and metrics back to the grid. No platform imports, serialization, callbacks, foreign handles or runtime proof dependency. The separate executable `replay/` imports the public package and existing `vendor/raven/quint-odin`. No new dependencies or task edits.

## Reviewed invariants

These obligations follow from reviewing the reference operations together, including their order of execution.

1. **Membership.** Let U be the first occurrences in the ordered catalog. IDs are opaque u64 values, including zero and the maximum. A normalized layout R consists of rows of length one or two. Its flattening is a permutation of U. The hidden set H is a subset of U. Empty U has no rows. Neither a row number nor a dense index is an identity.
2. **Normalization.** Intersect H with U. Scan saved rows in order, keeping the first global occurrence of each known ID. Chunk each cleaned row into pairs and a possible trailing singleton. Drop empty rows and never merge across boundaries. Append unseen members of U as singletons in catalog order. This is idempotent. Starting with no saved rows and no hidden IDs implements ordered construction. Explicit catalog replacement is the only operation allowed to change membership.
3. **Visibility.** All-items enumeration flattens R including hidden members. Set and toggle change only H. Report unchanged for an idempotent set. To display, filter each row by H and remove empty rows. Showing restores the retained position. Hiding everything is legal.
4. **Conservation.** For any legal drag d, deleting d from the flattened result gives exactly the old flattened sequence without d. H is unchanged, so even hidden IDs retain their relative order with every other non-dragged ID. Absolute indices may shift. Preview leaves R and H untouched. Committing the same valid preview produces exactly its projected logical rows, including row breaks.
5. **Atomicity.** A rejection leaves all published rows, catalog, H, geometry, generations, interaction and prior output intact. Never return partial buffers. Distinguish error, successful unchanged and successful changed. Interaction changes and logical layout changes are separate observables.

### Drop calculation

Require distinct visible members d and a (anchor). Remove d from R, shedding only the emptied row. Locate a **after removal** and split the remaining rows into prefix P, anchor row B and suffix S. Return P followed by the replacement below followed by S.

| Placement | B = [a] | B contains two IDs |
| --- | --- | --- |
| BeforeRowOf(a) | [d], [a] | [d], B |
| AfterRowOf(a) | [a], [d] | B, [d] |
| LeftOf(a) | [d,a] | [d], B |
| RightOf(a) | [a,d] | B, [d] |

The anchor may be either member of B. Compare full rows for change. For example, moving B right of A in `[A],[B]` changes grouping while preserving the flat order. Moving B left of A in `[A,B]` reverses the pair because removal frees a slot. With H = {B}, moving C left of A in `[A,B],[C]` produces `[C],[A,B]` and displays `[C],[A]`. Project before filtering, even when the displayed anchor looks single.

**Deliberate corrections.** Rust appends on a missing anchor, including a self-drop. It can report a change for an unknown dragged ID later normalized away, and treats unknown IDs as visible. Reject missing, self and hidden drag endpoints, reject unknown visibility mutations and distinguish unknown from visible in queries. Normalize explicitly at import or catalog replacement. A failed drop cannot quietly repair persisted data. Rust comparisons also let invalid coordinates select a zone. Reject them before comparison.

## Storage and lifetime

Use caller-owned bounded storage, sized once for N distinct IDs. A fixed-capacity instance or prebound typed slices suffice. Publish the maximum and check capacity and all offset arithmetic before writes. Use contiguous dense catalog slots, per-slot hidden flags, counted one/two-slot rows and a reverse row lookup. Never allocate by largest ID. Raw imported rows may be wider than two. Stream them using bounded seen flags, validating any supplied spans. Count distinct members against N.

Budget at most N logical rows, N projected rows, N visual rows and N cells per snapshot, plus constant drag data and O(N) auxiliary slots. Reserve disjoint staging and published banks up front. Validate all input and output lengths and geometry before swapping banks. Do not alias caller output with live state or scratch. Preserve an immutable committed hit frame while dragging. A move may scan O(N) rows and cells, with no per-move allocation, resizing or retained history.

The owner keeps backing memory stable, exclusively mutates through the API, and releases it after the last view. Borrow inputs only for the call, copy persistent IDs and metrics. Returned slices expire at the next successful mutation or owner release. Cancel drops preview references and reuses storage. No package-owned heap lifetime is needed. If an allocating initializer is provided, accept an explicit allocator, unwind every partial failure and provide matching destruction. Replay copies retained trace values before the row expires.

## Logical frame and hits

Use finite logical units, x right and y down. Inputs are origin (X,Y), content width W, minimum column width M, column gap G, row gap V and positive card heights by ID (a uniform height is sufficient). Require W,M and heights positive and gaps nonnegative. Reject nonfinite inputs, overflow, collapsed edges or unrepresentable results atomically. The host may request single-column mode. Otherwise allow two columns iff W ≥ 2M + G. Never pack unrelated singletons.

After visibility filtering, split each surviving pair into consecutive full-width visual rows in narrow mode. Keep source row and stable ID mappings. A singleton spans W. A wide pair uses width w = (W − G)/2 at X and X + w + G. Row height is the maximum of its displayed card heights. Stretch both cells to that height. First top is Y, subsequent tops are previous bottom + V. Return actual row and cell rectangles and total height excluding trailing gap (zero for empty). Resizing changes only presentation and invalidates active hits. Narrow visual siblings still refer to the same logical row for before/after.

Use half-open committed row bounds including the horizontal gutter. Vertical gaps and outside points miss. Normalize within the entire hit row. Take displayed IDs in order excluding d. The standalone classifier accepts finite f32 x,y in [0,1] and one or two candidates. Invalid coordinates, no candidates or excessive count yield no placement. Anchor on the first candidate. Apply these tests in order using f32 thresholds.

| Condition | Result |
| --- | --- |
| y < 0.22 | Before |
| y > 0.78 | After |
| One candidate | Left if x < 0.5, otherwise Right |
| Two candidates | Before if y < 0.5, otherwise After |

At 0.22 and 0.78 use the middle rule. Preserve all four intents in narrow mode so pairing survives widening. A finite miss clears the target and placeholder, keeping the drag active. A nonfinite pointer event is an error and preserves the previous frame.

For pointer begin inside a visible cell, save its size and grab offset from its top left. The floating ghost rectangle has that size and origin current point minus offset, even outside the grid. A valid target lays out the projected visible frame with exactly one placeholder occupying d's resulting cell, using d's height. Suppress the ordinary d cell while dragging. With no target retain committed geometry and no placeholder. Keyboard preview uses the same placeholder without a floating ghost. Never hit-test either overlay or feed the projected frame back into hit testing.

## Interaction contract

Use an idle state or one active session with modality, dragged ID, unique token, captured revision and optional anchored placement. A pointer session also stores the grab and latest point. Expose the current revision with the committed frame. Require matching expected revision on edits and begin, and matching revision, session token and modality on subsequent events. Use checked monotonic u64 counters. Reject exhaustion before mutation. A new begin must never reuse a token after cancel or unchanged commit.

| Event | Successful transition |
| --- | --- |
| Begin | Idle and visible source required. Pointer verifies the cell hit. Keyboard takes the focused ID. Start with no target. |
| Move | Recompute from committed rows. Pointer uses the hit rules above. Keyboard takes a visible anchor ID and direction, with Up/Down/Left/Right mapping to Before/After/Left/Right. The host selects focus and translates keys. |
| Commit | Require a target. Revalidate and apply the shared projection once, clear session and overlays, advance revision only for changed rows. A release with new coordinates must first resolve that point, never commit an old target on a miss. |
| Cancel | Clear session and overlays without changing committed data or revision. Escape and capture loss map here. |
| External edit | A changed normalization, visibility, direct drop or metric update publishes a new revision and retires any session atomically. A no-op preserves it. |

Reject nested begin, idle move/end, absent commit target, wrong mode, stale frame or token and invalid input without cancelling a newer session. The consumer dispatches events serially. A valid miss is an explicit move outcome. Cancel remains available after a targetless commit rejection.

## Verification obligations

**Lean.** In `proofs/Grid.lean` define executable removal, empty-row pruning, anchor search, all four replacements and reassembly over rows of distinct IDs. Prove from validity and visible distinct membership that search succeeds uniquely after removal. Prove the table equations including same-row and full-row fallback, row widths, exactly one occurrence of d, flattened permutation, exact non-d sequence equality, hidden subsequence equality and visible projection conservation. Prove rejection identity and preview/commit agreement for this function. Do not assume a successful split or the desired permutation as premises. Check theorem dependencies with Raven, with no sorry, admits or new axioms. This proves abstract row math. Native indexing, floats, resource use and equivalence to Odin require tests. No Lean linkage in the grid.

**Quint.** In `grid.qnt` use a small finite catalog with at least three IDs, explicit row boundaries, hidden membership, width mode, revision, session, target and preview. Include accepted and rejected operations for both modalities, direct drops, visibility, reload and resize. Use discrete exact hit samples and bounded counters with explicit exhaustion. Record op = "init" initially, then op and all inputs in each post-state including invalid requests. Record outcome, changed flags and previous values needed for step checks. Define `safe` independently of the update code. Check membership, widths, uniqueness, hidden order, target validity, preview consistency, idle cleanup, session freshness, rejection identity and commit/cancel effects. Bound exploration honestly. Directed runs below must assert expected outcomes and safe along the path.

**Replay.** Start fresh for each file. Strictly decode schema, types, ranges, lengths, enum tags, canonical unused inputs and operation order. Apply only inputs to the public Odin state carried across steps. Compare initialization and every post-state field, including row breaks, catalog, H, visible rows, revision, session, token, target, preview, modeled geometry, previous-state witnesses and outcome. Derive witnesses from actual prior state. Reject malformed or empty traces, missing/extra fields and mismatches with nonzero exit and file, step and field diagnostics. Mutate valid traces one field at a time in replay tests, including initial and late states. A self-consistent alternate legal history is valid. Replay establishes semantic consistency, not authenticity.

## Acceptance matrix

| Area | Required evidence |
| --- | --- |
| Reference | Port all three Rust tests. Independently enumerate 0–4 IDs, permutations, every partition into ones and twos, every hidden subset, distinct visible endpoints and all placements. Compare exact projected, committed, visible and unchanged results against a separate flat sequence plus row-boundary oracle that never calls production helpers. Enumerate small dirty imports with duplicates, unknowns, empty/wide rows, repeated catalog entries and missing members. Check idempotence and all-items order. |
| Corrections | Self, absent and hidden endpoints, unknown visibility, all hidden, sparse extreme IDs, hidden partner fallback, hide/show after intervening moves. Assert full state equality on errors. |
| Hit zones | Both candidate counts, empty and oversized input, exact thresholds and adjacent f32 values, endpoints, NaN, ±infinity and out-of-range on both axes. Exercise row edges, gutters, gaps, dragged-only row and second anchor. |
| Frame | At X=10, Y=20, M=100, G=8, V=6, W=208 and heights 40,50,30, pair then singleton yields (10,20,100,50), (118,20,100,50), (10,76,208,30). At W=207 expect tops 20,66,122. Check fractional widths, forced single, widening round trip, invalid metrics, grab offset, projected placeholder and stationary pointer stability. |
| Directed Quint and ITF | Require pointerTest, keyboardTest, cancelTest, staleTest, hiddenTest, fullTest, resizeTest and rejectTest. Cover all four directions, same-row reorder, unchanged commit, miss, wrong modality, token reuse attempt after restart, external invalidation and counter limit. Replay each and randomized safe traces. |
| Replay integrity | Alter expected ID, row boundary, H, placement, revision, status and ghost/placeholder where modeled. Corrupt operation, input type, length and field set. Verify the real driver fails for the intended field, including after a valid prefix. |
| Capacity and cost | Test N, N+1, undersized output and arithmetic overflow with sentinels. Inject initializer failure if applicable. Warm once at capacity, then track at least 10,000 changing pointer moves through hits, misses and full frame production. Require zero allocations and resizes from context, temporary and supplied allocators. Check outputs and leak-free teardown in debug and speed builds. |
| Boundary | Inspect compiler closure and linked replay libraries. Exercise public operations from replay. No Gekko, Metal, GPUI or Raven in production. |

## Standalone acceptance commands

Run from the repository root after implementation with the pinned tools and existing Rust Quint backend installed. The coordinator owns `mise run test`. The following foreground run keeps traces, binaries, complete log and exit status under a unique evidence directory. Preserve failing seeds and files. A missing exit record or truncated log is inconclusive.

```sh
set -eu
mkdir -p .raven
export ODIN_BUILD_ROOT="$PWD/.raven/odin-build"
root=$(python3 -B scripts/odin_paths.py)
run=$(mktemp -d "$root/run.XXXXXXXX")
trap 'rm -rf "$run"' EXIT
export TMPDIR="$run" TMP="$run" TEMP="$run" MISE_OFFLINE=1
d=$(mktemp -d "$PWD/.raven/bento.XXXXXXXX")
export d
echo "$d/verify.log"
rc=0
mise exec -- sh -eu >"$d/verify.log" 2>&1 <<'CHECK' || rc=$?
set -x
p=odin/bento_grid
q=$p/grid.qnt
deps=.agents/skills/odin-package-design/scripts/deps.py
odin version
odin build vendor/raven/cli -out:"$d/raven"
odin check "$p" -no-entry-point -vet
python "$deps" "$p" --forbid vendor/gekko --forbid vendor/raven
python "$deps" "$p/replay" --require "$p" --forbid vendor/gekko
for mode in none speed; do
  odin test "$p" -vet -o:$mode -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/grid-$mode"
done
"$d/raven" lean prove "$p/proofs/Grid.lean"
"$d/raven" quint check "$q"
quint test "$q" --match 'Test$' --backend rust --seed=12345 --out-itf "$d/{test}.itf.json"
for name in pointer keyboard cancel stale hidden full resize reject; do
  test -s "$d/${name}Test.itf.json"
done
odin test "$p/replay" -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
odin build "$p/replay" -vet -vet-packages:main -out:"$d/replay"
otool -L "$d/replay"
"$d/replay" "$d"/*Test.itf.json
RAVEN_RUNNER="$p/replay" "$d/raven" quint test "$q" safe 100 60 12345
quint run "$q" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust --verbosity=1
CHECK
printf 'exit=%s\n' "$rc" >>"$d/verify.log"
exit "$rc"
```
