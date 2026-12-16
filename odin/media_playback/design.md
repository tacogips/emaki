# Local video playback for rich documents

Revised after design-review.md, findings 1–5. This is a specification for implementation and verification. No .raven/media-playback-check.log was present on retry. No passing checks are claimed.

## Scope and source correspondence

The reference is 6937479572a8e8fa83aecd514469fa73a44d409d under .raven/media-reference. Use kit/media/mod.rs for the integer output grid, frame stream and timing rule, driver.rs for ordered reads, delayed drop and recovery, view.rs for control transitions, cancellation and acknowledgment, and tests.rs and ffmpeg_extra_tests.rs for observable results. rich/playback.rs already maps to odin/rich/playback.odin. Only the side table in odin/rich/rich.odin owns playback state. The UI will eventually give Gekko an immutable CPU frame. Rendering, audio playback, poster loading, network access, vendor changes and process decoders are outside this package.

**Acceptance invariant.** Only the live owner may commit an event for the current binding, request, phase and sequence. An acknowledged presentation pairs the exact pixel lease with the slot recorded by rich.presented. Within a request, accepted slots strictly increase. An Ended transition records the last acknowledged slot of that request. Every discarded frame has a release path. A late frame may be dropped only after obtaining a validated newer frame. Retirement invalidates publication synchronously, even when native work is still blocked.

## Implementation map and API

All paths below are relative to odin/media_playback. Use package-private helpers and test files guarded by #+test. Public names below describe Odin signatures. Owners are initialized in stable storage and never copied.

| File or package | Responsibility and dependencies |
| --- | --- |
| source.odin, arithmetic.odin | Value types, source callbacks, validation and checked arithmetic using Odin standard packages |
| scheduler.odin | Deterministic drive state and decisions over explicit inputs. No clock reads, thread operations, store or provider calls |
| session.odin, worker.odin | Owner transitions importing ../rich, bounded worker and cancellation executor interpreting scheduler actions |
| avfoundation/ | Darwin-only adapter importing the parent contract and OS frameworks. Keep all native objects private |
| consumer/ | Separate main importing parent and ../../rich, with a scripted source. Build and run without native video libraries |
| native_smoke/ | Separate Darwin main composing the same public session API with avfoundation and a generated fixture from fixture_gen/ |
| fixture_gen/ | Darwin-only AVAssetWriter package imported only by native_smoke. No imports of the decoder or parent |
| proofs/, lifecycle.qnt, replay/, tests/, check.py | Independent specifications, external replay, minimized regressions and foreground gate |

The parent has no imports of child packages, Gekko, AppKit, Metal, Rust, FFmpeg or third-party codecs. The future widget owns upload and GPU retirement. Keep fixture writing out of production.

### Source and scheduler

Odin interface below omits procedure bodies. Import runtime from base:runtime and rich from ../rich. Session and Cancel are opaque stable handles. Drive is a value with fixed storage. Only the reducer changes it.

```odin
Error :: enum u8 { None, Path, Metadata, Unsupported, Probe, Open, Decode, Truncated,
                   Discontinuity, Overflow, Allocation, Protocol, Cancelled, No_Frames, Invalid_Element }
Info :: struct { w, h, rate: u32, duration_ms: u64 }
Output :: struct { w, h, rate: rich.Opt(u32) }
FRAME_LIMIT :: 64 * 1024 * 1024
Frame :: struct {
    slot, pts_ms: u64, w, h: u32, stride: int, bytes: []u8,
    token: rawptr, release: proc(rawptr),
}
Cancel :: struct { impl: rawptr }
Interrupt :: struct { ctx: rawptr, signal, release: proc(rawptr) }
Item_Kind :: enum u8 { Invalid, Frame, EOF, Cancelled, Failure }
Item :: struct { kind: Item_Kind, frame: Frame, err: Error }
Stream :: struct { ctx: rawptr, next: proc(rawptr, ^Cancel) -> Item, close: proc(rawptr) }
Source :: struct {
    ctx: rawptr,
    probe: proc(rawptr, string, Output, ^Cancel) -> (Info, Error),
    open: proc(rawptr, string, Info, u64, ^Cancel) -> (Stream, Error),
}
release_frame :: proc(f: ^Frame)
cancelled :: proc(c: ^Cancel) -> bool
register_interrupt :: proc(c: ^Cancel, handle: Interrupt) -> Error
unregister_interrupt :: proc(c: ^Cancel, handle: Interrupt)

Request :: struct { start_slot, estimated_end: u64, playing, exact_end, pin_first: bool, info: Info }
Outcome_Kind :: enum u8 { None, Stopped, Failed, Ended }
Outcome :: struct { kind: Outcome_Kind, last: rich.Opt(u64), err: Error }
Input_Kind :: enum u8 { Start, Opened, Item, Wake, Ack, Done, Cancel }
Input :: struct {
    kind: Input_Kind, item: Item_Kind, slot, pts_ms, elapsed_ms: u64,
    err: Error, accepted: bool,
}
Action_Kind :: enum u8 { None, Open, Read, Wait, Show, Release, Close, Finish }
Action :: struct { kind: Action_Kind, slot, wait_ms: u64, outcome: Outcome }
Read_Mode :: enum u8 { Normal, Lookahead, Paused_Check, Recovery }
Drive :: struct {
    request: Request, mode: Read_Mode, action, continuation: Action,
    candidate, successor, last: rich.Opt(u64), pending: Outcome,
    elapsed_ms, due_ms: u64, opened, recovered: bool,
}
drive_init :: proc(r: Request) -> Drive
advance :: proc(d: ^Drive, input: Input) -> Action
layout :: proc(w, h: u32) -> (int, int, Error)
native_layout :: proc(w, h, stride, accessible: u64) -> Error
grid_ms :: proc(slot: u64, rate: u32) -> (u64, Error)
next_slot :: proc(slot: u64) -> (u64, Error)
Decision :: enum u8 { Wait, Show, Lookahead }
present_decision :: proc(elapsed, pts, origin, resolution: u64, pinned: bool) -> Decision
drop_if_newer :: proc(item: Item_Kind, valid_successor: bool) -> bool
```

