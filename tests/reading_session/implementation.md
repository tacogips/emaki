# Finite reading sessions — implementation and review-fix record

Implements `.riela/workflows/reading-session/README.md` (finite sessions in
`odin/rich_editor`, evidence under `tests/reading_session`) and addresses
every blocking finding in `tests/reading_session/review.md` from the
rejected review (`approved: false`). No vendor, workflow or dependency
changes; no commit or push.

## Review findings fixed

1. **Pinned-painter teardown retention** (`odin/rich_editor/window.odin`,
   `host_close`): `.Painter` is cleared from `h.up` only when
   `rp.painter_destroy(&h.painter) == .None`; `.Text_Painter` (and
   `gtext.painter_destroy(&h.tp)`) runs only when `.Painter not_in h.up`.
   A `.Pinned` destroy retains both bits, sets `h.leaked` and
   `sess.painter_destroy_failed`. `tests/reading_session/check.py`'s
   quarantine anchor was updated to the new `== .None` form (still unique).
2. **Pin-settlement acknowledgement** (`drain_slots`): `frame_finished`
   now receives `settled_ok`, not the raw GPU `ok`, so a failed
   `rp.submit`/`rp.complete` retains panel damage and `acked`.
   `rp.complete` failure also marks `h.leaked` (unresolved pin).
3. **Residual resources / inconsistent counters**: `run_window_impl`
   treats `h.up != {}` as `h.leaked` before freeing/quarantining the Host
   and snapshots `sess.up_remaining`. `session_finish` is `Unsafe` when
   `sess.up_remaining`, `result.gpu.finished != result.gpu.submitted`, or
   `completed + failed != finished` (compared widened to `u64`).
4. **Reentrant focus** (`host_focus`): when `h.session != nil && h.busy`
   and the session is neither closed nor frozen, focus latches
   `.Interrupted`, calls `fail(h, .Closed)` and returns without
   `resample` — mirroring `host_resize`.
5. **Public surface**: `session_service`, `session_expired`,
   `session_finish`, `session_args_check`, `session_stop`,
   `session_ticket_equal`, `session_eligible` (`reading_session.odin`),
   `invoke_reading_key` (`reading.odin`) and `run_window_impl`
   (`window.odin`) are now `@(private)`, as are the mutable adapter
   types `Host`, `Host_Slot` and `Up_Item` that those procedures take.
   Same-package tests and the replay adapter (which uses only the
   remaining public pure transitions) still build; the external
   consumer and `odin/editor_video` still build with `-vet`.
6. **Post-handler liveness + duplicate display**: after a successful key,
   `session_service` revalidates `h.failed`, `sess.frozen`,
   `h.win != w`, `w.stopped`, `w.phase != .Live`, `h.panel == nil`,
   `!h.panel.ready`, `h.panel.adapters == 0` before demanding display
   (latching `.Host`/`.Interrupted` via `session_latch` when not closed),
   and skips `window.request_display` when `w.dirty || w.deferred_display`
   is already queued. `service_tick` applies the same finite-session
   suppression (and only wakes while the session is waiting), so a key
   no longer requests display twice on one tick or on later ticks while
   a display is already queued.
7. **Tests and replay fidelity**: see below.

## Model/replay GPU-error accounting (finding 7.4)

Real Gekko (`vendor/gekko/window/frame.odin:gpu_record`) increments
`failed` + `finished` on error, never `completed`, and a completion
proves `submitted` reached the frame sequence.

- `tests/reading_session/session.qnt`: `doRetireErr` no longer increments
  `completed`; it advances `submitted` to `t.seq` when the slot was
  encoded (`st == 1`), matching `doRetireOk`. `inv_retired` now bounds
  `retired.seq` by `finished` (+ outstanding submitted slots) instead of
  `completed`, since a retired ticket can follow a failed older frame.
  `failedOlderSlotTest` now also expects `completed == 0`,
  `finished == 1`, `submitted == 1`.
- `tests/reading_session/replay/main.odin`: `apply_retire` increments
  `finished` always, `completed` only on success, and advances
  `submitted` for an encoded slot on both paths.

## Tests added

`odin/rich_editor/reading_test.odin`:

- `reader_key_map_full`: Shift-Space (`49`+`.Shift` → `Page_Up`, plain →
  `Page_Down`, both repeat-allowed), repeat-allowed `Up`/`Down`/
  `Page_Up`/`Page_Down`, repeat-rejected `Previous`/`First`/`Last`/`Next`,
  `.Control`/`.Option` (with and without `.Shift`) rejection across
  representative keys, `.Command` rejection, non-`Down` rejection.

`odin/rich_editor/reading_session_test.odin` (all added to
`VECTOR_TESTS` in `check.py`):

