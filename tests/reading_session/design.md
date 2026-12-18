# Finite reading sessions on Darwin

## Observable contract

A session consumes N immutable keys in order. A successful run has N+1 distinct
settled presentations. Presentation 0 covers the initial panel, presentation i
covers the effects of key i (one-based), and only presentation N authorizes
the explicit close. Even an empty plan opens, paints and closes. A presentation
means successful execution of a presentable command buffer, release of painter
pins, current panel acknowledgement and a settled Gekko snapshot. There is no
claim about scanout, visibility behind another window or time spent reading.

Proposed additions in `odin/rich_editor/reading_session.odin` under `#+build darwin`:

```odin
Reading_Session_Status :: enum {
    Incomplete, Success, Invalid, Busy, Allocation, Handler, Timeout,
    Interrupted, Overflow, Host_Error, Device, Unsafe,
}
Reading_Session_Result :: struct {
    status: Reading_Session_Status,
    err: Error,
    ok, safe: bool,
    actions, presentations, last_sequence: u32,
    last_generation: u64,
}
run_reading_session :: proc(p: ^Panel, title: string, user: rawptr,
                            handler: Reading_Handler, keys: []Reading_Key,
                            timeout_ms: u32) -> Reading_Session_Result
```

Only this entry and value types are public additions. Close is an unconditional
terminal operation of the finite API, separate from every key including Cancel.
No document policy, files, media provider, native handles or callback into the
scheduler. Retain existing imports. Keep the pure decision procedures package
private, callable from same-package `#+test` code without opening a window.

* Check main-thread affinity before touching a panel with
  `bool(NS.Thread.isMainThreadStatic())`. Require a ready panel, no adapter, busy operation, focus,
  composition, drag or attached media. Reject nil handler even for zero keys,
  invalid enum values, malformed nonempty slices, titles over 4096 bytes,
  N outside 0..256 and timeout outside 1..60000 ms before opening. Validate
  length before narrowing or indexing. Snapshot keys once into a fixed array
  before callbacks. Use u32 counts and sequences, u64 generation, incarnation
  and epoch. Guard every increment before wrap, including `Frames.next_inc`,
  created/released and panel `generation_ok`. Fail on saturated sequence,
  inconsistent counts or impossible future generation. Use i64 nanoseconds
  after widening milliseconds. No allocations per frame for the protocol.
* Borrow title, panel, allocator and user context through return. Caller retains
  ownership and provides stable storage, including resources reachable by
  callbacks. No concurrent mutation or retaining panel views across changes.
  Share a private implementation of `run_window` with an optional session,
  preserving both existing public signatures and nil behavior. Use the same
  820 by 720 activated config, `reading_viewport`, Normal key mode, nil
  installer, no pointer hook or text bridge, and `window.run` with AppKit.
  Keep the heap Host stable using p.allocator. Pin p.adapters and set p.reading
  before entering Gekko. Reject nested runs and destroy while pinned. A nested
  refusal acquires no new lease and never releases the outer pin.
* Store finite data in run-owned storage with a private optional reference
  from Host. Clear that reference before return even on leak. Completion
  blocks access only stable Host_Slot storage. Release the pin and reset
  reading after cleanup, once. On unresolved host references quarantine the
  Host and keep the panel pinned, disable reading, and return unsafe. No
  retry, destruction or allocator disposal is allowed for quarantined storage.
  The caller must retain dependent storage for process lifetime on unsafe.
  Safe means this invocation has no remaining claim, subject to any prior
  owner. Failure never rolls back already successful handler mutations.

## State and event ownership

Only the main thread drives decisions. Start waiting with cursor, credits,
epoch and lastSeq zero, no tickets and no close intent. Cursor counts
successful callbacks. Credits count consumed presentations. While waiting they
are equal. Reserve a credit immediately before dispatch, so a rejected handler
can leave credits one ahead. At successful close cursor=N and credits=N+1.
Keep first error, teardown safety and requested-close intent independently
latched. Record the last credited generation and sequence in the result.

A ticket is (epoch, panel generation, slot incarnation, submission sequence).
Use two fixed side entries indexed by the actual `SLOT_COUNT` slots, a latest
encoded ticket and a matching successful retirement candidate. Zero incarnation
means absent. Capture epoch and geometry before encoding. Invalidate on each
new published geometry, even for equal generation, and after every successful
key, even a no-op. Advance epoch, discard candidate and demand a fresh draw.
Never retag an in-flight attempt. A draw spanning invalidation cannot qualify.
A later encode supersedes the candidate. A late older retirement cannot erase
a newer candidate. A new window starts with independent storage.

