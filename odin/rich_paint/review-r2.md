# Independent Review (Round 2): `odin/rich_paint`

## Verdict: **Changes Requested**

**0 of 11 findings from [`review.md`](review.md) have been resolved**, and none of the Round 2 requirements (real bounded Metal atlas pages with region sampling and ordered contiguous batching, Raven Lean atlas-bounds proofs, Quint atlas page-lifetime replay, memory-tracked atlas stress/failure tests, or warm/cold throughput & readback fixtures for Neon optimization) have been implemented.

The preceding Round 2 step (`test-attempt-1-exec-172`) reported that `odin` was blocked by shell approval in its environment and made **no changes to the repository** (`git diff --stat odin/rich_paint` is empty; all package files remain at their Round 1 timestamps `05:28–06:05`).

All Round 1 baseline checks were independently re-run in the foreground in this review session and continue to pass cleanly (42/42 Odin tests in default and `-o:speed` with memory tracking and bad-memory failure enabled, 0 leaks, 0 bad frees, Lean proof audit clean, Quint invariant/witness/ITF replay clean). The coordinator's fixes in `odin/rich_paint/independent_test.odin` (`other_frame` at line 306 and cleanup) and the original `odin/rich_paint/review.md` are intact and preserved.

---

## Independent Verification Evidence (Foreground Runs)

All commands were run from the repository root with complete stdout/stderr logs stored under `.raven/`.

