# Document-surface lasso: implementation

Implements `design.md` for Odin dev-2026-12 on macOS. Only `odin/lasso/**` was
written. No other package, task, dependency or `tests/lasso_oracle` file was
touched.

## Verification

The coordinator ran `mise run test:lasso`. Both builds passed 44 core
and 12 layout tests, and matched Rust on 8,192 polygons and 4,520 UTF-8
ranges. The final-tick allocation sweep tracks both the adapter and
controller, including retained pending points. Two replay tests checked
success and detection of corrupted state. Raven audited 138 theorem
declarations. Quint passed ten fixed runs, 100 generated replays and
1,000 simulations.

## Round 2 changes


Addresses the six items in `review.md`. Public API is unchanged and
source-compatible for editor integration.

1. Adapter `tick`, duplicate `release` and obsolete-token zero-allocation tests
   added (`layout/adapter_test.odin`), including OOM at every allocation of
   the final tick with the tick budget preserved.
2. `extraction_matches_reference_hits` now compares distinct text block ids and
   first-hit order. `expand_sentence` and `overlaps` are asserted to allocate
   nothing. A failed replacement of a Pending stroke and an emitted Selection
   outliving a destroyed controller are tested in `controller_test.odin`.
3. Lean: `rightScan_stops` (exact right-scan stop: terminator at `j` gives
   `j+1` with `[i,j)` clean, else EOF with `[i,m)` clean, given fuel
   `m - i <= f`), plus `esc`/`esc_once` and `startAt`/`start_cancels_only_pending`.
   The closing comment in `Lasso.lean` states exactly what is and is not
   proved: the file models the controller; release's size check and rollback,
   allocation atomicity, UTF-8 validation and refinement of the Odin code are
   covered by Quint/ITF replay and tests, not by theorems. No `sorry` or new
   axioms were introduced.
4. `extract` switches exhaustively on `Target_Kind`; a corrupt value on a hit
   target returns `.Invalid_Data` before anything is allocated, so text and
   media counts always equal what is filled. The adapter does the same for
   `rl.Segment_Kind` and frees its buffer on that error.
5. `surface_for` converts only when a frame source, a snapshot and equal
   revisions are all present; otherwise it passes an absent frame, which the
   controller treats exactly as an unavailable one (stays Pending, spends a
   tick on `tick`). `release` with fewer than three samples forwards without
   converting. Consequence: producer errors in rows that would be discarded
   anyway are no longer surfaced; coherent inputs are validated as before.

## Layout

| File | Role |
| --- | --- |
| `geometry.odin` | `Point`, `Box`, `overlaps` (i128 widening, inclusive touch) |
| `sentence.odin` | `expand_sentence` (valid-UTF-8 floor, terminators, no trim) |
| `extract.odin` | `Target`, `Block`, `Frame`, `Snapshot`, `Selection`, `extract`, `Error` |
| `controller.odin` | `Controller` (Idle/Drawing/Pending), start/move/release/publish/tick/escape |
| `input.odin` | window-pixel and integer to local `Point` conversion |
| `layout/adapter.odin` | `rich_layout.Target` to `lasso.Target`, dispatch helpers |
| `proofs/Lasso.lean` | arithmetic, boundary, provenance and controller obligations |
| `session.qnt` | bounded controller model, `safe`, ten named `*_run` cases |
| `replay/main.odin` | ITF replay through the production controller |
| `tests/*.itf.json` | hand-reduced passing trace and the altered-selection regression |
| `*_test.odin`, `layout/adapter_test.odin`, `replay/replay_test.odin` | native tests |

The parent package imports only `base:runtime`, `core:unicode/utf8` and
`core:math`. `layout` is the only package importing `../../rich_layout`.
`replay` imports the parent and `../../../vendor/raven/quint-odin`.

## Public API

Fixed oracle contract (unchanged from the design):

```odin
Point :: struct {x, y: i32}
Box :: struct {x0, y0, x1, y1: i32}
overlaps :: proc(poly: []Point, box: Box) -> bool
expand_sentence :: proc(text: string, from, to: uint) -> (lo, hi: uint)
```

Extraction: `extract(poly, targets, blocks, allocator) -> (Selection, Error)`.
`Error` separates `Missing_Block` (unavailable, retried by the controller) from
the hard errors `Invalid_Utf8`, `Invalid_Data` (duplicate block ids),
`Overflow` and `Out_Of_Memory`. `Selection` owns `ranges`, `text` and `media`
from the stored `allocator`; `selection_destroy` frees and zeros it.

Controller (`Controller`, explicit allocator via `controller_init`,
`controller_destroy` releases points without emitting):

