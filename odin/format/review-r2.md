# Review Round 2: `odin/format` (Headless Syntax Formatter Port)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/format-reference/crates/emaki-core/src/format.rs`, `.raven/format-reference/proofs/Emaki/Format.lean`, `odin/highlight/types.odin`)
- **Historical Round 1 review:** `odin/format/review.md` (preserved unchanged)
- **Targets reviewed:** `odin/format/format.odin`, `odin/format/engine.odin`, `odin/format/format_test.odin`, `odin/format/format_independent_test.odin`, `odin/format/oracle/{main.odin,check.sh,visibility_check.sh}`, `odin/format/proofs/Format.lean`, `odin/format/format.qnt`, `odin/format/replay/main.odin`, `odin/format/{design,implementation,implementation-r2,tests,tests-r2}.md`, and `mise.toml` (`parity:format`, `test:format-native`, `verify:format`)
- **Verdict:** **APPROVE** — All Round 1 blocking findings and all Round 2 requirements (public API isolation, `#+private` engine and test files, external importer negative visibility probes, single-allocation bit-store validator bounded by peak nesting depth, constant-scratch differential loops, and documented Markdown model assumptions) are resolved and independently verified passing with zero semantic defects, zero leaks, and zero bad frees. Three **Low (non-blocking)** documentation/comment notes remain for optional cleanup.

---

## Independent verification results

All checks were executed independently in the foreground from the repository root with complete logs saved under `.raven/review-format-r2/`. No code, `mise.toml`, `review.md`, or test files were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`-vet`) | `mise exec -- odin check odin/format -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/review-format-r2/odin-check-vet.log`) |
| Odin tests (default, `-vet`) | `mise exec -- odin test odin/format -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-format-r2/format-tests` | `0` | **50/50 passed** in 185.5ms (`24` in `format_test.odin` + `26` in `format_independent_test.odin`), 0 leaks, 0 bad frees (`.raven/review-format-r2/odin-test-default.log`) |
| Odin tests (`-o:speed`, `-vet`) | `mise exec -- odin test odin/format -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-format-r2/format-speed` | `0` | **50/50 passed** in 36.8ms, 0 leaks, 0 bad frees (`.raven/review-format-r2/odin-test-speed.log`) |
| Odin tests (`-disable-assert`, `-vet`) | `mise exec -- odin test odin/format -disable-assert -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/review-format-r2/format-noassert` | `0` | **50/50 passed** in 289.0ms, 0 leaks, 0 bad frees (`.raven/review-format-r2/odin-test-noassert.log`) |
| External visibility check | `mise exec -- sh odin/format/oracle/visibility_check.sh` | `0` | `visibility_check: ok` — exact 8 public symbols in `format.odin`, `#+private` on `engine.odin` + both test files, passing control importer, 81 negative probes (all 65 `engine.odin` declarations + 16 test helpers) all rejected mentioning each name (`.raven/review-format-r2/visibility-check.log`) |
| External `odin test` importer probe | External `odin test` package importing `odin/format` (public API + private `Fail_Allocator`, `max_frames`, `validate_json`, plus undeclared symbol control) | `0` (public) / `1` (private) | Public API test passed (1/1); private symbols rejected with `'...' is not exported by 'format'` vs `'...' is not declared by 'format'` for undeclared names (`.raven/review-format-r2/ext-test-probe.log`, `.raven/review-format-r2/ext-test-probe2.log`) |
| Package dependency boundary (`deps.py`) | `deps.py` on `odin/format`, `odin/format/oracle`, `odin/format/replay` (`--forbid vendor/gekko`) | `0` | `odin/format`: `{document, format, highlight}`; `oracle`: `{document, format, oracle, highlight}`; `replay`: `{document, format, replay, highlight, vendor/raven/quint-odin}` (`.raven/review-format-r2/deps-{lib,oracle,replay}.log`) |
| Oracle & replay builds (`-vet`) & dynamic libs | `odin build` on `oracle` and `replay` (`-vet`) + `otool -L` | `0` | Clean builds; both link only `/usr/lib/libSystem.B.dylib` (`.raven/review-format-r2/{oracle,replay}-{build,otool}.log`) |
| Native task suite (incl. Rust parity, CLI, visibility, Lean) | `mise run test:format-native` | `0` | **285/285** Rust oracle cases matched in both `none` and `speed` builds; `oracle/check.sh` passed; `visibility_check.sh` passed; Lean axiom audit ok (`345 declarations, 196 theorems`, only `propext`/`Classical.choice`/`Quot.sound`); **50/50** Odin tests passed in `none` (219.9ms) and `speed` (26.6ms) in 44.66s (`.raven/review-format-r2/test-format-native.log`) |
| Quint check & full ITF replay suite | `mise run verify:format` | `0` | Quint typecheck passed; 9/9 named `*Test` traces replayed (`leaks=0 bad_frees=0`); `tests/regression/format-release-offset.itf.json` replayed (`leaks=0 bad_frees=0`) and tampered offset (`0` vs `10`) rejected; 100×60 Raven replay (`.raven/traces.1255639956`, seed `12345`) passed (`leaks=0 bad_frees=0`); 1000×60 Quint invariant check passed in 20.80s (`.raven/review-format-r2/verify-format.log`) |
| Replay mutant rejection (3 mutants) | `odin build odin/format/replay -vet -vet-packages:main,emaki_format -define:MUTANT=<m>` + replay on all 9 named traces for `byte`, `offset`, `owner` | `0` build / `1` replay | All 3 mutants rejected with `STATE_MISMATCH` (`held`, `offset`, `owned`) (`.raven/review-format-r2/mutants.log`) |
| Round 1 -> Round 2 engine move diff | `diff -u` of commit `7dbbe233:odin/format/format.odin` vs `odin/format/engine.odin` | `0` | Confirmed verbatim move of all emitters, UTF-8 gate, sink, and line helpers; only the public API moved to `format.odin` and `validate_json` gained the bounded bit store (`.raven/review-format-r2/engine-move-diff.patch`) |

