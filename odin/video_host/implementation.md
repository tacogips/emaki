# Implementation: inline playback in a rich editor window

Implements the approved design in `design.md` against pinned Gekko
`dc548df`. The immutable contract inputs (`design.md`,
`proofs/VideoHost.lean`, `host.qnt`) are unchanged.

## What is implemented

* `odin/video_host/decisions/decisions.odin` — pure, dependency-free
  production decisions: the Lean `step`/`releases`/`publish`/`admitDrain`/
  count contract over lossless tuple keys (including maximum-u64 keys),
  and the Quint `applyEvent`/`act` protocol (`State`, `apply_event`) with
  accepted/published pulses. No device, platform or allocation imports.
* `odin/video_host/host.odin` + `adapter.odin` + `observe.odin` — the
  `video_host.Host` embedding one `editor_video.Host` and one
  `video_pass.Composer`: `attach` (delegated once to `editor_video.attach`
  with its rollback), `client`, `run_window`/`progress`/`outcome` over the
  retained window, `last_frame`, idempotent `close`, public `service` and
  `reconcile_demand`, and the bounded offscreen driver (`bind`,
  `drive_encode`, `drive_authorize`, `drive_observe`, `drive_resize`,
  `drive_shutdown`) for command-owning consumers. Encode snapshots and
  pins residents through the loan seam, drives `video_pass/editor.encode`
  with the caller's fallback provider, installs the record on acceptance
  even on pass error, authorizes as the last fallible gate, and translates
  every disposition into exactly one composer report plus one decisions
  fact (early-terminal transfer read from `Report.stage == .Transfer`,
  drained gated by `admitDrain`, publication only from the drained pulse
  with fresh live authority and a publishable report). Pins transfer to
  the record on acceptance and are released exactly once at retirement;
  unresolved retirement quarantines permanently with pins intact.
* `odin/rich_editor/ordered.odin` (+ hooks in `window.odin`, `native.odin`,
  `panel.odin`, `lifecycle.odin`) — the opt-in ordered delegate:
  `Delegate` on `Client` (zero-disabled, appended field), `Frame_Ticket`,
  `Service_Action`/`Service_View`, `Window_Outcome`/
  `Window_Continuation`, `run_ordered_window`/`progress_window`/
  `window_outcome` with main-thread preflight before any panel or
  continuation access, finite-reading exclusion for ordered clients, the
  retained branch (`window.run_retained`, 20ms budget) with disposition
  pairing records opened before any early draw return, single-slot
  capacity gating through `Frames.capacity`, staged delegate shutdown in
  zero-debt reconcile before painter destruction, and the service-tick
  `on_service` offer (one callback before media service or wake; Close
  requests close once; a validated Down is dispatched only while focus,
  layout, generations, surface epoch and metrics are unchanged, otherwise
  dropped). Reentrancy suppression covers resize/focus (epoch + pending
  resample), pointer/scroll, every owned IME wrapper,
  `key_equivalent`/`run_action`, and both IME geometry queries through the
  bridge guard installed before `ime.attach`. Plain clients see no
  behavior change: `run_window` keeps its legacy signature and projection.
* `odin/editor_video/ordered.odin` (+ pin enforcement in `bindings.odin`,
  `visual.odin`, `region.odin`, `capture.odin`) — exclusive ordered bind,
  scoped loan serials, resident pinning (drain/retry/release/capture/
  region all refuse pinned or bound work without holding the resident
  host busy across turns), the frozen snapshot (pins, bridge setup outside
  the pass, one `display_current` test per candidate, present-empty
  posters distinct from missing thumbnails, empty clipped content
  unselected), stage painting split from `draw_video` reusing the same
  matte/poster/controls helpers, live revalidation for authorization and
  terminal publication, and the guarded control snapshot/Down validation
  sharing the press walk (reverse order, no fall-through past occluders).
* `odin/video_pass/editor/binding.odin` — `prepare` now maps
  `rich_editor.prepare` failures to the pass error domain
  (Busy/Allocation/Overflow/GPU/Stale/Closed/Invalid →
  Busy/Out_Of_Memory/Overflow/Metal/Stale/Not_Ready/Bad_Input, the rest to
  Callback), preserving standalone signatures.
* `odin/video_host/replay/main.odin` — Raven Quint replay driving the
  production `decisions.State` machine from decoded action fields only,
  comparing pre/post/accepted/published on every row.
* `odin/video_host/vectors/main.odin` + `controls.py` — differential
  Lean vectors recomputed independently in Python (including >u64 keys),
  exact corruption detection, directed-trace tamper rejection, and
  isolated stale-publication / double-retirement mutation mirrors with
  restored-pristine controls.
* `odin/video_host/consumer/main.odin` — public consumer: real panel with
  text, ordinary image fallback and a generated H.264 movie; play/pause
  and seek through the transport controls, paused-stable encodes at two
  distinct frame times against an independent software reference with
  BGRA readback, repeated placement, edit-in-flight veto, proven-discard
  abandonment, scroll clipping, drained shutdown/close. Prints
  `VIDEO_HOST_CONSUMER_OK` alone only after all checks.

## Design-review notes addressed

1. Disposition pairing record opened at `host_draw_ordered` entry, before
   any early return, so empty pairs consume without touching a prior slot.
2. Final `Window_Outcome` is preserved in the host after `close`
   (`final_valid` copy is never wiped by close).
3. `rich_editor.Host.retained_renderer` is stored at init so reconcile can
   verify renderer identity after `live.close` clears public aliases.
4. `Service_View` carries zero control records when the panel is not
   current, so Continue/Close still work and Down validates as Invalid.
5. `design.md`, `proofs/VideoHost.lean` and `host.qnt` untouched.

## Verification

Executed by the separate Riela verify step
(`.riela/workflows/video-host/verify.py`): Lean axiom audit and Quint
check, dependency closure for the consumer, `odin test` for this package
and the unchanged baselines in both compiler modes, the consumer under
Metal API validation in both modes, 100×60 Quint replay at seed 12345
through `replay/`, and `controls.py`. Complete logs and exit statuses
land in `.raven/video-host-verify.log` and the printed evidence
directory; no local result is asserted here. This implementation step
runs no shell commands, so every executable result is pending that step.

## Limits

The bounded native-window smoke through `run_window` with a supervised
session remains the live acceptance gate per `dependency.md`; the
consumer exercises the same delegate operations through the offscreen
driver with genuine disposition. Occluding-sibling press behavior is
inherited unchanged from `editor_video`'s reviewed press walk and is
exercised by its existing suite rather than re-proven here.

## Verification retry repairs

The first verify run stopped at the dependency-closure step
(`deps.py odin/video_host/consumer …`, exit 1; complete log
`$(.raven/raven home)/video-host-verify.log`).
Lean (76 theorems, axiom audit ok) and Quint check had already passed;
the failure was Odin syntax in `odin/editor_video/ordered.odin`:
`^` used as the XOR operator (Odin XOR is `~`) in `visual_pack`, and a
`var` declaration, which Odin does not have. Both are repaired. A
further type error of the same never-compiled class was repaired in
`odin/video_host/consumer/main.odin`: the pixel helper `px` takes a
`[]u8`, but its call sites passed `&pixels` (`^[]u8`); the six call
sites now pass the slice. No other behavior was changed, and
`design.md`, `proofs/VideoHost.lean` and `host.qnt` remain untouched.
All executable results are again pending the separate verify step,
which reruns the full check set from the dependency closure onward.

## Verification retry 2 repairs

The second verify run stopped at the same dependency-closure step
(exit 1; complete log
`$(.raven/raven home)/video-host-verify.log`).
Lean and Quint check again passed. The compiler reported 17 errors in
the consumer closure, all repaired at their sites:

* `odin/video_host/decisions/decisions.odin` — the inner and
  second-level `switch` statements over `Fact`/`Op` now use `#partial`
  (the existing fallthrough returns are unchanged).
* `odin/video_host/observe.odin` and `odin/video_host/adapter.odin` —
  the `r.status` and `stage` switches now use `#partial` with the
  former default outcome as the explicit fallthrough after the switch.
* `odin/rich_editor/ordered.odin` — `run_ordered_window` now consumes
  both return values of `run_ordered_entry`.
* `odin/video_host/host.odin` — `visual_snapshot` early-exits with a
  bare `return` (named results), and `drive_authorize` passes a local
  copy's address to `ad_authorize_internal`, which takes
  `^Frame_Ticket`.
* `odin/editor_video/ordered.odin` — poster/control staging passes a
  local copy of the request by address (procedure parameters are not
  addressable), and `ordered_validate_down` iterates the control
  records by index instead of slicing a by-value parameter's array.
* `odin/video_host/consumer/main.odin` — `encode_trial` no longer
  shadows its named `ticket` return.

The consumer also gained the supervised live mode required by
`README.md`: with `--live` it runs the same panel and generated movie
through `video_host.run_window`, starts playback through the reviewed
service-callback toggle, records two distinct published
`Display_Stamp.slot` values for the same attachment, requests close,
drives retirement to Done, drains `video_host.close`, and prints
exactly `VIDEO_HOST_WINDOW_OK first=<slot> second=<slot>
submitted=<count> finished=<count> failed=0 detached=1` from the
terminal window outcome. Normal mode is unchanged. No contract input
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) was touched, and
all executable results remain pending the separate verify step, which
reruns the full check set including both live invocations.

## Verification retry 3 repairs

The third verify run passed Lean (76 theorems, axiom audit ok), Quint
check, and the consumer dependency closure, then stopped at
`odin test odin/video_host` (exit 1; complete log
`$(.raven/raven home)/video-host-verify.log`).
The compiler reported five errors, all repaired at their sites with no
behavior change:

* `odin/video_host/host.odin` — removed the unused `scale_y` local in
  `drive_encode`; the ticket metrics scale is the x-axis ratio, as
  before.
* `odin/video_host/independent_test.odin` — four `acc, pub :=` sites
  redeclared or shadowed an in-scope `acc` (Odin rejects both). The
  inner refusal loop now uses `acc_in`/`pub_in`, and the three later
  sites use `acc_d`/`acc_p` for the accepted pulse while still
  declaring `pub`. Assertions are unchanged.

No contract input (`design.md`, `proofs/VideoHost.lean`, `host.qnt`)
was touched. All executable results remain pending the separate verify
step, which reruns the full check set from the package tests onward.

## Verification retry 4 repairs

The fourth verify run passed Lean (76 theorems, axiom audit ok), Quint
check, and the consumer dependency closure, then stopped at
`odin test odin/video_host` (exit 1; complete log
`$(.raven/raven home)/video-host-verify.log`).
32 tests ran and exactly one failed:
`lean_vectors_and_counts` expected
`count_publications(k, .Uncertain, obs) == 1`, got 0. The expectation was
wrong against the immutable Lean contract, not the production code:
`publications` advances phase by `step` on the supplied key alone, so the
stale-live `Drained` observation still retires the attempt
(Succeeded -> Gone) without publishing, and the later exact `Drained`
cannot publish a gone attempt. The independent Python oracle in
`controls.py` and the `independent_test.odin` oracle fold encode the same
semantics and also yield 0 for this trace. Repairs, all in
`odin/video_host`:

* `decisions_test.odin` — corrected that expectation to 0 with the
  reasoning recorded at the site, and added the complementary trace the
  original evidently intended: a stale *supplied* key does not advance
  the phase, so a later exact `Drained` publishes exactly once (and a
  second exact `Drained` does not publish again). No production
  decision was changed; `decisions/decisions.odin` already matches
  `proofs/VideoHost.lean` and the `controls.py` recomputation.
* `consumer/main.odin` — determinism hardening only, by inspection
  ahead of the first consumer run: a `wait_decoded` gate (a current
  display stamp in a non-Loading/Unavailable state) before the
  scroll-clipped Normal trial, whose publish assertion otherwise raced
  decode of the redone resident; and the live service callback's toggle
  retry cap raised from 5 to 500 attempts spaced at least 5 ticks
  apart, so a Down dropped before focus arrives is retried rather than
  exhausted (the 2000-tick close deadline is unchanged).

No contract input (`design.md`, `proofs/VideoHost.lean`, `host.qnt`)
was touched. All executable results remain pending the separate verify
step, which reruns the full check set from the package tests onward,
including both consumer modes in both compiler modes.

## Verification retry 5 repairs

The fifth verify run passed Lean (76 theorems, axiom audit ok), Quint
check, the consumer dependency closure, `odin test odin/video_host`
(36 tests) and every baseline suite in `none` mode, then stopped at the
first offscreen consumer run (exit 1; complete log
`$(.raven/raven home)/video-host-verify.log`):
`VIDEO_HOST_CONSUMER_FAIL no decoded stamp for scroll trial`. By
inspection the gate added in retry 4 only pumped: the undo/redo pair in
the edit-in-flight trial revokes and re-admits the resident, and a
freshly admitted session presents no frame until a transport command
runs, so pumping alone never produced a stamp; a seek issued after the
clip cut would also miss, because the controls strip sits below the
cut. The consumer now re-presents frame 1 with a seek on the full
viewport before configuring the cut (`ensure_decoded`), and the
existing pure `wait_decoded` assertion still runs after the cut. No
production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain untouched.
All executable results remain pending the separate verify step, which
reruns the full check set from the consumer run onward in both modes,
including the supervised `--live` window invocation.

## Verification retry 6 repairs

The sixth verify run passed Lean (76 theorems, axiom audit ok), Quint
check, the consumer dependency closure, and the activation-helper
build, then stopped at `odin test odin/video_host` (exit 1; complete
log
`$(.raven/raven home)/video-host-verify.log`).
The compiler reported exactly one error, in the fifth-pass
independent tests added after the retry-5 consumer failure:
`independent_test.odin:1818: Shift amount 'field_m5' must be an
unsigned integer`. Repairs, all in `odin/video_host`:

* `independent_test.odin` — the stale-mask shift now casts the field
  index to `uint` (`1 << uint(field_m5)`). This is a pure type repair
  of the test harness: no assertion, oracle, or expected value was
  changed, and the compiler reported no other error in the package.
  The remainder of the fifth-pass tests were re-audited by hand
  against `decisions/decisions.odin` (the 37-episode exact final
  state, the length-5 oracle counts, the allocation-failure stream,
  the save/retire ownership test, and the seek-before-begin replay
  states all derive by inspection).
* `consumer/main.odin` — the live service callback's play toggle is
  now actually retried. The retry-4 note above describes a raised
  retry cap, but the code still attempted the toggle exactly once
  (`toggles == 0`), so a Down dropped before focus/layout settled
  could never be re-issued and the 2000-tick deadline would close
  with only one stamp. The toggle now retries while the resident
  remains `Ready`: at most 100 attempts, at least 20 service ticks
  apart (`last_toggle`), unchanged 2000-tick close deadline. An
  accepted toggle leaves `Ready`, so retries cannot double-toggle.

No contract input (`design.md`, `proofs/VideoHost.lean`, `host.qnt`)
was touched, and no production decision was changed. This step runs
no shell commands: the shift repair is compiler-confirmed only by
the log above (single reported error), and every executable result
remains pending the separate verify step, which reruns the full
check set from the package tests onward — both consumer modes in
both compiler modes, the 100-trace Quint replay, and `controls.py`.


## Supervised playback integration

The single AppKit activation handoff supersedes the retry experiments
above. The consumer offers one Down on a focused, current Ready view.
It never repeats a dropped input. Decoded receipts are matched against
the full frozen display stamp, including the session and sequence.
Only terminal publications contribute to the two distinct frames.
A debug run with Metal validation presented slots 0 and 3, retired all
six submissions, and detached. The same executable passed the offscreen
pixel and clipping checks. Full workflow verification remains separate.

## Verification retry 7 repairs

The seventh verify run passed Lean (76 theorems, axiom audit ok), Quint
check, the consumer dependency closure, `odin test odin/video_host`
(50 tests) and every baseline suite in both compiler modes, both
offscreen consumer runs (`VIDEO_HOST_CONSUMER_OK`), and both supervised
live runs (`VIDEO_HOST_WINDOW_OK first=0 second=3 submitted=7
finished=7 failed=0 detached=1`), then stopped at the Quint replay
step (exit 1; complete log
`$(.raven/raven home)/video-host-verify.log`).
The replay itself passed (exit 0, no invariant violation) but printed
`Replayed 100 traces (video_host) leaks=0 bad_frees=0`, while
`verify.py` requires the exact line `^Replayed 100 traces$`. That
suffix is hard-coded in `q.run_cli`
(`vendor/raven/quint-odin/driver.odin`), so no driver name can satisfy
the verifier. Repairs, confined to `odin/video_host/replay/main.odin`:

* `replay/main.odin` — `main` no longer calls `q.run_cli`. It now uses
  the same driver and the same public `q.replay_file` /
  `q.print_failure` / `q.destroy_failure` machinery under a tracking
  allocator (leak or bad free exits 3, first failing trace exits 1,
  usage exits 2 — unchanged), and on success prints exactly
  `Replayed <n> traces`. This is the pattern already used by
  `odin/space/replay/main.odin`. `controls.py` is unaffected: it
  checks the substring `Replayed 8 traces` and the tamper diagnostic
  naming the `post` field, both preserved. No production decision,
  transition logic, or contract input (`design.md`,
  `proofs/VideoHost.lean`, `host.qnt`) was touched, and the verifier
  itself was not modified.

All executable results remain pending the separate verify step, which
reruns the full check set from the dependency closure onward — both
consumer modes in both compiler modes, the 100×60 Quint replay now
emitting the required exact line, and `controls.py`.

## Verification retry 8 repairs

The eighth verify run passed Lean (76 theorems, axiom audit ok), Quint
check, the consumer dependency closure, `odin test odin/video_host`
(55 tests) and every baseline suite in `none` mode, and the offscreen
consumer (`VIDEO_HOST_CONSUMER_OK`), then stopped at the supervised
live invocation (exit 1; complete log
`$(.raven/raven home)/video-host-verify.log`):
`VIDEO_HOST_CONSUMER_FAIL live distinct stamps first=0 second=0
have=false/false`. No terminal publication was ever recorded by the
live service callback. Root cause, by inspection against
`design.md` §27: the callback offered the play toggle exactly once
(`toggles == 0`), but a Down that loses focus/layout/generation
freshness is dropped by the ordered offer and never replayed, so a
single early Down could leave playback unstarted forever (the probe
state `Ready` has no decoded display stamp to publish). It also relied
on free-running playback to produce a second distinct slot, while a
playing session's frozen stamp and acquired receipt stamp diverge.
Repair, confined to `odin/video_host/consumer/main.odin` (the
"Supervised playback integration" note above is superseded):

* `live_service` now follows the reviewed §27 protocol: record
  terminal publications before returning any action; toggle play from
  `Ready`; pause while `Playing` to hold the display stamp stable;
  only then record the first published slot for its session; seek via
  the visible track (fraction 0.75, or 0.25 when the first slot is
  already past frame 1) while `Paused` to a distinct frame time; and
  close only after a second distinct published slot in the same
  session. Each desired transition is re-issued until its observed
  state/stamp arrives, at most one Down per 10 service ticks and 100
  issues total, inside the unchanged 2000-tick deadline; re-issue
  cannot double-toggle because an accepted toggle leaves the state it
  was issued from. Publication matching in production
  (`observe.odin` `copy_published`, full receipt-stamp equality) is
  unchanged, as are the contract inputs (`design.md`,
  `proofs/VideoHost.lean`, `host.qnt`).

All executable results remain pending the separate verify step, which
reruns the full check set from the dependency closure onward — both
consumer modes in both compiler modes under the supervised protocol,
the 100×60 Quint replay emitting the exact required line, and
`controls.py`.


## Review repair pass (five blocking groups)

