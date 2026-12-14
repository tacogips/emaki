# Review: `odin/metalview` (Native Multiline Editor Viewport — Final Verification)

- **Targets reviewed:** `odin/metalview/{display,rows,cache,view,frame,input}.odin`, `odin/metalview/{harness,display,rows,view,gpu,regression,gpu_offset}_test.odin`, `odin/metalview/proofs/Verified.lean`, `odin/metalview/{design,implementation,tests}.md`, `mise.toml` (`test:metalview`)
- **References audited against:** `.raven/emaki-baseline/crates/emaki-gpui/src/kit/{code_editor,text_element,text_cache}.rs`, `vendor/gekko/{ui,bridge,metal,text}/*.odin`, `odin/{editor,heightmap,document}/*.odin`
- **Toolchain, device & pin verified:**
  - `odin dev-2026-12-nightly:709b1cf`
  - `Lean 4.36.0` via `.raven/raven`
  - GPU: `Apple M4` (`Metal 4`) — real offscreen Metal readback executed at 1x and 2x
  - `vendor/gekko` pinned at `1aec62e6dd0bd95700ab3f0faa18fe5d4097d5c9` (`1aec62e`, clean working tree; `text.encode_composite` with full prevalidation)
  - Other packages intentionally not run as a review gate (native host is in a separate workflow)
- **Verdict:** **APPROVE** — All prior blocking, medium, and low review findings are resolved and independently verified against `vendor/gekko` `1aec62e`. `odin check -vet`, all **41/41** tests (including 6 real Metal GPU offscreen/validation tests at 1x and 2x and a single-threaded `0B`-leak memory audit across 19,494+ allocations), `.raven/raven lean prove odin/metalview/proofs/Verified.lean`, and `mise run test:metalview` all pass with exit status `0`. No blocking or medium issues remain; only minor non-blocking documentation/polish notes are listed below.

---

## Independent verification results

All commands were executed independently in the foreground from `/Users/taco/gits/tacogips/emaki` with binaries and complete logs under `.raven`.

| Check | Command | Exit | Result & Complete Log |
| --- | --- | --- | --- |
| Static check (`-vet`) | `odin check odin/metalview -no-entry-point -vet` | `0` | **PASS** — zero warnings or errors. Log: `.raven/metalview-review3-odin-check.log` |
| Package + GPU tests (`-vet`) | `odin test odin/metalview -vet -out:.raven/metalview-tests` | `0` | **PASS** — `Finished 41 tests in 137.999ms. All tests were successful.` on real Apple M4 Metal device. Log: `.raven/metalview-review3-odin-test.log` |
| Single-threaded leak audit (`-vet`) | `odin test odin/metalview -vet -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/metalview-tests-mem` | `0` | **PASS** — `41/41` tests reported `< 0B / ...>` (`#Free == #Alloc`, including `(19494/19494)` in `test_allocation_failures_roll_back_cleanly` and `(12500/12500)` in `test_residency_is_bounded_over_large_document`). Log: `.raven/metalview-review3-odin-test-mem.log` |
| Lean formal proof | `.raven/raven lean prove odin/metalview/proofs/Verified.lean` | `0` | **PASS** — `axiom audit ok: odin/metalview/proofs/Verified.lean (51 declarations, 29 theorems, only propext/Classical.choice/Quot.sound)`. Log: `.raven/metalview-review3-lean.log` |
| Package mise gate | `mise run test:metalview` | `0` | **PASS** — `build:port-raven`, `odin test odin/metalview -vet` (41/41 passed), and `raven lean prove` all succeeded. Log: `.raven/metalview-review3-mise-metalview.log` |

---

## Verification of prior review findings

| Prior # | Issue | Status | Verification details |
| --- | --- | --- | --- |
| **1 (High)** | Syntax error in `gpu_offset_test.odin:69` | **Resolved** | Parenthesized `([4]int{255, 255, 255, 255})` at `gpu_offset_test.odin:69`; compiles cleanly with `-vet` and passes real Metal readback at 1x and 2x. |
| **2 (High)** | Failing `len(v.draws) == len(v.rows)` assertion in `regression_test.odin:46` | **Resolved** | `regression_test.odin:48-58` now filters `v.rows` by vertical overlap with `v.gutter`, asserting each emitted draw uses `&row.label.sprite` and `len(v.draws) == visible` (`visible > 0`). |
| **3 (High)** | Missing passing verification evidence | **Resolved** | `tests.md` reflects 41 passing tests on Apple M4; all 5 independent foreground checks passed with exit `0` and complete logs under `.raven`. |
| **4 (Medium)** | `frame_complete` decremented `v.outstanding` on zero `Frame_Token{}` | **Resolved** | `frame.odin:488` guards `if tok.serial == 0 || tok.serial > v.frame_serial {return}` before touching `v.outstanding`, `v.present_dirty`, or `invalidate`. Verified by `test_zero_token_and_rollback_context` (`regression_test.odin:246-247`) and `test_encode_validation_and_frame_tokens` (`gpu_test.odin:531-534`, confirming `pending_frames(v)` stays at `max_pending` and next `encode` returns `.Too_Many_Pending`). |
| **5 (Medium)** | Tab-heavy rows could exceed `max_stop_bytes` after `text.line_init` | **Resolved** | `cache.odin:324-328` re-checks exact `usage_fits` on `entry_usage(e)` after `text.line_init` (returning `.Over_Budget` with clean rollback via `v.fresh`). Verified by the new 41st test `test_tab_expansion_respects_stop_budget` (`regression_test.odin:294-306`), which proves `"\t\t"` fails with `.Over_Budget` at `3 * size_of(text.Stop)` (leaving `v.usage.stops == 0` and `0B` leaked) and succeeds at `9 * size_of(text.Stop)`. |
| **6 (Low)** | `usable(v)` consistency, `v.last_text` preservation, ink-contrast check | **Resolved** | `geometry_fresh` (`frame.odin:372`), `needs_redraw` (`frame.odin:379`), and `set_font` (`view.odin:439`) all use `usable(v)`; `input.odin:134,187` copy `v.ctx.text_err` into `v.last_text` before `reset_ctx_error`; `gpu_offset_test.odin:60` checks `abs(px(img, x, y)[0] - gutter[0]) > 10`. |