Both sizes absent select oriented natural size. Reject partial dimensions, explicit zero size or rate, missing callbacks and invalid explicit layout at initialization. Before rich.loaded, Session independently checks successful probe Info for positive dimensions and rate, exact equality to every present Output field and valid packed layout within FRAME_LIMIT. Mismatch fails with Metadata, size overflow or excess with Overflow. Zero duration is valid. Use static UTF-8 descriptions for codes. Never borrow NSError text.

Source context is borrowed until successful join. Serialize probe/open/next/close on the decoder. Register one retained interrupt before blocking, unregister and drain before releasing the underlying object. Registration consumes the retained handle even on error. Open failure cleans up internally. Success owes one close even on cancellation. EOF is sticky. Only Frame items transfer a lease, immutable through release even after close. Require a nonnil release procedure, thread-safe and nonblocking, with no I/O or waits. Failure requires a nonzero error. Zero unused fields and release stray payloads on protocol errors.

Start emits Open. Answer Open with Opened and error, Read with validated Item descriptor and elapsed sample, Wait with Wake, Show with Ack, Release and Close with Done. Cancel interrupts any nonterminal continuation. Finish is terminal. Return one action per call. The interpreter owns bytes keyed by slot, checks layout and dimensions before constructing a successful descriptor, and converts invalid data to failure. The reducer checks exact start and consecutive grid slots and PTS. Show moves a lease into delivery, including on rejection. Release consumes an unseen lease. Drain remaining leases before Close and Finish. Recovery starts only after Close of the first stream. A rejected Show ends in Stopped. A failed Open owes no Close.

### Owner and executor API

```odin
Session :: struct { impl: rawptr }
Direction :: enum u8 { Forward, Backward }
Status_Kind :: enum u8 { OK, Empty, Busy, Not_Ready, Disposed, Stale, Failed }
Status :: struct { kind: Status_Kind, err: Error, display_changed: bool }
Identity :: struct { binding_gen, request_gen: u64 }
Phase :: enum u8 { Detached, Probing, Idle, Decoding, Unavailable, Disposed }
Job_Kind :: enum u8 { Probe, Play, Seek, Step }
Job :: struct {
    id: Identity, kind: Job_Kind, element_id: u64, path: string, output: Output,
    source: Source, request: Request, token: ^Cancel, epoch_ms, sequence: u64,
    drive: Drive, owner: rawptr,
}
Event_Kind :: enum u8 { Probe, Show, Finish }
Event :: struct {
    id: Identity, sequence: u64, kind: Event_Kind, info: Info, err: Error,
    frame: Frame, outcome: Outcome,
}
Ack :: struct { id: Identity, sequence: u64, accepted: bool, status: Status }
Snapshot :: struct {
    binding_gen, request_gen, element_id: u64, phase: Phase,
    current, active, pending: Identity, request: Request, kind: Job_Kind,
    sequence: u64, shown_slot, last_ack: rich.Opt(u64), outcome: Outcome,
    action: Action, mode: Read_Mode, recovery_count: u8,
    occupied_slots, lease_balance: u8, consumer_held: bool, diagnostic: Error,
}
session_init :: proc(s: ^Session, src: Source, out_spec: Output, a: runtime.Allocator) -> Error
session_init_manual :: proc(s: ^Session, src: Source, out_spec: Output, a: runtime.Allocator) -> Error
bind :: proc(s: ^Session, store: ^rich.Rich_Store, id: u64) -> Error
play :: proc(s: ^Session) -> Status
pause :: proc(s: ^Session) -> Status
seek_ms :: proc(s: ^Session, t: u64) -> Status
step :: proc(s: ^Session, dir: Direction) -> Status
cancel :: proc(s: ^Session) -> Status
pump :: proc(s: ^Session) -> Status
acquire_frame :: proc(s: ^Session) -> (Frame, Status)
snapshot :: proc(s: ^Session) -> Snapshot
dispose :: proc(s: ^Session)
join_destroy :: proc(s: ^Session) -> Status
take_work :: proc(s: ^Session) -> (Job, Status)
job_advance :: proc(j: ^Job, input: Input, incoming: ^Frame) -> Action
job_event :: proc(j: ^Job, info: Info, err: Error) -> Event
deliver :: proc(s: ^Session, event: ^Event) -> Ack
job_release :: proc(j: ^Job)
```

