# Page Catalog Design Review

## Verdict

**APPROVED (`approved: true`)**

Independently reviewed the revised `odin/page_catalog/design.md` (447 lines) against:
- Frozen Rust sources `.raven/reference/page-catalog/{catalog_grid,catalog_view}.rs` and baseline `6937479572a8e8fa83aecd514469fa73a44d409d` callers (`crates/emaki-pdf-gpui/src/embed.rs`, `crates/emaki-gpui/src/app.rs`).
- Existing Odin packages `odin/page/{coords,model}.odin`, `odin/pdf_viewport/pdf_viewport.odin`, `odin/lasso/{controller.odin,replay/main.odin}`, `ODIN-PACKAGES.md`, and `.agents/skills/odin-package-design/{SKILL.md,scripts/deps.py}`.
- Pinned toolchain and Raven infrastructure directly verified on this host: Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, Quint `0.35.0` (`$HOME/.quint/rust-evaluator-v0.8.0/quint_evaluator`), `vendor/raven/cli/{lean,quint}.odin`, `vendor/raven/lean-odin/audit_axioms.py`, `vendor/raven/quint-odin/{driver.odin,shrink.py}`, and `scripts/odin_paths.py`.

All five blocking findings from the previous review have been completely resolved, and direct numerical and toolchain checks confirm the revised contract is mathematically sound, unambiguous, and ready for implementation.

---

## Resolution of Previous Blocking Findings

1. **Zero-gap seam rounding crack and post-translation collapse (`design.md` lines 111–133, 277–286):**
   - Resolved. `page_rect` defines zero-gap cell far edges directly as `nx` / `ny` and assigns cell endpoints directly on full axes, eliminating the 5-ULP seam crack (`card = 121`, `gap = 0`, `scroll_y = 1000.3`, `aspect = 0.75`, row `6`).
   - Verified numerically across all integer card widths `[120..360]` and representative fractional widths that `aspect = 0.75` produces full axes on both width and height (`fit_w == card`, `fit_h == cell_h`), so adjacent zero-gap rows share `row[r].bottom == row[r+1].top == Y(r+1)` exactly.
   - Post-translation finiteness and strict-ordering checks (`rect.left < rect.right && rect.top < rect.bottom`) now run after translation and cell intersection, rejecting collapsed rectangles (verified for `120 x 160`, `aspect = 1e16`, `scroll_y = 1e12` where local `top = 80.0 < bottom = 80.00000000000001` collapses to `-999999999920.0` after translation).

2. **O(1) public hit/down entry points for large documents and lazy `Page_Source` callers (`design.md` lines 58–79, 176–177, 223, 227–230, 272–276):**
   - Resolved. Exposes `hit_candidate(l, p) -> (u32, bool)`, `page_hit(l, id, aspect, p) -> (Hit, bool)`, and `on_down_aspect(g, l, p, aspect) -> Outcome` alongside the parity slice wrappers `catalog_hit` and `on_down`.
   - Candidate recomputation and equality check in `page_hit` prevent double-hitting adjacent zero-gap seams, and the `2^32 - 1` page regression directly exercises the public lazy API without an `O(n)` aspect slice.

3. **Public API signatures, `Outcome.serial`/`Reason`, owner atomicity, and query domains (`design.md` lines 30–89, 156–163, 170–242):**
   - Resolved. All range, geometry, wheel, and gesture signatures and return domains are explicitly specified.
   - `Outcome.serial` and the complete 14-variant `Reason` enum are tabulated across every `(kind, source)` combination with explicit per-operation precedence (owner check -> retire on down -> layout/doc/aspect-count/point -> hit -> serial/capacity; idle/stale serial before point on move/up; nonfinite point before frame change and before full buffer).
   - `gesture_init` self-pointer check (`self == nil` or `self == g`), failed-init atomicity (leaving live captures untouched), copied/nil/uninitialized owner rejection (`Invalid/Uninitialized`, `(State{}, false)`), and `last_serial` reset on reinit vs preservation on setters are unambiguous.
   - Intentional corrections (`f64`, safe fit branch, seam/edge correction, viewport clipping of down, `grid_metrics(width <= 0)` rejection, `to_norm` nonfinite rejection, checked arithmetic, stale-activation fixes) are cleanly separated from Rust parity.

