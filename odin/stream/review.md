# Review: `odin/stream` (Stream History & Composer Port)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/emaki-baseline/crates/emaki-core/src/stream.rs`, `tests/lean_oracle/stream_lasso.rs`, `crates/emaki-gpui/src/kit/stream_composer.rs`, `proofs/Emaki/Chat.lean`, `proofs/Main.lean`)
- **Targets reviewed:** `odin/stream/stream.odin`, `odin/stream/{helpers,stream,stream_extra}_test.odin`, `odin/stream/proofs/Stream.lean`, `odin/stream/stream.qnt`, `odin/stream/replay/main.odin`, `odin/stream/example/main.odin`, `odin/stream/{design,implementation,tests}.md`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf` (macOS 64-bit)
- **Verdict:** **APPROVE** — All eight planned verification gates in `design.md` / `tests.md` were executed independently in the foreground and passed with exit status `0`, alongside `-vet`, `-disable-assert`, `-o:speed`, and an independent 4,096-action compiled-Rust differential oracle (`tests/stream_oracle/check.py`). Functional parity with `stream.rs` and `stream_composer.rs`, `odin/document` type reuse and conversion, UTF-8 boundary and malformed-byte handling, checked overflow, aliasing safety, amortized pointer-table / per-entry storage, allocation-fault atomicity with zero leaks/bad frees, Lean proof audit (266 declarations, 112 theorems, standard axioms only), Quint witness runs (5/5), and 100-trace x 60-step (6,100-state) Odin ITF replay (`leaks=0 bad_frees=0`) are all verified. Remaining items are minor, non-blocking follow-ups.

---

## Independent verification results

All commands were executed independently in the foreground from the repository root with complete combined logs captured under `.raven/`. No source files were edited during this review.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Package check | `odin check odin/stream -no-entry-point` | `0` | Clean (`.raven/stream-check.log`) |
| Package check (`-vet`) | `odin check odin/stream -no-entry-point -vet` | `0` | 0 warnings/errors (`.raven/stream-check-vet.log`) |
| Unit & differential tests | `odin test odin/stream -out:.raven/stream-test` | `0` | 31/31 tests passed, 0 leaks/bad frees (`.raven/stream-test.log`) |
| Tests (`-vet`) | `odin test odin/stream -vet -out:.raven/stream-test-vet` | `0` | 31/31 tests passed, 0 leaks/bad frees (`.raven/stream-test-vet.log`) |
| Tests (`-disable-assert`) | `odin test odin/stream -disable-assert -out:.raven/stream-test-noassert` | `0` | 31/31 tests passed, 0 leaks/bad frees (`.raven/stream-test-noassert.log`) |
| Tests (`-o:speed`) | `odin test odin/stream -o:speed -out:.raven/stream-test-speed` | `0` | 31/31 tests passed in 30.257ms, 0 leaks/bad frees (`.raven/stream-test-speed.log`) |
| Public example | `odin run odin/stream/example -out:.raven/stream-example` | `0` | Exact expected output: `(0, User, "hi", false)`, `(1, Assistant, "a", false)`, `next_id=2 composer=""` (`.raven/stream-example.log`) |
| Example check (`-vet`) | `odin check odin/stream/example -vet` | `0` | 0 warnings/errors (`.raven/stream-example-check-vet.log`) |
| Lean proofs & axiom audit | `RAVEN_LEAN_SRC=odin/stream/proofs .raven/raven lean prove odin/stream/proofs/Stream.lean` | `0` | `axiom audit ok: odin/stream/proofs/Stream.lean (266 declarations, 112 theorems, only propext/Classical.choice/Quot.sound)`; 0 `sorry`/`admit`/custom axioms (`.raven/stream-lean.log`) |
| Quint typecheck | `quint typecheck odin/stream/stream.qnt` | `0` | Clean (`.raven/stream-quint-typecheck.log`) |
| Quint witness runs | `quint test odin/stream/stream.qnt --main stream --match '_run$'` | `0` | 5/5 passing (`boundary_run`, `empty_run`, `nav_persist_run`, `interleaved_run`, `stale_run`) (`.raven/stream-quint-test.log`) |
| Replay check | `odin check odin/stream/replay` | `0` | Clean (`.raven/stream-replay-check.log`) |
| Replay check (`-vet`) | `odin check odin/stream/replay -vet` | `1` | 0 findings in `odin/stream/replay/main.odin`; 4 pre-existing findings exclusively in `vendor/raven/quint-odin` (`replay.odin:5`, `contract.odin:23-24`, `itf.odin:338`) (`.raven/stream-replay-check-vet.log`) |
| Quint + Odin ITF replay | `RAVEN_RUNNER=odin/stream/replay .raven/raven quint test odin/stream/stream.qnt safe 100 60 12345` | `0` | 100 traces x 61 states (100 initial + 6,000 transition comparisons) in `.raven/traces.1507566699`; `[ok] No violation found`; `Replayed 100 traces (emaki_stream) leaks=0 bad_frees=0` (`.raven/stream-replay.log`) |
| Real Rust differential oracle | `mise exec -- python tests/stream_oracle/check.py` | `0` | `Matched Rust after 4096 stream actions (-o:none)` and `(-o:speed)` against compiled baseline `stream.rs` (`.raven/stream-rust-oracle.log`) |

---

## Independent audit by dimension

### 1. Functional parity (`stream.odin` vs `stream.rs`, `stream_lasso.rs`, `stream_composer.rs`)
- **State & types (`stream.odin:35-89`):** Exact match to Rust `StreamState`, `StreamEntry`, `StreamRole` (`System`, `User`, `Assistant`), and `VimMode` (`Normal`, `Insert`, `Replace`, `Visual`, `Visual_Line`, `Operator_Pending`). Reuses `document.Edit`, `document.Selection`, `document.Error`, `document.edit_is_wf`, `document.selection_clamp`, and `document.selection_cursor` directly. Provides `stream_composer_to_document` (`stream.odin:297-300`) delegating cleanly to `document.document_init`.
- **Default state (`stream.odin:96-104`):** Empty history, `next_id = 0`, empty composer, `selection = {0, 0}`, `has_nav = false`, `mode = .Insert`, zero allocations.
- **Transitions (`stream.odin:311-478`):**
  - `stream_edit_composer`: validates UTF-8 before dispatch (`.Invalid_Utf8` even on malformed edit bounds), checks `edit_is_wf` and UTF-8 scalar boundaries (`is_boundary` matching Rust `str::is_char_boundary`), rejects invalid edits without touching selection, checks overflow after subtracting removed bytes, handles valid empty edits without allocating while still clamping selection, stages the full splice before freeing old storage, and clamps each selection endpoint independently without sorting or snapping.
  - `stream_submit_composer`: returns `(0, false, .None)` unchanged on empty draft (even without requiring a `next_id` successor); otherwise checks `next_id == max(u64)` and prepares entry + table slot before committing, moves `s.composer` buffer directly into the new `.User` (`streaming = false`) entry without copying bytes, clears composer and selection to `{0, 0}`, increments `next_id`, and preserves whitespace, navigation, and mode.
  - `stream_start_stream`: checks `next_id == max(u64)`, prepares empty `.Assistant` (`streaming = true`) entry + table slot, appends at tail, increments `next_id`, preserves draft/selection/nav/mode.
  - `stream_append_by_id`: validates UTF-8 before lookup (`.Invalid_Utf8` even for stale targets), ignores missing/finished/future/non-streaming IDs (`false, .None`), returns `(true, .None)` for empty chunks on live targets without allocating, checks overflow before addition and capacity growth, uses overlap-safe `copy` when spare capacity exists, and stages old bytes + chunk into a new buffer while old bytes remain live before swapping and freeing.
  - `stream_finish_by_id`: clears `streaming` on matching ID; repeated finishes and unknown IDs are harmless.
  - `stream_navigate_history`: no-op on empty history; otherwise sets `has_nav = true`, `nav = int(min(idx, uint(count - 1)))`, `mode = .Normal`, leaving composer untouched.
  - `stream_submit_text` & `stream_snapshot`: match `emaki-gpui/src/kit/stream_composer.rs` (`submit` skips empty text even with a pending draft, replaces whole draft with cursor at byte length, then submits with two explicit commit points; `stream_snapshot` deep-copies via `stream_clone`).
  - `stream_is_well_formed` (`stream.odin:267-294`): matches Rust `is_well_formed` literally (including O(n) dense fast path and O(n^2) pairwise scan fallback for arbitrary sparse/reordered/duplicate histories).
- **Differential confirmation:** Independent execution of `tests/stream_oracle/check.py` confirmed bit-for-bit parity against compiled Rust `stream.rs` across 4,096 actions in both `-o:none` and `-o:speed`.

### 2. Ownership, aliasing, overflow, and performance
- **Lifetime guards:** `stream_init` (`ensure(!s.ready, ...)`) and `stream_clone` (`ensure(dst != src, ...)` and `ensure(!dst.ready, ...)`) enforce memory-safety preconditions via `ensure`, remaining active under `-disable-assert`. `stream_destroy` is a safe no-op on zeroed or already-destroyed owners. `Entry_View` is a pure read-only borrowed view without ownership fields.
- **Storage & amortized cost:** `table: []^Entry` grows geometrically (`MIN_SLOTS = 8`) copying pointers only; entries are separately heap-allocated and address-stable across table relocations; each entry buffer grows independently (`MIN_BYTES = 16`, doubling with exact-need fallback in `grow_capacity`). `test_stable_entries_and_amortized_cost` verifies pointer stability across 2,000 relocations and logarithmic allocation counts / linear requested bytes up to 64,000 1-byte appends.
- **Checked arithmetic:** `max_entries = max(int) / size_of(^Entry)` prevents `new_cap * size_of(^Entry)` and `count + 1` overflow; `grow_capacity` guards `old_cap <= limit / 2` before doubling; `next_id == max(u64)` returns `.Overflow` before increment.
- **Allocation-fault atomicity:** `prepare_entry` allocates the entry before `reserve_entry` and frees it if table growth fails; `stream_edit_composer` and growing `stream_append_by_id` allocate and populate the new buffer before freeing the old one; `stream_clone` unwinds all partial entries and table via `stream_destroy(&out)` on failure. Verified across deterministic allocation sweeps (`test_fault_*`, `test_submit_text_fault_commit_points`) and a 1,200-step randomized fault differential (`test_differential_with_random_faults`) with zero leaks and zero bad frees.

### 3. Proof correspondence (`odin/stream/proofs/Stream.lean`)
- `Stream.lean` models `Role`, `Mode`, `Msg`, `St`, byte lists (`List UInt8`), `Nat` indices, abstract boundary predicate `bnd`, and all six transitions faithfully to `stream.rs` and `stream.odin` (with rejected steps as identity).
- Verified via Raven with zero `sorry`, zero `admit`, and only standard axioms (`propext`, `Classical.choice`, `Quot.sound`):
  - **Conservation & splice:** `edit_comp`, `edit_sel`, `edit_total`, `edit_total_reject`, `submit_total`, `start_total`, `finish_total`, `nav_total`, `append_total`, `append_no_match`, `edit_reject`, `submit_empty`, `nav_empty`.
  - **History indexing & ID bounds:** `dense_snoc`, `dense_ids_lt`, `dense_wf`, `next_id_checked`, `match_iff_index`, `no_match_beyond`, `lookup_beyond`, `snoc_old`, `snoc_new`, `submit_keeps_old`, `start_keeps_old`.
  - **Reachability & role isolation:** `empty_inv`, `edit_inv`, `submit_inv`, `start_inv`, `append_inv`, `finish_inv`, `nav_inv`, `step_inv`, `run_inv`, `run_wf`, `append_user_isolated`, `append_finalized`, `append_other`, `finish_other`, `finish_idempotent`, `finishOne_not_live`, `late_chunk_ignored`.
- Trust boundaries are accurately documented in `Stream.lean:6-11` and `implementation.md:67-68`: UTF-8 validation (`core:unicode/utf8`), machine-integer overflow checks, allocation-fault atomicity, aliasing, and lifetimes are outside the Lean proofs and verified by Odin tests and replay.

### 4. Quint model & Odin ITF replay (`stream.qnt`, `replay/main.odin`)
- `stream.qnt` uses literal UTF-8 byte lists (`""`, `"a"`, `"漢"`, `"😀"`, `U+FFFC`, `NUL`, `"ab"`), explicit continuation-byte boundary checks, scan-based transitions (independent of Odin's dense lookup), and disables only inputs that would exceed model bounds (`MAXB = 8`, `MAXE = 4`) without truncating results or suppressing invalid edits / stale IDs.
- `safe` checks `reachInv(st)`, `reachInv(pre)`, and `transOk(op, inp, pre, st, res)` (conservation, splice prefix/suffix, clamped selection, isolation, ignored-step identity, results).
- All 5 deterministic witness runs (`boundary_run`, `empty_run`, `nav_persist_run`, `interleaved_run`, `stale_run`) assert concrete bytes, flags, and IDs and pass.
- `replay/main.odin` decodes only `op` and `inp` for dispatch (`Action` excludes expected states/results), clones `st.pre` from the real `stream.Stream` itself before each step, rejects unknown ops and out-of-range catalog keys, compares every observable field of `op`, `inp`, `st`, `pre`, `res` (including `well_formed` and `past_end`), and cleans up on all paths. Replaying 100 traces of 60 steps at seed `12345` verified 100 initial + 6,000 transition states with `leaks=0 bad_frees=0`. (Sampled evidence, distinct from mathematical proof.)

### 5. Tests & public example
- `stream_test.odin`, `stream_extra_test.odin`, and `helpers_test.odin` cover the full acceptance matrix in `design.md:128-140` (Rust unit sequences, 200-step xorshift, 240-case `runStream` oracle rows + intermediate byte assertions, full `from`/`to` byte matrix with mixed 1/2/3/4-byte UTF-8, combining marks, CRLF, NUL, U+FFFD, 11 malformed UTF-8 inputs including stale targets and invalid edit bounds, interleaving, navigation, 1,500-step random differential, 1,200-step fault differential, predicate fixtures, overflow limits, `grow_capacity`, self/cross-entry aliasing with and without growth, pointer stability and amortized cost, bidirectional snapshot independence, document conversion, and per-allocation fault sweeps).
- `example/main.odin` uses only exported APIs, checks errors, defers cleanup, passes `-vet`, and outputs the exact required lines.

---

## Actionable findings (non-blocking)

### Low

1. **Stale "NOT RUN / unverified" status in `odin/stream/tests.md` and `odin/stream/implementation.md`**
   - **Detail:** Because earlier workflow stages did not have shell approval, `odin/stream/tests.md:6-12,60-61` and `odin/stream/implementation.md:7-14,70-74` still report every check as unrun and flag `ite_eq_left`/`ite_eq_right` in `Stream.lean` as likely to fail. In fact all eight commands pass with exit status `0` and Lean 4 accepts `Stream.lean` cleanly.
   - **Action:** Update `tests.md` and `implementation.md` with the passing log paths and exit statuses from this review (or treat this `review.md` as the closing verification record prior to coordinator integration).

2. **Minor proof-correspondence additions in `odin/stream/proofs/Stream.lean`**
   - **Detail:** `Inv` (`Stream.lean:233-238`) proves `m.streaming = true → m.role = Role.assistant`, but does not include `∀ m ∈ s.hist, m.role ≠ Role.system` or `s.mode = .insert ∨ s.mode = .normal` (listed in `design.md:29,39` and checked in `stream.qnt:213`). Similarly, `next_id_checked` (`Stream.lean:268-271`) is stated for `doStart` only (not `doSubmit`), and dense-vs-scan equivalence is proved via pointwise `match_iff_index` / `no_match_beyond` / `lookup_beyond` without an explicit `Dense s → countLive id s.hist ≤ 1` corollary.
   - **Action:** Optionally add `no_system`/`mode_reachable` to `Inv`, `submit_next_id_checked`, and `dense_countLive_le_one` in a follow-up proof cleanup.

3. **Minor unit-test edge-case polish (`odin/stream/stream_test.odin`, `odin/stream/stream_extra_test.odin`)**
   - **Detail:**
     - `design.md:99` states "Empty submit needs no successor" (correctly implemented at `stream.odin:354-359`), but neither `test_checked_overflow_paths` (`stream_test.odin:582-596`) nor `test_id_edges` (`stream_extra_test.odin:116-139`) directly calls `stream_submit_composer` on an empty composer when `s.next_id == max(u64)`.
     - In `stream_extra_test.odin:122`, the comment on `stream_append_by_id(&s, max(u64) - 1, "q")` says `// user entry, not streaming`, whereas dense `lookup` rejects it at `id >= u64(s.count)` before reading `e.streaming` (already acknowledged in `tests.md:54-56`).
     - `test_destroy_zeroed_is_noop` (`stream_test.odin:822-826`) tests destroying a zeroed `Stream`, but does not also test idempotent double-destroy of a populated `Stream`.
     - `test_stream_oracle_240` compares against an in-file restatement of `runStream` rather than invoking compiled baseline `Emaki.Chat` directly (mitigated by `tests/stream_oracle/check.py` matching compiled Rust `stream.rs` across 4,096 actions).
   - **Action:** Add an empty-submit-at-`max(u64)` check, clarify the comment at `stream_extra_test.odin:122`, and add a double-destroy assertion if revisiting tests.

4. **Coordinator integration & vendored `-vet` note**
   - **Detail:** `mise.toml` is intentionally untouched by this workflow. Separately, `odin check odin/stream/replay -vet` fails only due to 4 pre-existing unused-import / shadowing warnings inside `vendor/raven/quint-odin` (`replay.odin:5`, `contract.odin:23-24`, `itf.odin:338`), with 0 findings in `odin/stream/replay/main.odin`.
   - **Action:** Coordinator should wire `test:stream` into `mise.toml` (running the eight checks above plus optionally `python tests/stream_oracle/check.py`) and run the full `mise run test` suite.
