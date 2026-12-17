# Independent tests: Embedded images in finite Darwin reading sessions

> Historical record from the reading-media branch at `20a3f9a`. The current
> integration retains the stricter reading-session focus checks. See
> [integration notes](integration.md) for the current test procedure.

Independent test pass over the review-fix implementation in
[implementation.md](implementation.md) (five defects in [review.md](review.md)
fixed, plus polish), per
[.riela/workflows/reading-media/README.md](../../.riela/workflows/reading-media/README.md)
and [design.md](design.md). Production and test code were not changed by
this pass: `reading_session.odin` sha256
`e05378649b79a06dd46b196d73cc2231f3e9ebe38e855266fcb7ea471f9c62ea`,
`check.py` `a1ccdade745206b197016ac7c887bddb36409112a25424343c4c77bf048a54ea`,
consumer `e1a84143ef5a7a1641d63741635dbccb87852682aa30a926bf45928939f76f66`
— identical before and after every run below. No test defect was found,
so nothing was weakened, added or removed in `check.py` or the consumer.

Scratch and logs for this pass live under `$TMPDIR/rm-odot/`
(binaries in `bin/`, logs in `logs/`).

## Headline result

The full gate **fails closed in this sandbox before any stage** and no
`manifest.json` was published:

```
mise exec -- python -B tests/reading_media/check.py
```

Final exit **1**, complete log `$TMPDIR/rm-odot/logs/gate-sandboxed.log`
(`PermissionError` at `check.py:74`, `tempfile.mkdtemp` under Raven home
`$(.raven/raven home)/`; the
sandbox denies writes there). An unsandboxed retry was denied:
"unsandboxed execution requires human approval, but approval prompts
are disabled". This sandbox also has no Metal device in-process
(`MTLCreateSystemDefaultDevice` returns nil): every real-window mode
fails closed `Device`/`GPU` with draws/uploads 0 (below), even though
the `Metal API Validation Enabled` banner prints. This is the same
environment limit as the previous passes, not a product failure and
not a pass. The coordinator's Metal-capable, unsandboxed gate run
remains required — see the last section.

## Review fixes: audited in the current tree

All five blocking fixes and the polish items from [review.md](review.md)
are present as claimed (verified by inspection of the three files):

1. **Steady-state allocation.** `steady` mode: second `Next` is a no-op
   handler key (`main.odin:246` returns early) that still demands a
   fresh settled presentation, redrawing uploaded ID 2. The demand is
   real: `session_service` calls `display_wake(..., true)` after every
   successful key even when generation is unchanged, with the comment
   "a no-op key still needs its own settled presentation"
   ([reading_session.odin:552](odin/rich_editor/reading_session.odin:552)),
   so `presentations == 3` / `count_draws(2, 1) >= 2` are grounded, not
   hopeful. The check is non-vacuous by construction: `seen2` is set
   only after a delegated ID-2 draw, so the redraw is a steady sample;
   `alloc_checked >= 1` is asserted and both retained
   (`allocation_map`) and cumulative (`total_allocation_count`)
   allocations must be unchanged across `orig.draw`. Wired into the
   debug and speed stages. Not exercisable here (no device): the
   native counts themselves are a coordinator obligation.
2. **Gate verdict.** One shared `evaluate()` (exit, required marker,
   forbidden marker, timeout rejection, `SKIP` rejection even at exit 0
   with the marker present) backs real stages and the negative
   controls; `forbid_marker` is now honoured. The skip/timeout controls
   run through a scratch gate's real `run_step`/`finish()` and prove
   `manifest.json` withholding; neither uses `expect="detect"` (that
   remains only for the exact `resize-wrong` and mutant detections,
   which assert exact output). Probed independently below.
3. **Forced-draw oracles.** Exact: `fail-first` asserts
   `draw_calls == 1`, `delegate_calls == 1`, `late_calls == 0`;
   `fail-second` asserts `count_draws(2, 1) == 1`,
   `draw_calls == count_draws(1, 0) + 1`, `late_calls == 0`.
4. **Adler-32.** `(sum2 << 16) | sum1` at `main.odin:88`; dead
   `crc32_of` gone (chunk CRCs are computed inline). Independently
   re-probed: a Python replica of the stored-zlib stream for both
   images decompresses under `zlib` with the corrected checksum
   (red `0xb3743ddf`, blue `0xe8e53ddf`) and the old shift-8 form is
   rejected (`incorrect data check`) — `$TMPDIR/rm-odot/logs/adler-probe.log`.
5. **Production leftovers.** No `core:fmt` import and no stderr print
   in [reading_session.odin](odin/rich_editor/reading_session.odin);
   `active = sess.seen_active` with the `host_focus` comment at line
   520 (truth-identical there: the preceding return guarantees
   `seen_active`). The retry-1 `stable` (`cok && cm == h.metrics`, no
   `metrics_stale`) and retry-2 presentation-backed `seen_active`
   fixes are retained; pure `session_*` transitions unchanged.

