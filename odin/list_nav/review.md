# Review: `odin/list_nav`

## Verdict

**APPROVED (`approved: true`)**

Both blocking findings from the prior review have been resolved and independently verified against the full diff, source files, proofs, and the fresh gate run recorded in `.raven/list-nav-check.log` (manifest `.raven/list-nav-run.gk0bcphg/manifest.json`, seed `20261216`, 93 stages, all `status: "ok"`, elapsed `304.8s`, `verdict: pass`). Every file under `odin/list_nav/` has a modification timestamp at or before `2026-12-16 01:36:53`, strictly predating the gate run (`01:37:10`–`01:42:15`).

---

## Resolution of Prior Blocking Findings

1. **`otool -L` linkage checks on `package` and `consumer` test executables (`odin/list_nav/check.py:446-458, 809-811, 828-829`):**
   - `stage_boundary` now passes `-keep-executable` to `odin test`, fails closed if any kept executable is missing, and returns the 4 test binaries (`package-tests-none`, `package-tests-speed`, `consumer-tests-none`, `consumer-tests-speed`).
   - `main()` captures `test_binaries`, enforces `len(test_binaries) == 4`, and runs `otool_libs(g, binary)` on every one of them.
   - Verified in `.raven/list-nav-run.gk0bcphg/stages/044-otool-package-tests-none.log` through `047-otool-consumer-tests-speed.log` and `manifest.json` (`facts.linked` contains all 8 binaries: `compare-{none,speed}`, `replay-{none,speed}`, `package-tests-{none,speed}`, `consumer-tests-{none,speed}`), each linking exclusively `/usr/lib/libSystem.B.dylib`.

2. **Fail-closed `length-only-equality` mutant control (`odin/list_nav/compare/main.odin:135-140, 194-198`; `odin/list_nav/check.py:603-607, 705-739`):**
   - `compare/main.odin` now emits `compare: string and flag procedures disagree for <id> string=<actual> flags=<expected>` via `result_text`.
   - `check.py` now uses `re.M` in `first()`, requires exit code strictly `1` (`ok=(1,)`), verifies the completion summary `compare: cases=21603 bad=940` with `21603 + 940 == 22543`, enforces exact 1:1 correspondence between `bad`, disagreement lines, and `rejected line:` counts with zero duplicates, enforces exact set equality between disagreed case IDs and the predicted set (`m["fam"]` + `m["pred"]`), validates all `21,603` remaining stdout results against the reference, and checks witness `a.2.3.-.3` as expected `-` vs actual `0`.
   - Independently verified against `.raven/list-nav-run.gk0bcphg/stages/089-mutant-length-only-equality-compare.log` (`compare: string and flag procedures disagree for a.2.3.-.3 string=0 flags=-`, `compare: cases=21603 bad=940`, `exit 1`).

---

## Full Audit Summary

