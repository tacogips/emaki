# Review: Gekko layout in `odin/drawing_window`

**Verdict: Approved (`approved: true`).**

All requirements in the task prompt, [design.md](design.md), [design-review.md](design-review.md), and the Emaki client acceptance section of [vendor/gekko/layout/design.md](../../vendor/gekko/layout/design.md) are satisfied, and both prior blocking review findings are completely resolved and backed by a fresh, complete, fail-closed verification run.

## Scope, diff, and freshness audit

- **Allowed diff scope**: Verified via `git status --short -- odin/drawing_window tests/drawing-layout` and `git diff --stat -- odin/drawing_window`. Only [odin/drawing_window/layout.odin](../../odin/drawing_window/layout.odin) (modified), [odin/drawing_window/layout_gekko_test.odin](../../odin/drawing_window/layout_gekko_test.odin) (new `#+test` sibling), and `tests/drawing-layout/` (`Adapter.lean`, `check.py`, `compare/main.odin`, `fixture/layout.odin`, `design.md`, `design-review.md`, `implementation.md`, `tests.md`, `review.md`) were changed. No callers, existing tests, workflows, or dependencies were modified.
- **Frozen reference & fixture integrity**: Both .raven/drawing-layout-reference/layout.odin and [tests/drawing-layout/fixture/layout.odin](fixture/layout.odin) independently hash to SHA-256 `9c4afd0da02cd25f626dd9283e78ebcbb919d0cba8cf3dd6eb4e02cf3c9cd354`. `check.py` validates the checked-in fixture directly without requiring `.raven` or git history.
- **Freshness & staged byte identity**: .raven/drawing-layout-check.log publishes `log=.raven/drawing-layout-00uwjick/check.log` and `status=0` (`2026-12-16 00:52:17`, elapsed `477.2s`, `AGGREGATE EXIT 0`), strictly newer than every workspace source file (latest edit `tests/drawing-layout/tests.md` at `00:44:09`, code edits at `00:43:19`). Verified byte-for-byte SHA-256 identity between the workspace and staged copies in `.raven/drawing-layout-00uwjick/`:
  - `odin/drawing_window/layout.odin`: `7b4cdc8b891c82a0ea1cc41be84807181e1d666505128f563bfa02dff8829918`
  - `odin/drawing_window/layout_gekko_test.odin`: `e4b79e6e0eec8a3f111e845ce97e2431f72bd6f834f85fa1e0ea29ff3c3ae9a5`
  - `tests/drawing-layout/Adapter.lean`: `97dc497b08f3555d8c883ba5a8b4e1fb62058dafbb2cfb4afe5c50d4396eb26b`
  - `tests/drawing-layout/compare/main.odin`: `add276148f985fb8266ae41633638fcd2762b4ae3891cddfcfb134bce39329dd`
- **Temp cleanup**: Confirmed `.raven/drawing-layout-00uwjick/build/emaki-93dde711cb38/` has no leftover `run.*` scratch directory and all evidence remains under `.raven/`.

## Resolution of prior blocking findings