| Call | Behavior |
| --- | --- |
| `controller_start(c, sample, start_revision)` | missing sample is ignored; replaces Drawing silently; replacing Pending returns one `Stale_Layout` cancellation for the old token; token exhaustion is `Overflow` and atomic |
| `controller_move(c, sample)` | appends while Drawing only |
| `controller_release(c, last, surface)` | Drawing only; fewer than three samples is `Invalid_Polygon`; otherwise one attempt with zero ticks; unavailable leaves Pending |
| `controller_publish(c, token, surface)` | Pending and current token only; retries without spending a tick |
| `controller_tick(c, token, surface)` | counts one tick and retries; an unavailable second tick is `Stale_Layout` |
| `controller_escape(c)` | cancels Drawing or Pending once |

`Surface{frame, snapshot: Maybe(...)}` keeps absence separate from revision
zero. An attempt runs only when both exist and `frame.revision ==
snapshot.revision`; the check precedes every read, so stale bytes are never
relabeled. The completion path is private, so no caller can emit without it.

Adapter (`lasso_layout`): `convert`/`converted_destroy` and the helpers
`release`, `publish`, `tick`. The helpers convert, dispatch and free the
converted array before returning; obsolete tokens and non-Drawing releases
return before converting or allocating. Errors are `lasso.Error`.

## Semantics chosen where the Rust original is wrong or ambiguous

* **Reversed spans.** The original takes `min(from)` / `max(to)` over raw spans,
  so a later reversed hit (e.g. 12..3 after 0..1) shrinks to 3 and its sentence
  is lost. Each span first collapses at its own start (`to := max(from, to)`),
  then the block envelope is `min` starts and `max` corrected ends
  (`extract_test.odin: reversed_and_nested_spans`, Lean `merge_envelope`).
* **Hit tests.** Same witnesses as Rust (corners, integer center, vertices in
  the closed box, edge pairs), all through i128. A reversed raw box is
  processed raw; only ordered boxes are the extraction contract.
* **Empty position after punctuation** starts the next sentence, which can be
  empty at EOF (`huge_offsets_clamp`). At EOF with no terminator the left scan
  still finds the last sentence.
* **Rounding.** `local_point_from_window` rounds with `v - trunc(v)` instead of
  `floor(v + 0.5)`, which misrounds 0.49999999999999994.
* **Revision.** The Rust machine delegated freshness to a callback and exposed
  unconditional completion; here equality is enforced inside every attempt. The
  optional start revision is provenance only, so a newer coherent pair is
  accepted on retry.

## Failure and ownership

All fallible work is staged and committed by transfer. `extract` frees its
scratch (hit flags, groups) with `defer` and frees ranges/media when a later
allocation fails. `controller_release` removes a just-appended endpoint when
extraction hits a hard error and keeps the stroke in Drawing, so a retry
appends it exactly once. `controller_start` allocates the new buffer before
touching the old stroke. Growth copies into a new buffer and frees the old one
only after the copy; no pointer into the buffer is kept. Point storage is freed
at every terminal transition, so an Idle controller holds no allocation.

Cost: `overlaps` is O(vertices) time and O(1) scratch with no allocation;
`expand_sentence` is O(n) time and O(1) scratch. Grouping is O(hits x groups)
and `extract` allocates one bool per target (design allows allocation outside
overlap and expansion). Block lookup is linear in the snapshot per distinct
hit block.

## Tests and the mutants they catch

| Mutant | Caught by |
| --- | --- |
| strict-edge (`<` instead of `<=`) | `grid_matches_inclusive_interval_intersection`, `inclusive_touch_cases`, `mutation_witnesses` |
| narrow product (i32/i64 cross) | `full_i32_range_does_not_wrap`, `mutation_witnesses`, Lean `prod_exceeds_i64` |
| trim whitespace | `whitespace_and_separators_are_preserved`, `rust_sentence_cases` (`[6,7)` keeps the space), `.. " Dos."` controller cases |
| reordered groups | `interleaved_blocks_media_gaps_and_crop` (9, 2, 9) |
| omitted revision check | `revision_mismatch_blocks_every_read`, `media_only_and_empty_emit_on_coherent_revisions`, layout crossed snapshots |
| publish counts as a tick | `tick_budget_and_publish_does_not_spend_it` |
| double emit | `immediate_emit_once`, `escape_in_each_phase`, `duplicate_run` |
| floor instead of truncating center | `negative_and_odd_centers_truncate_toward_zero` |
| raw reversed aggregation | `reversed_and_nested_spans` |

