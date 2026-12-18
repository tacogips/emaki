# Independent Review: Emaki Vim Status Line & Native Bar (`ab48b47`)

## Scope & Review Basis

- **Reviewed range**: `854cd7b..ab48b47` (`integration/vim-next` / `origin/integration/vim-merge` at `ab48b47d834e6a7bdb8021766b3d96564d99703f`).
- **Specification**: `.riela/workflows/vim-status/README.md`, `odin/vim_status/design.md`, `odin/vim_status/design-review.md`, and Rust reference `6937479:crates/emaki-gpui/src/kit/vim_status.rs`.
- **Fresh evidence inspected**: `.raven/vim-status-check.log`, `.raven/vim-status.29yvipoi/manifest.json`, all 10 stage logs under `.raven/vim-status.29yvipoi/`, and isolated mutation artifacts under `.raven/vim-status.29yvipoi/mutations-work/`.
- **Boundary audit**: Diff from `854cd7b` touches only `odin/vim_status/`, `odin/mac/`, `odin/metalview/`, and workflow harness files under `.riela/workflows/vim-status/`. Zero modifications under `vendor/`, `mise.toml`, `AGENTS.md`, `ODIN-PACKAGES.md`, `.gitmodules`, `odin/hop/`, `odin/editor/`, `odin/editor_scene/`, or `odin/vim/`.

---

## Findings

### 1. Reusable Package & Public Contract (`odin/vim_status/`)
- **Formatter & Theme (`line.odin`, `theme.odin`)**: Matches the `6937479` Rust oracle. `line(snapshot)` returns a zero-allocation borrowed `Line` (`left: [3]string`, `message`, `pending`, `prompt`) with `-- <label> --` badge spans or literal prompt prefixes (`:`, `/`, `?`) and nonempty `message`/`pending` filtering. `write_left` checks capacity by subtraction before writing and leaves `dst` untouched on rejection. `default_theme()` reproduces the opaque Rust gray palette (`0.12`, `0.28`, `0.90`, `0.25`, `0.95`, `0.80`, `0.90`) verified at WCAG AA contrast `>= 4.5:1` (`consumer/consumer_test.odin`).
- **Geometry & Layout (`geometry.odin`, `layout.odin`)**: `split` classifies nonfinite/negative extents as `.Bad_Input`, nonnegative zero edges as `.Suspended`, scale `> 64` as `.Bad_Input`, and present pixel edges `> 16384` as `.Limit` (leaving absent limits unchanged). Present split computes a single narrowed `f32` seam `E`, projects once via `gpu.edge_to_pixel`, and validates `0 < E < H` and `seam < pixels.y`. `bar_bands` and `bar_cells` compute half-open pixel intervals with `2p < below` for `below > 0` and ordered non-overlapping cells.
- **Text Windowing, Sanitization & Raster Retry (`text_window.odin`, `prepared_text.odin`, `raster.odin`)**: `bounded_text` stops before decoding at `used == budget`, strictly decodes complete UTF-8 scalars from the chosen edge (prefix for badge/message/prefix, suffix for body/pending), rejects malformed examined bytes (including non-fitting malformed scalars) while accepting encoded `U+FFFD`, leaves unexamined bytes beyond the cut untouched, and replaces `U+0000–001F`, `U+007F–009F`, `U+2028`, and `U+2029` with ASCII space. Badges reserve 6 delimiter bytes (`506`-byte label budget) and fall back atomically to `"?"` on `.Too_Large`; ordinary runs halve in the original direction and fall back to `"?"` at most once (returning `.Limit` if `"?"` fails).
- **Cache, Leases & Presenter (`leases.odin`, `cache.odin`, `pages.odin`, `presenter.odin`)**:
  - Four lease slots with monotonic `u64` generations (preserved across `destroy`/`init` reinitialization; `.Exhausted` at `max(u64)`) and strict phase transitions (`Free -> Preparing -> Ready -> Emitted -> Registered -> Free`; `cancel` accepts `Ready`/`Emitted`; `retire` accepts `Registered`).
  - Sixteen cache cells with owned `Cache_Key` (bytes, length, retry policy `suffix`/`badge`, color, exact scale), two-pass `cache_admit` pinning existing matches before eviction so cold duplicates within a retry policy share one page and one reader bit while distinct policies stay separate, and unpinned-victim-only replacement via Gekko `atlas.create`/`atlas.upload` (no blocking GPU waits).
  - `emit` runs `atlas.preflight` before mutating encoder state, calls `gpu.restore_full` + `gpu.emit_quads` + `gpu.restore_full` + `atlas.emit_prepared`, checks `qs.visible == u64(f.quad_count)` and `as.draws == u64(f.count)`, and leaves the lease in `Ready` on failure so caller cancellation always succeeds.
  - `destroy` returns `.Busy` if any lease is occupied, otherwise releases live textures and destroys the atlas pipeline while preserving high-water generations and stats.