Threaded initialization starts both executors. pump consumes at most one event without waiting, returning Empty if none. Manual initialization starts neither. A manual executor takes one job (Busy while active, Empty without pending work), borrows path and token through job_release and performs blocking work off the owner thread. It must service interrupt signals independently of reads. For manual mode expose `service_interrupt :: proc(s: ^Session) -> Status` to drain one claimed handle or return Empty. Use the same routines internally on threaded executors. Never mix modes.

job_advance adopts and zeros incoming on a frame read (nil otherwise), validates it, calls advance, performs Release actions and publishes action and mode under lock. job_event packages a probe result or the actual Show/Finish action, moving any Show lease. Only one outstanding event per job. Owner deliver consumes even rejected events, returning the tagged Ack used by both pump and manual replay. Feed Show acceptance back through job_advance. Release the job after terminal delivery or canceled cleanup, draining interrupts and closing the stream first. No further job access after release.

Snapshot uses zero identities for absence. Generations count committed binds and issued jobs respectively, starting at one and never resetting on rebind. current owns publication rights, active is the taken job even during retirement, pending is queued. sequence is the next expected event for current, starting at one, zero without current. last_ack, recovery_count (zero or one), request and outcome describe the latest issued job until another is issued. action and mode describe active work, cleared on job release. Read acceptance from Ack and row fields through rich.playback. Replay needs no private access. Retain no borrowed ITF fields.

### Store binding and consumer contract

The owner thread serializes commands, edits, pump and dispose without reentrancy. It exclusively controls this playback row. Bind by store lifetime, element ID and owned copy of Video.src, never by index or document position. Find the tagged Video via rich.elements and check rich.playback found. Revalidate before every store operation group, including completion. Reacquire rich.playback_mut for each transition after any mutation. Its pointer and playback_view reason strings cannot escape. Never initialize, destroy, assign or clone over a borrowed row. Video.playing and Video.position_ms are separate legacy metadata manipulated by toggle_video_playback and seek_video. Leave them alone.

rich.replace_elements moves the row even for same-ID video changes. On missing row, changed kind or source, invalidate and detach without writing the replacement. The host must cancel and unbind via replacement or dispose before store_restore, destruction or any identity reuse invisible to comparison, including a same-path content change. A replacement bind starts a fresh probe even for identical IDs. Validate and stage allocations before replacing a live request. On committed rebind settle the previous still-matching row like pause and release the display. While probing, transport controls return Not_Ready even if an inherited row was Ready. A successful probe calls rich.loaded then rich.seek(p,0) since loaded preserves position. Start with Ready and no display. Probe failure calls rich.failed. Ordinary controls cannot revive Unavailable.

The runnable consumer uses rich.store_init, rich.buffer_init on a real Text_Buffer paired with rich.buffer_destroy, and rich.append_element with .Block, rich.Video{src = ...} and rich.clamp_metrics, checking the returned ID and error as in rich_test.odin. Register a second video with the same path and a non-video. Bind one, pump through probe, play, pause, seek, step and end. Assert both playback rows via rich.playback after each change. Force row relocation and removal, reject the non-video, then dispose, destroy the store immediately and join off-thread. Release every acquired frame exactly once after its last reader finishes, even when superseded. A host must keep pumping or cancel, dispose before losing the store, and arrange the join. Polling an unchanged frame never allocates or copies pixels.

## Request semantics

