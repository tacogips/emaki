# Implementation: `odin/space_paint`

Production compositor for projected editor bodies, built against the real
`space_editor` host frames and the public Gekko projected pass.
`design.md`, `proofs/SpacePaint.lean` and `paint.qnt` are unchanged; this
note records how the approved contract is realized. The two non-blocking
design-review notes are applied: the partial-raster abort overlay gate
uses a `raster_entered` flag set immediately before the first panel
encode (a strict superset of open rich frames), and replay rejects
out-of-domain `obs`/`dimArg`/`token` combinations on non-matching ops.

## Files

| File | Role |
| --- | --- |
| `space_paint.odin` | Composer shell, init/acquire/abort/submitted/complete/drain/stats, journaled disposition |
| `geometry.odin` | Checked raster/clip arithmetic, body-crop projection, connector premultiplication, synchronous encode join and raster plan |
| `decisions/decisions.odin` | Pure slot reducer and budget fold shared with replay (ceiling-parameterized) |
| `consumer/main.odin` | Real-fixture pixel consumer; prints `SPACE_PAINT_CONSUMER_OK` only after every effect checks |
| `replay/main.odin` | Quint ITF replay of `paint.qnt` through `decisions` with shadow pins |
| `controls.py` | Directed replay, tampered traces, independent vectors, GPU failure modes, left-inset mutation |
| `space_paint_test.odin` | `#+test` unit vectors, each proc `@(test)`-registered (see `tests.md`) |

All production sources carry `#+build darwin`. The package imports only
`core:*`, adjacent `space`, `space_editor`, `rich_editor`, `rich_paint`
and the public Gekko `gpu`, `text` and `projected` APIs. Only tests and
the consumer import `gputest`; only replay imports the Quint driver.

## Ownership

`Composer` is a zeroed stable shell (`self`, initializing thread,
process-unique nonzero `u64` lifetime, private `Storage`). It is never
copied; every entry checks owner/thread/open state and takes a reentry
guard (`Busy` on reentry, including provider callbacks). `init` binds
one live host, one ready renderer and a `Pool` (`make(user, bank, cell,
pixels) -> (Lease, bool)`, infallible `release`), validates host
capacities (1..4096 planes, 0..65536 links/spans, planes+spans ≤ 65536),
preallocates the `space_editor.frame` buffers and the projected
plane/segment buffers, builds one projected pass of planes+spans
capacity and two banks (32 lease cells, 32 rich frame records, a text
painter and a rich painter with `max_frames = 32`, `max_panels = 1`).
Stages unwind in reverse on failure and the shell publishes only on
success. The caller owns renderer, host, pool, style backing and
allocator through successful `drain`.

`Ticket` is a copyable `(owner, lifetime, slot, generation)` value; a
ticket is never dereferenced, only compared. Values precede `Result`
(status, domain, original subordinate code, failing key/index,
secondary cleanup error, panel error, discard-required flag).

## Operations and disposition

`acquire` reserves an idle bank and matching projected slot (parent
prefers slot 0, then 1) and journals the projected token. `encode`
consumes one fresh host frame synchronously (see below), journals
renderer/command/target/extent before rasterization, then resolves
textures in paint order and calls `projected.encode` once on the same
command. `submitted` registers a committed command and transfers each
journaled rich frame with `rp.submit`. `complete` polls the matching
command only; terminal evidence is journaled before `rp.complete`,
cache tags publish on success, and a terminal failure invalidates the
bank's color contents. `abort` follows the design table: with no
projected command pin and raster work entered, `gpu.check_overlay` on
the original frame must return `None` before `projected.cancel` and
`rp.abort`; any other evidence is `Pending` with pins, leases, handles
and phase unchanged, and neither cancel nor rich abort is called. Each
successful native substep is journaled before rich cleanup, retries
resume remaining entries only, and quarantine blocks reuse on
unresolved internal errors. `drain` refuses live slots with `Busy`,
otherwise destroys the projected pass, releases every lease, destroys
rich then text painters, frees storage and keeps a final zero-live
summary on the shell. Counters saturate with a sticky overflow flag;
gauges (live leases/bytes, active frames, submitted current) are exact.

