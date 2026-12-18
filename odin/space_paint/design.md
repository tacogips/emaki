# Painting projected editor bodies

This is the contract for review before Odin implementation. At 6937479,
design-docs/specs/design-space.md §§5–11 and user-qa/space-qa.md #1–7
keep editors live, billboards by default, one displayed stack even at
intersections, and application-owned gestures. Completed space plans
01–04 and 06 already have their mapping, camera, connector, depth, input
and persistence counterparts in space and space_editor. Replace plan 05's
browser overlay with Gekko projected on a borrowed command. Keep 07's
opt-in boundary and 08's editable scene. Replace 09's optional browser
check with required native probes and document the integration for 10.
Window events, native IME and accessibility stay with the next host.
This revision addresses design-review.md and awaits renewed review.

## API and ownership

Use a Darwin package importing base/core, adjacent space, space_editor,
rich_editor, rich_paint and public Gekko gpu, text and projected. Put the
pure slot and budget decisions in a portable decisions/ subpackage so
replay imports ../decisions without GPU setup. Keep other helpers private.
Only tests and consumer use Gekko gputest. Only replay imports Raven.
No new packages outside this tree, native rendering calls or Lean runtime.

Use a zeroed stable Composer shell with self identity, initializing thread,
checked process-unique nonzero u64 lifetime and private storage. Never copy
or move it. Serialize on that thread inside the parent's autorelease scope.
Guard every entry including allocator and provider callbacks against
reentry. Ticket is a copyable (owner identity, lifetime, slot, generation)
value. Never follow a pointer from a ticket. Return values before Result,
which carries status, subordinate domain and original status, failing key
or index where known and any secondary cleanup error.

* init(c, allocator, renderer, host, pool) binds one live Host lifetime,
  one ready renderer and a texture provider. The caller owns all three,
  style backing and allocator through successful drain. Host load is fine.
  Closing and reinitializing that host requires draining first. Capture
  capacities and allocate fixed frame buffers for records, handles, work
  and spans as required by space_editor.frame. Require 1..4096 planes,
  0..65536 links, 0..65536 spans and planes + spans ≤65536. Guard every
  allocation by count ≤ max(int)/stride. Own one projected.Pass of that
  sum capacity and two banks indexed by its two slots. Each bank owns 32
  stable lease cells, 32 rich frame/token records, a Gekko text.Painter
  and dedicated rich_paint.Painter with DEFAULT_LIMITS except max_frames
  32 and max_panels 1. Init in dependency order, unwind completed stages
  in reverse on any failure. Publish only on success.
* Pool is (user, make(user,bank,cell,pixels) → lease/error,
  release(user,lease)). gpu exposes no general sampleable target factory.
  A successful make transfers one exclusive lease with unique cookie and
  borrowed ^gpu.Texture until synchronous infallible release. Require a
  fresh independent tracked single-level single-sample 2D BGRA8Unorm
  linear renderable and sampleable target, exact size, same device, no
  views, aliases, external backing or concurrent use. Failure owns nothing.
  The provider guarantees backing independence and keeps stable owners.
  Check nonnil, identity against every live source and destination,
  gpu.owns_texture, target_size and check_overlay before use. Reject a duplicate
  live cookie as Alias without calling release on that cookie, which
  could free its existing owner. Release a rejected fresh lease once.
  Never release the provider's pointer separately.
  No caller may use bank textures as host attachments. Gekko projected
  performs final class, root alias, device and command validation.
* acquire(c, slot, pixels) → Ticket reserves that idle bank and matching
  projected slot. Parent normally prefers slot 0 when idle, then 1.
  encode(c, ticket, projected.Frame, dpi, clip, moving) → Report consumes
  a fresh host frame synchronously. clip is a half-open target pixel box.
  Report gives copied host token, ordered rasterized keys, hits, plane and
  segment counts, and whether another settled frame is useful. No slices
  into host storage escape. One encode per reservation, one distinct
  uncommitted command per live encode, no active encoder, initialized
  destination. Parent keeps command and target alive through disposition,
  ends adjacent passes itself and never commits a rejected encode.
