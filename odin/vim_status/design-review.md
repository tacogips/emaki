# Design Review: `odin/vim_status`

**Verdict: APPROVED (`approved: true`)**

Independently re-verified the revised `odin/vim_status/design.md` against `.riela/workflows/vim-status/README.md`, `.riela/workflows/vim-status/verify.py`, Rust reference commit `6937479` (`crates/emaki-gpui/src/kit/vim_status.rs`, `kit/mod.rs`, `app.rs`), `odin/vim/vim.odin`, `odin/editor/editor.odin`, `odin/metalview/{view,frame,paint,input}.odin`, `odin/hop/{controller,overlay}.odin`, `odin/mac/{host,frames,geometry,native,vim_native,commands,smoke,vim_smoke,vim_native_test,hop_host,hop_native_test,refine_test,vim_route/route}.odin`, `vendor/gekko/{gpu,atlas,text,metal,window,gputest}`, `tests/gpu_boundary.py`, and `mise.toml`.

All five blocking findings from the previous review have been resolved cleanly without introducing contradictions, API mismatches, or regressions against existing `test:mac`, `test:metalview`, `test:vim-route`, `verify:packages`, or native smoke checks.

---

## Resolution Verification of Prior Blocking Findings

1. **`.Too_Large` raster retry, UTF-8 budgeting, and badge delimiter preservation — Resolved**
   - Source budgeting (`design.md` §Text and damage) stops *before decoding* when `used == budget`, strictly decodes at most one scalar (1–4 bytes) from the chosen edge, rejects malformed examined scalars (including a malformed non-fitting scalar), accepts encoded `U+FFFD`, charges full source width with no backfill, and replaces `U+0000–001F`, `U+007F–009F` (including DEL), `U+2028`, and `U+2029` with ASCII space — covering every hard break rejected by `text.validate_line_text` (`vendor/gekko/text/index.odin:84-109`).
   - Retry shrinking (§Presenter state and lifetime) starts from the actual nonempty sanitized candidate (`n <= 512`), takes the longest complete prefix/suffix fitting `floor(n / 2)` only for multi-scalar ordinary runs, transitions directly to single-attempt fallback `"?"` on a single scalar or zero-length cut, never shapes an empty retry, avoids repeating `"?"`, and handles badges atomically (full `"-- label --"` once, then `"?"` inside the same badge box on `.Too_Large`, or `.Limit` if `"?"` fails). This bounds retries cleanly (`<= 10` ordinary + `1` fallback) and aligns with Lean vector verification.

2. **Vertical clamping formula, badge vertical bounds, and `text.baseline_y` band — Resolved**
   - Exact half-open integer intervals are specified (§Appearance and bounds): `B = N - k`, `b = min(B, round(1 * sy))`, `below = B - b`, `p = 0` when `below = 0` else `min(round(3 * sy), floor((below - 1) / 2))`, giving text band `[T, U) = [k + b + p, N - p)` with `2p < below` (`T < U`) whenever `below > 0` and exact 25px GPUI parity at `1×` (`1 + 3 + 18 + 3`).
   - Badge quad spans its assigned horizontal interval `× [T, U)`; shaping and text draws are skipped when `T == U`; `text.baseline_y(metrics, T / sy, (U - T) / sy)` centers in the logical text band and rounds to nearest pixel.
   - Default Rust RGBA palette satisfies WCAG AA contrast (`>= 4.5`) across all four foreground/background pairs (`9.3` to `13.2`).

3. **Keyboard `ensure_ready`, post-edit reveal, and `test_native_vim_key_ownership` compatibility — Resolved**
   - `vim_key_down_inner` gates readiness on `live && h.have_metrics`, preserving `test_native_vim_key_ownership` (`odin/mac/vim_native_test.odin`, where `h.have_metrics == false`) and keeping nil, inactive, unfocused, busy, and Command routes unchanged.
   - Suspended live keys are swallowed cleanly without editing/forwarding/queuing; deterministic preparation failures diagnose, request damage, and reject once.
   - All five `engine_scroll_to_caret` sites in `odin/mac/` (`commands.after_engine_change`, `commands.settle` restore, `commands.do_paste`, `host_sync_notify(.Edited)`, `vim_key_down_inner` `d.restored`) are routed through one post-edit reveal helper preserving resync/`after_restore` ordering and keeping continuously non-Vim hosts on the original reveal path.

4. **Zero-drawable `metalview.suspend` invariants — Resolved**
   - Non-negative zero-edge metrics are classified as `.Suspended` even when `window.metrics_valid` is false, and with an initialized view `host_resize`, `ensure_prepared`, and the internal readiness helper pass them through `metalview.prepare(&h.view, prepare_params(m))`, reaching private `suspend(v)` (`odin/metalview/frame.odin:117-126`) even without a drawable.
   - Negative/nonfinite extents are classified as `.Bad_Input` first; positive metrics require `window.metrics_valid` and track presence + `window.metrics_same` inputs alongside committed params.

