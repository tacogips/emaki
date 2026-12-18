# Independent Code & Verification Review: `odin/video_host`

## Verdict

**REJECTED (`approved: false`)** — substantial progress resolved most prior findings (error preservation in `finish_retired`, report verification, close propagation, `lifecycle.odin` restoration, pre-authorization `timer_ensure`, off-thread guards in `progress_window`/`window_outcome`, Lean decision coupling and `controls.py` production-path mutation, live `--live` timing/request_gen evidence, and nearly all offscreen consumer trials), but **four blocking finding groups remain**: two production safety/contract defects in `video_host`/`editor_video`, four contract defects in `odin/rich_editor/ordered.odin`, an unauthorized test file modifying the baseline `odin/rich_editor` suite, and still-omitted/faked occlusion and directed integration tests required by `design.md` and `README.md`.

## Audited Inputs and Fresh Verification Evidence

- **Baseline:** `cf39bf5` (branch `integration/video-host` at `8b4b03e` plus uncommitted edits in `odin/{editor_video/ordered.odin,rich_editor/{lifecycle,ordered,window}.odin,video_host/{adapter,host,observe,independent_test,consumer/main}.odin,video_host/{controls.py,implementation.md,tests.md}}` and untracked test files including `odin/rich_editor/ordered_test.odin` and `odin/video_host/{directed,review,pass10..23}_test.odin`).
- **Contract immutability (verified):** `.raven/video-host-contract.json` matches current SHA-256 digests of `design.md` (`16c2d9af...`), `proofs/VideoHost.lean` (`39cf393b...`), and `host.qnt` (`4ea06816...`).
- **Fresh verification log:** `.raven/video-host-verify.log` and evidence directory `.raven/video-host.npgluzg3`:
  - Lean axiom audit (`178 declarations, 76 theorems`, standard axioms only), `quint check`, `deps.py` closure (acyclic, no tests leaked), `odin test` (`odin/video_host` 155 tests, `editor_video` 17, `rich_editor` 131, `video_pass` 8, `video_pass/editor` 3 in both `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), offscreen consumer (`VIDEO_HOST_CONSUMER_OK`), supervised live consumer (`VIDEO_HOST_WINDOW_OK first=0 second=15 submitted=9 finished=9 failed=0 detached=1` in `none`, `first=0 second=15 submitted=8 finished=8 failed=0 detached=1` in `speed`), 100×60 Quint replay (`Replayed 100 traces (video_host) leaks=0 bad_frees=0`), and `controls.py` (`VIDEO_HOST_CONTROLS_OK`, with all 3 mutations compiling, failing their exact named check, and passing restored) all exited `0` with Metal API Validation enabled and zero GPU validation diagnostics.
  - `odin/rich_editor/lifecycle.odin` matches `cf39bf5` cleanly, and no raw Metal handles, extra platform bindings, or production CPU readbacks appear in `odin/video_host/{host,adapter,observe}.odin`, `odin/video_host/decisions/`, or `odin/editor_video/ordered.odin`.

---

## Blocking Findings

### 1. Unreachable permanent quarantine on composer cleanup failure and missing live fallback revalidation on terminal/drain (`odin/video_host/observe.odin`, `odin/video_host/adapter.odin`, `odin/editor_video/ordered.odin`)

1. **Permanent quarantine is unreachable on composer painter-retirement failure (`odin/video_host/observe.odin:278-293`):**
   In `odin/video_pass/composer.odin:294-314` (`reconcile`), when `rp.release_terminal` fails, `composer` latches `c.state.retirement_failed = true`, sets `b.failed = .Cleanup`, and returns `report(c, .Phase)` with `retired = false`. On every subsequent `vp.drain` call, once all `Bound` tickets finish polling (`r.results[i].phase == .Vacant`), `d.release_effect(c.state, true)` returns `.Wait` (`odin/video_pass/decisions/ownership.odin:18`) and `composer.reconcile` returns `report(c, .Phase)` forever (`r.retired == false`, `r.status == .Phase`, zero non-`.Vacant` tickets). Similarly, failed `rp.release_discarded` returns `report(c, .Phase)` with `retired = false`.
   However, `ad_observe_internal` `.Retry` (`observe.odin:278-283`) includes `.Phase` unconditionally in the "continue `.Pending`" switch without checking whether any ticket is still non-`.Vacant`:
   ```odin
   #partial switch r.status {
   case .Ok, .Pending, .Stale, .GPU_Error, .Phase, .Encoding:
       _, _ = d.apply_event(&h.dec, .Pending, h.dec.serial, 0, true)
       save_last(h, h.sticky, false)
       return {retired = false, publish = false, err = h.sticky}
   }
   ```
   Consequently:
   - `h.dec.pinned` is **never** set to `true` on failed `release_terminal` after independent ticket drain finishes; the host keeps invoking `vp.drain` on every tick forever instead of entering permanent model quarantine and refusing further `.Retry` (`design.md:74, 121`).
   - On a discard cleanup failure (`rp.release_discarded` returning `.Phase`, `stage == .Cleanup`) where `h.sticky == .None`, `h.sticky` is never latched and `.Retry` returns `{retired = false, err = .None}` indefinitely.
   - `directed_quarantine_retry_refused` (`directed_test.odin:379-402`) missed this because it hand-applied `.Quarantine` instead of driving `.Retry` against a composer `.Phase` cleanup-failure report with drained tickets.
2. **Fallback/poster residents are not revalidated against live state on terminal/drain (`odin/video_host/observe.odin:182`, `odin/video_host/adapter.odin:275-282`):**
   `ad_authorize_internal` (`adapter.odin:494-499`) explicitly checks `ev.ordered_matches(&h.media, place, layout_now)` across all `h.frozen[:h.frozen_count]` residents, including fallback/poster entries. `ad_observe_internal` (`observe.odin:182`) never runs that check when computing `fresh_now`. Because `vp.Composer.matches` (`odin/video_pass/composer.odin:115`) checks only `b.entries[:b.count]` (selected decoded placements), unselected pinned fallback/poster residents are never revalidated against live state on terminal/drain (`design.md:40, 56`). Furthermore, `ad_resolve` (`adapter.odin:275-282`) returns `true` (a degraded fallback placement) when `!selected && !matched` instead of returning `{}, false`.
3. **Renderer identity omitted in `ordered_unbind` (`odin/editor_video/ordered.odin:139-171`):**
   `ordered_unbind` checks `!h.ordered_bound` but does not reject `h.bound_renderer != renderer`, allowing a mismatched renderer pointer to skip destroying bridges owned by `h.bound_renderer` while still clearing `h.ordered_bound = false` (`design.md:49`).

**Required fix:** In `observe.odin` `.Retry`, distinguish active ticket drain (`has_ticket_debt := r.results[0].phase != .Vacant || r.results[1].phase != .Vacant`) from terminal composer quarantine: continue `.Pending` while tickets still need polling or `r.status == .Pending`, latch `h.sticky` on any cleanup error (`r.stage == .Cleanup` or `r.status == .Phase`), and enter `.Fault` + `.Quarantine` (`h.dec.pinned = true`) as soon as no independent ticket retry remains (including `r.status == .Phase` with zero non-`.Vacant` tickets). In `observe.odin` (`ad_observe_internal`), require `ev.ordered_matches(&h.media, place, layout_now)` across all `h.frozen[:h.frozen_count]` in `fresh_now` for terminal/drain publication; reject `!matched` in `ad_resolve`; and verify `h.bound_renderer == renderer` in `ev.ordered_unbind`.

---

### 2. Contract defects in `odin/rich_editor/ordered.odin`

1. **Legacy `re.run_window` returns `failure = .None` on ordered pre-admission refusal (`odin/rich_editor/ordered.odin:151-156`):**
   `refuse` returns `{}, err` (`window.Result{failure = .None}`, where `window.result_ok` is `true`) on wrong-thread, invalid, and recursive ordered admissions instead of `window.Result{failure = .Bad_Config}, err`. This directly violates `design.md:109` ("Legacy projection maps wrong thread and invalid admission to Bad_Config and .Invalid, recursive admission to Bad_Config and .Busy.").
2. **Missing `rep.owner` validation and non-`Done` quarantine in `run_ordered_entry` / `progress_window` (`odin/rich_editor/ordered.odin:223-229, 300-318`):**
   - `progress_window` never checks `rep.owner == cont.owner && rep.owner != 0` on `.Pending` or `rep.owner == 0` on `.Done` (`design.md:112`: "Pending must retain the same nonzero owner. Never reuse or start another run while pending. Done requires zero owner. Quarantine inconsistent reports."). An inconsistent `.Done` report with nonzero `rep.owner` would free `cont.host` while the driver still owns a token.
   - `run_ordered_entry` line 229 treats any `report.status != .Pending` from `window.run_retained` as `.Done` without checking `report.status == .Done && report.owner == 0`.
3. **Abandoned `.Encoded` slots finalized via `frames_confirm` + `frames_complete` (`odin/rich_editor/ordered.odin:387-410`):**
   When an `.Encoded` slot is discarded (e.g., authorization failure or Gekko abandonment after `host_draw_ordered` returned `true`), `finalize_ordered` calls `frames_confirm` + `frames_complete` + `frame_finished` instead of `frames_reconcile` (`design.md:76`: "Use frames_confirm for submitted attempts and frames_complete once after final retirement. Delay frames_reconcile for abandoned Encoded until discard retirement because it clears slots immediately.").
4. **Missing `Gpu_Snapshot` monotonicity/consistency checks in `host_reconcile_ordered` (`odin/rich_editor/ordered.odin:733-760`):**
   `host_reconcile_ordered` only checks `snapshot.finished != snapshot.submitted`; it never checks `snapshot.finished <= snapshot.submitted`, frozen `submitted`, or monotone `finished` across reconcile turns (`design.md:93`).

**Required fix:** Return `{failure = .Bad_Config}, err` from `refuse` while keeping `outcome^.result` zeroed; validate `rep.owner` on `.Pending` (same nonzero owner) and `.Done` (zero owner) in `run_ordered_entry` and `progress_window`, quarantining inconsistent reports without freeing `cont.host`; track whether retirement came from `.Discard` so `finalize_ordered` retires abandoned `.Encoded` slots via `frames_reconcile` without calling `frames_confirm`/`frame_finished`; and verify `snapshot.finished <= snapshot.submitted`, invariant `submitted`, and monotone `finished` in `host_reconcile_ordered`.

---

### 3. Unauthorized test file modifying the baseline `odin/rich_editor` suite (`odin/rich_editor/ordered_test.odin`)

`odin/rich_editor/ordered_test.odin` (untracked, 356 lines, 6 tests) was added outside `odin/video_host/`, expanding the baseline `odin/rich_editor` test count from 125 to 131 in `video-host-verify.log`. This violates `README.md:30-34` ("The implementation step may also extend odin/rich_editor and odin/editor_video with the smallest necessary hooks... All other steps write only under odin/video_host.") and `design.md:133` ("unchanged baseline suites in none and speed modes").

**Required fix:** Remove `odin/rich_editor/ordered_test.odin` so `odin/rich_editor` stays at its unchanged 125-test baseline, and move the ordered-seam integration tests into `odin/video_host/*_test.odin` exercising the real public/delegate contracts (including headless `window.Config{backend = ...}`).

---

### 4. Non-occluding sibling check in consumer and still-omitted directed integration tests (`odin/video_host/consumer/main.odin`, `odin/video_host/*_test.odin`)

1. **Consumer "occluding sibling" test has no actual occlusion (`odin/video_host/consumer/main.odin:823-866`):**
   The trial inserts an ordinary image block `"occ.png"` beside the video in normal document flow — `rich_layout` places it on a separate non-overlapping row — and then runs `check_content` across the entire `main_slot` with `bad == 0`. That verifies two non-overlapping siblings, not occlusion (`README.md:71`, `design.md:135`).
2. **Required directed integration tests from `design.md:94, 133, 136` remain omitted or substituted with disconnected fakes:**
   Although `odin/video_host` now has 155 tests (mostly exhaustive pure-decision permutations across `pass10..23_test.odin`), the following required integration scenarios are still missing:
   - **Zero-debt reconcile deferral after `vp.close` succeeds (`design.md:94`):** `directed_shutdown_stage_resume_and_latch` (`directed_test.odin:407-439`) pre-sets `h.composer_closed = true` (never calling `vp.close`) and toggles `panel.busy = 1` instead of driving `re.run_ordered_window`/`re.progress_window` (via a fake Gekko `window.Backend`) where `vp.close` succeeds once, bridge destruction defers once at zero debt yielding `Pending` with the same renderer, no `release`, and no painter destruction, then resumes at the bridge with 1 composer close total and 1 `release` before `Done` — plus a permanent refusal with no `release`.
   - **`run_reading_session` succeeding after detach & zero-allocation reading exclusions (`design.md:133, 136`):** `directed_reading_exclusions_and_admission_rollback` checks rejection while attached, but does not verify `run_reading_session` succeeds after `vh.close` detaches (using a fake `window.Backend`), nor assert zero allocations on either reading exclusion.
   - **Service callback & reentrancy integration (`design.md:136`):** Missing tests for same-tick `Show` ordering (`on_service` runs before `service_media`/`mp.pump`), clipped-out hits (inside `slot_rect`, outside effective `clip`), genuinely occluded hits (a later sibling covering the video control strip rejected by `ordered_validate_down` without falling through), immediate close request without dispatch or pump on service error, actual `key_equivalent`/`run_action` suppression during draw/handoff (not just reading `ordered_blocked`), and IME `bridge_caret`/`bridge_hit` refusal during `w.in_draw` (post-draw attach) contrasted with normal answers at idle.
   - **Off-thread entry (`design.md:136`):** `directed_off_thread_entry_untouched` checks `progress_window`/`window_outcome`/`vh.progress`, omitting off-thread `vh.run_window`, `re.run_ordered_window`, `vh.outcome`, and `re.run_window` against an attached panel.
   - **Prior failure lifecycle (`design.md:136`):** `directed_outcome_across_lifecycle` hand-writes `h.cont.outcome` instead of driving a prior failure through timeout, recursive `Busy`, late `Done`, stale tokens, positive-debt progress, partial destruction, and `close` via a fake Gekko `window.Backend`.
   - **Composer quarantine transition:** Add a directed test driving `ad_observe_internal(..., .Retry)` against a real/reproduced `.Phase` cleanup-failure report (both while a ticket is still `Bound` and once all tickets are `.Vacant`) verifying independent ticket drain continues first and permanent quarantine (`h.dec.pinned == true`, refusing further `.Retry`) engages once no ticket retry remains.

**Required fix:** Exercise real overlapping sibling occlusion in the offscreen consumer / directed occlusion test (verifying foreground paint order and occluded hit rejection in `ordered_validate_down`), and implement the omitted `design.md:94, 133, 136` directed integration tests under `odin/video_host/` using Gekko's fake `window.Backend`, then rerun the full `verify.py` gate.
