# Independent Review: Vim Status Line & Native Bar

**Verdict: APPROVED (`when.approved = true`)**

## Scope & Review Basis

- **Checkout**: `ee87ac2592ce6257aed485dcbf6c6a6057eae01a` (`integration/vim-reveal-current`) plus working-tree retry changes (`odin/mac/vim_status_pixels_test.odin`, `odin/vim_status/check.py`, `odin/vim_status/mutation_check.py`, `odin/vim_status/test_check.py`, `odin/vim_status/implementation.md`, `odin/vim_status/tests.md`).
- **Specification & Reference**: `.riela/workflows/vim-status/README.md`, Rust reference `6937479` (`crates/emaki-gpui/src/kit/vim_status.rs`, `kit/mod.rs`, `app.rs` `VimEditorPane`), prior `odin/vim_status/review.md` and `odin/vim_status/reveal_review.md`.
- **Fresh Evidence Inspected**:
  - `.raven/vim-status-check.log` (exit `0` for `build:port-raven`, `odin/vim_status/check.py`, and all 7 post-audit regressions)
  - `.raven/vim-status.a9133a3z/manifest.json` (`complete: true`, `failures: []`, `skipped: []`)
  - All 10 stage logs (`lean.log`, `vectors.log`, `quint.log`, `replay.log`, `debug.log`, `speed.log`, `deps.log`, `native.log`, `mutations.log`, `editor.log`)
  - All 111 SHA-256-recorded ITF traces in `.raven/vim-status.a9133a3z/replay-traces/`
  - All 23 isolated mutation logs in `.raven/vim-status.a9133a3z/mutations-work/` and `.raven/vim-status.a9133a3z/mutations-work/mac-copy/`

---

## Boundary & Scope Audit

