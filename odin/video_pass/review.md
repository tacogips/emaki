# Implementation and verification review (round 3): `odin/video_pass`

Verdict: **APPROVED** (`approved: true`).

## Resolution of round-2 blocking findings

All three blocking findings from round 2 are resolved in source and verified in fresh unsandboxed logs:

1. **Linked-library audit (`otool -L`) and strict editor build (`odin/video_pass/gates.py`, `odin/video_pass/test_check.py`)**:
   * `Suite.tests()` (`odin/video_pass/gates.py:226`) now passes `-keep-executable` so compiled binaries survive for post-build inspection.
   * `Suite.dependencies(require_linked=False)` (`odin/video_pass/gates.py:232-257`) passes `*FLAGS` (`-vet -strict-style -warnings-as-errors`) to the `odin/video_pass/editor` object build (`gates.py:238-239`), raises `ValueError("missing linked binary for audit: ...")` when `require_linked=True` and any expected binary is absent, runs and logs `otool -L` on all six binaries (`debug-editor-{true,false}`, `speed-editor-{true,false}`, `editor-editor-{true,false}`), and enforces `linked_bad` against the platform allowlist.
   * `Suite.verify()` runs the `editor` stage in both counter modes (`gates.py:296-297`) before calling `self.dependencies(require_linked=True)` (`gates.py:305`).
   * `odin/video_pass/test_check.py` (29 tests, all passing in `deps.log:98-133`) covers both `test_dependencies_require_linked_fails_without_binaries` (`test_check.py:380-391`) and `test_verify_runs_editor_stage_in_both_counter_modes` (`test_check.py:393-410`).
   * Fresh `deps.log:139-234` records all six `otool -L` invocations exiting `0` with only Apple platform frameworks and system runtime libraries.

2. **Exact `layout_version` enforcement in `movie_resolve` (`odin/video_pass/editor/movie.odin`, `odin/video_pass/editor/movie_test.odin`)**:
   * `movie_resolve` (`odin/video_pass/editor/movie.odin:117-132`) now enforces `if layout != m.place.layout {return {}, false}` (`movie.odin:126`) and updates only `out.damage = damage` (`movie.odin:130`).
   * `movie_test.odin` trial 3 (`movie_test.odin:210-241,252`) records `layout_gen := re.state(&panel).generation` immediately after `movie_open`, asserts `m.place.layout == layout_gen`, invalidates and relayouts to `gen > layout_gen`, verifies `movie_resolve(&m, m.place.request, 0, g, gen)` rejects the stale pre-undo layout (`!stale_ok`), verifies `(layout_gen, gen)` resolves with `resolved.layout == layout_gen && resolved.damage == gen`, and encodes/authorizes with `(layout_gen, gen)`.

3. **Real second-frame storage diffs and post-import Ready cancellation oracles (`odin/rich_paint/traversal_guard_test.odin`, `odin/video_pass/decoded_test.odin`)**:
   * `odin/rich_paint/traversal_guard_test.odin` introduces `Guard_Snap` / `guard_snap` / `guard_expect_unchanged` (`traversal_guard_test.odin:78-118`) to freshly re-read cache bytes, entry count, `len(p.index)`, `p.live_pages`, per-page shelf counts/cursors/`next_y`/regions, and `ledger_pins` before and after every refusal. Real second frames `of_b` (`:182`) and `of_c` (`:223`) are opened before `freeze_frame`, and `painter_trim`, `prepare_panel` on the real second frame, `begin_frame`, and `atlas_place` are all verified to refuse with `.Busy` (or `0` trimmed) and zero storage mutation under both `Uncertain` (`:188-201`) and `Quarantine` (`:229-244`), before clean thaw via `release_discarded` and `release_terminal`.
   * `odin/video_pass/decoded_test.odin` adds trial 10 (`h.stale_one = true`, `:261,290-319`), where entry 0 imports `Ready` before entry 1 fails import and `cancel_ready` retires entry 0 back to `.Vacant` with `bridges[0].used == 0`, `bridges[1].used == 0`, `vs.counters().tickets_live == 0`, and exact cumulative `pb.counters()` deltas (`input_retained` +1, `input_released` +1, zero `encoder_begins`/`encoder_ends`/`draw_requests`/`command_retained`/`command_released`).
   * `decoded_test.odin:438-498` directly exercises pre-body open rejection **after** Ready imports: both tickets import `Ready` outside any pass, `vs.run_pass` rejects a forged item with `.Stale` without entering `decoded_open_visitor` (`!entered_o`) or incrementing encoder/draw/command counters, and both Ready tickets cancel via `vs.discarded` back to `used == 0`, `tickets_live == 0`, and balanced cumulative `input_retained` (+2) / `input_released` (+2).
   * The nested-pass block (`decoded_test.odin:500-540`) now asserts `ctx11.result.stage == .Import` strictly rather than `.Import || .Open`.

## Fresh verification evidence audited

* **Outer verify log**: `.raven/video-pass-check.log` (6,673 lines, complete through final `exit 0` at line 6673):
  * `mise run build:port-raven`: `exit 0` (line 4).
  * `mise exec -- python -B odin/video_pass/check.py`: `exit 0` (line 64).
  * `mise run verify:video-region ::: test:rich-editor ::: test:rich-paint`: `exit 0` (line 6673).
