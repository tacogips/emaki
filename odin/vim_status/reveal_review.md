# Review: `odin/vim_status` and Native Bar Integration

**Verdict: APPROVED (`approved: true`)**

Independently inspected `.riela/workflows/vim-status/README.md`, Rust reference `6937479` (`crates/emaki-gpui/src/kit/vim_status.rs`), production and test code under `odin/vim_status/`, `odin/mac/`, and `odin/metalview/`, git scope relative to base `d1d2271`, plus the fresh verification log `.raven/vim-status-check.log` and published evidence directory `.raven/vim-status.y7m5h0in/` (`manifest.json`, all 10 stage logs, 111 replay traces, and 23 mutation artifact logs).

---

## Verified Changes Since Prior Checkpoint (`a0ef648`)

1. **Equal-revision damage oracle & mutation control (`odin/mac/host.odin`, `odin/mac/vim_native.odin`, `odin/mac/hop_native_test.odin`, `odin/vim_status/mutation_check.py`, `odin/vim_status/test_check.py`):**
   - `Host.damage_requests` (`odin/mac/host.odin:176, 342-344`) increments directly inside `request_damage(h)` (`if !h.failed { h.damage_requests += 1 }`); the detached `vim_damage_requests` counter is gone.
   - `test_native_vim_status_equal_revision_damage` (`odin/mac/hop_native_test.odin:1077-1097`) asserts `h.damage_requests > before` across `d` (Normal -> Operator_Pending) and Escape (Operator_Pending -> Normal) at an unchanged document revision.
   - `editor-equal-revision-damage-drop` (`odin/vim_status/mutation_check.py:94-100`) gates only the production `request_damage(h)` call in `odin/mac/vim_native.odin:197` on `d.rev_after != d.rev_before`; fresh artifact `.raven/vim-status.y7m5h0in/mutations-work/mac-copy/unit-mutant-editor-equal-revision-damage-drop.log` confirms both assertions fail (`0 -> 0`, exit `1`) and pass on baseline and restored runs.

2. **`badge_text` role-color ink oracle (`odin/mac/vim_status_pixels_test.odin`, `odin/vim_status/test_check.py`):**
   - `test_vim_status_bar_pixels_roles_and_gaps` (`odin/mac/vim_status_pixels_test.odin:741-744`) asserts `bfill > 0 && bink > 0` for `vspx_cell_counts(bimg, 800, badge.scissor, theme.badge_bg, theme.badge_text)`, guarded in `odin/vim_status/test_check.py:205-207` and passing under `MTL_DEBUG_LAYER=1` in `.raven/vim-status.y7m5h0in/native.log`.

3. **Reveal-after-edit test hardening (`odin/mac/hop_native_test.odin:1183-1216`):**
   - Loads a 40-line document, resets scroll to `0`, suspends, commits `"x"` natively via `insertText:replacementRange:` (asserting length `+1` with scroll still `0`), then resumes and confirms `reveal_after_edit` scrolls to the caret (`scroll_top > 0`).

4. **Editor stage single-build optimization (`odin/vim_status/check.py`, `odin/vim_status/test_check.py`):**
   - `editor_commands()` (`odin/vim_status/check.py:139-151`) runs `mise run test:vim-route`, builds `.raven/emaki` once via `mise run build:mac` (600s timeout), and runs the three smoke commands (`--smoke`, `--smoke-vim`, `--smoke-hop`) with wrappers pinned byte-identical to `mise.toml` (guarded by `test_check.py:47-68`) under `MTL_DEBUG_LAYER=1`.

---

## Verified Evidence & Acceptance Gates