* abort(c,ticket), submitted(c,ticket), complete(c,ticket), stats(c),
  drain(c). Stats expose both phases/generations/extents, live leases and
  bytes, active rich frames and tokens, submitted count and peak, cache
  hits, successful raster encodes, evictions, failures and projected stats.
  Saturate cumulative u64 counters with sticky overflow. Gauges are exact.
  Queries return copies. Keep a final zero-live summary on successful drain.

## Synchronous join

Check renderer identity, command uniqueness, gpu.check_overlay and exact
reserved size first. Call space_editor.frame on the bound host with the
full preallocated buffers. It finishes pending reveal/layout, stamps visual
generations and advances revision even at idle. Preserve every host error.
Immediately require current_token equality, matching capacities, live
storage and host.busy == 0. With no intervening callback take the host's
existing enter/leave guard for the entire borrow (defer leave on all
exits). Its live/current_token queries permit guarded reads. No public
panel visitor exists. Isolate access to host.st.bindings in one adapter.
Under guard check epoch and revision, require exactly one occupied binding
by serial, matching handle, body, generation, focus, current layout,
visible plane and quiet panel without adapters or media. Cross-check
document, get_plane, body_of and re.state. Reject missing, duplicate or
extra joins between Displayed records, work and paint, including wrong
handle/key pairs or raster scales. Validate all before drawing. Recheck
token and generation before each panel use and after encode. Never retain
Storage, Binding, Panel, layout views, text, or host scratch between calls.
Only re.encode_frame may prepare the panel. No edit, second layout engine,
temporary replacement document or viewport reconfiguration. No async
frame_finished on host data. Damage acknowledgement belongs to the host,
and dirty alone cannot force a miss. A failed paint cannot roll back host
layout, reveal or revision.

## Raster and residency

Read panel logical sizes exactly as the host configures them, Lx =
(width−left−right)/units and analogously Ly. Preserve space's finite
coordinate bound 1e9, scaled sides and positive camera dimensions ≥1e−6,
near ≥1e−6, far > near, FOV 1..170, nonnegative insets, units 1e−6..1e6,
L in [1,1e6]. Require finite dpi in [0.25,8], viewport axes positive,
target axes 1..8192 equal ceil(viewport axis × dpi). Reject NaN, infinity,
invalid tags, bad products and differences before comparisons, division,
rounding or narrowing. Reject reversed or outside-i32 clip edges, intersect
with the target in signed wide arithmetic. Empty intersection or no
planes and no surviving segments returns Empty. Never silently truncate a batch.

Use the frame's quarter-octave raster_scale in [0.25,4] per local unit.
Desired axis = ceil(L × units × raster_scale × dpi), computed left to
right in f64. Check finite positive product ≤4096 before conversion,
1..4096 integer result and actual pixel/L ratio ≤64 on both axes.
Over-budget finite sizes return Capacity, malformed values Invalid.
Use integer u64 bytes = 4 × w × h only after axis guards. One texture
costs at most 67108864 bytes. Per bank cap 32 textures and 134217728
payload bytes including invalid and provisional cells. Test count < 32
and used ≤ cap − cost before allocation. Both banks together cap at 64
and 256 MiB. This counts owned color payload, excluding driver padding,
parent target and delayed native reclamation. Separately bound rich
atlases by their limits and projected storage by two depth targets at
4 × 8192² bytes each plus two 128-byte instance arrays of pass capacity
(allow one replacement depth allocation transiently during acquire).

Use exact bank-local cache identity (host lifetime, epoch, serial, visual
generation, logical size, dpi, integer raster size). Keep generation checks
even across identical UTF-8. Selection, mark, commit, blur, caret and
scroll follow actual panel damage. No independent blink timer. Removal
cannot recycle serials within epoch. A load invalidates even equal serials
and generations. Never globally flush another bank on load or resize.
Separate banks allow two simultaneous submissions at the cost of a cold
first use per bank. No reads of another bank's pending pixels.

