# Review: `odin/document` (Document & Bounded History Port — Post-Hardening Pass)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/emaki-baseline`)
- **Targets reviewed:** `odin/document/{document,history}.odin`, `odin/document/{helpers,document,history}_test.odin`, `odin/document/guards/main.odin`, `odin/document/replay/main.odin`, `odin/document/proofs/Emaki/{Doc,History}.lean`, `odin/document/history.qnt`, `odin/document/check.py`, `odin/document/{design,implementation,tests}.md`
- **Verdict:** **APPROVE** — All three medium-priority findings from the prior review (init/clone `ensure` guards + out-of-process `-disable-assert` guard suite, `History_Entry_View` borrowed-view type separation, and `--backend tlc` in `check.py`) are cleanly implemented and independently verified. Every `odin/document` check passes with exit status `0`: 10/10 `-disable-assert` guard traps, 44/44 Odin tests (default, `-vet`, `-disable-assert`, `-o:speed`) with zero leaks or bad frees, both Lean proof audits (byte-identical to baseline), executed Lean `Doc` (300 rows) and `History` (220 rows) oracles, exhaustive TLC verification of `history.qnt` (1,944 distinct states, depth 7), and 150 replayed ITF traces (50 via `check.py` + 100 via `mise run test:document`, `leaks=0 bad_frees=0`). Remaining items are minor, non-blocking follow-ups.

---

## Independent verification results

All commands were executed independently in the foreground from the repository root. Every log contains the command header, complete combined output, and final exit status.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| `check.py` `guards` | `mise exec -- python odin/document/check.py` | `0` | Built with `-disable-assert`; 10/10 guard cases trapped (`exit=-5`) with exact stderr messages (`.raven/document-guards.log`) |
| `check.py` `odin-check` | `mise exec -- python odin/document/check.py` | `0` | Clean (`.raven/document-odin-check.log`) |
| `check.py` `odin-test` | `mise exec -- python odin/document/check.py` | `0` | 44/44 tests passed, 0 leaks/bad frees (`.raven/document-odin-test.log`) |
| `check.py` `replay-build` | `mise exec -- python odin/document/check.py` | `0` | Built cleanly (`.raven/document-replay-build.log`) |
| `check.py` `lean-doc` | `mise exec -- python odin/document/check.py` | `0` | `axiom audit ok` — 209 decls, 88 theorems, standard axioms only (`.raven/document-lean-doc.log`) |
| `check.py` `lean-history` | `mise exec -- python odin/document/check.py` | `0` | `definition audit ok` (`Doc.lean`) + `axiom audit ok` — 160 decls, 63 theorems, standard axioms only (`.raven/document-lean-history.log`) |
| `check.py` `quint-typecheck` | `mise exec -- python odin/document/check.py` | `0` | Clean (`.raven/document-quint-typecheck.log`) |
| `check.py` `quint-run` | `mise exec -- python odin/document/check.py` | `0` | 200 samples / 50 traces / 12 steps, seed `0x0123456789abcdef`, no violation (`.raven/document-quint-run.log`) |
| `check.py` `quint-verify` (TLC) | `mise exec -- python odin/document/check.py` | `0` | Exhaustive TLC BFS (`--backend tlc`): 4 initial states, 19,444 generated, 1,944 distinct, 0 left on queue, depth 7, no violation in ~1.7–1.8s (`.raven/document-quint-verify.log`) |
| `check.py` `replay` | `mise exec -- python odin/document/check.py` | `0` | `Replayed 50 traces (document_history) leaks=0 bad_frees=0` (`.raven/document-replay.log`) |
| `odin check -vet` | `mise exec -- odin check odin/document -no-entry-point -vet` | `0` | 0 warnings/errors (`.raven/review-doc-check-vet.log`) |
| `odin test -vet` | `mise exec -- odin test odin/document -vet -out:.raven/review-doc-test-vet` | `0` | 44/44 tests passed, 0 leaks/bad frees (`.raven/review-doc-test-vet.log`) |
| `odin test -disable-assert` | `mise exec -- odin test odin/document -disable-assert -out:.raven/review-doc-test-noassert` | `0` | 44/44 tests passed, 0 leaks/bad frees (`.raven/review-doc-test-noassert.log`) |
| `odin test -o:speed` | `mise exec -- odin test odin/document -o:speed -out:.raven/review-doc-test-speed` | `0` | 44/44 tests passed, 0 leaks/bad frees (`.raven/review-doc-test-speed.log`) |
| `guards` `-vet` | `mise exec -- odin check odin/document/guards -vet` | `0` | 0 warnings/errors (`.raven/review-doc-guards-check-vet.log`) |
| `replay` check | `mise exec -- odin check odin/document/replay` | `0` | Clean (`.raven/review-doc-replay-check.log`) |
| `replay` `-vet` | `mise exec -- odin check odin/document/replay -vet` | `1` | 0 findings in `odin/document/replay/main.odin`; 4 pre-existing findings only inside `vendor/raven/quint-odin` (`replay.odin`, `contract.odin`, `itf.odin`) (`.raven/review-doc-replay-check-vet.log`) |
| Lean baseline diff | `diff -u .raven/emaki-baseline/proofs/Emaki/{Doc,History}.lean odin/document/proofs/Emaki/{Doc,History}.lean` | `0` | Byte-identical to baseline (`.raven/review-doc-lean-diff-doc.log`, `.raven/review-doc-lean-diff-history.log`) |
| Lean `Doc` oracle | `sh tests/document_oracle/check.sh` | `0` | `All 300 document rows agree with Lean` (`.raven/review-doc-doc-oracle.log`) |
| Lean `History` oracle | `sh tests/history_oracle/check.sh` | `0` | `All 220 history rows agree with Lean` (`.raven/review-doc-hist-oracle.log`) |
| `mise run test:document` | `mise run test:document` | `0` | 44 Odin tests, Lean `Doc`+`History` audit, 300-row Doc oracle, 220-row History oracle, `quint check`, 100-trace 60-step seed `12345` replay (`leaks=0 bad_frees=0`) in 30.31s (`.raven/review-doc-mise-test-document.log`) |
| Downstream check (`odin/editor`) | `mise exec -- odin check odin/editor -no-entry-point` | `0` | `odin/editor` library compiles cleanly against `History_Entry_View` |
| Full `mise run test` | `mise run test` | `1` | Failed exclusively in unrelated sibling test `odin/editor/editor_test.odin:248,554` (`string([]u8{...})` cast error inside `test:editor-integration`); not caused by `odin/document` (`.raven/review-doc-mise-test.log`) |

