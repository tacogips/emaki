# emaki_highlight test report

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

## Status: round 2 NOT RUN

Round 1 was reviewed independently (`review.md`): Rust oracle parity matched 1,675 token rows,
`highlight_test.odin` passed 37/37, `highlight_extra_test.odin` passed 10 of 11 (the OOM sweep failed), Lean
elaborated with only the standard axioms, Quint `safe` passed 100 traces x 60 steps with real replay, and all
four replay mutants were rejected. Those results describe the code *before* round 2.

In round 2 every `odin`, `mise`, `lean`, `quint` and shell-composition command (including `odin check` and
`mise run test:highlight`) was refused for approval. The round-2 changes — bookmark in `highlighter.odin`, the
rewritten `highlight.qnt`, `replay/main.odin`, the Lean bookmark section and the new tests — were therefore never
compiled or run, and **no pass or fail is claimed**. The first real run may expose compile or `-vet` errors.

Nothing was changed outside `odin/highlight` (no git writes, no `mise.toml`, `document`, `metalview` or
`tests/highlight_oracle` edits, no network).

## Test inventory

`highlight_test.odin`: 37 tests (ported Rust tests, offscreen and editor fixtures, lexer cases, ownership,
randomized incremental-vs-full). Unchanged in round 2; `test_editor_fixture_catch_up` (B=2000 > K) never uses the bookmark.

`highlight_extra_test.odin` (all `test_x_*`; independent of the other file's helpers and offsets; every
expectation comes from an uncached from-row-zero fold `x_ref_make` or a structural property). 15 tests (11 existing + 4 new; 52 with the 37 above):

| Test | Class | What it checks |
| --- | --- | --- |
| `token_shape_and_state_canonical_in_all_modes` | property | Tags, order, scalar boundaries, zero width only for the Markdown empty row **inside a fence** (`state.in_fence`), PlainText empty, inactive fields zero, input state read-only |
| `invalid_utf8_rejected_by_every_mode_without_leak` | boundary | `Invalid_Utf8` with zero owners in every mode |
| `edit_matrix_matches_reference` | differential | 5 modes x LF/CRLF x rows K-1, K, K+1, 12 x d in {0, ±1, ±K, ±2K, EOF} (K=4, B=3 < K) |
| `second_edit_before_convergence` | differential | Five edits, bounded looks, then full sweep and backward scroll |
| `crlf_split_join_and_unicode_edits` | boundary | CR/LF split and join over combining marks, emoji, fences |
| `rejected_edit_leaves_highlighter_untouched` | integration | Rejected edits change nothing |
| `request_bounds_and_empty_document` | boundary | Empty, LF-only, reversed, oversized and empty ranges |
| `reset_and_language_change_release_everything` | allocation | `set_language` for all modes, leak/bad-free checks |
| `batch_is_independent_of_highlighter_and_document` | ownership | A batch outlives edit, reset, destroy of highlighter and document (renamed from `observers_are_copies_...`: observers are *borrowed*) |
| `invalidate_does_not_allocate_and_failures_recover` | allocation | Rust OOM sweep (warm/edit/request x3, cache 5, K=4, B=3): invalidation makes zero allocation calls, failed batches are zero owners, committed tables and bookmark stay exact, and convergence retries only the injected failure (also OOM during convergence and bookmark capture) |
| `json_stack_ownership_under_failures_and_invalidation` | allocation | The same sweep with `.Json` and deeply nested rows: owned stacks in clones, stale transfers (zero-allocation assertion), cursor and bookmark under every failure point; bound 30,000 calls |
| `invalid_config_and_idempotent_destroy` | boundary | Zero stride/budget, oversized stride, zero cache, idempotent destroy |
| `drain_then_rerequest_with_budget_below_stride` | liveness | K/B in {8/5, 8/3, 8/2, 8/1, 16/5, 4/2, 5/3} x all five modes: backward request is approximate, `catch_up` drains with progress >= min(B, target-cursor), at most B transitions per call and exact tables each call, the bookmark survives the drain, the re-request is exact with exactly one unit of work (the visible row) and consumes the bookmark |
| `jump_never_skips_the_bookmark_row` | liveness | K=8, B=2: the cursor never passes the requested row without a bookmark, forward jumps still occur afterwards, re-request is exact with one unit of work |
| `bookmark_ownership_and_clearing` | ownership | JSON bookmark is not an alias of the cursor stack; an edit, reset or request for another row drops it, a matching request consumes it, destroy while held frees it (tracking allocator) |

The coordinator's `tests/highlight_oracle` regression `drain_after_backward_scroll` (K=8, B=5, rows 86 and 87,
all modes) is left unchanged and is expected to pass with the bookmark.

## Replay and model

`highlight.qnt` now has `(K, B)` chosen at init from (2,1), (4,1), (4,2), (2,2) and models the bookmark and
`rerequest`; `replay/main.odin` takes `cfg_k`, `cfg_b` from the trace, compares `mark`, `mark_st`, `pre_mark` and
the bookmark against the uncached fold, checks work <= budget and has a fifth compile-time mutant `mark`.
Coverage witnesses to violate (expected): the original seven plus `uncovered_mark_capture`,
`uncovered_mark_mid_budget`, `uncovered_mark_jump`, `uncovered_mark_resume`, `uncovered_mark_dropped`,
`uncovered_mark_edit`, `uncovered_mid_budget`.

## Remaining limits (what is not verified)

* **Not run in round 2**: Odin compile/`-vet`/tests, Lean elaboration of the bookmark section, Quint typecheck and
  `safe` for the rewritten model, coverage of the new witnesses, replay for K/B pairs other than (2,1), mutants,
  `mise run test:highlight` and `mise run parity:highlight`.
* The extra tests compare against `tokenize_line` itself, so they cannot detect a lexer that is wrong in the same
  way on both sides; that is the job of the Rust oracle.
* The model uses Rust-style depth states only (no JSON/Markdown/TypeScript, byte-level edits, CRLF, line cache).
  The bookmark with an owned JSON stack is covered by unit tests only, not by the model.
* Lean proves the landing rule of the bookmark and the distance bound separately; their conjunction per call is checked
  by Quint `inv_catch` and the replay, not by a theorem.
* While the bookmark is absent (an edit left the cursor past `requested`) the bounded-progress guarantee restarts,
  as for any intervening edit.

## Commands to run (repository root; keep complete logs under `.raven`)

```sh
mkdir -p .raven/logs
odin test odin/highlight -vet -out:.raven/highlight-unit > .raven/logs/highlight-unit.log 2>&1
odin build odin/highlight/replay -out:.raven/highlight-replay > .raven/logs/highlight-replay-build.log 2>&1   # no -vet: vendored quint-odin findings
RAVEN_LEAN_SRC=odin/highlight .raven/raven lean prove odin/highlight/Highlight.lean
.raven/raven quint check odin/highlight/highlight.qnt
RAVEN_RUNNER=odin/highlight/replay .raven/raven quint test odin/highlight/highlight.qnt safe 100 60 12345
mise run test:highlight
mise run parity:highlight
```

Record each command's exit status and log path. A truncated log is inconclusive. If the first run reports
compile errors in `highlight_extra_test.odin`, fix those before judging implementation failures; if a differential
test fails, first decide whether the reference or the incremental layer is wrong. Do not weaken or delete an
assertion to get green.
