# Metal viewport styles: independent review (Round 3)

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

## Verdict

**Approve (all Round 2 blocking issues resolved and independently verified; ready for coordinator integration and window smoke checks).**

Round 3 resolves all three Round 2 blocking defects within the requested narrow scope (`paint.odin`, `cache.odin`, `styles_strips_test.odin`, and `style_docs/`), leaving `overlay_pixels_test.odin` (with the coordinator's `test_overlay_interval_pixels`), `caret_shape.odin`, `viewport_caret_test.odin`, `odin/mac`, `odin/editor`, `odin/decor`, `mise.toml`, proofs, Quint model, and replay untouched.

Independent foreground execution of the full verification suite (superseding the shell-blocked status in `implementation.md` and `tests.md`) passes cleanly:
* `odin/metalview` passes **108/108 tests** (`+5` Round 3 tests in `styles_strips_test.odin` + coordinator's `test_overlay_interval_pixels` in `overlay_pixels_test.odin`) under `-vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, both normally and under **`MTL_DEBUG_LAYER=1`** (Metal API Validation Enabled), with `0` leaks and `0` bad frees.
* `odin/mac` builds cleanly with `-vet -o:speed` (host API compatibility preserved).
* `mise run test:metalview` exits `0` (108/108 tests + `Verified.lean` and `Syntax.lean` axiom audits).
* `mise run test:metal-styles` exits `0` (`Styles.lean` axiom audit + Quint check + 16/16 named Quint runs + 18 named/regression trace replays + 100 random 60-step trace replays under `MTL_DEBUG_LAYER=1`, `leaks=0 bad_frees=0`).

---

## Independent verification evidence

All commands ran in the foreground from repository root (`.`) with generated binaries and complete logs stored under `.raven/metal-styles-review-r3/`.

| Check | Command | Exit | Result | Complete log |
| --- | --- | --- | --- | --- |
| Metalview tests (`-vet`, memory tracking) | `mise exec -- odin test odin/metalview -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/metalview-r3-tests` | `0` | 108/108 passed (991.4ms), 0 leaks/bad frees | `.raven/metal-styles-review-r3/01-odin-test.log` |
| Metalview tests (`MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/metalview -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/metalview-r3-tests-mtl` | `0` | 108/108 passed (1.00s) with Metal API Validation Enabled, 0 leaks/bad frees | `.raven/metal-styles-review-r3/02-odin-test-mtl-debug.log` |
| Mac host build (`-vet -o:speed`) | `mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki-r3-check` | `0` | Built cleanly (linker duplicate `-lobjc` warning only) | `.raven/metal-styles-review-r3/03-odin-build-mac.log` |
| Mise task `test:metalview` | `mise run test:metalview` | `0` | 108/108 tests + `Verified.lean` (51 decls, 29 thms) + `Syntax.lean` (214 decls, 95 thms), 20.75s | `.raven/metal-styles-review-r3/04-mise-test-metalview.log` |
| Mise task `test:metal-styles` | `mise run test:metal-styles` | `0` | `Styles.lean` (60 decls, 36 thms) + Quint check + 16/16 runs + 18 named/regression replays + 100 random 60-step replays under `MTL_DEBUG_LAYER=1` (`leaks=0 bad_frees=0`), 19.09s | `.raven/metal-styles-review-r3/05-mise-test-metal-styles.log` |

---

## Round 2 blocking issues verification

| Round 2 Blocker | Status | Source & test verification |
| --- | --- | --- |
| 1. Overlapping `underline` / `strike` precedence & explicit `thickness == 0` | **Resolved** | `paint.odin:191-318` (`Strip_Run`, `strip_flush`, `stage_strips`) collects clipped row-local endpoints of all non-point marks carrying `underline` or `strike`, sorts and deduplicates them, and resolves last-present `u` and `sc` independently per interval in canonical ordinal order (`s.row_idx[k0..k1]`, confirmed ascending by `syntax.odin:760, 853-859`). Explicit `thickness == 0` and explicit transparent colors (`alpha == 0`) remain present winners during interval resolution and suppress emission in `strip_flush`/`emit_rect` (`paint.odin:207, 162`). Mark backgrounds remain emitted per mark in canonical order (`paint.odin:413-423`). Verified by geometry tests (`styles_strips_test.odin:31-119`) and real Metal 1×/2× GPU pixel readback comparing overlapping translucent strike + zero-thickness underline against pre-partitioned flat intervals (`overlay_pixels_test.odin:63-100`). |
| 2. Row-band clipping for `underline`, `strike`, and `composition` strips | **Resolved** | `paint.odin:357-358` computes `rclip, r_ok := rect_intersect(cclip, ui.Rect{c.left, top, c.width, h}); r_ok = r_ok && c_ok` (i.e. `row band ∩ content ∩ viewport ∩ target`). `stage_strips` skips when `!r_ok` and clips both underline and strike quads against `rclip` (`paint.odin:210, 216, 240`). Composition strips check `r_ok` and clip against `rclip` (`paint.odin:444-446`). Line, gutter, and mark backgrounds already construct rects with vertical extent `[top, top + h]` intersected with `cclip`/`gclip`. Verified by `test_strips_never_leave_their_row_band` (255pt underline + strike + composition on row 1 `[20, 40)`, `styles_strips_test.odin:122-140`) and real Metal 1×/2× pixel readback (`overlay_pixels_test.odin:74, 88-92`, confirming a 32pt underline on 20pt row 1 leaves rows 0 and 2 byte-for-byte identical). |
| 3. Peak live + staged marker label budget & overflow-safe arithmetic | **Resolved** | `cache.odin:228-255` adds saturating non-negative `sat_add`, `label_live` (`v.usage.label + v.stage_extra.label + v.marker_bytes`), `label_budget` (`max(0, max_label_bytes - label_live)`), and `usage_live` (with saturating `.label` including `v.marker_bytes`). `entry_create` (`cache.odin:433, 442`) and `entry_stage_raster` (`cache.odin:311` via `label_budget`) now account for committed `v.marker_bytes`. `markers_stage` (`paint.odin:470, 513-530`) tracks `fresh_bytes` separately from `v.stage_marker_bytes`, enforces peak `sat_add(label_live(v), fresh_bytes) + shaped + sprite <= max_label_bytes` (returning `.Over_Budget` or `.Line_Too_Large` on overflow before upload; rollback cleans `v.fresh_markers` and preserves committed `v.markers`), and enforces post-publish `sat_add(v.stage_marker_bytes, bytes) <= max_label_bytes - sat_add(v.usage.label, v.stage_extra.label)`. Since `view.odin:332` enforces `max_label_bytes >= 0` and all `sat_add` results lie in `[0, max(int)]`, the subtractions cannot underflow signed `int`. Verified by `test_marker_budget_counts_committed_labels_until_publish` and `test_label_counters_saturate` (`styles_strips_test.odin:143-191`). |

---

## Non-blocking observations and residual items

None of the following block merge; they are recorded for follow-up hygiene or coordinator awareness:

1. **Per-row scratch allocation & complexity in `stage_strips` (`paint.odin:243, 271-290`):**
   * `pts := make([dynamic]uint, 0, 8, v.allocator)` allocates on every row with any mark even when none of those marks carry underline or strike. Reusing a `Syntax` scratch slice (or allocating lazily on first strip endpoint) avoids per-row heap churn.
   * Interval resolution scans `k0 ..< k1` per interval (`O(endpoints × row_marks)`), already noted as a residual in `implementation.md:89`.
   * Combining underline and strike in a single `Strip_Run` splits a uniform underline into abutting quads where a strike starts/ends; this is visually identical under Metal rasterization (confirmed byte-for-byte at 1×/2× in `overlay_pixels_test.odin:98-99`), though tracking underline and strike runs separately would emit fewer quads.
2. **Sprite-stage error code on tight marker budget (`paint.odin:518`, `cache.odin:207-209`):**
   * When a fresh marker's `str + line_bytes` fits in `room` but its rasterized bitmap exceeds `room - shaped`, `make_sprite` returns `.Line_Too_Large` rather than `.Over_Budget` (consistent with `entry_stage_raster` at `cache.odin:311`; rollback and zero-leak invariants hold in both cases).
3. **Short-row (`< 2pt`) composition strip test gap:**
   * Code clips composition strips with the same `rclip` (`paint.odin:444-446`), though no test configures a custom heightmap row shorter than `2pt` (`tests.md:93`).
4. **Carried-forward non-blocking items from Round 2 (outside Round 3 file scope):**
   * `frame.odin:546`: `encode` checks live `editor.engine_selection(v.eng)` instead of committed `v.adapter.drawn.sel` when computing `ci`.
   * Dead `Syntax.fmt_hits` array (`syntax.odin:129, 481, 1019`, `view.odin:395`) and untrimmed `v.ov` / `v.ov_next` / `v.merged` arrays.
   * Stale "nothing compiled or run" notices in `implementation.md:3, 83` and `tests.md:3, 25, 79-83`, the reversed prose order in `implementation.md:63` (*"mark background, selection or caret"* vs actual *selection → mark background → caret* at `paint.odin:625-627`), and the stale comment in `styles_test.odin:7-8`.
5. **Coordinator items & genuine upstream gaps:**
   * Native window smoke checks (`mise run smoke:mac`, `mise run smoke:mac-vim`) and optional `proofs/Styles.lean` polish remain with the coordinator.
   * Genuine upstream API gaps remain unchanged: live palette replacement (`engine_set_palette`), bold/italic faces in `vendor/gekko/text/styled.odin`, and GPUI-exact underline/strike font-metric placement.
