# Review: `odin/justify` (Total-Fit Paragraph Justification & Pretty Line Breaking)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`crates/emaki-core/src/justify.rs`, `crates/emaki-core/src/justify/{solve,pretty,tests}.rs`, inspected via `git show`)
- **Targets reviewed:** `odin/justify/justify.odin`, `odin/justify/solve.odin`, `odin/justify/pretty.odin`, `odin/justify/justify_test.odin`, `odin/justify/justify_independent_test.odin`, `odin/justify/proofs/Justify.lean`, `odin/justify/design.md`, `odin/justify/implementation.md`, `odin/justify/tests.md`; cross-checked against `tests/justify_oracle/{check.py,reference.py,reference.rs,main.odin}`
- **Verdict:** **APPROVE** — Functional parity with the pinned Rust baseline, floating-point operation ordering (zero FMA instructions verified in assembly), validation precedence, pruning/emergency retry/extreme fallback semantics, pretty tail re-balancing, checked arithmetic, caller-allocator transactional ownership, unit/differential test suites, and Lean proof/axiom audit all verify cleanly. Independent foreground execution of all four `design.md`/`tests.md` commands plus `-disable-assert` and the coordinator's Rust differential oracle passes with exit code `0`, `46/46` Odin tests passing (`-vet`, `-o:speed`, `-disable-assert`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, 0 leaks, 0 bad frees), exact bit-for-bit Rust parity across `1,024` paragraphs (`4,135` lines) in both `-o:none` and `-o:speed`, and clean Lean verification (`182` declarations, `112` theorems, standard axioms only). Four low-severity, non-blocking findings are recorded below.

---

## Independent verification results

All commands were executed independently in the foreground from the repository root with complete logs saved under `.raven/`. No source code, tests, Lean proofs, `mise.toml`, or files outside `odin/justify/review.md` were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`-vet`) | `mise exec -- odin check odin/justify -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/justify-check.log`) |
| Odin tests (`-vet`, memory checks) | `mise exec -- odin test odin/justify -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-test` | `0` | **46/46 passed** in 91.293ms, 0 leaks, 0 bad frees (`.raven/justify-test.log`) |
| Odin tests (`-vet`, `-o:speed`, memory checks) | `mise exec -- odin test odin/justify -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-speed` | `0` | **46/46 passed** in 21.926ms, 0 leaks, 0 bad frees (`.raven/justify-speed.log`) |
| Odin tests (`-disable-assert`, memory checks) | `mise exec -- odin test odin/justify -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -disable-assert -out:.raven/justify-review-noassert` | `0` | **46/46 passed** in 100.537ms, 0 leaks, 0 bad frees (`.raven/justify-review-noassert.log`) |
| Lean proofs & Raven axiom audit | `mise exec -- .raven/raven lean prove odin/justify/proofs/Justify.lean` | `0` | `axiom audit ok: odin/justify/proofs/Justify.lean (182 declarations, 112 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/justify-proof.log`) |
| Lean direct typecheck | `mise exec -- lean odin/justify/proofs/Justify.lean` | `0` | Clean, 0 warnings/errors (`.raven/justify-review-lean-direct.log`) |
| Independent Rust differential oracle | `mise exec -- python3 -B tests/justify_oracle/check.py` | `0` | Matched Rust line breaks, all `Line` fields, `set_width`, `Layout` cost and `candidates`, and `pretty_breaks` bit-for-bit across **1,024 paragraphs / 4,135 lines** in both `-o:none` and `-o:speed` (`.raven/justify-review-oracle.log`, `.raven/justify-oracle/cases.txt`) |

Additional static checks:
- **FMA check (`objdump -d`):** `0` `fmadd`/`fmsub`/`fnmadd`/`fnmsub` instructions in `justify::*` in both `.raven/justify-oracle/odin-justify-speed` and `.raven/justify-oracle/reference`.
- **Rune-set parity:** Exact 13-element `is_hanging_punctuation` (`0x2e, 0x2c, 0x3b, 0x3a, 0x21, 0x3f, 0x2026, 0x2019, 0x201d, 0x27, 0x22, 0x3001, 0x3002`) and 8-element `is_opening_quote` (`0x201c, 0x2018, 0x22, 0x27, 0xab, 0x2039, 0x300c, 0x300e`) tables match `crates/emaki-core/src/justify.rs` codepoint-for-codepoint.
- **Dependencies:** Odin `base:runtime`, `core:unicode/utf8` in package sources (`core:mem`, `core:slice`, `core:testing` in `*_test.odin` only); zero external dependencies and no Rust/Lean runtime.
- **Attribution:** Anomaly's Rune (MIT, Copyright Anomaly) attribution via Emaki `emaki-core::justify` at commit `6937479572a8e8fa83aecd514469fa73a44d409d` is present in `justify.odin`, `solve.odin`, `pretty.odin`, `justify_independent_test.odin`, and `proofs/Justify.lean` (see low-severity note for `justify_test.odin`).