Precedence: wrong address/thread `Owner`, zero/closed `Closed`,
reentry/wrong phase `Busy`, mismatched ticket `Stale` (same-generation
repeat completion is `Busy`), then argument and downstream checks in
call order. Any admitted encode failure feeds discard evidence, keeps
earlier journaled rich handles, and forbids committing the command.

## Synchronous join and raster plan

`encode` checks renderer identity, distinct live command, overlay
evidence and the exact reserved extent, calls `space_editor.frame`
into the preallocated buffers, requires token/capacity equality and a
quiet host, then holds the host enter/leave guard for the whole borrow.
Binding storage is read only through one adapter. Under the guard it
validates epoch/revision, the exactly-one binding/record/work join per
paint handle (handle, key, generation, raster scale, visible plane,
current quiet panel), body logical sizes, and panel generations before
each use and after encode.

Desired raster axes use `ceil(L × units × raster_scale × dpi)` in f64
with finite/positive/≤4096 and pixel-per-logical ≤ 64 gates
(`Capacity` for over-budget finite sizes, `Invalid` for malformed).
Cache identity is bank-local `(epoch, serial, generation, logical
size, dpi, raster size)`. Work is processed in priority order: exact
hits reuse, motion reuses same-content entries at old size, settled
frames upgrade at most six scale-only mismatches and report the rest,
cold/edited/DPI misses rasterize at desired size immediately. The
selected set is preflighted with the zero-based budget fold (32 cells,
128 MiB per bank), retrying deferred entries at desired sizes before
`Capacity`. Eviction releases unselected invalid then valid cells in
ascending index, never selected cells; cells are invalidated before
writing and published only on successful terminal completion. Misses
encode via a fresh `gpu.overlay_pass` descriptor into
`re.encode_frame(panel, bank painter, command, descriptor, logical,
{}, re.BACKGROUND)`, journaling each successful rich handle before
checking its returned generation.

## Projection and coverage

Body corners crop homogeneous clip vectors to the body fractions
before division (orthographic and perspective formulas in f64, depths
from the frame records). Each primitive divides by one common max(w)
with the 1/256 ratio floor, narrowed `|xyz| ≤ 65536` and
`w ∈ [1/256, 256]` bounds, and no subnormal or nonzero-underflow
vertices. Both body triangles require nonzero narrowed 2D area (either
winding). Connector spans join uniquely to `connector_at` for style;
zero-length f64 spans are `Invalid`, subnormal-flushed primaries that
narrow to coincident endpoints are skipped without merging gaps, and
only surviving segments count. Colors premultiply in f64, narrow to
f32 with subnormal/zero flushed to `+0.0` (alpha included), and recheck
`0 ≤ rgb ≤ a ≤ 1`. Width 1 is the one-pixel line; other visible widths
are `Unsupported`. Endpoint depth roundoff within
`1e-9 × max(1, |bound|)` snaps to the bound. One clamped scissor
applies to every primitive; insets emit neither color nor depth.

## Proof and replay correspondence

`decisions` is the production form of `SpacePaint.lean` (`raster_bytes`,
`reserve`, `book`, phases 0..4 for idle/reserved/encoded/discard/
submitted, ops 0..5 including drain) and of `paint.qnt` (`result`,
`advance`, pin ledger, `legal`). The consumer-facing reducer runs at
`max(u64)` ceiling; replay runs ceiling 4 with extent codes 1..2.
Replay decodes only `op/idx/token/dimArg/obs`, drives a fresh reducer,
maintains shadow pins and legality from the actual prior ledger,
compares status/live/legal, both slots and both pins field by field,
and rejects malformed shapes, unknown ops, out-of-domain fields,
repeated init and divergences at the precise step/field.

## Consumer and controls evidence

`consumer/main.odin` renders the two overlapping billboards from the
design fixture into real fixture targets and checks independent pixel
probes (outside blue, back/front paper, margin ink window, covered ink
revealed by hiding the front, front edit ink, link occlusion in both
depth orders, scissor clear, camera pan, resize, dpi 2, and a tilted
perspective plane probed by independent ray/plane intersection against
screen-affine placement; probe pixels are preselected from the
ray/plane and affine geometry alone, on both the perspective-ink
and perspective-paper sides). It also checks warm-cache zero reraster,
motion reuse, exactly-one reraster on focused edits, selection/preview/
cancel and focus-caret renders, settle upgrades, hide/remove, load with
reused serials, invalid dpi/extent recovery, provider failure recovery,
two held submissions with a refused third, reverse-order completion,
late-callback `Busy`/`Stale`, and zero live leases after drain.

