# Review: `odin/pdf_viewport` (Pure PDF Viewport Math Port)

- **Baseline:**
  - Emaki `6937479572a8e8fa83aecd514469fa73a44d409d`: `crates/emaki-pdf-gpui/src/viewport.rs`, `crates/emaki-pdf-gpui/src/reader_view.rs` (`page_lod_width`, `reader_lod_and_quad`), `crates/emaki-core/src/heightmap.rs`
  - Bukko `de61b84` (`../bukko`): `src/ui/pdf_render.rs` (`page_bounds_for`, `prune_last_rendered`, `plan_pages_and_prefetch`, `scroll_y_from_thumb_top`, `scrollbar_hit_test`, tests)
- **Targets reviewed:** `odin/pdf_viewport/{design.md,implementation.md,tests.md,pdf_viewport.odin,pdf_viewport_test.odin,pdf_viewport_differential_test.odin,proofs/Viewport.lean}`; cross-checked against `odin/heightmap/heightmap.odin` and `tests/pdf_viewport_oracle/check.py`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `rustc 1.100.1 (20ddd0171 2026-11-25)`, macOS `arm64` (`Darwin 25.5.0`)
- **Verdict:** **APPROVE** — No High or Medium blocking defects were found. All 10 constants, 3 structs, and 15 procedures in `pdf_viewport.odin` match `design.md` verbatim and reproduce the Rust sources bit-for-bit on `aarch64-apple-darwin`, including `NaN`, `±inf`, signed zeros, subnormals, overflow, and `f32` evaluation order (zero FMA contraction instructions emitted in `-o:speed`). Every verification gate was executed independently in the foreground from the repository root and passed with exit code `0`: Lean proof & axiom audit (`104` declarations, `82` theorems, standard axioms only), `odin check -no-entry-point -vet`, **32/32** Odin tests across `-vet -debug -o:none`, `-vet -o:speed`, and `-vet -o:speed -disable-assert` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (zero allocations during queries, zero leaks, zero bad frees), coordinator Rust oracle parity (`8,192` cases in both `-o:none` and `-o:speed`), and an independent 4-way Rust (`-C opt-level=0`, `-C opt-level=3`) vs Odin (`-debug -o:none`, `-o:speed`) differential across `7,677` cases covering all 15 procedures including Bukko's `page_bounds_for` and `should_prune_last_rendered` over a real `Heightmap` (`0` diffs). Four non-blocking Low follow-up items (two Lean theorem strengthenings vs `design.md`, two test-matrix polish items, and stale "NOT RUN" doc status) are listed below.

---

## Independent verification results

