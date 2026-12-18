# Review: incremental syntax color in the Emaki window

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

**Verdict: Approved (Round 2 re-review).**

With Gekko `e84ece1` pinned (`vendor/gekko/text/styled.odin` providing `text.Color_Run` and `text.rasterize_styled`), all six Round 1 findings — including both High-severity cache reuse bugs, all three missing Lean proof obligations, host frame retirement on timer failure, test defects/matrix gaps, and defensive synchronization hardening — have been independently verified against the sources and executed in the foreground. Every unit test suite, real Metal GPU readback test, tracking-allocator ownership check, Lean proof + axiom audit, and optimized `odin/mac` build passed with exit status `0`. No code, `mise.toml`, or dependency files were modified in this review.

---

## Independent verification executed (Round 2)

All commands were run in the foreground from `.` to terminal exit with complete stdout/stderr logs written under `.raven/`:

| Command | Exit | Log | Result |
| --- | --- | --- | --- |
| `mise exec -- odin test odin/editor -vet -out:.raven/editor-test` | `0` | `./.raven/syntax-r2-editor.log` | **PASS** — 55/55 tests passed (+2 new Round 2 transition tests), memory tracking clean. |
| `mise exec -- .raven/raven lean prove odin/metalview/proofs/Syntax.lean` | `0` | `./.raven/syntax-r2-lean.log` | **PASS** — `axiom audit ok: odin/metalview/proofs/Syntax.lean (214 declarations, 95 theorems, only propext/Classical.choice/Quot.sound)` (up from 129 declarations / 51 theorems). |
| `mise exec -- odin test odin/metalview -vet -out:.raven/metalview-tests` | `0` | `./.raven/syntax-r2-metalview.log` | **PASS** — 69/69 tests passed (+13 new Round 2 tests in `syntax_regress_test.odin`, including all 3 real Metal offscreen readback tests at 1×, 2×, and 1.25×/1.5×), memory tracking clean. |
| `mise exec -- odin test odin/mac/sync -vet -out:.raven/mac-sync-tests` | `0` | `./.raven/syntax-r2-sync.log` | **PASS** — 24/24 tests passed, memory tracking clean. |
| `mise exec -- odin test odin/mac -vet -out:.raven/mac-tests` | `0` | `./.raven/syntax-r2-mac.log` | **PASS** — 27/27 tests passed (+2 new Round 2 tests in `odin/mac/refine_test.odin`), memory tracking clean. |
| `mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki` | `0` | `./.raven/syntax-r2-build.log` | **PASS** — release binary built cleanly with `-vet -o:speed`. |

*Note:* The 10-step native GUI smoke test was **not** launched in this turn (per the no-GUI-launch rule) and remains for the coordinator along with `mise.toml` integration (`Syntax.lean` in `test:metalview`) and full `mise run test`.

---

## Round 1 findings — verification of resolution

