# Design Review: `odin/list_nav` (Revision 2)

## Verdict

**APPROVED (`approved: true`)**

Independently verified the revised `odin/list_nav/design.md` against:
- **Frozen Rust source and pinned Git history:** Confirmed `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/list_nav.rs` (blob `b1c778884b19f4746292d48e278efb0ca03fce3`) is byte-identical (`cmp` exit 0) to `.riela/workflows/list-nav/list_nav.rs.in`, with both matching SHA-256 `dbebf0db817f0b320bee16ea5a70fa4a716bd6f59117e4335328ce00709b417c`. Verified all 11 key, 7 step, and 7 activation upstream test assertions against the design tables.
- **Real Bukko callers:** Verified call-site mappings against `../bukko/odin/library/actions.odin`, `../bukko/odin/search_panel/select.odin`, `../bukko/odin/search_panel/panel.odin`, and `../bukko/odin/search_panel/Panel.lean`.
- **Pinned toolchain and repository infrastructure:**
  - Odin `dev-2026-12-nightly:709b1cf`, Rust `1.100.1 (20ddd0171 2026-11-25)`, Lean `4.36.0`, Quint `0.35.0`, executable `$HOME/.quint/rust-evaluator-v0.8.0/quint_evaluator`, and `.raven/raven`.
  - Confirmed `odin check vendor/raven/quint-odin -no-entry-point -vet` exits 0 cleanly, `.agents/skills/odin-package-design/scripts/deps.py` prints exact relative repository directory sets for both library and `package main` entries, `otool -L` on a pure Odin binary links only `/usr/lib/libSystem.B.dylib`, `scripts/odin_paths.py` honors `ODIN_BUILD_ROOT` without writing to `$HOME`, and `vendor/raven/cli/{lean,quint}.odin` + `lean-odin/audit_axioms.py` + `quint-odin/shrink.py` match the specified invocations.

---

## Resolution of Prior Review Findings

All three blocking findings and all four non-blocking clarifications from the prior review are resolved cleanly:

1. **Package-scoped gate (`design.md` lines 246–248):** `check.py` is strictly scoped to `odin/list_nav` and explicitly prohibited from invoking repository-wide `mise run test` or rebuilding `.raven/raven`.
2. **Scoped regression storage (`design.md` lines 230–232):** Confirmed minimized Quint regressions are restricted to `odin/list_nav/tests/`, never repository-root `tests/`.
3. **Production-only mutation controls (`design.md` lines 250–266):** Every control patches a single condition in an isolated copy of production `list_nav.odin` (with source-list confirmation that the mutant replaces the original), splits the Enter and vertical-arrow modifier rules into distinct controls, and targets `!matches` in `activation_target_flags` against the same-text outdated replay trace—7 crisp, non-overlapping controls total.
4. **Clarifications incorporated:**
   - Pure `ListNav.lean` audited via `.raven/raven lean prove` plus separate `Oracle.lean` driver reading `$run/olean/ListNav.olean` with native `int_bits` (`design.md` lines 161–190).
   - Explicit Quint `init` state (`fresh = false`, `visible = 0`), `activation_target_flags` / `activation_target` cross-check when `fresh == true`, relative `replay/` imports (`".."` and `"../../../vendor/raven/quint-odin"`), direct `quint test` / `quint run --backend rust --out-itf <run>/...`, and `shrink.py`-compatible diagnostics (`design.md` lines 194–232).
   - Exact `deps.py` directory-set equality (`{"odin/list_nav"}` and `{"odin/list_nav", "odin/list_nav/consumer"}`), zero-import check on `list_nav.odin`, and `otool -L` single-dylib verification (`/usr/lib/libSystem.B.dylib`) (`design.md` lines 149–157).
   - `HOME` preserved for offline `$HOME/.quint/rust-evaluator-v0.8.0/quint_evaluator` preflight, `ODIN_BUILD_ROOT` under `.raven` before `scripts/odin_paths.py`, and explicit `-C overflow-checks=on` on `rustc` (`design.md` lines 126, 238–245).

---

## Independent Verification Summary

- **API and ownership:** Compact, zero-import, allocation-free, `"contextless"` four-procedure API (`list_key`, `step_index`, `activation_target`, `activation_target_flags`) with `Key` and `Command` enums and `Maybe(int)` / `(index: int, ok: bool)`. Cleanly distinguishes `.Pass`, claimed/no-target `(0, false)`, and bounded valid target `(index, true)`.
- **Arithmetic and semantics:** Total signed `step_index` guards `n <= 0`, `current` absent or `< 0`, `i >= n`, `i == last` (forward), and `i == 0` (backward) prior to any addition/subtraction, eliminating signed overflow at `min(int)`/`max(int)` and repairing stale-high upward steps (e.g., `9` up at `n = 3` -> `2`). Matches Rust on all valid inputs and matches `bukko/odin/search_panel/select.odin:select_step` across all signed `int` inputs.
- **Call-site fit:** Preserves host ownership of normalization, stale-generation checks, focus, horizontal arrows, reveal limits, open commands, and `.Stale` error reporting in both `bukko/odin/library/actions.odin` and `bukko/odin/search_panel/panel.odin`.
- **Implementation note (non-blocking):** In `replay/`, exit specifically with status `1` (not an arbitrary nonzero code) on step divergence, as `quint-odin/shrink.py:209` requires `returncode == 1` alongside `<path> step <n> action <name> [kind <KIND>]` on stderr.
