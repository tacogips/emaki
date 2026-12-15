# odin/strip Independent Review (Round 2)

## Verdict: APPROVE

All Round-1 findings (blocking finding 1, major finding 2, minor findings 3 and 4, and the practical polish items in finding 5) are resolved in the current tree (`6bf221f`) and independently verified end-to-end. `odin/strip/review.md` is intact.

Although the earlier Round-2 `implement` and `test` agent turns could not execute toolchain commands due to shell approval denials, both the coordinator (`6bf221f`, reflected in `implementation-r2.md` and `tests-r2.md`) and this independent review executed the full verification suite against the actual current files—including `deps.py`, both `-o:none` and `-o:speed` 34-test Odin builds with `-vet` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, Rust oracle parity (`parity:strip`), Lean + Quint + ITF replay (`verify:strip`), and the composite `mise run test:strip` target. Every check exited `0` with complete logs preserved under `.raven/strip-review-r2-logs/`.

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` against the current working tree, with terminal exit codes and complete logs preserved under `.raven/strip-review-r2-logs/`.

| Check | Command | Exit | Result | Complete Log Path |
| --- | --- | --- | --- | --- |
| Package boundary | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip --forbid vendor/gekko` | `0` | Pass (`odin/strip` only; imports remain `base:runtime` and `core:mem` only; zero Gekko/GUI/IO/temp_allocator deps) | `.raven/strip-review-r2-logs/deps.log` |
| Odin tests (`-o:none`) | `mise exec -- odin test odin/strip -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-r2-none` | `0` | Pass (`Finished 34 tests in 1.077969s. All tests were successful.`, 0 leaks / bad frees) | `.raven/strip-review-r2-logs/odin-test-none.log` |
| Odin tests (`-o:speed`) | `mise exec -- odin test odin/strip -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-r2-speed` | `0` | Pass (`Finished 34 tests in 25.325ms. All tests were successful.`, 0 leaks / bad frees) | `.raven/strip-review-r2-logs/odin-test-speed.log` |
| Rust oracle parity | `mise run parity:strip` | `0` | Pass (`Matched 4480 Rust carousel transitions (none)` and `(speed)`) | `.raven/strip-review-r2-logs/parity-strip.log` |
| Lean + Quint + Replay | `mise run verify:strip` | `0` | Pass (Lean: `157 declarations, 110 theorems, only propext/Classical.choice/Quot.sound`; Quint: 6/6 named `*Test` pass; replay tests: 4/4 pass; 6 named ITF traces + 100 seeded traces replayed with `leaks=0 bad_frees=0`; 1,000-sample `quint run` invariant `safe` pass, `No violation found`) | `.raven/strip-review-r2-logs/verify-strip.log` |
| Full strip suite | `mise run test:strip` | `0` | Pass (`parity:strip` + `verify:strip` + 34/34 native tests at `none` and `speed`, finished in 64.32s) | `.raven/strip-review-r2-logs/test-strip.log` |

---

## Round-1 Finding Resolution Audit

