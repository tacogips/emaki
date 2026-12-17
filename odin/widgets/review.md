# Emaki Widgets Implementation & Verification Review

## Verdict

**APPROVED (`approved: true`)**

Independent audit of the implementation, proofs, tests, verification gate, and fresh command logs in `.raven/widgets-workflow.log` and `.raven/widgets.gu5g_qbg` confirms that all requirements in `.riela/workflows/widgets/README.md` and `odin/widgets/design.md` (and all prior review findings) are satisfied with complete, fresh, verifiable evidence and zero blocking defects or optimization regressions.

## Resolution of Prior Review Findings

- **Prior F1 — Multi-upload atlas page-overflow control (`design.md:184`)**: **Resolved.** `odin/widgets/example/frame_test.odin:41-45` publishes a valid `"日本語 Label"` frame, then invokes `paint.update` with two distinct items (`"first"` followed by 64 `'W'` characters at 100 pt) so the first label uploads into the spare slot's 4096×4096 atlas page before the second overflows the shelf. The test verifies `.Capacity`, unchanged `paint.inspect(&v)`, `last_update_work(&v).rasters == 2`, `last_update_work(&v).atlas_uploads > 0`, intact BGRA readback of the live slot (`fill > 300`, `ink > 30`, `leaks == 0`), and subsequent reuse of the spare slot and clean teardown across both `scale = 1` and `scale = 2` (`debug.log`, `speed.log`, `native.log`).
- **Prior F2 — Pre-pin and post-pin encode failure / abandoned-encoding controls (`design.md:131, 139, 184`)**: **Resolved.** `odin/widgets/paint/view.odin:40-44` and `odin/widgets/paint/frame.odin:237-259` add `@(private) encode_failpoint` strictly within `when #config(WIDGETS_TEST_HOOKS, false)` covering pre-pin fill upload (`1`, setting `d.upload_failed = true`), pre-pin `atlas.preflight` (`2`), post-pin `shapes.emit` (`3`), and post-pin `atlas.emit_prepared` (`4`). `odin/widgets/paint/encode_failures_test.odin:11-77` exercises all four failpoints on real Metal hardware, verifying zero ticket / unpinned state and `retry_work.fill_uploads == 1` on point 1, nonzero ticket / pinned `.Busy` / `.Invalid_Ticket` / allowed `event` / clean retirement on points 3–4, and subsequent `encode`, `update`, and `close` recovery. `odin/widgets/check.py:183-184` enforces `>= 15` passing paint tests in the hook-enabled run, and `odin/widgets/check_test.py:14-28, 194-216` verifies rejection at 14 and acceptance at 15 (`deps.log`).
- **Prior F3 — Documentation alignment (`implementation.md`, `tests.md`)**: **Resolved.** Both handoff documents now accurately reflect the implemented controls (`>= 15` hook-enabled paint tests, 13 ordinary + 2 hook-only paint tests, multi-upload atlas overflow, encode failure/retirement controls, and package-summary negative controls) without unverified passing claims or stale omissions; the pending verification checks they noted before the verify step were executed and verified in the fresh run below.

## Independent Fresh Evidence Audit

All files under `odin/widgets/` have modification times at or before `2026-12-17 22:38:23` (code at or before `22:38:15`). The verification node ran strictly afterward (`debug.log` first test started `13:38:39` UTC / `22:38:39` local; `manifest.json` written `22:47:03`; `mise run test:decor` ran `22:47:05`–`22:47:36`). No files outside `odin/widgets/` were modified.

### Workflow Transcript (`.raven/widgets-workflow.log`)
- `mise run build:port-raven`: `exit 0`
- `mise exec -- python -B odin/widgets/check.py` (with `RIELA_WIDGET_EVIDENCE=.raven/widgets.gu5g_qbg`): `exit 0`
- `mise run test:decor`: `exit 0` — 52 Odin tests passed (`25.636ms`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), `Decor.lean` axiom audit ok (`174 declarations, 95 theorems`), `decor.qnt` checked and 100 traces replayed (`leaks=0 bad_frees=0`).

### Stage Evidence (`widgets.gu5g_qbg/manifest.json`)
`manifest.json` reports `complete: true`, `failures: []`, `skipped: []`, and maps the exact 10 required stages to distinct, nonempty UTF-8 transcripts with matching `cwd`/`log` headers and paired `command:` / `exit status: 0` records. A full scan of all 10 stage logs found zero Metal validation diagnostics, memory leaks, bad frees, warnings, panics, or skipped tests:

