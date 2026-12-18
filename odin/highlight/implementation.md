# Incremental highlighter: implementation notes

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Package `emaki_highlight` (Odin dev-2026-12, 64-bit macOS), implementing `design.md`.
Port of `crates/emaki-core/src/highlight.rs` and `highlight/*.rs` at Emaki 6937479.
No changes to `odin/document`, `odin/metalview`, `mise.toml` or anything outside `odin/highlight`.

## Verification status (read this first)

**Round 2 (review.md findings) has not been compiled, run or checked.** In this round
every `odin`, `mise`, `lean`, `quint` and `python` invocation (including `odin check`
and `mise run test:highlight`) was refused for approval, so only file reads and writes were
possible. The round-1 review (`review.md`) did run the earlier code independently; those results
(Rust oracle parity 1,675 rows, 37 + 10 of 11 unit tests, Lean, Quint 100 x 60, mutants) describe the
code *before* this round and are not evidence for it. Nothing below is claimed passing until the
commands in "Commands to run" have been executed and their logs read.

Round-2 edits are about 600 lines of new Odin, Lean and Quint that no compiler has seen, so compile
errors, `-vet` findings and tactic failures are plausible. A failing test should be investigated for a
wrong expectation as well as a wrong implementation. The Rust oracle regression
(`tests/highlight_oracle`, `drain_after_backward_scroll`) was deliberately left unchanged.

## Files

| File | Purpose |
| --- | --- |
| `types.odin` | `Language_Id`, `State_Kind`, `Tokenizer_State`, `Line_Token`, `Error`, tag constants, `language_from_filename`, `language_name`, `start_state`, `state_clone/equal/destroy`, `tokens_destroy` |
| `lexers.odin` | `tokenize_line` and the Rust, TypeScript, JSON and Markdown lexers (PlainText returns no tokens) |
| `highlighter.odin` | `Highlighter`: checkpoint and stale tables, lazy cursor restart, bounded line cache, `tokens_for_lines`, `catch_up`, `invalidate_from`, edit helpers, observation accessors |
| `highlight_test.odin` | unit, ported-Rust, ownership, allocation-failure and randomized incremental-vs-full tests |
| `Highlight.lean` | baseline theorems kept verbatim plus restart, cursor, convergence, shifted-checkpoint and distance-bound theorems |
| `highlight.qnt` | bounded Quint model, invariant `safe`, coverage witnesses `uncovered_*` |
| `replay/main.odin` | typed Quint replay runner against the real highlighter and `document.Document` |

## Oracle interface (as in design.md)

`language_from_filename(string) -> Language_Id`, `language_name`, `start_state(lang) -> Tokenizer_State`,
`tokenize_line(lang, text, state, allocator := context.allocator) -> (tokens: [dynamic]Line_Token, next: Tokenizer_State, err: Error)`,
`tokens_destroy(^[dynamic]Line_Token)`, `state_destroy(^Tokenizer_State)`.
`Line_Token{from, to: uint, tag: string}` (line-relative half-open bytes, static tag). `Tokenizer_State{kind, stack: [dynamic]u8, expect_key, depth: u32, in_fence}`.
Input state is a read-only borrow; outputs are independent owners; on error both results are zero owners.
Extra helpers for the comparison: `state_equal`, `state_clone`.
`tests/highlight_oracle/main.odin` (existing) uses exactly this surface plus `highlighter_init`, `tokens_for_lines`, `batch_line`-style offsets and `batch_destroy`.

## Lexer behavior worth knowing

* Syntax tests are ASCII byte tests; unknown input consumes one complete scalar. UTF-8 is validated once per call (`.Invalid_Utf8`).
* A state of the wrong kind starts with the mode defaults. The JSON unterminated-string rollback returns a clone of the *original* input state, even when that state is not a JSON state.
* Rust block-comment depth increments are checked (`.Overflow` at `max(u32)`), as are all allocation results.
* Markdown trims with the Unicode White_Space set (`char::is_whitespace`); Rust/TS/JSON use ASCII whitespace (space, tab, LF, FF, CR). VT is not whitespace.
* Markdown emits a zero-width token for an empty row inside a fence, as in Rust.

## Highlighter design decisions