1. In `host_init` arm the existing service timer for finite runs, including
   before first draw. Extend `timer_needed` only while a session waits. Keep
   the same timer alive across gaps, focus loss and invalid viewport. Timer
   installation failure calls `fail`. A tick is an opportunity to drain,
   never evidence. No new polling loop, timer, sleeps or synthetic frames.
2. Keep `host_resize`, `resample`, `configure`, `layout`, `encode_frame`
   and damage tracking. Fail finite runs on configuration errors even where
   ordinary `fail_on` is selective. Gekko's initial display and geometry
   invalidations already schedule drawing. Merge requests into one pending
   bit per current demand. Use one finite wake site through `display_wake`
   with fresh true for a new demand even on a clean panel. Suppress duplicate
   requests from settle, resize, key and service while queued or covered by a
   current attempt. Clear queued on draw entry. Fold pending work into a draw
   already painting that epoch. At capacity preserve deferred demand until
   capacity returns. Invalid viewport waits for valid resize. Use
   `window.defer_frame` before GPU work for transient pressure and wake
   once on the corresponding recovery event. Fail unexplained persistent
   Busy without a recovery source. Never retry every tick for dirty alone.
3. In `host_draw` keep reservation, cancellation and `frames_encoded`.
   Tag only a real encode with f.sequence, returned gen and slot inc.
   Check completion installation via `gm.on_complete`. On failure reject
   draw, fail and reconcile the uncommitted obligation. Gekko may abandon
   even after a true draw return. It increments submitted only after attach
   and stop checks. Outside that draw use `reconcile_now` or, on the next
   draw, reconcile through f.sequence-1. Capture identity before
   `frames_reconcile` clears slots. Confirmed slots transfer pins through
   `rp.submit`. Abandoned slots require checked `rp.abort` and retirement,
   retain damage, invalidate their candidate and rearm once if still live.
   An abandoned sequence may be reused with a distinct incarnation.
4. Leave `slot_complete` as the release-store of SLOT_OK or SLOT_ERR from
   `gm.completed`. In `drain_slots` acquire-load, save identity before
   clearing, use `frames_confirm` (completion can precede reconciliation),
   submit any open frame, `rp.complete` its token, require `frames_complete`
   Done and call `frame_finished` with the actual generation. Only successful
   execution AND pin settlement can acknowledge success. A stale generation
   returns Stale and preserves newer damage. Ignore duplicate or mismatched
   logical events. A real occupied slot with inconsistent ownership fails
   closed. Never free a possibly executing pin on submit failure. Follow
   the existing retry on proven completion, check abort and retain any
   unresolved resources. Any real device error, even on an older slot, wins
   over any candidate in the same batch.
5. Decide once in `service_tick` after the whole drain and reconcile batch,
   outside draw and all client callbacks. Require a live unstopped window,
   no pending geometry or redraw, active focus, valid current layout,
   clean panel with acked == generation, `frames_drained`, no deferred
   work and a successful retirement identical to latest with current epoch
   and generation. Require `window.gpu_snapshot(w).settled`, failed=0,
   finished=completed=submitted=that ticket's sequence > lastSeq. An early
   host completion may wait for Gekko's handler and vice versa. Preserve
   the candidate while waiting. Never use a count delta alone. Read the
   pinned Gekko Window fields only inside this adapter where no accessor
   exists (callbacks, phase, stopped, failure, depth, in_draw, dirty,
   deferred_display and metrics_stale). Do not write them. Cross-check
   `window.current_metrics` against the sampled metrics. Never credit a
   stale, skipped, abandoned, failed or merely queued presentation.
6. Consume once, update lastSeq and last_generation and clear candidate.
   If cursor=N latch close intent before `window.request_close`, then
   prohibit further progress. Otherwise deliver keys[cursor] exactly once.
   Extract the guarded handler invocation from `host_read_key` into a
   shared private helper accepting a decoded Reading_Key. The ordinary
   path retains `reading_key` mapping, busy guard, fail and dirty wake.
   The finite path invokes the same helper under the service tick's existing
   h.busy guard, without recursively entering the guarded event hook.
   Do not hold p.busy across this call. The handler can use
   `replace_reading(p, text, store)`, which initializes new commands before
   destroying old ones, resets scroll and bumps generation on the same
   Panel. Check returned Error before incrementing cursor. Revalidate
   panel identity, readiness, pin, window, time and errors after return.
   On success advance cursor and epoch. Only if still live, demand one
   display even when generation is unchanged. Never run the next key on the same tick.

