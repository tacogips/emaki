# Review: `odin/highlight` (Round 2 — Incremental Syntax Highlighter Port)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/emaki-baseline/crates/emaki-core/src/highlight.rs`, `highlight/{rust,typescript,markdown,json}.rs`, `proofs/Emaki/Highlight.lean`)
- **Targets reviewed:** `odin/highlight/{types,lexers,highlighter,highlight_test,highlight_extra_test}.odin`, `odin/highlight/replay/main.odin`, `odin/highlight/Highlight.lean`, `odin/highlight/highlight.qnt`, `odin/highlight/{design,implementation,tests}.md`; cross-checked against `tests/highlight_oracle/{check.sh,main.odin,edits_test.odin}` and `tests/regression/highlight-drain.itf.json`
- **Verdict:** **APPROVE** — Every Round 1 blocking and medium finding is resolved cleanly, and independent execution of the full Round 2 verification suite passes with zero defects, zero leaks, and zero bad frees. The early-stop deviation in `catch_up` is removed and replaced by a single separate owned requested-row bookmark that preserves exact `AdvanceOk` progress `min(B, target - cursor)` for every `B`, solves drain-then-rerequest for `B < K` (including `K=8, B=5`), and keeps `design.md`, `highlighter.odin`, `Highlight.lean`, `highlight.qnt`, and `replay/main.odin` in full correspondence. All 52 Odin unit tests (`-vet`, `-disable-assert`, `-o:speed`), both `tests/highlight_oracle` observer tests (including `drain_after_backward_scroll`), Rust oracle parity (1,675 rows across 19 files and offscreen edits), Lean proofs and axiom audit (215 declarations, 96 theorems, standard axioms only), Quint typecheck and 100×60 multi-`(K,B)` replay (6,100 states), regression trace replay, all 14 coverage witnesses, and all 5 compile-time replay mutants pass independently. Only non-blocking documentation status notes remain because earlier Round 2 steps were harness-blocked from running commands.

---

## Independent verification results

All commands were executed independently in the foreground from the repository root with complete logs saved under `.raven/logs/`. No code, `mise.toml`, `odin/document`, `odin/metalview`, or `tests/` files were modified.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`-vet`) | `odin check odin/highlight -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/logs/r2-review-check-vet.log`) |
| Odin unit tests (`-vet`) | `odin test odin/highlight -vet -out:.raven/highlight-unit` | `0` | **52/52 passed** in 432ms (`37` in `highlight_test.odin` + `15` in `highlight_extra_test.odin`), 0 leaks, 0 bad frees (`.raven/logs/r2-review-highlight-unit.log`) |
| Odin unit tests (`-disable-assert`) | `odin test odin/highlight -disable-assert -out:.raven/highlight-unit-noassert` | `0` | **52/52 passed** in 423ms, 0 leaks, 0 bad frees (`.raven/logs/r2-review-highlight-noassert.log`) |
| Odin unit tests (`-o:speed`) | `odin test odin/highlight -o:speed -out:.raven/highlight-unit-speed` | `0` | **52/52 passed** in 89ms, 0 leaks, 0 bad frees (`.raven/logs/r2-review-highlight-speed.log`) |
| Full highlight task suite | `mise run test:highlight` | `0` | All 7 steps passed in 20.32s: `odin/highlight` 52/52 (`-vet`), `tests/highlight_oracle` 2/2 (`skipped_revisions` + `drain_after_backward_scroll`, `-vet`), Lean prove + axiom audit (`215 declarations, 96 theorems, only propext/Classical.choice/Quot.sound`), Quint check, `odin build odin/highlight/replay -vet -vet-packages:main,emaki_highlight`, regression replay (`tests/regression/highlight-drain.itf.json`, `leaks=0 bad_frees=0`), and Quint 100×60 replay (`.raven/traces.4777732791`, seed `12345`, 6,100 states across `(2,1): 28`, `(2,2): 20`, `(4,1): 32`, `(4,2): 20`, `leaks=0 bad_frees=0`) (`.raven/logs/r2-review-mise-test-highlight.log`) |
| Rust oracle parity | `mise run parity:highlight` (`sh tests/highlight_oracle/check.sh`) | `0` | `Matched 1675 Rust token rows from 19 files and offscreen edits.` (`.raven/logs/r2-review-mise-parity-highlight.log`) |
| Lean baseline diff | `diff -u` of baseline lines 7–135 vs `Highlight.lean` lines 32–160 | `0` | Part 1 byte-identical to `.raven/emaki-baseline/proofs/Emaki/Highlight.lean` (`.raven/logs/r2-review-lean-baseline-diff.log`) |
| Quint coverage witnesses (14 invariants) | `quint run odin/highlight/highlight.qnt --invariant <inv> --max-samples 200 --max-steps 40 --seed 12345` (14 invariants) + `uncovered_mark_mid_budget` at `--max-samples 1000 --max-steps 60 --seed 12345` | `1` each | **14/14 expected violations triggered:** 13/14 within 200×40 (`uncovered_promote`, `uncovered_mismatch`, `uncovered_restart`, `uncovered_pending_done`, `uncovered_unaligned_edit`, `uncovered_aligned_shift`, `uncovered_edit_while_approx`, `uncovered_mark_capture`, `uncovered_mark_jump`, `uncovered_mark_resume`, `uncovered_mark_dropped`, `uncovered_mark_edit`, `uncovered_mid_budget`) and `uncovered_mark_mid_budget` within 1000×60 (247ms) (`.raven/logs/r2-review-quint-coverage.log`, `.raven/logs/r2-review-quint-coverage-mid-budget.log`) |
| Rare witness trace replay | `quint run` `--out-itf` for `uncovered_mark_mid_budget` and `uncovered_mark_edit` replayed on `.raven/highlight-replay` | `0` replay | `Replayed 2 traces (highlight_incremental) leaks=0 bad_frees=0` (`.raven/logs/r2-review-mark-witness-replay.log`) |
| Replay mutant rejection (5 mutants) | `odin build odin/highlight/replay -vet -vet-packages:main,emaki_highlight -define:MUTANT=<m>` + replay on `.raven/traces.4777732791/*.itf.json` for `cursor`, `live`, `stale`, `tokens`, `mark` | `0` build / `1` replay | All 5 mutants built cleanly with `-vet` and were rejected (`exit=1`) by replay comparison (`.raven/logs/r2-review-mutants.log`) |

