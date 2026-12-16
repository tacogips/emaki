# Terminal row emphasis — independent review

## Verdict

**Rejected (`approved: false`).**

The fresh verification log (`.raven/terminal-emphasis-workflow.log`) and `.raven/emphasis-run._fmeas9x/manifest.json` correspond to the current sources on disk (0/25 SHA-256 mismatches, including `vendor/gekko/text/emphasis.odin` at `cac14f7` `be1f24c4ae3a59802e394c40ed69912b27b22ddbf16ae809c19ff18e4d8c98b3`) and exited 0 across all five commands in `.riela/workflows/terminal-emphasis/verify.py`. However, direct inspection of the diff, production code, test suite, gate script, Lean/Quint artifacts, and stage logs identifies concrete production defects, an unexecuted failing gate test suite, a stray root build artifact, and major omitted coverage required by `.riela/workflows/terminal-emphasis/README.md` and `odin/terminal/emphasis/design.md`.

## Blocking findings

### 1. Production implementation defects against the approved design

1. **Unconditional double allocation of run storage in `entry_ensure_sprites` (`odin/terminal/view/rowcache.odin:284-302`).**
   - `design.md` (line 64) requires: *"Allocate only the selected run representation, at most one record per projected piece, freed before the next row."*
   - `entry_ensure_sprites` allocates both `emph` (`[dynamic]text.Emphasis_Run`, cap `n`) and `colors` (`[dynamic]text.Color_Run`, cap `n`) **before** scanning `e.pieces` for `any_flags`. Every styled row (`n > 0`) allocates both buffers even though only one representation is used.
   - **Fix:** Scan `e.pieces` for `any_flags` first, then allocate only `emph` (if `any_flags`) or only `colors` (otherwise), and only when `n > 0` (or after confirming non-empty runs).

2. **Unchecked allocations in `layout_build` (`odin/terminal/view/rows.odin:101-102`) and unchecked `v.frame_bad` on zero-size frame (`odin/terminal/view/paint.odin:73-79`).**
   - `design.md` (line 30) requires: *"Check allocation results during layout construction."* `rows.odin` was not updated; both `make([dynamic]u8, ...)` and `make([dynamic]Layout_Pair, ...)` discard their `Allocator_Error`.
   - In `paint.odin:73-79`, `quad(v, 0, 0, w, h, full, BG)` can set `v.frame_bad = true`, yet the `!cok` zero-size branch calls `encode_now` without checking `v.frame_bad`. (Also on early failure returns at `paint.odin:96-105, 218-222`, clear `v.quads` alongside `v.draws`.)
   - In `odin/terminal/view/view.odin:420`, `view_row_source_checked` checks `int(r.to) > len(full)` instead of `r.to > uint(len(full))`; validate before signed conversion (`design.md:36`).

3. **Per-row work accounting does not separate raster route or distinguish raster from upload (`odin/terminal/view/rowcache.odin:346-347`, `odin/terminal/view/emphasis_work_test.odin:38-40`).**
   - `design.md` (line 85) explicitly requires: *"Measure actual row raster calls by route, upload calls, successful sprite creations and row draw records passed to successful composite encoding. ... Existing `rows_rasterized` alone hides the old double pass."*
   - Currently, `rowcache.odin` increments `v.stats.sprites_made` and `v.stats.rows_rasterized` together only after both raster and upload succeed. `emphasis_work_test.odin` computes both `w.upload` and `w.sprites` from `stats.sprites_made`, never records raster calls by route (`rasterize_styled` vs `rasterize_emphasized`), and cannot detect a raster call whose subsequent upload fails or a double raster pass.
   - **Fix:** Record actual call-site counts (or test-only per-row observations) for `rasterize_styled`, `rasterize_emphasized`, `upload` attempts, successful row sprite creations, and failed attempts separately from labels, and assert them in `emphasis_work_test.odin`.

### 2. Gate defects, unexecuted failing tests, and workspace artifact leak