Although `implementation.md` and `tests.md` reported the package as uncompiled/unrun because earlier workflow steps could not invoke shell commands, every check below was executed independently in the foreground from the repository root with complete logs retained under `.raven/`. No source files, tests, proofs, or `mise.toml` were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/pdf_viewport/proofs/Viewport.lean` | `0` | `axiom audit ok: odin/pdf_viewport/proofs/Viewport.lean (104 declarations, 82 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/pdf-viewport-lean.log`) |
| Odin check (`-vet`) | `mise exec -- odin check odin/pdf_viewport -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/pdf-viewport-review-check-vet.log`) |
| Odin tests (`-vet -debug -o:none`) | `mise exec -- odin test odin/pdf_viewport -vet -debug -o:none -out:.raven/pdf-viewport-debug` | `0` | **32/32 passed** in `130.415ms`, 0 leaks/bad frees (`.raven/pdf-viewport-debug.log`) |
| Odin tests (`-vet -o:speed`) | `mise exec -- odin test odin/pdf_viewport -vet -o:speed -out:.raven/pdf-viewport-speed` | `0` | **32/32 passed** in `5.663ms`, 0 leaks/bad frees (`.raven/pdf-viewport-speed.log`) |
| Odin tests (`-vet -debug -o:none`, strict mem) | `mise exec -- odin test odin/pdf_viewport -vet -debug -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-viewport-debug-mem` | `0` | **32/32 passed** in `181.411ms`, 0 leaks/bad frees (`.raven/pdf-viewport-debug-mem.log`) |
| Odin tests (`-vet -o:speed`, strict mem) | `mise exec -- odin test odin/pdf_viewport -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-viewport-speed-mem` | `0` | **32/32 passed** in `12.641ms`, 0 leaks/bad frees (`.raven/pdf-viewport-speed-mem.log`) |
| Odin tests (`-vet -o:speed -disable-assert`, strict mem) | `mise exec -- odin test odin/pdf_viewport -vet -o:speed -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-viewport-speed-noassert` | `0` | **32/32 passed** in `6.695ms`, 0 leaks/bad frees (`.raven/pdf-viewport-review-noassert.log`) |
| Coordinator Rust oracle parity | `mise exec -- python -B tests/pdf_viewport_oracle/check.py` | `0` | `Matched 8192 Rust viewport, prefetch, DPI, keyboard and scrollbar cases` in both `-o:none` and `-o:speed` (`.raven/pdf-viewport-review-oracle.log`) |
| Independent 4-way Rust/Odin differential | `rustc -C opt-level={0,3}` vs `odin build {-debug -o:none,-o:speed}` over all 15 procs + real `Heightmap` | `0` | **7,677/7,677** bit-exact matches across `ref_o0`, `ref_o3`, `odin_debug`, `odin_speed` (`0` diffs; `fit_width_zoom`: `635 - 1 ULP -> 100`, `635 -> 101`, `635 + 1 ULP -> 101`; `.raven/pdf-viewport-review-diff/out_{ref_o0,ref_o3,odin_debug,odin_speed}.txt`) |
| Disassembly FMA check | `objdump -d` on `.raven/pdf-viewport-review-diff/{odin_speed,ref_o3}` | `0` | `0` `fmadd`/`fmsub`/`fnmadd`/`fnmsub` instructions in `pdf_viewport.*` or `ref::*` |

---

## Independent audit summary

### 1. Functional parity & binary32 semantics (`pdf_viewport.odin`)
- **Public contract:** Every constant (10), struct (3), and procedure signature (15) matches `design.md:16-49` verbatim. All internal helpers (`U32_LIMIT`, `INTEGRAL_LIMIT`, `is_finite`, `fmax`, `fmin`, `fclamp`, `sat_u32`, `fceil`, `fround`, `sanitize_scale`, `sat_sub`, `sat_add`) are `@(private)`. Production code imports only `"../heightmap"` (no drawing, cache, Metal, GUI, or synthetic state machine).
- **Float helpers:**
  - `is_finite` (`x == x && x - x == 0`) matches `f32::is_finite` for all `NaN`, `±inf`, subnormals, and `±0`.
  - `fmax` / `fmin` select the numeric operand on a single `NaN` and match `aarch64` `fmaxnm`/`fminnm` on signed-zero ties (`max` prefers `+0`, `min` prefers `-0`), confirmed bit-for-bit against `rustc 1.100.1`.
  - `fclamp` uses ordered comparisons and preserves `NaN` (and `-0` when `lo == 0`). Every caller guarantees `lo <= hi` and non-NaN bounds, matching Rust `f32::clamp` without panic divergence (including `scrollbar_geometry` when `viewport_h` or `high` is `NaN`, where `track_h` stays `>= 1.0` and non-NaN).
  - `sat_u32` guards `!(x > 0) -> 0` and `x >= 2^32 -> max(u32)` before `u32(x)` (no UB; largest `f32 < 2^32` is `4294967040.0`).
  - `fceil` and `fround` avoid double-rounding by truncating via `i32` for `|x| < 2^23` (where `x - f32(i32(x))` is exact) and returning `x` unchanged for `|x| >= 2^23`, `±inf`, and `NaN`. The test-step fix in `fround` (`pdf_viewport.odin:158-161`) preserves `-0` on `(-0.5, 0)` and passes the ~1.05M-pattern `f64` oracle sweep bit-exactly.
- **Procedure-by-procedure parity:**
  - `clamp_zoom`, `effective_render_dpi`, `fit_width_zoom`, `page_lod_width`, `retina_page_width_px`, `keep_window`, `last_rendered_retain_window`, `should_prune_last_rendered`, `key_page`, `scroll_limits`, `scrolled`, `clamp_scroll_x`, `key_scroll_delta`, `scrollbar_geometry`, and `page_bounds_for` all preserve the exact Rust `f32` operation order, option semantics (`(zero, false)` on absence; ignored payload on absent input), and Bukko slot-start / gap-floor / unnormalized-zoom behavior.

### 2. Ownership, borrowing & cost
- 13 of 15 public procedures are `proc "contextless"`, guaranteeing zero allocator use by construction.
- `scroll_limits` and `page_bounds_for` borrow `hm: ^heightmap.Heightmap` read-only and call only `heightmap.line_start` and `heightmap.text_height` with `uint(page)` (O(log(B+1)) binary search over `hm.blocks`, zero allocations, no struct copy, no prefix rebuild, revision unchanged).
- `keep_window` scans `visible_pages: []u32` in one pass with O(1) stack space and never mutates the slice or enumerates the window (verified on a 4-billion-line sparse heightmap and with `mem.Tracking_Allocator` across all 15 procedures).
- All return values are plain value types owning no references.

### 3. Lean proof correspondence (`proofs/Viewport.lean`)
- Verified via `.raven/raven lean prove`: `104` declarations, `82` theorems, zero `sorry`/admit, standard axioms only (`propext`, `Classical.choice`, `Quot.sound`), and an accurate scope header (does not claim IEEE binary32, heightmap internals, memory safety, or Odin/Lean equivalence).
- Core definitions correspond faithfully to `pdf_viewport.odin`: `clampZoom`, `step`/`extrema`/`keepWindow`, `retainWindow`/`prune`, `keepIf`, `keyPageUp`/`keyPageDown`, `retina_range`, `high`/`scrolled`, `clampX`/`limitX`/`fit_centered`.
- Two `design.md` proof obligations are incomplete (see Low findings #1 and #2 below); neither affects soundness of the proved theorems or correctness of the Odin implementation.

### 4. Test suite (`pdf_viewport_test.odin`, `pdf_viewport_differential_test.odin`)
- `12` tests in `pdf_viewport_test.odin` + `20` independent tests in `pdf_viewport_differential_test.odin` = `32` tests, all passing cleanly under `-vet`, `-debug -o:none`, `-o:speed`, `-disable-assert`, and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- Every named Rust test case from `viewport.rs`, `reader_lod_and_quad`, and Bukko pruning/`page_bounds_for` is covered, alongside 1M-point `f64` sweeps, 20k/50k randomized set/`i64` models, pipeline integration over a real `Heightmap`, and zero-allocation checks on a 4-billion-line sparse map. Two small acceptance-matrix gaps remain (see Low findings #3 and #4).

---

## Actionable findings

### High / Medium (blocking)

None.

### Low (non-blocking)

1. **`keepWindow_spec` proves coverage but not tightness (`odin/pdf_viewport/proofs/Viewport.lean:85-155` vs `design.md:57,78`)**
   - **Detail:** `design.md:78` asks for *"coverage and tight clipped one-page expansion"*. `Viewport.lean:85` proves `fold_lo_attained` (unused anywhere), omits the symmetric `fold_hi_attained`, and `keepWindow_spec` (`lines 136-155`) proves only lower/upper coverage (`s ≤ min (n-1) x - 1` and `min (n-1) x + 1 ≤ e`). A degenerate function returning `some (0, n - 1)` for every nonempty input with `n > 0` would still satisfy `keepWindow_spec`. Also, equivalence with Rust's post-scan capping (`design.md:57`) is not stated.
   - **Action:** Add `fold_hi_attained`, use both attainment lemmas in `extrema_spec` and `keepWindow_spec` to prove `∃ x ∈ vis, s = satSub (min (n - 1) x) 1` and `∃ x ∈ vis, e = min (n - 1) (satAdd (min (n - 1) x) 1)` (tightness), and optionally prove equivalence with uncapped-min/max-then-cap.

2. **Horizontal clamped-overflow centered-edge bound omitted (`odin/pdf_viewport/proofs/Viewport.lean:314-338` vs `design.md:80`)**
   - **Detail:** `design.md:80` asks for *"centered horizontal bounds for a fitting page or clamped overflow"*. `Viewport.lean:331-338` proves `fit_centered` (`w ≤ vw`), while the overflow case (`vw ≤ w`) is represented only by `clampX_bounds` (`-L ≤ clampX x L ≤ L`, as noted in `implementation.md:86-88`). (Also, `keepIf_partition` at `lines 207-215` proves length-sum partitioning rather than per-element occurrence count, though for strictly ascending `Pairwise (· < ·)` lists `mem_keepIf` + `keepIf_partition` implies exact occurrence partition.)
   - **Action:** Add an overflow centered-edge theorem using scaled-by-2 integers (`2 * left = 2 * vx + (vw - w) - clamped2` with `vw ≤ w` and `|clamped2| ≤ w - vw`) to avoid `Int.ediv` odd-parity rounding and prove `2 * left ≤ 2 * vx` and `2 * (left + w) ≥ 2 * (vx + vw)` via `omega`.

3. **Minor acceptance-matrix test polish (`odin/pdf_viewport/pdf_viewport_test.odin:117-119, 294-305` vs `design.md:90,96`)**
   - **Detail:**
     - `fit_width_zoom_computes_and_clamps_correctly` (`pdf_viewport_test.odin:117-119`) omits the adjacent-`f32` assertions around `635` requested by `design.md:90`. Independent Rust parity confirmed `transmute(f32)u32(0x441ebfff)` (`635 - 1 ULP`) → `100`, `635.0` → `101`, and `transmute(f32)u32(0x441ec001)` (`635 + 1 ULP`) → `101`.
     - `horizontal_scroll_and_scrollbar_geometry` (`pdf_viewport_test.odin:295-305`) leaves dead code `travel := lo_g.thumb_height; _ = travel` (`lines 298-299`) and checks the forward formula rather than round-tripping `lo_g`, `mid_g`, and `hi_g` through Bukko's `scroll_y_from_thumb_top` inverse (`design.md:96`).
   - **Action:** Add the two `635 ± 1 ULP` assertions in `fit_width_zoom_computes_and_clamps_correctly`, remove the dead `travel` binding, and assert Bukko's inverse formula maps `lo_g`/`mid_g`/`hi_g` back to `200`/`800`/`1400` within `0.01`.

4. **Refresh stale "NOT RUN" status in docs (`odin/pdf_viewport/{implementation.md,tests.md}`)**
   - **Detail:** Because earlier steps lacked shell approval, `implementation.md:6-21,91` and `tests.md:3-8,54-67` still report all checks as unrun and flag hand-derived heightmap expectations (`S(10) = 1121`) as unverified. All 32 tests and the Lean proof now pass with exit `0`.
   - **Action:** Update `implementation.md` and `tests.md` with the verified results and log paths recorded above when next editing docs.