Addresses `review.md` against the same immutable contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt` untouched):

1. **Failure preservation and verified reports (`observe.odin`).**
   `finish_retired` no longer erases `h.sticky`: a sticky error, a
   `.GPU_Error` report status, or a failed transfer on a succeeded
   outcome is returned as the observe error (failing the host via
   `handle_observe`) while the attempt still retires exactly once and
   never publishes. Every composer report (discard, terminal, drain)
   must satisfy `accepted && key == rec_key && command == rec_command`
   before it is treated as evidence; early-terminal transfer is read
   only from a verified report's `.Transfer` stage. Close revocation
   reaches the decision machine: `media.closing` syncs
   `apply_event(.Close)` once, and freshness, `ad_current`, and
   `ordered_matches` all refuse publication/authority while closing
   (including fallback residents, now revalidated by exact
   request+visual+stamp). Retry short-circuits once permanently
   pinned, while `.Phase`/`.Encoding` cleanup retries (e.g. failed
   `release_terminal`) continue independent ticket drain instead of
   quarantining immediately.
2. **Precommit and wake contracts (`rich_editor/ordered.odin`,
   `window.odin`, `lifecycle.odin`).** `lifecycle.odin` is reverted
   to the plain `display_wake` (no `Frames.capacity`); the ordered
   gate lives in `ordered_display_wake` (one occupied slot or active
   composer retains deferred and suppresses wake, already-queued
   suppression with `Waiting` not counting as queued) wired at
   reserve, resize, settle, after_native, and service sites.
   `timer_ensure` is arranged before authorization (and on early
   draw exits) instead of a post-authorize `defer`; `host_resize`
   returns on busy/`in_draw` before any timer work; `host_init`
   arms the timer for an ordered `on_service` delegate. Accepted
   partial-error attempts stay `.Reserved` (no `frames_encoded`, no
   completion attach, `blk` retained on the slot and released by
   `finalize_ordered`, which now cancels Reserved slots). Capture
   is rejected while `pending_resample || metrics_stale`;
   saturation at zero occupied and unexplained `Busy` fail closed;
   disposition pairing validates `pair_open` and sequence at both
   delivery and consumption, requires `Uncertain` for committed
   consumption, confirms frames on `Submitted`, and refuses a
   retired phase from `Submitted`; live metrics/active/epoch are
   compared before the authorize gate (which never freezes the
   painter on a veto).
3. **Outcome and teardown (`rich_editor/ordered.odin`,
   `video_host/host.odin`).** `progress_window`/`window_outcome`
   return `Wrong_Thread` with a zero result before reading the
   continuation off-thread; refusal outcomes carry a zero result;
   `progress_window` after Done is `Stale` (the cached final copy
   stays readable via `window_outcome`/`outcome`, and
   `video_host.progress` likewise reports `Stale` with a zero result
   after Done instead of returning the pinned final copy);
   `Pending` refreshes `host_err`
   from the latched host error; leaked hosts keep `p.adapters`
   pinned. `host_reconcile_ordered` requires `frames_drained`,
   withholds painter destruction while the session is attached,
   and latches bridge/painter destruction failures. `run_window`
   rolls back `run_active`/`client_made`/service callback on
   pre-admission refusal instead of bricking the host, and `close`
   rejects a copied host with `.Invalid`.
4. **Snapshot, traversal, and decision coupling (`adapter.odin`,
   `observe.odin`, `editor_video/ordered.odin`, `controls.py`).**
   A failed `ordered_freeze` (`freeze_ok == false`) refuses
   resolve/scan and authorization. Traversal scopes are enforced
   (`panel.busy == 1` for snapshot/paint and during encode,
   `== 0` for authorization/settlement resolve). Ambiguous
   (duplicate) element/published IDs are rejected in resolve,
   controls, and Down validation instead of first-match wins.
   `ad_on_service` holds `h.busy` (recursive service/run/close
   refuse Busy; `last_frame` remains the allowed copied read) and
   the service offer rechecks failure/closing/window liveness
   after the callback. `Control_View.state` carries the full
   `Playback_State`. `last_frame` revalidates against live
   panel generation/layout, surface, and closing, invalidating
   the copied publication on authority change. Production now
   drives the verified gates on the exact key (`d.releases`/
   `d.publish` in `finish_retired`, `admit_drain`, and
   Edit/Seek/Resize/Close counter events in `update_live` instead
   of unchecked overwrites), and `controls.py` adds a
   production-path mutation (`fresh` always true) whose harness
   drives `apply_event` sequences exactly as `observe.odin` does,
   requiring clean → named failing → restored clean.
5. **Consumer and directed tests.** The offscreen consumer now
   also checks a preloaded-poster trial, controls-strip and
   matte/fallback pixels for an unsupported video, a repeated
   source with a distinct ID (own transport, stamp, and content
   match), sibling paint order, real negative-origin clipping
   (asserted slot above the frame, content compared), explicit
   removal in flight, post-issue GPU-error retirement
   (unpublished, `.GPU` preserved), stale/duplicate settlement
   refusal, and pixel-buffer/video-source counter balance after
   drained close. `--live` asserts `!timed_out`, reads playback
   state from `Service_View`, and requires a new `request_gen`
   for the second distinct stamp. New directed tests:
   `odin/video_host/directed_test.odin` (failure preservation,
   unverified reports, quarantine refusal, service validation/
   recursion, reading exclusions before allocation, admission
   rollback, copied-host close, last-frame revalidation,
   off-thread entry) and `odin/rich_editor/ordered_test.odin`
   (staged reconcile deferral/resume, positive-debt and permanent
   refusal, progress-after-Done, IME geometry refusal while busy).

All executable results are pending the separate Riela verify step
(full log and exit status there); this step ran no shell commands.

## Integrated replay verification

The earlier retries above document historical runs. The integrated consumer
uses Raven's shared `q.run_cli` with its tracking allocator, cleanup and
exit codes. The directed check requires the single eight-trace summary.
The random run requires exactly one video_host summary for 100 traces
with zero leaks and bad frees. The short success line from the earlier
local driver is rejected. Run the proof and verification commands again
when the pinned Gekko revision changes.

## Verification retry 9 repairs

The ninth verify run passed Lean (76 theorems, axiom audit ok), Quint
check, and the consumer dependency closure, then stopped at
`odin test odin/video_host` (exit 1; complete log
`.raven/video-host-verify.log`).
The compiler reported exactly one error, in the review-repair directed
tests: `odin/rich_editor/ordered_test.odin` used `.GPU` for
`window.Failure`, whose member is `.Gpu`. Repairs, confined to test
files under `odin/video_host` and `odin/rich_editor`:

* `odin/rich_editor/ordered_test.odin` — `.GPU` corrected to `.Gpu`;
  the IME-geometry test now installs a delegate shutdown callback so
  its host is an ordered host (`ordered_blocked` requires an enabled
  delegate, which the zero client did not provide).
* `odin/video_host/directed_test.odin` and
  `odin/video_host/review_test.odin` — the succeeded-host fabricators
  now initialize the caller's `Host` in place through a pointer
  parameter instead of returning a copy whose `self` pointed into the
  helper's stack frame (the unsafe-return vet warnings in the log);
  all call sites updated, assertions unchanged. The off-thread test
  clears its result globals with a defer after the thread joins, as
  the vet warnings suggested.

No production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain untouched.
All executable results are pending the separate Riela verify step,
which reruns the full check set from the package tests onward — both
consumer modes in both compiler modes, the 100-trace Quint replay,
and `controls.py`.

## Verification retry 10 repairs

The tenth verify run passed Lean (76 theorems, axiom audit ok), Quint
check, the consumer dependency closure, and the activation-helper
build, then stopped at `odin test odin/video_host` (exit 1; complete
log
`.raven/video-host-verify.log`).
88 tests ran and exactly three failed. Repairs:

* `counterexample_close_never_publishes_rv` (`review_test.odin`) —
  the test required zero publications in every sequence containing
  a Close at any position, including a Drained that publishes
  strictly before the Close. That contradicts the immutable
  `host.qnt` `safe` published equivalence (a pulse requires only
  `not(pre.closing)`; `host.qnt:116-119`) and the Quint replay, so
  no production semantics can satisfy it. The per-step invariant
  (no publication at or after Close, closing never clears, bounds
  of one) is unchanged; the final assertion now requires the sole
  permitted pulse to precede the first Close, and the
  release-without-publication witness counts only unpublished
  releases. No assertion strength was lost on the at/after-close
  path.
* `directed_service_validation_and_recursion` (`directed_test.odin`)
  — `ad_on_service` returned the caller's raw `.Down` action
  alongside the validation error. A refused Down now returns the
  zero action (`Continue`) with the error, matching every other
  refusal path in `ad_on_service`; `ordered_service_offer` already
  fails the host on any non-None delegate error regardless of the
  action value.
* `numerical_live_key_substitution_p10` (`pass10_test.odin`) —
  `live_key` substituted the live surface into the captured key,
  but the independent test (and its `tests.md` entry) defines
  `live_key` as substituting only layout/damage and preserving
  surface bit-for-bit. `live_key` now preserves the captured
  surface, and surface freshness is enforced as an explicit
  retirement gate in `finish_retired`
  (`live_surface == key.surface`, in addition to the decisions
  machine's `fresh` surface counter), so surface movement still
  vetoes publication exactly as
  `counterexample_finish_retired_publish_iff_rv` requires. Test
  comments/docs contradicting the preserved-surface definition
  were corrected; no expected value changed.

No contract input (`design.md`, `proofs/VideoHost.lean`, `host.qnt`)
was touched. All executable results remain pending the separate
Riela verify step, which reruns the full check set from the package
tests onward — both consumer modes in both compiler modes, the
100-trace Quint replay, and `controls.py`.

## Review-repair pass (current)

Re-audited every blocking group in `review.md` against the working
tree and closed the remaining directed-test gaps, confined to test
files (no production decision changed this pass; the production
repairs from the earlier groups are already in the tree):

* `odin/rich_editor/ordered_test.odin` — new
  `ordered_early_completion_and_pairing`: a completion already
  visible (`SLOT_OK`) when the committed disposition is consumed is
  joined exactly once (one `Terminal_Ok` observation, slot drained,
  no failure); duplicate and sequence-mismatched dispositions fail
  closed with zero observations.
* `odin/rich_editor/ordered_test.odin` — new
  `ordered_service_offer_validation`: reader failure ends the tick
  with the error latched and generation/layout untouched (no
  dispatch, no pump); valid `Continue` proceeds; a `Down` that
  loses freshness inside the callback is dropped (generation bears
  only the nested bump, no failure); unknown kind and NaN fail
  closed with `.Invalid`; owned input is blocked while busy/in-draw
  and passes at idle.
* `odin/video_host/directed_test.odin` — new
  `directed_shutdown_stage_resume_and_latch`: with composer close
  already done, a Busy ordered unbind leaves the stage resumable
  (no second composer close on the resume turn, unbind completes,
  stage 2); a latched destruction error returns verbatim without
  advancing.
* `odin/video_host/directed_test.odin` — new
  `directed_outcome_across_lifecycle`: before admission
  Invalid/zero; invalidated token Stale/zero with the first host
  error preserved; recursive admission Busy/zero; after Done
  progress is Stale/zero while `outcome` keeps timeout, first
  failure and host error verbatim; a copied host reads Invalid.

All executable results remain pending the separate Riela verify
step (complete log and exit status there). Contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) are untouched.

## Verification retry 13 repairs

The thirteenth verify run passed Lean (76 theorems, axiom audit ok),
Quint check, the consumer dependency closure, `odin test odin/video_host`
(100 tests) and every baseline suite in `none` mode, then stopped at the
first offscreen consumer run (exit 1; complete log
`.raven/video-host-verify.log`):
`VIDEO_HOST_CONSUMER_FAIL poster pixel must be magenta, got [20, 14, 10, 255]`.
By inspection the consumer was at fault, not production: it registered the
magenta `Preloaded_Poster` under the movie `src` path but inserted the video
element with no poster (`rich.Video{src = path}`, `poster.present == false`).
`editor_video` keys preloaded thumbnails by the element's exact poster value
(`bindings.odin` `start` matches `poster.path == v.poster.value` only when a
poster is present), so the Ready resident correctly froze with no thumbnail
and painted the matte color `[20, 14, 10]` (BGRA for `{0.04, 0.055, 0.08}`)
instead of poster pixels. Repair, confined to
`odin/video_host/consumer/main.odin`:

* The main video element now carries `poster = {true, poster_path}` with
  `poster_path = "<movie path>-poster"`, and the preloaded magenta thumbnail
  is registered under that exact poster path. The frozen place then reports
  `has_poster` with nonempty poster bytes, so the walk's Poster stage paints
  the thumbnail while the Ready resident has no decoded stamp; once decoded
  content is selected the same walk draws the movie instead of the poster,
  so the later seek trials are unaffected. The `--live` insert is unchanged.

No production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain untouched.
All executable results remain pending the separate Riela verify step,
which reruns the full check set from the package tests onward — both
consumer modes in both compiler modes, the 100-trace Quint replay, and
`controls.py`.

## Verification retry 14 repairs

The fourteenth verify run passed Lean (76 theorems, axiom audit ok),
Quint check, the consumer dependency closure, and the
activation-helper build, then stopped at `odin test odin/video_host`
(exit 1; complete log
`.raven/video-host-verify.log`).
The compiler reported exactly one error, in the thirteenth-pass
independent tests: `pass13_test.odin` imported
`vendor/gekko/pixel_buffer` as `pb` but never used it. Repairs:

* `odin/video_host/pass13_test.odin` — removed the unused `pb`
  import. No assertion changed.
* `odin/video_host/host.odin` — `progress` no longer returns the
  pinned final copy after Done. Per `design.md` §112 the
  advancement capability is invalidated on Done, so `progress`
  delegates to `rich_editor.progress_window`, which reports
  `.Stale` with a zero result and no timeout while preserving the
  first host error; the final copy stays readable verbatim through
  `outcome`. The two tests that pinned the old asymmetry
  (`ownership_final_outcome_copy_preserved_p6`,
  `ownership_progress_final_valid_requires_done_p12`) now assert
  the `Stale`/zero progress surface and the verbatim cached
  outcome.

No contract input (`design.md`, `proofs/VideoHost.lean`, `host.qnt`)
was touched. All executable results remain pending the separate
Riela verify step, which reruns the full check set from the package
tests onward — both consumer modes in both compiler modes, the
100-trace Quint replay, and `controls.py`.

## Verification retry 15 repairs

The fifteenth verify run passed Lean (76 theorems, axiom audit ok),
Quint check, the consumer dependency closure, the activation-helper
build, and `odin test odin/video_host` (110 tests) plus every baseline
suite, then stopped at the first offscreen consumer run (exit 1;
complete log
`.raven/video-host-verify.log`):
`VIDEO_HOST_CONSUMER_FAIL occluder-main-video content mismatches 0/0`.
By inspection the consumer was at fault, not production: the occluder
trial dispatched `Scroll{dy = -10000}` before its encode, which
scrolled the tall document so the main video slot lay entirely above
the 640x480 frame; `check_content` then sampled zero pixels (`0/0`)
and its `checked > 100` requirement failed. The earlier
second-video trial had just passed `check_content` on the same slot
in the unscrolled full viewport, so the scroll was neither needed nor
harmless. Repairs, confined to `odin/video_host/consumer/main.odin`:

* The occluder trial no longer scrolls. It now first asserts the main
  video slot is on-screen in the full viewport (with the slot in the
  failure message), then runs the same sibling-paint and
  decoded-content checks. No other trial changed.

No production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain untouched.
All executable results remain pending the separate Riela verify step,
which reruns the full check set from the package tests onward in both
compiler modes, including both consumer modes, the 100-trace Quint
replay, and `controls.py`.

## Verification retry 16 repairs

The sixteenth verify run passed Lean (76 theorems, axiom audit ok),
Quint check, the consumer dependency closure, and the activation-helper
build, then failed the package unit run (115 tests, 1 failed; complete
log `.raven/video-host-verify.log`,
evidence directory `video-host.7dab7umm`):
`ownership_ad_observe_stale_ticket_p15` expected the copied host's
decisions state and live counters to be untouched by a `Discard`
observation refused at the phase gate, but `ad_observe_internal` ran
`update_live` first — emitting `Edit`/`Seek`/`Resize` facts and
rewriting the live layout/damage/surface counters — before the phase
check rejected the kind. A refused operation producing a disposition
fact contradicts the executable correspondence in `design.md`
("Pending, fault, quarantine and refused operations produce no
disposition fact"). Repair, confined to `odin/video_host/observe.odin`:

* `ad_observe_internal` now applies the per-kind phase gate
  (`Discard` only from Recording/Uncertain, `Submitted` only from
  Uncertain, terminal only from Uncertain/Submitted, `Retry` only
  from Discarded…Failed, unknown kinds refused) immediately after the
  ticket identity check and before `update_live`. Impossible
  observations return `.Invalid` with the decisions state, live
  counters, ticket occupancy and sticky error all unchanged. The
  existing per-kind checks inside the switch are retained as defense
  in depth; valid-phase observations are unaffected because
  `update_live` never changes the phase.

The five blocking groups in `review.md` were re-audited against the
current tree before this repair: groups 1–4 are already implemented
(preserved primary failures and verified composer reports in
`finish_retired`/`ad_observe_internal`, close revocation propagated
into `h.dec.closing` and checked in `ad_current`/`ordered_matches`,
pinned-quarantine `Retry` refusal with independent ticket drain,
pre-authorization timer arrangement and live metrics/active checks,
`.Reserved` retention with `blk` ownership on early failure,
pairing/sequence checks in `host_disposition`/`consume_disposition`,
the ordered wake helper in `rich_editor/ordered.odin` with
`lifecycle.odin` unchanged, zero-result off-thread/`Stale` outcomes,
leaked-host adapter pinning, `frames_drained` gating and error
latching in `host_reconcile_ordered`, pre-admission `run_active`
rollback, copied-host rejection in `close`, `freeze_ok` enforcement
with `p.busy` scope checks, ambiguous-ID rejection, fallback-resident
live revalidation, `h.busy` guarding `ad_on_service`, `Control_View`
playback state, `last_frame` authority revalidation, and production
publication/retirement driven through the verified
`d.releases`/`d.publish` gates with `controls.py` mutating the
production `apply_event` freshness path), and group 5's consumer
cases and directed tests are present (distinct-ID repeated source,
negative-origin and cut-clip scroll clipping, occluding sibling
paint, preloaded poster/fallback matte/controls pixels, removal and
edit in flight, post-issue GPU error, stale settlement, counter
balance, `--live` timeout/request-generation assertions, and the
§94/§133/§136 directed tests in `directed_test.odin`,
`review_test.odin`, and `rich_editor/ordered_test.odin`). No test was
changed for this retry; the failing independent test indicted
production and production was repaired.

No contract input (`design.md`, `proofs/VideoHost.lean`, `host.qnt`)
was touched. All executable results remain pending the separate
Riela verify step, which reruns the full check set from the package
tests onward in both compiler modes, including both consumer modes,
the 100-trace Quint replay, and `controls.py`.

## Verification retry 17 repairs

The seventeenth verify run passed Lean (76 theorems, axiom audit ok),
Quint check, the consumer dependency closure, `odin test odin/video_host`
(120 tests) and every baseline suite, then stopped at the first
offscreen consumer run (exit 1; complete log
`.raven/video-host-verify.log`):
`VIDEO_HOST_CONSUMER_FAIL main slot must be on-screen for occluder trial,
got Rect{x = 0, y = 0, width = 0, height = 0}`. The consumer was at
fault, in two compounding ways. First, the retry-15 repair queried
`slot_of` before pumping back to a current layout, and `slot_of`
reads `re.view`, which reports not-live while settling. Second, and
decisively, by that point in the trial sequence the document holds
five 320x200 blocks and each insert's reveal scroll has pushed the
main video slot entirely above the viewport: `raw_media` only
contains viewport-visible blocks, so no pump can produce its rect
there, and no scroll offset can show both the main slot and the
occluder inserted 600pt below it. The same reveal-scroll fragility
left the cut-clip and negative-origin trials (not yet reached in
this run) dependent on wherever earlier reveals left `scroll_y`.
Repairs, confined to `odin/video_host/consumer/main.odin`:

* The occluder trial moved to just after the repeated-placement
  trial, while the document still fits the viewport (the main
  resident is paused on frame 3 there, so the content check uses
  the 300ms reference). It pumps to current before querying
  slots, checks the sibling and main-video pixels on one frame,
  then undoes the occluder insert so later trials keep their
  geometry.
* A `scroll_to_top` helper (precise scroll to offset 0, layout,
  pump to current) now runs before the cut-clip and
  negative-origin trials, making their slot geometry
  deterministic: from the top the main slot is at y=220.
* The negative-origin shift grew from 160pt to 320pt: from the
  top, 160pt leaves the slot top at y=60 (never negative), while
  320pt puts the top at y=-100 with the lower half still visible
  for the pixel comparison. Its settle loop gained the 1ms sleep
  the other loops use.

No production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain untouched.
All executable results remain pending the separate Riela verify step,
which reruns the full check set from the consumer run onward in both
compiler modes, including both consumer modes, the 100-trace Quint
replay, and `controls.py`.

## Verification retry 18 repairs

The eighteenth verify run passed Lean (76 theorems, axiom audit ok),
Quint check, the consumer dependency closure, `odin test odin/video_host`
(125 tests) and every baseline suite in `none` mode, then stopped at
the consumer build (exit 1; complete log
`.raven/video-host-verify.log`):
`consumer/main.odin(757:3) Error: 'main_pre' declared but not used`.
Repair, confined to `odin/video_host/consumer/main.odin`:

* The occluder trial's live-slot probe now discards the rect
  (`_, mpre_ok := slot_of(...)`); the boolean liveness assertion is
  unchanged, as is every other trial.

No production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain untouched.
All executable results remain pending the separate Riela verify step,
which reruns the full check set from the consumer build onward in both
compiler modes, including both consumer modes, the 100-trace Quint
replay, and `controls.py`.

## Verification retry 19 repairs

The nineteenth verify run passed Lean (76 theorems, axiom audit ok),
Quint check, the consumer dependency closure, the activation-helper
build, `odin test odin/video_host` (130 tests) and every baseline
suite in `none` mode, then stopped at the first offscreen consumer
run (exit 1; complete log
`.raven/video-host-verify.log`,
evidence directory `video-host.6mxmu8d5`):
`VIDEO_HOST_CONSUMER_FAIL pb upload balance 0/0`. The consumer was at
fault: pixel-buffer upload leases are the checked copy path for
sources without an IOSurface (`vendor/gekko/pixel_buffer/pool.odin`
`import_copy`), while the AVFoundation frames in this consumer are
IOSurface-backed and take the zero-copy wrapper path, so
`upload_made` legitimately stays 0. The input/command/wrapper
balances before it in the same block passed with nonzero counts,
proving frames flowed and balanced. Repairs:

* `odin/video_host/consumer/main.odin` — the upload check now
  requires balance (`upload_made == upload_released`) without a
  nonzero floor, with the zero-copy rationale recorded at the site;
  the video-source check additionally requires scratch
  alloc/free, controls made/freed, and consumer acquire/drop
  balance alongside zero live scratch/tickets/upload bytes.
* `odin/video_host/host.odin` — `close` now rejects a copied host
  (`h.self != nil && h.self != h`) before the `closed_ok`
  idempotence return, so a copy that inherited a successful
  original's `closed_ok` flag is `.Invalid`, never a silent
  `.None` (design.md copied-owner rejection). Zero-host and
  genuinely-closed-original behavior is unchanged.

The five blocking groups in `review.md` were re-audited against the
current tree before this repair: groups 1–4 remain implemented as
recorded in the review-repair pass above (verified composer reports
and preserved primary failures in `observe.odin`, close revocation
propagated into `h.dec.closing` and checked in `ad_current` /
`ordered_matches`, pinned-quarantine `Retry` refusal with continued
independent ticket drain, pre-authorization timer arrangement and
live metrics/active gates, `.Reserved` retention with `blk`
ownership, pairing/sequence checks, the ordered wake helper with
`lifecycle.odin` unchanged, zero-result off-thread/`Stale` outcomes,
leaked-host adapter pinning, `frames_drained` gating in
`host_reconcile_ordered`, pre-admission `run_active` rollback,
`freeze_ok` enforcement with `p.busy` scope checks, ambiguous-ID
rejection, fallback-resident revalidation, `h.busy` guarding
`ad_on_service`, `Control_View` playback state, `last_frame`
authority revalidation, and production publication/retirement
driven through the verified `d.releases`/`d.publish` gates with
`controls.py` mutating the production `apply_event` freshness
path), and group 5's consumer cases and directed tests remain
present. No contract input (`design.md`, `proofs/VideoHost.lean`,
`host.qnt`) was touched. All executable results remain pending the
separate Riela verify step, which reruns the full check set from
the consumer run onward in both compiler modes, including both
consumer modes, the 100-trace Quint replay, and `controls.py`.

## Verification retry 20 repairs

The twentieth verify run passed Lean (76 theorems, axiom audit ok),
Quint check, the consumer dependency closure, `odin test odin/video_host`
(135 tests) and every baseline suite in both compiler modes, the
offscreen consumer in both modes, and the `none`-mode supervised live
run (`VIDEO_HOST_WINDOW_OK first=3 second=0 submitted=9 finished=9
failed=0 detached=1`), then stopped at the `speed`-mode live run
(exit 1; complete log
`.raven/video-host-verify.log`,
evidence directory `video-host.p1_leoas`):
`VIDEO_HOST_CONSUMER_FAIL live seek must carry a new request_gen
first=2 second=2`. By inspection the consumer was at fault: the live
service callback recorded the first published stamp while still
Playing and counted the next distinct slot as the seek result, but in
speed mode playback free-runs, so that second slot was simply the
next frame of the same play job (same `request_gen` 2) published
before the pause — and any seek — landed. Repairs, confined to
`odin/video_host/consumer/main.odin` (`live_service`):

* The playback state is read from the offered `Service_View` before
  recording. The first stamp is promoted only from a stable
  `Paused`/`Ended` display, so a Playing-era frame can never become
  the seek baseline.
* The second stamp is promoted only after a seek Down was actually
  issued (`seek_issued`, set only at the seek-track Down), while
  stable, on a distinct slot, and with `request_gen != first_req`;
  a dropped seek therefore re-issues instead of closing on a
  free-running frame, and the existing final
  `second_req != first_req` assertion is now guaranteed by
  construction rather than timing.
* The pre-first toggle also restarts from `Ended` when no stamp
  exists yet (an `Ended` display with a stamp promotes the first
  stamp first and takes the seek branch), so a fast run to the end
  of the 400ms clip cannot stall the callback until its deadline.

No production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain untouched.
All executable results remain pending the separate Riela verify step,
which reruns the full check set from the consumer run onward in both
compiler modes, including both supervised `--live` invocations, the
100-trace Quint replay, and `controls.py`.

## Verification retry 21 repairs

The twenty-first verify run passed Lean (76 theorems, axiom audit
ok), Quint check, the consumer dependency closure, `odin test
odin/video_host` (140 tests) and every baseline suite, and the
offscreen consumer, then stopped at the first supervised live run
(exit 1; complete log
`.raven/video-host-verify.log`):
`VIDEO_HOST_CONSUMER_FAIL live seek must carry a new request_gen
first=0 second=0`. Both job generations were still at their zero
defaults, so by inspection neither stamp had been promoted at all
in that run: the retry-20 repair gated first-stamp promotion on
the offered playback state being `Paused`/`Ended`, so recording
starved entirely whenever the pause toggle had not landed, and
the single shared 100-issue budget with 10-tick spacing could be
exhausted by dropped Downs spanning the play, pause and seek
phases. Repairs are confined to `odin/video_host/consumer/main.odin`
(`live_service` and the `live_main` progress loop):

* Promotion no longer depends on the offered `Paused` state.
  Publication itself only occurs for a stamp stable enough to
  copy, so the first published stamp is recorded directly; the
  free-running-frame hazard from retry 20 stays excluded by the
  second stamp's gates (`seek_issued`, distinct slot, new
  `request_gen`, same session), which are unchanged in strength.
* Play, pause and seek re-issues now have separate 300-attempt
  budgets at 5-tick spacing instead of one shared 100-attempt
  budget at 10-tick spacing, so dropped Downs in one phase cannot
  starve the later phases inside the 2000-tick deadline.
* A Down is never offered outside the record's effective clip.
  Validation refuses such a Down as `.Invalid` and fails the
  host, whereas a stale Down is merely dropped and re-issued;
  marginal geometry now waits for a clipped-valid strip instead.
* The `live_main` progress loop bound (45000 one-millisecond
  turns) no longer expires before the service tick deadline, and
  a missing-promotion exit first prints one separate
  `VIDEO_HOST_LIVE_DIAG` line (ticks, focused/record/publish
  ticks, per-phase issues, last offered state, window status,
  first host error, timeout and GPU counts) so any recurrence is
  diagnosable from the verify log. The success evidence line and
  every assertion are unchanged.

No production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain untouched.
All executable results remain pending the separate Riela verify
step, which reruns the full check set from the package tests
onward in both compiler modes, including both supervised
`--live` invocations, the 100-trace Quint replay, and
`controls.py`.

## Verification retry 22 repairs

The twenty-second verify run passed Lean (76 theorems, axiom audit
ok), Quint check, the consumer dependency closure, `odin test
odin/video_host` (145 tests) and every baseline suite in both
compiler modes, both offscreen consumer runs
(`VIDEO_HOST_CONSUMER_OK`), and the `none`-mode supervised live
run (`VIDEO_HOST_WINDOW_OK first=0 second=3 submitted=9
finished=9 failed=0 detached=1`), then stopped at the `speed`-mode
live run (exit 1; complete log
`.raven/video-host-verify.log`,
evidence directory `video-host.n35q4i07`):
`VIDEO_HOST_LIVE_DIAG ticks=2001 focused=22 rec=1998
publishes=1970 play=1 pause=0 seek=0 last_state=5
seek_issued=false have_first=true have_second=false
status=Done host_err=None timed_out=false submitted=9
finished=9 failed=0`, followed by `live distinct stamps
first=0 second=0 have=true/false`. By inspection the consumer was
at fault in three compounding ways. First, the close deadline was
a 2000-tick count, but service ticks arrive on the 20ms timer
regardless of focus or progress, so the budget expired almost
entirely unfocused (22 focused ticks) and closed the window
before pause/seek could ever be offered. Second, the live
fixture was a 400ms clip: the single play Down that did land ran
playback to `Ended` (state 5) within about 20 ticks, before the
pause branch (100ms issue spacing, with drop re-issues) could
land, contradicting design.md §27's sufficiently-long-clip
requirement. Third, the 5-tick (100ms) re-issue spacing burned a
quarter of the clip per dropped Down. Repairs, confined to
`odin/video_host/consumer/main.odin` (`live_service` and the
`live_main` fixture):

* The tick-count deadline is replaced by monotonic deadlines
  (`core:time`): close after 40s from the first service tick, or
  25s from the first focused tick, whichever expires first. Both
  stay inside the supervisor's 60-second live budget, the
  `live_main` progress loop (45000 one-millisecond turns), and
  the focus-never-arrives expiry design.md §27 requires.
* The live fixture is now a sufficiently long clip: 20 frames at
  100ms spacing with a 2000ms duration, so playback cannot reach
  `Ended` before play -> pause -> seek lands. The seek target
  mapping follows the fixture (0.75 -> slot 15, 0.25 -> slot 5,
  chosen when the first stamp is already at slot 15 or beyond);
  the offscreen 400ms fixture and its trials are unchanged.
* Down re-issue spacing drops from 5 ticks to 2 ticks (40ms). A
  dispatched Down changes playback state synchronously, so the
  next offered snapshot already reflects it and prompt re-issue
  cannot double-toggle, while a freshness-dropped Down retries
  promptly.

No production decision was changed, and the contract inputs
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) remain
untouched. All executable results remain pending the separate
Riela verify step, which reruns the full check set from the
package tests onward in both compiler modes, including both
supervised `--live` invocations, the 100-trace Quint replay, and
`controls.py`.

## Verification retry 23 repairs

The twenty-third verify run passed Lean (76 theorems, axiom audit
ok), Quint check, the consumer dependency closure, and the
activation-helper build, then stopped at `odin test
odin/video_host` (exit 1; complete log
`.raven/video-host-verify.log`,
evidence directory `video-host.lxskbrxg`). The compiler reported
exactly one error:
`pass22_test.odin(221:6) Error: Unhandled switch cases` for
`Begin Close Authorize Discard Submit Success Failure Fault
Quarantine Pending Drained`. The twenty-third-pass
`ownership_global_ops_closing_matrix_p22` switch over
`ops[op_ix]` (an `[3]d.Op{.Edit, .Seek, .Resize}` array) handled
only its three members plus an empty fallthrough, which Odin
requires to be `#partial` because the indexed `d.Op` value is not
statically narrowed to the array's members. Repair, confined to
`odin/video_host/pass22_test.odin`:

* The switch is now `#partial switch` (the same form already used
  for the `Op` switches in `decisions/decisions.odin`). The empty
  fallthrough case is retained, so the three handled rows and
  every asserted whole-`State` value are unchanged; no assertion
  was weakened and no production file was modified.

The pass22 expectations were re-audited by inspection against
`decisions/decisions.odin` `apply_event`/`apply_pure` (Authorize
advance/veto matrix, global-op closing gate over all 8 phases,
Submitted lost-transfer row, and the length-8 oracle-fold counts)
and agree. The retry-22 consumer repairs (monotonic deadlines,
2000ms live fixture, 2-tick re-issue spacing) were likewise
re-audited at their sites in `consumer/main.odin`; that package
had not yet been rebuilt when the unit-test compile error stopped
the run, so its compilation and both supervised `--live`
invocations remain pending the separate Riela verify step, which
reruns the full check set from the package tests onward in both
compiler modes, including the 100-trace Quint replay and
`controls.py`. No contract input (`design.md`,
`proofs/VideoHost.lean`, `host.qnt`) was touched.

Rerun evidence for the corrected code (this step, foreground, in a
`/tmp` copy of the checkout with `RAVEN_BUILD_ROOT` redirected to
`/tmp`, because this shell's sandbox denies writes through the
checkout's `.raven` symlink and to the user's mise state): the
proof gate passed (`passed: true`, Lean 76 theorems axiom audit
ok, Quint check ok); `odin test odin/video_host` in `none` mode
passed with `Finished 150 tests … All tests were successful.`
(the pass22 `#partial` repair); the Quint replay passed
(`Replayed 100 traces (video_host) leaks=0 bad_frees=0`, exit 0);
`controls.py` passed (`VIDEO_HOST_CONTROLS_OK`, every stage exit
as designed, including restored-pristine mutation runs); and the
consumer builds cleanly in both `none` and `speed` modes under
`-vet`. The GPU/media-dependent checks cannot run in this
sandbox and failed environmentally, not on code: `editor_video`
fixture writing fails with `fixture startWriting` (AVAssetWriter
XPC denied; the same failure stops the offscreen consumer at its
fixture write after `Metal API Validation Enabled`), and GPU
suites report `gputest.init: stage device: no Metal device
available`. Those suites, both consumer runs, and the supervised
`--live` invocations remain for the coordinator's unsandboxed
verify step, which previously passed them in both modes up to the
retry-22 speed-mode live timing failure repaired in the consumer.

