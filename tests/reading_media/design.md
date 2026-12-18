# Embedded images in finite Darwin reading sessions

This addendum supersedes only the provider omission in the approved
[session design](../reading_session/design.md). Preserve its model, replay,
proof, public results and scheduling. No prior reading-media review or retry
log was present. The session review's deferral, device and allocation checks
remain regression requirements.

## Smallest production change

In Darwin rich_editor/reading_session.odin import rp "../rich_paint" and use

```odin
run_reading_session :: proc(
    p: ^Panel, title: string, user: rawptr, handler: Reading_Handler,
    keys: []Reading_Key, timeout_ms: u32, media := rp.Media_Provider{},
) -> Reading_Session_Result
```

Change the Client literal passed to run_window_impl to
`{user = user, viewport = reading_viewport, media = media}`. Keep handler and
&sess separate. Document the borrow at the entry point. Six-argument calls
remain valid. A nil draw leaves slots empty even with non-nil media.user.
Forward the pair unchanged, as run_reader does. The handler receives user,
the draw receives media.user. No concrete image import in the editor, new
GPU API, observer, document policy, per-frame allocation or new loop.

The same activated 820 × 720 window uses Normal keys, no text bridge and
the existing physical key and scroll suppression. Host copies Client once.
host_draw → encode_frame(..., h.client.media) → prepare_locked → rich_paint
preparation captures the provider by value in the panel record. build_media
checks IDs even without a draw, matches published to raw rectangles and
keeps raw order. encode_panel sets the pixel scissor, invokes draw for each
visible op and restores the full target. There may be zero or many calls per
attempt and multiple attempts per demand. A draw is never a presentation.

## State and bounds

Keep the actual entry checks in order. Require a non-nil ready panel, readable
key storage (the implementation scans nonempty keys before the length gate),
non-nil handler even for N=0, title length 0..4096 bytes, N=0..256, timeout
1..60000 ms and valid Previous through Cancel values. Excess keys give
Overflow. Invalid input or off-main invocation gives Invalid. Reject busy,
adapted, composing, dragging or media_attached panels with Busy, then check
generation capacity. Use an unfocused panel as in the approved contract.
The entry has no separate focused check. Never attach an observer during
the call, including inside a handler. This is a caller obligation since
attach_media_observer itself does not test adapters. Snapshot keys in fixed
storage. Begin the monotonic budget before run_window_impl with widened i64
nanoseconds. Keep all existing saturation checks.

Start cursor, credits, epoch and fence at zero with no candidate, failure
or close intent. Counts, epoch and sequence are u32 in production, generation
and incarnation u64. Keep two Host slots. Reserve before encode, capture epoch
before and generation from preparation, install completion before publishing
latest (epoch, generation, nonzero incarnation, sequence). Gekko owns commit
and presentation. Reconcile against submitted outside the attempt. Abandon
only uncommitted work, abort its pins and allow sequence reuse with a new
incarnation. Confirm even early completions before completing tokens and
slots. An older success cannot displace a newer candidate. Preserve deferred
demand on Busy with occupied slots, fail unexplained Busy without recovery.
Resize invalidates the epoch. Never relabel in-flight work.

At the existing 20 ms service tick drain and reconcile the whole batch first.
Require live active dispatch after first focus, stable current metrics, drained
slots, current clean acknowledged layout, no pending display or deferral,
latest equal to successful retirement in current epoch and generation, and
submitted = finished = completed = ticket sequence strictly above last_seq
with zero failures. Reserve one credit and update the fence and last_gen.
At cursor=N latch close intent and request close. Otherwise deliver exactly
keys[cursor] under the host guard. Only a successful live key advances cursor
and epoch and requests fresh display, even for a no-op. Never dispatch twice
in one tick. Preserve cursor ≤ N, cursor ≤ credits ≤ cursor+1,
credits ≤ last_seq, cursor ≤ epoch, equality of credits and cursor while
live and open, and N+1 credits at close intent. A rejected handler keeps its
credit. No close-time credit or rollback of a replacement.

## Ownership and release

* One main-thread owner supplies stable panel, allocator and backing memory,
  title, handler context, callback code and provider context through return.
  Host uses p.allocator and pins adapters with reading enabled. Nested run or
  destroy cannot acquire ownership. During encode both h.busy and p.busy
  protect the callback. No event pumping, blocking, asynchronous use, panel
  mutation, manual acknowledgement, ending the encoder or presenting. The
  handler outside encode may call replace_reading(p, text, store). It builds
  new commands before dropping old ones, resets scroll and bumps generation.
  Discard views before replacement.
