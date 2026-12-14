# Review Round 2: `odin/charts`

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`crates/emaki-core/src/charts/{mod,scale,arc,tooltip}.rs` and `proofs/Emaki/Charts.lean`)
- **Round 1 record:** `odin/charts/review.md` (**APPROVE**, preserved unchanged)
- **Round 2 targets reviewed:** `odin/charts/scale.odin`, `odin/charts/charts_test.odin`, `odin/charts/proofs/Charts.lean`, `odin/charts/design.md`, `odin/charts/implementation.md`, `odin/charts/tests.md` (plus unchanged `charts.odin`, `arc.odin`, `tooltip.odin`, `charts_independent_test.odin`)
- **Verdict:** **APPROVE** — All three Low findings from `odin/charts/review.md` are cleanly closed and independently verified in the foreground. `mise run test:charts` passes end-to-end with exit `0`: the pinned Rust parity oracle matches bit-for-bit on `8,192` compact values and `1,024` charts in both `-o:none -vet` and `-o:speed -vet`; `.raven/raven lean prove odin/charts/proofs/Charts.lean` passes with clean axiom audit including all 23 new closed `example ... := rfl` witnesses in section 4; and all `50/50` Odin tests (`22` in `charts_test.odin` + `28` in `charts_independent_test.odin`) pass with `0` leaks, `0` bad frees, and `0` `-vet` warnings in default, `-o:speed`, and `-disable-assert` builds. Rust-equivalent arithmetic, public API signatures, and the Darwin `__sincosf_stret` ABI are preserved unchanged.

---

## Independent verification results (foreground)

All commands were executed independently in the foreground from the repository root with complete logs saved under `.raven/`. No production code, tests, Lean proofs, `review.md`, `mise.toml`, or files outside `odin/charts/review-r2.md` were edited in this review step.

| Check | Command | Exit | Result & Complete Log |
| --- | --- | --- | --- |
| Full charts suite (`parity:charts`, `build:port-raven`, Lean/Raven, Odin `-vet`, Odin `-o:speed -vet`) | `mise run test:charts` | `0` | `parity:charts`: matched Rust `6937479` for `8192` compact values and `1024` charts in both `-o:none` and `-o:speed` (24.10s); Raven: `axiom audit ok: odin/charts/proofs/Charts.lean (242 declarations, 87 theorems, only propext/Classical.choice/Quot.sound)`; Odin `-vet`: **50/50 passed** in 275.727ms (0 leaks/bad frees); Odin `-o:speed -vet`: **50/50 passed** in 33.896ms (0 leaks/bad frees). Complete log: `.raven/charts-review-r2-test.log` |
| Odin standalone check (`-vet`) | `mise exec -- odin check odin/charts -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/charts-review-r2-check.log`) |
| Odin tests (`-disable-assert`, memory checks) | `mise exec -- odin test odin/charts -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -disable-assert -out:.raven/charts-review-r2-noassert` | `0` | **50/50 passed** in 266.216ms, 0 leaks, 0 bad frees (`.raven/charts-review-r2-noassert.log`) |
| Lean direct typecheck (`4.36.0`) | `mise exec -- lean odin/charts/proofs/Charts.lean` | `0` | Clean, 0 warnings/errors (`.raven/charts-review-r2-lean-direct.log`) |
| Speed oracle binary build, FMA & ABI check | `mise exec -- odin build tests/charts_oracle -vet -o:speed -out:.raven/charts-review-r2-oracle-speed` | `0` | Clean build (`.raven/charts-review-r2-oracle-build.log`); `objdump -d` confirms `0` FMA instructions (`fmadd`/`fmsub`/`fnmadd`/`fnmsub`/`fmla`/`fmls`/`fnmla`/`fnmls`); `nm -u` confirms `___sincosf_stret` Darwin ABI intact |

Speed measurements recorded by `test_speed_layout_labels_hits_and_tooltips` in `.raven/charts-review-r2-test.log` (`-o:speed`):
- `layout 100x(2000 buckets x 8 series)=10.86ms (sizes: cols=2000 segs=16000)`, `10000 last-slot hits=17.792ms`, `labels 100x2000=1.26ms (kept 200000)`, `tooltip 100x10000 rows=3.423ms (sink 21200.0 18004496.0)`.

---

## Disposition of Round 1 Low findings

