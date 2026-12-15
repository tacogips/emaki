# odin/strip implementation, round 2

`review.md` is unchanged. Findings 1 and 2 were fixed by the coordinator in
9546960 (the boundary test expectation and the stale status text). Those
fixes were kept as they are.

## Changes

| Finding | File | Change |
| --- | --- | --- |
| 3 | `geometry.odin` | The `resolve_width` doc comment now says an unknown `Width_Kind` contributes a width of zero and resolves to `min_width`. The behavior is unchanged. `apply` still rejects such specs before storing them. |
| 4 | `alloc_test.odin` | `test_capacity_overflow_is_atomic` now asserts, after the two rejected inserts, that `f.calls == 0`, that the view equals the pre-state, and that every backing address is unchanged. The `_ = before` and `_ = addrs` discards are removed. |
| 5a | `strip.odin` | In `stage_insert`, the `limit_columns` guard now runs before `need := s.ncols + 1`, so the no-wrap comment holds even if a test overrides `limit_columns`. |
| 5b | `proofs/Strip.lean` | Added `target_contains_le`, the exact-fit form of `target_contains` (`r - l ≤ v`), matching `design.md`. |
| 5c | `replay/main.odin` | When the expected strip is empty, `compare` also checks `snap.focus_pane == 0`. |
| 5d | `boundary_test.odin` | New tests: `test_target_exact_fit`, `test_empty_snapshot`, `test_resolve_width_unknown_kind`. |

## Not changed

* The `scan_exact` set-membership statement in Lean is kept. Strict index
  ordering and uniqueness stay checked dynamically in Odin and Quint.
* No other package, `mise.toml`, or dependency was touched.

## Verification

The coordinator ran `mise run test:strip` successfully. See [test results](tests-r2.md).