Process work in supplied priority order. Reserve all matching hits before
assigning victims. During motion reuse same-content, same-DPI valid entries
at their old size. Parent requests settled frames after 140 ms of quiet.
On settled frames upgrade up to six scale-only mismatches in work order,
report the remainder for continuation. Cold, edited and DPI misses always
use desired size immediately. Validate desired sizes even for deferred
work. Preflight the selected set with the checked budget fold from zero.
If deferred sizes prevent fitting, retry the plan at all desired sizes,
then fail Capacity if still too large. No stale text fallback. Prefer exact
size unused storage, else release unselected invalid then unselected valid
cells in ascending index until count and bytes fit. Never evict a selected
cell. Retire obsolete same-content alternate sizes on successful promotion
so settlement converges. Cache metadata can lose evicted or overwritten
entries on failure. Invalidate before writing, publish new tags only on
successful GPU retirement. Preserve untouched hits on cancellation.
Invalidate the failed bank's color contents on GPU error.

For each miss use gpu.overlay_pass(texture) as a fresh descriptor and
re.encode_frame(panel, bank painter, command, descriptor, logical, empty
media, re.BACKGROUND). This opens a clear/store pass via gpu.begin_clear,
uses current layout and clip, and closes the encoder. The editor internally
aborts its own failed frame. Journal each successful rich handle immediately,
even before checking returned generation. No extra scroll offset. Finish
all raster passes before projected.encode on the same command. Resolve
textures by key in **paint** order, never work order.

## Projection and coverage

Compute in f64. For each TL,TR,BR,BL client corner subtract viewport
origin and form N = (2x/width−1, 1−2y/height). Use recorded positive
view depth d in [near,far]. Orthographic clip is (Nx,Ny,(d−near)/
(far−near),1). Perspective clip is (Nx d, Ny d, far × (d−near)/
(far−near), d). Interpolate those homogeneous vectors along the plane
edges then vertically at u = left/width or 1−right/width and v =
top/height or 1−bottom/height. Require strictly ordered fractions in
[0,1]. This crops geometry to the body before division. Map full UVs
(0,0),(1,0),(1,1),(0,1), opacity 1. Insets emit neither color nor
depth. The host still owns padding for picking. Preserve linear
premultiplied samples, nearest perspective interpolation, zero alpha
discard and Always depth replacement by the last contributing body.

Preflight all geometry and colors before the first re.encode_frame.
Use frame.spans in order and join connector_id uniquely to connector_at
for style. Preserve surviving endpoints and gaps, including suppression
behind the host's full interaction planes even in transparent insets.
Do not regenerate hidden pieces or cull a side endpoint again. Derive
endpoint d = dot(eye−world,b), b = (cos pitch sin yaw, sin pitch,
cos pitch cos yaw) in radians, eye = target + distance b. Use supplied
client endpoints and the same clip formula. Permit roundoff at clipped
depth boundaries within 1e−9 × max(1,abs(bound)), snap only that excess.
Reject from_client == to_client in f64 as Invalid. Require finite straight
linear RGBA in [0,1]. Premultiply in f64 as (r a,g a,b a,a), narrow to
f32 and replace every subnormal or zero (including underflow) with +0.0,
including alpha. This monotone conversion preserves 0 ≤ rgb ≤ a ≤ 1.
Recheck that inequality and finiteness or return Invalid. Support
stroke_width 1 as Gekko's one device pixel line, return Unsupported for
other visible widths. LessEqual against body depth, no link depth writes.

For each primitive divide all four components of all vertices by one
common max(w) in perspective, never independently. Return Invalid if
min(w)/max(w) < 1/256. Require finite vertex components before and after
f32 conversion, |xyz| ≤65536, w in [1/256,256]. Vertex subnormals,
nonzero underflow and range violations return Invalid.

From the narrowed clip vertices compute 2D positions (x/w,y/w) in f64.
Require nonzero absolute 2D area for each body triangle (0,1,2) and
(0,2,3), else Invalid. Either winding is valid with CullMode.None.
A valid f64 span between adjacent plane breakpoints can narrow to
identical f32 clip endpoints. Skip only that segment when the narrowed
positions coincide, without epsilon merging or joining across gaps.
Count only surviving segments. For a nonempty scissor return Empty only
when no body planes and no surviving segments remain.