## Interruption and release

Disable physical key and scroll delivery to the panel during finite runs
(consume key events without invoking the handler, nil scroll and pointer).
Leave native close available. Before first active focus wait with the deadline
running. Once active, loss interrupts the session. A focus change or resize
inside a handler latches interruption and suppresses nested panel work.
Reject nested ticks and defer nested draws before encoding. Guard callbacks
that can reenter the owner, including during startup and resampling. A timer
firing within Gekko dispatch must not reconcile an on-stack draw. Disallow
client event pumping, blocking, foreign-thread access, direct panel field
writes and externally supplied damage acknowledgements.

Start `time.tick_now()` at entry. Compare `time.tick_since` with the budget
using >= at startup, service, before spending, after callbacks, before
requesting success and after window.run returns. Expiration is sticky.
The existing 20 ms service cadence covers a missing first frame and idle
gaps. No progress depends on a tick count. This is a deadline for accepting
success under cooperative callbacks. AppKit can suspend delivery, and
Gekko's `window_drain_blocking` records Drain_Timeout after 5 s but continues
waiting for finished=submitted. A hard return deadline under a hung driver
or callback is impossible with this API. Bound native verification externally
with a parent process timeout, kill and reap the owned child on expiry, fail
the check and never infer safe release from expiry.

Resolve concurrent observations in this order.

1. Reject invalid arguments, conflicting ownership and failed allocation
   before dispatch. No acquired resources means safe=true for this call.
   Pair every partial init with cleanup according to h.up and Gekko's
   init-entered rule. Preserve Gekko preflight rejection without pretending
   a close hook ran.
2. Latch first observed cause. For one service batch check host/device and
   settlement failures, stopped/native close or interruption, then deadline
   before progress. If an earlier cause exists, keep it. A handler error
   preserves its exact Error, consumes the prerequisite, never counts the
   failed key and stops even if the handler dirtied the panel. Successful
   handler followed by interruption counts the callback but authorizes no
   further work. Use `fail` and the single Gekko stop gate. Requested reason
   alone cannot distinguish failure from intentional completion.
3. In `host_close` freeze progress first. An absent success intent or a
   reason other than Requested rules out success. Continue obligatory
   settlement even on failure. Keep `frames_close`, timer invalidation,
   drain/reconcile and the existing 3 s host close bound. No close-time
   credit. Check `rp.painter_destroy` before destroying the text painter.
   If pinned or undrained, retain dependent storage and mark leaked. Release
   timer and block and clear native borrows on all paths. Inspect h.err,
   h.failed, h.leaked, slots, up bits and close observation before freeing
   Host. Never free a callback target whose last access is uncertain.
4. Compute safe independently. Require proven release of every acquired
   resource, no leak, balanced slot obligations and successful Gekko drain.
   Conservatively report unsafe on GPU error, drain timeout, inconsistent
   counters or unproven teardown even when another cause was recorded.
   Only retain physical pins where ownership is unresolved. A clean handler
   rejection, early native close or session timeout can be safe. Unsafe
   overrides status, retaining the first Error. Otherwise map the first
   cause to the matching status, including Host_Error for setup or paint
   errors and Incomplete for missing evidence.
5. Set ok and Success only for safe, timely, error-free completion with
   exact N and N+1 counts, intent, exactly one Requested close hook,
   `window.result_ok(result)`, Requested result, result.gpu.settled and
   final submitted=lastSeq with unchanged credited generation and clean
   panel. A late failure vetoes provisional close. Never derive success
   from the default value of a result or from run_reader's boolean pair.

## Verification obligations