---

## Independent audit summary

### 1. Frozen public declarations & encapsulation (`design.md`, `justify.odin`, `solve.odin`, `pretty.odin`)
- All 11 public types (`Status`, `Mode`, `Ending`, `Line_Count_Kind`, `Line_Count`, `Options`, `Pretty_Options`, `Measure`, `Paragraph`, `Line`, `Layout`, `Break` — 12 declarations) and all 22 public procedures match `design.md:27-100` in exact name, field order, enum tag order, and signature.
- Every internal constant, type, and helper (`COL_*`, `ROW_SIZE`, `sign_bit`, `rust_min`, `rust_max`, `is_finite`, `cube`, `checked_*`, `next_capacity`, `alloc_slice`, `reserve_rows`, `prefix_*`, `check_range`, `characters`, `is_ascii_space`, `next_word`, `CUBE_ROOT_2`, `sign_of`, `overflow_cost`, `positive_infinity`, `valid_options_tags`, `validate`, `fit`, `finish`, `Shape`, `make_shape`, `shape_*`, `target_lines`, `any_finite`, `cheapest`) is marked `@(private)`.
- Verified directly against `tests/justify_oracle/main.odin`, which compiles cleanly against `odin/justify` with `-vet` in both `-o:none` and `-o:speed`.

### 2. Functional & floating-point parity (`justify.rs`, `solve.rs`, `pretty.rs`)
- **Presets & text construction (`justify.odin:132-164, 470-570`):** `default_options`, `word_spacing_only`, and `default_pretty_options` match Rust field-for-field. `from_text` validates UTF-8 before invoking callbacks, measures `" "` first (even for empty/whitespace-only text), splits strictly on ASCII `{0x09, 0x0A, 0x0C, 0x0D, 0x20}`, measures word width, trailing hanging punctuation run, and leading opening quote in Rust's exact order, and caps each hang independently via `rust_min(..., width)`.
- **Prefix sums & range queries (`justify.odin:353-373, 426-465`):** Compact 9-column row layout stores `W[i+1], C[i+1], I[i+1], G[i], O[i]`, hangs, and protrusions with implicit `+0` at prefix zero. `natural`, `opportunities`, `characters`, and `set_width` preserve exact left-associative parenthesization matching Rust `justify.rs:263-277, 326-331`.
- **Validation (`solve.odin:50-93`):** Structural checks (`pending_gap`, invalid enum tags -> `.Invalid_Input`) run ahead of Rust's exact validation order (`Measure` -> `Line_Count` -> `Policy` -> `Space`), preserving empty-paragraph acceptance with invalid `space` and `-0.0` acceptance in numeric policy fields.
- **`fit` and `finish` (`solve.odin:97-219`):** Every expression — hanging/opening resolution, `target = (width + hanging) + opening`, last-line `delta = 0` clamp, `space_budget`/`track_budget`/`capacity`, `ratio`, `word_spacing`, `tracking`, `residual`, all three `strain` branches, `Soft`/`Fit` `ending` branches, `unbounded` fitness classification (`< -0.5`, `<= 0.5`, `<= 1.0`), Balanced `finish` relaxation and `1e-9` residual snap, `failure`/`overflow_cost`, `out.cost`, and ordinary Balanced `CUBE_ROOT_2` rejection — matches `solve.rs:64-216` in exact operation order and `rust_min`/`rust_max` NaN/signed-zero semantics.
- **DP, pruning, retry, and reconstruction (`solve.odin:236-509`):** `make_shape`, `target_lines`, `monotone` check (using `!(... >= ...)` so NaN disables pruning as in Rust), newest-start-first scan, strict `<` tie breaking, `bound`/`tight` early exit, single emergency retry preserving `previous` and cumulative `candidates`, extreme both-passes-fail default first-final-slot selection, backward refitting reconstruction with jump penalty, and direct reporting of `costs[terminal]` match `solve.rs:231-435`.
- **Pretty wrapping (`pretty.odin:17-179`):** Empty (`nil`), nonpositive/nonfinite width (singletons), greedy pass, all keep-greedy conditions (`line_count < 2`, `max_tail_lines < 2`, multi-word or wide last line, `tail_words <= tail_lines`), layered DP with exact cost/orphan/overwide formulas, nonfinite terminal fallback, and in-place tail overwrite preserving frozen prefix and greedy height match `pretty.rs:34-137`.

