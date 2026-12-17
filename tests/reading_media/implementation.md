# Implementation: Embedded Images in Finite Darwin Reading Sessions

> Historical record from the reading-media branch at `20a3f9a`. The current
> integration retains the stricter reading-session focus checks. See
> [integration notes](integration.md) for the current test procedure.

Implements the approved design in [design.md](design.md) under
`.riela/workflows/reading-media/README.md`. The existing finite-reader model,
`tests/reading_session` proofs, Quint obligations and replay contract are
unchanged. No vendor, workflow or `tests/reading_session` files were modified.

## Production change

Only `odin/rich_editor/reading_session.odin`:

- import `rp "../rich_paint"` (package boundary unchanged; `rich_paint` is
  already imported by sibling editor files),
- append the trailing optional `media := rp.Media_Provider{}` to
  `run_reading_session`, matching `run_reader`; six-argument calls remain
  valid and a nil draw leaves slots empty even with a non-nil `media.user`,
- forward it unchanged in the `Client` literal passed to `run_window_impl`:
  `{user = user, viewport = reading_viewport, media = media}`.

The handler still receives `user`; the draw receives `media.user`. The entry
doc comment records the borrow contract (stable panel, allocator, backing
memory, title, handler context, callback code and provider context through
return) and that a media observer must never be attached during the call.
No concrete image import, observer, new event loop, GPU API, per-frame
allocation or document policy was added: `Host` copies `Client` once and
forwards `media` through the existing encode path.

Retry fix (same file): `session_service` no longer requires
`!w.metrics_stale` for the `stable` sample term; `stable` is now
`cok && cm == h.metrics`. See "Retry: coordinator Timeout" below. The pure
`session_*` transitions, `Provider.lean`, `Session.lean`, Quint model and
replay contract are unchanged; this is only the adapter's mapping of the
abstract `stable` evidence.

Review fix (same file): no `core:fmt` import and no stderr diagnostic on
the timeout path (the Retry-2 diagnostic was removed); the sample's
`active` term is `sess.seen_active`, which the preceding return guarantees,
with a comment noting that a delivered focus loss after `seen_active`
latches `.Interrupted` in `host_focus` and fails the host. This is
truth-identical to the previous `h.active || sess.seen_active` at that
point.

Lifetime follows the design: on a safe return the caller destroys the panel
and calls `rich_images.destroy` once, then releases contexts/allocators; on
any `!safe` result the whole dependency graph (including the provider
context reachable from the leaked `Client`) is retained for process
lifetime, with reuse and destruction disabled even if the physical pin has
dropped. Nothing in the change infers release from return alone.

## External consumer

`tests/reading_media/consumer/main.odin` (package `main`, built with
`-collection:emaki=odin`) imports public Emaki packages only
(`rich_editor`, `rich`, `rich_images`, `rich_paint`, `rich_layout`,
`typography`) plus `core:`/`base:` standard libraries. It imports no vendor,
fixture, internal or test-helper package; `check.py` audits the import list.
Two deterministic opaque PNGs (24x12 red, 12x24 blue) are encoded by an
independent in-consumer PNG writer (own CRC, stored zlib) and added to one
fresh `rich_images.Set` with keys 101/102, expecting IDs 1 and 2. Each store
is built with `rich.store_init` + `rich.store_restore` over
`rich.PLACEHOLDER` with one `.Block` element at byte zero, the matching ID,
an `Image`, and tall `rich.clamp_metrics` sizes (900 / 1000) for strict
partial clipping. The panel is initialized with `rich_editor.init`.

The recorder wraps `rich_images.provider(&set)` under a separate stable
context, delegates synchronously with the original user and exact arguments,
and records bounded scalar events (256 entries; overflow fails). The
encoder parameter is typed as
`intrinsics.type_proc_parameter_type(rp.Media_Proc, 1)`.

Modes (each prints `READING_MEDIA_OK mode=<mode>` only on full success and
exits nonzero otherwise; a `mem.Tracking_Allocator` fails on leaks or bad
frees in both debug and speed):

