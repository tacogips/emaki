# odin/decor test report

## Status: NOT RUN (round 2 included)

No check below has been executed, in round 1 or round 2. In the round 2 test
step `odin test odin/decor ...` and `odin version` were again refused for lack
of approval, so there is **no exit status and no log** for any command, and
nothing here counts as passing. The round 2 fixes and `round2_test.odin` are
uncompiled, so expect compile and proof fixes on the first run. The Neon
independent verification has not happened; the `review.md` verdict stays
PENDING. Replay now builds with `-vet-packages:main` only, per round 2.
`.raven/logs/decor-*.log` do not exist for this package.

The coordinator, or anyone with approval, should run these from the repo root
in the foreground (create `.raven/logs` first if it is missing):

```sh
odin test odin/decor -vet -out:.raven/decor-unit > .raven/logs/decor-unit.log 2>&1
odin build odin/decor/replay -vet -vet-packages:main -out:.raven/decor-replay-bin > .raven/logs/decor-replay-build.log 2>&1
.raven/raven lean prove odin/decor/proofs/Decor.lean > .raven/logs/decor-lean.log 2>&1
.raven/raven quint check odin/decor/decor.qnt > .raven/logs/decor-quint-check.log 2>&1
RAVEN_RUNNER=odin/decor/replay .raven/raven quint test odin/decor/decor.qnt safe 100 60 12345 > .raven/logs/decor-quint.log 2>&1
```

A run counts only if each command exits 0, the Lean audit reports no `sorry`
and no new axioms, and the replay finishes every trace. A truncated log is
inconclusive.

## What was added this step

Only one new file: `independent_test.odin`. It is a hand-written, uncompiled
test file. No implementation file was changed, because nothing could be run to
justify a change.

The oracle is independent. It restates the design.md mapping rule over plain
arrays and a plain string. It does not call `document.edit_map_pos`, the store
traversal, or `document_line_at_offset` to produce expectations. Line numbers
come from an LF count.

| Kind | Test | Observes |
| --- | --- | --- |
| Differential | `test_differential_random_ops_against_model` | Six seeds × 120 random operations (set marks, set formats, clear, edit) on a real `document` with multibyte text (`猫🙂é`) and edits at scalar boundaries. After each step it compares text, revision, per-owner presence, mark and format lists, traversal order, indexed span queries against a naive filter, and resolved format lines. Stale and filtered inputs, duplicates and reversed marks are included. |
| Boundary | `test_boundary_revision_at_maximum` | Overflow on set, clear and map at `max(u64)` leaves state unchanged. Missing-owner clear and ownerless map still succeed. One below the maximum succeeds exactly once. |
| Boundary | `test_boundary_offset_overflow_leaves_every_owner_unchanged` | An offset overflow in a late owner leaves earlier owners untouched. A shrinking edit near zero is safe with stale high offsets. |
| Boundary | `test_boundary_document_length_filters` | `to == doc_len` and EOF zero-length marks are kept. Past-EOF and reversed marks are dropped. `doc_len == 0` works. |
| Boundary | `test_boundary_owner_order_is_byte_order` | Owners `""`, `B`, `a`, `a\0`, `ab`, `z`, `é` are traversed in byte order. The empty owner is a distinct key. |
| Boundary | `test_boundary_conflicting_owners_and_duplicates_all_apply` | Same-range marks from two owners and an in-owner duplicate all apply. The later owner wins and clears are independent. |
| Allocation | `test_alloc_clear_map_and_reads_never_allocate` | A failing allocator armed at the first call sees zero allocating calls in map, clear, iteration and ordinal reads. |
| Allocation | `test_alloc_replace_formats_aliasing_own_storage_sweep` | Replacement that passes the entry's own key and its own borrowed formats and marker strings, failing every allocation in turn. State and revision are unchanged on failure, the explicit empty marker stays present, and there are no leaks. |
| Allocation | `test_alloc_warm_palette_and_math_do_not_allocate` | Palette lookup, syntax ink, luminance, contrast and OKLab mix perform no allocations. |
| Integration | `test_integration_highlight_tags_and_syntax_override_policy` | All 18 `highlight` tags agree with the static defaults. Lookup is case-exact. The metalview `#7131A1` keyword is a caller override, and removal restores the base ink. |
| Integration | `test_integration_syntax_line_marks_resolve_in_priority_order` | Document line range → `line_token_range` → mark and format resolution. The first whole format wins. The plain and rich color chains follow the priority tables. |
| Integration | `test_integration_stale_range_after_reset_without_mapping` | After a shorter document is swapped in without mapping, old handles are stale. The rebuilt index clips to the document, raw entries are untouched, and format resolution clamps at EOF. |

The existing `decor_test.odin` and `palette_test.odin` cover the baseline
fixtures, the full precedence masks, the OOM sweeps, the index scale test and
the staleness cases, and were left as they were.

## Limitations

- Nothing was compiled. Likely first-run problems are `-vet` complaints
  (shadowing or unused variables) and any API assumption I got wrong. I read
  every signature from the sources, but I did not run the compiler.
- The differential model shares the design.md rules with the implementation. It
  catches implementation slips, not a mistake in the rules themselves. The
  baseline Rust values were not regenerated: the token colors and numeric
  fixtures were transcribed by hand in the previous step.
- The warm-read allocation tests count allocator calls. They do not prove the
  absence of stack-based hidden work.
- The sparse-scale test relies on the `visited < 200` bound from the existing
  suite.
- The Lean proofs, the Quint model and the ITF replay are untested. The previous
  step noted that `ite_eq_left`/`ite_eq_right` in `proofs/Decor.lean` are
  unconfirmed. If proving fails there, revert to `if_pos`/`if_neg`.
- `mise.toml` is untouched, so `mise run test` does not know about this package.
  `implementation.md` has a suggested `test:decor` task.

## Lean oracle row mapping

`lean_family_test.odin` covers the decor family of `crates/emaki-core/tests/lean_oracle/hop_decor.rs`. It runs every replace edit and every mark of the Rust text, with and without `min_width`, against `model_map`. It also checks that kept endpoints fall on scalar boundaries of the edited text and that `combine_opacity` over quarter steps equals the exact product. Nothing in this section was run when it was written.
