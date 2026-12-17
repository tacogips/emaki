# Review: Embedded Images in Finite Darwin Reading Sessions

> Historical record from the reading-media branch at `20a3f9a`. The current
> integration retains the stricter reading-session focus checks. See
> [integration notes](integration.md) for the current test procedure.

## Verdict

**Approved (`approved = true`)**.

All requirements in `.riela/workflows/reading-media/README.md` and `tests/reading_media/design.md` are satisfied, all five blocking findings and three polish items from the previous review have been resolved cleanly, and the fresh coordinator verification run (`reading-media-check.log` and `reading-media.szbanqdo/manifest.json`, both generated after the final source edits) passes with exit `0` and zero regressions.

---

## Verified Evidence Inspected

| Artifact / Check | Source | Observed Result |
| --- | --- | --- |
| Coordinator check log | `$(.raven/raven home)/reading-media-check.log` | `mise run build:port-raven` exit `0`; `mise exec -- python -B tests/reading_media/check.py` exit `0` (`GATE PASS`); `mise run test:rich-images ::: test:rich-editor ::: verify:packages` exit `0` |
| Fresh manifest & freshness | `$(.raven/raven home)/reading-media.szbanqdo/manifest.json` | `complete: true`, `failures: []`, `skipped: []`, exact 7 stage keys (`lean`, `consumer`, `debug`, `speed`, `native`, `failures`, `mutations`) mapping to distinct nonempty regular relative logs containing commands and exit statuses; all stage logs and `manifest.json` are newer than every edited source file |
| Lean proofs & axiom audits | `reading-media.szbanqdo/lean.log` | `tests/reading_session/Session.lean` (144 declarations, 47 theorems) and `tests/reading_media/Provider.lean` (42 declarations, 21 theorems) both exit `0` with only `propext/Classical.choice/Quot.sound`; neither file contains `sorry`, `admit`, `axiom`, or `native_decide` |
| Consumer imports & builds | `reading-media.szbanqdo/consumer.log` | Imports audited to `base:intrinsics`, `core:{fmt,math,mem,os}`, and public `emaki:{rich_editor,rich,rich_images,rich_paint,rich_layout,typography}` only; encoder parameter typed via `intrinsics.type_proc_parameter_type(rp.Media_Proc, 1)`; `-vet -o:none -debug` and `-vet -o:speed` both exit `0` |
| Debug & speed runs | `reading-media.szbanqdo/{debug,speed}.log` | All 5 modes (`resize`, `happy`, `steady`, `nilprovider`, `observer`) exit `0` with `READING_MEDIA_OK`, `Metal API Validation Enabled`, and zero `Tracking_Allocator` leaks or bad frees |
| Native Metal run | `reading-media.szbanqdo/native.log` | `MTL_DEBUG_LAYER=1` (`Metal API Validation Enabled`), `happy` exit `0`: `status=Success err=None ok=true safe=true actions=1 presentations=2 last_seq=2 last_gen=3 draws=2 uploads=2 handler=1 panel_gen=3 acked=3 dirty=false current=true` |
| Steady-state zero-alloc redraw | `reading-media.szbanqdo/{debug,speed}.log` | `steady` exit `0` with `actions=2 presentations=3 uploads=2 handler=2 alloc_bad=false`: debug `draws=5 steady_alloc_checked=3`, speed `draws=3 steady_alloc_checked=1` (checking both retained `allocation_map` and cumulative `total_allocation_count`) |
| Nil-provider & observer | `reading-media.szbanqdo/{debug,speed}.log` | `nilprovider` passes both 6-arg (`seven_arg=false`) and 7-arg `{user = &rec, draw = nil}` (`seven_arg=true`) with `actions=0 presentations=1 last_seq=1 uploads=0 draws=0` clean/current/acked; `observer` passes preflight rejections and attached-observer `Busy`/`Busy` with `draws=0` |
| Failures & negative controls | `reading-media.szbanqdo/failures.log` | `resize-wrong` exact failure (exit `1`) + `resize` pass (exit `0`) in both debug and speed; `fail-first` (`Host_Error`/`Paint`, `safe && !ok`, `(0,0)`, `draws=1`, `late_calls=0`) and `fail-second` (`Host_Error`/`Paint`, `safe && !ok`, `(1,1)`, `draws=2`, `handler=1`, `late_calls=0`) exit `0`; scratch `negcontrol` gate rejects both skip-at-exit-0-with-marker and timeout, finishes exit `1`, and withholds `manifest.json` (confirmed absent) |
| Staged provider-drop mutation | `reading-media.szbanqdo/mutations.log` | Staged `odin/` copy with `vendor` symlinked, matching checkout `reading_session.odin` sha256 `e05378649b79a06dd46b196d73cc2231f3e9ebe38e855266fcb7ea471f9c62ea`: clean baseline exit `0`, mutant removing `media = media` builds exit `0` and fails exit `1` specifically with `READING_MEDIA_PROVIDER_DROPPED no first provider draw before replacement uploads=0` (`draws=0 uploads=0 handler=1`), byte-exact restore verified by sha256 against staged original and checkout, restored baseline exit `0` |
| Coordinator regression suite | `reading-media-check.log` | `parity:rich-editor` (4096 cases debug + 4096 speed), `verify:packages` (533 files, 0 native GPU refs), `test:rich-images` (`Cache.lean`, Quint, 5 Odin tests), `test:rich-editor` (`Editor.lean`, `editor.qnt` 8 tests + 1000-sample invariant run, replay tests + IME regression, 100 debug + 100 speed inline bad-memory Odin tests) all exit `0` |
| Working tree scope | `git status -u`, `git diff --stat` | Only `odin/rich_editor/reading_session.odin` modified (`+28/-5`) and `tests/reading_media/*` untracked; `tests/reading_session/`, `vendor/`, and `.riela/` untouched; no new commits |