`Session.lean` models the owner decision after physical event classification.
Map absent evidence to zero incarnation, stable to the consistent snapshot,
clean to current acknowledged geometry with no pending redraw, active to
dispatch permission and fatal to any pre-decision veto. Stop also covers
late teardown failure. Invalidate represents a new geometry demand. A
successful key advances epoch internally. The observe transition combines
reservation and callback outcome atomically for accounting. Nested failures
are latched and applied before another observation. Closed means intent.
Trace induction bounds cursor and credits, relates credits to increasing
submission numbers and proves N+1 at close. Stale samples cannot advance
or close. A valid sample progresses once. The sequence fence is monotone
over arbitrary intervening traces, so a consumed sequence stays ineligible
even after further resizes and actions. Failure is absorbing.
These are conditional safety and single-step progress results over natural
numbers. They assume honest native evidence and checked arithmetic. They
do not prove the adapter, eventual GPU completion or elapsed time.

Acceptance requires all of the following in the implementation and test stages.

* Generate differential vectors by evaluating the Lean functions with a
  separate Lean driver. Compare production Odin preflight, eligibility and
  transition outputs field by field via a same-package test. Include zero,
  one, 256, rejected 257, time boundaries, max-width values and overflow
  guards separately, each independent false gate, absent evidence, same
  generation replay, stale incarnation, equal or older sequence, resize,
  mismatched snapshots, handler rejection, final close and late failure.
* Independently model both slots, ticket selection, wake coalescing, cursor,
  deadline, abort, stop and release in Quint. Store op=init initially and
  every op and input in post-state. Check invariants and replay named and
  seeded random ITF traces with `--backend rust`. Exercise completion before
  reconciliation, reversed completions, failed older slot, abandon/reuse,
  duplicate completion, pressure, focus, resize, no-op and native close.
  Apply decoded inputs only to real production transitions and compare all
  observables at init and every step. Record seed, trace and first mismatch.
  Minimize regressions. Require pristine pass, one targeted mutation
  (remove epoch equality on an otherwise matching stale ticket) failing
  at the predicted decision and field, then restored pass. A build error
  or unrelated mismatch cannot count.
* Run debug and speed with `-define:ODIN_TEST_INLINE=true` and allocation tracking, allocator failure, nested
  run and destroy refusal, partial startup and cleanup tests. Compile an
  external consumer. Test the ordinary key map including repeat, modifiers,
  Shift-Space, confirm and cancel. Verify nil-session timer and input behavior.
* Require actual Darwin windows with Metal validation and a bounded child
  watchdog. Log real per-credit ticket, generation, acknowledgement, drained
  slots and snapshot before each handler and before close using bounded
  test storage. Assert exact keys and text through 第一章 → 第二章 via
  `replace_reading`, a no-op with distinct sequence, resize and final
  clean panel before return. Match counts, last sequence and close reason.
  Open a second window in process. Exercise empty plan, handler error,
  timeout, early close, safe destruction and unsafe refusal. No skipped
  native run, sleeps as evidence or fabricated completion.
* From root run `mise run build:port-raven` and
  `mise exec -- python -B tests/reading_session/check.py`. Log full commands,
  outputs and exits. Publish manifest.json only after success under fresh
  READING_SESSION_EVIDENCE with complete true, empty failures and skipped,
  and distinct nonempty relative logs for exactly lean, vectors, quint,
  replay, debug, speed, consumer, native and mutations. Separately require
  `mise run test:rich-editor ::: verify:packages`. All implementation,
  differential, model, mutation and native evidence is pending at design time.

## Design verification evidence

All log paths below are relative to the checkout. The root Raven link points
outside the writable sandbox. The isolated project at
`tests/reading_session/.raven/project` uses the same mise.toml, linked source
and audit files and a local .raven. No vendor or workflow changes were made.

| Command | Exit | Complete log |
| --- | ---: | --- |
| Root `mise run build:port-raven` (linker denied write) | 1 | `tests/reading_session/.raven/build.log` |
| Isolated build setup (mise state write denied) | 1 | `tests/reading_session/.raven/build-local.log` |
| Isolated `mise run build:port-raven` | 0 | `tests/reading_session/.raven/build-isolated.log` |
| Isolated `.raven/raven lean prove tests/reading_session/Session.lean` (final audit, 144 declarations, 47 theorems) | 0 | `tests/reading_session/.raven/prove-final.log` |
| Root `mise run test` (scratch write denied) | 1 | `tests/reading_session/.raven/test.log` |
| Isolated `mise run test` (parity:rich-editor could not acquire a Metal device) | 1 | `tests/reading_session/.raven/test-isolated.log` |

The repository suite remains unverified beyond that failure. No earlier
reading-session review or reading-session-check.log was present in this run.