---

## Round 1 finding & Round 2 requirement resolution audit

| Item | Status | Independent verification |
| --- | --- | --- |
| Round 1 Finding 1 (Medium): internal declarations exported publicly | **Resolved** | `format.odin` declares only the 8 public API symbols (`Status`, `Diagnostic`, `Output`, `output_bytes`, `output_string`, `output_destroy`, `format_document`, `format_document_checked`). All 65 internal declarations live in `engine.odin` under `#+private`. Confirmed by `visibility_check.sh` (integrated into `mise.toml` `test:format-native`) and external importer probes. |
| Round 2: test helper visibility from external importers | **Resolved** | Both `format_test.odin` and `format_independent_test.odin` start with `#+private`. Verified directly that Odin compiles imported `*_test.odin` files and now rejects external references to test helpers (`'Fail_Allocator' is not exported by 'format'`). Note Low Finding 2 below regarding the inaccurate comment about `_test.odin` compilation. |
| Round 2: bounded temporary allocation in strict JSON validator | **Resolved** | `validate_json` replaces the growing `[dynamic]u8` byte stack with `Frames`, a single upfront `make([]u8, int(need), allocator)` bit store of `ceil(max_frames(text) / 8)` bytes (`<= len(text)/8 + 1` bytes, zero resizes, zero allocation for scalars and empty containers, `defer delete(f.bits, allocator)` on all paths). Verified mathematically and via 2 new unit tests + existing OOM sweeps. |
| Round 2: accurate Markdown assumptions | **Resolved (code/model); minor doc inaccuracy** | `format.qnt:361-370` accurately documents why Markdown is not idempotent in general (`"x\r \n" -> "x\r\n" -> "x\n"`) and why `stable = true` holds on `ROWS_MD`. Exhaustive check of all 14,760 `ROWS_MD` combinations (lengths 1..4 × `trailing in {false, true}`) found **0 counterexamples**. Note Low Finding 1 below regarding Rust/TypeScript trailing blank runs in `implementation.md` / `implementation-r2.md`. |
| Round 1 Finding 2 (Low): stale `tests.md` / `implementation.md` tables | **Resolved** | `implementation.md` Files table now includes `engine.odin`, `format_independent_test.odin`, `oracle/check.sh`, `oracle/visibility_check.sh`, and docs, and lists all 9 named Quint runs including `releaseDiagnosticTest`. `tests.md` reflects Round 1 results and Round 2 allocation assumptions (Round 2 "not yet run" notices remain from the approval-blocked test turn; see Low Finding 3). |
| Round 1 Finding 3c (Low): differential test temp scratch accumulation | **Resolved** | All three differential loops in `format_independent_test.odin:1048, 1064, 1087` now call `free_all(context.temp_allocator)` per iteration. |
| Round 1 Finding 3a (Low): unused `STDERR` constant in `oracle/main.odin:36` | **Unchanged (non-blocking)** | Intentionally left as cosmetic; `-vet` passes cleanly. |

