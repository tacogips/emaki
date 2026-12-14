# PDF bitmap cache

Design for Odin dev-2026-12 on macOS. The signatures below are the proposed
integration contract for the coordinator's independent differential. Bodies
and private storage are omitted. No implementation or test result is claimed.

## Public headless API

Import `odin/pdf_cache` as `pc`. Use the same checkout of `odin/page` as the
cache. The core needs neither a device nor a source. Each admitted image has
the globally unique job generation as its identity within one core lifetime.

```odin
package pdf_cache
import "base:runtime"
import page "../page"

Lod :: enum u8 { Thumbnail, Page }
Cache_Key :: struct { source_id: u64, page: u32, lod: Lod, width_px: u32 }
Consumer_Id :: distinct u64
Cache_Config :: struct { max_entries: int, max_bytes: u64 }
Lookup :: enum u8 { Ready, Pending, Deferred, Missing }
Admission :: enum u8 { Inserted, Refused, Stale }
Evict_Reason :: enum u8 { Lru, Demand_Pressure, Source_Released, Window_Closed }
Job :: struct { key: Cache_Key, cancel: page.Cancel_Token, generation: u64 }
Drop :: struct { key: Cache_Key, generation: u64, reason: Evict_Reason }
Observation :: struct { lookup: Lookup, generation, age, bytes: u64, painted: bool }

default_config :: proc() -> Cache_Config
core_init :: proc(c: ^Cache_Core, config: Cache_Config, allocator := context.allocator) -> page.Resource_Error
core_destroy :: proc(c: ^Cache_Core)
register_consumer :: proc(c: ^Cache_Core, source_id: u64) -> (Consumer_Id, page.Resource_Error)
set_demand :: proc(c: ^Cache_Core, id: Consumer_Id, keys: []Cache_Key) -> page.Resource_Error
set_visible :: proc(c: ^Cache_Core, id: Consumer_Id, visible: bool)
jobs_to_start :: proc(c: ^Cache_Core) -> ([]Job, page.Resource_Error)
jobs_destroy :: proc(c: ^Cache_Core, jobs: ^[]Job)
complete :: proc(c: ^Cache_Core, key: Cache_Key, generation, bytes: u64) -> (Admission, page.Resource_Error)
fail :: proc(c: ^Cache_Core, key: Cache_Key, generation: u64)
get :: proc(c: ^Cache_Core, key: Cache_Key) -> (Lookup, page.Resource_Error)
mark_painted :: proc(c: ^Cache_Core, key: Cache_Key)
release_consumer :: proc(c: ^Cache_Core, id: Consumer_Id)
maintain :: proc(c: ^Cache_Core)
pop_drop :: proc(c: ^Cache_Core) -> (Drop, bool)
discard_pending_as_window_closed :: proc(c: ^Cache_Core)
live_entries :: proc(c: ^Cache_Core) -> int
live_bytes :: proc(c: ^Cache_Core) -> u64
deferred_count :: proc(c: ^Cache_Core) -> int
pending_drop_count :: proc(c: ^Cache_Core) -> int
inspect :: proc(c: ^Cache_Core, key: Cache_Key) -> Observation
demanded :: proc(c: ^Cache_Core, key: Cache_Key) -> bool
```

Start with a zeroed, stable-address `Cache_Core`. Default limits are 256 entries
and 512 MiB. Require positive max_entries, allow zero bytes. IDs start at one.
A nonzero resource status invalidates the ordinary return value. Job slices own
one retained token per job. Keep them to observe cancellation, then call
`jobs_destroy` before destroying the core. Never free borrowed demand input.
`inspect` is pure. Pending reports generation and start age, Ready reports all
fields, and unused fields are zero. Probe each known key this way after every
operation. Only `get` advances recency. Drain drops by popping until false.
Compare simultaneous last-release drops as a multiset since Rust iterates a
hash map. Compare pressure drops in victim order. Map enum names by meaning.

## Public asynchronous API

Darwin imports `MTL "vendor:darwin/Metal"`. The wrapper owns one private core.
Do not drive that core independently. Passing nil as device selects headless
bitmap residency for source tests. The Metal path takes an existing device.