- `session_timer_and_input_suppression`: `timer_needed` for nil session
  (idle / deferred / occupied) vs active, closed, failed, frozen and
  host-failed sessions; `host_read_key` consumes keys without invoking
  the handler under a finite session and invokes under nil session;
  `host_scroll` is ignored under a finite session (no resample) and
  scrolls under nil session.
- `session_allocator_failure`: first-allocation failure
  (`Fail_State{fail_at = 1}`) in `run_reading_session` →
  `.Allocation`, `safe == true`, `p.adapters == 0`.
- `session_preflight_busy_nested`: `.Busy`/safe refusal for `p.busy`,
  `p.adapters`, `p.focused`, `p.comp.active`, `p.dragging`,
  `p.media_attached`; nested run + `destroy` refusal while pinned
  (`adapters == 1`, pin undisturbed) and while busy, plus a literal
  reentrant handler (invoked under `h.busy` via `invoke_reading_key`)
  whose nested `run_reading_session` and `destroy` both refuse `Busy`
  without disturbing the outer pin.
- `session_finish_unsafe_counters`: `up_remaining`,
  `finished != submitted`, and `completed + failed != finished` each
  map to `Unsafe`/`safe == false`.
- `session_pinned_teardown_retention`: real painter held via
  `rp.ledger_begin` so `painter_destroy` is `.Pinned`; `host_close`
  retains `.Painter` + `.Text_Painter`, marks leaked /
  `painter_destroy_failed`, and the ledger stays non-idle.
- `session_drain_pin_damage`: `rp.submit` failure (bogus frame) and
  `rp.complete` failure (bogus token) in `drain_slots` retain
  `p.dirty`, leave `p.acked` unchanged, and fail the host/session
  (complete failure also marks leaked).
- `session_reentrant_focus_resize`: busy `host_focus` and `host_resize`
  latch `.Interrupted`, fail the host, and never resample (viewport
  counter stays 0, generation unchanged); non-busy focus still
  resamples and records first-active.

## Verification (this run, foreground)

Scratch used a private directory under the sandbox `TMPDIR` build root;
the full `check.py` suite cannot obtain a Metal device inside this
sandbox (`gputest.init: no Metal device available` — pre-existing GPU
tests fail identically here, and unsandboxed execution was refused by
the tooling), so the device-bound stages (debug/speed GPU tests and
native windows) are compile-verified and logic-verified here but must
be re-run by the reviewer's `check.py` invocation, which previously
passed them with a device. Observed results:

| Check | Result |
| --- | --- |
| Quint named tests (`--backend rust`, seed 12345) | 15/15 pass |
| Replay adapter on named ITF traces | pass, `leaks=0 bad_frees=0` |
| Replay tamper controls (`replay_controls.py`) | pass (`abandonWake`, `newestFirst` rejected/restored) |
| Random replay (`raven quint test safe 100 60 12345`) | pass, 100 traces, `leaks=0 bad_frees=0` |
| Lean `Session.lean` + `Vectors.lean` | pass (144/47 and 170/69 decls/theorems, standard axioms only) |
| External consumer build+run (`-vet`) | pass, `Invalid/safe` on nil panel |
| Mutation control (epoch-check removal) | pristine pass → exact predicted mismatch (exit 1) → restored pass |
| New/updated Odin tests (debug, `-vet`, memory tracking) | all non-GPU pass; the 2 new GPU tests fail only at `gt.init` device acquisition in this sandbox (logic additionally probed device-free for `drain_slots` via a not-ready painter: both submit- and complete-failure cases retain damage) |
| Full `odin/rich_editor` suite (debug) | 115 tests: 101 pass, 14 fail solely with `gt.init … Unavailable` (12 pre-existing GPU tests + the 2 new GPU tests) |
| Vector subset (speed) | 15/15 pass |
| Editor replay + native app builds (`-vet`) | pass (native built with pin control on/off paths compile-checked via anchor uniqueness) |

Pending for the reviewer run (device available): `mise exec -- python -B
tests/reading_session/check.py` (all nine stages incl. native Darwin/
Metal windows and the physical pinned-painter quarantine control) and
`mise run test:rich-editor ::: verify:packages`. No evidence manifest
was published by this run because the sandbox has no Metal device.

## Verification (review-fix retry, foreground)