---

## Deep audit of Round 2 changes

### 1. Bounded bit-store validator (`engine.odin:775-933`)
- **Peak-depth upper-bound soundness (`max_frames`):** `max_frames` walks `text` forward using the exact same `v_string` and `v_ws` procedures as `validate_json`, skipping empty `[<ws>]` / `{<ws>}` pairs identically and tracking `depth` / `peak`. By induction over any valid prefix `text[:p]` consumed by `validate_json`:
  - Every `"` outside strings in a valid prefix is parsed by `v_string` in both routines; if `v_string` fails, `validate_json` returns an error immediately without pushing again (matching `max_frames`'s `break`).
  - Every `[` or `{` outside strings in a valid prefix occurs in `.Value` and executes the same `v.pos += 1; v_ws(&v); v_take(&v, closer)` check; nonempty openers increment `depth` by 1 in both routines.
  - Every `]` or `}` outside strings (and not consumed as an empty container closer) in a valid prefix matches the innermost frame in `.After` and decrements `depth` by 1 in both routines; any stray closer at `depth == 0` or mismatched closer causes `validate_json` to return immediately without another push (so `max_frames` returning at `depth == 0` or scanning past a mismatched closer can only preserve or overestimate the required peak).
  - Hence `f.depth < max_frames(text) <= 8 * frames_bytes_for(text)` holds at every `frames_push` call for every possible input string, valid or invalid.
- **Arithmetic & bit-packing safety:** `max_frames(text) <= uint(len(text)) <= uint(max(int))`, so `(max_frames(text) + 7) / 8` cannot overflow `uint` or `int(need)`. `frames_push` explicitly sets (`|= mask`) for objects and clears (`&~= mask`) for arrays, so reusing a bit position after popping an object and pushing a sibling array (e.g., `[{"a":1},[2]]`) cannot leave stale object bits.
- **Allocation & rollback:** `need == 0` allocates nothing (preserving 0 validator allocations on scalars and empty containers); `need > 0` issues one upfront `make([]u8, int(need), allocator)` with `defer delete(f.bits, allocator)`, returning `Out_Of_Memory` at offset 0 before parsing begins if allocation fails. Verified by `validator_temporary_allocation_is_one_exact_bit_store`, `frames_stack_mixes_objects_and_arrays_across_byte_boundaries`, `json_stack_growth_failures_are_reported` (`failures == 2`), and the full OOM sweeps.

### 2. Visibility boundary & `oracle/visibility_check.sh`
- Every single one of the 65 top-level declarations in `engine.odin` and all 9 helper declarations in `format_test.odin` are negatively probed in `oracle/visibility_check.sh` (plus 7 representative helpers in `format_independent_test.odin`; all 41 helpers in `format_independent_test.odin` are also statically guarded by `#+private` on line 1).
- The script's passing control probe confirms the relative import path `../../../odin/format` resolves cleanly, and each negative probe requires both non-zero `odin check` exit and the probed symbol name in stderr.
- Confirmed `odin/format/oracle/main.odin` and `odin/format/replay/main.odin` use only the 8 public declarations.

---

## Actionable findings

### Blocking

None.

### Low (non-blocking)

1. **Correct the Rust/TypeScript trailing-blank-run explanation (`odin/format/implementation-r2.md:94-96`, `odin/format/implementation.md:85-87`)**
   - **Detail:** `implementation-r2.md:94-96` states that Round 1's explanation for Rust/TypeScript non-idempotence (*"trailing blank runs can shorten"*) *"was wrong (a trailing blank run collapses once and is then stable)"*, and `implementation.md:86-87` repeats this correction. Direct execution of `format-oracle` proves the opposite:
     - `rust` / `typescript`: `"a\n\n\n\n"` -> pass 1 `"a\n\n\n"` -> pass 2 `"a\n\n"` -> pass 3 `"a\n"` (`p1 != p2`). Because `emit_code` does not collapse blank runs, each pass drops one trailing `\n` via `str::lines` until a single trailing `\n` remains.
     - `markdown`: `"a\n\n\n\n"` -> pass 1 `"a\n"` -> pass 2 `"a\n"` (collapses in one pass; non-idempotence in Markdown instead comes from `"x\r \n" -> "x\r\n" -> "x\n"` and `"x\r\r\n" -> "x\r\n" -> "x\n"`).
   - **Action:** Restore the accurate distinction between Rust/TypeScript (trailing blank runs lose one LF per pass) and Markdown (blank runs collapse once; non-idempotence comes from CR exposed before LF after horizontal trim) in `implementation.md` and `implementation-r2.md`.

2. **Correct the note claiming `*_test.odin` files are not compiled for external importers (`odin/format/implementation-r2.md:31-33, 43-44`, `odin/format/oracle/visibility_check.sh:95-97`)**
   - **Detail:** Both files assert that `_test.odin` files are only compiled under `odin test` for the owning package and that probing test helpers is merely a tripwire for symbols unreachable by construction. Independent probing on Odin `dev-2026-12` (`.raven/review-format-r2/ext-test-probe2.log`) shows that `odin check` on an external importer **does** compile `odin/format/*_test.odin`: referencing `format.Fail_Allocator` fails with `'Fail_Allocator' is not exported by 'format'`, whereas an undeclared name fails with `'Nonexistent_Symbol_XYZ' is not declared by 'format'`. Thus `#+private` on `format_test.odin` and `format_independent_test.odin` is genuinely necessary to prevent exporting test helpers, and `visibility_check.sh` is testing real enforcement rather than a hypothetical tripwire.
   - **Action:** Update those three notes to reflect Odin's actual compilation behavior.

3. **Minor status/hygiene cleanup (`odin/format/implementation.md:11`, `odin/format/implementation-r2.md:7-9`, `odin/format/tests-r2.md:3-5`, `.raven/format-r2/`, `odin/format/oracle/main.odin:36`)**
   - **Detail:**
     - `implementation.md:11`, `implementation-r2.md:7-9`, and `tests-r2.md:3-5` still note Round 2 tests as unrun from the approval-blocked implement/test turns; all checks have now been verified passing above.
     - `.raven/format-r2/{priv.awk,priv.py}` (leftover unused helper scripts from Round 2 editing) can be removed.
     - `odin/format/oracle/main.odin:36` (`STDERR :: c.int(2)`) remains unused (non-blocking, `-vet` clean).
     - Optional test enhancement: add an explicit sibling bit-reuse case (e.g., `[{"a":1},[2]]`, popping an object and pushing an array at the same bit index) to `frames_stack_mixes_objects_and_arrays_across_byte_boundaries` (currently exercised indirectly by `indep_differential_json_generated`).