### 3. Invariants, checked arithmetic & transactional ownership
- `#assert(size_of(int) == 8)` enforces the 64-bit platform assumption.
- Checked arithmetic guards `checked_add`, `checked_mul`, `checked_inc`, `next_capacity`, and `alloc_slice` prevent signed/unsigned wraparound on storage growth, `solve` slot grids `(n+1)*states`, byte sizes, `candidates`, and `pretty_breaks` DP tables `(tail_lines+1)*(tail_words+1)`. `u64` counts (`o.lines.count`, `o.max_tail_lines`) are compared before narrowing to `int`.
- Every temporary allocation (`costs`, `previous`, `reachable`, `dp`, `prev`) is immediately guarded by `defer delete(..., allocator)`; `pretty_breaks` explicitly deletes `greedy` on every overflow or DP allocation failure; `reserve_rows` uses allocate/copy/commit/free; `from_text` builds in a temporary `Paragraph` and destroys the old owner only on commit; `destroy` frees with the stored allocator and zeroes the struct (idempotent). All error statuses return zero `Layout` / `nil` `[]Break` and leave existing owners (including `pending_gap`) intact.

### 4. Lean proofs & correspondence (`odin/justify/proofs/Justify.lean`)
- Pure Lean core only (no Mathlib, no `sorry`/`admit`/`partial`/`unsafe`/custom axioms; verified by both `lean` and `.raven/raven lean prove` across 182 declarations / 112 theorems).
- Covers all five obligation families in `design.md:265-291`:
  1. Greedy extension and outer loop (`grow_bounds`, `greedy_end_range`, `chunks_part`, `greedy_partition`).
  2. Reverse traversal termination and partition coverage (`stop_lt`, `trace_part`, `trace_covers`, `trace_length_le`).
  3. Layered pretty reachability, translation, and prefix splice (`reach_back`, `shift_part`, `splice_part`, `pretty_rebuild`).
  4. Strict-`<` selection (`pick_eq_none`, `pick_mem`, `pick_min`, `pick_keeps`, `pick_first_min`, `pick_decomp`), 1-D prefix DP lift (`dp_selects`, `dp_absent`), and terminal scan (`scan_mem`, `scan_min`, `scan_all_none`, `scan_finite`).
  5. Ordinary/emergency/both-absent pass selection and pretty bypass/nonfinite fallback (`ordinary_keeps`, `absence_selects_emergency`, `both_absent_default`, `pretty_bypass`, `pretty_nonfinite`, `pretty_result_partition`).
- Scope boundaries (pruning equivalence, binary64 rounding, exceptional scores, memory safety, Odin correspondence) are stated transparently in `Justify.lean:30-34`. See Finding 2 below for a low-severity gap in deriving `hprog` from flattened slot indices.

### 5. Unit & independent tests (`justify_test.odin`, `justify_independent_test.odin`)
- All 6 original Rust tests from `crates/emaki-core/src/justify/tests.rs` are ported faithfully in `justify_test.odin:99-210`.
- `justify_test.odin` and `justify_independent_test.odin` (46 tests total) cover presets, the full policy matrix (including signed zero), validation precedence, callback order, whitespace/UTF-8/CJK/combining scalars, builder protocol, `rust_min`/`rust_max`, brute-force differential verification of `solve` with pruning disabled (both presets, modes, endings, adjacent penalties, single/multi widths, exact and ragged targets), tie-order verification via `ref_dp_ends`, pruning consistency checks, exhaustive `ref_pretty` differential verification (600 randomized cases + nonfinite/threshold cases), hand-derived `fit` and emergency-retry numerical pins (all hand constants verified exact), proportional-font and protrusion integration tests, checked-limit tests without giant allocations, and full per-allocation fault-injection sweeps with tracking-allocator leak checks and independent allocators.

---

## Actionable findings

### High / Medium (blocking)

None.

### Low (non-blocking)