---

## Review matrix

| Dimension | Status | Summary |
| --- | --- | --- |
| **Build & `-vet`** | **Pass** | `odin check -no-entry-point -vet` and `odin test -vet` pass with zero warnings/errors. |
| **Vendor pin (`1aec62e`) & `text.encode_composite`** | **Pass** | `vendor/gekko` is clean at `1aec62e`. `frame.odin:407-477` validates target, format, usage, attachment 0, pixel extent, scale, pending bound, and scene projection, then calls `text.encode_composite` once per frame. `vendor/gekko/text/composite.odin:32-131` and `preflight_draws` (`painter.odin:473-534`) prevalidate all attachments, dimensions, clear color, and every sprite/draw before mutating the descriptor or opening the single Metal render pass (ordered quads then CoreText sprites). Error mapping to `.Stale_Target`, `.Target_Mismatch`, `.Text`, `.Encode` is accurate and invalidates on error. |
| **Rust parity & `design.md` contract** | **Pass** | `Display_Map` matches `ExpandedTabs` (4-column tab stops, UTF-8 byte boundary flooring) with explicit zero-width CRLF omission (earliest source boundary at coincident end) and U+FFFD replacement for other single-line hard breaks. Geometry uses `heightmap.visible_range` and `line_top` (no index×height math), offset bounds, separate gutter/content clips, right-aligned 1-based gutter labels with 5pt inset, Shift-extend anchor preservation, revision-change capture cancellation, GPUI wheel sign/line conversion, font changes without edits, and single-source-of-truth `text.Line` for measure/hit/raster. |
| **Formal contract (`Verified.lean`)** | **Pass** | `odin/metalview/proofs/Verified.lean` is intact and independently verified (`51 declarations, 29 theorems`, standard Lean axioms only). `rows.odin` mirrors `Win`, `mk`, `Win.count`, `lookup`, `reuse_iff`, and `hit_offset` one-for-one, with `window_from_range` guarding `F <= T <= N` before subtraction/indexing and exhaustive small-window + heightmap oracle tests in `rows_test.odin`. |
| **Tests & real Metal GPU readback** | **Pass** | All 41 tests pass on Apple M4, exercising offscreen BGRA8Unorm readback at 1x and 2x (CPU raster ink match, clear/surface/gutter/LF-selection/caret pixels, clip sentinels, partial rows, scroll band identity, drag selection, edit + undo pixel equality, 1x↔2x scale switch equality, offset bounds + gutter label ink, target/token/pending validation) plus cache reuse, budget enforcement, callback abort, and allocation failure rollback. |
| **Memory ownership & Metal safety** | **Pass** | Single-threaded memory audit confirms `0B` leaked across all 41 tests (`#Free == #Alloc`, including `19494/19494` across the allocation-failure sweep). Transaction rollback destroys only `v.fresh` entries and staged `next_sprite` replacements without disturbing committed rows/sprites; `v.draws` is cleared before eviction; `destroy` cancels capture and drains the Metal command queue (`commit` + `waitUntilCompleted`) before releasing sprites and the `text.Painter`. |

---

## Non-blocking observations (Low / informational)

These do not block approval and require no code changes for this gate:

1. **Stale/duplicated sections in `odin/metalview/implementation.md`:**
   - `implementation.md:56-77` duplicates the `Review findings 3–10` and `Contract choices to review` sections under a `Corrective pass (review findings 1–7)` heading, and `implementation.md:82-106` still reports verification as `UNCHECKED` / `Not compiled or run` and notes `mise.toml` lacks a `metalview` task. `tests.md` is already up to date.
2. **Unused diagnostic field `View.last_encode` (`view.odin:236`):**
   - `View.last_encode` is no longer written after migrating `encode` from `metal.encode_quads` to `text.encode_composite` (only formatted as `""` in `gpu_test.odin:85`).
3. **Diagnostic propagation on `prepare` callback error (`frame.odin:262-264`):**
   - `frame.odin:262-264` returns `bctx.err` without copying `bctx.text_err` into `v.last_text` before `rollback_stage` clears `v.build_ctx` (whereas `input.odin:134,187` copy `v.ctx.text_err` to `v.last_text`).
4. **Collapsed-caret coverage in `test_gutter_only_pane_prepares_with_caret_selection_scroll` (`regression_test.odin:36-65`):**
   - Because `select_all(v)` keeps `lo < hi` across both `prepare` calls in that test, `caret_rect` (which requires `lo == hi && a.caret_visible`) is not separately triggered on `c.width == 0`. Auditing `odin/editor/scene.odin:232-268` confirms `caret_rect` delegates to `clip_rect` and safely skips zero-width intersections, so production behavior is sound.