1. **`debug.log` & `speed.log`**:
   - `odin/widgets`: **64 tests** passed in both modes (`41.934ms` debug, `9.086ms` speed), matching the 64 `@(test)` procedures in `odin/widgets/*_test.odin`.
   - `odin/widgets/paint`: **13 tests** passed in both modes (`139.558ms` debug, `195.732ms` speed) with `MTL_DEBUG_LAYER=1`, matching the 13 non-hook `@(test)` procedures in `odin/widgets/paint/*_test.odin`.
   - `odin/widgets/example` executable: passed in both modes with `MTL_DEBUG_LAYER=1`, printing `verified independent painted drawing and playback rows` and `external widget interaction example passed`.
   - `odin/widgets/example` tests: **5 tests** passed in both modes (`773.013ms` debug, `441.212ms` speed, `ODIN_TEST_INLINE=true`, `MTL_DEBUG_LAYER=1`), matching the 5 `@(test)` procedures in `odin/widgets/example/*_test.odin`.
2. **`lean.log`**:
   - `Verified.lean` passed `prove`, `audit`, and `olean` (`369 declarations, 182 theorems`, only `propext`/`Classical.choice`/`Quot.sound`; `lean-olean/Verified.olean` = 2,723,456 bytes), with explicit `#print axioms` output for all 41 named theorems (`24` `Widgets`, `8` `Widgets.History`, `9` `Widgets.Row`).
   - `Oracle.lean` passed `-DwarningAsError=true` and `audit_axioms.py defs` (`5 declarations`, standard axioms only).
3. **`vectors.log`**:
   - `Oracle.lean` produced `1,584` keyed vectors (`oracle.txt`, `inputs.txt`, `none.txt`, `speed.txt` each 1,584 lines); inputs-only compiled Odin matched all `1,584` rows in both `-o:none` and `-o:speed`.
4. **`quint.log`**:
   - `widgets.qnt` typechecked (`exit 0`), 21 Rust-backend directed tests passed (`2904ms`), and `export_traces.py` exported **221** `.itf.json` traces (21 directed + 200 random across seeds `4701` and `4702`).
5. **`replay.log`**:
   - Both default `.raven/raven quint replay` and `-o:speed` `widget-replay` matched all 221 traces (`steps=8140 activations=116 leaks=0 bad_frees=0`).
   - Both negative replay controls failed at the exact expected step and field (`edge` step 3 `Snapshot.hot: expected 7 actual 0`; `staleRelease` step 4 `Result.fired: expected true actual false`).
6. **`deps.log`**:
   - Exact `deps.py` closures verified for `odin/widgets` (2 dirs), `odin/widgets/paint` (10 dirs), and `odin/widgets/example` (13 dirs).
   - `tests/gpu_boundary.py`: `0` native GPU references outside Gekko.
   - `odin/widgets/test_directives.py`: **17** widget test files with `#+test` before `package`.
   - `odin/widgets/test_imports.py`: production direct import audit passed.
   - `odin/widgets/check_test.py`: **41 tests** passed (`25.982s`), including hook-suite floor (`14` rejected, `15` accepted) and package-summary negative controls.
   - `odin/widgets/tests/dependencies.py`: negative external probes (`build_scene`, `prepare_slot`, `test_failpoint`), same-package hook probe (absent by default, declared under `-define:WIDGETS_TEST_HOOKS=true`), and `otool -L` + runtime checks for `state`, `view`, and `example` in `-o:none` and `-o:speed` passed (`state` links only `libSystem.B.dylib`; `view` and `example` omit `AppKit`).
   - Hook-enabled `odin/widgets/paint` suite (`-define:WIDGETS_TEST_HOOKS=true -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `MTL_DEBUG_LAYER=1`): **15 tests** passed (`72.331ms`), executing both `partial_native_initialization` and `encode_failure_retirement`.
7. **`native.log`**:
   - **5 tests** passed (`1.138768s`, `MTL_DEBUG_LAYER=1`, zero warnings/errors/skips), covering independent 1x/2x BGRA pixel oracle and four negative reference controls (`Shift`, `Palette`, `Absent`, `Unclipped`), fractional cuts and disabled ink, caller-storage poisoning/release across slot churn, label-reuse pixel equivalence, and multi-upload atlas overflow rollback.
8. **`mutations.log`**:
   - Isolated `mut.q2hzfbff` (`edge`) and `mut.m4cqt4ki` (`staleRelease`) verified compiler source isolation via `-export-dependencies:json`, single-site replacement, SHA-256 restore integrity, and exact clean/mutated/restored deltas (`edge` step 3, `staleRelease` step 4).
9. **`benchmark.log`**:
   - Apple M4, Odin `dev-2026-12-nightly:709b1cf`, macOS `26.5.2 (25F84)`, `MTL_DEBUG_LAYER=1`.
   - All 12 `(n, scale)` workloads (`n in {0, 1, 16, 85, 86, 128}`, `scale in {1, 2}`) passed `valid_benchmark` with `warm calls=0 bytes=0`, 1 render encoder and 1 submit per frame, exact draw batching (`0` draws at `N=0`; `2` at `N=1, 16, 85`; `3` at `N=86, 128`), `2*N` instances, `page_switches=0`, `scissor_sets=0`, `restores=0`, nonzero checksums, constant retained live bytes across 20 updates, and balanced tracking allocators on teardown. No optimization regressions detected.