1. **`alloc_slice` does not guard `allocator.procedure == nil` (`odin/justify/justify.odin:276-288`)**
   - **Detail:** In Odin's `base:runtime/internal.odin:119`, `make([]T, count, runtime.Allocator{})` returns `(nil, nil)` (a zero-length slice with no error). `reserve_rows` (`justify.odin:316-318`) explicitly checks `if p.allocator.procedure == nil { return .Invalid_Input }`, whereas `alloc_slice` (used by `solve` and `pretty_breaks`) does not. While `design.md:111` makes a live freeing allocator a caller precondition, passing a zero-value allocator to `solve` or `pretty_breaks` on a non-empty paragraph would pass `alloc_slice` with `(nil, .Ok)` and trap out of bounds on `costs[s.origin] = 0` or `greedy[at] = ...`.
   - **Action:** Guard `if allocator.procedure == nil { return nil, .Invalid_Input }` (and defensively `if err != nil || len(s) != count { return nil, .Allocation_Failed }`) in `alloc_slice`.

2. **Lean proof assumes `hprog` abstractly instead of deriving it from flattened slot arithmetic (`odin/justify/proofs/Justify.lean:227-273`, `design.md:273-274`)**
   - **Detail:** `design.md:273-274` asks to model flattened solve slots with `S > 0` and derive strict prefix decrease from `start < end` and bounded row/class offsets. `Justify.lean` takes `hprog : ∀ s, S ≤ s → prev s / S < s / S` as a hypothesis to `stop_lt`, `trace_part`, and `trace_covers` without defining `slot i l h = i * (L * f) + l * f + h` or proving the slot div/mod decoding identities (`solve.odin:498-501`) and `hprog` from `start < end`, `l < L`, `h < f` (and default predecessor `0`). Additionally, `scan` proves minimality (`scan_min`) and all-none retention (`scan_all_none`) without an earliest-among-equals tie theorem analogous to `pick_decomp`.
   - **Action:** Add `slot` encoding/decoding lemmas (`slot L f i l h / (L * f) = i`, `slot % (L * f) / f = l`, `slot % f = h` under `l < L`, `h < f`) and a lemma deriving `slot L f start l h / (L * f) < slot L f end l' h' / (L * f)` from `start < end` (plus `0 / S < s / S` for `S ≤ s`), and optionally add a `scan_decomp` tie-order theorem.

3. **Missing cancellation-sensitive prefix test and reachable both-passes-fail test (`odin/justify/justify_test.odin:458-489`, `odin/justify/implementation.md:64`, `odin/justify/tests.md:135-137`)**
   - **Detail:** `design.md:307` lists cancellation-sensitive prefixes and `implementation.md:64` states that `justify_test.odin` tests "prefix formulas with cancellation-prone sums", but `test_prefix_formulas` uses only exact small integers (`20, 30, 40, 10, 12`). Furthermore, `tests.md:135-137` notes that both-passes-fail is not tested because no small input was found without private state surgery; however, calling `push_word(&p, 1e308, 1, 0)` (or `positive_infinity()`) via the public API produces `+inf` in both passes and directly exercises the default first-final-slot fallback.
   - **Action:** Add a cancellation-sensitive binary64 prefix test (e.g., `1e16` prefix followed by small non-integer widths/gaps) pinning exact bit equality of `natural`/`opportunities` against Rust's left-associative parenthesization, and add a public-API test for both-passes-fail (`width = 1e308` or `+inf`) checking `cost == +inf` and single-line `[0, n)` reconstruction.

4. **Minor defense-in-depth guard, test attribution, and stale `NOT RUN` status docs (`odin/justify/solve.odin:239-241`, `odin/justify/justify_test.odin:1-5`, `odin/justify/implementation.md:3-5`, `odin/justify/tests.md:9-26`)**
   - **Detail:**
     - `solve.odin:240` computes `lines = target + 1` without `checked_add(target, 1)` (safe for real paragraphs since `target <= n <= max(int)/72`, though `solve.odin:346` defensively checks `checked_add(n, 1)`).
     - `justify_test.odin:1-5` cites Emaki `6937479572a8e8fa83aecd514469fa73a44d409d` but omits the explicit Anomaly Rune MIT attribution carried in the other package files.
     - `implementation.md` and `tests.md` still state that none of the four commands were run (from earlier sandboxed stages); all four commands plus `-disable-assert` and `tests/justify_oracle/check.py` have now been verified in this review.
   - **Action:** Use `checked_add(target, 1)` in `make_shape`, add the Rune attribution header to `justify_test.odin`, and refresh status sections in `implementation.md` and `tests.md` when docs are next updated.
