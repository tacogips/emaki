# Bento grid implementation

## Coordinator verification

`mise run verify:bento-grid` passed the 77-theorem Lean audit, 8 directed
traces, 100 generated trace replays, 5 negative tests and 1,000 model runs.
The expanded suite passed 35 tests in both modes. [Neon review](review-r2.md)
approved the three production fixes. A subsequent pointer regression exercises
the ghost position on rejected preview updates. This package remains headless.

## Round 2 fixes (review F1-F3)

- F1 `interact.odin` `build_preview`: lays out into `frame_stage` and swaps it
  with `preview` only on success, so an `.Invalid_Geometry` move leaves the prior
  preview and target intact. Still allocation-free.
- F2 `grid.odin` `grid_init`: sets `frame.narrow = is_narrow(DEFAULT_METRICS)`.
- F3 `frame.odin` `emit_visual`: the wide pair guard now also requires
  `finite(m.x + cw)` and `finite(x2 + cw)`.
- Regression tests at the end of `grid_test.odin`: `test_f1_failed_preview_keeps_prior_preview`
  (keyboard path only; the pointer path shares `build_preview`),
  `test_f2_init_reports_default_narrow`, `test_f3_wide_pair_right_edge_must_be_finite`.
- Not changed: Lean, Quint and replay. They model unbounded rows and preview
  overflow is outside their domain. The replay driver is unaffected.

Run: `mise run verify:bento-grid` (coordinator gate).

## Files

| File | Content |
| --- | --- |
| `grid.odin` | Types, caller-sized storage, `grid_load` normalization, queries, visibility, drop projection and `grid_drop`. |
| `frame.odin` | Metrics validation, logical frame layout, `grid_set_metrics`, row and cell hits, `classify_drop`. |
| `interact.odin` | Session transitions, `grid_view`, `grid_committed` and inspection accessors. |
| `grid_test.odin` | Unit, exhaustive differential, correction, hit-zone, frame, interaction, capacity, failure-injection and allocation tests. |
| `proofs/Grid.lean` | Drop mathematics. |
| `grid.qnt` | Bounded state-machine model with `safe` and eight directed runs. |
| `replay/main.odin`, `replay/replay_test.odin` | Strict ITF replay driver over the public API and its tamper tests. |

Package `emaki_bento_grid` imports only `core:mem`. It does not import Gekko, Metal, GPUI, Raven or any platform code. The replay package imports the package and `vendor/raven/quint-odin`.

## API shape

- **Storage.** `grid_init(g, Config{ids, counter_limit}, allocator)` allocates every slice once: two logical banks, three frames, projection scratch and seen flags. `grid_destroy` frees them with the same allocator. A partial init failure frees what it allocated. No other procedure allocates.
- **Identity.** IDs are opaque `u64`. Catalog slots are dense, `index` is sorted by id and searched with binary search, so memory never depends on the largest id. Each bank holds one flattened `order` of slots and one `lens` array of row widths.
- **Import.** `grid_load(items, Raw_Rows, hidden)` is the only operation that changes membership. Raw rows are `ids` plus `ends` offsets and are validated before any write. Catalog duplicates keep the first id and height. Hidden ids are intersected with the catalog. Rows are chunked into pairs and a trailing single, empty rows are dropped, and unseen catalog members are appended as singles. An identical result is a successful no-op.
- **Edits.** `grid_set_visible`, `grid_toggle_visible`, `grid_drop` and `grid_set_metrics` take the expected revision. Each returns `Outcome{status, changed}`. All build into staging, validate, then swap, so a failure leaves everything intact.
- **Drop.** `project_rows` applies the design table in one pass. `grid_preview_rows` and `grid_drop` use it. Preview, session preview and commit share it.
- **Frame.** `build_frame` lays out visible members, filters hidden ones, splits pairs in narrow mode and stretches cells to the row height. The committed frame is an immutable hit frame. The preview frame is a separate bank holding the projected layout with exactly one placeholder cell.
- **Interaction.** `grid_begin_pointer/keyboard`, `grid_move_pointer/keyboard`, `grid_commit_pointer/keyboard`, `grid_cancel`, `grid_view`.
- **Headless verification.** `grid_committed`, `grid_session_state`, `grid_tokens_issued`, `grid_metrics` and `grid_catalog` let the replay observe state without package internals.

### Status precedence

Edits check revision first. A drop then checks unknown ids, same id and hidden endpoints in that order. Session events check idle, stale revision, stale token and modality in that order. Begin checks revision, busy, the source, then token exhaustion. These orders are modeled in `grid.qnt`.

