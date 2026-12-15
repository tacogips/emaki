# Design review: drawing window layout with Gekko

**Verdict: Approved.**

## Verified basis

Independently reviewed [design.md](../../tests/drawing-layout/design.md) against:

- **Prior review and retry log**: prior `tests/drawing-layout/design-review.md`; `.raven/drawing-layout-check.log` was absent.
- **Production source, frozen reference, and all callers**: `odin/drawing_window/layout.odin` and `.raven/drawing-layout-reference/layout.odin` (both independently verified SHA-256 `9c4afd0da02cd25f626dd9283e78ebcbb919d0cba8cf3dd6eb4e02cf3c9cd354`), `host.odin`, `toolbar.odin`, `draw.odin`, `smoke.odin`, `testsupport.odin`, `app/main.odin`, `replay/main.odin`, and existing tests (`logic_test.odin`, `host_test.odin`, `diff_test.odin`, `round2_test.odin`, `gpu_test.odin`).
- **Gekko layout contract and implementation**: `vendor/gekko/layout/design.md` ("Independent acceptance fixtures"), `vendor/gekko/layout/layout.odin`, and `vendor/gekko/layout/check.py`.
- **Raven CLI, Lean auditor, and temp-path contract**: `vendor/raven/cli/lean.odin`, `vendor/raven/lean-odin/audit_axioms.py`, `scripts/odin_paths.py`, `mise.toml`, and `.agents/skills/odin-package-design/SKILL.md`.
- **Empirical toolchain and arithmetic probes (run in foreground inside disposable `.raven` scratch, cleaned on exit)**:
  - Pinned Odin `dev-2026-12-nightly:709b1cf` and Lean `4.36.0` (`mise where github:leanprover/lean4` -> `~/.local/share/mise/installs/github-leanprover-lean4/4.36.0`).
  - Dual-import compilation and execution of a driver importing both `odin/drawing_window` and `<run>/mirror/fixture/layout.odin` (single-line rename `package emaki_drawing_window` -> `package emaki_drawing_window_ref`, with symlinked `mirror/drawing` and `mirror/drawing_input`): exit `0` build and exit `0` run.
  - `odin test odin/drawing_window` in both `-debug` and `-o:speed` with `-vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true -define:ODIN_TEST_NAMES=...`: exit `0` in both modes.
  - `<lean_root>/bin/lean -DwarningAsError=true` on a `Checked.lean` file containing `example` checks and `#print axioms`: exit `0`.
  - `python3 -B scripts/odin_paths.py` with `ODIN_BUILD_ROOT` under `.raven/<run>`: exit `0`.
  - Exact combinatorics and witness verification: 136 contiguous runs, 104 distinct `L` values (`54..1082`), `1100×720` (`1` row, `toolbar_h = 76`, `canvas.h = 644`), `360×240` (`4` rows, `toolbar_h = 184`, `canvas.h = 56`), and mutant witness `nextafter(1098.0, 0.0) × 720.0` (frozen `Save` wraps to `(8, 44)` on row 2; `math.ceil(w)` keeps `Save` on row 1).

## Resolution of prior findings

