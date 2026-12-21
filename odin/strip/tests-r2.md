# odin/strip tests, round 2

## Verification

The coordinator ran `mise run test:strip` after the round 2 edits.
Both builds passed 34 tests and matched all 4,480 Rust transitions.
Raven audited 110 Lean theorems. The four replay tests passed, as did
six named traces and 100 generated traces with no tracked leaks or bad
frees. Quint found no violation in 1,000 samples of up to 60 steps each
with seed 12345. The complete task finished in 226.42 seconds.

## Added or strengthened

* `alloc_test.odin: test_capacity_overflow_is_atomic` now asserts zero allocator calls, an unchanged view and unchanged backing addresses after the rejected `Insert_Column_After` and `Open_Adjacent`.
* `boundary_test.odin: test_target_exact_fit` checks `target_camera_x` for `r - l == viewport` in all three modes and four cameras, plus a case at `max(u64)`.
* `boundary_test.odin: test_empty_snapshot` checks zero columns, focus column, camera and focus pane, no focus pane, and zero allocator calls.
* `boundary_test.odin: test_resolve_width_unknown_kind` checks that `Width_Kind(7)` resolves to `min_width`.
* `proofs/Strip.lean: target_contains_le` is a new theorem. The tactic is copied from `target_contains`, so it is untested here and may need adjusting.
* `replay/main.odin` now rejects a nonzero `focus_pane` for an empty expected strip.

Expected total: 34 native tests (31 plus 3 new).

## Commands to run from the checkout root

```
mise exec -- odin test odin/strip -vet -o:none  -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-r2-none
mise exec -- odin test odin/strip -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-r2-speed
mise run test:strip
```

If `target_contains_le` fails, the fallback is to drop it and keep
`target_contains` plus `target_wide`, which already cover the exact-fit case
separately.

## Static recheck during test authoring

`odin test` was again refused approval in the test step, so this is a read-only
check of the current files, not a test result.

* Helper names used by the new tests exist: `target_camera_x`, `snapshot`,
  `new_strip`, `view_of`, `views_equal`, `backing_addrs`, `fault_reset`, and
  `Fault.calls`.
* `init` allocates nothing, so `f.calls == 0` after `new_strip` holds.
* `Width_Kind(7)` falls through `resolve_width`'s switch with `w == 0`, which
  gives `min_width`. The comment and test agree.
* `target_wide` (`v <= r - l` gives `l`) matches the exact-fit expectation of
  300 in `test_target_exact_fit`.
* The `stage_insert` reorder only moves the limit check ahead of `need`, so
  behavior is unchanged.
* Not checked: Lean elaboration of `target_contains_le`, and whether the
  replay `else` branch matches the Quint trace fixtures.

## Lean oracle row mapping

`lean_family_test.odin` holds the two fixed cases that `crates/emaki-core/tests/lean_oracle/strip.rs` asserts directly. They are the overview round trip ending with focus 2, camera 600 and visible columns 1 and 2, and the close, insert and close sequence on an empty strip. The random sequences of that Rust test map to the 4480 transitions of `tests/strip_oracle`. Unknown opcodes and malformed lines have no counterpart because Odin commands are typed. Nothing in this section was run when it was written.