5. **Cross-package API, lease lifecycle, cache deduplication, and teardown — Resolved**
   - Complete public surface of `emaki:vim_status` (`line`, `write_left`, `default_theme`, `split`, `init`, `prepare_bar`, `emit`, `register`, `cancel`, `retire`, `destroy`, `cache_stats`, error enums, `Ticket`, `Split_Result`, `Emit_Stats`, `Cache_Stats`) and `metalview` (`Pass_Hook`, `set_pass_hook`, `clear_pass_hook`, `in_pass_hook` reentrancy guard rejecting nested `prepare`/`encode`/`set_pass_hook`/`clear_pass_hook` and ignoring `destroy`).
   - `atlas.preflight` runs before `gpu.restore_full` / `gpu.emit_quads` / `atlas.emit_prepared`, ensuring zero encoder mutation on preflight failure; `atlas.Draw` geometry validation matches `vendor/gekko/atlas/checks.odin` (`MAX_DIM`, `origin_ok`, `draw_geometry`).
   - Two-pass miss resolution re-checks newly admitted cells in display order so cold duplicate keys share one cell and one reader bit; explicit phase transition table covers all transitions and preserves generation high-water marks across reinit.
   - Scoped hook helper + caller cancellation guard in `host_draw` ensures every failure path (including deterministic `eerr`, `herr`, clear failure, missing emission, underline failure, and `register_frame` block/registration failure) cancels the unsubmitted lease once; `Up.Vim_Status` stays alive across Vim-off toggles for in-flight retirement and `release_render` checks `vim_status.destroy` before `metalview.destroy` and `ui.window_close`.

---

## Independent Source & Requirement Audit

- **Gekko public API match:** Verified every cited symbol against `vendor/gekko/gpu/{pass,resources}.odin`, `vendor/gekko/atlas/{atlas,checks}.odin`, `vendor/gekko/text/{index,line,raster,painter}.odin`, `vendor/gekko/metal/{geometry,renderer}.odin`, `vendor/gekko/window/{types,frame}.odin`, and `vendor/gekko/gputest/{fixture,command}.odin`. No edits to `vendor/` or raw Metal calls outside `vendor/gekko` (`tests/gpu_boundary.py`).
- **Existing tests & smoke compatibility:** Verified against `odin/mac/vim_native_test.odin`, `odin/mac/hop_native_test.odin` (including 6-arg `register_frame` callers and `Fail_Once` allocator tests), `odin/mac/refine_test.odin`, `odin/mac/main_test.odin`, `odin/mac/smoke.odin`, and `odin/mac/vim_smoke.odin`.
- **Verification & evidence gates:** Lean proofs, differential vectors, Quint model + Rust evaluator replay (`>= 100` traces × `60` steps, seed `12345`), 6 isolated mutation controls, `MTL_DEBUG_LAYER=1` `gputest` pixel/mask checks, extended `--smoke-vim` `Frame_Meta` assertions, allocator/handle leak checks, `deps.py` closure checks, and `check.py` atomic `manifest.json` with the exact 10 stage keys (`lean`, `vectors`, `quint`, `replay`, `debug`, `speed`, `deps`, `native`, `mutations`, `editor`) match `.riela/workflows/vim-status/README.md` and `verify.py`.

---

## Non-Blocking Implementation Notes

- **Window interior boundary under `f64 -> f32` narrowing:** When testing whether a pointer or scroll event falls inside the Vim status bar (`host_pointer` / `host_scroll`), check `e.x >= 0 && e.x < W && e.y < H` in `f64` alongside `fy >= E` so points with `e.y < H` whose narrowed `f32(e.y)` equals `f32(H)` remain classified as inside the bar rather than outside the window.
- **No-text band (`T == U`) UTF-8 validation:** Keep snapshot UTF-8 validation consistent even when `T == U` skips shaping/draws (returning `.Invalid_UTF8` deterministically independent of window height) and align Lean/Quint expectations with the chosen order.
- **`Cache_Stats` cold-duplicate counting:** Increment `misses` only on a pass-2 miss and `hits` on pass-1 and pass-2 hits so `hits + misses` equals the exact count of nonempty role lookups.
- **Post-quad `emit` failure phase:** If `emit` fails after `gpu.emit_quads` (e.g., `visible != expected_quads` or `atlas.emit_prepared` error), leave the lease in `Ready` or `Emitted` (both valid for `cancel`) so the caller's cancellation guard always releases pins cleanly.