1. **Prior Blocking Finding 1 (dual-import duplicate package error)**: Resolved (`design.md:163-179`). Checked-in `tests/drawing-layout/fixture/layout.odin` remains byte-for-byte unchanged (`9c4afd0da...`). The private `<run>/mirror/fixture/layout.odin` changes only line 2 to `package emaki_drawing_window_ref`, checks the original declaration and line endings, verifies byte equality with the hash-checked fixture after reversing that single line before each build, records both digests, and symlinks sibling `mirror/drawing` and `mirror/drawing_input`. Empirically confirmed to build and run cleanly under Odin `dev-2026-12`.
2. **Prior Blocking Finding 2 (Homebrew `elan` shim shadowing `lean` under `mise exec`)**: Resolved (`design.md:255-274`). Step 3 resolves `lean_root` via `mise where github:leanprover/lean4`, requires executable `<lean_root>/bin/lean` at version `4.36.0`, prepends `<lean_root>/bin` to `PATH`, sets `RAVEN_TOOL_LEAN=<lean_root>/bin/lean`, and invokes `<lean_root>/bin/lean` directly for both `Checked.lean` and `--run Adapter.lean`.
3. **Prior Non-blocking Clarifications 1–3**: All three resolved cleanly:
   - `odin test` allowlist enforcement (`design.md:275-288`) passes `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true`, matches reported test names against the fixed allowlist, checks `Finished N tests`, and rejects `No test found for the name:` even on exit 0.
   - Untagged upstream `*_test.odin` sources in `deps.json` (`design.md:249-254`) accurately account for `odin/drawing_input`, `vendor/gekko/layout`, and `vendor/gekko/{gpu,metal,paths,window}` while keeping local `odin/drawing_window` test exclusion and forbidden-subtree checks intact.
   - `host_resize_apply` short-circuiting (`design.md:214-219`) runs scale 2 then scale 1 per size, requires `!metrics_same(h.metrics, m)` before each counted resize, and checks `!h.failed`, `h.have_metrics`, matching metrics (including revision), and `layout_rev` increment by 1.

## Independent review summary

- **Gekko adapter & caller compatibility (`design.md:1-93`)**: The 21-node tree (`0..20`), scale 1, `S(d) = max(1, floor(d))`, stack-only `[21]layout.{Node,Work,Result}` storage, and exact tick-to-f64 extraction satisfy every `vendor/gekko/layout/layout.odin` validation rule (`validate_request`, `validate_nodes`, `grow = 1` on Auto-Y canvas, `wrap = true` on X-primary row, ticks `≤ 2,560,000,000 ≤ 2^32`, scale-1 pixels `≤ 10^7 ≤ 2^24`). All public APIs, raw invalid size preservation (signed zeros and quiet NaN payloads), raw residual/visibility/canvas validity formulas, `canvas_bounds` f32 conversion, and caller assumptions (`host.odin`, `toolbar.odin`, `draw.odin`, `smoke.odin`) are preserved without touching callers or introducing new state transitions.
- **Lean proofs & audit (`design.md:94-160, 255-274`)**: The 8 required theorems in `Adapter` (`floor_bounds`, `threshold_iff`, `ticks_exact`, `fit_iff`, `flow_edges`, `edge_bounds`, `visible_iff`, `residual_iff`) cover the exact rational/tick arithmetic and threshold equivalences, paired with Raven kernel replay (`audit_axioms.py axioms`), independent typed `example` + `#print axioms` checks compiled with `-DwarningAsError=true`, and keyed vector joins against Odin.
- **Differential matrix, display scales, mutation control, and `check.py` (`design.md:161-310`)**: Coverage spans dense sweeps, all 136 contiguous runs / 104 distinct `L` values, all 16 row height cutoffs with `{0, ±1/256, ±1/512, ±0.5, ±0.25}` × `{pred, exact, succ}`, domain/sub-tick/precision boundaries (including scale-2 direct Gekko `.Precision_Range` controls), hit/canvas/pointer boundaries, headless `host_resize` at both scales, zero-allocation checks on both context allocators, and the single-site `math.floor(w)` -> `math.ceil(w)` semantic mutant witness.

## Blocking findings

None.

## Non-blocking implementation notes

1. **`odin test` memory-report output format (`design.md:282-285`)**: Under pinned Odin `dev-2026-12`, `-define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true` logs to `stderr` with the header `:: [package.test_name]`, while each per-test line omits the square brackets (e.g. `:: emaki_drawing_window.test_layout_default_single_row`). Parse `stderr` for the unbracketed `:: emaki_drawing_window.<name>` lines in `check.py`.
2. **Isolated production copy symlinks (`design.md:292-302`)**: When staging clean and mutated isolated copies of `odin/drawing_window` under `<run>`, ensure sibling relative imports (`../drawing`, `../drawing_input`, `../drawing_view`, `../rich_codec`, `../../vendor`) resolve cleanly just as in the checkout tree so the isolated comparison builds identically.