Apply the same clamped pixel scissor to each primitive.
Let Gekko clip offscreen geometry. No Metal calls,
shader code, private descriptors or synchronous readback in production.

## Disposition and errors

Check owner/thread and open state, reentry, ticket identity and index
before indexing, positive matching generation before phase, then argument
shape and downstream checks in call order. Wrong address/thread is Owner,
zero/closed is Closed, reentry and wrong phase Busy, mismatched ticket
Stale (same-generation repeat completion Busy). Check u64 exhaustion
before increment. Keep Invalid, Empty, Capacity, Exhausted, Allocation,
Unsupported, Alias, Device, Unavailable, Pending and GPU_Error distinct.
For host or editor rejection return Host_Error or Panel_Error with cause
(including nested panel_error when present). Retain projected errors and
map rich allocation/limit failures to Allocation/Capacity when exposed.
Report the first cause with a separate discard-required flag. No implicit
success, wrapping counters, partial publication or automatic retries.

Each successful acquisition pins the entire bank exclusively through
abort or terminal completion. Only the current reservation may populate
it while encoding. No other writer, even after a resize or load. Run
the same decisions.transition as replay, validating phase before making
a native call and feeding its observed outcome back once.

| From | Event and evidence | Result |
| --- | --- | --- |
| Idle | acquire, projected.acquire succeeds | Reserved, increment generation, record extent and projected token |
| Idle | native refusal or exhausted | unchanged, zero ticket |
| Reserved | encode succeeds through projected.encode | Encoded |
| Reserved | any admitted encode fails, even before first draw | Discard only, keep all earlier handles |
| Reserved, Encoded or Discard | irrevocable abandonment, required NotEnqueued checks pass and projected.cancel succeeds | abort each open rich frame, invalidate writes, Idle |
| Encoded | parent committed and projected.submitted accepts | transfer rich handles with rp.submit, Submitted |
| Submitted | projected.complete sees terminal success or error | rp.complete every submitted token, publish or invalidate, Idle |
| Any live phase | evidence pending | Pending, unchanged |
| Both idle | drain | destroy and close |

Preflight failures before admission (foreign/stale ticket, wrong phase)
leave state untouched. A rejected acquire cannot strand a reservation.
On encode failure prohibit commit of the entire command, including
after partial projected draws. For abort the parent guarantees no future
enqueue and no past commit. Never enqueue separately.

Journal the borrowed renderer, command, destination and extent before
rasterization. Track whether projected retained the command from its
encode result (success or Discard_Required). A skipped call, preflight
rejection or failure that unwound temporary pins leaves projected
Reserved. In that phase projected.cancel cannot check the command.

* Whenever open_count > 0 and projected has no command pin, space_paint.abort
  must first call gpu.check_overlay(renderer, cmd, target, extent) on
  the original frame. Only .None establishes NotEnqueued. On
  .Already_Submitted, .Unavailable or any other failure return Pending
  with the cause, feed abort evidence 0 and leave Discard, handles,
  leases and pins unchanged. Call neither projected.cancel nor rp.abort.
* With that check satisfied or unnecessary, call projected.cancel.
  For a retained command it verifies NotEnqueued itself. Only successful
  cancellation permits rp.abort of journaled handles. Feed abort evidence
  1 only after cleanup succeeds. A retry after journaled cancellation
  resumes cleanup under the same irrevocable abandonment guarantee.
* Keep command and target alive through successful abort, then discard.
  On uncertain commit retain all pins. Register a committed Encoded
  frame even if completion raced it. A committed Discard command violates
  the parent contract and remains pinned, with no cancellation shortcut.

The bank's dedicated painter remains inaccessible to any other frame
throughout the commit-to-registration interval. Thus even open atlas
pages cannot be written in flight. Transfer is allocation-free for the
journaled successfully encoded open frames. Gekko owns native retains
for the projected command, target and sampled sources. Keep the bank's
leases independently. Journal each successful substep, including native
cancellation, submission or terminal outcome before rich cleanup. On
unexpected internal cleanup/transfer error quarantine that bank, continue
independent releases, return the error and require retry of the same
operation on remaining entries only. Never repeat a native transition,
publish or mark Idle early. No reuse on unresolved error. After terminal
GPU failure report GPU_Error once, retire only that ticket and require
new raster work for that bank. A lost renderer requires draining known
terminal work and fresh init. Missing terminal evidence never frees pins.