`controls.py` replays the directed Quint witnesses, rejects tampered
`pins[1].serial`, unused-field, repeated-init, empty and malformed
traces at their intended steps, recomputes the Lean vector list and
the premultiply/ratio/sliver/triangle witnesses independently, sweeps
init allocation failures to a clean zero shell, and drives GPU modes
for partial-discard pending evidence (committed command leaves phase,
frames and leases pinned), uncommitted abort recovery, malformed join,
reentrant host close, nonfinite dpi and duplicate lease cookies. The
mutation stage drops the left inset in an isolated mirror and requires
the named `BODY_EDGE_MISMATCH` failure between passing baselines.

## Verification repairs

The latest verify log failed three unit tests. `divide_ok_f32` now
normalizes a narrowed `-0.0` to `+0.0` bits (zero underflow and
subnormals still reject), and `fold_plan` bounds-checks hit cells and
folds an already-allocated miss (zero `desired`, bound `hit_cell`) at
that cell's size while an unallocated zero-size miss still fails the
reserve. In `test_numerical_more_counterexamples` the perspective
expectations used the viewport-corner hom x (`-10`) instead of the
TL client-corner hom x (`-0.75 × 10 = -7.5`) and raw endpoint z
values instead of the lerped homogeneous z; corrected to TR/BR x
`1.875` and z `4812.5/499` (TL) / `9187.5/499` (TR), matching the
design's crop-before-divide lerp and the other corner tests. The
unit, consumer, replay and controls results for this revision are
the verify step's fresh evidence, not recorded here. The consumer
load stage now collapses the carried-over front selection to the
start of the saved text before inserting `Q`, so the edit prepends
on the first visible line (and the snapshot restore check stays
meaningful) instead of replacing the selected range or landing
past the scrolled view. The speed build also failed two alias assertions:
the dummy textures were zeroed stack values whose contents are never
read, so `-o:speed` could merge them into one slot and distinct
addresses compared equal. Heap-allocating the dummies with
`new(gpu.Texture, ...)` then failed both builds: `gpu.Texture` wraps
an empty ObjC object (zero size), so the allocation yields nil. The
test dummies are now distinct never-dereferenced identity pointers
(`(^gpu.Texture)(uintptr(0x10))` / `0x20`, the idiom in gekko's
`scene_paint` contract test), which the optimizer cannot merge; the
assertions themselves are unchanged. Production callers pass real
lease and target texture objects, so `texture_alias`, which only
compares pointer identity, needed no change. The replay also failed
to compile: its `State` field `dec` shadowed the `dec` package alias
once a second `dec`-typed field (`ind_pins`) joined the same struct,
an illegal declaration cycle. The field is now named `red`; the ITF
field names, shadow-pin reconstruction and comparisons are unchanged.
The controls harness itself then failed to compile: its sliver
counterpart variable was named `distinct`, an Odin keyword, so the
parser rejected the declaration and every following statement in
`run_vectors`; it is now `far_pair` (the emitted `distinct_skip`
label is unchanged). The same harness declared `partial_discard`
without the `->` return arrow, which ended its body at file scope;
the arrow is restored. The allocation sweep that feeds `init`
failures one at a time now runs to 600 armed failures instead of 90,
so the first succeeding init is reached even if painter setup
allocates more often than the buffers alone; the sweep still breaks
at that first success and requires a clean zero-shell drain at every
armed failure before it. All other checks in the last verify log
passed and are untouched. A fresh foreground run of the unit suite
then found two flawed test expectations rather than production
defects, both fixed in the tests: `test_encode_native_gates_fresh`
now expects the bank extent to remain at its acquired size on a
native-gate refusal (the earlier expectation codified the pre-fix
overwrite), and `test_encode_guarded_geom_edges_latest` now
fabricates slivers on every span and coincident body-crop corners
(equal client edges) so the degenerate-triangle refusals actually
fire after interpolation. The same run found the replay safe check
comparing against `dec.Slot{}`, which Odin rejects in that position;
it now compares against `dec.EMPTY_SLOT`. The following verify log passed the unit,
consumer (both modes), Quint and replay-tamper stages and failed only
building the controls harness: the far-pair `divide_endpoint` ok flag
`dok` was declared but not used, so the vector, GPU-mode and mutation
stages never ran. The harness now checks that flag beside the other
divide results; no production source changed for this repair.