1. Stage validation, arithmetic and resources before retiring a request. Invalidate publication before signalling cancellation. Capture old kind, target and actual display first. For play or seek while Loading restore with rich.presented(p,p.position_slot), **except** play superseding an unacknowledged Step uses rich.presented(p,step_target). This sets position to the step target throughout the new Loading interval without changing the display. Play calls rich.play (Ended restarts at zero). Seek calls rich.seek and preserves playing intent from the restored state. Ended seek becomes Paused. Snapshot position, last_slot, last_slot_exact and playing before rich.begin_loading. Never round-trip resume through milliseconds.
2. Step always uses prior_display = shown_slot or 0, even over another pending step. Backward saturates at zero. Forward at or beyond an exact last slot clamps there before addition. Otherwise check +1, returning Failed/Overflow at max(u64) without mutation, cancellation or generation change. Allow discovery beyond an estimate. After saving target, restore Loading with rich.presented(p,prior_display), call rich.pause, and if Ended call rich.seek(p,0) **then rich.presented(p,prior_display)** to undo seek's position reset while remaining Paused. Begin Loading with prior display position and a paused Request starting at target. Ready may remain Ready after preview.
3. On a valid Show, commit rich.presented and swap display ownership in the same owner turn, then acknowledge success. No completion can overtake the acknowledgment. Paused mode shows exactly one frame without waiting. Below the estimated end stop immediately. At or beyond it read once more to distinguish EOF from an underestimate. Release an extra frame and stop, propagate an error, or end on EOF. Playing continues regardless of the estimate.
4. EOF with a presentation calls rich.stream_ended with rich.Opt(u64){present=true,value=last}. Keep the display, clear playing intent and cache the exact end. Immediate clean EOF with start > 0, uncertain end and no prior recovery closes and reopens at zero once. Scan without waits, retaining only the latest candidate. On clean EOF show that candidate once, await acceptance and end. Failure during scan discards the candidate. Empty scan, zero start with no frames or exact immediate EOF goes directly to rich.stream_ended(p,{}) and Unavailable with “no video frames”. Never reuse a previous request's display as evidence of EOF.
5. A valid duration of zero estimates slot zero. Permit open and playback, including multiple real frames. No division by duration or synthesized end. Invalid rate, size, layout or time fails before unsafe use. Repeated end, stop or failure after terminal acceptance has no effect.

During decode pause and cancel retire work, restore Loading via rich.presented(p,shown_slot or 0), call rich.pause, keep the display and return OK. With no work pause returns OK unchanged in Ready, Paused or Ended, and pauses Playing. All four transport commands return Not_Ready without mutation while Detached, Probing or Unavailable. In particular pause leaves a probe running. Cancel always returns OK before disposal, retiring a probe to Detached without writing the row, otherwise acting like pause where enabled. A committed failure stays Unavailable. Invalidated store identity returns Stale on detection.

Dispose is idempotent pure detach with respect to rich, even while Loading. Invalidate rights, clear pending work and display, signal shutdown and forget the store without waiting. A host retaining the row should cancel first to settle Loading. Until successful join, commands, pump and acquire return Disposed, bind returns Protocol, stale deliveries drain without store access and snapshot remains readable. A live probe never calls begin_loading. On successful probe enter Idle. After Show stay Decoding until terminal delivery. Stopped or nonempty Ended returns to Idle. Empty Ended clears display and enters Unavailable with No_Frames. Failed enters Unavailable. Retiring a decode by pause or cancel returns to Idle immediately even if active is still unwinding.

### Timing and arithmetic

Use u128 intermediates with checked narrowing. Define M = 2^64 − 1. For r > 0 use grid(s) = min(M, floor(1000s/r)), resolution = ceil(1000/r), origin = grid(start). Cross-check rich.loaded against min(M, max(0, ceil(duration_ms × r/1000) − 1)) and rich.seek against min(last_slot, floor(t × r/1000)). rich.position_ms saturates and returns zero for zero rate. Refuse zero rate before drive. Reject successor overflow, never repeat M. At M allow EOF, reject any further frame. Compare slots for newness even if two grid times truncate to the same millisecond.

Use a monotonic request epoch sampled on dispatch. Rebase on play, resume, seek and replacement. elapsed is saturating now minus epoch, clamped to the previous elapsed on a backward clock sample. due = max(0, pts_ms − origin). Wait only for due > elapsed, in cancellable slices at most 10 ms. Resample after wake and acknowledgment. Charge open, decode, oversleep and consumer delay against the same epoch. On early Wake repeat Wait for the remaining interval. Once a waiting frame is due, Show it even after a forward jump or oversleep, subject to cancellation, matching driver.rs. Never reconsider lateness for that frame. Catch up on the next read. At 10 Hz a frame due at 100 sampled at 99 then woken at 201 shows immediately, whereas first sampling it at 201 requests lookahead if unpinned. No cumulative rounded sleeps. A stream timestamp inconsistent with grid(slot), missing slot, duplicate or reversal is a discontinuity error. Native VFR gaps are normalized by the adapter.

For an unpinned playing frame, elapsed − due strictly greater than resolution when due has passed requests one lookahead. Only a valid successor permits releasing the current frame unseen. Reconsider that successor against the current clock. EOF, malformed successor or read failure preserves the current Show and queues the terminal result behind its acknowledgment. Cancellation can still revoke the Show. A newest frame never drops. Pin the first presentation for interactive play, resume, seek and step even on slow startup. This deliberately strengthens view.rs. Keep the unpinned drive mode for the Rust late-start case. The Rust exact flag describes end knowledge, independent of pinning.