---

## Round 1 finding resolution audit

1. **Finding 1 (High — broken OOM sweep test): RESOLVED.** `x_oom_sweep` (`highlight_extra_test.odin:736-805`) retains the coordinator's `fault = &f` retry inside `x_converge` (so OOM failures during convergence and bookmark capture are injected and retried cleanly), terminates when `!f.failed`, and asserts `completed`. All 52/52 tests pass under `-vet`, `-disable-assert`, and `-o:speed` with zero leaks and zero bad frees.
2. **Finding 2 (Medium — `catch_up` early-stop & drain-then-rerequest for `1 < B < K`): RESOLVED.** The early stop in `catch_up` is removed; `catch_up` advances with exact `AdvanceOk` progress `>= min(B, target - cursor)` toward the historical `min(furthest, N)` and `pending == (cursor < target)` with no extra tokenizer steps. The separate owned bookmark (`highlighter.odin:76-78, 203-207, 512-521, 546-574, 603-611, 685-695`) captures `F(D, requested)` when crossing `requested` with `B < K` (at entry, after a sequential step, or after a checkpoint jump landing on `requested`), prevents jumps from skipping `requested` beforehand (`!holding || aligned <= hold || h.cursor >= hold`), restores without allocating or stepping on a matching `tokens_for_lines`, and clears on edits, `reset`/`set_language`, non-matching requests, and destroy. Verified across `design.md`, `highlighter.odin`, `Highlight.lean`, `highlight.qnt`, `replay/main.odin`, `highlight_extra_test.odin`, `tests/highlight_oracle/edits_test.odin`, and `tests/regression/highlight-drain.itf.json`.
3. **Finding 3 (Low — JSON OOM sweep & zero-alloc invalidation): RESOLVED.** `test_x_json_stack_ownership_under_failures_and_invalidation` (`highlight_extra_test.odin:816-818`) exercises nested heap-owning `.Json` stacks through `x_oom_sweep`, including zero-allocation stale transfers in `invalidate_after_edit` and bookmark capture/restore/clear under every single-allocation failure point.
4. **Finding 4 (Low — observer borrowed views & test name): RESOLVED.** `highlighter.odin:210-213, 248` and `design.md:101, 123` explicitly document that observer-returned `Tokenizer_State` values are borrowed views that must never be passed to `state_destroy`, and the batch ownership test is renamed to `test_x_batch_is_independent_of_highlighter_and_document` (`highlight_extra_test.odin:676`).
5. **Finding 5 (Low — stale documentation): PARTIALLY RESOLVED.** The test count in `tests.md:24` is updated accurately (`37` + `15` = `52`), and `design.md` item 8 matches the bookmark contract, but `implementation.md` and `tests.md` still carry "NOT RUN" status because earlier Round 2 steps could not execute commands (see Non-blocking follow-up below).
6. **Finding 6 (Low — minor defensive / test-precision items): RESOLVED.** `grow_table` (`highlighter.odin:424-428`) guards `cap(t^) <= max(int) / 2` before doubling, and `test_x_token_shape_and_state_canonical_in_all_modes` (`highlight_extra_test.odin:352`) requires `lang == .Markdown && len(text) == 0 && state.in_fence`.

---

## Independent audit summary