- Diff against `c14a3c9` (`origin/migration/odin`) is strictly scoped to `odin/vim_status/` and `odin/mac/` (with the minimal generic `Pass_Hook` already in `odin/metalview/`).
- Zero modifications under `vendor/`, `mise.toml`, `AGENTS.md`, `ODIN-PACKAGES.md`, `.gitmodules`, `.riela/`, Rust crates, or parity checklists.
- `deps.py odin/vim_status/consumer --require odin/vim_status --forbid-tests-under odin` resolves exclusively to `odin/document`, `odin/vim`, `odin/vim_status`, `odin/vim_status/consumer`, and `vendor/gekko/{atlas,gpu,metal,text}` — fully independent of `odin/mac`, AppKit, windowing, Hop, and `gputest`.
- `verify:packages` reports `Darwin imports checked in 600 production files` and `Files with remaining native GPU references: 0`.
- Pinned toolchain verified in `manifest.json`: Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0`, mise `2026.11.12`.

---

## Code & Retry Delta Review

1. **Reusable Package (`odin/vim_status/`)**:
   - `line.odin` & `theme.odin`: Zero-allocation borrowed `Line` (`left: [3]string`, `message`, `pending`, `prompt`) matching Rust `6937479` badge (`-- <label> --`) and unboxed prompt prefixes (`:`, `/`, `?`), nonempty `message`/`pending` filtering, atomic `write_left`, and exact Rust gray palette with WCAG AA contrast `>= 4.5:1`.
   - `geometry.odin` & `layout.odin`: Single narrowed `f32` seam projected once via `gpu.edge_to_pixel`; `.Suspended` on zero edges, `.Bad_Input` on negative/nonfinite/scale `> 64`, `.Limit` on present pixel dimensions `> 16384`; half-open pixel bands/cells with flexible center and narrow-width clamping.
   - `text_window.odin`, `prepared_text.odin`, `raster.odin`: Owned `[512]u8` `Bounded_Text` severing snapshot borrows; strict UTF-8 prefix/suffix windowing with control-scalar sanitization to ASCII space; atomic `"?"` fallback for oversized badges and directional halving + `"?"` fallback for ordinary runs.
   - `leases.odin`, `cache.odin`, `pages.odin`, `presenter.odin`: 4 lease slots with monotonic non-reused `u64` generations, 16 cache pages bounded to `<= 32 MiB` texels, two-pass `cache_admit` pinning existing matches before unpinned-victim eviction, Gekko `atlas`/`gpu` single-pass rendering with preflight before encoder mutation, and `.Busy` guard on `destroy`.
2. **MetalView Hook (`odin/metalview/`)**:
   - Generic Vim-agnostic `Pass_Hook` invoked once inside the existing render pass with `in_pass_hook` reentrancy protection across `set_pass_hook`, `clear_pass_hook`, `prepare`, `encode`, and `destroy`.
3. **Native Editor Integration (`odin/mac/`)**:
   - Unified `host_params` shared across `ensure_prepared`, `refresh_geometry`, `host_draw`, `hop_host`, `host_pointer`, and `host_scroll`.
   - `status_bar_hit` checks `f64` window bounds and `f32` seam boundary; bar clicks/drags/wheels are dropped and bar drags cancel capture.
   - `host_caret_hook` clips Vim IME rects via `caret_clip`; `host_hit_hook` enforces half-open content bounds under Vim; `overlay_quads` intersects marked-text underlines with committed upper-pane content.
   - `host_draw` checks drawable size before acquiring status, lazily initializes `h.vim_bar` only when present, pairs `vs.prepare_bar` with `defer cancel_status`, transfers to `register_frame`, and retires on both normal completion (`finish_slot`) and abandonment (`drain_slots`).
   - `vim_native.odin` calls `request_damage(h)` after equal-revision modal transitions (`Host.damage_requests` incremented inside `request_damage`), preserving existing title, save, and feedback behavior.
4. **Retry Changes Reviewed (`odin/mac/vim_status_pixels_test.odin`, `odin/vim_status/mutation_check.py`, `odin/vim_status/check.py`, `odin/vim_status/test_check.py`)**:
   - `vim_status_pixels_test.odin:508`: Adding `theme.pending_text = shared` aligns the test setup with its stated intent (all four runs use identical bytes, scale, and color to verify policy-scoped sharing) without weakening the exact `uploads=2 / valid_cells=2 / hits=2 / misses=2` oracle.
   - `mutation_check.py`, `check.py`, `test_check.py`: Switching isolated mutation `--smoke-vim` builds to `-o:none`, flushing progress output, and raising the `mutations` stage timeout from `900s` to `1500s` eliminates the timeout while keeping all 15 mutant oracles intact and leaving shipping `-o:speed` smoke execution enforced in both `editor.log` and the post-publish regression suite.

---

## Fresh Verification Evidence

- **Fingerprint & Timestamp Freshness**: Checked all `4,840` entries in `.raven/vim-status.a9133a3z/manifest.json` `inputs_sha256` against the checkout at review start: **0 missing, 0 mismatches**. File mtimes are strictly monotonic: last edit `17:43:32` (`tests.md`), `lean.log` `17:45:19`, `editor.log` `18:13:00`, `manifest.json` `18:13:07`, `.raven/vim-status-check.log` `18:32:08`.
- **Manifest Contract**: `complete: true`, `failures: []`, `skipped: []`, `seed: 12345`, all 10 required stage keys (`lean`, `vectors`, `quint`, `replay`, `debug`, `speed`, `deps`, `native`, `mutations`, `editor`) mapped to 10 distinct, relative, nonempty, non-symlink, single-link (`nlink=1`) logs, every stage and command status `0`.
- **Lean (`lean.log`)**: `Bounds.lean` verified (`212 declarations, 170 theorems, only propext/Classical.choice/Quot.sound`), exit `0`.
- **Differential Vectors (`vectors.log`)**: `vectors.py --check` (`vectors check: ok`) and `test_differential_vectors` passed in `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
- **Quint & Replay (`quint.log`, `replay.log`)**: `cache.qnt` typechecked, 11/11 directed witnesses passed (`--backend rust --seed=12345`), 100×60 simulation found no invariant violations. All 111 generated ITF traces (100 random × 61 states + 11 directed, 0 hash mismatches in `replay_sha256`) plus embedded directed and altered-trace rejection controls replayed against production in both `-o:none` and `-o:speed` (`Vim replay completed 111 traces`, `Finished 3 tests`, 0 leaks).
- **Debug & Speed (`debug.log`, `speed.log`)**: Exact inventory passed in both `-o:none` and `-o:speed` with memory tracking: `odin/vim_status` 23/23, `odin/vim_status/consumer` 24/24 (including live GPU `presenter_gpu_lifecycle`), standalone `odin run odin/vim_status/consumer` exit `0`.
- **Deps (`deps.log`)**: `test_check.py` 12/12 OK, `deps.py odin/vim_status/consumer` clean, `verify:packages` exit `0`.
- **Native (`native.log`, `MTL_DEBUG_LAYER=1`, `Metal API Validation Enabled`)**:
  - `test:mac`: `Offsets.lean` (72 theorems), 4732 UTF-16 ranges, `verify:mac-hop` (12 tests, `Hop.lean` 103 theorems, 113 traces `leaks=0`), `deps.py odin/mac` clean, `mac/vim_route` 19 tests, `mac/sync` 24 tests, `odin/mac` 64 tests, `mac/replay` 7 tests + 104 traces `leaks=0`.
  - `test:metalview`: 110/110 tests, `Verified.lean` (29 theorems), `Syntax.lean` (95 theorems).
  - Filtered GPU pixel suite (`odin/mac/vim_status_pixels_test.odin`): **11/11 tests passed** (wide/narrow/scales/edges `below=0..7`, absent baseline, custom themes, prompts + overlong tail, 100 unchanged frames with zero churn, 1000-edit bounded cache stress with held reader, `.Too_Large` fallbacks, policy-scoped duplicate sharing `2/2/2/2` + stale post-reinit ticket, independent ink-mask tracking, role colors + blank gaps including `badge_text`).
  - Filtered native host suite (`odin/mac/hop_native_test.odin`): **7/7 tests passed** (bar pointer/scroll exclusions & capture cancellation, lifecycle/suspend/resume/busy-teardown, caret/hit/overlay clipping, `reveal_after_edit` + failed key rejection, equal-revision `damage_requests`, abandonment retirement, combined editor + status-bar Metal readback vs absent baseline).
  - Filtered `metalview.test_pass_hook_real_encode`: **1/1 passed**.
  - Expected failure-path diagnostics in `mac-tests` and `native-status-host` correspond strictly to intentional negative-control assertions; zero Metal validation errors and zero leaks.