---

## Resolution of prior review findings

1. **Prior Medium 1 (Init and clone guards) — Resolved.**
   - `document_init`, `document_clone`, `entry_init`, `entry_init_with_bytes`, `entry_clone`, `history_init`, and `history_clone` all enforce `ensure(!dst.ready, ...)` before zeroing or writing, and all three `*_clone` procedures enforce `ensure(dst != src, ...)` before touching either side.
   - Using `ensure` keeps these memory-safety preconditions active under `-disable-assert`, verified across all 10 cases in `odin/document/guards/main.odin` via `check.py`'s `guards` step.
   - Allowed reuse after `*_destroy` and after failed init/clone is verified in `test_reinit_after_destroy_and_after_failed_init`.

2. **Prior Medium 2 (`check.py` `quint-verify` backend) — Resolved.**
   - `odin/document/check.py:44-50` now runs `quint verify odin/document/history.qnt --main history --invariant safe --backend tlc` without `--max-steps 8`, completing exhaustive BFS over all 1,944 reachable distinct states (depth 7) in under 2 seconds.

3. **Prior Medium 3 (Borrowed view type safety) — Resolved.**
   - `history_undo_at` and `history_redo_at` now return `(view: History_Entry_View, ok: bool)`. `History_Entry_View` (`history.odin:47-53`) carries only `before_doc`, `after_doc`, `before_sel`, `after_sel`, and `bytes` — no `allocator` or `ready` field — so passing a borrowed view to `entry_destroy`, `entry_clone` (as `dst`), or `history_push` is a compile-time error.
   - `entry_view`, `entry_matches_view`, `replay/main.odin`, and `history_test.odin` (`test_view_does_not_own_storage`, `test_history_default_budget`) are cleanly updated, and downstream `odin/editor` compiles without errors against the new return type.

4. **Prior Low 4 (Executed Lean `History` oracle) — Resolved.**
   - `tests/history_oracle/check.sh` executes all 220 rows against compiled `Emaki.History`, agrees on all 220 rows, and is wired into `mise run test:document`.

---

## Parity & contract summary

