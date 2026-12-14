# Review: `odin/decor` (Decorations, Palette & Viewport Index Port) — Round 2

- **Baseline:** `6937479` (`.raven/emaki-baseline/crates/emaki-core/src/{decor,palette}.rs`, `.raven/emaki-baseline/proofs/Emaki/Decor.lean`)
- **Targets reviewed:** `odin/decor/{palette,decor,index}.odin`, `odin/decor/{helpers,palette,decor,independent,round2}_test.odin`, `odin/decor/proofs/Decor.lean`, `odin/decor/decor.qnt`, `odin/decor/replay/main.odin`, `odin/decor/{design,implementation,tests}.md`
- **Local contracts checked:** `odin/document/document.odin`, `odin/highlight/types.odin`, `odin/metalview/syntax.odin`
- **Verdict:** **APPROVE** — All three Medium (blocking) findings and all code/test Low findings from Round 1 have been resolved cleanly without regressions, and all 44 existing tests were preserved untouched alongside 8 new Round 2 regression tests (`round2_test.odin`). Independent verification in the foreground passes every check with exit code `0`: 52/52 Odin unit tests pass under `-vet`, `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `-disable-assert`, and `-o:speed` (zero leaks, zero bad frees); `odin/decor/replay` passes both `odin check` and `odin build` with `-vet -vet-packages:main`; `proofs/Decor.lean` audits cleanly via Raven (174 declarations, 95 theorems, standard axioms only, no `sorry`); and `decor.qnt` passes `quint check` and replays 100/100 traces × 60 steps (seed `12345`) against the real `document` and `decor` packages (`leaks=0 bad_frees=0`).

---

## Round 2 independent verification results

All commands were executed independently in the foreground from the repository root (Odin `dev-2026-12-nightly:709b1cf`, macOS). No repository code or `mise.toml` was modified in this review; all generated binaries, traces, and logs are strictly under `.raven/`.

| Check | Command | Exit | Result & Complete Log |
| --- | --- | --- | --- |
| Package check `-vet` | `odin check odin/decor -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/logs/decor-r2-check-vet.log`) |
| Unit tests `-vet` | `odin test odin/decor -vet -out:.raven/decor-unit` | `0` | 52/52 passed in 19.383ms, 0 leaks/bad frees (`.raven/logs/decor-r2-unit.log`) |
| Unit tests (strict memory) | `odin test odin/decor -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/decor-tests` | `0` | 52/52 passed in 14.55ms, 0 leaks/bad frees (`.raven/logs/decor-r2-unit-strict.log`) |
| Unit tests `-disable-assert` | `odin test odin/decor -disable-assert -out:.raven/decor-unit-noassert` | `0` | 52/52 passed in 14.813ms, 0 leaks/bad frees (`.raven/logs/decor-r2-unit-noassert.log`) |
| Unit tests `-o:speed` | `odin test odin/decor -o:speed -out:.raven/decor-unit-speed` | `0` | 52/52 passed in 12.065ms, 0 leaks/bad frees (`.raven/logs/decor-r2-unit-speed.log`) |
| Replay check (`-vet -vet-packages:main`) | `odin check odin/decor/replay -vet -vet-packages:main` | `0` | Clean, 0 findings in `main` (`.raven/logs/decor-r2-replay-check-vet-main.log`) |
| Replay build (`-vet -vet-packages:main`) | `odin build odin/decor/replay -vet -vet-packages:main -out:.raven/decor-replay-bin` | `0` | Clean, 0 findings in `main` (`.raven/logs/decor-r2-replay-build.log`) |
| Lean prove & audit | `.raven/raven lean prove odin/decor/proofs/Decor.lean` | `0` | `axiom audit ok: odin/decor/proofs/Decor.lean (174 declarations, 95 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/logs/decor-r2-lean.log`) |
| Quint typecheck | `.raven/raven quint check odin/decor/decor.qnt` | `0` | Clean (`.raven/logs/decor-r2-quint-check.log`) |
| Quint ITF replay | `RAVEN_RUNNER=odin/decor/replay .raven/raven quint test odin/decor/decor.qnt safe 100 60 12345` | `0` | `[ok] No violation found (10589ms at 9 traces/second). Replayed 100 traces (decor) leaks=0 bad_frees=0` (`.raven/logs/decor-r2-quint.log`, traces `.raven/traces.0108987606`) |

*Prior Round 1 Rust baseline palette parity check remains valid (`palette.odin` color constants and math were unchanged in Round 2; only `@(rodata)` on `DEFAULT_TOKENS` and tail-slot zeroing in `palette_remove_token` were added): all 13 fallback fields, 30 token colors, sRGB transfer, WCAG luminance/contrast, and OKLab math matched compiled baseline `palette.rs` bit-for-bit (`.raven/logs/decor-palette-bit-diff.log`).*

---

## Resolution of Round 1 findings

| # | Severity | Finding | Round 2 Verification |
| --- | --- | --- | --- |
| 1 | Medium | `Mark::map_through` was `@(private)` | **Resolved.** Exported as `mark_map_through :: proc(m: Mark, e: Edit) -> (out: Mark, kept: bool, ok: bool)` (`odin/decor/decor.odin:422-433`), called by `store_map_through_edit` in both preflight and commit passes, and directly tested in `test_mark_map_through_public` (`round2_test.odin:10-35`) for collapse, present zero `min_width`, reversed endpoints, unordered edit, offset overflow, and multibyte bias. |
| 2 | Medium | Dead marker blob bytes over-allocated in `store_resolve_line_formats` after edit drops | **Resolved.** `store_resolve_line_formats` (`decor.odin:632-647`) now sums `len(gm.text)` strictly across surviving formats and checks `.Overflow` on both row count `n` and byte count `total`. `store_map_through_edit` (`decor.odin:497-501`) frees and nils `e.blob` when `w == 0` (verified alias-safe because `document.edit_map_pos` only reads `len(e.insert)` by value and never dereferences the pointer). Tested in `test_resolve_blob_excludes_dropped_formats` and `test_oom_resolve_after_drop_needs_no_dead_bytes` (`round2_test.odin:38-100`). |
| 3 | Medium | `check_store` used `assert` instead of `ensure` | **Resolved.** `check_store` (`decor.odin:114`) now uses `ensure(s.ready, ...)`, staying active under `-disable-assert` and matching `Palette` and `Decor_Index`. |
| 4 | Low | Exported `DEFAULT_TOKENS` was mutable | **Resolved.** Marked `@(rodata)` (`palette.odin:250`). |
| 5 | Low | Linear backward scan over stale points past EOF in `index_query_points` | **Resolved.** Replaced with `points_upper_bound` binary search (`index.odin:339-350, 380`). Verified `[a, b)` covers `pos < doc_len` and `[ea, eb)` covers `pos == doc_len` with strict disjointness and `O(log N)` skipping of stale tail points. Tested in `test_points_eof_flag_and_stale_tail` (`round2_test.odin:103-136`). |
| 6 | Low | Targeted test coverage gaps (`min_width = 0`, Rust OKLab midpoint fixture, `include_eof = false`, table-growth OOM sweep) | **Resolved.** `round2_test.odin` adds 8 focused tests covering all items (including growth past initial capacity 4 with rollback+retry for both marks and formats, and `index_prepare` OOM at each of the 6 allocations). Existing 44 tests in `{decor,palette,independent}_test.odin` remain untouched. |
| 7 | Low | Minor defensive hygiene (`index_prepare` early-out on OOM, `index_row_boundaries` EOF clip, vacated tail-slot zeroing) | **Resolved.** `index_prepare` (`index.odin:166-201`) stops allocating after the first OOM; `index_row_boundaries` (`index.odin:551-564`) clips `hi_c := min(hi, idx.doc_len)` (tested in `test_row_boundaries_clip_to_doc`); vacated tail slots are zeroed in `store_clear_marks`, `store_clear_line_formats`, and `palette_remove_token`. |
| 8 | Low | Stale docs and invalid `odin check ... -out:` command | **Mostly resolved (minor non-blocking doc nits remain).** `tests.md:19` uses the verified `odin build odin/decor/replay -vet -vet-packages:main -out:.raven/decor-replay-bin`. See non-blocking doc notes below. |

---

## Parity, invariants, proofs, ownership & scope summary

- **Scope & preservation:** Round 2 modified only files under `odin/decor` (`decor.odin`, `palette.odin`, `index.odin`, `implementation.md`, `tests.md`, plus new `round2_test.odin`). `mise.toml` was not touched, and existing tests (`decor_test.odin`, `palette_test.odin`, `independent_test.odin`, `helpers_test.odin`), `proofs/Decor.lean`, `decor.qnt`, and `replay/main.odin` were preserved intact.
- **Functional parity:** Full API parity with baseline `decor.rs` and `palette.rs` at `6937479`, including `mark_map_through`, hex parsing, WCAG luminance/contrast, OKLab, 30 token defaults + arbitrary overrides, deterministic ascending owner-byte ordering, edit mapping, line-format resolution, precedence resolvers, `combine_opacity`, and `Decor_Index` viewport queries. Production files import only `../document` and Odin `base:`/`core:` packages.
- **Proof & model correspondence:** `proofs/Decor.lean` (174 declarations, 95 theorems, standard axioms only, 0 `sorry`) matches `document.edit_map_pos`, `mark_map_through`, anchor drop/map rules, all three required-default precedence chains, and fixed-point opacity bounds. `decor.qnt` + `replay/main.odin` validate every state field, `pre_*` witness, and active negative control (rejecting wrong bias and reversed owner order) across 100/100 traces × 60 steps with `leaks=0 bad_frees=0`.
- **Ownership, aliasing & OOM safety:** Staging in `store_set_*`, `store_clone`, `palette_clone`, `palette_set_token`, and `index_prepare` preserves old state and borrows across OOM and supports inputs aliasing current keys, slices, and marker strings. `store_map_through_edit` preflights all mappings before in-place compaction and releases empty format blobs without risking use-after-free.

---

## Residual limitations & non-blocking notes

1. **Replay `-vet` scope under pinned Raven:** `vendor/raven/quint-odin` currently has 4 pre-existing `-vet` findings (tracked as an upstream fix separately). Replay verification therefore uses `-vet -vet-packages:main`, which vets `odin/decor/replay/main.odin` cleanly with 0 findings while excluding the pinned vendor package.
2. **Query scratch OOM sweep:** OOM sweeps explicitly test store growth/replacement, resolution, palette, and every allocation in `index_prepare`, but do not explicitly inject OOM into caller query scratch `out` growth inside `index_query_*` / `index_row_boundaries` (code inspection confirms every query calls `reserve(out, ...)` before `clear(out)` and returns `.Out_Of_Memory` without mutating `out`).
3. **Partial drop blob retention:** When `store_map_through_edit` drops *some* (but not all) line formats for an owner, `Owner_Formats.blob` stays at its original size until that owner is replaced, cleared, destroyed, or loses its last format; `store_resolve_line_formats` allocates only the exact surviving marker bytes.
4. **Proof scope boundary:** `proofs/Decor.lean` models unbounded `Nat` byte counts and fixed-point opacity; native `uint` overflow, UTF-8 scalar boundaries, `f32` arithmetic, owner ordering, allocator safety, and the viewport index are covered by the 52 Odin unit tests and the 100-trace Quint ITF replay rather than Lean theorems.
5. **Minor doc nits (non-blocking):** `odin/decor/implementation.md:97` lists `odin build odin/decor/replay -vet-packages:main -out:.raven/decor-replay-bin` without `-vet` (unlike `tests.md:19`, which correctly has `-vet -vet-packages:main` — in Odin, `-vet-packages:` only scopes `-vet` and does not enable vetting on its own). Both `implementation.md` and `tests.md` also retain "NOT RUN" notes from the earlier shell-refused steps; this `review.md` records the authoritative Round 2 verification results and logs.