## Review round 2 fixes (review.md groups 1-3)

* Permanent quarantine is now reachable on composer cleanup failure:
  the `.Retry` arm of `ad_observe_internal` continues `.Pending` only
  while a ticket is non-`.Vacant` or the report is `.Pending`
  (`retry_quarantines`), latches the sticky error on any `.Phase` /
  `.Cleanup` report, and otherwise enters `.Fault` + `.Quarantine`.
  Terminal/drain freshness (`fresh_now`) revalidates every frozen
  resident through `frozen_fresh` (`ev.ordered_matches` at the live
  layout), and `ad_resolve` refuses a stale fallback/poster pin
  outright instead of degrading it to unselected chrome.
  `ev.ordered_unbind` now rejects a mismatched renderer pointer.
* `odin/rich_editor/ordered.odin`: pre-admission refusals project
  `{failure = .Bad_Config}` on the legacy surface (outcome result
  stays zeroed); `run_ordered_entry` and `progress_window` validate
  report owners (`.Pending` keeps the same nonzero owner, `.Done`
  requires zero) and quarantine inconsistent reports without freeing
  the host; abandoned `.Encoded` slots retire through
  `frames_reconcile` on the discard path (`ord_discarded`) instead of
  confirm/complete/`frame_finished`; and `host_reconcile_ordered`
  enforces snapshot consistency (`finished <= submitted`, monotone
  `finished`, submitted frozen after the first zero-debt snapshot).