- **Dependency closure**: `deps.py odin/vim_status/consumer` resolves strictly to `odin/document`, `odin/vim`, `odin/vim_status`, `odin/vim_status/consumer`, and `vendor/gekko/{atlas,gpu,metal,text}` — independent of `odin/mac`, AppKit, windowing, Hop, and `gputest`.

### 2. Minimal MetalView Pass Hook (`odin/metalview/`)
- `view.odin`, `frame.odin`, `paint.odin` add only a Vim-agnostic borrowed `Pass_Hook`, `set_pass_hook`, `clear_pass_hook`, and `in_pass_hook` reentrancy guard.
- Hook installation rejects unready views (`.Not_Ready`), nil hooks, double installation, clearing when empty, and mutations during invocation (`.Bad_Input`). While `in_pass_hook` is true, `prepare` and `encode` fail with `.Bad_Input` and `destroy` returns immediately without mutating the view.
- `encode_interleaved` invokes the hook once after foreground quads and before `defer gm.end_overlay(enc)`. Returning `false` maps to `.Encode` before `frame_serial` or `outstanding` increment, invalidating the view cleanly.
- `pass_hook_test.odin` verifies both state-machine guards (`test_pass_hook_state`) and a live Metal encode (`test_pass_hook_real_encode`) covering successful invocation, reentrancy rejection inside the callback, hook failure returning `.Encode` without submission, hook removal, and subsequent Metal encode recovery.

### 3. Production Native Integration (`odin/mac/`)
- **Unified Geometry & Suspension (`geometry.odin`, `host.odin`, `frames.odin`, `hop_host.odin`)**: `host_params` computes the single split shared across `ensure_prepared`, `refresh_geometry`, `host_draw`, `hop_do_start`, `hop_do_feed`, `host_pointer`, and `host_scroll`. Zero-size metrics propagate through `metalview.prepare` to suspend cleanly even from `host_resize` without a drawable. `refresh_geometry` tracks `geometry_valid`, `geometry_present`, and `geometry_metrics` (`window.metrics_same`) so presence or sub-tolerance metric changes force re-preparation.
- **Input, Hit Testing, IME & Vim Routing (`host.odin`, `geometry.odin`, `vim_native.odin`, `commands.odin`)**:
  - `status_bar_hit` checks `f64` window membership (`0 <= x < logical.x`, `0 <= y < logical.y`) and `f32(y) >= f32(layout.editor.height)` so coordinates rounding up to the seam in `f32` are excluded from the editor pane. `host_pointer` drops bar events and calls `metalview.cancel_capture` on `.Drag`/`.Up` in the bar; `host_scroll` drops bar wheel events.
  - `host_caret_hook` clips Vim IME rectangles to `committed_content` (upper pane) and returns `ok = false` on empty intersection; `host_hit_hook` uses half-open bounds when Vim is present.
  - `vim_key_down_inner` gates `refresh_geometry` on `live && h.have_metrics` (preserving pre-metrics `test_native_vim_key_ownership` and non-live routes), swallows keys on `.Suspended`, and diagnoses + requests damage on deterministic errors.
  - All five post-edit reveal call sites (`commands.after_engine_change`, `commands.settle`, `commands.do_paste`, `host_sync_notify(.Edited)`, `vim_key_down_inner` `d.restored`) route through `reveal_after_edit`, preserving non-Vim behavior and skipping scroll without undoing edits on suspended/failed refresh.
- **Frame Lifecycle & Teardown (`frames.odin`, `host.odin`)**:
  - Lazy `vs.init` sets `Up.Vim_Status` only when a bar is present, preserving non-Vim startup.
  - `host_draw` pairs `vs.prepare_bar` with a `defer` cancellation guard (`status_owned`) covering hook setup failure, base/Hop encode errors, hook clear failure, missing/failed emission, underline encoder failure, and disarms ownership upon transfer to `register_frame` (which cancels on block/completion/register failure).
  - `finish_slot` and `drain_slots` (abandoned frames) retire `status_ticket` regardless of current Vim presence. `release_render` destroys `h.vim_bar` before `metalview.destroy` and `ui.window_close`, pinning `h.leaked` if `.Busy` or any teardown error occurs.