* **Tables**: live and stale checkpoints are sorted arrays searched by binary search; the zero slot is always present. `cap(stale) >= cap(live)` is maintained whenever live grows (`ensure_capacity`), so `invalidate_from` moves the old suffix into the stale array without allocating. If that capacity were ever short, a stale candidate is dropped (candidates are optional), never an allocation.
* **Lazy restart**: `invalidate_from` only records the restart line and frees the old cursor state. The state is cloned from the live table on the next query (`ensure_cursor`), so invalidation and `reset` never allocate. `highlighter_cursor` returns the table entry as a borrowed view while the cursor is unloaded.
* **Failure safety**: each sequential step tokenizes, then `record_checkpoint` (clone, reserve, infallible commit), then moves the cursor. Any failure leaves a valid exact cursor and tables from the last committed step, and `approximate` is only updated on success. The batch is staged and discarded on error.
* **Cache**: chained hash table keyed by (line bytes, entry state), owning keys and values. Capacity counts entries; on a miss at capacity everything is freed before inserting, as in Rust. Capacity 0 bypasses insertion. A *failed cache insertion* (allocation) is deliberately non-fatal: the row result is already produced and cloned out, so only the memoization is skipped. Counters `lines_tokenized` (lexer runs) and `cache_hits` are cumulative and saturating.
* **Edits**: `edit_prepare(doc, edit)` before `document_apply_edit`, then `invalidate_after_edit(h, doc, info)` derives `(f, g, d)` from the real document. These are conveniences; `invalidate_from(h, f, g, d)` is the primitive.
* **Renderer API**: `tokens_for_lines -> Batch{first, approximate, offsets, tokens}`, `batch_line(batch, i)`, `token_absolute(doc, line, token)`, `batch_destroy`. Batches own their storage and survive cache clears, edits and highlighter destruction.

## `catch_up`, the requested-row bookmark and the removed early stop

Round 1 stopped `catch_up` at the requested row when `B < K`. The review showed that this broke the
progress bound for `1 < B < K` (`AdvanceOk` and `inv_catch` only held for `B = 1`) and still livelocked when a
caller drains `catch_up` to `pending == false` before re-requesting (`K = 8, B = 5`, requested 86, furthest 87:
the drain ends at 87, the re-request restarts at checkpoint 80, reaches 85 and is approximate again).
**That early stop is gone.** `catch_up` is again exactly the budgeted `advance` toward the *historical*
`min(furthest, N)` (the Rust behavior): progress `min(B, target - cursor)` rows at least, `pending` relative to
the historical furthest, no extra tokenizer step.

What fixes drain-then-rerequest is a single separate owned **bookmark** (`mark_valid`, `mark_line`,
`mark_state`) holding the exact state `F(D, requested)`:

* **Capture** (`mark_capture`, only in `catch_up`, only while `approximate`, `B < K`, no bookmark yet,
  `requested < target`, `cursor <= requested`): as soon as the cursor sits on `requested` — at entry, after a
  sequential step, or after a checkpoint jump landing exactly there — its state is cloned (one allocation for a
  JSON stack, no tokenizer step).
* **Jumps**: while the bookmark is still wanted, a forward checkpoint jump may not skip over `requested`
  (`aligned <= hold || cursor >= hold`); it may land exactly on it. Afterwards jumps are unrestricted. Holding
  never removes a sequential step, so the progress bound holds and no work is added.
* **Restore**: a `tokens_for_lines` for exactly `from == mark_line` moves the bookmark into the cursor (no
  allocation, no tokenizer step) instead of restarting at the checkpoint behind it, so the request is exact with
  only the visible rows of work. Any request for another row drops it.
* **Clear**: every edit (`invalidate_from`), `reset`/`set_language`, any request and `highlighter_destroy`.
  The bookmark is therefore always `F(D, requested)` of the current document and never past the cursor.
* **Failure**: a failed capture returns the error with the cursor committed on `requested`; the next
  `catch_up` captures at entry. Restore cannot fail. Ownership: the bookmark owns its JSON stack independently of
  the cursor and the tables (`highlighter_bookmark` is a borrowed view).

`design.md` item 7 describes this. Edits between `request` and `catch_up` may leave the cursor past `requested`
without a bookmark; the next approximate request restarts below `requested` and the next `catch_up` captures
again (intervening edits restart the bound, as documented).

Review findings reconciled in this round: (1) OOM sweep failure fixed (the coordinator's `fault` retry in
`x_converge` is kept) and extended to JSON; (2) the item above; (3) JSON in the sweep and in the zero-allocation
invalidation assertion (`test_x_json_stack_ownership_under_failures_and_invalidation`); (4) observers documented as
borrowed (never `state_destroy` them) and the misnamed test renamed
`test_x_batch_is_independent_of_highlighter_and_document`; (5) docs and test counts; (6) `grow_table`
no longer evaluates `cap * 2` when it could overflow, and the Markdown zero-width assertion also requires
`state.in_fence`.

