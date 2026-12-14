# Review Round 2: `odin/pdf_viewport`

- **Preserved Round 1 review:** `odin/pdf_viewport/review.md` is untouched (verified empty `git diff`).
- **Production code status:** `odin/pdf_viewport/pdf_viewport.odin` and `odin/pdf_viewport/pdf_viewport_differential_test.odin` are untouched (verified empty `git diff`). No files outside `odin/pdf_viewport` were modified by Round 2.
- **Round 2 targets reviewed:** `odin/pdf_viewport/{proofs/Viewport.lean,pdf_viewport_test.odin,implementation.md,tests.md}`, cross-checked against `odin/pdf_viewport/review.md`, `odin/pdf_viewport/design.md`, and Bukko `de61b84:src/ui/pdf_render.rs` (`SCROLLBAR_TRACK_PADDING`, `scroll_y_from_thumb_top`).
- **Verdict:** **REQUEST CHANGES** — One blocking High defect introduced in Round 2 causes both `.raven/raven lean prove odin/pdf_viewport/proofs/Viewport.lean` and `mise run test:pdf-viewport` to fail with exit code `1`: `overflow_covers` in `odin/pdf_viewport/proofs/Viewport.lean:380:44` binds an unused hypothesis `(h : vw ≤ w)` rejected by Lean's unused-variable linter. All other Round 2 code/test changes (`fold_hi_attained`, `keepWindow_tight`, `635 ± 1 ULP` assertions, removal of dead `travel`, and the scrollbar inverse round-trip matching Bukko `scroll_y_from_thumb_top`) are verified and pass. One Low documentation follow-up also remains in `odin/pdf_viewport/tests.md:54-81` (and `implementation.md` theorem list) where stale Round 1 "not asserted / not run" text was left behind.

---

## Independent verification results (Round 2)

Every check below was executed independently in the foreground from the repository root with complete logs retained under `.raven/`. No source, test, proof, or build files were modified.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/pdf_viewport/proofs/Viewport.lean` | **`1`** | **FAILED** at `odin/pdf_viewport/proofs/Viewport.lean:380:44`: `error: Variable name 'h' is not explicitly referenced.` (`.raven/pdf-viewport-r2-lean.log`) |
| `mise` package task | `mise run test:pdf-viewport` | **`1`** | `build:port-raven` ok (`1.74s`); `parity:pdf-viewport` matched `8192` Rust cases in both `-o:none` and `-o:speed` (`21.61s`); **FAILED** at `.raven/raven lean prove odin/pdf_viewport/proofs/Viewport.lean` line `380:44` before reaching `odin test` steps (`.raven/pdf-viewport-r2-mise-test.log`) |
| Odin check (`-vet`) | `mise exec -- odin check odin/pdf_viewport -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/pdf-viewport-r2-check-vet.log`) |
| Odin tests (`-vet -debug -o:none`, strict mem) | `mise exec -- odin test odin/pdf_viewport -vet -debug -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-viewport-r2-debug` | `0` | **32/32 passed** in `866.959ms`, 0 leaks/bad frees (`.raven/pdf-viewport-r2-debug.log`) |
| Odin tests (`-vet -o:speed`, strict mem) | `mise exec -- odin test odin/pdf_viewport -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-viewport-r2-speed` | `0` | **32/32 passed** in `17.244ms`, 0 leaks/bad frees (`.raven/pdf-viewport-r2-speed.log`) |

---

## Round 1 follow-up audit

| # | Round 1 item | Audit result | Status |
| --- | --- | --- | --- |
| 1 | `keepWindow` tightness (`Viewport.lean`) | Added `fold_hi_attained` (`lines 100-114`) and `keepWindow_tight` (`lines 172-191`). Both elaborate and typecheck with zero warnings/errors. Together with `keepWindow_spec`, both endpoints are proved attained by visible pages, ruling out degenerate over-wide windows. | **Closed** (pending full Lean pass once #2 is fixed) |
| 2 | Overflow centered-edge bound (`Viewport.lean`) | Added `overflow_covers` (`lines 377-385`). The scaled-by-2 `Int` algebra (`left2 = 2*vx + (vw - w) - c2`, `left2 ≤ 2*vx ∧ 2*vx + 2*vw ≤ left2 + 2*w`) is mathematically sound, **but** `h : vw ≤ w` is redundant given `hc : -(w - vw) ≤ c2 ∧ c2 ≤ w - vw`, so Lean's unused-variable linter rejects line `380:44` and breaks `mise run test:pdf-viewport`. | **Open (Blocking — High)** |
| 3 | Test polish (`pdf_viewport_test.odin`) | Added `635 - 1 ULP` (`0x441ebfff -> 100`) and `635 + 1 ULP` (`0x441ec001 -> 101`) at `lines 119-121`; removed dead `travel` binding (`lines 297-305`); added scrollbar inverse round-trip for `200`/`800`/`1400` within `0.01` (`lines 306-313`). Verified directly against Bukko `de61b84:src/ui/pdf_render.rs:280,324-342` (`SCROLLBAR_TRACK_PADDING = 4.0`, `scroll_y_from_thumb_top`): `inv` evaluates the exact same formula on all three in-range points (Bukko's `span <= 0`, `travel <= 0`, and `.clamp` guards are no-ops here). All 32 tests pass in `-vet -debug -o:none` and `-vet -o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. | **Closed** |
| 4 | Stale "NOT RUN" docs (`implementation.md`, `tests.md`) | `implementation.md:6-22` and `tests.md:3-8` now record Round 1 verified evidence, **but** `tests.md:54-81` still retains stale Round 1 text claiming `635 ± 1 ULP` is not asserted, `S(10) = 1121` was derived by reading rather than running, Lean proofs have not been run, and speculating about `-vet` compile failures. `implementation.md:63-78` also omits the three Round 2 theorems from the main theorem list, and both docs still mark Round 2 as unrun. | **Partially open (Low)** |

