# PDF bitmap cache: implementation

Status: **round 2 edits written, not compiled or run in this session.** Round 1 was verified
independently (`review.md`: 42/42 tests, Lean, Quint, replay, mutations, Rust parity). In round 2
the shell refused `odin test` and `mise run test:pdf-cache` (approval required), so the round 2
changes below are unverified until the commands in "Verification handoff" are run.

Port of `crates/emaki-pdf-gpui/src/cache.rs`, `tests/cache_residency.rs` and
`tests/spike_residency.rs` at `6937479572a8e8fa83aecd514469fa73a44d409d` (read with
`git show`). Design: `design.md`. Only `odin/pdf_cache` was written; no neighboring
package, `mise.toml`, dependency or git state changed.

## Files

| File | Role |
| --- | --- |
| `core.odin` | Headless residency policy (`Cache_Core`). No device, no source, no threads. |
| `image.odin` | Darwin only. `Image`, `Image_Lease`, RGBA8 texture upload, `image_release`. |
| `cache.odin` | Darwin only. `Page_Bitmap_Cache`: owner-thread API, one render worker, release barrier, shutdown. |
| `core_test.odin`, `helpers_test.odin` | Headless transition, pressure, clock, memory-failure tests. |
| `cache_test.odin` | Wrapper tests with a fake PDF-kind `Page_Source`, real worker, real tokens. |
| `metal_test.odin` | Offscreen Metal gate and device failure injection. |
| `proofs/Cache.lean` | Arithmetic and ordering proofs over `Nat`. |
| `cache.qnt` | Bounded Quint model, `safe`, five `*_run` cases. |
| `replay/main.odin` | Replays ITF traces through the public core. |

## Public surface

Exactly the design signatures, plus these additions (none changes a designed signature):

* core: `pop_retired`, `retired_count`, `job_count`, `consumer_count`.
  `pop_retired` yields the generation of an image that left residency without a delivery
  obligation (unpainted removal, or a drop disposed by `discard_pending_as_window_closed`),
  so a payload owner can release it. `core_destroy` is idempotent.
* wrapper: `cache_discard_pending_as_window_closed`, `cache_core`, `cache_uploads`,
  `cache_payloads`, `image_size`, `image_generation`, `image_bytes`, `image_same`, constants
  `MAX_OUTSTANDING` (4) and `MAX_TEXTURE_DIM` (16384), and the test hook
  `Page_Bitmap_Cache.fail_upload_at` (fail the Nth upload attempt, 0 = off).

`core_init` reports a non-positive `max_entries` as `.Overflow` (the Rust code asserted;
`Resource_Error` has no better member).

## Behavior kept from Rust

Demand copy/filter/deduplicate; unknown ids and unchanged sets or visibility are no-ops;
jobs and deferrals cleaned by `settle` rules; start order `(source, page, width, lod)`;
one shared clock ticked per start and per `get` (also on a miss); lookup priority
Ready, Pending, Deferred, Missing; sticky paint without a tick; oversized result refused
before eviction; victims strictly older than the job's start age ordered by class then age;
demanded victims deferred; earlier evictions kept on a later refusal; `maintain` with the
`u64` maximum cutoff; one drop per painted identity; last release removes a source's
residents with `Source_Released` and every successful release clears all deferrals.

## Deliberate differences

* Counter exhaustion is a `Resource_Error` (`Overflow`) before mutation, including a whole
  start batch (Rust would wrap or panic).
* The fit test is `incoming <= limit - live`, valid because `live <= limit` always holds.
  At `max_bytes = max(u64)` this cannot overflow where Rust's saturating add could hide it.
* Metadata must be finite and positive (Rust only rejected `<= 0`).
* No GPUI BGRA swap. Pixels stay RGBA and the texture is `RGBA8Unorm`.
* Drops return identities and generations; the payload lives in the wrapper's image table.
* `Window_Closed` is the disposal reason of `discard_pending_as_window_closed`; it is never
  delivered as a synthetic event.