4. **Unexecuted and failing `odin/terminal/emphasis/test_check.py` (3 failures in `check.parse_work`).**
   - `odin/terminal/emphasis/test_check.py` is never invoked by `check.py` (or `verify.py`).
   - Running `mise exec -- python -B -m unittest discover -s odin/terminal/emphasis -p test_check.py` fails 3 of 6 tests:
     - `test_rejects_disappearing_warm_rows`: `parse_work` (`check.py:272-292`) never checks `w["rows"] == c["rows"]` (or `r["rows"] == c["rows"]`).
     - `test_rejects_wrong_rescale_and_duplicate_phase` (subtest 1): `parse_work` never validates `scale` across `cold`/`warm`/`rescale` (`rescale` with `scale=1` passes).
     - `test_rejects_wrong_rescale_and_duplicate_phase` (subtest 2): `parse_work` overwrites `found[phase]` instead of rejecting duplicate phase lines.
   - **Fix:** Repair all three checks in `check.parse_work` and execute `test_check.py` inside `check.py` (recording its stage log and exit 0).

5. **Stray `view.dSYM` written into the repository root (`odin/terminal/emphasis/check.py:250-254, 592-593`).**
   - `odin_test` and the negative-control test command run `odin test ... -debug` with `cwd=ROOT` and no `-out:` inside `.raven/emphasis-run.*`, creating `view.dSYM/` at the checkout root (timestamped `Dec 16 08:39`, during the latest run). This violates `README.md` (*"Keep temporary artifacts in unique .raven directories"*) and `design.md:116`.
   - **Fix:** Pass `-out:<g.evidence / "bin" / ...>` to every `odin test` invocation in `check.py` (and remove the stray root `view.dSYM`).

6. **Overly permissive negative-control diagnostics in `check.py` (`check.py:525, 533, 632-635`).**
   - `control-lean-mutant` checks `Mapping.lean:(\d+):\d+: error` in the `oblique_iff_visible_and_italic` line range; that matches `This simp argument is unused` linter errors as well as proof failures. Although `stages/077-control-lean-mutant.log` did contain genuine `error: unsolved goals` at line 75, `check.py` should specifically require `error: unsolved goals` inside `[start, end]`.
   - `ignore-italic` and `lose-weight` match `r"italic slant"` / `r"bold mass"` once across combined output rather than requiring both `gpu_emphasis_pixels_1x` and `gpu_emphasis_pixels_2x` to fail with those diagnostics (both did fail in `044` and `049`, so tightening the regex prevents silent single-scale regressions).

### 3. Omitted required test and pixel coverage (`README.md` and `design.md`)

7. **Missing style, color-only fast-path, adjacent-mixed, selection, and Unicode/geometry test coverage.**
   - **Adjacent mixed styles & run construction (`README.md:7`, `design.md:77, 93`):** No unit or pixel test exercises adjacent mixed styles (e.g., bold/italic adjacent to color-only, contiguous mixed styles with distinct colors and interior-stem checks, alternating equal-color styles, touching-run joins vs non-joining across a fallback gap, or verifying ordinary colored runs survive alongside emphasized runs on the same row).
   - **SGR / blink / decorations / color-only fast path (`design.md:77`):** No view tests cover SGR `22`/`23` reset independence, blink on/off phase transitions invalidating blinking rows while keeping blink-free rows warm, hidden decorations absent under conceal or blink-off, or confirming color-only rows stay on `rasterize_styled`.
   - **Selection & decorations over emphasis (`README.md:7`, `design.md:77, 94`):** No test exercises selection over bold/italic/combined or inverse/dim rows, verifies selection-only changes remain cache hits (zero raster/shape), or verifies cursor, IME underline, and underline/strike positions on emphasized rows.
   - **Unicode, joining, hit round trips, overhang, and scrolled crops (`design.md:78, 94`):** `emphasis_wide_test.odin` tests **bold only** (no italic or combined) on Japanese, decomposed `é`, and basic `😀😀` (`expect_ink = false`). It omits variation-selector and ZWJ emoji, joining script, mark-only override collapse, cross-row spans, tabs/controls under emphasis, `view_hit` round trips on styled rows, first/last-glyph overhang against an interior reference, and scrolled-edge crops.
   - **Recorded pixel metrics (`design.md:94, 120`):** `emphasis_test.odin` prints no pixel measurements on pass, so neither logs nor `manifest.json` record boxes, masses, centroids, deltas, and tolerances per scale.

8. **Missing cache-invalidation and admission edge-case tests (`design.md:79, 83`).**
   - No test forces a `row_signature` collision to exercise `entry_matches`.
   - No test exercises independent `pixel_w` and `pixel_h` changes with unchanged logical width/height/scale/revision triggering `view_resize` in `view_draw`.
   - No test clears a long document to three rows under pin refusal leaving invalid blinking entries visible and in the upper margin, asserting `view_has_blink == false`, `row == view_rows(v)` returning `nil`, safe `view_sorted_keys` allocation failure, and reclamation by collect + `view_evict` without lookup.
   - No test covers admission before resize (17 slots), after viewport shrink, or unrelated append leaving unaffected rows warm.