- **Diff scope & hygiene:** All new code, proofs, models, and evidence docs live strictly under `odin/list_nav/`; no sibling packages or repository-root `tests/` were modified by this work; no git writes performed; `ODIN_BUILD_ROOT` stays under `.raven/odin-build` via `scripts/odin_paths.py` and the private scratch run directory (`.raven/odin-build/emaki-93dde711cb38/run.ua210bzi`) was cleaned up on exit.
- **Production API (`odin/list_nav/list_nav.odin`):** Zero imports and zero foreign blocks (`deps.py` exact sets `{"odin/list_nav"}` and `{"odin/list_nav", "odin/list_nav/consumer"}`). Four pure `"contextless"`, allocation-free procedures (`list_key`, `step_index`, `activation_target_flags`, `activation_target`) with `Key` and `Command` enums. Passes through all IME composing events (including Enter), claims modified Enter on single-line inputs, restricts arrows to plain Up/Down, distinguishes `.Pass`, `(0, false)` claimed/no-target, and `(index, true)` valid target, enforces exact byte equality without normalization, suppresses stale activations, guards all signed arithmetic against `min(int)`/`max(int)` overflow, and documents the intentional stale-high repair (`9` up at `n=3` -> `2`) while preserving valid/absent Rust semantics.
- **Native tests & external consumer (`list_nav_test.odin`, `consumer/`):** 13 package tests and 3 external consumer tests pass in both `-o:none` and `-o:speed` with `-vet` and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (zero leaks/bad frees; zero allocation attempts under refusing counting allocators for both `context.allocator` and `context.temp_allocator`). Confirmed raw UTF-8 bytes contain distinct composed (`c3 a9`) and decomposed (`65 cc 81`) forms across tests, replay, and `check.py`.
- **Historical Rust & Lean differential comparison (`compare/`, `Oracle.lean`):** Resolved pinned commit `6937479572a8e8fa83aecd514469fa73a44d409d` and blob `b1c778884b719f4746292d48e278efb0ca03fce3` from git history, verified byte-identical to `.riela/workflows/list-nav/list_nav.rs.in` with SHA-256 `dbebf0db817f0b320bee16ea5a70fa4a716bd6f59117e4335328ce00709b417c`. Compiled unchanged `ListKey`, `list_key`, `step_index`, `activation_target` offline with `rustc 1.100.1` (`-C overflow-checks=on`). Exact agreement across all `22,543` cases (`K`: 224, `S`: 1,579, `A`: 18,864, `F`: 1,876) between Odin (`none` and `speed`), `Oracle.lean` (64-bit signed bounds), and the Python reference, and across all `12,177` Rust-defined cases with the compiled Rust oracle.
- **Lean proofs (`ListNav.lean`):** 38 theorems covering key routing, stepping bounds/initialization/clamping/unit movement/singleton/stale repair, guarded arithmetic representability (`step_no_overflow`, `step_repr`), and activation suppression/precedence/fallback/bounds. `.raven/raven lean prove` axiom audit passed (`175 declarations, 115 theorems, only propext/Classical.choice/Quot.sound`, zero `sorry`/`admit`/custom axioms) and `lean -DwarningAsError=true` compiled cleanly.
- **Quint model & replay (`list_nav.qnt`, `replay/`):** `.raven/raven quint check`, 6 directed `quint test --backend rust` traces, and 6 seeded `quint run --invariant=safe --backend rust` runs (`200` samples × `40` steps each, cached `$HOME/.quint/rust-evaluator-v0.8.0/quint_evaluator`) all passed. Replay in both `-o:none` and `-o:speed` reported `leaks=0 bad_frees=0`, independent state with `activation_target_flags`/`activation_target` cross-checks, and positive counts for all 16 required non-vacuous witnesses on directed traces.
- **Baseline-first mutation controls & shrink verification:** All 48 baseline stages passed before any mutant executed. All 14 single-condition production mutants (the 7 required by `design.md` plus 7 branch-coverage controls) compiled from verified isolated copies of `list_nav.odin` (verified via compiler `.deps.json` and unchanged driver SHA-256) and were killed for their exact intended reasons, including shrinking `composingTest` (10 -> 6 states) with `.raven/raven quint shrink` and replaying against baseline (pass, exit 0) and mutant (fail, exit 1).

---

## Non-Blocking Notes

1. `odin/list_nav/implementation.md` and `odin/list_nav/tests.md` retain `UNVERIFIED` status banners from the earlier command-refused author turns; the authoritative passing evidence is `.raven/list-nav-check.log` and `.raven/list-nav-run.gk0bcphg/manifest.json`.
2. Minor polish items carried over from the prior review remain non-blocking: using `\u00e9`/`e\u0301` escapes in `list_nav_test.odin:300-301` (byte lengths 2 and 3 are already asserted at runtime), asserting `"leaks=0 bad_frees=0"` on sampled replay in `check.py:591` (confirmed present in stages `041` and `043`), asserting `field res.row: expected 0 actual 2` alongside `res.has` for `drop-matches-guard` in `check.py:633` (confirmed present in stage `065`), and updating the `--edition 2021` header comment in `compare/rust_driver.rs.in:8` to match `--edition=2024`.