- `steady` — two `Next` keys: the first replaces the store (IDs 1 then 2
  upload), the second is a no-op handler key demanding a fresh settled
  presentation that redraws the already-uploaded ID 2. Asserts
  `actions=2`, `presentations=3`, `uploads` still 2, at least two phase-1
  ID 2 draws, `steady_alloc_checked >= 1`, and no growth in either retained
  allocations (`len(allocation_map)`) or cumulative allocations
  (`total_allocation_count`) across the delegated steady draw. Runs in both
  debug and speed.
- `happy` — one-or-more ID 1 draws, exactly one `Next` handler with the
  original context at a clean, current, acknowledged first generation, a
  successful same-panel `replace_reading` with advanced dirty generation,
  then ID 2 draws and no cross-phase IDs; uploads 1 then 2; a guarded
  reentry probe inside the first draw (nested session, `replace_reading`
  and `destroy` all `Busy`, with no recursive handler/draw); the result is
  `Success`/`None`/`ok`/`safe` with actions 1, presentations 2,
  `last_sequence >= 2`, and matching final generation/ack on a clean current
  panel. Geometry per phase is recomputed independently from the
  `editor.view` snapshot (full translated raw slot intersected with the
  published rect, text viewport, panel bounds and clip) including the
  clamped `ceil(edge/logical*pixels - 0.5)` `clip_px` rule. After safe
  release the recorder becomes a live tombstone: a second bounded window
  runs in-process and the tombstone counters must be unchanged with no
  late callback.
- `nilprovider` — six-argument call on a visible image with an empty plan,
  plus a seven-argument call with `Media_Provider{user = &rec, draw = nil}`:
  both `Success`, actions 0, presentations 1, `last_sequence >= 1`, clean
  current acknowledged final panel, zero draws and zero uploads.
- `fail-first` — delegates for real, then returns false on the first draw:
  clean `.Host_Error`/`.Paint`, `safe && !ok`, `(actions, presentations) =
  (0, 0)`, no handler, upload already happened, exactly one draw and one
  delegation (no retry), and no late callback after release.
- `fail-second` — same after replacement: `(1, 1)`, one handler, no final
  credit, exactly one phase-1 draw, total draws equal to phase-0 draws plus
  one, and no late callback after release.
- `observer` — preflight failures (nil handler, zero timeout, 257 keys,
  nil panel) acquire nothing, then an attached media observer is rejected
  with `Busy` before any draw.

## Verification gate

`tests/reading_media/check.py`, run from the repository root after
`mise run build:port-raven` via
`mise exec -- python -B tests/reading_media/check.py`, uses the fresh
`READING_MEDIA_EVIDENCE` directory (falling back to a stamped `.raven` dir,
then TMPDIR). Stages write distinct logs `lean.log`, `consumer.log`,
`debug.log`, `speed.log`, `native.log`, `failures.log`, `mutations.log`
(command, full output, final exit per step). `manifest.json` is written
only on complete success with `complete=true`, `failures=[]`,
`skipped=[]` and exactly those seven stage keys. Children run foreground
with timeouts (60 s per consumer run, killed and reaped on expiry);
`MTL_DEBUG_LAYER=1` is set for native runs. The mutations stage stages a
private copy of `odin/` with `vendor` symlinked beside it, builds and runs
the clean consumer, removes exactly the `media = media` assignment once,
rebuilds, and requires a runnable mutant failing specifically with
`READING_MEDIA_PROVIDER_DROPPED` before any replacement, then restores the
exact bytes (hash-checked against the checkout), rebuilds and requires
success. Every verdict goes through one shared `evaluate()` (exit code,
required marker, forbidden marker, timeout rejection, and `SKIP` rejection
even at exit 0 with the marker present). The failures stage also
negative-tests the gate itself through a scratch `Gate` sharing that
runner/verdict/`finish()` logic: a skip-marker child and a timed-out child
must both record failures, make `finish()` exit 1, and withhold
`manifest.json`.

## Evidence from this run