* **Integrated manifest**: `.raven/video-pass.x304mywz/manifest.json`:
  * `complete: true`, `failures: []`, `skipped: []`.
  * Exact 10 stage logs (`lean.log` 2,013B, `vectors.log` 1,883B, `quint.log` 1,691B, `replay.log` 7,101B, `debug.log` 6,278B, `speed.log` 6,286B, `deps.log` 27,418B, `native.log` 3,393B, `mutations.log` 26,166B, `editor.log` 2,202B) verified distinct, fresh, nonempty, regular single-link relative files.
  * All 4,462 recorded inputs (4,460 regular files and 2 symlinks) match the current workspace with zero drift; submodule pins recorded without `git` (`vendor/gekko 2fda9b726e830b7b1bc412c88bb83b8e183503cb`, `vendor/raven e0be67a1f7ea2e11f705ddf85b152a8ea9419526`).
* **Lean proofs (`lean.log`)**: `Clip.lean` (23 theorems), `Conservation.lean` (17 theorems), `Publication.lean` (8 theorems), `Quarantine.lean` (17 theorems) — all passed `.raven/raven lean prove` axiom audit (`only propext/Classical.choice/Quot.sound`).
* **Decision vectors (`vectors.log`)**: 18/18 tests passed in both `-debug` and `-o:speed` with memory tracking enabled and zero leaks/bad frees.
* **Quint & replay (`quint.log`, `replay.log`)**: `disposition.qnt` (5 directed + 300 seeded traces across seeds 17/83/211) and `ownership.qnt` (17 directed + 300 seeded traces across seeds 17/83/211) passed Rust-backend checks and replayed through production decisions with `leaks=0 bad_frees=0`.
* **Debug, speed, native, editor (`debug.log`, `speed.log`, `native.log`, `editor.log`)**:
  * `decisions` (18), `video_pass` (8), and `video_pass/editor` (3) passed in both `-debug` and `-o:speed`, with `PIXEL_BUFFER_COUNTERS` and `VIDEO_SOURCE_COUNTERS` both `false` and `true`, under `MTL_DEBUG_LAYER=1` (`Metal API Validation Enabled`), inline main-thread runner, memory tracking enabled, zero leaks/bad frees/diagnostics.
  * Inline `rich_paint.ordered_clipped_text_retains_pins_until_terminal` passed in both `-debug` and `-o:speed`.
* **Dependencies (`deps.log`)**: raw-Metal audit ok, strict `editor` object build ok, `deps.py` closures ok (`video_pass/decisions` forbids `vendor/gekko`; `rich_editor` forbids `media_playback`/`video_source`/`video_pass`; `video_pass/editor` requires `rich_editor`/`rich_paint`/`media_playback`/`video_source`/`avfoundation` and forbids `gputest`/`fixture_gen`/tests), `video_source/verify_deps.py` passed 9 closures + linkage, `test_check.py` 29/29 OK, and `otool -L` passed on all 6 kept editor binaries.
* **Mutations (`mutations.log`)**: all 8 isolated mutants (`show_after_submit`, `ready_skip`, `transfer_failed_pending`, `substitute_command` in ownership replay; `glyph_load_exterior`, `controls_occluded`, `negative_origin_uv`, `failure_before_second` in native Metal) passed baseline, failed at the exact intended assertion/divergence, and passed restored.
* **Unchanged regressions (`.raven/video-pass-check.log`, `.raven/video-region-workflow.log`, `.raven/video-source-workflow.log`)**:
  * `verify:video-region`: exit `0`; `.raven/video-region.j70i81uv/manifest.json` has `complete: true`, `failures: []`, `skipped: []`; nested `video-source` + `media-playback` exited `0` (`steps=52 failures=0`).
  * `test:rich-editor` (incl. `parity:rich-layout` 1024, `parity:rich-editor` 4096, `rich_layout` 93+93 and 6+6, `Editor.lean`, `editor.qnt` 1000 samples, `rich_editor` 92+92): exit `0`.
  * `test:rich-paint` (`Paint.lean`, `paint.qnt` 1000 samples, `rich_paint` 90+90 in debug and speed): exit `0`.

## Integration notes (non-blocking)

* Protected contract and policy files (`odin/editor_video/design.md`, `odin/rich_editor/*`, `odin/rich_paint/{ledger.odin,paint.qnt}`, `odin/video_source/{verify_deps.py,region/closures.py}`, `odin/media_playback/check.py`) remain untouched.
* Before merging this branch upstream, the integrator should clean up three gitignored `.dSYM` bundles left at the workspace root (`decisions.dSYM`, `rich_paint.dSYM`, `video_pass.dSYM`) and review the early session-1 compatibility edits outside `odin/{video_pass,video_source,rich_paint}` (`odin/media_playback/avfoundation/{objc,provider,storage}.odin` resolving the `AppKit`/`CoreMedia` foreign-symbol collision when linking `rich_editor` with `avfoundation`, `mise.toml` adding `test:video-pass`, and the `-strict-style` edits in `odin/justify/pretty.odin` and `vendor/gekko/text/line.odin` so the `vendor/gekko` submodule remains clean at its pinned commit).