## Proof notes (Highlight.lean)

Baseline theorems are unchanged. Added: `start_eq_full_zero`, `zero_slot_valid`, `zero_fallback`, `mem_invalidateFrom`,
`restart_slot_retained`, `restart_safe`, `restart_tokens_eq_full`, `step_exact` with the `CursorStep`/`CursorSteps` relations
(row, forward jump, restart, speculative) and `cursorStep_exact`/`cursorSteps_exact`, `restart_cursor_exact`, `zero_cursor_exact`,
`speculative_exact_at_cursor`, `exact_batch_commit`, `converge_shift`, `converge_tokens`, `shifted_checkpoint_valid`,
`shiftCps_valid`, `promote_sound`, `drop_length_append`, `take_length_append`, `shared_tail_drop`, `shared_head_take`,
`edit_converges`, `AdvanceOk`, `advance_progress`, `advance_moves`, `advance_iter`, `advance_converges`,
`advance_converges_by_distance`, `advance_le`, `eventual_exact_rerequest`.

Round 2 adds the bookmark: `MarkState`, `MarkMove` (sequential step and forward jump; a jump from before `m` may not pass `m`; landing on `m`
keeps the bookmark), `MarkMoves`, `MarkInv` (`cursor < m ∨ bookmark held`), `markMove_inv`, `markMoves_inv`, `mark_ready`, `bookmark_exact`,
`bookmark_restore_step` (a restore is a valid `CursorStep.restart`), `bookmark_rerequest_exact` and `drain_then_rerequest`: with every call
`AdvanceOk` toward the historical target and `MarkMoves` for `m ≤ target`, after `n·B ≥ target - c₀` calls the cursor is at the target, the bookmark is
held, and a request for `m` needs no restart for any slot `≤ m`. `AdvanceOk` is unchanged (there is no early stop to model), and
`eventual_exact_rerequest` (re-request equal to the target) is kept. Where `MarkMoves` and `AdvanceOk` meet — the implementation's per-call
positions *and* row counts — is checked by Quint `inv_catch` and the replay, not by Lean.

Scope and honesty:

* The file contains no `sorry`, admit or axiom *declaration* (checked by reading). Part 2 of round 1 elaborated and passed the axiom audit in the independent review; the round-2 section has **never been elaborated**; tactic steps (`cases` on the indexed `MarkMove`, `omega` over the `Prop`-valued bookmark) may need adjustment.
* Assumptions are the generic ones: a deterministic `tokenizeLine` and a sound `sameState`. The speculative-batch case is stated as a relation constructor (the cursor is left alone) plus `speculative_exact_at_cursor`; that part is true by construction rather than by a deep argument.
* Native UTF-8 scans, edit metadata, allocation, arithmetic and the real table operations are *not* proved. They are covered only by the Odin tests and the replay once those are run.

## Quint model and replay

Model bounds: 1-8 rows, row alphabet {text, `/*`, `*/`}, Rust-style nesting depth as state, truth = independent prefix fold.
`(K, B)` is chosen at `init` from `CFGS = {(2,1), (4,1), (4,2), (2,2)}` and kept as state (`cfg_k`, `cfg_b`), so the model covers `B = 1 < K`,
**`1 < B < K` (4,2)** and `B >= K`; the replay builds the real highlighter with the same pair and rejects any other.
The model also has the bookmark (`mark`, `mark_st`, `pre_mark`; `-1` means none) and no early stop. Invariants: `inv_mark` (exact at `requested`, not past
the cursor, only while approximate and `B < K`), `inv_catch` (progress `min(B, target - cursor)` for every `B`, bookmark kept and captured when the cursor
reaches or crosses the requested row), `inv_request` (a matching bookmark gives an exact request with zero advance work), `inv_clean` (no bookmark outside
`catch_up`).
Actions: `init`, `edit` (replacement, deletion, deletion through EOF, insertion, append), `request`, `rerequest` (same first row again), `catch_up_a`, `reset_a`.
`safe` combines shape, live exactness, cursor exactness, bounds, semantic `(f, g, d)`, stale provenance in the preceding document and common suffix for promotable entries, per-op transition facts using pre/post witnesses, speculative-publication, work/progress and canonical unused fields.
The `uncovered_promote`, `uncovered_mismatch`, `uncovered_restart`, `uncovered_pending_done`, `uncovered_unaligned_edit`, `uncovered_aligned_shift`, `uncovered_edit_while_approx`
and the new `uncovered_mark_capture`, `uncovered_mark_mid_budget`, `uncovered_mark_jump`, `uncovered_mark_resume`, `uncovered_mark_dropped`, `uncovered_mark_edit`,
`uncovered_mid_budget` invariants are *expected to be violated*; a bounded run that cannot violate one never exercised that behavior.