- **Rust `doc.rs` parity (`odin/document/document.odin`):** Full API and behavioral parity (`Edit`, `Owned_Edit`, `Assoc`, `Selection`, `Range`, `User_Event`, `allow_transaction`, `Document` queries, transactional `document_apply_edit`). 64-bit `uint` offsets (`#assert(size_of(uint) == 8)`), `MAX_TEXT_LEN` cap, non-wrapping overflow-checked `edit_map_pos`, strict `utf8.valid_string` validation (NUL and U+FFFD accepted; overlongs, surrogates, truncated, and > U+10FFFF rejected), and fresh-buffer swap in `document_apply_edit` supporting self-borrowed insertions and rollback on OOM.
- **Rust `history.rs` parity (`odin/document/history.odin`):** Matches `DEFAULT_HISTORY_BYTES` (32 MiB, now tested in `test_history_default_budget`), `ENTRY_OVERHEAD` (128), charge accounting and custom-charge preservation, oldest-first `done`/`undone` stacks, saturating add/sub, `push` (reserve-first, redo drain without `reduced`, push, trim), `trim` (oldest `done` then oldest `undone`, single compaction with stale-tail zeroing, sticky `reduced`), `undo`/`redo` (staged clone + reserve before mutating either stack, independent caller ownership), and `reset`/`destroy`.
- **Lean `Char` vs UTF-8 contract:** Accurately bounded and explicitly verified across `test_utf8_bridge_differential`, `tests/document_oracle/check.sh` (300 executed `Emaki.Doc` rows with byte-to-scalar conversion), and `tests/history_oracle/check.sh` (220 executed `Emaki.History` rows). Both Lean files remain byte-identical to baseline and audit cleanly.
- **Quint model & Odin replay (`history.qnt`, `replay/main.odin`):** Exhaustively checked with TLC and replayed against real `History` across 50 (`check.py`) + 100 (`mise run test:document`) ITF traces using only decoded action inputs, validating full snapshot contents (strings, selections, computed charges) with zero leaks and zero bad frees.

---

## Actionable findings (non-blocking)

### Low

1. **`move_top` output-entry guard still uses `assert` instead of `ensure` (`odin/document/history.odin:423`)**
   - **Detail:** `document_init`, `document_clone`, `entry_init`, `entry_init_with_bytes`, `entry_clone`, `history_init`, and `history_clone` all use `ensure(!dst.ready, ...)` so re-init/overwrite leaks remain trapped under `-disable-assert`. However, `move_top` (`history.odin:423`) still uses `assert(!out.ready, "undo/redo output must be a zeroed entry")`. Under `-disable-assert`, passing an already-initialized `out` to `history_undo` or `history_redo` would silently overwrite and leak `out`'s owned strings at line 436 (`out^ = src^[n - 1]`).
   - **Action:** Change `assert(!out.ready, ...)` at `history.odin:423` to `ensure(!out.ready, ...)` and add `history_undo_occupied` / `history_redo_occupied` cases to `odin/document/guards/main.odin` and `odin/document/check.py`.

2. **Coordinator-owned `mise.toml` `test:document` does not yet run the `guards` step (`mise.toml:127-136`)**
   - **Detail:** `test:heightmap` runs `python tests/heightmap_guards/check.py`, while `test:document` does not yet run `python odin/document/check.py guards` (or `quint verify ... --backend tlc`). Both `odin/document/tests.md` and `odin/document/implementation.md` already note this gap transparently.
   - **Action:** When updating coordinator-owned `mise.toml`, add `python odin/document/check.py guards` (and optionally `python odin/document/check.py quint-verify`) to `tasks."test:document"`.

3. **Stale verification status text in `odin/document/tests.md` and `odin/document/implementation.md`**
   - **Detail:** Because the prior implementation/test pass had no shell approval, `odin/document/tests.md:5-22` and `odin/document/implementation.md:141-147` still describe the follow-up pass as unverified. In addition, `odin/document/implementation.md:112-113` still says `runHistory` is not yet compared with compiled Lean, whereas `tests/history_oracle/check.sh` now compares all 220 rows against compiled `Emaki.History` and passes.
   - **Action:** Update `tests.md` and `implementation.md` with the observed passing logs from this review (or treat this `review.md` as the closing verification record for the session).

4. **No `raven.model.json` manifest or `raven-quint codegen` drift check (`odin/document/replay/main.odin:95-163`)**
   - **Detail:** Carried over from prior review: `replay/main.odin` uses reviewed hand-written adapters with `require_exact_fields(row, VARS)` (sound at runtime, verified over 150 traces) rather than generated adapters + `check-codegen`.
   - **Action:** Optionally add `raven.model.json` and wire `.raven/raven quint codegen` + `check-codegen` when standardizing replay harnesses across packages.

5. **Minor API-consistency and test-coverage polish**
   - `history.odin:148,246,251` (`entry_equal`, `entry_view`, `entry_matches_view`) do not check `ready`, unlike `document_equal` (`document.odin:299-300`) and `entry_clone` (`history.odin:124`); either assert `ready` consistently or document zero-entry behavior explicitly.
   - `edit_to_owned` does not yet have a dedicated `Fail_Alloc` test, and `check.py`'s `odin-check` / `odin-test` steps could pass `-vet` (both already pass cleanly with `-vet`).