1. **Prior Blocking Finding 1 (8 omitted reachable height thresholds) — Resolved**:
   - `DIRECTED_WIDTHS` is expanded to `{1100, 1098, 700, 500, 360, 280, 240, 200, 180, 166, 160, 150, 138, 132, 64}` consistently across [tests/drawing-layout/compare/main.odin](compare/main.odin#L301), [tests/drawing-layout/Adapter.lean](Adapter.lean#L272), and [tests/drawing-layout/check.py](check.py#L115-L116).
   - Independently verified that the 16 Emaki control widths reach exactly the 14 row counts `{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 15, 16}` (`r = 13, 14` are unreachable) and that `DIRECTED_WIDTHS` hits every one of them.
   - Confirmed in 14-compare-checkout.stdout and 17-compare-isolated.stdout that `HEIGHT` reports `canvas_invalid=28 canvas_valid=26` for `rows=1`, `canvas_invalid=14 canvas_valid=13` for each of `rows ∈ {2..12, 15, 16}`, and `0/0` for unreachable `rows=13, 14`.
   - Confirmed `check.py` fails closed unless the reached row set equals `REACHABLE_ROWS` and both sides are positive in both `gate_compare` ([check.py](check.py#L557-L565)) and `gate_join` ([check.py](check.py#L628-L629), [L649-L650](check.py#L649-L650)). Independently verified `.raven/drawing-layout-00uwjick/vectors.lean.txt` covers `{0, 1}` on all 14 reachable rows.

2. **Prior Blocking Finding 2 (2 skipped scale-1 display comparisons) — Resolved**:
   - [tests/drawing-layout/compare/main.odin](compare/main.odin#L440-L494) (`display_group`) now frees the failed host after `scale == 2` on controller-refused sizes and creates a fresh `host_make_demo(false)` for `scale == 1`, executing `host_resize`, layout and hit comparisons, `display.failed`, stored metrics, `layout_rev`, and cross-scale `at_two == stored` at both scales while gating only controller-bounds checks on `!refused`. The manual `cur.cases += 1` inflation is removed.
   - [tests/drawing-layout/check.py](check.py#L554-L556) removes the `DISPLAY_REFUSED_SIZES` skip allowance and fails closed unless `display_skipped == 0` and `display_resizes == 36`.
   - Confirmed in 14-compare-checkout.stdout and 17-compare-isolated.stdout: `GROUP name=display cases=36 checks=239818 hit_checks=39132 mismatches=0` and `TOTAL groups=8 cases=31825 mismatches=0 display_resizes=36 display_skipped=0` (with `+2,174` real hit checks from the two previously skipped scale-1 cases).

## Gate-by-gate verification audit (`.raven/drawing-layout-00uwjick/check.log`)

| Gate | Result | Verified evidence |
| --- | --- | --- |
| `sources` | PASS | Direct `import layout "../../vendor/gekko/layout"`, 21-node stack arrays (`Node`, `Work`, `Result`), `layout.update`/`view`/`publication_make`, single `math.floor(w)` and `math.floor(h)` sites, zero allocators/package state, `#+test` sibling with 9 matching test names, fixture SHA-256 verified. |
| `dependencies` | PASS | `deps.json` closure = 76 repo files containing `vendor/gekko/layout/layout.odin` and `odin/drawing_window/layout.odin`; 0 local `odin/drawing_window/*_test.odin`; 0 forbidden subtrees (`scene`, `bench`, `replay`, `ui`, `gputest`, `tests`); 20 upstream untagged tests logged in `upstream-untagged-tests.txt`. |
| `lean-proofs` | PASS | Lean `4.36.0` via `mise where`, `raven lean prove`, `raven lean audit`, `lean-odin/audit_axioms.py axioms` (91 decls, 43 theorems), independent typed `example` + `#print axioms` compiled with `-DwarningAsError=true` covering all 8 required theorems (`floor_bounds`, `threshold_iff`, `ticks_exact`, `fit_iff`, `flow_edges`, `edge_bounds`, `visible_iff`, `residual_iff`), axioms restricted to `[Classical.choice, Quot.sound, propext]`, `lean --run` emitting 11,889 exact binary64 keyed vectors (independently verified all 3,963 `p/c/s` triples match IEEE-754 `nextafter` with 0 discrepancies). |
| `native-tests-debug` | PASS | 16/16 allowlisted tests with `-vet -debug` and memory tracking (`0B/0B (0/0)` on all 13 pure layout tests including `test_gekko_zero_allocation` with positive control; `0B/5.61KiB (5/5)` zero-leak on all 3 host resize tests). |
| `native-tests-speed` | PASS | 16/16 allowlisted tests with `-vet -o:speed` and identical zero-leak memory profile. |
| `frozen-compare-checkout` | PASS | 8 groups, `31,825` cases, `5,310,735` bit-exact checks, `190,225` hit/pointer checks, `36` display resizes (`0` skipped), all 14 reachable height thresholds exercised on both sides, `0` mismatches. |
| `lean-odin-join` | PASS | `11,889` exact keys joined (`11,886` valid, `3` invalid at `succ(1e7)`), `190,176` cell checks, exact `canvas.h` and `status.w` bits, both canvas sides exercised on all 14 reachable rows, `0` mismatches. |
| `frozen-compare-isolated` | PASS | Clean isolated copy matches checkout identically (`31,825` cases, `5,310,735` checks, `190,225` hits, `0` mismatches). |
| `semantic-mutant` | PASS | Single-line diff `math.floor(w)` -> `math.ceil(w)` verified in isolated copy; compiled cleanly; caught on predicted witness `pred(1098) x 720` (`field=cell.x index=15 expected=8.0 actual=1036.0`) in both witness-only (`98` mismatches) and full compare (`21,538` mismatches). |
| `semantic-mutant-height` | PASS | Single-line diff `canvas_h := h - l.toolbar_h` -> `canvas_h := math.floor(h) - l.toolbar_h` verified in isolated copy (and independently confirmed all other files in `mutant-h/odin/drawing_window` are byte-identical); compiled cleanly; caught in full compare at `height_decisions case=3 w=1100 h=nextup(76) field=canvas.h` (`8,076` mismatches). |

## Non-blocking observations

1. **Diagnostic check order (`odin/drawing_window/layout.odin:215-219`)**: `layout.view(pub)` is called one line before checking `diag.code != .None`. Because `pub` is freshly zero-initialized and `placed` is unused on early return, this is safe, though checking `diag.code != .None` first would follow `design.md:31-32` literally.
2. **Scale-2 direct Gekko control (`odin/drawing_window/layout_gekko_test.odin:275, 294`)**: `test_gekko_precision_controls` tests `8388608`, `8388609`, and `1e7` (matching `design.md:207`); testing `8388608.5` (one full 2x device pixel past `2^23`) and preservation of a prior `pub.used == 1` publication would tighten it further.
3. **Height mutant check parity (`tests/drawing-layout/check.py:695-720`)**: `gate_mutant_height` could additionally assert byte-equality of sibling files and pin the expected `canvas.h` field in code to match `gate_mutant` (both were verified directly on the `.raven/drawing-layout-00uwjick/mutant-h` evidence).

## Blocking findings

None.