- **Scope & boundaries:** Changes since base `d1d2271` are scoped to `odin/vim_status/`, `odin/mac/`, the minimal generic pass hook in `odin/metalview/`, and the pre-existing `.riela/workflows/vim-status/` workflow files. No edits under `vendor/`, no Rust/dependency/parity-checklist edits, `0` remaining native GPU references outside `vendor/gekko`. `odin/vim_status/consumer` dependency closure has no `odin/mac` dependency (`odin/document`, `odin/vim`, `odin/vim_status`, `odin/vim_status/consumer`, `vendor/gekko/{atlas,gpu,metal,text}`).
- **Feature parity & presentation contract:** Public `line(vim.Snapshot) -> Line` borrows snapshot slices cleanly without heap churn; `write_left` is atomic; `default_theme()` matches Rust `VimStatusTheme::default()`; single-pass Gekko rendering via `metalview` pass hook preserves non-Vim rendering, window title/save/feedback, shared-seam bottom reservation, narrow/non-ASCII/long prompt suffix anchoring, `Too_Large` shrinking/fallback, bounded cache/lease ownership (16 pages, 32 MiB texels, 4 slots), zero churn on unchanged frames, and editor/gutter/selection/caret/scroll/hit-test/Hop/IME agreement.
- **Fresh integrated publication (`.raven/vim-status-check.log`, `.raven/vim-status.y7m5h0in/manifest.json`):**
  - `mise run build:port-raven`: exit `0`.
  - `odin/vim_status/check.py`: exit `0`, atomic `manifest.json` under non-symlink `.raven/vim-status.y7m5h0in` with `complete: true`, `failures: []`, `skipped: []`, exact 10 stage keys (`lean`, `vectors`, `quint`, `replay`, `debug`, `speed`, `deps`, `native`, `mutations`, `editor`) mapped to 10 distinct nonempty regular relative logs, all command and stage statuses `0`.
  - Zero fingerprint drift verified at review start across all 4,442 hashed inputs in `inputs_sha256` (`missing: []`, `changed: []`), pinned Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0`.
  - **Lean (`lean.log`):** `Bounds.lean` verified (`212 declarations, 170 theorems`, only `propext`/`Classical.choice`/`Quot.sound`).
  - **Vectors (`vectors.log`):** `vectors.py --check` ok; `test_differential_vectors` passed in `-o:none` and `-o:speed` with memory tracking.
  - **Quint & Replay (`quint.log`, `replay.log`):** `cache.qnt` 11 directed witnesses + 100×60 simulated traces (seed `12345`, Rust backend) verified; all 111 generated ITF traces (11 directed + 100 random) plus embedded directed and altered-trace rejection controls replayed against production in `-o:none` and `-o:speed`.
  - **Debug & Speed (`debug.log`, `speed.log`):** 23 package tests + 24 standalone consumer tests + standalone executable passed in both builds with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
  - **Deps (`deps.log`):** `test_check.py` (8/8 OK), `deps.py odin/vim_status/consumer`, and `verify:packages` (`0` native GPU references) all exit `0`.
  - **Native (`native.log`, `MTL_DEBUG_LAYER=1`):** `test:mac`, `test:metalview`, 11/11 GPU pixel/mask/scale/stress/role tests, 7/7 native host integration tests, and `metalview.test_pass_hook_real_encode` passed with zero leaks and zero Metal validation errors.
  - **Mutations (`mutations.log`):** Baseline passed, all 15 isolated mutants (11 `vim_status` unit/vector/cache/lease/UTF-8, 2 `--smoke-vim` editor, 1 GPU pixel fill-swap, 1 equal-revision damage unit) killed with exact expected fragments, restored sources hash-identical and passing.
  - **Editor (`editor.log`, `MTL_DEBUG_LAYER=1`):** `test:vim-route`, `build:mac`, `--smoke` (10 steps / 11 frames), `--smoke-vim` (`uploads=11 textures=11 cells=11 leases=0 readers=0`, 24 steps / 25 frames), and `--smoke-hop` (16 steps / 18 frames) all exit `0`.
- **Post-publish regression suite (`.raven/vim-status-check.log`):** All 7 regression tasks (`test:vim-route`, `test:mac`, `test:metalview`, `verify:packages`, `smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop`) exited `0`.