```odin
Drop_Proc :: #type proc(state: rawptr, event: Drop)
cache_init :: proc(c: ^Page_Bitmap_Cache, config: Cache_Config, device: ^MTL.Device, allocator := context.allocator) -> page.Resource_Error
cache_register :: proc(c: ^Page_Bitmap_Cache, source: page.Page_Source) -> (Consumer_Id, page.Resource_Error)
cache_request :: proc(c: ^Page_Bitmap_Cache, id: Consumer_Id, keys: []Cache_Key) -> page.Resource_Error
cache_set_visible :: proc(c: ^Page_Bitmap_Cache, id: Consumer_Id, visible: bool)
cache_poll :: proc(c: ^Page_Bitmap_Cache) -> (processed: int, res: page.Resource_Error)
cache_get :: proc(c: ^Page_Bitmap_Cache, key: Cache_Key) -> (Lookup, Image_Lease, page.Resource_Error)
image_texture :: proc(image: Image_Lease) -> ^MTL.Texture
image_pixels :: proc(image: Image_Lease) -> []u8
image_release :: proc(image: ^Image_Lease)
cache_mark_painted :: proc(c: ^Page_Bitmap_Cache, key: Cache_Key)
cache_flush :: proc(c: ^Page_Bitmap_Cache, state: rawptr, drop: Drop_Proc)
cache_release_consumer :: proc(c: ^Page_Bitmap_Cache, id: Consumer_Id)
cache_shutdown :: proc(c: ^Page_Bitmap_Cache)
```

A request replaces demand and schedules all eligible union jobs, even when
the caller repeats a set. Visibility alone never schedules. Poll applies
available results and reports progress in place of GPUI notification. It
never automatically retries deferred work. Flush maintains and drains with
a synchronous non-reentrant callback. Release queues events for the next
flush. Shutdown discards undelivered events. All wrapper operations run on
one owner thread. Use stable storage until shutdown, then reinitialize to reuse.

## Scope and invariant review

Reviewed against `6937479572a8e8fa83aecd514469fa73a44d409d` via
`git show` under `crates/emaki-pdf-gpui/` (`src/cache.rs`,
`tests/cache_residency.rs`, `tests/spike_residency.rs`), local
`../page/model.odin` and its design, and Bukko's `odin/pdf_source` contract.
The policy below applies equally to replay, synchronous tests and the worker
adapter. No UI, PDF parser, atlas implementation, neighboring package edits,
new dependencies or build task changes. Keep the Rust observable behavior
except for explicit resource handling, safe arithmetic and native RGBA storage.

1. **Demand.** A consumer starts visible with an empty set. Copy, filter by
   source ID and deduplicate the complete four-field keys. Unknown IDs and
   unchanged sets or visibility are no-ops in the core. Hidden consumers keep
   their sets. Let U be the union of visible sets. Resident, current-job and
   deferred keys are pairwise disjoint. Jobs and deferrals are subsets of U.
   Residents may survive withdrawal while a consumer of that source exists.
2. **Change.** Compute old and new U around the mutation. Cancel and detach
   only jobs leaving U. Intersect deferrals with new U and remove the changed
   consumer's old and new keys (its stored set on visibility changes). Clear
   all deferrals if any resident leaves U. A successful release also clears
   all deferrals unconditionally. Only the last consumer, counting hidden
   consumers, removes every resident of its source with Source_Released.
3. **Order.** Start U minus residents, jobs and deferrals, sorted ascending by
   (source_id, page, width_px, Thumbnail before Page). One shared u64 clock
   starts at zero. Increment once per start and once per get, including misses.
   Start tick equals generation and initial age. A Ready hit updates age only.
   Lookup priority is Ready, Pending, Deferred, Missing. Paint sets a sticky
   resident bit without ticking. Neither admission nor inspection ticks.
   Reject counter exhaustion before mutation, including the entire start batch.
4. **Completion.** An absent or mismatched job is Stale and cannot disturb a
   replacement. Consume a matching job once and recheck U. Withdrawn work is
   Stale. Matching failure defers the key, stale failure does nothing. An
   oversized result is Refused and deferred before eviction. Insert with
   start age and painted false only when both limits fit.
5. **Pressure.** While count ≥ limit or incoming > limit_bytes − live_bytes,
   choose only ages strictly below the incoming start age. Minimize class
   then age, with undemanded first (Lru), demanded Page second and demanded
   Thumbnail last (both Demand_Pressure). Defer each demanded victim. With
   no eligible victim, defer and refuse the incoming item. Keep earlier
   evictions even on this refusal. A hit after job start therefore protects
   an older image. Maintain uses strict excess and the Rust u64 maximum
   cutoff. Exact sums use checked subtraction and addition, including at
   maximum budget where Rust saturating addition can hide overflow.
6. **Accounting.** Live bytes equal the sum of resident charges and both
   limits hold after every public transition. Removal subtracts once. Queue
   exactly one event per painted identity, including repeated paints, none
   for unpainted images. Move its image reference into the pending node.
   Pop or flush consumes it exactly once, releasing after delivery. Closed
   window discard releases without callback, including remaining residents
   on shutdown. Window_Closed denotes this disposal, never a synthetic drop
   sent to a closed window. Worker results, pending references, leases and
   GPU work are separate from logical residency. Measure them separately.