## Core design

All state is small arrays scanned linearly (entries are bounded by `max_entries`, demand
sets are sorted and binary searched). Capacity for every list is reserved when jobs start
(`reserve_for`): items only move between entries, jobs, deferred, drops and retired, and the
sum of their counts grows only when jobs start. Consequently `complete`, `fail`, release,
cancellation, `maintain`, drain and destroy never allocate and work under a refusing
allocator. `set_demand` builds the replacement set first; `jobs_to_start` builds candidates,
reserves, allocates the result and tokens, and rolls back before publishing. A failed start
leaves the demand in place for a later request.

Each started job carries two cancel-token owners: one in the core, one in the returned
`Job`. `jobs_destroy` releases the caller's owner and frees the slice with the core
allocator. Cancellation sets the shared flag and drops the core's owner.

## Wrapper design

* One owner thread calls the API. One worker renders. Policy and every resource transfer run
  on the owner; the worker never touches the core.
* A mutex guards queue, done list, running record and per-source user counts. It is never
  held across `page_source_page_meta`, `page_source_render`, a join or the release wait.
* `cache_request`: `set_demand`, `jobs_to_start`, reserve image table, preallocate one
  result slot per job, then under the lock reserve queue and done storage and enqueue tasks
  with a retained token and the source by value. Any failure before enqueue calls `fail` for
  every started job, so no key stays Pending without a task.
* The worker waits before starting a render while `MAX_OUTSTANDING` results are unconsumed.
  A running render always has its slot and done capacity, so it can publish without space.
* `cache_poll` pops one result at a time. A result whose key is no longer Pending at the same
  generation is destroyed before upload. Otherwise the bitmap is uploaded (Metal) or moved
  (headless), then `complete` decides admission. Refused or stale images are released at once.
* `cache_release_consumer`: core release, then for the last consumer of a source: cancel and
  remove its queued tasks, cancel the running one, wait until its user count is zero, free the
  source record. Only after this returns may the owner close the source.
* `cache_shutdown`: intake closed, queue cancelled and freed, running token cancelled, worker
  woken and joined, results and image table released, core destroyed, device released. It is
  idempotent and safe after a failed `cache_init`.
* Allocator contract: thread-safe (the worker allocates bitmaps with it) and alive until all
  leases are released. The source's state and table are borrowed and must outlive the barrier.

## Metal path

`image_create` calls Gekko’s `images.upload_rgba8`, which allocates one `RGBA8Unorm` texture (shader read, shared storage on unified
memory, managed otherwise), fills it with a single `replaceRegion` at stride `4 * width`
and destroys the CPU bitmap immediately. A lease returns the borrowed texture and no CPU
slice. A hit re-acquires the same image, no re-upload. Command buffers created normally
retain bound textures through completion, so the texture outlives the lease, the pending
drop and the cache. Unretained command buffers need the frame owner to hold the lease until
completion. Textures larger than 16384 per side or a missing allocation report
`Out_Of_Memory` and defer the key.

## Quint and replay

`cache.qnt` models the whole policy with pure functions over a state record and records
every input and output each step. `safe` checks union, disjointness, generation freshness,
bounds, the exact running sum and painted identity conservation. `shared_run`,
`pressure_run`, `late_run`, `failure_run`, `close_run` are the bounded scenarios.
`replay/main.odin` decodes only inputs, runs the public core, retains the returned jobs and
their tokens, and compares all 16 keys, counts, the pending queue, delivered drops, retired
generations, the union and every cancel flag. A negative control tampers six expected fields
and requires each to be detected. Unlike Rust, drop order is deterministic (entry insertion
order), so the replay compares it exactly instead of as a multiset.

## Proof scope