layout returns row then bytes. For packed output require positive dimensions, row = 4w and bytes = row × h fitting int and FRAME_LIMIT (64 MiB). Require exact stride and length. For native input validate format, nonplanar base, positive dimensions, stride ≥ row and (h − 1) × stride + row ≤ accessible bytes before pointer arithmetic. Check native stride products, transformed offsets, rational time conversion, signed ranges and all allocation sizes before casts. Reject nonfinite metadata, negative duration or rate, indefinite times, invalid scales and unsupported transforms. Use checked products or reduced fractions where multiple time scales could exceed u128.

## Concurrency, resources and failure order

Use one decode worker, one cancellation executor, one replaceable pending command, one active job and a one-event acknowledged mailbox per session. A new command supersedes queued work even while the old read is blocked. It can execute after the old worker unwinds. No thread per seek, unlimited retirement list or UI join. Owner critical sections only exchange bounded records and references. No provider calls, blocking sends, waits, allocation callbacks or joins under the mailbox lock. Wake blocked command, event, wait and acknowledgment paths on cancellation.

* Workers receive copied values, immutable owned path, source and a job-local token. They never receive the store, playback pointer, UI callback or a borrowed element. Tag every event and reply with binding generation, request generation and sequence. Reserve zero, check increments and fail closed on exhaustion. Never wrap or recycle a live token. Accept only the expected event kind and sequence while active equals current. Match Show to the published action slot and Finish to its outcome. Require Ended.last to equal last_ack including absence. Save last_ack only on accepted Show. Clear current on terminal acceptance or retirement. A stale event cannot advance sequence. Consume terminal permission before applying any outcome. Compare again on owner delivery even if enqueue was valid. Stale or duplicate traffic can only release its own payload. A canceled waiter cannot consume the next job's acknowledgment.
* Serialize registration, cancellation and removal under a token lock. Cancellation latches first. Transfer a retained interrupt reference to the executor once, including when registration finds cancellation already latched. Signal outside locks. Unregister prevents future claims. Drain any in-flight interrupt on the worker before closing the associated stream or reusing the token for recovery. Never clear a newer registration from an older callback. Cancel must wake a blocked next independently of the reading thread. Probe and open check between native calls and on return. If an OS call cannot be interrupted, retain its resources until return. Disposal and invalidation remain immediate. Join must report a test timeout as failure.
* Use a long-lived thread-safe allocator for job data and frame backing, and the store allocator solely through rich on its owner. Roll back partial initialization, including started threads, off the UI thread. Bound owned paths (4096 UTF-8 bytes), diagnostics and frame count. Permit one outstanding consumer lease per session. At most one held older frame, one display and two drive frames including the mailbox transfer. Session wraps external Source leases in exactly four refcounted slots without copying bytes. Reserve capacity before next. The worker and mailbox transfer ownership of the same slot. Display swap moves that reference, releasing the old display. acquire_frame returns Empty without display, Busy if already held, otherwise increments the display reference and returns a consumer token. Count occupied slots separately from lease_balance (sum of live references). On final release invoke the original provider release exactly once outside locks before recycling. Serialize recycling with reservation, waiting only on the worker if a release is finishing. A Source owns its backing independently. The adapter caps live converted output at four FRAME_LIMIT buffers per session, with at most two retained native samples and no full-frame scratch. Reuse immutable backing for repeated samples when possible. Drain autorelease pools per read. Measure live references and bytes separately from framework internals.
* Cancellation or replacement linearized before owner acceptance suppresses all pending results, including probe/open failures, read errors and EOF. A successful open racing cancellation still signals and closes its own stream. A committed failure stands until explicit rebind. For a current job, an explicit provider error beats empty output or inferred EOF. Unexpected provider cancellation without a latched token is a failure. A rejected Show stops the worker and discards pending results. A current invalid frame fails once. Stopped never overwrites an error. Failed calls rich.failed and clears the display for poster fallback. The driver can acknowledge a final valid frame before that failure.
* Check every rich.Error. If allocating a reason or recording empty EOF fails, preserve the original code in diagnostics, call rich.failed(p,"") as an allocation-free fallback and return the allocation error. Reject acknowledgment on transition failure. Never claim a failed transition succeeded. Loading only saves enabled states here, so normal restoration has no owned reason to copy.

release_frame consumes and zeros a Frame, safe on zero and thread-safe on distinct owned leases. Never copy a lease to create ownership. Consumer release remains valid after dispose. Keep the consumer flag set until all release work touching Session finishes. join_destroy runs off the UI thread after dispose, returns Busy without destruction if a consumer lease, manual job or manual service call remains, and is retried after release. Otherwise drain shutdown work, join both threads in threaded mode, assert zero references, destroy synchronization, free and zero Session and return OK. Keep allocator, Session storage and Source context alive until success. No new calls may race destruction.