| Check | Command | Exit | Log | Summary |
| --- | --- | --- | --- | --- |
| Package check (`-vet`) | `odin check odin/rich_paint -vet -no-entry-point` | `0` | `.raven/rich-paint-r2-check.log` | Clean (no warnings/errors) |
| Lean proofs | `.raven/raven lean prove odin/rich_paint/proofs/Paint.lean` | `0` | `.raven/rich-paint-r2-lean.log` | 181 decls, 88 theorems; only `propext`/`Classical.choice`/`Quot.sound` (unchanged from R1; no atlas theorems yet) |
| Quint typecheck | `.raven/raven quint check odin/rich_paint/paint.qnt` | `0` | `.raven/rich-paint-r2-quint-check.log` | Clean (unchanged from R1; ledger-only) |
| Quint invariant run | `quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | `.raven/rich-paint-r2-quint-run.log` | 1000 traces × 60 steps, no violation |
| Quint witness runs | `quint test odin/rich_paint/paint.qnt --match='.*_run$'` | `0` | `.raven/rich-paint-r2-quint-runs.log` | `lifecycle_run`, `poison_run` both pass (2/2) |
| Replay build (scoped `-vet`) | `odin build odin/rich_paint/replay -vet-packages:main,rich_paint -out:.raven/rich-paint-r2-replay` | `0` | `.raven/rich-paint-r2-replay-build.log` | Clean for `main` and `rich_paint` |
| Quint ITF replay | `RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345` | `0` | `.raven/rich-paint-r2-quint-replay.log` | Replayed 100 traces (`rich_paint`), `leaks=0`, `bad_frees=0` |
| Odin tests (default, tracked) | `odin test odin/rich_paint -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r2-default` | `0` | `.raven/rich-paint-r2-test-default.log` | 42/42 passed in 355.019ms, 0 leaks, 0 bad frees |
| Odin tests (`-o:speed`, tracked) | `odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r2-speed` | `0` | `.raven/rich-paint-r2-test-speed.log` | 42/42 passed in 127.494ms, 0 leaks, 0 bad frees |

Toolchain observed: `odin version dev-2026-12-nightly:709b1cf`, `raven-cli 1`, `quint 0.35.0`.

---

## Round 1 Finding Resolution Audit (11 / 11 Open)

Direct inspection of the current source tree confirms every finding from `review.md` remains open:

| # | Severity | Status | Verified Current Source Evidence |
| --- | --- | --- | --- |
| 1 | High | **Open** | `plan.odin:227-230` (`build_gutter`) still checks only `if row.visual.wrap_index != 0 { continue }` and does not skip `row.block.present`. |
| 2 | High | **Open** | `plan.odin:413-420` (`build_text`) still calls `class_sized` on block rows before skipping `row.block.present`; `validate_meta` (`plan.odin:143-151`) still lacks `c.bytes.from <= c.bytes.to`. |
| 3 | High | **Open** | `cache.odin:27-28,55-56` still truncates `scale.x`/`scale.y` to `f32` (`size_of(Cache_Key) == 40`); `independent_test.odin:283-286` still asserts `f32` aliasing; `encode.odin:48` still fails on `.Stale_Scale`. |
| 4 | High | **Open** | `cache.odin:4-8,248,308`, `painter.odin:37`, `encode.odin:48,63` still upload whole `text.Sprite` textures per glyph/label via `text.upload` and draw via `text.emit_draws`. No bounded Metal atlas pages, no region-sampling pipeline, no page-granular reset/eviction, and no ordered contiguous page batching exist. |
| 5 | Medium | **Open** | `plan.odin:476-481` still returns early without ID/duplicate/containment checks when `provider.draw == nil`; `plan.odin:520-525` still omits `!rect_empty(published)`. |
| 6 | Medium | **Open** | `raster.odin:205-207` still passes `rect` directly to `glyph_box` without `CG.RectIsNull(rect)`; `font_resolve` (`raster.odin:92-108`) still fails with `.Face_Substituted` on default hidden system UI faces (`.SFNS-*`). |
| 7 | Medium | **Open** | `plan.odin:237` still ignores `!finite64(top)` with `continue`; `flush_strip:332` and `build_overlays:446` still mask `NaN` via `min(...)`; `validate_params:196-203` still does not validate `g.size <= 4096` or `len(g.family) <= text.MAX_FAMILY_BYTES` before empty-gutter early return (`plan.odin:219`). |
| 8 | Medium | **Open** | `plan.odin:357-377` (`build_decorations`) still merges strictly on exact `f64(g.origin.x) + f64(g.advance.x)` without handling 1-ULP `f32` rounding splits within contiguous runs. |
| 9 | Medium | **Open** | `cache.odin:121` still computes `p.cache_bytes + need > p.limits.max_cache_bytes` (u64 overflow hazard); `painter.odin:76,116` + `cache.odin:108` still permit `max_cache_entries` up to `1 << 30` while reserving `min(..., 1 << 20)` for `free_ids` and ignoring `append` error; `painter.odin:88` still uses `owner := u64(uintptr(p))` (address-reuse ABA). |
| 10 | Medium | **Open** | `gpu_test.odin` and `independent_test.odin` still contain only the original 42 tests. Missing coverage for `Paint_Meta.classes`, mixed sizes/alignments, strikethrough/underline/marked-text readback, caret shapes/edges/z-order, leading block + gutter, wide gutter labels, patterned cropped media, `begin_frame` invalid descriptor checks, and failure injection. Weak assertions remain at `gpu_test.odin:381` (`mean < 24`), `gpu_test.odin:491` (gutter fill satisfies `ink_in > 0`), and `gpu_test.odin:709-718` (unread readback buffers; sequential commit/wait). |
| 11 | Low | **Open** | `proofs/Paint.lean` has no per-span capacity bound theorem; `cache.odin:58` still hashes `-0.0` separately from `+0.0`; `plan.odin:498-502` remains $O(M^2)$; `implementation.md` and `tests.md` remain stale (still claim nothing has been compiled/run, mention removed CoreText foreign declarations at `implementation.md:128`, and list the failing un-scoped `-vet` replay build command). |

---

## Additional Round 2 Requirements (All Unmet)

Beyond closing Findings 1–11, Round 2 requires the following deliverables, none of which exist yet:

1. **Bounded Metal atlas pages & ordered batching (Finding 4):**
   - Bounded `MTLTexture` atlas pages allocated on the borrowed Gekko `MTLDevice` (no edits to `vendor/` or sibling packages).
   - Package-owned region-sampling sprite pipeline encoded on the parent's active `MTLRenderCommandEncoder`, preserving exact draw order by flushing batches only on atlas page / span transitions (no reordering across A/B/A page boundaries).
   - Page-granular pin tracking, residency, reset/eviction of unpinned pages only, and bounded memory accounting.
   - Public API compatibility preserved for `begin_frame`, `prepare_panel`, `encode_panel`, `submit`, `abort`, `complete`, `Frame_Handle`, `Panel_Handle`, `Token`, and `Media_Provider` (for concurrent `rich_editor` integration).
2. **Atlas verification & proofs:**
   - **Raven Lean (`proofs/Paint.lean`):** Formal proofs that shelf/region allocations stay strictly within page bounds and never overlap (zero `sorry`, zero custom axioms).
   - **Quint + ITF replay (`paint.qnt` + `replay/main.odin`):** Model and real replay covering atlas page lifetimes (allocation, pinning across frames, unpinned page reset/eviction, pinned page preservation).
   - **Memory-tracked tests:** Exercise page reuse, fragmentation, A/B/A batch ordering, multiple outstanding frames pinning pages, and allocation/upload/callback failure paths with `ODIN_TEST_TRACK_MEMORY=true` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` at 1× and 2× Metal readback.
3. **Optimization readiness for Neon:**
   - Expanded `Stats` counters (atlas page allocations/resets/evictions, region hits/misses, batch flushes, warm vs. cold frame metrics).
   - Matched warm/cold throughput and Metal readback fixture for subsequent Neon optimization.

---

## Required Action to Unblock

1. Unblock command execution (`odin`, `.raven/raven`, `quint`) for the implementation/test step so Round 2 changes can be built, proven, replayed, and verified on real Metal hardware.
2. Implement all 11 finding fixes and the Round 2 atlas, Lean proof, Quint replay, test, and warm/cold fixture requirements strictly inside `odin/rich_paint` (preserving `review.md` and the coordinator's fixes in `independent_test.odin`, without touching `vendor/`, sibling packages, or `mise.toml`).
3. Re-submit for independent Round 2 review once real foreground logs under `.raven/` exist for all checks.
