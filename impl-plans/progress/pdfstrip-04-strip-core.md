# pdfstrip-04-strip-core progress

## Acceptance Criteria
1. `mise run verify:fast` exits 0.
2. Run `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-core --no-capture` against plan 02's wave-1 binary. Do **not** run `formal:verify`, because Lean builds are serialized to plans 02 and 15. The log must have `lean_oracle: COMPARED family=strip cases=<n≥200+fixtures> mismatches=0` and no SKIPPED line. The existing families must still report COMPARED; record any other-family failure as Needs reconciliation.
3. `emaki-core/Cargo.toml` is unchanged (no deps).
4. Every `.rs` file is under 1000 lines.

## Work and evidence
Implemented the Lean reducer and geometry, event diff, seeded invariant test (1000 sequences), and strip oracle differential tests. Lean proves the modeled invariants; Rust agreement and events are tested. Intent and SHA-256 transitions are in `tmp/pdfstrip-20261130/pdfstrip-04-strip-core/intent-core.txt` and `intent-oracle-tests.txt`.

- `CARGO_TARGET_DIR=/tmp/emaki-pdfstrip-04-target mise run verify:fast`: exit 0, 63 tests passed, 0 skipped; `verify-fast-v3.log`.
- `EMAKI_REQUIRE_ORACLE=1 CARGO_TARGET_DIR=/tmp/emaki-pdfstrip-04-target mise x -- cargo nextest run -p emaki-core --no-capture`: exit 0, 63 tests passed, 0 skipped; strip 247 comparisons, 0 mismatches; all existing families compared; `oracle-v3.log`.
- `git diff --exit-code -- crates/emaki-core/Cargo.toml`: exit 0; `manifest-diff.log`.
- Rust line count check: exit 0; `line-count.log`.

Earlier clippy and formatting failures were fixed; logs are retained under the evidence directory. Commands ran on the moving shared tree with build outputs in `/tmp/emaki-pdfstrip-04-target`. Continuation added explicit expected-state tables for every command across all center modes, plus camera, boundary, focus, stack, event, preset, and overview cases in `crates/emaki-core/src/strip/command_tests.rs`. Review and serial integration remain pending.

## Continuation verification (moving shared tree)
- `CARGO_TARGET_DIR=/tmp/emaki-pdfstrip-04-target mise run verify:fast`: exit 0, 67 passed, 0 skipped; `verify-fast-continuation.log`.
- `EMAKI_REQUIRE_ORACLE=1 CARGO_TARGET_DIR=/tmp/emaki-pdfstrip-04-target mise x -- cargo nextest run -p emaki-core --no-capture`: exit 0, 67 passed, 0 skipped, strip 247 cases with zero mismatches, all existing families compared; `oracle-continuation.log`.
- `git diff --exit-code -- crates/emaki-core/Cargo.toml`: exit 0; `manifest-continuation.log`.
- Repository source Rust file-length scan: exit 0; `line-count-continuation.log`.
- Test intent and hashes: `intent-tables.txt`. Lean proves modeled invariants; Rust and event behavior are tested.

STATUS: done — implementation and plan-owned verification complete; formal reviews and serial integration are downstream.