Full harness run from the repository root with
`READING_SESSION_EVIDENCE=$PWD/.raven/reading-session-fix1`:
`mise exec -- python -B tests/reading_session/check.py` — final exit
**1**, complete log `.raven/reading-session-fix1-run.log`, per-stage logs
under `.raven/reading-session-fix1/stages/`, manifest correctly withheld.
Results: `lean` ok, `quint` ok (15/15 named, `--backend rust`),
`replay` ok (named traces, tamper controls, 100 random traces,
`leaks=0 bad_frees=0`), `consumer` ok, `mutations` ok (pristine pass →
exact predicted epoch-mutant mismatch → restored pass). The four FAIL
stages fail only on this sandbox's missing Metal device / LaunchServices:
`vectors` 17 tests with the 2 GPU tests failing at `gt.init`
(`no Metal device available`), `debug`/`speed` 115 tests with 14
device failures (12 pre-existing GPU tests + the 2 new GPU tests) and no
other errors, `native` at app launch (`kLSNoExecutableErr -10827`;
unsandboxed execution was refused by the tooling).

Device-free reruns in the same session, all foreground: the 15-test
vector/key/session subset (now including the literal nested-handler
reentrancy case) passed with `-vet` and memory tracking, exit 0, log
`.raven/reading-session-fix1-vectors15.log`; `mise run verify:packages`
passed, exit 0, log `.raven/reading-session-fix1-verify-packages.log`;
`odin/editor_video` tests compile and run against the privatized
`Host` types (15 pass; 2 unrelated sandbox fixture `startWriting`
failures), log `.raven/reading-session-fix1-editor-video.log`.

Still pending a Metal/window-capable run, and not claimed here: the
device-bound `vectors`/`debug`/`speed` completions (including
`session_pinned_teardown_retention` and `session_drain_pin_damage`),
the real Darwin/Metal `native` scenarios and pinned-painter quarantine
control, `mise run test:rich-editor ::: verify:packages` to completion,
and publication of a fresh `manifest.json`.

## Verification retry: native focus/resize and mutation mirror (foreground)

The verify run of the merge tree failed two stages
(`.raven/reading-session-check.log`, exit 1): `native` with 9 failures
(resize interrupted after the second key; handler-error, timeout-shape
and early-close windows never became key and timed out with
`focus=false`, `credits=0`) and `mutations` crashing in
`shutil.copytree` on the dangling `odin/gekko/lean-odin` symlink.
The integrated checkout uses the following changes.

- **Mutation/quarantine mirrors** use `scripts/odin_snapshot.py` to share
  the exact Gekko checkout through the relative `odin/gekko` alias.
  Other editor source links are copied as private files, so mutations
  cannot write back through a link.
- **Handler vs busy context** (`window.odin`, `reading.odin`): the
  design interrupts only for a focus change or resize *inside a
  handler*, but the adapter latched `.Interrupted` on any `h.busy`
  focus/resize (draw/service included) and dropped first-activation
  recording while busy. `invoke_reading_key` now marks `Host.in_handler`
  around the callback; `host_focus`/`host_resize` latch only there.
  In draw/service context a first activation is recorded, a busy
  resize invalidates the epoch and defers resampling to the owning
  draw/service path, and a post-activation focus loss still
  interrupts. Ordinary (nil-session) paths are unchanged.
- **First focus**. The service can observe Gekko's published effective
  focus when a hook was deferred. Otherwise it waits with the original
  deadline running. Gekko owns initial activation. The service never
  promotes a background window or retries activation.
- **Latch-site trace** (`reading_session.odin`, `reading_trace.odin`):
  `session_latch_at` records the first latch site (string label, no
  allocation); trace output adds a `LATCH cause=... site=...` line
  after the `SESSION` summary so a future native failure names the
  exact interrupt source. The `SESSION`/`CREDIT` formats audited by
  `native_evidence.py` are unchanged.
- **Tests** (`reading_session_test.odin`): the reentrancy cases now
  set `in_handler` for the interrupt expectations, and
  `session_reentrant_focus_resize` adds deferred busy cases (focus
  recorded without resample/interruption; busy resize advances the
  epoch exactly once without resampling).

Observed in this sandbox (no Metal device, no LaunchServices;
unsandboxed execution is refused here, so the device/window stages
remain for the verify environment): full `check.py` run exit 1 with
`lean`, `quint` (15/15 named, `--backend rust`), `replay` (named +
tamper + 100 random, `leaks=0 bad_frees=0`), `consumer` and
`mutations` (pristine pass → exact epoch-mutant mismatch → restored
pass) ok; `vectors` 22 tests and `debug`/`speed` 120 tests fail only
the 14 sandbox `gt.init … Unavailable` GPU tests (2 + 14, no other
errors); `native` fails only at helper app launch
(`kLSNoExecutableErr -10827`). Targeted reentrancy/vector tests and
the external consumer pass with `-vet` and memory tracking, exit 0.
No manifest is claimed by this run; publication still requires the
verify environment's passing `native` stage (real Darwin/Metal
windows, including the pinned-painter quarantine mirror, which now
uses the same snapshot helper) plus the device-bound
`vectors`/`debug`/`speed` completions.