* The encoder, Media_Draw pointer, renderer, target and borrowed device expire
  with the synchronous call. Honor clip and clip_px. Keep only copied scalar
  observations. The caller owns a distinct rich_images.Set per renderer
  session. Preload immutable keyed images with add before entry (64 slots,
  64 MiB, thumbnail edge 1120, zero ID means failure). Keep IDs and sources
  stable across replacement. No begin_view, eviction, reuse of keys for new
  content, clear, destroy or renderer transfer while borrowed. The provider
  alone may lazily create its painter and upload each texture, releasing its
  decoded bitmap on upload. Keep the painter, textures, remaining bitmaps and
  allocators alive through all submissions, including partial draw failure.
* On safe return this invocation has released its claim. After checking for
  any outer lease, destroy the panel and call rich_images.destroy once, then
  release contexts and allocators. This includes clean rejection and timeout.
  A nested safe Busy confers no release right over the outer call. Plan for
  unsafe before entry using storage that can survive process lifetime.
  On any !safe retain the entire dependency graph for process lifetime,
  disable reuse and destruction even if the physical pin has dropped.
  Quarantine specifically keeps leaked Host and adapter pin with reading
  disabled. Host.session is cleared, completion blocks reference only stable
  slots, and leaked Client may still contain the provider pointer. Never
  infer release from return alone, a callback result, close intent or timeout.

## Failure ordering

1. Preflight or Host allocation failure acquires no provider resources.
   Preserve first latched cause and host error as recorded by the adapter.
   A false draw stops encoding with rp.Error.Callback. encode_frame ends
   the overlay, attempts abort and maps to .Paint. host_draw releases its
   block, cancels the reservation and calls fail before publishing a ticket.
   No credit for that attempt. Clean forced rejection gives .Host_Error,
   .Paint, safe and !ok. Earlier credits remain. An abort attempt alone
   cannot certify release.
2. Host, settlement or GPU failure wins over progress in a batch, then
   stopped/non-live or interruption, then expiry (elapsed >= budget), then
   eligibility. Focus loss after activation interrupts. Handler error
   latches Handler with the returned error on a clean path. Check time again
   after successful dispatch. Never retry a rejected draw as capacity pressure.
3. Freeze at close, stop frames, invalidate timer, drain/reconcile and check
   painter destruction. Keep the 3 s host wait and Gekko drain semantics
   (5 s timeout can still wait for completion). session_finish first overrides
   status with Unsafe for quarantine, leak, undrained frames, painter destroy
   failure, GPU failures, Gpu or Drain_Timeout. Use recorded host error or
   GPU if absent. Host drain failure can itself set h.err to GPU.
4. Otherwise safe=true. Success alone sets ok, requiring timely, error-free,
   unfailed intent, exactly N actions and N+1 presentations, one Requested
   hook, Requested result without failure, settled final GPU with submitted
   equal to last_sequence and unchanged clean last_generation. Late expiry
   vetoes success. Preserve cause mapping and existing fallbacks including
   Device for clean renderer or pre-submit device failures, Allocation,
   Overflow, Host_Error and Incomplete. No scanout or hard return guarantee.

## Proof boundary

Provider.lean imports the unchanged ReadingSession module. Instrument owner
events with Boolean callback outcomes. Project accepted draws to no owner
event and rejected draws to stop before another decision. This assumes
honest classification by the adapter. projection proves fold equivalence
for every initial state and mixed trace. accounting inherits Inv from reset.
rejection_freezes fixes the entire state except the failure bit over any
suffix, including after provisional close. credit_source requires a nonfatal
eligible observation, matching generation and strictly newer settled sequence
than the prefix fence. after_key excludes every sequence at or below the
consumed one across arbitrary intervening events. Nil or invisible draws
need no event. These Nat results assume checked native arithmetic. They
cannot establish forwarding, callback truth, clipping, allocation, actual
GPU settlement, timing, release or liveness. Keep all existing Quint bounds,
invariants, vectors and replay obligations unchanged.

## Acceptance for implementation and independent tests

Run from root after `mise run build:port-raven` using
`mise exec -- python -B tests/reading_media/check.py`.

1. Audit both Lean files with .raven/raven lean prove. Build a separate
   importing Odin package against public Emaki collections only (plus
   standard libraries). No vendor, internal, fixture or test helper imports.
   For the recorder's encoder parameter use base:intrinsics
   `type_proc_parameter_type(rp.Media_Proc, 1)`. Exercise both arities.
   Run debug -o:none and -o:speed with tracked allocation, inline main-thread
   execution and failure on leaks or bad frees. Include failed setup and
   cleanup. Check the change adds no allocation to the frame path.