Callbacks carry copied tickets to the owner loop, never pointers to
composer storage. Check lifetime via the parent's live owner registry
before dispatch. Poll only the matching command through projected, no
queue-order inference, fence substitution, hot-path wait or timeout
release. To shut down stop admissions, dispose uncommitted reservations,
register commits, service both slots through terminal evidence and retry
drain. Drain itself refuses any live slot with Busy. Destroy projected,
release every bank lease, destroy rich then text painters and free arrays
and storage with the original allocator. Journal any teardown failure,
block new work and retry unfinished cleanup. Repeat drain of a zero shell
is harmless. Parent releases host, provider and renderer last.

## Executable correspondence

SpacePaint.lean imports Std. Match raster and reserve exactly after checked
ceil. raster_exact supplies the multiplication bound used by reserve_safe,
including safety of truncated subtraction. book folds the same guard over
a whole selected set, book_safe depends on reserve_safe, two_banks combines
the resulting Fits bounds. Actual replacement applies reserve again after
subtracting only released cells of known charge. Slot phase codes 0..4
are Idle, Reserved, Encoded, Discard and Submitted. step op codes 0..4
are acquire, encode, abort, submit and poll. preserves starts from valid
zero, live_identity freezes generation and extent, fresh_pin issues a
strictly newer bank pin. stale is identity. pending_abort preserves the
entire slot on abort evidence 0. submitted_pin requires a matching
terminal poll to release. Check vectors by evaluating the Lean
definition in a scratch copy and comparing every position to independently
called production decisions and the literal vector_values. Include both
capacity boundaries and actual pin values. No claim about GPU execution,
floating conversion, allocator correctness or Odin refinement follows
from these integer proofs.

paint.qnt models the two logical banks and exclusive reservations, with
generation ceiling 4 instead of max(u64), two representative positive
extent codes instead of width × 16384 + height, and final drain admitted
only when idle. Evidence 0 means unavailable acquire, failed encode or
pending disposition, 1 success, 2 terminal GPU failure on poll only.
Drain has zero evidence. Positive extent only on acquire. Token zero
on acquire/drain, otherwise the supplied generation including stale zero.
Accept idx 0 or 1 even for drain. Status and phase changes are exactly result
and advance. Model one lifetime up to closure, excluding repeated shell
destruction, cache contents, wrapper validation and internal quarantine.

Follow ../space/replay/main.odin with relative imports, q.Driver and
q.replay_file per filename. Decode only op, idx, token, dimArg and obs
as inputs. Initialize fresh production decisions, compare init and every
post-state including status, live, both slots' ph/gen/extent, both pins'
serial/dim and legal. Maintain independent shadow pins from actual prior
ledger and events, compute legal from actual before/after and verify
safe. Never copy expected state to drive operations. Reject malformed
shapes, unknown tags, empty or repeated init and divergences with path,
step and precise field. Borrow rows only during dispatch. Print Replayed
N traces only after complete success and cleanup.

## Consumer and evidence handoff

Ember builds consumer/main.odin with a real gputest.Fixture and stable
Color cells via make_color(.Private, sampled=true), target and release_color.
Use a separate destination per in-flight command. Follow projected/consumer
for begin, open clear, end, borrowed handle, encode, stage_bgra, commit,
submitted, wait through Pending, complete, take_bgra and close. Stage only
in test code, inspect only after completion. On abandonment, callers must
finish space_paint.abort before gputest.discard(&k), including when
projected never retained the command. Pending forbids discard.
Check every return including cleanup. Exit nonzero on unavailable hardware, validation diagnostic or
any mismatch. Keep native rendering symbols out of Odin comments as
well as code. Use GPU_Error for expected failure probes so passing logs
cannot match the verification script’s GPU diagnostic pattern.
Log each probe's scene, coordinates, expected BGRA or
range, tolerance and actual bytes. Do not derive expectations from the
production projector, cache counters or a captured reference image.