---

## Actionable findings

### High (blocking)

1. **`overflow_covers` fails `.raven/raven lean prove` on unused variable `h` (`odin/pdf_viewport/proofs/Viewport.lean:380:44`)**
   - **Evidence:**
     ```text
     odin/pdf_viewport/proofs/Viewport.lean:380:44: error: Variable name `h` is not explicitly referenced.
     ```
     Both `.raven/raven lean prove odin/pdf_viewport/proofs/Viewport.lean` (`.raven/pdf-viewport-r2-lean.log`) and `mise run test:pdf-viewport` (`.raven/pdf-viewport-r2-mise-test.log`) exit with code `1`.
   - **Cause:** `hc : -(w - vw) ≤ c2 ∧ c2 ≤ w - vw` already implies `vw ≤ w` and suffices for `omega`, so `h : vw ≤ w` is never referenced in the proof body.
   - **Action (choose one):**
     - **Preferred (stronger correspondence with `clampX`):** State `overflow_covers` directly over `clampX` so `h : vw ≤ w` is genuinely used via `clampX_bounds`:
       ```lean
       theorem overflow_covers (x2 vx vw w : Int) (h : vw ≤ w) :
           let left2 := 2 * vx + (vw - w) - clampX x2 (w - vw)
           left2 ≤ 2 * vx ∧ 2 * vx + 2 * vw ≤ left2 + 2 * w := by
         intro left2
         have ⟨h1, h2⟩ := clampX_bounds x2 (w - vw) (by omega)
         constructor <;> omega
       ```
     - **Minimal fix:** Rename `(h : vw ≤ w)` to `(_h : vw ≤ w)` (or drop `h` since `hc` implies `vw ≤ w`).
   - **Re-verification required:** Re-run `.raven/raven lean prove odin/pdf_viewport/proofs/Viewport.lean` and `mise run test:pdf-viewport` and confirm exit `0` with axiom audit clean.

### Medium

None.

### Low (non-blocking, finish Follow-up #4)

2. **Remove remaining stale Round 1 "not run / not asserted" text in `odin/pdf_viewport/tests.md:54-81` and sync `implementation.md:60-79`**
   - **Detail:**
     - `tests.md:54-55` still states that adjacent-`f32` cases around `635` are *"not asserted, because I could not confirm their values without running anything"* — they are now asserted at `pdf_viewport_test.odin:119-121` and pass.
     - `tests.md:60-63` still flags `S(10) = 1121` as *"derived by reading `heightmap.odin`, not by running it"* (explicitly called out in `review.md:84`).
     - `tests.md:67` still states *"Lean proofs (`proofs/Viewport.lean`) have not been run either"* and `tests.md:79-81` still speculates about uncompiled `-vet` errors.
     - `implementation.md:63-78` lists Round 1 Lean theorems without `fold_hi_attained`, `keepWindow_tight`, and `overflow_covers`.
   - **Action:** Clean up `tests.md:54-81` to reflect verified state (keeping only genuine design notes like the aarch64 signed-zero tie policy and ±1 `f64`-model tolerances), add the three Round 2 theorems to `implementation.md`'s theorem list, and update both docs' Round 2 verification sections once finding #1 passes `mise run test:pdf-viewport`.