- **Mutations (`mutations.log`, `mutations-work/`)**: Pristine baselines passed, all 15 isolated mutants killed with expected test/fragment (11 `odin/vim_status` unit/vector/cache/lease/UTF-8 mutants, 2 `--smoke-vim` editor mutants `editor-status-stats-drop` and `editor-actual-emission-drop`, 1 pixel mutant `bar-background-fill-swap`, 1 unit mutant `editor-equal-revision-damage-drop`), and all restored copies hash-verified identical to production and passing.
- **Editor (`editor.log`, `MTL_DEBUG_LAYER=1`)**: `test:vim-route` exit `0`; `build:mac` (`-o:speed`) + three smokes exit `0` (`--smoke`: 10 steps / 11 frames; `--smoke-vim`: `uploads=11 textures=11 cells=11 leases=0 readers=0`, 24 steps / 25 frames; `--smoke-hop`: 16 steps / 18 frames).
- **Post-Publish Regressions (`.raven/vim-status-check.log`)**: All 7 unchanged regression tasks (`test:vim-route`, `test:mac`, `test:metalview`, `verify:packages`, `smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop`) exited `0` (`--smoke`: 10 steps / 12 frames; `--smoke-vim`: `uploads=11 textures=11 cells=11 leases=0 readers=0`, 24 steps / 25 frames; `--smoke-hop`: 16 steps / 18 frames).

---

## Noted Boundaries (Non-Blocking)

- `odin/vim_status/cache.qnt` uses a reduced 2-page / `maxGeneration = 3` model for tractable 100×60 exploration; full 16-page capacity, `max(u64)` exhaustion, and real Metal texture uploads are verified by `leases_test.odin`, `cache_test.odin`, `vim_status_pixels_test.odin`, and `consumer_test.odin`, while `replay_test.odin` enforces pages `2..15` stay untouched.
- `odin/vim_status/proofs/Bounds.lean` proves exact integer/rational geometry and scalar-width bounds; IEEE-754 `f32` narrowing and Odin UTF-8 decoding are verified outside Lean by `vectors.py` and `test_differential_vectors` in both debug and speed builds.