## Ownership, failure and shutdown

Use a single writer for policy and resource transfers. Reserve before mutation.
One workable arrangement uses stable key records for job/deferred state and
separate resident nodes reusable as linked drop nodes. Retain a key record
while it has demand, a job or residency. Scan consumer sets for membership
without allocating on withdrawal. Prepare replacement sets, tokens, job
batch and queue slots before publishing their respective transitions. Roll
back partial setup with the original allocator. A failed start leaves demand
available for a later request. Reserve admission storage before eviction.
On allocation failure consume and defer the matching job without evictions
and report the resource error. Fail, release, cancellation, drain and teardown
must work under a refusing allocator. Clear all destroyed handles.

* Register using `page.page_source_id`. Bukko passes
  `pdf_source.page_source(source)` from the same Emaki package instance.
  A source ID denotes one live backend. Reject conflicting state/table pairs
  for a live ID as a caller contract violation. The table and state are
  borrowed. Never close them, assume an Arc, or require new retain callbacks.
  Bukko keeps them live through the last release barrier or shutdown and
  joins other users before closing. Hidden and cancelled work still counts
  until callbacks return.
* Use an owned joinable worker with a synchronized queue and preallocated
  result slot per dispatched job. Limit outstanding rendered results, for
  example by waiting for owner acknowledgement before rendering the next.
  Copy task inputs by value, retain the token with `page.cancel_token_retain`,
  borrow it during render and release every owner exactly once. Use a
  thread-safe allocator and worker autorelease pools. A relaxed cancellation
  flag cannot publish results. Synchronize queue and completion handoff.
* Call `page.page_source_page_meta` with the unchanged zero-based index.
  Require present finite positive dimensions. Compute height using f32
  multiply then divide, positive round half up, saturating u32 conversion
  and minimum one as in Rust. Call `page.page_source_render` with requested
  width, derived height, token pointer and allocator. Respect backend errors.
  Validate actual nonempty returned dimensions and exact packed length
  with u64(width) × height ≤ max(int)/4 before multiplying by four.
  Charge actual bytes. Preserve valid alternate output sizes. Destroy owned
  errors with `page.render_error_destroy` and unused or consumed bitmaps with
  `page.bitmap_destroy` on every path. Missing metadata, invalid output,
  render or upload failure use generation-checked fail. Surface resource
  errors separately in poll. Reject stale results before upload.
* Last source release blocks new calls for that source, cancels queued and
  active generations, removes queued borrows and waits for even previously
  detached calls to finish. Discard their results. Track physical users
  independently from the core job map. Shutdown closes intake globally,
  cancels, wakes all waits, drains results, joins and destroys the worker,
  clears source records, destroys core and releases device ownership.
  Never hold a queue lock while calling a backend or joining. Worker exit
  and source quiescence must not depend on a future poll or free result
  space. A backend ignoring cancellation delays the barrier until it returns.
  Zero or repeated shutdown is safe, including partial initialization.

## Metal and image lifetime

Ready returns an owned immutable lease independent of the cache. Other
lookups return zero. Each get acquires its own reference. Release once.
The allocator must survive all leases. In headless mode move the bitmap
into the image and expose only a read-only borrowed pixel slice. In Metal
mode retain the device, allocate one shader-readable RGBA8Unorm texture
with CPU upload support on that device, and replace the full region once
at stride 4 × actual width. Release the CPU bitmap immediately after the
synchronous copy. Metal leases return a borrowed texture and no CPU slice.
No GPUI BGRA swap, CPU pixel loop, second resident bitmap or hit re-upload.
Preserve alpha and row order. A BGRA render target handles its own encoding.

Bind the texture directly on a normal retaining command buffer while the
lease is live. Mark painted on the owner before another cache mutation.
After encoding, the command buffer retains the texture through completion
even if the lease, pending drop and cache are all released before commit.
For unretained command buffers the frame owner must hold the lease until
GPU completion or abandoned encoding. Do not recycle or overwrite an
evicted texture. Completion must never call into a destroyed cache.

## Acceptance matrix

All rows are planned checks. Use the production core and actual wrapper,
including real page tokens and callback dispatch. Keep test doubles at the
source, allocator and event sink boundaries.