The next verify log then failed only the consumer blur probe
(`blur changed 0 pixels`): cancel restores a selection range, which
paints no caret bar, so blurring changed no pixels. The consumer now
collapses the selection to an end-of-text caret and renders that
focused frame before blurring, so the blur diff is the caret bar
itself. The same pass hardened three downstream consumer stages that
the early exit had not reached: the load snapshot is taken after
collapsing the selection to the start (so the loaded frame should
match the saved frame within a caret width, and the Q frame must
differ from it by more), the tilt probe separation is 12 panel units
past the four-block ink edge on both sides, and slot 0 is re-warmed
at dpi 1 after the dpi-2 frame so the tilted moving frame counts
only the cold tilt panel (dpi-2 tags are not motion-reusable).

Terminal evidence in the preceding verify round passed every
stage: the Lean axiom audit (87 declarations, 39 theorems, only
propext/Classical.choice/Quot.sound), Quint check, dependency
closure and GPU-boundary checks (0 native references), 105 unit
tests in both `-o:none` and `-o:speed` modes (seed 12345,
fail-on-bad-memory), the consumer with Metal API validation in
both modes, 100 Quint replay traces for the `safe` invariant at
seed 12345 and 60 steps, and controls including the GPU modes
(alloc/pending/recover/join/reenter/nonfinite/dupcookie/
gpuerror/geom), Lean `vectors` evaluated in a scratch copy and
matched position-by-position against production `decisions`, and
the left-inset mutation stage (baseline pass, mutant fails at the
named body-edge assertion, restored pass). The repairs below were
made against that log and the review recorded in `review.md`;
their evidence is the fresh verify log of the following round.

## Review repairs

The rejected review's six blocking findings are addressed as
follows. (1) `cell_selected` now covers miss-assigned cells, so a
texture already rasterized onto the current command can never be
evicted under later pressure in the same frame; `alloc_cell`
prefers exact-size unselected invalid storage, reused in place
with its lease kept and tags cleared (no release, no fresh make),
ahead of fresh slots, and preserves valid cached cells while
count and bytes fit, evicting only under pressure (invalid cells,
then valid exact-size in-place reuse, then valid releases, in
ascending index); provider make failures and duplicate/zero-cookie
rejections clear the provisional cell instead of leaving a phantom
lease.
`test_alloc_cell_fresh_edges`, `test_bank_helpers`, and
`test_ownership_edges_more` assert the new semantics.
(2) `encode` keeps the acquired extent until the frame extent is
validated, and the post-encode token recheck runs before the
success transition is fed, so a stale token lands in Discard
instead of Encoded. (3) `encode_guarded` now cross-checks
`se.document` and `se.interaction` (generation, focus, current,
visible), binding body against `se.body_of`, rejects duplicate
paint handles, validates plane centre/scale/scaled sides and full
span world bounds, always checks stroke width finiteness, marks
motion reuse deferred (retrying at desired sizes on fold failure
with the hit count decremented), and checks the returned panel
generation before recording it; panel errors carry key/index.
(4) `abort`/`submitted`/`complete` continue independent cleanup
after a rich error, return the first error, and refuse reuse
while quarantined (acquire and encode read the flag); `drain`
restores the pre-drain reducer on teardown failure (generations
preserved, shell sealed, retryable) and destroys the text
painter only after its rich painter is gone. Init maps text and
rich subordinate errors explicitly. (5) The consumer tilt probe
selects pixels purely from ray/plane and affine geometry against
a four-block ink band (no rendered pixel influences selection)
and counts dark hits at those coordinates; scroll, refusing
drain while two submissions are held, selection/preview/cancel
and focus-caret pixel diffs with raster deltas, old-pixels-after-
load dark counts, and settle continuation (eight scale-only
mismatches upgrading six at a time under `need_more`) are all
exercised. (6) Controls never commit the rejected Discard
command: pending evidence comes from a legitimately committed
slot-1 command (Already_Submitted) and a memoryless diagnostic
target (Unavailable), with gauges pinned and no provider releases
across both refusals before uncommitted abort and discard; Lean
vectors are evaluated by `lean` in a scratch copy and compared
position by position; the allocation sweep runs over a tracking
allocator across Alloc/Alloc_Non_Zeroed/Resize modes and requires
a Closed zero-gauge shell at every armed failure; terminal
GPU_Error, sliver-alone Empty, sliver-alongside-valid, and
zero-span geometry run through encode (the encode-side zero-span
and degenerate-triangle Invalid guards, unreachable through the
host span filter, are witnessed by
`test_encode_guarded_geom_edges_latest` on fabricated frame
fields); replay derives legality from the actual post-state slot
and verifies the Quint `safe` invariant on the actual reducer
state every step. Secondary tamper cases now target live
post-init rows.