### Counters

`counter_limit` bounds both the revision and the token counter (0 means `max(u64)`). A change that would exceed it returns `Exhausted` before any mutation. Tokens are issued monotonically and never reused after cancel or an unchanged commit.

## Deliberate corrections to the Rust behavior

1. A missing anchor no longer appends the dragged id. `grid_drop` rejects unknown, identical and hidden endpoints with `Unknown_Id`, `Same_Id` and `Hidden_Id`.
2. An unknown dragged id can no longer report a change that normalization later erases.
3. Unknown ids are not treated as visible. `grid_visibility` returns `known`, and visibility mutations reject unknown ids.
4. Normalization is explicit at import (`grid_load`). A failed drop never repairs persisted rows.
5. Invalid pointer coordinates are rejected before comparison. A nonfinite point is `Invalid_Input` and preserves the previous frame. `classify_drop` returns no placement for NaN, infinities or values outside `[0,1]`.
6. A release at a new point resolves that point first. A miss returns `No_Target` and never commits the old target.

## Choices the design left open

- **Heights.** Card heights are per catalog item (`Item.height`). They are set at load and reset by the next load. There is no separate height mutation.
- **Pointer miss on commit.** `grid_commit_pointer` on a miss rejects with `No_Target` and changes nothing, including the previous target. The host sends a move first if it wants the target cleared. Cancel stays available.
- **Unchanged commit.** An unchanged commit ends the session without advancing the revision. An unchanged `grid_drop` keeps a session. Any changed publish retires the session.
- **Narrow rows.** Each card of a narrow pair has its own visual row. Hits classify the single visible candidate with left/right, and the logical row still decides before/after.
- **Metrics.** Collapsed edges (`x + width == x`, zero-width columns) and non-finite results are rejected as `Invalid_Geometry`. With `row_gap > 0` the next top must exceed the previous bottom.
- **Replay and model scope.** Model ids are small integers. The `u64` extremes, sparse ids, float thresholds and non-finite input are covered by native tests, not by Quint. Heights in the model are `10 * (1 + slot % 5)`, with pointer samples chosen so integer comparisons match the f32 tests exactly.

## Verification content

- **Reference.** The three Rust tests are ported. The exhaustive test enumerates 0 to 4 ids (including 0 and `max(u64)`), every order, every partition into ones and twos, every hidden subset, every distinct visible endpoint pair and all four placements. It compares rows, change flags, visible rows, previews and flat sequences against an independent array-based oracle that ports the Rust `Vec` algorithm. A dirty-import test enumerates short sequences with duplicates, an unknown id, empty and wide rows and a repeated catalog entry, then checks the oracle, all-items order and idempotence.
- **Not done: Rust fixtures.** I did not generate fixtures from the original Rust crate (no `cargo` run, no network). The independent exhaustive Odin oracle stands in, as the design allows. A cargo-generated fixture set would add independence from my reading of the Rust code.
- **Lean.** `proofs/Grid.lean` proves the theorems listed in its header. It needs only core Lean. Check it reports no `sorry` or new axiom.
- **Quint.** `grid.qnt` has `safe` plus `pointerTest`, `keyboardTest`, `cancelTest`, `staleTest`, `hiddenTest`, `fullTest`, `resizeTest` and `rejectTest`. The runs use mid-chain `.expect(...)` to assert outcomes along the path. That assumes the installed Quint 0.35 allows `expect` between `then` steps. If it does not, move those predicates into the final `safe`-style check.
- **Replay.** The driver is strict about fields, types, ranges, enum tags and canonical unused inputs. It observes every state field and the previous-state witness through the public API. `replay_test.odin` mutates one field per step across the initial and later states and checks the failing step and field.
- **Allocation.** `test_warm_pointer_moves_do_not_allocate` runs 10,000 changing moves with hits and misses after one warm move and requires zero allocations and frees from the context and temp allocators. `test_init_failure_unwinds_every_partial_allocation` injects a failure at every allocation index.

## Standalone acceptance commands

Run from the repository root with the pinned tools. The coordinator owns `mise run test`. This is the block from the design, unchanged.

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

A missing `exit=` line or a truncated log means the run is inconclusive. Keep failing seeds and files under `.raven`. Once the checks pass, the coordinator should add a `test:bento-grid` task that runs this block, and a minimized failing trace under `tests` for any divergence found.