| # | Round 1 finding | Verification in Round 2 | Status |
| --- | --- | --- | --- |
| 1 | Missing Lean-link comment on `compute_x_axis_labels` and no in-file Lean witness checks | `scale.odin:415-418` adds the doc comment linking `compute_x_axis_labels` to `selectVisibleLabels` / `placeOne` / `canPlace` and its three theorems. `proofs/Charts.lean:392-447` adds section 4 (`defaultStops` plus 23 closed `example ... := rfl` witnesses covering thresholds, running-max stop normalization, `effectiveHealth`, all five `placeTooltip` cases, and wide/narrow/gap-equality/gap-minus-one/skipped-index `selectVisibleLabels` cases); all pass both direct `lean` and Raven's axiom audit (`242` declarations, `87` theorems, standard axioms only). `charts_test.odin:198-228` adds `test_x_axis_labels_gap_boundary_matches_lean_witnesses` mirroring the halved-coordinate label boundary and skipped-index witnesses. | **Closed** |
| 2 | Zero/uninitialized allocator silently fell back to `context.allocator`, and unguarded `segment_total` increment | `scale.odin:105-109` checks `(^runtime.Raw_Dynamic_Array)(arr).allocator.procedure == nil` before `reserve` in `prepare`, clearing the array and returning `.Allocation_Failed` without touching `context.allocator`, while no-growth calls (such as empty label input) continue to return `.Ok`. `scale.odin:284-288` checks `segment_total == max(int)` before incrementing in `compute_stacked_bar_layout`, clearing layout views and returning `.Overflow`. Both contracts are documented in `scale.odin:58-60, 95-98` and `design.md:148-153`. | **Closed** |
| 3 | Minor test-case gaps (`sanitize_fraction`, `prepare` `.Overflow`) and stale status/test-count notes | `charts_test.odin:189-193` adds `NEG_ZERO_F32` (`+0.0` bits) and `1.0 ± 1 ULP` (`0x3f7fffff` preserved, `0x3f800001` clamped to `0x3f800000`) assertions for `sanitize_fraction`. `charts_test.odin:230-281` adds `test_prepare_overflow_and_missing_allocator_guards` covering `prepare` `.Overflow` (`max(int)`, `max(int)/size_of(f64)+1`, `-1`) with post-failure recovery, plus zero-value and nil-allocator `Storage` rejection across `nice_y_ticks`, `compute_x_axis_labels`, and `compute_stacked_bar_layout` with a tracked `context.allocator`. `implementation.md:153-185` and `tests.md:108-133` mark the Round 1 "nothing compiled" sections historical and update the verified test count (`22` in `charts_test.odin` + `28` in `charts_independent_test.odin` = `50` total). | **Closed** |

---

## Preservation & scope checks

- **First review preserved:** `git diff -- odin/charts/review.md` is empty.
- **Rust parity & ABI preserved:** `odin/charts/charts.odin`, `odin/charts/arc.odin`, `odin/charts/tooltip.odin`, and `odin/charts/charts_independent_test.odin` have zero Round 2 diffs. Public signatures, f32/f64 operation ordering, zero-FMA codegen, and Darwin `__sincosf_stret` HFA ABI are intact and verified by `parity:charts` (`8,192` compact values + `1,024` charts).
- **Lean baseline preserved:** Diff against `6937479572a8e8fa83aecd514469fa73a44d409d:proofs/Emaki/Charts.lean` confirms all original definitions, helper lemmas, and all 7 public theorems in lines `1..391` remain unchanged; Round 2 only appends section 4 witnesses (`lines 392..447`).
- **Scope:** Round 2 changes in `odin/charts` are strictly confined to `scale.odin`, `charts_test.odin`, `proofs/Charts.lean`, `design.md`, `implementation.md`, `tests.md`, and this `review-r2.md`. `mise.toml` was not modified.

---

## Actionable findings

### High / Medium / Low (blocking or non-blocking)

None.

### Informational notes (no action required)

1. `odin/charts/implementation.md:183-185` and `odin/charts/tests.md:123-133` still record Round 2 as not yet executed because they were authored during the sandboxed implementer/tester turns; this `review-r2.md` supersedes those pre-run status notes with the passing foreground `mise run test:charts` evidence.
2. In `test_prepare_overflow_and_missing_allocator_guards` (`odin/charts/charts_test.odin:279-280`), asserting `ctx_guard.total_allocation_count == 0` would be slightly more direct than checking `len(ctx_guard.allocation_map) == 0` after `destroy_storage`, though the preceding `Status.Allocation_Failed` assertions already ensure `context.allocator` was never used.
