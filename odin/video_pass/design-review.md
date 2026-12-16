# Design review: `odin/video_pass/design.md`

Verdict: **APPROVED** (`approved: true`).

Independent verification of the revised `odin/video_pass/design.md` against `.riela/workflows/video-pass/README.md`, `odin/editor_video/design.md`, Gekko 381670f (`vendor/gekko/{pixel_buffer,gpu,atlas,text,metal}`), `odin/rich_paint`, `odin/video_source`, `odin/rich_editor`, and existing verification/audit scripts confirms that all six prior blocking findings have been resolved and the specification is sound, bounded, and testable.

## Resolution of prior blocking findings

1. **`rich_paint.Painter` exclusion, freeze/quarantine, and `painter_trim` guard**:
   * Verified against `odin/rich_paint/{ledger.odin,atlas.odin,painter.odin,plan.odin,encode.odin}` and `tests/rich_layout_oracle/paint_mutations.py`.
   * The design keeps `ledger.odin`, `paint.qnt`, and existing mutation sites unchanged, placing the traversal flag, painter-wide exclusive hold (`None`/`Uncertain`/`Quarantine`), and per-`Frame_Rec` scoped owner tag outside `Ledger`.
   * Public mutators (`begin_frame`, `prepare_panel`, `encode_panel`, scoped entry, `submit`, `abort`, `complete`, `painter_trim`, `painter_destroy`, `painter_init` on a guarded live painter) and direct atlas write paths (`atlas_place`, `atlas_write`) enforce exclusion so `.Open` pages cannot be written or evicted while traversing, `Uncertain`, or `Quarantine`.
   * Keyed owner-only `rp` transfer/release operations (`freeze_frame`, `transfer_frozen`, `release_discarded`, `release_terminal`, `complete_owned`) prevent unkeyed public calls from bypassing exclusion.

2. **`SubmittedNoToken` / failed `rp.submit` transition through `Command terminal`**:
   * Verified against `odin/rich_paint/ledger.odin:390-401`.
   * `transfer_frozen` is never retried; failure transitions `Uncertain -> Quarantine` without an intervening thaw, latches `SubmittedNoToken` + sticky failure + publication veto, forbids abort while in flight, and waits for proven command terminal status.
   * At `Command terminal`, `release_terminal` attempts abort retirement of the exact `.Open`/`.Poisoned` frame once, thawing with `publish = false` on success or entering unresolved quarantine (retaining pins and refusing close/destroy while still allowing independent `vs.poll` ticket drain) on mismatch or failure.

3. **Generation separation (`layout_version` vs `damage_generation`) and standalone binding**:
   * Verified against `odin/editor_video/design.md:24,46-47,71` and `odin/rich_editor/{panel.odin,layout.odin,frame.odin,dispatch.odin}`.
   * Placement confirmation compares `layout_version` (`layout_gen` after merge) against host placement `geometry_version`, while `damage_generation` (`p.generation`) governs freshness, commit, publication, and `rich_editor.frame_finished`.
   * Standalone consumer behavior on unmodified `rich_editor` (using `rich_editor.state`, `rich_editor.prepare`, `p.busy` guard across replay, and frozen placement across damage-only `Show` tests) is explicit and requires no edits to `rich_editor`.

4. **`rich_editor.encode_frame` merge recipe and `encode_prepared` validation**:
   * Verified against `odin/rich_editor/draw.odin:17-59`, `odin/rich_paint/plan.odin:538`, and `vendor/gekko/text/interleave.odin:68-127`.
   * The future merge recipe uses an opaque media-delegate callback with only existing `rich_editor`, `rp`, `gpu`, `rawptr`, and scalar types, preserving `rich_editor.encode_frame`'s `(frame, gen, err)` signature and keeping concrete host/adapter imports out of `rich_editor`.
   * `encode_prepared` validates `routing_provider()` equality (non-nil canonical draw + nil user), single-panel index zero, `Frame_Rec` command/target/renderer snapshot/extent/scale/`clear_pass`/`clear_color`, `text.validate_pass_descriptor`, and `parent` before setting `accepted = true` or mutating state, preventing silent media loss and double-abort/stranded-frame bugs.

5. **`video_source` guards, post-pass Ready cleanup ordering, main-thread check, and audit constraints**:
   * Verified against `odin/video_source/{bridge.odin,verify_deps.py,check.py}`, `odin/video_source/region/{closures.py,tests/run.py,mutations/run.py}`, and `vendor/gekko/pixel_buffer/{scoped_pass.odin,pool.odin}`.
   * `vs.prepare_pass` enforces `b.capacity == 1 && b.used == 0`; `vs.run_pass` bounds participants to two and rejects nil/duplicate bridge pointers before setting any `busy` flag; `Ready` cancellation runs after `vs.run_pass` unwinds and before `ledger_encode_finish` so cleanup refusal poisons the `rp` frame.
   * Up-front `pthread_main_np() == 1` is confined to Darwin `video_pass` (not `video_source`), preserving `verify_deps.py`'s exact 8 imports, 2 frameworks, 4 foreign symbols, identifier ban, `#+test` rules, `-vet -strict-style -warnings-as-errors`, `VIDEO_SOURCE_COUNTERS=true/false`, and `region/closures.py`.

6. **Video host hook scissor/error contract, `.Load` oracle alignment, and mutation matrix**:
   * Verified against `vendor/gekko/{gpu/pass.odin,atlas/atlas.odin,atlas/checks.odin,metal/geometry.odin,metal/renderer.odin}`.
   * Host matte/poster/controls hooks set checked `gpu.set_clip(enc, pixels, effective_request.clip_px)` before each hook, intersect emitted quads with `effective_request.clip`, restore `gpu.restore_full` + `gpu.set_clip(enc, pixels, parent)` on every exit, and propagate failures consistently.
   * Sprite emission intersects each `ga.Draw.scissor` with `parent` before local `ga.preflight` + `ga.emit_prepared` and restores `parent` afterward, accounting for `ga.emit_prepared` resetting scissor to full.
   * `.Load` pixel-oracle readbacks initialize both actual and reference targets with identical `gt.clear_sync` sentinels and preserve them with `.Load`.
   * All eight mutants specify a single production change and an unambiguous native or replay killing witness.

## Implementation reminders (non-blocking)

* When adding unit tests under `odin/video_source`, ensure filenames do not collide with staged private tests in `odin/video_source/region/tests/` (e.g. `guard_test.odin`) and place `#+test` within the first three lines so `verify:video-region` and `verify:video-source` remain green.
* Ensure the standalone `rich_editor` binding tests do not pass a synthetic `damage_generation > p.generation` to unmodified `rich_editor.frame_finished` (which returns `.Invalid` when `generation > p.generation`).