Replay: decodes only `op`, `cfg_*` and `in_*` (the configuration is an input of `init`); maps model row edits to real byte edits on a `document.Document`; reads the actual ordered tables, cursor, counters and batches; keeps an independent clone of the previous document; recomputes every reference from row 0 with uncached `tokenize_line` in the runner only (live boundaries, cursor, exact batches; approximate batches against a local scan from the actual cursor). Cache capacity is 8 so eviction runs during replay. It also compares the bookmark (line and depth, also against the uncached fold) and checks that per-action work never exceeds the configured budget. A deliberate mismatch is a compile-time mutant: `-define:MUTANT=cursor|live|stale|tokens|mark` must make the replay fail.

Known gaps in the model: it has no byte-level partial-row edits, CRLF, multibyte rows or JSON/Markdown/TypeScript states, and the line cache is not modeled; those are covered only by the unit tests and the Rust oracle. The model's `shift % K` for negative shifts relies on Quint `%` returning zero exactly for multiples of K.

## Commands to run (none have been run)

All from the repository root. Keep complete logs under `.raven`.

```sh
# Odin unit tests (the required command)
odin test odin/highlight -vet -out:.raven/highlight-unit

# Replay runner build (no -vet: vendor/raven/quint-odin has 4 pre-existing -vet findings; the
# review found none in odin/highlight/replay/main.odin)
odin build odin/highlight/replay -out:.raven/highlight-replay

# Lean (axiom audit is performed by raven lean prove)
RAVEN_LEAN_SRC=odin/highlight .raven/raven lean prove odin/highlight/Highlight.lean

# Quint typecheck and bounded checks of `safe`
.raven/raven quint check odin/highlight/highlight.qnt
RAVEN_RUNNER=odin/highlight/replay .raven/raven quint test odin/highlight/highlight.qnt safe 100 60 12345

# Coverage: each of these must report a violation (a counterexample trace)
quint run odin/highlight/highlight.qnt --invariant uncovered_promote --max-samples 200 --max-steps 40
# ... likewise uncovered_mismatch, uncovered_restart, uncovered_pending_done,
#     uncovered_unaligned_edit, uncovered_aligned_shift, uncovered_edit_while_approx,
#     uncovered_mark_capture, uncovered_mark_mid_budget, uncovered_mark_jump,
#     uncovered_mark_resume, uncovered_mark_dropped, uncovered_mark_edit, uncovered_mid_budget

# Deliberate mismatch must be rejected (each build, then the same traces as above)
odin build odin/highlight/replay -define:MUTANT=cursor -out:.raven/highlight-replay-mutant
# ... likewise MUTANT=live, stale, tokens, mark

# Task wrappers and independent Rust comparison
mise run test:highlight
mise run parity:highlight   # = sh tests/highlight_oracle/check.sh
```

The exact flags of the Quint coverage runs and of `raven quint test` follow what `mise.toml` uses for `odin/document`; adjust if the CLI differs. Report seeds, bounds, trace and step counts and coverage separately from proof scope. If the 100 x 60 run does not violate `uncovered_mark_resume` or `uncovered_mark_jump`, raise the sample count for the coverage runs; do not weaken `safe`.

## Unverified checks (everything in round 2)

* Odin compile of all three packages, `-vet` (unused names, shadowing) and every test result, including the new bookmark tests, the JSON OOM sweep (the 30,000-call bound may be too small or slow) and leak checks.
* Lean elaboration of the bookmark section and the axiom audit; Quint typecheck of the rewritten model (parametrized `K`/`B`, bookmark, `rerequest`), `safe`, coverage of the new witnesses, replay agreement for configs (4,2), (4,1), (2,2), and rejection of all five mutants.
* The Rust comparison through `tests/highlight_oracle/check.sh` and the coordinator's `drain_after_backward_scroll` regression against the new `catch_up`.
* Work counts in the new tests assume the cache capacity of the test (64) is irrelevant to hits-plus-misses accounting (it is, since both count).
