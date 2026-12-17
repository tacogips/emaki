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