## Darwin provider

Target self-contained, unprotected local MOV and MP4 with an AVFoundation-readable H.264 video track, square pixels and orthogonal rotation. Ignore audio and prefer first video track duration over asset duration. Other encodings are outside the tested guarantee. Accept absolute UTF-8 local file paths only, reject embedded NUL, schemes, network paths, playlists and external references. Use file URLs and restrict asset reference resolution to self-contained media. Fail closed if this cannot be enforced. Check regular files on the worker. Test only run-generated paths.

Expose `avfoundation.source :: proc() -> media_playback.Source` with per-stream state. Use pinned Foundation and AVFoundation for correctly typed calls. Odin dev-2026-12 declares CVImageBufferRef and CVPixelBufferRef as empty structs and supplies only CVDisplayLink in CoreVideo. Never call CM.SampleBufferGetImageBuffer or AV.AssetWriterInputPixelBufferAdaptor_appendPixelBuffer through those declarations.

In avfoundation/ and the native smoke writer in fixture_gen/, use package-private Odin foreign bindings to `system:CoreMedia.framework` and `system:CoreVideo.framework` as needed. Bind CMSampleBufferGetImageBuffer as C (rawptr) -> rawptr (borrowed). Bind CVPixelBufferCreate with ^rawptr output, kCVPixelBufferPixelFormatTypeKey as a pointer global, CVPixelBufferLockBaseAddress/UnlockBaseAddress, GetBaseAddress, GetWidth, GetHeight, GetBytesPerRow, GetPixelFormatType, IsPlanar, GetDataSize and Release with rawptr handles, uintptr sizes and flags, u32 formats, C Boolean and i32 status. Writer uses a private typed Objective-C message send for appendPixelBuffer:withPresentationTime: with receiver, selector, rawptr buffer, CM.Time by value and Darwin BOOL result. Release created buffers after append, unlock before release and keep the owning sample alive through conversion. Use NS.scoped_autoreleasepool() in probe, open, each read, close, writer loops and independently inside both interrupt signal and release callbacks on whichever thread invokes them.

Keep policy and resampling in Odin. Use fixed-width C types, explicit object ownership, checked CMTime flags and time scales, and balanced retain/release, lock/unlock and autorelease pools. No command invocation in playback. Probe natural size, preferred transform, video time range and nominal rate. Round positive nominal FPS nearest, clamp to 1…30, use 30 for absent nominal rate, honor valid explicit override. Truncate duration to milliseconds. Fall back to asset duration only for missing track duration. Estimates never manufacture decoded samples.

Use AVAssetReaderTrackOutput requesting packed 32BGRA. Start a fresh reader at the beginning on each open for deterministic preroll. Normalize presentation times to the video track start. For slot s choose the latest sample whose rational PTS ≤ s/r, holding through gaps up to the next sample. Compare by exact cross multiplication before truncating output time. Equal timestamps use the last sample. Reject backward PTS. Require the first decoded normalized PTS to equal exactly zero as a rational, rejecting either sign of nonzero offset even below one millisecond on every open including seek. A completed empty stream has no first-sample constraint. At completed reader status stop at the exclusive last sample end using its positive duration, then the exact selected video track duration relative to its own start if later than the held PTS, then one grid interval from that PTS. Never use rounded probe metadata to fill a missing sample duration. Never extend to an audio tail. Seek scans to the requested grid point with constant storage and cancellation checks, yielding the same pixels as sequential decode or immediate EOF. Document linear seek cost. A nil sample requires checking reader status. Completed means drain remaining covered slots, failed means decode error, cancelled uses token precedence, and unexplained nil fails. Use cancelReading through the retained interrupt hook.

Require finite preferredTransform coefficients and translation. Match (a,b,c,d) componentwise within absolute tolerance 1e-5 of (1,0,0,1), (0,1,-1,0), (-1,0,0,-1) or (0,-1,1,0), then snap to that exact matrix. Reject all other linear parts. Normalize preferred rotation and translation to top-left coordinates, swapping dimensions for 90° and 270°. Reject shear and mirroring. Scale the oriented image to the requested dimensions with nearest-neighbor integer mapping, then inverse-map to native rows, respecting padding. Swizzle BGRA to opaque RGBA once on conversion. No per-tick conversion, native pointer escape or view-side red/blue swap.

## Verification contract

Run from the repository root with mise exec -- python -B odin/media_playback/check.py. This is the future command node's gate. The coordinator runs mise run test after integration. No installation or git writes.

