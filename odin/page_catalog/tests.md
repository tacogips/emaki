# Page catalog: independent test review

## Status (round 4)

I executed nothing again. `mise run build:port-raven` was refused ("requires
approval"), so I did not reach `check.py`. Nothing here is my own pass or fail.

- Run `.raven/page-catalog-run.08569wtk` (verify attempt 3) failed at
  `test-package-debug`: 1 of 34 tests, `test_fractional_device_scale`.
- Cause: the old point `{100.5, 130.25}` divided by 1.5 gave x = 67 exactly, so
  the "fractional logical point" assertion failed. The test input was wrong.
  Production code was not at fault.
- The implement step changed the point to `{100.75, 130.25}`. By hand it gives
  80.6 / 104.2 at 1.25 and 67.1667 / 86.8333 at 1.5, so both axes are fractional
  at both scales. This is a reading check only.
- Still unverified: the `-vet` build of the edited tests, the stages after
  `test-package-debug`, and the F1 to F4 gate edits in `check.py`. The last
  recorded full pass (`o0dpk55o`) predates all of them.

Next run, from the repository root: `mise run build:port-raven`, then
`mise exec -- python -B odin/page_catalog/check.py`. If the float tests fail,
check the 2^52-scale expectations first.

The round 3 notes below remain accurate for everything else.

## Status (round 3)

I executed nothing in this round. `mise run build:port-raven` and
`mise exec -- python -B odin/page_catalog/check.py` were both refused
("requires approval"). Nothing below is my own pass or fail. It is the
evidence I read from earlier runs, plus what I could check by reading.

### Evidence found on disk

| Run | Time | Verdict | What it covers |
| --- | --- | --- | --- |
| `.raven/page-catalog-run.qyamgwt0` | 02:20 | fail at `lean-prove` | Before the Lean repair. Later stages never ran. |
| `.raven/page-catalog-run.o0dpk55o` | 02:28 | **pass**, 354.6 s, seed 20261216 | After the Lean repair (02:21). Every stage 000 to 077 exited as expected. |

Run `o0dpk55o` is the newest recorded pass. Its manifest is
`.raven/page-catalog-run.o0dpk55o/manifest.json` and its log is
`.raven/page-catalog-check.log`. It covered all of these:

- production closure and vet;
- debug and speed `odin test` with memory tracking, in the package and the consumer;
- `otool` linkage checks;
- compare of Odin against the Python reference and the Lean oracle, in debug and speed;
- `lean-prove`, `lean-olean` and `lean-oracle`;
- `quint check`, `quint test`, Raven directed replay and random replay;
- staged clean copy, 8 mutants and the shrink control.

**That pass is stale.** These files changed after it, at 02:37 to 02:39:
`check.py` (02:39), `gesture_test.odin`, `grid_test.odin` and `range_test.odin`
(02:37), and `implementation.md`. The changes are the F1 to F4 review fixes. They include
new float tests whose expected values were derived by hand, a new `core:math`
import, a changed `omit-range-base` mutant edit and stricter replay and leak
assertions. Production sources (`grid.odin`, `range.odin`, `gesture.odin`) and
the proofs were not changed after the pass. So the Lean, Quint and compare
evidence still describes the current production code. The native-test and gate
evidence does not.

### To reproduce

From the repository root:

```
mise run build:port-raven
mise exec -- python -B odin/page_catalog/check.py            # default seed 20261216
mise exec -- python -B odin/page_catalog/check.py --seed 7   # a second seed
```

The run writes `manifest.json`, `combined.log` and per-stage logs under a fresh
`.raven/page-catalog-run.*` directory. A run passes only if the manifest
verdict is `pass`, the exit status is 0 and the combined log ends with the
completion line. A truncated log is not a pass. The F1 fix means the gate no
longer rewrites `.raven/page-catalog-check.log`, so read the newest run
directory, not that file, for the new run.

## Unverified since the last pass

| Area | What is unverified |
| --- | --- |
| Native tests | `test_bad_point_precedes_storage_full`, `test_enter_on_empty_document`, `test_fractional_device_scale`, `test_offsets_near_extent`, `test_fractional_scale_layout_and_hits`, and the trailing-gap scroll cases in `range_test.odin`. Their expected float values are hand-derived. |
| Native tests | The `core:math` import in `gesture_test.odin` compiles under `-vet`. |
| Gate | `-vet` on all 8 staged mutants. The `omit-range-base` edit (`base := u64(d.pages.start)` to `base := u64(0)`) must match exactly once and stay vet-clean. |
| Gate | The check for cross-stage contamination, rooted at `<run>/stage/`. |
| Gate | Random replay asserts `leaks=0 bad_frees=0`. Raven `quint replay` and `quint test` must match the vetted replay on trace count, step total and witness counts. |
| Gate | The derived test count rises. The gate computes it from the sources. |

If a run fails, read the failing stage log under the new run directory first.
The likely culprits are the hand-derived float expectations at 2^52 scale and
under 1.25x and 1.5x scale. FMA contraction in `y_origin` is the next suspect.

## What I checked by reading

- **Rust test coverage.** The three tests in `catalog_grid.rs`
  (`grid_hit_and_fit`, `browse_and_select_routing`,
  `catalog_rows_and_normalization`) each have an Odin counterpart in
  `grid_test.odin`. The `visible_rows` rows (0..2, 2..5, 8..10) are in
  `range_test.odin`.
- **Wheel policy.** `wheel_consumes` in `grid.odin` matches `catalog_view.rs`.
  The only addition is that nonfinite input bubbles.
- **Mutant witnesses.** I recomputed the four compare-mutant witnesses by hand
  against the Python reference in `check.py`: `V.10.0.10.1.480.160`
  (`2 5 2 5` becomes `2 4 2 4`), `P.10.3.8.2.1.2` (`5 7` becomes `2 4`),
  `N.1024` (`10000 0` becomes `9999 0`) and `A.10.3.8.5` (`-` becomes `8`).
  Run `o0dpk55o` also showed these four compare mutants accepted and the four
  replay mutants rejected with exit 1 after a clean baseline.
- **Gesture invalid-down behavior.** `on_down` retires the previous capture
  before it validates, so an invalid down drops the old capture without a
  `Cancelled` event. `test_down_precedence` asserts this.
- **Gate fail-closed paths.** `check.py` rejects a missing row, an extra row,
  a changed row order, a changed test count, forbidden flags, a test source
  without `#+test`, and test sources in the production closure.

## Open gaps (no gate edit made, because I cannot run one)

1. **Native tests are not mutation-checked.** Four mutants are killed by the
   compare corpus and four by Raven replay. `stage_tree` strips every
   `_test.odin` file, so no native test is shown to be sensitive to a
   production change. Add staged mutants that run `odin test` and must fail the
   intended test. Good candidates are `<` to `<=` in `hit_candidate` seam
   ownership, the `wheel_consumes` strictness, centering in `fit_page`, and the
   `Storage_Full` capacity check in `on_move`. Each needs a clean baseline first.
2. **The leak gate has no negative control.** Nothing proves the tracking
   allocator would fail the run. Add a staged test that leaks on purpose and
   require the gate to reject it for that reason.
3. **No mutant covers the Lean oracle.** Mutate `Oracle.lean` and require the
   Lean-versus-Python disagreement.
4. **Float coverage is native-test only.** The proof and compare corpus use
   integer rows with gap 0 and card 120, so fractional scale and gap > 0 have
   no differential reference.
5. **Stale doc comment.** The `fit_page` comment in `grid.odin` says "an
   infinite ratio selects height and a zero ratio selects width". Those aspects
   are rejected earlier, so that sentence cannot happen. I did not edit
   production.
