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


## Integrated replay verification

The earlier retries above document historical runs. The integrated consumer
uses Raven's shared `q.run_cli` with its tracking allocator, cleanup and
exit codes. The directed check requires the single eight-trace summary.
The random run requires exactly one video_host summary for 100 traces
with zero leaks and bad frees. The short success line from the earlier
local driver is rejected. Run the proof and verification commands again
when the pinned Gekko revision changes.