- **Vim Prompt & Smoke Verification (`vim_smoke.odin`, `vim_smoke_test.odin`, `hop_smoke.odin`, `hop_cli_test.odin`, `hop_native_test.odin`)**:
  - `--smoke-vim` exercises real `keyDown:` NSEvents across Normal, Insert, `d` (operator-pending at equal revision), `x`, `u`, `Ctrl-r`, `:w` (smoke save refusal), `:q` (unsupported diagnostic), `G`/`gg`, `2`/`2g`/`2gg` (pending counts at equal revision), `/zzzz` + failed search message at equal revision, and Japanese IME composition/rejection.
  - `vim_smoke_prompt_matches` verifies unboxed prompt draws as ordered independent `.Prefix` + `.Body` Metal draw records (unit-tested with negative controls in `vim_smoke_test.odin`), and final settlement asserts `Frame_Meta.status_present`, `draws == count`, `uploads > 0`, `live_textures > 0`, `valid_cells > 0`, `occupied_leases == 0`, and `reader_bits == 0`.
  - `test_native_vim_status_host_exclusions` verifies both negative controls (bar click/drag/wheel inert, drag into bar cancels capture and re-entry does not restore it, suspended geometry blocks Vim dispatch) and positive controls (same wheel delta scrolls inside editor, editor Down acquires capture and selects offset 1, 1px backing mismatch forces re-preparation, restored metrics resume Vim dispatch).
  - `hop_smoke.odin` enters `.Resize_Settle` before `window.resize_content_by` and invalidates `smoke_ready` on every metrics revision, replaying at most one interrupted placement chord after verifying clean idle cancellation.

---

## Verification Evidence

All evidence is fresh for `ab48b47`: checking every file in `manifest.json`'s `inputs_sha256` against the current checkout yields **0 mismatches**, and stage/manifest/regression timestamps are strictly monotonic after commit `ab48b47`.

1. **Manifest Integrity (`.raven/vim-status.29yvipoi/manifest.json`)**:
   - `complete: true`, `failures: []`, `skipped: []`, `seed: 12345`.
   - Pinned toolchain recorded: `odin dev-2026-12-nightly:709b1cf`, `lean 4.36.0`, `quint 0.35.0`, `mise 2026.11.12`.
   - All 10 required stage keys (`lean`, `vectors`, `quint`, `replay`, `debug`, `speed`, `deps`, `native`, `mutations`, `editor`) map to distinct, nonempty, non-symlink, single-link (`nlink=1`) relative log files, all with exit status `0`.