| # | Round-1 Finding | Current Source Verification | Status |
| --- | --- | --- | --- |
| 1 | **[Blocking]** Incorrect event expectation in `boundary_test.odin:41-50` | Preserved from coordinator commit `9546960`. `odin/strip/boundary_test.odin:47-56` expects `{ev_layout(), ev_removed(max(u64))}` when closing to the right of focus, then reinserts `max(u64)` and closes `0` to the left of focus expecting `{ev_layout(), ev_focus(0, true, max(u64)), ev_removed(0)}`. Passes at `-o:none` and `-o:speed`. | **Resolved** |
| 2 | **[Major]** Stale/contradictory status in `tests.md` and `implementation.md` | Preserved from coordinator commit `9546960`. `tests.md` and `implementation.md` accurately reflect the `9546960` baseline. Round-2 additions are recorded in `implementation-r2.md`, `tests-r2.md`, and this `review-r2.md` with `review.md` left intact. | **Resolved** |
| 3 | **[Minor]** `resolve_width` doc comment contradicted unknown-kind fallback | `odin/strip/geometry.odin:25-43`: comment now states that an unknown `Width_Kind` contributes a width of zero and resolves to `min_width`, matching `w: u64` zero-init and `max(min_width, w)`. Pinned by `test_resolve_width_unknown_kind` in `odin/strip/boundary_test.odin:205-213` (`Width_Kind(7)` -> `5` when `min_width = 5`, `0` when `min_width = 0`). | **Resolved** |
| 4 | **[Minor]** Unasserted pre-state variables in `test_capacity_overflow_is_atomic` | `odin/strip/alloc_test.odin:216-232`: removed `_ = before` / `_ = addrs` discards; now asserts `f.calls == 0`, `views_equal(&before, &post)`, and unchanged `backing_addrs` after the rejected `Insert_Column_After` and `Open_Adjacent` commands. Passes with bad-memory tracking enabled. | **Resolved** |
| 5a | **[Info]** `stage_insert` `need := s.ncols + 1` before `limit_columns` check | `odin/strip/strip.odin:455-460`: `if s.ncols >= s.limit_columns` now guards `need := s.ncols + 1`, making the no-wrap comment unconditionally true even when tests override `limit_columns`. | **Resolved** |
| 5b | **[Info]** `target_contains` strict `r - l < v` vs exact fit `r - l ≤ v` | `odin/strip/proofs/Strip.lean:221-225`: added `theorem target_contains_le` for `r - l ≤ v`. Elaborated cleanly and audited with standard axioms only (`157 declarations, 110 theorems`; 8 additional declarations/theorems relative to `9546960`'s 149/102 from `target_contains_le` and Lean's generated split equations). Pinned natively by `test_target_exact_fit` (`odin/strip/boundary_test.odin:174-184`, including `max(u64)`). | **Resolved** |
| 5c | **[Info]** `replay/main.odin` did not assert `snap.focus_pane == 0` when empty | `odin/strip/replay/main.odin:498-506`: added `else` branch checking `st.focus_pane == u64(0)` when `!want_has`. Verified across 4 replay unit tests, 6 named Quint traces (including `closeLastTest`), and 100 seeded Raven traces with zero mismatches and zero leaks/bad frees. Pinned natively by `test_empty_snapshot` (`odin/strip/boundary_test.odin:188-201`, also asserting `f.calls == 0`). | **Resolved** |
| 5d | **[Info]** `scan_exact` set membership vs strict ordering/uniqueness | Intentionally kept as set-membership equivalence in `Strip.lean`; ordering and uniqueness remain verified by construction (`mkSpans`/`scanX`) and dynamically in Odin and Quint. | **Accepted as scoped** |

---

## Scope, Parity & Ownership Recheck

- **Scope discipline:** Only files under `odin/strip/` were modified for the Round-2 strip work relative to `9546960` (`alloc_test.odin`, `boundary_test.odin`, `geometry.odin`, `proofs/Strip.lean`, `replay/main.odin`, `strip.odin`, `implementation-r2.md`, `tests-r2.md`, and this `review-r2.md`). `review.md` remains intact and untouched.
- **No regressions:** All 34 native tests (31 prior + `test_target_exact_fit`, `test_empty_snapshot`, `test_resolve_width_unknown_kind`), 4,480 Rust oracle transitions at `none` and `speed`, 4 replay unit tests, 6 named ITF traces, 100 seeded traces, 1,000 Quint `safe` samples, and 110 Lean theorems pass.
- **Non-blocking documentation note:** `implementation-r2.md` and `tests-r2.md` were updated in `6bf221f` to record the passing `mise run test:strip` run (34 tests, 4,480 transitions, 110 Lean theorems); `tests-r2.md` lines 18 and 31–51 retain the pre-execution authoring notes ("untested here", fallback note for `target_contains_le`, and the static recheck section) beneath the passing `## Verification` header. Both `target_contains_le` and the replay empty-strip `else` branch are now verified passing. No code changes are needed.
