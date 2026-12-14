# Review Round 3: `odin/pdf_viewport`

- **Preserved previous reviews:** `odin/pdf_viewport/review.md` and `odin/pdf_viewport/review-r2.md` are untouched.
- **Production & test code status:** `odin/pdf_viewport/pdf_viewport.odin`, `odin/pdf_viewport/pdf_viewport_test.odin`, `odin/pdf_viewport/pdf_viewport_differential_test.odin`, and `odin/pdf_viewport/design.md` were not modified after Round 2. No files outside `odin/pdf_viewport` were modified for Round 3.
- **Round 3 targets reviewed:** `odin/pdf_viewport/{proofs/Viewport.lean,implementation.md,tests.md}`, cross-checked against `odin/pdf_viewport/review-r2.md`, `odin/pdf_viewport/review.md`, `odin/pdf_viewport/design.md`, and `.raven/co-viewport-r2b.log`.
- **Verdict:** **APPROVE** — Both the Round 2 blocking High finding (`overflow_covers` unused hypothesis in `proofs/Viewport.lean`) and the Round 2 Low documentation follow-up (`tests.md` stale Round 1 text and `implementation.md` theorem list/status) are cleanly closed. Independent foreground execution of `mise run test:pdf-viewport`, `.raven/raven lean prove`, and `odin check -vet` all pass with exit code `0` and complete logs retained under `.raven/`. No High, Medium, or Low findings remain.

---

## Independent verification results (Round 3)

Every check below was executed independently in the foreground from the repository root with complete logs retained under `.raven/`. No source, test, proof, or build files were modified.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| `mise` package task | `mise run test:pdf-viewport` | `0` | `build:port-raven` ok (`515.8ms`); `parity:pdf-viewport` matched `8192` Rust cases in both `-o:none` and `-o:speed` (`6.13s`); `lean prove` ok (`111 declarations, 89 theorems, only propext/Classical.choice/Quot.sound`); `odin test -vet` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) **32/32 passed** in `99.181ms`; `odin test -o:speed -vet` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) **32/32 passed** in `11.167ms`; total `29.39s` (`.raven/pdf-viewport-r3-mise-test.log`; consistent with coordinator log `.raven/co-viewport-r2b.log`) |
| Standalone Raven Lean proof & axiom audit | `.raven/raven lean prove odin/pdf_viewport/proofs/Viewport.lean` | `0` | `axiom audit ok: odin/pdf_viewport/proofs/Viewport.lean (111 declarations, 89 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/pdf-viewport-r3-lean.log`) |
| Standalone Odin check (`-vet`) | `mise exec -- odin check odin/pdf_viewport -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/pdf-viewport-r3-check-vet.log`) |

---

## Round 2 finding verification

| # | Severity | Round 2 finding | Round 3 audit result | Status |
| --- | --- | --- | --- | --- |
| 1 | High (blocking) | `overflow_covers` unused variable `h : vw ≤ w` (`proofs/Viewport.lean:380`) broke `.raven/raven lean prove` and `mise run test:pdf-viewport` | Redundant `(h : vw ≤ w)` removed from `overflow_covers` (`proofs/Viewport.lean:380-385`). The remaining premise `hc : -(w - vw) ≤ c2 ∧ c2 ≤ w - vw` already implies `vw ≤ w`, so removing `h` eliminates the unused-variable error while strictly strengthening the theorem statement. The scaled-by-2 `Int` algebra (`left2 = 2 * vx + (vw - w) - c2`, `left2 ≤ 2 * vx ∧ 2 * vx + 2 * vw ≤ left2 + 2 * w`) is sound, uses no `sorry`/`admit`/custom axioms, and passes both `.raven/raven lean prove` (`111 declarations, 89 theorems`, standard axioms only) and `mise run test:pdf-viewport` with exit `0`. | **Closed** |
| 2 | Low | Stale Round 1 "not run / not asserted" text in `tests.md:54-81` and missing Round 2 theorems / status in `implementation.md` | `tests.md` (`54` lines) removes all stale Round 1 text (including `635 ± 1 ULP` unasserted, `S(10) = 1121` unrun, Lean proofs unrun, and speculative `-vet` errors), documents the verified `mise run test:pdf-viewport` coverage (`lines 3-9`), and retains only genuine numeric-scope notes (`lines 50-54`). `implementation.md` (`84` lines) records both Round 1 and Round 2 verified evidence (`lines 6-18`) and lists all 34 explicit `theorem` declarations in `proofs/Viewport.lean` (`lines 56-74`), including `fold_hi_attained`, `keepWindow_tight`, and `overflow_covers`. | **Closed** |

---

## Actionable findings

### High / Medium / Low

None. All Round 1 and Round 2 findings are closed and verified.