* Independent fixture at 320×240, dpi 1, origin (20,10), orthographic
  FOV 90, distance 120, near 1, far 500, zero target/angles. Two unit
  billboards 160×100, centres (−40,0,0) and (40,0,20), all insets 10,
  units 1. Body boxes in target pixels [50,190) and [130,270) by
  [80,160). Use Helvetica 16/20, black foreground, opaque white-ish
  re.BACKGROUND (BGRA 250,247,247,255 ±1) over blue (255,0,0,255).
  Check (45,120) blue, (80,145) back and (250,145) front paper. Place
  a real row of black block glyphs on the back extending under the front.
  Require dark interior pixels in a fixed row window x=120..129 (front
  inset) and paper at x=140..175 over the same ink with front initially
  blank. Verify the covered ink with front hidden. Use a fixed interior
  y band in the first line, record exact samples and minimum dark count.
  Focus front, insert black blocks via host input and require new dark
  pixels there with unchanged back. Check actual text and selection.
* A red width-one world line x=−150..150, y=−20.5, z=−10 should
  cover (15,140) and leave (160,140) paper. Move it to z=40 and
  require red (0,0,255,255) there. Verify clear outside a narrowed
  scissor. Move camera target x to 30, require (250,145) blue and
  (215,145) paper. Resize viewport to 400×240 and target accordingly,
  expect (250,145) paper again. Repeat with dpi 2 and scaled probes.
  Add tilted perspective checks using independent ray/plane intersection
  at pixel centers, including texel placement distinct from affine UV.
* Warm the same slot, require zero reraster on unchanged frames and pure
  translation, exactly one after a focused edit. Exercise selection,
  scroll, preview/cancel, caret on focus change, motion and settle,
  hide/remove and successful load reusing serials. Verify old pixels never
  return. Exercise invalid dpi and extent then abort and recover. Hold
  two real submissions, refuse a third and drain, retire in reverse
  registration order and reject late callbacks after reuse. Require zero
  live pins, leases, commands and fixture resources after teardown.
  Print SPACE_PAINT_CONSUMER_OK alone only after all effects pass.

Riela owns verify.py --prove, the Lean axiom audit and Quint check in
.raven/space-paint-prove.log. Require successful terminal exit and Neon
approval on these same three files before implementation. Repeat both
after any contract change. Later verify.py checks fingerprints, dependency
closure and GPU boundary, seeded bad-memory unit tests and real consumer
under MTL_DEBUG_LAYER=1 with -vet in none and speed modes, then 100 safe
traces × 60 steps at seed 12345 and controls.py. Keep #+test isolation.
Use .raven/space-paint-verify.log and its fresh evidence directory.
Record complete logs, paths, seeds and terminal exit status for each
command. Missing or partial evidence fails. Coordinator owns aggregate
mise run test. No speedup claim without separate measurements.

Controls receive one fresh directory. Replay reverseTest and cancelTest,
corrupt pins[1].serial on a live row and require that exact divergence.
Run independent boundary vectors, malformed joins, reentrant host close,
nonfinite values, allocation failure sweeps and provider failure after a
successful first raster. For that partial Discard, check that submitted
or unavailable overlay evidence leaves all gauges pinned and both cancel
and rich abort uncalled. Exercise those refusal branches with controlled
evidence without committing rejected work. Verify successful abort on a
real uncommitted command before discard, leak-free reuse and terminal
error handling. Include reversed winding, either degenerate triangle,
a zero f64 span, co-aligned breakpoint slivers alone and alongside valid
geometry, and RGBA (1e−20,0,0,1e−20) and (1e−25,0,0,1e−25) with red
flushed to zero and normal alpha preserved. Check subnormal alpha also
clears RGB. Bound the perspective ratio at 256 and just above.
In an isolated copy require passing baseline,
compiling mutation dropping left inset that fails the named body-edge
assertion, then restored pass. Preserve full subprocess logs and print
SPACE_PAINT_CONTROLS_OK only at the end. Minimize deterministic failing
ITF with Raven and retain regressions under tests/. Ember records actual
implementation and tests separately. Neon reviews fresh evidence and
the final diff. Native presentation and IME remain unverified here.