| Suite | Required evidence |
| --- | --- |
| Rust playback and driver regressions | 1000/1001 ms at 10 Hz give last 9/10. Seek 500/550/5000 gives 5/5/9 at 1000 ms. Paused one-frame stop vs final EOF, pause after 0,1,2 and resume 2…5, Ended restart, Loading replacement and pause, both steps, zero duration empty and nonempty, under/overestimate, exact empty, recovery opens [8,0] and [21,0,9] with cache, failed reopen and failed scan |
| Clock and stream | Wait at 99 for 100, show at 667 for 333 with resolution 334, look ahead at 668. Unpinned 201 ms at 10 Hz shows only 1 from [0,1], keeps 0 before EOF or truncation. Pinned first survives. Test newest, drift over long 3 Hz run, early wake, oversleep, backward/forward jumps, discontinuities, invalid sizes, zero rate, maximum integers and malformed buffers |
| Ownership and races | Deterministic barriers before/after interrupt registration, blocked probe/open/read/lookahead/recovery, wait, queued Show, acknowledgment and terminal delivery. Replace, pause and dispose at barriers. Destroy store before unblocking. Inject stale frame/error/end, duplicate completion, rejected Show and delayed old interrupt during a new request. Assert exact releases, closes, acknowledgments, zero workers after join, unchanged second row and no stale writes. Stress 10,000 replacements with a blocked reader and retained display. Inject allocator failure at each acquisition and rich failure |
| Native smoke | Generate MOV with AVAssetWriter and explicit timed, asymmetric color quadrants and per-frame markers. Use large interior patches and fixed expected RGBA values with documented codec tolerance, alpha exact. Predeclare independent slot/time/color tables from the writer script, never decode to construct expectations. Check all ten 10 Hz frames, seek 5,6 and 9, EOF, seek past end, 3 Hz resume 1 at 333 ms through 5, VFR [0,140,900] ms selecting A,A,B at 0,100,200 and [0,100,900] holding B through 800. Set explicit final duration. Exercise rotation, padded rows, scaling, overestimated duration, missing/corrupt generated file, URL rejection and real cancellation with a barrier after reader registration. Verify fresh playback after cancel and native handle balance |
| Review regressions | Reject each explicit zero, partial size, probe mismatch and over-limit layout before rich.loaded. Check Ended → backward step → play before acknowledgment, repeated pending steps, overflow rollback, probe pause vs cancel, dispose during Loading, Busy join and cross-thread release after disposal. Distinguish Wake at 201 from first sample at 201. Test nonzero first PTS of ±1 tick at 90 kHz, rotation noise inside and outside tolerance and rejected mirrors |

Run actual odin test on parent and adapter with -vet, -debug -o:none and separately -o:speed, -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true and distinct -out paths. At entry to both worker threads bind context.allocator = session.allocator before any job or interrupt work. Pass that allocator explicitly for cross-thread frees including consumer release. Exercise worker allocation failure and verify tracking sees a worker allocation before join. Require expected named tests, nonzero counts, zero failures/skips and clean tracking including worker allocations. Build and execute consumer, native smoke and production replay in both modes. Run .agents/skills/odin-package-design/scripts/deps.py on parent, consumer, adapter and native entry with --forbid-tests-under odin, --require for actual parent/rich dependencies and --forbid vendor/gekko and fixture packages where applicable. Forbid adapter from headless entries. The helper tests subtree membership, so parse its stdout separately and require exact repository directory sets. Let P = odin/media_playback and B = {P, odin/rich, odin/document}. Require B for P, B ∪ {P/consumer} for consumer, B ∪ {P/avfoundation} for adapter and B ∪ {P/native_smoke, P/avfoundation, P/fixture_gen} for native smoke. Require fixture_gen alone for its own entry. Forbid fixture_gen for parent, adapter and consumer. Fail on missing directories or unexpected output. Inspect direct imports, compiler source lists and otool -L for forbidden linkage. Require native frameworks on the native entry and absence of provider linkage on the headless consumer.

### Proof and model correspondence

| Required Lean theorem group | Production comparison |
| --- | --- |
| grid_saturates, successor_checked | grid_ms, rich.position_ms and next_slot including max(u64) |
| estimate_ceil, seek_floor | rich.loaded and rich.seek on a fresh playback with independently supplied duration, rate and seek time |
| packed_fits, padded_last_byte | layout and native_layout, including one byte short and overflowing products |
| initial_decision, wake_decision | present_decision and advance on Wake with prior Wait |
| drop_requires_newer, terminal_preserves_candidate | drop_if_newer and advance in Lookahead for valid, invalid, EOF and failure inputs |

Use an explicit theorem and vector tag manifest. Reject missing or duplicate vector IDs, unexpected tags or unmatched outputs. Compare decisions before interpreting side effects.