The latest verify log passed every stage except controls `geom`,
which failed at its first two-connector publish: the harness host
was built with link capacity 1, so `set_connectors` refused the
pair. The harness host now carries 4 links (the capacity every
other two-connector mode already assumed), the baseline second
connector sits inside the viewport, and the zero-length-span and
degenerate-triangle guards — unreachable through the host span
filter and plane mapper — are now also exercised inside controls
itself: `fab_geom_case` tampers a genuine frame's span client
endpoints or body-crop corners between `se.frame` and
`sp.encode_guarded` on a real reservation and begun command, and
requires the `Host_Error`/`Invalid` discard, an abort, and an
uncommitted discard for the zero span and for each degenerate
body triangle. The consumer tilt probe gains the mirrored

(-40 degree) plane: mirroring flips the sign of
(perspective − affine), so the reverse side that cannot occur
for the original orientation is probed there unconditionally
(candidate floor 8, at most 40% dark), completing the
both-directions distinction from affine UV.

The next review recorded two blocking findings, both repaired
here. First, `alloc_cell` destroyed and reallocated exact-size
storage and evicted valid cached cells ahead of invalid cells and
free slots; it now returns whether the lease was reused in place
and follows the order in the first repairs paragraph above, with
`encode_raster` skipping `pool.make` on reuse while running the
same cookie, alias, ownership, size and overlay checks (a reused
lease stays owned by its cell on validation failure instead of
being released or cleared). `test_alloc_cell_fresh_edges`,
`test_alloc_cell_eviction` and `test_ownership_edges_more` assert
in-place invalid reuse ahead of a lower-index valid cell, valid
preservation while a fresh slot fits, and valid exact-size reuse
only under pressure. Second, the degenerate-triangle controls
collapsed both triangles at once and never exercised the second
`triangle_ok` guard; `fabricate_isolated_degenerate` (unit test)
and `fab_isolated_degenerate` (controls) now move only client
corner 1 or only corner 3 by the exact bilinear amount that makes
the cropped tr coincide with br or the cropped bl coincide with
tl, asserting `vertices_coincide` on the degenerate pair and that
the complementary triangle still passes `triangle_ok`, so kind 2
reaches only the `(0,2,3)` guard. The review's non-blocking notes
are also addressed: `abort` refuses with `Busy` once
`submitted_done` and `submitted` once `cancel_done`, so a
quarantined wrong-operation retry never invokes the opposite
native transition; replay derives `prior_pins` from the shadow
ledger and includes both legal flags in `safe_ok`, matching
`paint.qnt`; controls assert zero bad frees in the allocation
sweep and a `raster_encodes` increment on GPU-error recovery.
The post-encode generation check is retained as returned-gen
against live panel state: `encode_frame` preparation may
legitimately advance the generation (e.g. scroll clamping)
before rasterizing that layout, in which case the returned gen
and live state advance together and the plan entry is updated to
the returned gen, as the existing final recheck requires.

## Not established here

Native window presentation, live keyboard/IME and accessibility stay
with the next host stage. No speedup is claimed: cache counters in the
consumer evidence are counts of production raster encodes and hits,
not timings. Integer proofs cover the budget fold and slot pins only;
they make no claim about GPU execution, float conversion or allocator
correctness beyond the executable vectors above.