9. **Missing native fault-injection and retry tests (`README.md:7`, `design.md:80`).**
   - As acknowledged in `implementation.md:179` and `tests.md:115`, fault injection exists only for run-storage allocation inside the Quint replay driver.
   - No native tests inject faults at real boundaries (checked IME concatenation failure, `layout_build`/`project_pieces`/`map_insert` allocation failure, `entry_ensure_sprites` run-storage/raster/upload failure, `view_encode` `entries`/`quads`/`draws` `frame_bad` failure, `view_sorted_keys` snapshot failure, encode failure, or pin refusal combined with raster/upload failure) to verify first-error-wins, zero incomplete draws, balanced frees, and clean retry.

### 4. Proof, consumer, and replay contract gaps (`design.md:98-114`)

10. **External consumer omits session lifecycle and extreme color payloads (`odin/terminal/emphasis/consumer/main.odin`, `Oracle.lean`).**
    - `design.md:114` requires: *"Build and run the separate vetted consumer against the public view API and real session lifecycle."* `consumer/main.odin` only calls `view.row_ink` on synthetic `Pen_Style` values and touches no `Session` or `View` lifecycle.
    - `design.md:98` requires *"several payloads including FG and nondefault extremes"* (canonical positive zero, etc.); `Oracle.lean` and `consumer/main.odin` test only two payloads (`FG` and `{0.25, 0.5, 0.75, 0}`), omitting extremes like `{0, 0, 0}` and `{1, 1, 1}`.

11. **Quint model and replay omit distinct image generation IDs and texture-pointer tracking (`odin/terminal/emphasis/cache.qnt`, `odin/terminal/emphasis/replay/main.odin`).**
    - `design.md` (lines 100, 106, 108) requires modeling distinct image generations, held/retired/released ID sets, and tracking live texture handles as opaque pointers forgotten on release to prevent aliasing.
    - `cache.qnt` models only aggregate integer counters (`created`, `retired`, `moved`, `destroyed`) and booleans (`live0`, `live1`), with no image generation IDs or per-ID ownership sets.
    - `replay/main.odin` tracks no texture pointers or generation IDs, maps both `created` and `upload` to `stats.sprites_made` (`replay/main.odin:440, 445`), and computes `destroyed` at `close` (`replay/main.odin:386-387`) from its own pre-destroy count instead of verified release of tracked identities.

## Verified passing items (for reference on retry)

- **Source/evidence correspondence:** All 25 SHA-256 digests in `.raven/emphasis-run._fmeas9x/manifest.json` match the current workspace files; `vendor/gekko/text/emphasis.odin` matches `cac14f7`.
- **Edit and package boundaries:** Production changes are confined to `odin/terminal/view/`; `deps.py`, `tests/gpu_boundary.py`, `tests/gekko_boundary.py`, and `mise run verify:packages` all exited 0 with zero native GPU references.
- **Core single-sprite refactor:** `Row_Entry.bold`/`bold_ok`/`has_bold` and the `+0.45 pt` overlay draw are removed; `ink.odin` matches `Mapping.lean`; `entry_ensure_sprites` enforces guard-before-warm-hit; `view_retire_sprites` clears `e.scale`; `view_has_blink` skips `e.invalid`; `view_evict`/`view_release_rows` use ascending snapshots.
- **Executed verification gates in `.raven/terminal-emphasis-workflow.log`:** `build:port-raven` (exit 0), `check.py` (79 stages, 44 view tests in debug `-o:none` and `-o:speed` with `-vet` and tracked memory, 0 leaks/bad frees, `MTL_DEBUG_LAYER=1` 1x/2x Metal readbacks, Lean proof + 16/32 Oracle-vs-consumer vectors, Quint check + 10 directed + 6 seeded Rust runs replayed in both modes, 5 tamper rejections, 6 isolated negative controls with passing baselines and byte-identical restored reruns), `test:terminal-native` (exit 0), `verify:terminal-native` (exit 0), and `verify:packages` (exit 0). Note: repository-wide `mise run test` is not invoked by `.riela/workflows/terminal-emphasis/verify.py`.
