# Shared native verification contract

Proposed for independent review. Neon’s emaki-layout-repeat-audit found two
runs per cell when both parents ran together. The extra
`-collection:emaki=odin` did not change either package’s imports.

**Invariant.** Each fresh invocation of either parent, both together or the
default test graph runs every cell exactly once. Counts are successful tests.

| Package | Debug | Optimized (speed) |
| --- | ---: | ---: |
| `odin/rich_layout` | 112 | 112 |
| `tests/rich_layout_integration` | 31 | 31 |

These are the `@(test)` declaration counts at the reviewed checkpoint, HEAD
`729c0e70` with the native runner from `d85f2a6b` merged, 286 passes in all.
The earlier 111 and 20 figures (262 passes) were counted at `eec5cbeb` and are
stale: `rust_helper_test.odin` has since added one layout test, while
`clamp_test.odin` (10) and `tab_bare_test.odin` (1) added eleven integration
tests. The still earlier 14-test integration figure is stale too.

`PACKAGES` in `native_check.py` is the single reviewed inventory. The runner
asserts its exact per-package values against real output in both modes. The
regression tests separately compare it with the declarations in the package
sources, and use it symbolically in synthetic scenarios. Neither check takes
its expected value from what it observes, so adding or removing a test
requires a reviewed update to the inventory.

## Ownership and failure behavior

- Add only `test:rich-layout-native`, depending on `builds:prepare` and
  `build:port-raven`. Append it to both `verify:font-catalog` and
  `test:rich-layout`, preserving every dependency. Add `builds:prepare` to
  `parity:rich-layout`. Only mise graph scheduling shares work. No freshness
  keys, cache, markers, skip flags or environment switches.
- Move just the four cells to one Raven-backed Python runner. Keep existing
  collections including emaki, mode flags, `-vet` and memory failure checks.
  Give each package and mode its own binary and complete log in the private
  Raven run directory. Reject collisions before execution. Compare actual
  input paths and contents before and after, including catalog, layout,
  integration, tests and imported sources. Detect additions and deletions too.
- Require a successful exit, clean memory checks and exactly one complete
  successful summary with the expected positive count per cell. Reject
  missing, duplicate, conflicting, zero or mismatched summaries. Propagate
  any failure through Raven and the caller.
- Use a separate task entry for the remaining catalog checks. Keep
  `python -B odin/font_catalog/check.py` as the full entry that always runs
  those checks and the native runner via Raven, obtaining a private run even
  without an outer `RAVEN_RUN_DIR`. Directory presence never selects coverage.
  Retain all other parent work, package boundaries, Lean proofs, Quint replay,
  compiler checks, diagram, typography and default aggregate unchanged.

## Entry points

| File (in `odin/font_catalog`) | Role |
| --- | --- |
| `check.py` | Full direct entry: runs the next two, each in its own Raven run |
| `catalog_check.py` | Catalog checks, used by `verify:font-catalog` |
| `native_check.py` | Regression tests, then the four cells, used by `test:rich-layout-native` |
| `source_set.py` | Before and after source hashes for both checks |
| `test_native_check.py` | Regression tests with a fake command runner |

The full direct entry needs `.raven/raven` (`mise run build:port-raven`). Run it
from the repository root as
`mise exec -- python -B odin/font_catalog/check.py`.

## Acceptance plan

1. Run small regression tests from the shared entry. Exercise valid counts,
   malformed and ambiguous output, zero and wrong counts, memory errors and
   failing exits despite good output. Check failure propagation, unique
   artifact paths, source changes, full versus task dispatch and fresh work
   on repeated calls. Check each parent closure and the combined four cells.
2. The coordinator runs `git diff --check HEAD`, the supplied HEAD-based
   task graph guard and `mise run --jobs 1 verify:font-catalog ::: test:rich-layout`.
   Neon checks the four distinct summaries (286 passes), artifact ownership,
   failure propagation and preserved gates against the audit.
3. For independent reproduction with pinned mise tools, run
   `mise run verify:font-catalog` and `mise run test:rich-layout` separately,
   then the full Python entry above without an outer run directory. Expect
   the same matrix each time and each entry’s remaining checks. The coordinator
   owns the later `mise run test`. Record final exit status and complete log
   path for each check. Incomplete logs cannot establish a pass.