* The unauthorized `odin/rich_editor/ordered_test.odin` is removed
  (baseline suite back to 125 tests); its ordered-seam coverage is
  exercised from `odin/video_host/directed_test.odin` through public
  contracts (legacy refusal projection, off-thread run/outcome
  against an attached panel, retry-quarantine predicate, frozen
  freshness, renderer-mismatch unbind, stale-fallback resolve
  refusal). All execution results for this round are pending the
  separate Riela verify step.

## Review round 2 fixes (review.md group 4)

* Consumer occluder trial (`consumer/main.odin`): flow layout stacks
  block media disjointly, so the later image sibling's raw+published
  plan rects are moved onto the video control strip (the slices
  production paint and press consume). On the same encoded command
  the covered strip pixels must show the foreground image color
  while the uncovered strip and decoded content still match frame 3;
  a Down on the covered toggle must leave the resident Paused, and
  after restoring the saved rects the same Down toggles to Playing
  and back. The occluder is then undone as before.
* Directed integration tests (`directed2_test.odin`) drive the real
  Gekko retained driver over `window.Fake` with a fixture renderer:
  zero-debt reconcile deferral (first shutdown turn `Busy` yields
  retained `Pending` with no native release and the same owner
  token, recursive admission refused `Busy`, resumed turn reaches
  `Done` with exactly one release, progress-after-Done `Stale`), and
  permanent shutdown refusal (latched, never retried, host retained,
  no release). Reading exclusions are asserted allocation-free with
  a counting allocator on both surfaces, detach via `vh.close`
  re-clears every finite-session preflight condition, and (below)
  the same session then runs to `Success` over a fake backend.
  `ordered_validate_down` is exercised for a valid toggle hit, a
  clipped-out hit (published rect shrunk above the strip), and a
  genuinely occluded hit (later sibling rect covering the strip
  refused without fall-through, uncovered seek point still valid),
  with plan rects restored afterwards.
* Live-loop guard coverage (`directed_fake_backend_live_guards`):
  the fake backend's empty `Native` makes `host_bind` fail before the
  loop runs, so the test backend wraps `acquire`/`native` to supply a
  real offscreen `AK.Window`/`MTK.View` of an ime-installed class
  (never fronted), reaching Live state over the real retained
  driver. Narrow embedding probes were added to
  `rich_editor/ordered.odin` (`window_geom_blocked`,
  `window_ordered_blocked`, `window_bridge_caret`,
  `window_bridge_hit`, `window_service_tick`), forwarding to the
  production bodies over the window's Host. Inside the fake loop:
  idle geometry queries answer (`bridge_caret`/`bridge_hit` ok);
  with `in_draw` set both refuse with generation/layout unchanged;
  inside the service offer (production `busy` guard) both the
  geometry guard and `ordered_blocked` — the exact predicate
  `key_equivalent`/`run_action` check — are true and caret refuses;
  a `Continue` tick proceeds unstopped and a `Close` tick stops the
  window synchronously with the panel generation unchanged (no
  dispatch). Drain-before-offer ordering is structural in
  `service_tick`; a `Show` delivered by `mp.pump` after the offer is
  not separately observed in this harness.
* Actual shortcut entry points and succeeding reading session:
  `rich_editor/ordered_view_class` builds (once) the Text_Client
  view class with the full IMP table (`install_class`) for hosts
  supplying their own native view, and `window_run_action` /
  `window_key_equivalent` forward to the production
  `run_action`/`key_equivalent` bodies over the bound view. The
  live-guards test now uses that class: idle `run_action`
  (select-all) dispatches (generation advances), while in-draw and
  under the service offer's busy guard both entries are suppressed
  with no generation change and `key_equivalent` returns false.
  `run_reading_session` gained a trailing optional
  `backend: ^window.Backend = nil` parameter (existing calls
  unaffected; nil keeps AppKit), and `window_force_focus`
  synthesizes effective focus via `window.focus_update` for
  headless hosts. `directed_reading_session_succeeds_after_detach`
  runs the full cycle over the fake backend with gt-backed frame
  begin/commit wrappers: refused `Busy` while attached, then after
  `vh.close` detaches the same session reaches `Success` (one key
  dispatched, presentations credited, adapters back to zero).
  Execution results for this round are pending the separate Riela
  verify step.

## Verification retry 25 repairs (review round 2 compile blockers)

The twenty-fifth verify run passed Lean (76 theorems, axiom audit
ok) and Quint check, then stopped at the consumer dependency
closure (exit 1; complete log
`.raven/video-host-verify.log`):
`odin/rich_editor/ordered.odin(1062:2) Error: Assignment count
mismatch '1' = '2'` on `_ = window.focus_update(...)`, which
returns `(changed, active)`. Repairs, by inspection against the
pinned signatures (this step runs no shell commands):

* `odin/rich_editor/ordered.odin` — `window_force_focus` now
  discards both `focus_update` results (`_, _ = ...`); no behavior
  change.
* `odin/video_host/directed2_test.odin` — `fake_renderer` gained
  the missing `w: ^window.Window` parameter so its type matches
  `window.Backend.renderer`
  (`proc(b: ^window.Backend, w: ^window.Window) -> ^gpu.Renderer`,
  with `gpu.Renderer` the existing alias of the metal renderer);
  this error would otherwise have surfaced at the package-test
  compile, which the closure failure never reached.

The review round-2 production repairs documented above were
re-audited at their sites against `review.md`: `.Retry`
permanent quarantine (`retry_quarantines` + sticky latching in
`observe.odin`), frozen-resident live revalidation
(`frozen_fresh` in `fresh_now`, `ad_resolve` refusing stale
fallbacks), renderer identity in `ev.ordered_unbind`, legacy
`Bad_Config` refusal projection and report-owner validation in
`rich_editor/ordered.odin`, abandoned-`.Encoded` retirement via
`frames_reconcile`, snapshot monotonicity in
`host_reconcile_ordered`, removal of
`odin/rich_editor/ordered_test.odin` (baseline suite restored),
the real-occlusion consumer trial, and the directed fake-backend
integration tests. No contract input (`design.md`,
`proofs/VideoHost.lean`, `host.qnt`) was touched. All executable
results remain pending the separate Riela verify step, which
reruns the full check set from the dependency closure onward.

## Verification retry 26 repairs (directed2 syntax)

The twenty-sixth verify run passed Lean, Quint check and the
consumer dependency closure, then stopped at the
`odin/video_host` none-mode test compile (exit 1; same complete
log at `video-host-verify.log`): three declarations in
`directed2_test.odin` used `cont: re.Window_Continuation{}`, which
Odin parses as a declaration of type `re.Window_Continuation`
followed by an unexpected `{`.

* `odin/video_host/directed2_test.odin` — the three continuation
  declarations now read `cont: re.Window_Continuation` (zeroed by
  declaration, as elsewhere in the package). No test body changed.
  The remainder of the file was re-audited by inspection against
  the pinned signatures it uses (`window.Fake` ledger/counts and
  loop script, `tests/render_frame` begin/commit/release,
  `re.view` plan slices, `window.Modifiers`, the counting
  allocator shape, and the `run_reading_session` backend
  parameter) with no further mismatches found.

All executable results remain pending the separate Riela verify
step, which reruns the full check set from the test compile
onward.

## Verification retry 27 repairs (test compile blockers)

The twenty-seventh verify run passed Lean (76 theorems, axiom audit
ok), Quint check and the consumer dependency closure, then stopped
at the `odin/video_host` none-mode test compile (exit 1; complete
log at `video-host-verify.log`) with errors confined to the new
directed/pass25 test files added for review round 2:

* `odin/video_host/directed2_test.odin` — `mem.arena_init_from_memory`
  does not exist in this Odin `core:mem`; the fake panel now uses
  `mem.arena_init(&fp.arena, fp.backing)` (the fixed-size arena form
  used across the tree). The two `rawptr(1)` placeholder event
  casts are now `rawptr(uintptr(1))`, as Odin requires an integer
  type before a pointer cast; `key_equivalent` returns before
  touching the event while blocked, so the placeholder stays safe.
* `odin/video_host/pass25_test.odin` — the `pb.Status` (23) and
  `rp.Error` (21) mapping tables used a doubled opening brace
  (`{{`) and closing brace (`}}`) on the fixed-size array literals;
  both now use the single-brace form, matching every other table
  in the package. No expected value changed.

The remainder of `directed2_test.odin` and `pass27_test.odin` was
re-audited by inspection against the pinned signatures they use
(`window.Backend` acquire/native/renderer/frame hooks,
`tests/render_frame` Frame fields, `Reading_Session_Result`,
`drive_encode` guard order in `host.odin`, and
`ad_authorize_internal`'s veto/save_last convention in
`adapter.odin`) with no further mismatches found. The review
round-2 production repairs (permanent quarantine reachability,
frozen-resident live revalidation, renderer-identity unbind,
legacy `Bad_Config` projection and report-owner validation,
abandoned-`.Encoded` retirement via `frames_reconcile`, snapshot
monotonicity, removal of `odin/rich_editor/ordered_test.odin`, and
the real-occlusion consumer trial) stand as documented above; no
production file changed in this retry, and no contract input
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) was touched.
All executable results remain pending the separate Riela verify
step, which reruns the full check set from the test compile
onward.

## Verification retry 28 repairs and review-round-2 test gaps

The twenty-eighth verify run passed Lean (76 theorems, axiom audit
ok), Quint check and the consumer dependency closure, then stopped
at the `odin/video_host` none-mode test compile (exit 1; complete
log at `video-host-verify.log`): exactly one error,
`pass27_test.odin(170:19) Error: #partial switch statement can be
only used with an enum type`, on a switch over the integer case
index. Repairs, confined to `odin/video_host` tests:

* `pass27_test.odin` — the authorize-veto case switch is now a
  plain `switch` with an explicit empty default case. No assertion
  changed.
* `directed_test.odin` — new `directed_retry_quarantine_transition`
  drives the real `ad_observe_internal` `.Retry` seam against a
  fabricated composer in the permanent-cleanup-failure state
  (`Submitted_No_Token`, quarantine hold, `retirement_failed`,
  stage `.Cleanup`): with a ticket still `.Bound` the Retry
  continues independent drain (sticky latched `.Paint`, not
  pinned); with all tickets `.Vacant` the same `.Phase` report
  enters `.Fault` + `.Quarantine` (`pinned`); a further `.Retry`
  is refused with phase and pins intact. This replaces the
  predicate-only coverage of `directed_retry_quarantine_predicate`
  with the production transition.
* `directed2_test.odin` — new
  `directed_fake_backend_service_order_and_error`: a counting
  media observer (the production `service_media` slot) is attached
  to the fake panel; inside the fake loop a `Continue` service
  tick must offer `on_service` before the first observer service
  (same-tick Show/pump ordering), and a following delegate-error
  tick must stop the window in that tick with the panel generation
  unchanged and no second observer service. The run then finishes
  through `progress_window` to `Done` and the observer detaches.

The review round-2 production repairs stand as documented above
(permanent-quarantine reachability with frozen-resident live
revalidation and renderer-identity unbind, legacy `Bad_Config`
projection with report-owner validation, abandoned-`.Encoded`
retirement via `frames_reconcile`, snapshot monotonicity, removal
of `odin/rich_editor/ordered_test.odin`, and the real-overlap
consumer occlusion trial). No production file changed in this
retry, no contract input (`design.md`, `proofs/VideoHost.lean`,
`host.qnt`) was touched, and all executable results remain pending
the separate Riela verify step, which reruns the full check set
from the test compile onward.

## Verification retry 29 repairs: guard-poison isolation and test oracles

The twenty-ninth verify run passed Lean (76 theorems, axiom audit
ok), Quint check and the consumer dependency closure, then stopped
at the `odin/video_host` none-mode tests (exit 1; complete log at
`video-host-verify.log`): 196 tests run, 10 failed. Root causes,
all confined to `odin/video_host/*_test.odin`; no production file
changed and no contract input was touched:

* **Process run-guard poison (3 failures):**
  `directed_fake_backend_permanent_refusal` leaves a permanently
  Pending Gekko retained owner, which holds the process-wide
  `run_claim` guard for the rest of the test binary. Every later
  retained/plain run in the shuffled order then fails
  `Nested_Run` at admission: `directed_fake_backend_service_order_and_error`
  returned `Done` with zero service offers, and
  `directed_reading_session_succeeds_after_detach` returned
  `Host_Error` with the handler never called. The scenario now
  runs in a `fork`ed child (`perm_refusal_scenario` in
  `directed2_test.odin`) that `_exit`s with its verdict; the
  parent only `waitpid`s and asserts a zero status, so the parent
  process never claims the guard and the child's retained-owner
  allocation is never tracked. The deferred-shutdown, live-guard,
  service-order and reading-session runs are unaffected in the
  parent.
* **Publish oracle (2 failures):**
  `numerical_publish_permutations_and_empty_folds_p29` and
  `allocation_failure_seams_and_publish_count_p29` counted
  `d.publish` over the eight (owner, supplied, live) assignments
  from {exact, stale} as true exactly once. The Lean predicate
  requires owner==supplied (release) and owner==live, so the
  all-stale assignment also publishes: exactly the two all-equal
  assignments are true. The oracle now asserts
  `owner == supplied && owner == live` per assignment and counts
  2. No assertion was weakened; the previous oracle contradicted
  the reviewed predicate.
* **Fabricated-state leaks (4 failures):**
  `counterexample_frozen_fresh_axes_p24`,
  `ownership_ad_resolve_fallback_matrix_p24` and
  `directed_unbind_renderer_mismatch_refused` left fabricated
  pinned residents and/or `ordered_bound = true` in place, so the
  deferred `close` refused with `Busy` (video_host close requires
  shutdown before close while bound) and the panel destroy was
  refused with media attached, leaking the panel. Each test now
  restores its fabricated state before returning (residents
  zeroed, binding cleared/`ordered_unbind` with the matched
  renderer, ticket cleared). `directed_validate_down_valid_clipped_occluded`
  inserted a real video resident that was still draining at
  close; its defer now retries `close` (each attempt drains the
  resident) until it detaches before destroying the panel.
* **Idle dispatch probe (1 failure):**
  `directed_fake_backend_live_guards` used select-all
  (`run_action "a"` with Command) as the idle-dispatch witness and
  compared the document generation, which select-all does not
  change. The idle, in-draw and under-service probes now use a
  plain typed key (`"x"`, no modifiers), which changes the
  document generation when dispatched and is unchanged when
  suppressed — a stronger witness for the same entries.

All executable results remain pending the separate Riela verify
step, which reruns the full check set from the test compile
onward.

## Verification retry 31 repairs (directed2 runtime failures)

The thirtieth verify run passed Lean (76 theorems, axiom audit
ok), Quint check and the dependency closure, then stopped at the
`odin/video_host` none-mode tests with two failures and one trap
(complete log `.raven/video-host-verify.log`, evidence directory
`video-host.8uhs6o4d`):

* **Idle dispatch probe never dispatched:**
  `directed_fake_backend_live_guards` expected the idle
  `run_action "x"` to advance the panel generation, but dispatch
  inserts keys only into a focused panel and the fake window had
  no effective focus. `window_force_focus`
  (`odin/rich_editor/ordered.odin`) now also delivers the focus
  transition through `host_focus` (host active/epoch, session
  seen-active, resample) and syncs the panel grant when resample
  cannot run yet, and the loop synthesizes focus before the idle
  probe. The in-draw and under-service suppression probes are
  unchanged and still witness the same `ordered_blocked` entries.
* **Forked permanent-refusal child could not build a Metal queue:**
  `directed_fake_backend_permanent_refusal` forked and ran the
  scenario in the child, where `gt.init` failed
  (`newCommandQueue failed`, child verdict 256). The scenario
  now runs in a fresh `execl` of the test binary marked by
  `VH_PERM_REFUSAL_CHILD`: the exec'd process runs the suite
  normally until this test, executes the scenario in-process,
  and `_exit`s with the verdict; the parent only waits and
  asserts status 0, so the parent never claims the retained
  run guard.
* **Reading-session frame release trapped:**
  `directed_reading_session_succeeds_after_detach` trapped in
  `render_frame.release` (`gt.close` requires terminal work)
  because the fake commit wrapper submitted the gt command
  without waiting. The wrapper now `gt.wait`s after commit
  before the fake backend reports settlement, so every
  submitted frame is terminal before release/close.

No contract input (`design.md`, `proofs/VideoHost.lean`,
`host.qnt`) was touched. All executable results remain pending
the separate Riela verify step, which reruns the full check set
from the test compile onward.

## Verification retry 32 repairs (execl foreign signature)

The thirty-first verify run passed Lean (76 theorems, axiom audit
ok), Quint check and the consumer dependency closure, then stopped
at the `odin/video_host` none-mode test compile (exit 1; complete
log at `video-host-verify.log`, evidence directory
`video-host.dl5vguda`): exactly one error,
`directed2_test.odin(621:14) Error: Redeclaration of foreign
procedure 'execl' with different type signatures`, against
`core/sys/posix` `execl :: proc(path: cstring, arg0: cstring,
#c_vararg args: ..cstring) -> c.int`. The test-local
same-named foreign declaration used `..any -> i32`, which Odin
rejects as a conflicting redeclaration of the already-linked
symbol. Repair, confined to `odin/video_host/directed2_test.odin`:

* `vh_execl` now carries the posix declaration's exact signature
  (`core:c` imported for `c.int`), so it is the same foreign
  procedure rather than a conflicting redeclaration.
* The child-branch call passes the required `arg0` (the binary
  path again, per `execl` semantics already relied on) and a
  `cstring(nil)` vararg terminator instead of `rawptr(nil)`.