2. Require actual macOS Metal windows with MTL_DEBUG_LAYER=1. Bound each
   session (e.g. 10 s) and child process (e.g. 60 s, kill and reap on expiry).
   Fail on unavailable device, validation error, skipped case, missing
   completion marker, unexpected exit or timeout. No sleep-based evidence.
3. Embed two deterministic opaque PNGs of different colors and dimensions.
   Check independent fixture bytes, add results, dimensions, distinct keys
   and IDs 1 and 2 on one fresh Set. Use rich.store_init and store_restore
   with rich.PLACEHOLDER and one .Block Rich_Element at byte zero per store,
   matching returned ID, Image and tall clamp_metrics for partial clipping.
   Initialize with rich_editor.init. Wrap rich_images.provider(&set) with
   separate stable recorder context, delegate synchronously with the original
   user and exact arguments, and require true and uploads 1 then 2. Record
   bounded scalar events (e.g. 256 entries, overflow fails), no raw borrows.
   Require one or more successful ID 1 draws, exactly one Next handler with
   original context and clean current acknowledged first generation, a
   successful replace_reading on the same panel with advanced dirty
   generation, then one or more ID 2 draws and no cross-phase IDs.
4. Compare each phase's samples with the corresponding current editor.view
   at handler entry and after success before destruction. Compute full
   translated raw slot and intersection with published rect, text viewport,
   panel bounds and clip independently. Require finite positive dimensions,
   strict partial clipping, correct scales and nonempty in-target half-open
   clip_px using each clamped ceil(edge / logical * pixels - 0.5).
   Require Success, None, ok, safe, actions=1, presentations=2,
   last_sequence >= 2, matching final generation and ack, clean panel and
   successful destruction. These are public observations of the settlement
   gate. Neither uploads nor draw counts alone demonstrate settlement.
5. Omit the provider on a visible image with empty plan and require success,
   zero actions, one presentation and no upload. Force false after real
   delegation on first draw and separately after replacement. Expect the
   clean Paint failure above with (actions,presentations) respectively
   (0,0) and (1,1), no later callback and no final credit. Check attached
   observer rejection before drawing. Inside draw require Busy for nested
   session, replace_reading and destroy, with no recursive handler or draw.
   Keep a live tombstone recorder after safe release, run another bounded
   window in process and assert counters unchanged and no late entry before
   any dereference of freed state. Unsafe is never a passing native outcome.
6. Stage production sources privately with imports resolving to that tree.
   Pass the same native consumer clean, remove exactly the Client media
   assignment once, rebuild and require a runnable mutant failing specifically
   for missing first provider draw and zero uploads (e.g.
   READING_MEDIA_PROVIDER_DROPPED before any replacement). Restore exact
   bytes, rebuild and require success. Reject unrelated failures, compile
   errors and stale binaries. Leave the checkout and session tests untouched.
7. Require fresh READING_MEDIA_EVIDENCE. Only after every check succeeds
   publish manifest.json with complete true, failures and skipped both [],
   and stages exactly lean, consumer, debug, speed, native, failures,
   mutations. Use distinct nonempty regular relative logs within that
   directory with commands, full output and final exits. Negative-test
   skip and timeout handling. Coordinator separately requires
   `mise run test:rich-images ::: test:rich-editor ::: verify:packages`.

## Design verification evidence

Complete logs relative to tests/reading_media/.raven follow. The root
.raven points outside sandbox write access. The isolated project uses a
local .raven, linked pinned mise configuration, sources and audit tools,
RAVEN_LEAN_SRC set to the checkout, and the supplied checkout-specific
private run directory for temporary files.

| Command | Exit | Log |
| --- | ---: | --- |
| Root mise run build:port-raven (link denied) | 1 | build-root.log |
| Isolated mise run build:port-raven | 0 | build.log |
| Root .raven/raven lean prove tests/reading_session/Session.lean (audit directory denied) | 1 | session.log |
| Isolated .raven/raven lean prove tests/reading_session/Session.lean | 0 | session-local.log |
| Isolated .raven/raven lean prove tests/reading_media/Provider.lean | 0 | provider.log |
| Root mise run test (scratch denied) | 1 | test.log |
| Isolated mise run test (parity:rich-editor GPU fixture init failed, SIGTRAP) | 1 | test-local.log |

Session passed the axiom audit with 144 declarations and 47 theorems.
Provider passed with 42 declarations and 21 theorems, including generated
declarations. Both audits allowed only propext, Classical.choice and
Quot.sound. The repository suite did not pass. Native acceptance, consumer,
mutation and release evidence remain for the implementation and test stages.