2. **Proofs & Differential Vectors (`lean.log`, `vectors.log`)**:
   - `.raven/raven lean prove odin/vim_status/proofs/Bounds.lean`: `212 declarations, 170 theorems, only propext/Classical.choice/Quot.sound`, exit `0`.
   - `odin/vim_status/proofs/vectors.py --check`: `vectors check: ok`; `test_differential_vectors` passed in both `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
3. **Quint Model & Replay (`quint.log`, `replay.log`)**:
   - `cache.qnt` typecheck exit `0`; 11/11 named directed witnesses passed (`--backend rust --seed=12345`); `simulate safe 100 60 12345` found no violation.
   - 111 immutable ITF traces (100 random x 61 states + 11 directed, all SHA-256 recorded in `manifest.json`) replayed via `test_replay_directed_traces`, `test_replay_altered_trace_rejected` (negative control catching `st.readers.page` mismatch), and `test_replay_random_traces`: `Vim replay completed 111 traces`, `Finished 3 tests` in both `-o:none` and `-o:speed`, zero leaks/bad frees.
4. **Unit, Standalone Consumer & Dependency Suites (`debug.log`, `speed.log`, `deps.log`)**:
   - Identical inventory in debug (`-o:none`) and speed (`-o:speed`): `odin/vim_status` 23/23 tests, `odin/vim_status/consumer` 24/24 tests (including live GPU `presenter_gpu_lifecycle`), standalone `odin run odin/vim_status/consumer` exit `0`.
   - `odin/vim_status/test_check.py`: 12/12 tests OK.
   - `verify:packages`: `Darwin imports checked in 549 production files`, `Files with remaining native GPU references: 0`, exit `0`.
5. **Real Metal Evidence & Native Suites (`native.log`, `editor.log`)** — all executed with `MTL_DEBUG_LAYER=1` and `Metal API Validation Enabled` confirmed in logs:
   - `test:mac`: `Offsets.lean` (72 theorems), 4732 UTF-16 ranges, `verify:mac-hop` (12 tests, `Hop.lean` 103 theorems, 13 + 100 traces `leaks=0`), `deps.py odin/mac` clean (`odin/vim_status` + `vendor/gekko/atlas`, no `gputest`), `mac/vim_route` 19 tests, `mac/sync` 24 tests, `odin/mac` 55 tests, `mac/replay` 7 tests + 104 traces `leaks=0`.
   - `test:metalview`: 110/110 tests (including `test_pass_hook_state` and `test_pass_hook_real_encode`), `Verified.lean` (29 theorems), `Syntax.lean` (95 theorems).
   - 8-test GPU pixel suite (`odin/mac/vim_status_pixels_test.odin`): `Finished 8 tests in 743.487ms. All tests were successful.` Covers wide/narrow BGRA pixel readback, absent-bar baseline vs. present bar, custom theme, unboxed prompts (`:`, `/`, `?`) + overlong prompt, 1x/1.5x/anisotropic/tiny scales, 100 unchanged frames with zero raster/upload/allocation churn, 1000-edit bounded cache stress (`<= 16` pages, `<= 32 MiB`), `.Too_Large` badge atomic `"?"` and prompt halving fallbacks, and cold duplicate policy sharing/separation + stale post-reinit ticket rejection.
   - Native window smokes (`editor.log`): `--smoke` (`10 steps, 11 frames`), `--smoke-vim` (`uploads=11 textures=11 cells=11 leases=0 readers=0`, `24 steps, 25 frames`), `--smoke-hop` (`16 steps, 19 frames`), all exit `0`.
6. **Positive, Negative & Restored Mutation Controls (`mutations.log`, `mutations-work/*.log`)**:
   - Isolated closure baseline passed (`23 tests`), all 11 single-line production mutants exited `1` and were killed by their expected named tests and failure fragments (`search-backward-prefix`, `split-quarter-edge`, `lease-release-generation`, `cache-find-scale`, `suffix-pen-clamp`, `bounded-text-control-space`, `seam-rounding`, `victim-reader-protection`, `admission-publish-before-callback`, `utf8-suffix-cut`, `lease-generation-reuse`), and restored source was hash-identical to production and passed (`23 tests`).
7. **Post-Audit Unchanged Regressions (`.raven/vim-status-check.log`)**:
   - `mise run test:vim-route ::: test:mac ::: test:metalview ::: verify:packages ::: smoke:mac ::: smoke:mac-vim ::: smoke:mac-hop` completed in `385.58s` with `exit 0` (`--smoke`: 10 steps / 12 frames; `--smoke-vim`: `uploads=11 textures=11 cells=11 leases=0 readers=0`, 24 steps / 25 frames under Metal API Validation; `--smoke-hop`: verified window placement cancellation replay from `Wheel_Done`, 17 steps / 19 frames under Metal API Validation).

---

## Limitations

1. **Reduced Quint model domain**: `odin/vim_status/cache.qnt` models 2 pages and `maxGeneration = 3` (with `replay_test.odin` verifying pages `2..15` stay untouched and driving `cache_admit` on a clone with a no-GPU callback). Full 16-page capacity, `max(u64)` exhaustion, and real Metal uploads are verified separately by `leases_test.odin`, `cache_test.odin`, `vim_status_pixels_test.odin`, and `consumer_test.odin`.
2. **Formal proof boundary**: `odin/vim_status/proofs/Bounds.lean` proves exact integer/rational geometry and scalar-width bounds; IEEE-754 `f32` narrowing, the Odin UTF-8 decoder, CoreText rasterization, and Metal execution remain outside Lean by design and are verified via `vectors.py` / `vectors_test.odin` and Metal-validated tests.
3. **Mutation coverage scope**: `odin/vim_status/mutation_check.py` isolates 11 mutants within `odin/vim_status/` and does not mutate `odin/mac/` for equal-revision invalidation or bar-emission omission; those behaviors rely on `vim_smoke.odin`, `vim_smoke_test.odin`, `vim_status_pixels_test.odin` (absent-baseline comparison), and `test_replay_altered_trace_rejected`.
4. **Offscreen readback vs. combined window draw**: `vim_status_pixels_test.odin` reads back BGRA pixels from the standalone presenter on a cleared `gputest` target rather than compositing the full editor scene in the same offscreen target; combined editor + bar pass execution is verified via `test_pass_hook_real_encode`, `test_native_vim_status_host_exclusions`, and `--smoke-vim` emitted `Frame_Meta` draw records under `MTL_DEBUG_LAYER=1` (as the AppKit window hook exposes no drawable readback).
5. **Minor non-blocking deviations**: `overlay_quads` (`odin/mac/frames.odin`) clips marked-text underlines to `committed_content` via the quad `clip` rect rather than returning `0` on empty intersection; `vim_smoke.odin` badge-mode text checks match by substring across runs (whereas prompt mode checks exact ordered `.Prefix` + `.Body`); and `pixel_rect` (`odin/vim_status/presenter.odin`) relies on `f64(p) / scale` rounding within `< 0.5` pixel in `gpu.edge_to_pixel` rather than an explicit runtime round-trip check.

---

## Verdict

**APPROVED** — The implementation at `ab48b47` satisfies the specification, design invariants, package boundaries, formal proofs, differential vectors, Quint replay, isolated mutation controls, real Metal-validated GPU checks, and all seven post-audit regressions with fresh, hash-verified evidence and no blocking defects.