| Case | Stimulus and required observations |
| --- | --- |
| Differential | Compare init and each operation with the pinned Rust core. Cover shuffled duplicates, wrong sources, widths, both LODs, hidden changes, unknown/repeated release, clock gaps, exact sorted jobs, retained cancel flags, hit age vs paint, admission, all counts and drop identities. Normalize unordered batches only. |
| Scroll | Capacity 24 and 96 bytes, 12 keys per start from 0 through 488 and back inclusive, 4 bytes per image. Paint and flush each insertion. Check both bounds and inserted minus delivered equals live after flush. Require Lru and exactly one drop per generation after release. |
| Zoom spike | 24 slots, 8×8×4 each. Visit pages 0–119 at one width then 100–119 at another. Sample each miss in flight and after admission, then close. Require 281 samples, at most 6144 resident bytes and 24 painted residents, one in flight observed, 140 distinct painted identities delivered in eviction order and final zeros. |
| Sharing and visibility | Two consumers share K, one also wants J. Hide it, only J cancels. Show and restart J. Release one and retain K, then last and observe Source_Released once. Repeat with closed discard, unpainted removal and double drain. |
| Pressure | 257 demanded 4-byte images under (256,4096) and (300,1024). End at 256 and 1024, key zero deferred, one Demand_Pressure, ten identical requests start nothing. Exercise mixed LOD priority, multiple victims, partial refusal, exact fit, zero budget and 4 into 3. |
| Delay and retry | One slot and 4 bytes. Hit A after B starts, refuse B, hide A, retry B, evict A as Lru. Reverse completion order, duplicate completion, fail old generation after restart, fail current then repeat unchanged demand. Check no retry loop and clear on meaningful change or release. |
| Realistic load | Mix 160×224 thumbnails with 1536×2048 and 2048×2732 pages under 32 MiB and eight entries. Scroll and revisit at changing widths with delayed polling, pinned old images and periodic flush. Recompute bytes independently and track queued, cancelled, pending, leased and released owners to zero. |
| Source and shutdown | Use a PDF-kind Page_Source with barriers around metadata and render. Check exact index, f32 half ties, minimum height, alternate output size, missing/invalid metadata, malformed lengths, all render errors and owned messages. Block a cancellation-ignoring callback during last release and shutdown, unblock from a controlled helper, verify no callback after return. Include full result slot, source reopen, partial init and double shutdown. Coordinator integration can repeat with a real Bukko PDF and close immediately after the barrier. |
| Memory | Sweep fail-at-N allocation through initialization, registration, demand replacement, token/batch, dispatch, render, image and admission. Inject device allocation failure. Verify no partial publication, phantom Pending, leaked token, bitmap, message or drop. Exercise counter overflow, maximum u64 charges and cleanup with all new allocation denied. |
| Device | Offscreen macOS Metal, asymmetric odd-width multirow RGBA fixture with unequal red/blue and nontrivial alpha. Sample nearest at texel centers into a private target without blending. Encode two frames, release leases, evict, flush, replace and shut down before commit. Require both buffers Completed, blit to shared 256-byte-pitch aligned rows and compare every active byte in target order. Check texture identity across hits and upload count. A missing device leaves this gate unverified. |
| Proof | In `proofs/Cache.lean` prove over naturals the subtraction fit test under live ≤ limit, exact sum preservation on distinct removal and fresh insertion, both bounds on successful admission, termination by decreasing candidate count, and exclusion of ages ≥ start. Prove stale generation cannot consume the current job. No sorry, admits or new axioms. State fixed-width refinement assumptions separately. No claim about allocator, scheduling or GPU safety from arithmetic proofs. |
| Model and replay | In `cache.qnt` model two consumers, shared and distinct sources, both LODs, small byte weights and capacity, delayed old tickets and bounded clock. `safe` checks union, disjointness, generation freshness, bounds, exact sum and painted identity conservation across live, queued, delivered and discarded sets. Include `shared_run`, `pressure_run`, `late_run`, `failure_run`, `close_run`. |

In Quint record op = "init" initially and every action with all inputs in its
post-state. In `replay/main.odin` dispatch decoded inputs only to the public
core. Retain actual jobs for later cancellation observations. Compare every
observable after init and each step, including job order, ages, per-key
membership, outcomes and drop stream. Never use expected output to construct
actual state. Copy borrowed trace data before retaining it. Reject mismatched
or malformed traces. Tamper one expected field to demonstrate detection.
Bounded traces do not establish concurrent safety. Retain failing seed and
path, shrink deterministic failures, replay before and after the fix and
keep only minimized regression fixtures in `odin/pdf_cache/tests`.

## Verification handoff

Run from the repository root with the pinned tools and coordinator-built
Raven available. These are future foreground commands. Use a fresh trace
directory under .raven and capture complete logs and terminal exit status
for each gate. The coordinator owns task integration and the full suite.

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
