# Catalog View Design Review

## Verdict

**APPROVED (`approved: true`)**

Independently reviewed the revised `tests/catalog-view/design.md` (193 lines) against:
- Frozen Rust sources `.raven/reference/page-catalog/{catalog_grid,catalog_view}.rs` (SHA-256 hashes verified: `36c7c856620c6172cbe7cb91534e34e33d0b47846ade07403cf14c0e0bb15b62` and `ea367f86df111a62a4b539b0d68f232c3c0485aace4c2950e690670d1cf3a0b6`).
- Current Odin packages `odin/page_catalog/{design-review.md,range.odin,grid.odin,gesture.odin}`, `odin/pdf_reader/{registry.odin,reader.odin,frame.odin,geometry.odin,cache_test.odin,rollback_test.odin,metal_test.odin,replay/main.odin}`, `odin/pdf_cache/{core.odin,cache.odin,image.odin}`, `odin/page/{coords.odin,model.odin,selection.odin}`, and `odin/page_images/deck_darwin.odin`.
- Boundary and verification scripts `tests/{gpu_boundary,gekko_boundary}.py`, `.agents/skills/odin-package-design/{SKILL.md,scripts/deps.py}`, `scripts/odin_paths.py`, `cli/build_paths.py`, `mise.toml`, and pinned Raven CLI sources `vendor/raven/cli/{lean,quint}.odin`.

All four blocking findings and all five non-blocking notes from the prior review have been resolved accurately and consistently with the unmodified `pdf_cache`, existing `pdf_reader` tests, and pinned Raven toolchain.

---

## Resolution of Prior Blocking Findings

1. **Cache pressure policy, single-catalog livelock, `c.deferred` semantics, and Reader replacement policy (`design.md` lines 85–97, 188):**
   - **Resolved.** The initiating catalog's own bounded wanted window is now included in the launch-time protection set, and refusal/render failures are recorded locally before disabling so a two-entry cache with three wanted keys stabilizes without eviction livelock.
   - Protected `cache_get` refreshes now execute only at catalog launch time (`age <= g_cat` immediately after the sole Pending job starts) and inside Reader `publish_demand` / `reader_set_visible(true)` *before* `pc.cache_request` (or re-enabling retained keys), never on `registry_poll`. This preserves `g_cat < age(protected) < g_later_reader_job`, preventing catalog admissions from evicting protected residents while leaving Reader's own eviction policy intact.
   - Withdrawal now uses infallible `pc.cache_set_visible(false)` without calling `cache_request(nil)` on poll cleanup, hide, close, or input setters; `cache_request(nil)` runs only while invisible under quiescence (`job_count == 0`, `deferred_count == 0`, no `Missing` active reader demand, no uncertain reader demand). The unmodified `core.odin:405–407` clearing of `c.deferred` on concurrent batch failures is explicitly documented and gated without claiming durable `Deferred` status.

2. **Dispatch-credit deadlock on peer last-source release and `pdf_reader/rollback_test.odin:39` compatibility (`design.md` lines 81, 97, 189):**
   - **Resolved.** The registry tracks `launched_source_id` and per-source consumer counts across both readers and catalogs and routes every release (`reader_release`, rollback, catalog close, and both sides of `replace`) through one helper, repaying a matching occupied debit once when that source's consumer count hits zero (after `pc.cache_release_consumer`'s barrier).
   - `reader_init` ordering is explicitly specified: zero-allocation read-only source conflict scan -> `build_map` -> `pc.cache_register` -> reserve registry subscription/lifetime/source records together -> on post-registration failure release consumer, increment `reg.consumer_releases` once, flush through the shared sink, destroy map, and zero the reader. This preserves `rollback_test.odin:test_init_rollback_registry` and `test_init_rollback_cache`.

3. **Public API contracts, `Frame_Id` surface, live-frame budget, and `extract` safety (`design.md` lines 22–75, 104–114, 190):**
   - **Resolved.** `Bounds`, `Key` (with `Other` vs invalid cast -> `Bad_Input`), `pointer_leave`, and all exported `rd.frame_*` signatures/returns (`frame_encode -> (rd.Error, partial: bool)`, `frame_submit -> rd.Error`, `frame_abort -> bool`, `frame_status -> (rd.Ticket_State, live: bool)`, `frame_complete_manual -> bool`) are explicitly specified.
   - `prepare` before `set_viewport` (`Bad_Input`, zero `Frame_Id`, `dirty` stays set) vs hidden/empty-pane/empty-clip/empty-range after `set_viewport` (ordinary empty ticket, clears `dirty`), `can_scroll` gating matching `wheel` and Rust, infallible visibility-based withdrawal eliminating geometry-withdrawal rollback ambiguity, per-owner `max_live_frames` pruning via `frame_status` (preserved across `replace`) plus independent registry slot cap, and single-use `LassoDone` completion-record validation `(generation, source, serial, page, sample_count)` in `extract` are all unambiguous and sound.
   - The hover/focus outline visual specification (`#199C91FF` 2px band, `#315FD4FF` 2px band inset 3px, simultaneous visibility, clipped to page), Browse outside-release nonfinite precedence, zero-ID move inertness during capture, hover updates on down/up, and `grid.gesture_init` on `replace` are all explicitly specified.

4. **Staged `#+test` replay/oracle drivers under `vendor/raven/cli/quint.odin` and `deps.py` paths (`design.md` lines 145, 147, 158, 191):**
   - **Resolved.** Checked-in `#+test` replay/oracle drivers at depth 3 (`tests/catalog-view/{replay,oracle}`) are staged to matching depth-3 directories `.raven/<unique-run>/{replay,oracle}` with only the leading `#+test` line stripped and verified relative imports (`../../../odin/...`, `../../../vendor/raven/quint-odin`) compatible with `vendor/raven/cli/quint.odin:49`, plus mirror-root staging for mutation controls and `ITF directory <dir> (seed 12346)` parsing for vetted random-trace replay.
   - All `deps.py --forbid` directories (`vendor/gekko/window`, `vendor/gekko/gputest`, `odin/page_images`, `tests`) and allowlisted production directories were directly verified to exist in this repository.

---

## Blocking Findings

None.

---

## Non-Blocking Implementation Notes

1. **`reader_init` registry allocation count under `rollback_test.odin:29`:** `test_init_rollback_registry` sweeps `n in 1 ..= 8` on `e.reg_fa` (`reg.allocator`). Keep `reader_init`'s post-registration reservations to at most the reader-relevant arrays (`subs`, `snapshot`, consumer/reader tracking, source binding — <= 4 allocations) and reserve catalog-only arrays only when a catalog registers, so the existing sweep completes cleanly before `n = 8`.
2. **Symlinked `.raven` resilience for staged depth-3 drivers:** In this worktree `.raven` is a real directory (`drwxr-xr-x`), so `.raven/<unique-run>/replay` resolves `../../../odin/...` to the checkout root. If `.raven` is ever symlinked to external storage via `cli/build_paths.py`, canonicalized `../../../` from `.raven` would leave the checkout; the preflight path/hash assertion in `design.md` line 145 will catch this, and placing read-only `odin`/`vendor` symlinks in a mirror root handles both layouts cleanly.
3. **Invalidating `LassoDone` completion records on mailbox delivery:** Because `registry_poll` updates a catalog's mailbox without invoking a `catalog_view` mutator, recording the mailbox's monotonic delivery counter inside the owner's completion record and checking equality in `extract` enforces the stated borrow expiry (*"until the next mutating entry including dirty delivery"*) cleanly without registry-to-view back-pointers.