### Native integration check at 962a3fd

The three focused tests for reentrancy, timers and input passed in both
debug and speed builds with memory tracking. On macOS the main session
and empty second session succeeded. Resize lost effective focus after
one action (`LATCH cause=Interrupted site=focus_loss`). The handler-error
and early-close scenarios subsequently timed out with a first responder
but no key window. This run failed and supplies no evidence of quarantine
success. Preserve the interruption and timeout checks during diagnosis.

## Review retry: `.Waiting` deadlock and fail-closed close (7935cfc rejection)

Addresses the two blocking findings in `tests/reading_session/review.md`.
No vendor, workflow or dependency changes; no commit or push. Reviewed
Lean/Quint proofs and the replay adapter are unchanged: the pure
`Session_*` transitions they model are untouched (one retained damage
bit beyond the wake decision).

1. **Capacity-pressure `defer_frame` deadlock**:
   - `odin/rich_editor/window.odin:857` (`service_tick` finite branch):
     an actively queued display is now
     `(w.dirty && w.frame_deferral != .Waiting) || w.deferred_display`,
     and the queue check runs *before* `display_wake`, nested so a
     suppressed wake never consumes `h.frames.deferred`. A parked
     `.Waiting` window therefore wakes via `window.request_display`
     (the only call that clears `.Waiting` in Gekko) once a slot
     retires, instead of stranding until timeout.
   - `odin/rich_editor/reading_session.odin:635` (post-handler fresh
     display): same active-queue definition and ordering.
   - `odin/rich_editor/window.odin:637` (`host_draw` reentrant `h.busy`
     deferral): a finite session sets `h.frames.deferred = true` so a
     no-op presentation (clean panel) still wakes on the next service
     tick. Ordinary (nil-session) readers are unchanged.
2. **Fail-closed gap**: `session_service` now calls
   `window.request_close(w)` when `!w.stopped` on every latched-failure
   return that previously stranded the live window while
   `timer_needed` disables the service timer: the
   `h.failed || sess.state.failed` entry (`reading_session.odin:502`),
   the post-`resample` failure return (`:549`), the exhaustive
   `session_key_done` failure (`:607`), and the post-handler liveness
   failure (`:626`). `window_stop` guards `stopped`/`.New`/`.Closed`,
   so the request is safe on every window state.

### Tests added (`odin/rich_editor/reading_session_test.odin`, all wired into `VECTOR_TESTS` in `tests/reading_session/check.py`)

- `session_service_waiting_wakeup` (`:1165`): a real `window.Window`
  in Gekko's parked state (`dirty`, `frame_deferral == .Waiting`,
  `.Live`, callbacks, fake `Backend`) saturated at `SLOT_COUNT`: the
  tick retains `frames.deferred` and does not display; after a slot
  retires the next production `service_tick` clears `.Waiting` and
  invokes display exactly once.
- `session_host_draw_busy_deferred` (`:1205`): finite busy deferral
  sets `frames.deferred`; ordinary busy deferral does not.
- `session_service_failed_requests_close` (`:1239`): live window with
  `sess.state.failed && !h.failed` receives `request_close`
  (`stopped`, reason `.Requested`).
- `session_post_handler_waiting_wakeup` (`:1264`): Dispatch_Key whose
  handler parks the window in `.Waiting` with deferred demand wakes
  Gekko in the same dispatch instead of dropping `deferred`.
- `session_post_handler_pin_loss_close` (`:1289`): handler dropping
  the panel pin (`adapters == 0`) latches `.Host` and requests close
  in the same tick.

### Observed in this sandbox

Targeted run of the five new tests (`-vet -debug`, memory tracking,
`ODIN_TEST_FAIL_ON_BAD_MEMORY`): 5/5 passed, exit 0. Full
`odin/rich_editor` debug suite: 125 tests, 111 passed; the 14 failures
are all `gt.init … Unavailable` ("no Metal device available" in the
sandbox), the same environmental class recorded above. Per the
README verification-execution section, the full `check.py` gate
(including real Darwin/Metal native windows) is left to the verify
command node and is not duplicated here; no manifest is claimed.

### Regression checks for deferred redraw and shutdown

The mutation stage now isolates three changes in a private source copy.
It drops the epoch check, counts a parked dirty window as queued, or
omits the close request on latched session failure. Each change must
fail its named test with the expected assertions. The same test must
pass before the edit and after restoration. Both the checkout and the
restored copy must match the original file digest. A targeted run passed
all nine invocations with the expected exit sequence 0, 1, 0 per change.