### Bookmark mechanics, ownership, and OOM safety (`highlighter.odin`)
- **Exactness & progress:** `holding` is enabled only in `catch_up` when `h.approximate && B < K && !h.mark_valid && h.requested < target && h.cursor <= h.requested`. Holding never removes a sequential step and never calls the lexer; forward checkpoint jumps remain allowed whenever `aligned <= hold || h.cursor >= hold`. Consequently, progress is always at least `min(B, target - cursor)` and per-call sequential work is at most `B`.
- **OOM safety on bookmark paths:** If `mark_capture` fails with `.Out_Of_Memory` after a sequential step (`highlighter.odin:561`) or checkpoint jump landing on `hold` (`highlighter.odin:571`), `or_return` exits before any further jump, leaving the exact cursor committed at `hold` (`h.cursor == hold`) with `h.mark_valid == false`; the next `catch_up` call still sees `h.cursor <= h.requested` and captures at entry (`highlighter.odin:547`). Restore (`highlighter.odin:603-611`) transfers ownership via `state_take` (infallible, zero allocations, zero tokenizer steps), and even if a later allocation inside `tokens_for_lines` fails, `h.cursor` remains exact at `from` so a retry succeeds immediately.
- **Ownership & lifecycle:** `mark_state` owns an independent clone of `Tokenizer_State.stack`, is never aliased to `cursor_state` or checkpoint tables (verified by `test_x_bookmark_ownership_and_clearing` and the JSON OOM sweep), and is released by `mark_clear` on `invalidate_from`, `reset`, `set_language`, every `tokens_for_lines`, and `highlighter_destroy`.
- **Oracle & lexer parity:** `types.odin` and `lexers.odin` were unchanged from Round 1 and continue to match all 1,675 Rust oracle token rows across 19 files and offscreen edits.

### Proof correspondence & model integrity (`Highlight.lean`, `highlight.qnt`, `replay/main.odin`)
- **`Highlight.lean`:** Part 1 is byte-identical to baseline. Part 2 adds `MarkState`, `MarkMove`, `MarkMoves`, `MarkInv`, `markMove_inv`, `markMoves_inv`, `mark_ready`, `bookmark_exact`, `bookmark_restore_step`, `bookmark_rerequest_exact`, and `drain_then_rerequest`, proving that under `AdvanceOk` + `MarkMoves`, draining to `target` holds the bookmark at `m <= target` and restoring it needs no restart for any live slot `<= m`. Zero `sorry`, zero admits, only standard axioms (`propext`, `Classical.choice`, `Quot.sound`).
- **Proof scope vs. bounded verification (kept separate):** Lean proves the bookmark landing rule (`MarkMoves`) and budgeted progress (`AdvanceOk`) over generic deterministic `tokenizeLine` and sound `sameState`, composing them as hypotheses in `drain_then_rerequest`. Their joint per-call satisfaction by the concrete `advance` loop is verified by Quint `inv_catch` (across `CFGS = {(2,1), (4,1), (4,2), (2,2)}`) and real Odin replay (`replay/main.odin` against `emaki_highlight` + `document.Document`). Native UTF-8 scans, byte-level edit metadata, allocation/OOM, JSON stacks, CRLF, and the line cache are outside Lean/Quint and covered by the Odin unit suite and Rust oracle parity checks.
- **`highlight.qnt` & `replay/main.odin`:** Clean separation of action inputs (`cfg_k`, `cfg_b`, `op`, `in_*`) from observables; independent `fold_to` truth in Quint and uncached from-row-zero `tokenize_line` reference in replay; `inv_mark`, `inv_catch`, `inv_request`, and `inv_clean` verify bookmark exactness, progress `min(cfg_b, target - pre_cursor)` for general `B` including `1 < B < K`, zero-work bookmark resume, and canonical clearing. In the 100×60 seed-`12345` replay (`.raven/traces.4777732791`), `mark_capture` (4), `mark_jump` (1), `mark_resume` (2), `mark_dropped` (1), and `mid_budget` (43) fired, while `mark_mid_budget` (0) and `mark_edit` (0) were separately exercised and replayed via `tests/regression/highlight-drain.itf.json` and the generated witness counterexamples with `leaks=0 bad_frees=0`.

---

## Actionable findings

### High / Medium (blocking)

None.

### Low (non-blocking)

1. **Refresh stale "NOT RUN" verification status and minor doc details (`odin/highlight/implementation.md`, `odin/highlight/tests.md`)**
   - **Detail:** Because earlier Round 2 steps were harness-blocked from running shell commands, `implementation.md` (lines 7–20, 122, 145–187) and `tests.md` (lines 3–14, 56–68) still report Round 2 as uncompiled/not run. Additionally:
     - `implementation.md:155` and `tests.md:75` omit `-vet -vet-packages:main,emaki_highlight` from the replay build command (whereas `mise.toml:217` uses it and it builds cleanly without touching `vendor/raven/quint-odin`).
     - `implementation.md:24-32` omits `highlight_extra_test.odin` from its Files table.
   - **Action:** When next updating docs, record the passing Round 2 verification results from this review, align the replay build command with `mise.toml:217`, and add `highlight_extra_test.odin` to `implementation.md`'s Files table.

---

## Pinned Rust fixture correspondence

`tests/highlight_oracle/check.sh` now archives `test/fixtures/languages/rust.rs` from the baseline and runs it as the twentieth file. The Rust reference tokenizer and the Odin oracle must emit identical rows for its attribute, lifetime, raw multiline string, nested block comment and macro lines. `test_rust_fixture_attribute_and_nested_comment_rows` in `highlight_test.odin` checks the attribute and the four comment rows with explicit byte ranges and nesting depth. The counts of 19 files and 1,675 rows above describe the review before this fixture was added.