Polish: nil-draw/non-nil-`media.user` variant in `nilprovider` with
`last_sequence >= 1` and clean-final-panel assertions; dropped-provider
line formats the actual `r.set.uploads`; reentry probe asserts
`nested_err == .Busy && nested_safe && !nested_ok`; `nested_running`
gone. Consumer imports audited: only `base:intrinsics`, `core:{fmt,math,mem,os}`
and public `emaki:{rich_editor,rich,rich_images,rich_paint,rich_layout,typography}`;
encoder type via `type_proc_parameter_type(rp.Media_Proc, 1)`.

## Direct verification (this sandbox)

| Check | Exit | Result |
| --- | ---: | --- |
| Consumer build debug `-o:none -debug -vet` | 0 | builds |
| Consumer build speed `-o:speed -vet` | 0 | builds |
| debug+speed `resize` | 0 / 0 | `READING_MEDIA_OK mode=resize` |
| debug+speed `resize-wrong` | 1 / 1 | exactly the two lines `check.py` expects (slot 564 vs exp 756, `failures=1`) |
| debug+speed `observer` | 0 / 0 | `Busy`/`Busy`, draws 0 (preflight + attached-observer rejection) |
| debug `happy` | 1 | `Device`/`GPU`, 27 failures all downstream of no device; draws/uploads/handler 0 |
| debug `steady` | 1 | `Device`/`GPU` before any draw (15 failures); steady counts not exercisable here |
| debug `nilprovider` | 1 | `Device`/`GPU` on both variants (six-arg and nil-draw/non-nil-user), 10 failures |
| debug `fail-first` / `fail-second` | 1 / 1 | `Device`/`GPU` before any draw; exact Paint oracles not exercisable here |
| Gate probes (`evaluate` unit cases + scratch-gate skip/timeout) | 0 | skip@exit0+marker, timeout, missing/forbidden marker, wrong exit all rejected; scratch `finish()` exit 1, 4 failures, `manifest.json` withheld (`gate-probe.log`) |
| `check.py` compile under `mise exec -- python -B` | 0 | `compile ok` |
| Lean `Session.lean` (isolated proj, gate method) | 0 | 144 declarations, 47 theorems, only `propext/Classical.choice/Quot.sound` |
| Lean `Provider.lean` (same) | 0 | 42 declarations, 21 theorems, only allowed axioms |
| `odin test odin/rich_editor -vet` (full package) | 1 | 100 tests, 87 pass; 12 failures are `gpu_*` "no Metal device available", 1 is `windowless_adapter_scenarios` needing `-define:ODIN_TEST_INLINE=true` |
| Named headless subset (`reader_keys_and_damage`, `reader_contents_keys`, `media_observer_is_guarded_and_tracks_layout`, `media_service_coalesces_damage_and_stops_at_idle`) | 0 | 4/4 pass (same run as above) |
| `windowless_adapter_scenarios` with `ODIN_TEST_INLINE=true` | 0 | passes (so 88/100 modulo the 12 no-Metal `gpu_*` tests) |
| Staged mutant (copy of `odin/`, vendor symlinked, needle removed once) | build 0 | needle count 1; mutant build 0, `observer` passes; `happy` fails `Device`/`GPU` with `READING_MEDIA_PROVIDER_DROPPED` count 0 — specific detection not demonstrable without a device |
| Mutant restore | — | staged file restored byte-exactly (sha256 equals checkout hash above); restored build 0, `observer` passes; checkout untouched |

Not run here, by environment: the full gate, every real-window mode
(settlement, steady redraw/allocation counts, tombstone silence,
forced-`Paint` `(0,0)`/`(1,1)`, mutant-specific failure), and the
coordinator's `mise run test:rich-images`, `test:rich-editor`,
`verify:packages`. Those remain coordinator obligations; nothing here
counts a skip, timeout or device-less run as a pass.

## What the coordinator must still show

On a Metal-capable, unsandboxed host:
`mise exec -- python -B tests/reading_media/check.py` with fresh
Raven-home `READING_MEDIA_EVIDENCE` must exit 0 and publish
`manifest.json` (`complete=true`, `failures=[]`, `skipped=[]`, exactly
the seven stage keys), including `resize` green in debug/speed,
`resize-wrong` exact detection, happy draws ids 1 then 2 with uploads
1 then 2, per-draw and settled-geometry checks, settlement counters
(`Success`, `None`, ok/safe, actions 1, presentations 2), the new
`steady` counts (actions 2, presentations 3, uploads still 2,
`steady_alloc_checked >= 1`, no retained or transient allocation
growth), nil-provider success on both variants, both forced `Paint`
failures at exact counts `(0,0)` and `(1,1)` with no late callback,
guarded reentry, tombstone silence across a second window, and the
staged mutant failing specifically with
`READING_MEDIA_PROVIDER_DROPPED` — plus `test:rich-images`,
`test:rich-editor` and `verify:packages`.
