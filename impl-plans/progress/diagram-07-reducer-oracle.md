# diagram-07 reducer progress

Implementation started: `reducer.rs` now contains error types, history inspection/clear, and ID resolution primitives. The operation wire contract, batch execution, undo/redo, unit coverage and Lean differential test remain unimplemented. All acceptance criteria remain open except the scoped package check. Formal review and integration remain downstream.

- `CARGO_TARGET_DIR=/tmp/emaki-diagram07-target mise run check-pkg emaki-diagram-core`: exit 0; log `tmp/diagram-20261201/diagram-07-reducer-oracle/check-02.log` (shared tree; existing unused dependency warning).

Continuation: added `short_ids`, catalog-independent `undo`/`redo`, and two focused unit tests. The operation wire contract, atomic batch implementation, required behavioral coverage, and reducer oracle remain outstanding. The plan is incomplete; formal review and integration are downstream.

- `mise run check-pkg emaki-diagram-core`: exit 0, `check-03.log`.
- `mise x -- cargo nextest run -p emaki-diagram-core reducer`: exit 0, 2 passed, `reducer-tests-03.log`; this does not cover the unimplemented batch behavior.
- `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-diagram-core --test lean_oracle --no-capture`: exit 101, no `lean_oracle` target, `oracle-03.log`.
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings`: exit 0, `clippy-03.log`.

Logs are under `tmp/diagram-20261201/diagram-07-reducer-oracle/` and reflect the shared working tree.


Continuation 04: added `DeleteMode`, the ten `ReducerOp` serde variants, `known_op_fields`, `BatchOutcome`, and a wire-contract unit test in `reducer.rs`. Atomic `apply_batch`, catalog and geometry validation, required reducer cases, and the `lean_oracle` integration test are still missing. Acceptance remains open; review and integration remain downstream.

All commands used `CARGO_TARGET_DIR=/tmp/emaki-diagram07-target` and logs are in `tmp/diagram-20261201/diagram-07-reducer-oracle/`:
- `mise run check-pkg emaki-diagram-core`: exit 0 (`check-05.log`).
- `mise x -- cargo nextest run -p emaki-diagram-core reducer`: exit 0, 3 passed (`reducer-tests-04.log`).
- `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-diagram-core --test lean_oracle --no-capture`: exit 101, target absent (`oracle-04.log`).
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings`: exit 0 (`clippy-04.log`).

Continuation 07: implemented atomic batches, touched-catalog validation, cascade/detach, history, style cycle checks and all operation variants. Added focused rollback/index, ID-prefix and stale-port tests plus 260 seeded Lean differential sequences exercising subOp tags 0–8 and replaceCatalog. The current implementation-phase acceptance gates pass on the shared working tree; independent review and serial integration remain downstream. Lean proofs were reused; these tests compare the Rust implementation against the existing oracle rather than proving the Rust implementation.

Final scoped logs under `tmp/diagram-20261201/diagram-07-reducer-oracle/` (`CARGO_TARGET_DIR=/tmp/emaki-diagram07-target`):
- `mise run check-pkg emaki-diagram-core`: exit 0, `check-final-07.log`.
- `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-diagram-core --test lean_oracle --no-capture`: exit 0, 3 tests; 260 comparisons, 0 mismatches, `oracle-final-07.log`.
- `mise x -- cargo nextest run -p emaki-diagram-core reducer`: exit 0, 6 tests, `reducer-final-07.log`.
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings`: exit 0, `clippy-final-07.log`.
- `mise x -- rustfmt --edition 2024 --check crates/emaki-diagram-core/src/reducer.rs crates/emaki-diagram-core/tests/lean_oracle.rs`: exit 0, `fmt-final-07.log`.

Self-check correction: an update retaining the existing shape now succeeds even when that shape has been removed from the catalog; a focused test covers this alongside stale-port detach. All five scoped gates were rerun on the final source with the same commands and counts as above, exit 0: `check-final-08.log`, `oracle-final-08.log` (260 comparisons, 0 mismatches; 3 tests), `reducer-final-08.log` (6 tests), `clippy-final-08.log`, and `fmt-final-08.log`. Logs remain under the plan evidence directory.