* proofs/Verified.lean defines Nat specifications and executable bounded arithmetic. Prove intermediate bounds for u64 × u32, slot × 1000, ceil and saturation, checked successor, packed and padded layout acceptance and final accessible byte. For initial playing decisions prove wait iff early, wait delta, strict lateness boundary, and timing drop iff playing, unpinned, late and validated newer. Prove separately that Wake repeats Wait iff early and otherwise shows regardless of lateness, absent cancellation. Prove EOF/error preserves the final candidate absent cancellation. Map each theorem by name to the production helper and branch tested. Run .raven/raven lean prove on Verified.lean and pinned lean with #print axioms for every required theorem. Require complete reports, allowing only propext, Classical.choice and Quot.sound. Reject admits, sorry, new axioms or missing declarations. Run lean --run proofs/Oracle.lean against the elaborated module. Compare at least 256 unique tagged vectors including zero, maxima, exact boundaries and all decision classes with actual production helper and rich results in both builds. Compare success tags and values, including rejected inputs. No Lean runtime linkage. Proof covers arithmetic and decisions, while vector comparison checks correspondence and native tests cover FFI and concurrency.
* lifecycle.qnt independently models binding, request, pending delivery, acknowledgment, cancellation, recovery, terminal consumption and disposal. Record op = "init" initially and each operation with all inputs in its post-state. Invariants include no stale mutation, no double finish, end equals acknowledged slot, no drop without successor, bounded pending ownership and no publication or store mutation after dispose. Use small finite slot and generation domains without token reuse. Run quint typecheck, quint test --backend=rust for named directed cases and quint run --backend=rust --invariant=safe --seed=69374795 --max-samples=2000 --max-steps=40 --n-traces=100 with distinct --out-itf paths using {test} and {seq} for directed tests and {seq} for random traces. Require invariant success and exactly the requested traces.
* Replay every init and step via external Odin dispatch into the same drive and owner delivery procedures used by pump, with scripted clock/source and a real Video row. Feed only operation inputs. Compare actual generation, phase, active and pending identities, accepted/rejected events, next drive action and slot, sequence, shown slot, rich tag/resume/position/last/exactness, outcome, recovery count and lease balance. Require directed traces for every operation and reachable phase, both valid and rejected publication, blocked replacement, disposal, duplicate finish, recovery, late drop and retained final frame. Require random traces independently to include at least 1,000 transitions, play, seek, pause, frame, cancel, completion, stale rejection and three playback states. Report per-operation, state and branch counts. Fail missing coverage. Model interleavings complement the thread barriers.
* Negative control uses an isolated source copy under the run directory with identical build flags and dependencies. First build and pass a pristine directed case using bind, probe, Session play at 10 Hz and frames [0,1]. Show and acknowledge pinned frame 0 at elapsed 0, consuming the pin. First read frame 1 (PTS 100) at elapsed 201 ms. Lateness 101 exceeds resolution 100. Require Read in Lookahead mode, then explicit EOF, Show(1), successful acknowledgment, Close and Ended(1). Change exactly the production lookahead guard to drop on EOF too, rebuild and replay the identical ITF. Keep the unpinned sole-frame-0 case exclusively in direct reducer regressions. Require the first divergence on the lookahead EOF input, expected Show(1), actual Release(1), with matching step and diagnostic exit code. Compilation failure, crash, arbitrary mismatch or timeout cannot satisfy it. Record hashes, patch, binaries and replay commands. Preserve unexpected failures, shrink reproducible ones and replay before and after repair. Only minimized real regressions belong in tests/.

### Evidence and isolation

Create a unique private .raven/media-playback-check-* directory. Set ODIN_BUILD_ROOT to a private subtree there before resolving root=$(python3 -B scripts/odin_paths.py) and before changing HOME. Before changing HOME resolve absolute pinned odin and quint via mise which and Lean via mise where github:leanprover/lean4 plus bin/lean, prepend their directories to PATH and export RAVEN_TOOL_LEAN as that absolute compiler. Verify dev-2026-12, 0.35.0 and 4.36.0 respectively under isolation. Use mktemp -d "$root/run.XXXXXXXX" for TMPDIR, TMP and TEMP, redirect writable caches and scratch HOME there, and clean only that temporary run on exit. Keep binaries, clips, proofs, ITF and full logs in the retained private evidence directory. Use pinned mise tools and the existing vendor/raven/cli bootstrap for .raven/raven if needed. Never fetch dependencies.

Run every command in the foreground to terminal exit. Log actual argv, working directory, versions, seed, expected and actual counts, duration, exit status, complete combined log path and replay paths in a manifest. Write .raven/media-playback-check.log with a running marker and absolute retained log path at startup, then finalize with gate exit status, summary, manifest and full log path including on failure. Only an explicitly completed log can pass. Treat refusal, unavailable native host, incomplete output, missing artifact, skipped checks or timeout as unverified and nonpassing. Reap timed-out children. On retries inspect design-review.md and .raven/media-playback-check.log before revising.