`every_allocation_failure_is_clean`, `every_allocation_failure_retries_cleanly`,
`hard_errors_preserve_pending_and_tick_budget` and
`every_adapter_allocation_failure_retries_cleanly` fail every allocation index
once and check the error, the unchanged logical state, a clean retry and
`live == 0`. `all_byte_pairs_match_reference` sweeps every byte pair against an
independent boundary-list reference.

Layout integration builds real `Visual_Row`, `Geom_Run` (including a composing
run), `Block_Ref` (nonzero line start) and `Media` values and runs them through
`rich_layout.snapshot_to_targets` at two revisions, then through the adapter
and controller (crossed, missing and coherent pairs, saturated far edge,
underflow, reversed offsets, max `u64` ids, invalid line).

## Proof coverage

`Lasso.lean` proves, over `Int`/`Nat`/`List`: the i32 difference and product
bounds, the 2*D*D determinant bound and its i128 fit, that D*D is attained and
exceeds i64, the center sum range and truncating half, inclusive segment
endpoints and point segments, short-polygon exclusion, media provenance, crop
enclosure and absence-iff-no-hits, the span envelope, the floor
specification and monotonicity, both scans, `lo <= f <= t <= hi <= m` and the
byte-level bounds, revision agreement for emission, publish-miss state
preservation, the one-tick pending budget, obsolete-token silence, single
emission and token monotonicity.

It does **not** prove: the tighter upper bound D*D for a single determinant
(only the 2*D*D bound and attainment of D*D), native i128/uint behavior, UTF-8
decoding, allocator behavior, adapter fidelity or the Quint model. Those are
covered by the native tests and the replay.

`proofs/Lasso.lean` was edited by another process during this session (it
rewrote `if_pos`/`if_neg` to the repository's `ite_eq_left`/`ite_eq_right`
convention, as used in `odin/hop/proofs/Verified.lean`). That change was kept.

## Quint model and replay

`session.qnt` models phases, token, stored samples, ticks, start revision, the
step's terminal event and per-token terminal history. `safe` checks phase
shape, clean idle and drawing states, the pending budget, `hist_exact`
(terminal-event uniqueness), coherent emission, token isolation and silent
obsolete deliveries. Named cases: `immediate_run`, `publish_retry_run`,
`missing_block_run`, `mismatch_run`, `last_tick_run`, `deadline_run`,
`escape_run`, `replacement_run`, `invalid_run`, `duplicate_run`.

`replay/main.odin` derives every outcome from the decoded inputs: fixed local
samples, surfaces from `ifr/isn/iblk`, real extraction over the revision
fixtures (revision 1 gives `"One."`, revision 2 gives `" Dos."`), and the
history from the events actually returned. It compares phase, token, sample
count, ticks, start revision, event kind/token/reason/content and history.
A hand-written passing trace and an altered-selection regression live in
`tests/`; model-generated traces go under `.raven`.

## Commands to run

From the checkout root (the coordinator owns task integration; `mise.toml` was
not edited):

```sh
mkdir -p .raven/lasso
odin test odin/lasso -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/lasso-test
odin test odin/lasso -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/lasso-test-speed
odin test odin/lasso/layout -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/lasso-layout-test
odin test odin/lasso/layout -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/lasso-layout-test-speed
odin test odin/lasso/replay -vet -vet-packages:main -out:.raven/lasso-replay-test
.raven/raven lean prove odin/lasso/proofs/Lasso.lean
.raven/raven quint check odin/lasso/session.qnt
quint test odin/lasso/session.qnt --match '_run$' --backend typescript --seed=12345 --out-itf ".raven/lasso/{test}.itf.json"
odin build odin/lasso/replay -vet -vet-packages:main -out:.raven/lasso-replay
.raven/lasso-replay .raven/lasso/*_run.itf.json odin/lasso/tests/immediate.itf.json
RAVEN_RUNNER=odin/lasso/replay .raven/raven quint test odin/lasso/session.qnt safe 100 60 12345
quint run odin/lasso/session.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
```

`odin/lasso/tests/altered-selection.itf.json` must fail (step 3, field
`s.ev.sel`); `replay_test.odin` asserts that. Package boundaries:

```sh
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" odin/lasso --forbid odin/rich_layout --forbid vendor/gekko
mise exec -- python "$deps" odin/lasso/replay --forbid odin/rich_layout --forbid vendor/gekko
mise exec -- python "$deps" odin/lasso/layout --require odin/rich_layout
```

Also confirm the linked headless consumer has no Metal/AppKit (for example
`otool -L` on the built replay binary). A failing Quint seed or trace should be
kept under `.raven`, minimized, and moved to `odin/lasso/tests` as a regression.