`proofs/Cache.lean` proves, over unbounded `Nat`: the fit test equivalence, both bounds after
admission, exact sum preservation for one removal and one insertion, age exclusion,
termination (structural recursion on the victim list), "none implies it did not fit",
stale generation cannot consume the current job, tick uniqueness and the batch overflow test.
Fixed-width refinement is assumed (header comment), and nothing here covers allocation,
threads, source behavior or the GPU.

## Round 2 changes (fixes for review.md)

* High 1: `Page_Bitmap_Cache.running_rec` is set and cleared with `running_token` under `mu`.
  `cache_release_consumer` cancels the running token only when `running_rec` is the released
  source, so another live source's job is never cancelled or spuriously deferred.
* Medium 2: the worker is created with `context.allocator = allocator` and a nil
  `init_context`, so the `Thread` record comes from the cache allocator and `core:thread` owns
  and destroys the worker's temp allocator. `worker_main` sets `context.allocator =
  c.allocator` and calls `free_all(context.temp_allocator)` after every render.
* Medium 3: after the release barrier, still under `mu`, `cache_release_consumer` frees and
  removes every `c.done` slot of the released source only, and signals the worker (a full
  done list may have been stalling other sources).
* Low: `ensure(c.life == .On)` added to `cache_set_visible`, `cache_mark_painted`, `cache_get`,
  `cache_discard_pending_as_window_closed`; `checked_add` for the image table reserve;
  `complete` no longer appends to `deferred` on the unreachable `reserve_for` failure branch
  (the key simply becomes startable again); `integration_test.odin` reads `render_calls`
  atomically; stale status text removed. A `cache_request` OOM after `jobs_to_start` still
  defers the started jobs rather than rolling them back to undeferred demand as sketched in
  `design.md`; that is intentional (a deferred key is retried on the next demand change).
* New tests in `release_test.odin` (two real distinct `Fake_Source`s, semaphore-ordered):
  release of A while B renders (B's token stays uncancelled, B completes Ready, nothing
  deferred); release of a blocked source still cancels and waits; a completed but unpolled
  slot is discarded for the released source only; a full done list freed by a release lets the
  other source run; worker context allocator and temp arena reuse; a `cache_init` allocation
  sweep (the Thread record now draws from the cache allocator).
* Untouched: Lean proofs, `cache.qnt`, `replay/main.odin`, coordinator oracle and mutation
  scripts. The only `core.odin` change is on an unreachable branch.

## Not verified

Round 2 was not compiled or run. Highest risk: `-vet` on `release_test.odin`, the
`context.allocator != allocator` comparison in `fake_render`, and the temp-arena reuse
assertion, which assumes `free_all` on the default temp allocator keeps its first block (same
address each render); if wrong, relax the assertion, not the implementation. That a nil
`init_context` destroys the worker's temp allocator at exit is taken from `core:thread` as
described in the review and is not directly observable by a test.

## Verification handoff

From the repository root, with a fresh directory under `.raven` and the full log and exit
status of each command kept:

```sh
odin test odin/pdf_cache -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-cache-tests
odin test odin/pdf_cache -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-cache-tests-speed
.raven/raven lean prove odin/pdf_cache/proofs/Cache.lean
.raven/raven quint check odin/pdf_cache/cache.qnt
odin build odin/pdf_cache/replay -vet -vet-packages:main -out:.raven/pdf-cache-replay
traces=$(mktemp -d .raven/pdf-cache.XXXXXXXX)
quint test odin/pdf_cache/cache.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
.raven/pdf-cache-replay "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/pdf_cache/replay .raven/raven quint test odin/pdf_cache/cache.qnt safe 100 60 12345
quint run odin/pdf_cache/cache.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
```

The metal tests fail when no Metal device exists, so a pass has exercised the device gate. `tests/pdf_cache_oracle` (coordinator) drives
the public core signatures above against the pinned Rust policy. No failing trace exists, so
`odin/pdf_cache/tests` holds no regression fixture yet.