| # | Severity | Round 1 Finding | Round 2 Verification | Status |
| --- | --- | --- | --- | --- |
| 1 | High | `reuse_stored` ignored `v.style.text`, leaving stale runs after `set_style`. | `Syntax_Commit` (`odin/metalview/syntax.odin:59-67`) stores `base: [4]f32`; `prepare` (`odin/metalview/frame.odin:227, 377`) requires `syn.commit.base == v.style.text` and commits `v.style.text`. Unrelated style edits (gutter, selection, caret) still reuse stored runs. Regression `test_syntax_set_style_base_ink_recolors_stored_runs` (`syntax_regress_test.odin:48-78`) verifies black -> keyword color -> black against the uncached oracle. | **Resolved** |
| 2 | High | `reuse_stored` could mix stale approximate runs with a freshly fetched exact batch and miscount `reused_frames`. | `prepare` (`odin/metalview/frame.odin:229-244, 269-285`) performs an all-or-nothing pre-pass over every row in `win`, verifying residency and `entry_reusable(v, v.rows[j], r, with_label)` before enabling `reuse_stored` or incrementing `reused_frames`. If any row fails, every row in `win` is mapped from one fresh `syntax_fetch` batch with `next_refine = batch.approximate`. Regression `test_syntax_mixed_reuse_never_publishes_stale_approximate_rows` (`syntax_regress_test.odin:87-129`) reproduces the exact Round 1 trigger trace and passes. | **Resolved** |
| 3 | Medium | `odin/metalview/proofs/Syntax.lean` omitted 3 design proof obligations. | Added and proved: (1) slice emission under incoming column and row context (`colAt`, `emit_drop`, `emit_take`, `slice_emit`, `slice_width` at `Syntax.lean:204-265`), (2) zero emission only at final CR with `hasLf` (`zero_only_final_cr` at `Syntax.lean:271-288`) and earliest-tie inverse lookup matching `display.odin:186-195` (`invFirst`, `inv_build_earliest`, plus 3 `decide` checks for the design example at `Syntax.lean:294-350`), and (3) sorted/disjoint/in-bounds mapped token lists and coverage preservation under empty removal (`TokSorted`, `mapTok`, `dropEmpty`, `coverage`, `tok_sorted_map`, `tok_sorted_dropEmpty`, `mem_dropEmpty`, `coverage_dropEmpty`, `fwd_at_boundary`, `mapped_tokens_wf` at `Syntax.lean:356-455`). Passes `.raven/raven lean prove` with 95 theorems and standard axioms only. | **Resolved** |
| 4 | Medium | `host_draw` returned `false` after slot/handler registration if `retain_damage` failed. | `host_draw` (`odin/mac/frames.odin:295`) delegates to `schedule_refinement` (`frames.odin:303-308`), which calls `retain(h)` when `pending` and always returns `true` so the already-encoded, slot-registered command buffer commits cleanly while any timer failure remains latched via `fail(h, ...)` inside `retain_damage`. Unit-tested in `odin/mac/refine_test.odin:29-49`. | **Resolved** |
| 5 | Medium | Test defects in 5 places and acceptance-matrix gaps. | All 5 Round 1 test bugs fixed in place (`syntax_test.odin:351-368, 421-433, 541-579, 591-645`, `transition_test.odin:92-95`). Added 17 new tests covering allocation/overflow transition preservation, all-language incremental differential (JSON/Markdown/TypeScript/Rust), removed-opener reconvergence & hit+miss work bound, run-key `Over_Budget` preflight, scene failure rollback after styled staging, identical-runs-different-storage reuse, selection/scale no-fetch reuse, many-tokens single body draw, plaintext geometry parity, and two new real Metal readback tests (selection/clip/gutter at 1× and 1.25×/1.5×; approximate -> completion -> exact convergence -> plaintext reload). | **Resolved** |
| 6 | Low | `syntax_sync` signed subtraction overflow guard and `syntax_row_runs` error mapping. | `syntax_sync` (`odin/metalview/syntax.odin:292-301`) guards signed subtraction with `!(d < 0 && nl > max(int) + d) && d <= span` (checked for `d == min(int)` and `d > span`, degrading safely to one reset) and is covered by `test_syntax_sync_rejects_corrupt_descriptors` (`syntax_regress_test.odin:498-524`). `syntax_row_runs` (`syntax.odin:350-355`) records `.Out_Of_Memory` on `.Allocation` and `.Invalid_Utf8` only on `.Bad_Token`. | **Resolved** |

---

## Verified invariants, proof correspondence & ownership summary