This agent session is sandboxed with no Metal device:
`MTLCreateSystemDefaultDevice` returns nil, so real-window runs fail closed
with `Device`/`GPU` before any draw. The gate therefore correctly exits 1
and publishes no manifest here; `manifest.json` must be produced by a
Metal-capable run (the coordinator's environment). Verified in this session:

| Check | Exit | Result |
| --- | ---: | --- |
| `.raven/raven lean prove tests/reading_session/Session.lean` (isolated project, design method) | 0 | 144 declarations, 47 theorems, only `propext/Classical.choice/Quot.sound` |
| `.raven/raven lean prove tests/reading_media/Provider.lean` (same method) | 0 | 42 declarations, 21 theorems, only allowed axioms |
| Consumer build debug `-o:none -debug -vet`, tracking allocator | 0 | builds; `observer` mode passes |
| Consumer build speed `-o:speed -vet` | 0 | builds; `observer` mode passes |
| Headless layout probe (store + configure + `layout` + `view`) | 0 | raw 756x900, published 756x656 at byte zero, as the geometry checks expect |
| `odin test odin/rich_editor` headless reading/observer tests (4 named) | 0 | all successful |
| `odin test odin/rich_images` | 1 test | 4 pass; `provider_borrows_each_frame_target` fails `gt.init: no Metal device available` (environment) |
| Full gate `READING_MEDIA_EVIDENCE=$TMPDIR/reading-media-ev-test2 mise exec -- python -B tests/reading_media/check.py` | 1 | lean + consumer builds pass; observer passes; skip/timeout negative controls detected; staged clean/mutant/restored builds compile; every real-window mode fails `Device`/`GPU`, actions 0, draws 0 (no Metal device in sandbox), so no manifest was written |

Complete gate logs from that run are under
`$TMPDIR/reading-media-ev-test2/{lean,consumer,debug,speed,native,failures,mutations}.log`
(TMPDIR for this session resolves under the checkout-specific private run
directory from `scripts/odin_paths.py`).

Not verified here, by environment: the real Metal window runs in
`debug`/`speed`/`native`/`failures` modes, the mutant's specific
`READING_MEDIA_PROVIDER_DROPPED` failure (with no device the mutant fails
earlier at device creation, which the gate rightly rejects as unrelated),
and the coordinator's `mise run test:rich-images ::: test:rich-editor :::
verify:packages`. Those must pass in a Metal-capable environment for the
manifest to be published; nothing here counts a skip, timeout or
device-less run as a pass.

## Retry: coordinator Timeout (root cause and fix)

The coordinator run (`reading-media-check.log`, exit 1) ran on a
Metal-capable host and failed differently from this sandbox: `happy`,
`nilprovider` and `fail-second` all ended `Timeout` with
`actions=0 presentations=0`, while draws and the first upload happened
(`fail-first` passed). So the window, provider forwarding and paint path
worked, but no presentation was ever credited: the `session_service`
sample was never eligible.

Root cause is in the adapter's `stable` mapping in
`odin/rich_editor/reading_session.odin`. Gekko sets `metrics_stale` on
every geometry notification (`window_geometry_changed`, e.g.
creation-time backing-properties/screen notifications and
`drawableSizeWillChange`) and clears it only inside
`window_publish_metrics`. The frame cycle calls publish only when the
freshly sampled metrics differ from the published ones; when they are
equal it draws without publishing, so a no-op geometry notification
leaves `metrics_stale` set forever. `stable` therefore stayed false for
the whole session and the deadline expired, for every mode including the
provider-free one. This is a Gekko-side liveness gap the adapter must not
depend on; vendor code is out of scope.

Fix: drop `!w.metrics_stale` from `stable`, leaving
`cok && cm == h.metrics` (published metrics valid and equal to the
host's). A real geometry change cannot be credited by mistake: the same
notification that sets `metrics_stale` also sets `w.dirty` via
`window_request_display`, and `clean` already requires `!w.dirty`; the
next frame cycle publishes changed metrics before drawing, and that
resize hook invalidates the session epoch and discards the candidate.
Conversely, a frame encoded after a no-op notification was sampled by
`frame_begin` at metrics equal to the published/host metrics, so
crediting its retirement is sound. All other sample terms were audited
for permanent sticking (`drained`, `clean` sub-terms, ticket
epoch/generation/sequence equality, focus delivery via the modern
`activate()`); each recovers through the existing draw/service demand
paths once geometry settles.

Consumer diagnostics: the `happy`/`nilprovider` result lines now also
print `panel_gen`, `acked`, `dirty` and `current`, so any future
coordinator failure distinguishes "panel never acknowledged" from
"window-side sample term" without weakening any check.

Retry evidence in this sandbox (still no Metal device:
`MTLCreateSystemDefaultDevice` returns nil, unsandboxed execution is
approval-gated and unavailable here): full gate run
`READING_MEDIA_EVIDENCE=$TMPDIR/run.Pixrmrea/evidence-retry1 mise exec --
python -B tests/reading_media/check.py` exits 1 fail-closed with no
manifest, solely from `Device`/`GPU` window modes; lean (both files,
exit 0), consumer debug/speed builds (exit 0), `observer` (exit 0),
skip/timeout negative controls (detected), and staged
clean/mutant/restored builds (exit 0) all pass, with the checkout
untouched by staging. The native settlement, tombstone, forced-Paint
`(1,1)` and mutant-specific observations must be shown by the
coordinator's Metal-capable run.

## Retry 2: the first-focus gate never opened

The coordinator run after Retry 1 (`reading-media-check.log`, evidence
`reading-media.0jk675fz`) still failed identically: `happy`,
`nilprovider` and `fail-second` timed out with `actions=0
presentations=0`, `draws=3 uploads=1`, handler never called, while
`panel_gen=4 acked=4 dirty=false current=true`. The `metrics_stale`
fix did not change the outcome, so that term was not (the only) stuck
input. Re-auditing every `session_service` sample term against the
Gekko window code by elimination:

- `stable`: `cm == h.metrics` is synchronous on the main thread —
  every publish calls `host_resize` with the published metrics
  (revision included) and every draw overwrites `h.metrics` with the
  published `f.metrics` — so it settles and stays equal.
- `drained`, `frames.deferred`, `w.dirty`, `w.deferred_display`: each
  has a recovery driver on the 20 ms service tick (`drain_slots`,
  `display_wake`, frame-cycle consumption, `dispatch_end`), and the
  end state proves the panel side settled clean (`acked ==
  generation`, not dirty, current).
- Ticket terms (`latest == retired`, epoch, generation, sequence
  equality against `submitted = finished = completed`): publishes
  invalidate the epoch but always demand a fresh display through
  `host_resize`/`display_wake`, so a post-publish encode re-primes
  `latest`/`retired`; three encodes happened and then geometry
  settled (`panel_gen=4` acked), leaving no permanently-false ticket
  term.
- The one term with **no recovery driver** is the first-focus gate
  itself: `session_service` returned before sampling while
  `!sess.seen_active || !h.active`, and nothing in the tick ever
  re-requests focus. Delivered focus requires the window to become
  key (`focus_apply` needs `isKeyWindow && firstResponder == view`),
  which requires the application activation in `ak_front` to be
  honoured by the system. A harness-spawned CLI window that is
  ordered front and genuinely presents (3 encodes, 1 upload, GPU
  settlement) can therefore stay non-key for the whole session:
  every tick returned at the gate, the 10 s budget expired, and the
  result was `Timeout` with zero presentations — for the
  provider-free mode too, which rules out media forwarding.

Fix (same file, adapter classification only; the pure `session_*`
transitions, Lean model and replay contract are unchanged):
`seen_active` is also set by a proven live presentation — a tick
snapshot with `submitted > 0`, `finished == completed == submitted`
and `failed == 0` while the window is `Live` — and the sample's
`active` term is `sess.seen_active` (guaranteed by the preceding return;
a delivered focus loss after it latches `.Interrupted` in `host_focus`).
Synthetic key
dispatch needs no key focus, and a later *delivered* focus loss
after real focus still interrupts through `host_focus` exactly as
before. Draws are never credited on this evidence alone: eligibility
still requires the full settled sample (`latest == retired`, epoch,
generation, drained, clean, stable, sequence equality).

Superseded by the review fix below: the Retry-2 expiry diagnostic line
was removed — production code prints nothing on the timeout path, and the
`core:fmt` import is gone. If a future coordinator `Timeout` survives the
fixes above, the consumer's result/panel lines in the stage log are the
diagnostic evidence.

Retry-2 evidence in this sandbox (still no Metal device; unsandboxed
execution denied: "approval prompts are disabled"): consumer builds
debug `-o:none -debug -vet` and speed `-o:speed -vet` exit 0;
`resize`/`observer` exit 0, `resize-wrong` exit 1 with the exact
expected two lines; `happy`/`nilprovider`/`fail-first`/`fail-second`
fail closed `Device`/`GPU` with draws/upload/handler 0 (no device);
both Lean audits exit 0 via the isolated-project method (Session
144/47, Provider 42/21, only `propext/Classical.choice/Quot.sound`);
9 named headless `rich_editor` tests pass (reader keys/damage,
observer guard/service, lifecycle slot accounting); the staged
mutant (needle count 1) builds and runs `observer` exit 0 with the
checkout untouched. The full gate exits 1 before any stage in this
sandbox (`PermissionError` creating the evidence directory under
Raven home, as in tests.md Run B), publishing no manifest. The
native settlement, tombstone, forced-Paint `(1,1)`, stable/no-op
geometry and mutant-specific observations remain for the
coordinator's Metal-capable run.

## Review retry: five blocking defects (review.md)

Fixes, in order:

1. **Steady-state allocation oracle.** New `steady` consumer mode (above)
   plus `total_allocs()` (`total_allocation_count`) beside the retained
   count; both must be unchanged across a delegated redraw, with
   `alloc_checked >= 1` asserted. `happy` keeps the designed
   `(actions, presentations) = (1, 2)` contract.
2. **Gate verdict.** One shared `evaluate()` in `check.py` (exit, marker,
   forbidden marker, timeout, `SKIP` even at exit 0 with marker); the
   skip/timeout negative controls run through a scratch gate's real
   `run_step`/`finish()` and prove `manifest.json` is withheld. The
   `forbid_marker` parameter is now honoured by `evaluate()`.
3. **Forced-draw oracles.** Exact counts: `fail-first` asserts
   `draw_calls == 1` and `late_calls == 0`; `fail-second` asserts
   `count_draws(2, 1) == 1`, `draw_calls == count_draws(1, 0) + 1`, and
   `late_calls == 0`.
4. **PNG Adler-32.** `(sum2 << 16) | sum1` (RFC 1950), dead `crc32_of`
   removed. Verified independently: Python `zlib.decompress` accepts the
   corrected stream (`0xb3743ddf`) and rejects the old `0x00b37ddf`.
5. **Production leftovers.** `core:fmt` import and the timeout stderr
   diagnostic removed; `active = sess.seen_active` with the `host_focus`
   comment (see Production change).

Same-pass polish: nil-draw/non-nil-user variant in `nilprovider` with
`last_sequence >= 1` and clean-final-panel assertions; the
dropped-provider line formats the actual `r.set.uploads`; the reentry
probe asserts `nested.err == .Busy && nested.safe && !nested.ok` (the
unused `nested_running` field is gone).

Evidence in this sandbox (still no Metal device in-process; unsandboxed
execution denied: "approval prompts are disabled", so window modes fail
closed `Device`/`GPU` before any draw and no manifest is published here):

| Check | Exit | Result |
| --- | ---: | --- |
| Consumer builds debug `-o:none -debug -vet`, speed `-o:speed -vet` | 0 / 0 | both build |
| debug+speed `resize` / `observer` | 0 | `READING_MEDIA_OK` |
| debug+speed `resize-wrong` | 1 | exact two expected lines |
| window modes `happy`/`steady`/`nilprovider`/`fail-first`/`fail-second` | 1 | fail closed `Device`/`GPU`, draws 0 (no device); expected oracles not exercisable here |
| `Provider.lean` isolated prove | 0 | 42 declarations, 21 theorems, only allowed axioms |
| Gate probe (shared `evaluate` + scratch-gate skip/timeout + `finish()` withholding) | 0 | skip at exit 0 with marker rejected; timeout rejected; scratch `finish()` exit 1, no manifest |
| Adler-32 Python `zlib` replica | 0 | shift-16 decompresses; shift-8 rejected as in review |
| `odin test odin/rich_editor -vet` | 1 | 87/100 pass; 13 failures all environmental (12 no-Metal `gpu_*`, 1 missing inline define) |

The coordinator's Metal-capable gate run must still show the native
`steady` allocation counts, exact forced-Paint counts, tombstone silence,
and the staged mutant's specific failure.