4. **Lean signed normalization and pure-vs-IO Lean isolation (`design.md` lines 288–340):**
   - Resolved. Normalization saturation is modeled over signed `Int` (`sat(z) = max 0 (min 10000 z)`) with nonvacuous proofs for both bounds, identity inside, and both outside-unit saturation branches. Verified numerically across all 1,029 dyadic values `k in {-1024, -1} U {0..1024} U {1025, 2048}` that `sat(floor(k * 10000 / 1024))` matches `to_norm(k / 1024)` identically.
   - `proofs/Verified.lean` is strictly pure (audited via `.raven/raven lean prove`), and `proofs/Oracle.lean` runs against an isolated per-run `.olean` directory. Verified directly on Lean `4.36.0` that both `LEAN_PATH="$run/olean" lean --root=... -DwarningAsError=true -o "$run/olean/Verified.olean" ...` and `LEAN_PATH="$run/olean" lean --run ...` succeed with replaced `LEAN_PATH`.

5. **Verification gate flags, `HOME` preservation, staged-mutant layout, and path scoping (`design.md` lines 248–255, 372–447):**
   - Resolved. Specifies `-vet`, `-debug -o:none` and `-o:speed`, both with `-define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, forbidding `-disable-assert` and `-no-bounds-check`, plus a counting allocator check on hot paths.
   - Preserves `HOME` while setting `ODIN_BUILD_ROOT` under `.raven` before `scripts/odin_paths.py`, preflights pinned `.raven/raven` and `$HOME/.quint/rust-evaluator-v0.8.0/quint_evaluator`, and scopes `TMPDIR`/`TMP`/`TEMP` to the per-run temp dir.
   - Specifies the exact staged mutant layout (`S/odin/page_catalog` copy with read-only symlinks `S/odin/page` and `S/vendor/raven`) and `-export-dependencies:json` canonical path + hash verification.
   - Scopes minimized regressions to `odin/page_catalog/tests/` and keeps `check.py` strictly package-scoped (no `.raven/raven` rebuild, no repository-wide `mise run test`).
   - Verified directly on this host that `odin build odin/lasso/replay -vet` exits `0` (`vendor/raven/quint-odin` vets cleanly) and all `quint test` / `deps.py` flags match the pinned tools.

---

## Blocking Findings

None.

---

## Non-Blocking Implementation Notes

1. **Range-check float quotients before integer casts under large `scroll_y`:** With `scroll_y` near `2^52` and small `rows` (e.g., `rows = 10`, `dy = 160`, `scroll_y = 2^52 - 100`), `floor((y + scroll_y) / dy)` exceeds `max(u32)`. In `hit_candidate`, reject `est_row > f64(rows)` (and `est_col > f64(cols)`) in `f64` before casting to `u64`/`u32`, while still allowing exact `est == f64(rows)` / `f64(cols)` as the one-past candidate for downward seam correction.
2. **Signed-zero canonicalization:** Canonicalize `-0.0` to `+0.0` when clamping `gap` and `scroll_y` to `>= 0` (e.g., `if v <= 0 { v = 0 }`) so stored `Grid_Metrics` and `Viewport` values stay clean while preserving IEEE equality semantics on revalidation.
3. **Lean signed floor division:** In Lean 4, `Int.ediv` (`/`) and `Int.fdiv` are identical for positive divisors (`1024 > 0`) on both negative and nonnegative dividends; keeping `1024` explicitly positive ensures Lean's normalization formula matches signed floor division directly.