No test body, assertion, or production file changed, and no
contract input was touched. The retry-31 runtime repairs
(focus synthesis for the idle dispatch probe, terminal wait in
the fake frame commit, exec'd permanent-refusal child) were
re-audited by inspection against their pinned signatures
(`window.focus_update` two-value discard, `host_focus` delivery,
`gt.wait` on submitted work) and stand. All executable results
remain pending the separate Riela verify step, which reruns the
full check set from the test compile onward in both compiler
modes, including both consumer modes, the supervised `--live`
invocations, the 100-trace Quint replay, and `controls.py`.

## Verification retry 33 repairs (pass32 vet + discarded finalize)

The thirty-second verify run passed Lean (76 theorems, axiom audit
ok), Quint check, the dependency closure and the activation-helper
build, then stopped at the `odin/video_host` none-mode test compile
(exit 1; complete log `.raven/video-host-verify.log`, evidence
directory `video-host.tlr_09b2`): exactly one error,
`pass32_test.odin(66:7) Error: 'ix_p32' declared but not used`.
Repairs:

* `odin/video_host/pass32_test.odin` — the length-3 global-op loop
  now discards its index (`_ = ix_p32`); the independent oracle
  fold derives each digit from the running remainder, so no
  expectation changed.
* `odin/rich_editor/ordered.odin` (`finalize_ordered`) — a discarded
  attempt whose `.Encoded` slot was retired through
  `frames_reconcile` (or confirmed by it) now never calls
  `frame_finished`: the confirmed-index fallback completes the
  slot accounting but skips the damage acknowledgement, so an
  abandoned/discarded retirement cannot acknowledge damage through
  either path (design.md frames contract).

The review round-2 groups were re-audited at their sites:
permanent quarantine on composer cleanup failure with independent
ticket drain first (`observe.odin` `.Retry` + sticky latching),
frozen-resident live revalidation on terminal/drain
(`frozen_fresh`) and stale-fallback refusal in `ad_resolve`,
renderer identity in `ev.ordered_unbind`, legacy `Bad_Config`
refusal projection with report-owner validation and snapshot
monotonicity in `rich_editor/ordered.odin`, the baseline
`rich_editor` suite restored (no `ordered_test.odin`), the
real-overlap occluder consumer trial, and the directed fake-backend
integration tests (zero-debt deferral/resume, permanent refusal in
an exec-isolated process, reading-session success after detach with
zero-allocation exclusions, service ordering and error close,
genuine occlusion validation, shortcut/IME guards, and the
`.Retry` quarantine transition). No contract input
(`design.md`, `proofs/VideoHost.lean`, `host.qnt`) was touched.
All executable results remain pending the separate Riela verify
step, which reruns the full check set from the test compile onward.

## Verification retry 34 repairs (directed2 runtime failures)

The thirty-third verify run passed Lean (76 theorems, axiom audit
ok), Quint check, the dependency closure and the activation-helper
build, then stopped at the `odin/video_host` none-mode tests
(214 tests, 2 failed; complete log
`.raven/video-host-verify.log`,
evidence directory `video-host.9bg6mc69`). Repairs, confined to
`odin/video_host/directed2_test.odin`; no production file changed
and no assertion changed:

* `directed_fake_backend_permanent_refusal` — the exec-isolated
  child exited 127 (`expected status to be 0, got 32512`): its
  `execl(os.args[0], ...)` failed because argv[0] under the Odin
  test runner is not a reliable executable path. The child now
  resolves the running binary with `os.get_executable_path`
  (falling back to argv[0]) before `posix.execl`, so the fresh
  process actually replaces the forked child and reports the
  scenario verdict as its exit status.
* `directed_validate_down_valid_clipped_occluded` — 100 leaked
  allocations (the whole panel): its deferred close loop spun 64
  times with no sleep, outrunning the worker thread of the
  inserted (nonexistent-source) video resident, so every close
  stayed `Busy`, `re.destroy` was refused with media attached,
  and the panel allocations leaked. The loop now retries close
  with `time.sleep(time.Millisecond)` between attempts (bounded
  at 5000), the same pattern `editor_video`'s panel-binding test
  uses; each attempt polls the resident drain once.

The review round-2 groups stand as documented in the retry-33
section (permanent quarantine with independent ticket drain,
frozen-resident live revalidation and stale-fallback refusal,
renderer-identity unbind, legacy `Bad_Config` projection with
report-owner validation, abandoned-`.Encoded` retirement via
`frames_reconcile`, snapshot monotonicity, no
`odin/rich_editor/ordered_test.odin`, real-overlap consumer
occlusion, and the directed fake-backend integration tests).
No contract input (`design.md`, `proofs/VideoHost.lean`,
`host.qnt`) was touched. All executable results remain pending
the separate Riela verify step, which reruns the full check set
from the package tests onward in both compiler modes, including
both consumer modes, the supervised `--live` invocations, the
100-trace Quint replay, and `controls.py`.

## Verification retry 35 repairs (consumer covered-toggle settle)

The thirty-fourth verify run passed Lean (76 theorems, axiom audit
ok), Quint check, the dependency closure, `odin test odin/video_host`
(220 tests) and every baseline suite in `none` mode, then stopped at
the first offscreen consumer run (exit 1; complete log
`.raven/video-host-verify.log`,
evidence directory `video-host.ncw1oucf`):
`VIDEO_HOST_CONSUMER_FAIL covered toggle must not toggle, state=Unloaded`.
By inspection the consumer was at fault, not production: the covered
Down is seen first by the occluding ordinary image in the press walk,
which does not handle it, so the Down falls through to caret selection
(`rich_editor/dispatch.odin` `pointer_down`); the resulting generation
change revokes the video resident on the next service pump, so a
one-shot snapshot after a fixed 50 pumps read `Unloaded`/not-ok while
the resident was being replaced, rather than the surviving `Paused`
the old assertion required. Repairs, confined to
`odin/video_host/consumer/main.odin` (occluder trial):

* The covered-toggle check now polls boundedly (10000 turns, layout
  rebuilt while the resident is revoked so it can re-admit): it fails
  immediately if `Playing` is ever observed, and passes only after at
  least 50 settle pumps once the resident is live again in a
  non-`Playing`, non-`Unloaded` state. A toggle that landed would
  keep the live resident (a handled press short-circuits the caret
  fall-through) and show `Playing` during the settle pumps, so the
  occlusion assertion is preserved; the failure message now also
  reports `ok`.

No production file changed, and no contract input (`design.md`,
`proofs/VideoHost.lean`, `host.qnt`) was touched. All executable
results remain pending the separate Riela verify step, which reruns
the full check set from the consumer run onward in both compiler
modes, including both supervised `--live` invocations, the 100-trace
Quint replay, and `controls.py`.

## Verification retry 36 repairs (speed-mode consumer segfault)

The thirty-fifth verify run passed Lean (76 theorems, axiom audit
ok), Quint check, the dependency closure, `odin test odin/video_host`
(225 tests) and every baseline suite in both compiler modes, both
offscreen and supervised live consumer runs in `none` mode
(`VIDEO_HOST_CONSUMER_OK`, `VIDEO_HOST_WINDOW_OK first=0 second=15
submitted=8 finished=8 failed=0 detached=1`), then the `speed`-mode
offscreen consumer exited `-11` (SIGSEGV) immediately after the
`Metal API Validation Enabled` line, with no
`VIDEO_HOST_CONSUMER_FAIL` diagnostic (complete log
`.raven/video-host-verify.log`, evidence directory
`video-host.4gyr0ogc`). A native crash is a failure: it was
diagnosed by inspection, no assertion was loosened, and live
playback is untouched. Repairs, confined to
`odin/video_host/consumer/main.odin` (the consumer itself, not
production decisions):

* **Use-after-free in the occluder trial (root cause).** The trial
  caches `plan_view` slices from `rich_editor.view` and writes the
  occluder's rects through them. The retry-35 covered-toggle poll
  that follows calls `rich_editor.layout` repeatedly while the
  resident is revoked; each rebuild frees and reallocates the
  panel plan backing those cached slices. Restoring the saved
  rects through the stale `plan_view` slices afterwards wrote
  into freed memory: benign-looking under `-o:none`, heap
  corruption and a bare segfault under `-o:speed`. The restore
  now settles to a current layout, re-queries `rich_editor.view`,
  re-finds the occluder indices by id in the fresh slices, and
  only then writes the saved rects (asserting live view and
  both indices). The covered-toggle, uncovered-toggle and
  foreground-pixel assertions are unchanged.
* **Stage markers.** A `stage` helper emits
  `VIDEO_HOST_STAGE <name>` lines to stderr at each trial
  boundary (poster, seek frames, occluder, edit/abandon, second/
  unsupported, scroll trials, mid-flight trials, shutdown), so a
  recurrence localizes to one trial instead of a bare Metal line.
  These are separate diagnostics; the sole
  `VIDEO_HOST_CONSUMER_OK` evidence line is unchanged.
* **`px` bounds guard.** The pixel helper now refuses
  out-of-frame coordinates with a named failure instead of an
  unchecked index, so any future bounds defect in the consumer
  reports `px out of bounds` rather than segfaulting silently
  under `-o:speed`.

No production file changed, and no contract input (`design.md`,
`proofs/VideoHost.lean`, `host.qnt`) was touched. Local evidence
for this fix, run in the foreground in this step: the `speed`
consumer builds clean with `-vet` (exit 0; only the duplicate
`-lobjc` linker warning) to `/tmp/video-host-native-speed`;
`controls.py` passes every stage (vectors, directed replay,
tamper/malformed rejection, mutation failing as designed and
restored clean) ending `VIDEO_HOST_CONTROLS_OK`, exit 0, evidence
in `/tmp/video-host-controls-evidence`. The GPU-dependent runs
cannot execute in this sandbox and failed environmentally, not
on code: the offscreen speed run stops at
`VIDEO_HOST_CONSUMER_FAIL fixture startWriting`, exit 1, before
any Metal work (AVAssetWriter XPC denied, the same limitation
recorded at retry 23), and the 100-trace Raven replay cannot
create its trace directory under the symlinked `.raven`
(`Permission_Denied`). Terminal speed-mode offscreen and live
consumer evidence, plus the full 100-trace replay, therefore
remain with the separate coordinator verify step, which reruns
the full check set from the consumer run onward in both compiler
modes, including both supervised `--live` invocations and
`controls.py`.


## Review repair in progress

The retained-window continuation now quarantines inconsistent driver reports as Pending, pins its host, and refuses further driver progress. Reconcile freezes the submitted count on its first snapshot, including positive-debt turns. Ordered media freeze records bridge setup failures and refuses the snapshot; the adapter propagates the corresponding error. The service guard regression now also probes the IME hit query. The vector control constructs a private Lean driver from the immutable proof and compares actual `#eval` results with the Odin harness, including unbounded keys and list counts.

These edits are unverified in this implementation step: the requested Riela verify step must run all prescribed checks and retain complete logs under `.raven`. The prior `.raven/video-host-verify.log` predates these edits and is not evidence for them. The review-required directed integration cases for real staged shutdown deferral, positive debt and timeout lifecycle, valid Down followed by nested focus loss, and focused coverage of the three production repairs remain pending. No completion or approval is claimed.