| Area | Status | Evidence |
| --- | --- | --- |
| **Invariant 1 (`odin/editor/editor.odin`)** | **Verified & Passing** | `Transition` computed from old + staged docs with checked arithmetic before history mutation, published atomically on commit, reset on `engine_set_doc`/undo/redo, copied in `engine_clone`, preserved on rejection, OOM, and `max(u64)` overflow. 55/55 editor tests pass. |
| **Invariant 2 (Sync & binding)** | **Verified & Passing** | `syntax_stage`/`syntax_install`/`syntax_discard`, `syntax_bind`, and `load_path` preserve language/document pairing on failure and install allocation-free on success. `syntax_sync` applies `invalidate_from` at most once per certified immediate-successor edit (never twice after a failed prepare), degrades gaps/resets/corrupt descriptors to one `reset`, and advances `synced` immediately. |
| **Invariant 3 (Bounded work & reuse)** | **Verified & Passing** | At most one `tokens_for_lines` call per `prepare` with contract defaults (`K=32, B=2000, cap=4096`) and deferred `batch_destroy`. `reuse_stored` is all-or-nothing across `win` and validates `revision`, `config_gen`, `win`, `font_gen`, `size`, `base` (`v.style.text`), `!refine || hold`, and `entry_reusable` for every row. Per-request `lines_tokenized + cache_hits <= B + window_count` verified. |
| **Invariant 4 (Convergence & idle)** | **Verified & Passing** | `refinement_pending` and `needs_redraw` publish `syn.refine` independently of `present_dirty` and `geometry_fresh`; GPU `frame_complete` never clears `syn.refine`; `suspend` clears refinement, hold, and commit; `schedule_refinement` in `host_draw` requests one coalesced follow-up via `retain_damage` without abandoning encoded buffers on failure, and `host_tick` invalidates the timer once drained. |
| **Invariant 5 (Display coords & proof)** | **Verified & Passing** | `syntax_map_tokens` validates order, bounds, and scalar boundaries before tag lookup, maps through `Display_Map`, drops empty/default/unknown spans, and merges touching equal colors. Palette matches all 18 `hl.TAG_*` constants and design hex values. `Syntax.lean` matches `display.odin` (`step`/`emit`/`build`/`fwd`/`invFirst`) and proves all `design.md:57` obligations (95 theorems, standard axioms only). Plaintext geometry parity verified across tabs, CRLF, combining marks, CJK, emoji, and blank rows. |
| **Invariant 6 & 7 (Raster key, ownership & Metal)** | **Verified & Passing** | `Raster_Key` compares `styled` and run contents by value; empty runs keep the `text.rasterize` plaintext fast path; `entry_stage_raster` preflights checked run bytes under `max_display_bytes`, clones only on miss, and frees on failure; `entry_promote`, `rollback_stage`, and `entry_destroy` balance all owned run slices with zero tracking-allocator leaks or bad frees across OOM sweeps, budget rejection, and scene-failure rollbacks. One body sprite and at most one body draw per visible row with ink; real Metal readbacks pass within 2 byte values at 1×, 2×, and 1.25×/1.5×. |
| **Scope & host integration (`odin/mac`)** | **Verified & Passing** | `host_init` binds `h.path` after `.View` registration; scratch/smoke keep empty path (plaintext, zero lexer allocation); `ensure_prepared` holds syntax progress on the focus retry; no per-token draws, no full-doc render scans, no dependency duplication, and no `mise.toml`/`vendor` edits by the syntax changes. |

---

## Non-blocking observations (no action required to approve)

1. **Test polish (minor):**
   * `odin/metalview/syntax_regress_test.odin:587-588` and `odin/metalview/syntax_test.odin:627-628` guard witness `prepare`/`render` calls with `if` rather than `testing.expect_value`; `render` asserts internally and all runs passed, so this is cosmetic.
   * `odin/metalview/syntax_regress_test.odin:592` checks clipped readback within `0 ..< ypx`; adding a check on `ypx ..< p.pixels.y` would also assert untouched background outside the viewport clip.
   * `odin/metalview/syntax_regress_test.odin:181-183` labels a 1-line shift "aligned" (with `K = 32`, `d = +1` is unaligned; `K`-aligned shifts are already covered in `odin/highlight`).
   * `odin/editor/transition_test.odin:202-204` checks `!ok` and preserved `Transition` on `engine_undo` at `max(u64)` without also asserting `err == .Overflow`.
2. **Handoff doc sync:** `implementation.md` and `tests.md` retain the shell-gated "written, not run" notes from earlier turns; the verified Round 2 results and complete log paths are recorded in the table above.
3. **Coordinator follow-ups (expected by design):** Add `.raven/raven lean prove odin/metalview/proofs/Syntax.lean` to `mise.toml`, run the 10-step native GUI smoke test, and run the full `mise run test` suite.