---

## Resolution of Prior Review Findings

1. **Steady-state per-draw allocation oracle** — Resolved in `tests/reading_media/consumer/main.odin` (`total_allocs()`, `run_steady`, `recorder_draw`) and `tests/reading_media/check.py` (`stage_debug`, `stage_speed`). Both retained (`len(allocation_map)`) and cumulative (`total_allocation_count`) allocations are checked across steady-state redraws of uploaded ID 2 with `alloc_checked >= 1` asserted; fresh logs confirm `steady_alloc_checked=3` (debug) and `steady_alloc_checked=1` (speed) with `alloc_bad=false`.
2. **Skip and timeout negative controls** — Resolved in `tests/reading_media/check.py` (`Gate.evaluate`, `Gate.scratch_gate`, `stage_failures`). Real stages and negative controls share one verdict function rejecting timeouts, `SKIP` even at exit `0` with completion marker present, wrong exit codes, missing markers, and forbidden markers; `stage_failures` executes both controls through a scratch gate and verifies `finish()` exits `1` and withholds `manifest.json`.
3. **Forced draw failure exactness** — Resolved in `tests/reading_media/consumer/main.odin` (`run_fail_first`, `run_fail_second`). Both modes now enforce exact draw counts (`draw_calls == 1` / `count_draws(2, 1) == 1` and `draw_calls == count_draws(1, 0) + 1`) and `late_calls == 0` after release.
4. **PNG zlib Adler-32 checksum** — Resolved in `tests/reading_media/consumer/main.odin:88` (`(sum2 << 16) | sum1`) and dead `crc32_of` removed. Independently verified against Python `zlib.decompress` for both embedded PNG streams (`0xb3743ddf` and `0xe8e53ddf`).
5. **Production `reading_session.odin` cleanup** — Resolved in `odin/rich_editor/reading_session.odin`. `core:fmt` import and timeout stderr print removed; `active` uses `sess.seen_active` with a concise comment explaining the `host_focus` interruption invariant; `stable` drops `!w.metrics_stale` (verified against `vendor/gekko/window/session.odin:335-360,467-475` where no-op geometry notifications leave `metrics_stale` permanently set while real changes remain excluded by `!w.dirty`); pure `session_*` transitions and Lean/Quint models remain intact.
6. **Non-blocking polish** — All three items resolved: `nilprovider` tests both 6-arg and 7-arg `{user = &rec, draw = nil}` with `last_sequence >= 1` and final clean/acked checks; `READING_MEDIA_PROVIDER_DROPPED` formats the actual `r.set.uploads`; the reentry probe checks `nested_err == .Busy && nested_safe && !nested_ok` with unused `nested_running` removed.

---

## Remaining Scope Notes (Non-Blocking)

- `tests/reading_media/Provider.lean` establishes conditional `Nat` safety over mixed owner/draw traces assuming honest adapter classification and checked native arithmetic; native Metal settlement, clipped pixel geometry, per-draw zero-allocation, provider forwarding, and post-release tombstone silence are established empirically by the fresh native gate run above.
