# Implementation status

This turn addresses the seven blocking findings in
`odin/vim_status/review.md` (verify log `.raven/vim-status-check.log`,
evidence `.raven/vim-status.x9qs34ml/`). Production and model/replay work
is done here; the integrated evidence driver (`check.py` publication) and
the remaining independent host-level controls are handed to the test node
with an exact list at the bottom.

## Finding 1 — f32 seam in `status_bar_hit` (fixed, production)

`odin/mac/geometry.odin`: `status_bar_hit` still tests window membership
in f64 (`0 <= x < logical.x`, `0 <= y < logical.y`, so tiny negatives that
narrow to -0.0 stay outside), but seam membership is now
`f32(y) >= f32(layout.editor.height)` — the same narrowed value
`host_pointer`/`host_scroll` dispatch into the editor. A point below the
seam in f64 that rounds up to it in f32 is now excluded from the editor.
`odin/mac/status_geometry_test.odin` had the inverted assertion; it now
asserts the f32-equal point is in the bar and a point whose narrowed value
stays below the seam is not.

## Finding 2 — tracked geometry in `refresh_geometry` (fixed, production)

`odin/mac/geometry.odin`: the committed-geometry short-circuit now also
requires `h.geometry_valid`, `h.geometry_present == layout.present`, and
`window.metrics_same(h.geometry_metrics, h.metrics)`. The previously dead
`geometry_metrics`/`geometry_present` writes are now read on every call;
a change hidden by f32 narrowing or the scale tolerance in
`geometry_fresh` forces re-preparation. A never-populated host cache
(zero metrics) re-prepares once and then tracks.

## Finding 3 — `--smoke-vim` rendered-behavior oracle (fixed)

- `Frame_Meta` (`odin/mac/host.odin`) gained `status_present` and
  `status: vs.Emit_Stats`; `register_frame` (`odin/mac/frames.odin`) takes
  the hook's `ctx.stats` and records it by value at encode time, so every
  completed frame carries the runs it actually drew.
- `vim_check_frame` (`odin/mac/vim_smoke.odin`) asserts, per completed
  frame where a step expects it: emission present, `draws == count`,
  badge vs unboxed-prompt mode, seam equal to the current layout seam,
  every run scissor inside the bar, a badge run in badge mode, no pending
  run where expected, and the expected emitted run bytes (message,
  pending keys, prompt text) substring-matched over the recorded runs.
- New smoke transitions at equal revision (asserted in-engine): `2`
  (pending `"2"`), `g` (pending `"2g"`), `g` (completes, pending cleared,
  no pending run in the frame), `/zzzz` (unboxed search prompt in the
  frame), Enter (snapshot message `Pattern not found: zzzz` staged, and
  that exact message in the frame's message run). Existing steps also
  gained status expectations (INSERT/NORMAL/OP-PENDING badges, `:w`
  prompt frame), and the final step asserts the last completed frame's
  recorded badge emission before the cache-stats check.

## Finding 4 — real standalone GPU consumer (fixed)

`odin/vim_status/consumer/consumer_test.odin` gained
`presenter_gpu_lifecycle`: through the public Gekko gputest fixture it
exercises `init` (including double-init `Busy`), `prepare_bar`, `emit`,
`register`, `cancel`, `retire`, and `destroy` on a borrowed renderer, with
a custom theme, live `editor.Engine` snapshots (pending `2g`, then a
failed-search message), phase-error checks around every transition
(double register/retire, cancel-after-register, stale cancelled ticket),
destroy/re-init with a pre-destroy ticket asserted stale, and native
command/encoder/texture balance at the end. No skip path: a missing Metal
device fails `gputest.init` explicitly.

## Finding 5 — pixel/host coverage (mostly fixed; remainder listed below)

`odin/mac/vim_status_pixels_test.odin` grew from 2 tests to 8, all through
the production `prepare_bar -> emit -> register -> retire` path:

- Prompt/custom/baseline: `:wq`, `/foo`, `?foo` unboxed (no badge run, no
  badge-color fill anywhere in the bar), custom theme background/border
  colors at exact pixels, no bleed above the seam, no ink past the body
  scissor, overlong prompt bounded/truncated with tail ink, and an
  absent-bar baseline render (clear color in the would-be bar rows;
  `present=false` split seam/bar asserted) compared against the present
  bar.
- Scales: 1x, 1.5x fractional, tiny 1x, and anisotropic {800,200} /
  {400,400} pixel targets, each with border/bottom/clear/badge-fill/ink
  and seam oracles.
- Unchanged-frame zero churn: after the first frame, 100 unchanged
  emissions across rotating slots assert unchanged `rasterizations`,
  `line_builds`, `uploads`, and `allocations`, with hits increasing and
  leases/readers returning to zero after every frame.
- Bounded-cache stress: 1000 distinct pending-key edits across two scales
  and a theme change assert `live_textures <= 16`,
  `texel_bytes <= 32 MiB`, no leaked leases/readers, and that evictions
  and uploads actually occurred.
- Too_Large fallbacks at 8x: an oversized badge label atomically replaces
  with `?` (`replaced` run, bytes `"?"`); an oversized prompt body shrinks
  by suffix halving (`truncated`, shorter than the input).
- Cold duplicate sharing: equal-color message/pending runs with identical
  text share one page (exactly 2 uploads for badge + shared), and a
  pre-destroy ticket is stale after re-init.

## Finding 6 — Quint replay against production (fixed)

`odin/vim_status/replay_test.odin` no longer re-implements the model's
guards. `pin` and `uploadFail` run production `cache_admit` (and therefore
`cache_victim`/`lease_pin`) on a clone whose other pages are
reader-protected with a spare fake bit, forcing the production victim
choice onto the model's named page; the clone commits only when production
admitted exactly that page (`pin`) or invoked the failing callback on it
and released the Preparing lease exactly as `prepare_bar`'s defer does
(`uploadFail`, committing the release's effect on every reduced page).
`publish`/`cancel`/`retire` call the production presenter
`register`/`cancel`/`retire` on the mirrored lease table. The random
100x60 seed-12345 traces exposed (and now cover) the all-pages release
effect of an upload failure. Directed embedded traces and the altered
trace rejection still pass.

## Finding 7 — mutation controls (fixed, unit/vector level)

`odin/vim_status/mutation_check.py` gained five mutants, each killed by a
named production test: `seam-rounding` (differential vectors),
`victim-reader-protection` and `admission-publish-before-callback`
(cache tests), `utf8-suffix-cut` (bounded-text contract), and
`lease-generation-reuse` (lease lifetime). The runner now decodes mutant
output with `errors='replace'` so broken-UTF-8 mutant output cannot crash
the harness. Eleven mutants total, all killed, baseline and restored
suites pass, restored tree hash-identical to production. A GPU/smoke-level
mutant (e.g. breaking bar emission in `frames.odin`) still needs the mac
closure in the copy set; that extension belongs to the test-node harness
work below.

## Local evidence (this sandbox has no Metal device)

- `odin test odin/vim_status` (debug, seed 12345): exit 0, 23 tests pass
  (`.raven/vim-status-test.log`).
- Random replay: 100 Quint traces (seed 12345) generated and replayed
  against production in both directed and random modes: exit 0
  (`.raven/replay-random2.log`, `.raven/quint-traces.log`).
- `mutation_check.py`: exit 0, all 11 mutants killed
  (`.raven/mutation3.log`).
- `odin test odin/vim_status/consumer`: compiles; 24 tests run, the new
  GPU lifecycle test fails only at `gputest.init: Unavailable` in this
  sandbox (`.raven/consumer-test.log`). Needs the verify desktop's Metal.
- `odin test odin/mac`: compiles (51 tests); the inline runner traps at
  the pre-existing Hop fixture (`no Metal renderer`, `.raven/mac-test-tmp2.log`),
  the same environment trap as the untouched tree. `odin build odin/mac
  -vet` exits 0 (`.raven/mac-build-check2.log`).

## Handed to the test node (exact remaining behavior)

1. Run the full `check.py` publication and the verify-node desktop suite
   (debug + speed, native with `MTL_DEBUG_LAYER=1`, editor smokes incl.
   `--smoke-vim` against today's new transitions, and the three native
   smoke regressions) over these frozen inputs.
2. Host-level mac tests not added here (they need the windowless native
   fixture in `odin/mac/hop_native_test.odin` with Vim enabled):
   `host_pointer`/`host_scroll` bar exclusion incl. drag-into-bar
   `cancel_capture` at the f32 seam; `host_caret_hook` IME clipping and
   `host_hit_hook` half-open boundary under Vim; `refresh_geometry` /
   `reveal_after_edit` across the five edit sites incl. the tracked
   metrics/presence mismatch path; `vim_key_down_inner` pre-dispatch
   readiness (suspended/failed vs no-metrics); `host_draw` status
   failure/cancellation/abandonment/teardown incl. toggling Vim off with
   in-flight readers and busy `release_render`; zero-size
   suspend/resume without a draw; combined editor+bar rendering (gutter,
   selection, caret, scroll, Hop overlay, marked underline) against an
   absent-baseline frame.
3. `metalview.encode` invoking the pass hook on a real encode (today only
   the synthetic `invoke_pass_hook` test exists), and a GPU/smoke-level
   mutation control for bar emission in the mac closure.

## Retry after verify run `.raven/vim-status.f3v_apf4` (native + editor failed)

The verify node's fresh `check.py` run passed lean, vectors, quint,
replay, debug, speed, deps, and mutations; `native` and `editor` failed on
exactly two checks, both fixed here without changing production behavior:

- **Pixel duplicate sharing (`vim_status_pixels_test.odin:482`, uploads 3
  expected 2):** the test used a Message/Pending pair with identical text
  and color, but those roles carry different retry policies (Message is the
  ordinary prefix policy, Pending the suffix policy), so the cache key
  correctly refuses to share. The test now uses the design's own sharing
  example (§Presenter, "a prompt prefix and identical message at equal
  foreground share the ordinary prefix policy"): an Ex prompt whose Prefix
  run ":" and Message run ":" share text, color, scale, and policy. Exactly
  two uploads are expected (the shared page plus the prompt Body), plus a
  pass-2 cache hit.
- **`--smoke-vim` Prompt_Open_W ("no emitted status run carries the
  expected text"):** an unboxed prompt is emitted as separate Prefix and
  Body runs (":" then "w"), so no single run contains ":w".
  `vim_check_frame` now also searches the concatenation of the emitted
  Prefix+Body runs in order, which covers both ":w" and the later "/zzzz"
  search-prompt expectation. Single-run expectations (badge labels,
  pending keys, the failed-search message) are unchanged.

The later smoke steps past Prompt_Open_W (2g pending, /zzzz prompt,
failed-search message at equal revision) had never executed under the
verify node; their in-engine assertions and exact strings
(`Pattern not found: zzzz`, `save disabled in smoke`,
`unsupported command: :q`) were re-checked against `odin/vim` and
`odin/mac/commands.odin` source.

Local evidence this turn (sandbox has no Metal device; unsandboxed runs
require human approval, which is disabled in this session):

- `odin check odin/mac -vet`: exit 0
  (`.raven/vim-status-mac-check.log`).
- `odin build odin/mac -vet -o:speed -out:.raven/emaki`: exit 0
  (`.raven/vim-status-build.log`; ld duplicate-`-lobjc` warning only).
- `odin test odin/vim_status -vet`: exit 0, 23 tests
  (`.raven/vim-status-unit.log`).
- Focused pixel test and `--smoke-vim` both stop at device creation in
  this sandbox (`gputest.init: Unavailable`,
  `.raven/vim-status-pixel-dup.log`; `no Metal device available`,
  `.raven/vim-status-smoke-vim.log`). They must be run by the verify/test
  node on the desktop.

Superseded handed items: the test-node commits after the section above
added `test_native_vim_status_host_exclusions` (native host exclusions)
and `test_pass_hook_real_encode` (real-encode pass hook) plus the
eight-case pixel inventory enforcement in `check.py`; all ran in the
f3v_apf4 audit (metalview 110/110, mac 51/52 with only the duplicate
test above failing). Remaining for the test/verify node: rerun the full
`check.py` publication (all 10 stages) and the three native smokes over
the fixed inputs, and the GPU/smoke-level mutation control for bar
emission in the mac closure.

## Retry after review `.raven/vim-status.hiyso83w` (4 blocking findings)

Production guards (this turn):

- `overlay_quads` (`odin/mac/frames.odin`) now intersects the marked-text
  underline with `committed_content` and returns 0 on an empty intersection,
  so `host_draw` opens no preserving pass for a mark at/below the seam.
- `host_draw` validates `gm.target_size(target) == layout.pixels` before
  acquiring the status lease; a stale drawable defers with damage retained
  and no presenter uploads.
- `host_resize` (`odin/mac/host.odin`) clears `h.geometry_valid` on the
  suspension prepare path.

Smoke `--smoke-vim` oracles (`odin/mac/vim_smoke.odin`): every status frame
now asserts `visible > 0`; `Start` verifies the initial Normal frame's
badge emission before sending `i`; expected text must appear in the
expected `Run_Role` (Badge for mode labels, Pending for `"2"`/`"2g"` and
the operator-pending `"d"` via a second role expectation, Message for the
failed-search text), and prompt mode requires Prefix+Body runs.

Pixel oracles (`odin/mac/vim_status_pixels_test.odin`): ink is now counted
as pixels nearer the role foreground color than the fill color (the old
red-channel threshold passed vacuously on a red badge background); the
Too_Large prompt test uses distinct `a…TAIL` markers checked from index 0;
the unchanged-frame test holds two overlapping in-flight slots per
iteration; the 1000-edit stress holds a delayed reader in slot 0 across
all edits and asserts cache bounds after every operation; a new
independent ink-mask test rasterizes expected badge text through the
public text API and requires rendered ink to track the independent mask
(ordering across strings, count within a factor of two).

Host integration (`odin/mac/hop_native_test.odin`): new
`test_native_vim_status_lifecycle` covers zero-size suspend/resume via
`host_resize` without a draw (invalid geometry, uncommitted view, clean
resume), the exact f32-seam drag cancelling capture plus a beyond-window
drag not failing the host, toggling Vim off with an in-flight ticket
(cancel still succeeds), `register_frame` block failure cancelling the
status lease, and busy `release_render` teardown pinning presenter+view.

Mutation controls (`odin/vim_status/mutation_check.py`, `check.py` names):
`editor-actual-emission-drop` suppresses `atlas.emit_prepared` draws in
the presenter (killed by the smoke status-emission oracle) and
`editor-equal-revision-damage-drop` drops the equal-revision
`request_damage` in `vim_native.odin` (killed by the smoke deadline);
`editor-status-stats-drop` now expects the emit-assertion fragment the
strengthened smoke emits first. All 14 fragments verified unique in
production by script this turn.

Local evidence this turn (sandbox has no Metal device):

- `odin check odin/mac -vet`: exit 0.
- `odin build odin/mac -vet -o:speed`: exit 0.
- `odin test odin/vim_status -vet`: exit 0, 23 tests.
- `python3 -B odin/vim_status/test_check.py`: 8 tests OK.
- New mac tests compile and fail only at `gputest.init: Unavailable` /
  `no Metal renderer` in this sandbox (`.raven/mac-new-tests` run); they
  must run on the verify desktop.

Handed to the test node (exact remaining behavior):

1. Rerun full `check.py` publication (now 9 pixel tests, 14 mutants) and
   the verify desktop suite incl. `--smoke-vim`, pixel tests, and the new
   lifecycle test under Metal validation.
2. Combined editor+bar pixel test through a real `metalview` encode with
   the pass hook (gutter/selection/caret/scroll/Hop labels/marked
   underline vs absent baseline): the windowless fixture has no drawable
   readback, so this needs the smoke's Frame_Meta evidence plus a
   gputest pass-hook composition, or a windowed test harness.
3. `host_caret_hook` IME clipping and `host_hit_hook` half-open boundary
   host tests under Vim: both need `h.native.view/window` for
   `screen_rect`, which the windowless fixture does not set; add a
   fixture variant with a real native view or extract the clipping
   predicate for direct testing.
4. `reveal_after_edit` across all five edit sites with a committed edit
   and suspended/failed refresh (commands.after_engine_change, settle
   restore, do_paste, host_sync_notify(.Edited), vim_key_down_inner
   d.restored); failed (non-suspended) `vim_key_down_inner` geometry
   preparation; abandonment retirement of a registered status ticket
   (the drain_slots abandonment path exists in production).
5. Edge pixel geometries: 1x1 target, below=0..7 bands, ~25pt heights,
   gutter-only widths, distinct per-role foreground colors (layout band
   math is unit-covered in `odin/vim_status` geometry/layout tests; the
   GPU pixel versions belong with item 1).

## Retry: combined/edge/host tests (findings 1–2 remainder)

- Combined pixels (`test_native_vim_status_combined_pixels`,
  `odin/mac/hop_native_test.odin`): a real `metalview.View` encode on the
  windowless fixture with the production `status_hook` installed through
  `set_pass_hook`, selection extended by pointer, marked text underlined
  through the same preserving-pass call `host_draw` makes, compared
  against the absent-bar baseline (Vim off, full editor, same fixture).
- Edge pixels (`test_vim_status_bar_pixels_edges`): 1x1 (below = 0, no
  text draws), the below = 1/3/5/7 fractional-scale sweep, ~25pt heights
  at 1x/2x, seam/containment oracles per case.
  `test_vim_status_bar_pixels_roles_and_gaps`: distinct per-role
  foreground colors (prompt text red, message green, pending blue,
  badge text yellow), blank background gaps between run cells, and the
  empty-message residue between badge and pending.
- Host hooks: `caret_clip`/`hit_inside_content` extracted in
  `odin/mac/geometry.odin` (behavior identical; the hooks delegate to
  them) and asserted exactly in
  `test_native_vim_status_caret_hit_and_overlay`, which also drives a
  live mark: underline emitted in-pane, empty after suspension
  (uncommitted content), emitted again after resume; hook-level caret/
  hit calls without a native window miss cleanly.
- Reveal + failed key (`test_native_vim_status_reveal_and_failed_key`):
  native insert of 30 lines under suspension lands the edit through
  `host_sync_notify(.Edited)` with scroll untouched, resume reveals,
  failed (non-suspended) refresh leaves scroll unchanged and rejects a
  live Vim key before dispatch. All five edit sites share this helper;
  the `d.restored` site is unreachable under failed refresh because the
  pre-dispatch readiness check already swallows the key.
- Abandonment (`test_native_vim_status_abandonment_retires`): a scratch
  emit + `register_frame` ticket drained at its sequence is retired by
  `drain_slots`, freeing slot, lease and readers with damage retained.
- Pixel inventory in `check.py` now lists 12 named tests.

Local evidence: `odin check odin/mac -vet` clean; the six new tests
compile under `odin test odin/mac -vet` and fail only at Metal device
creation in this sandbox (`no Metal renderer` / `gputest.init:
Unavailable`); `odin test odin/vim_status` 23/23; `test_check.py` 8 OK;
speed build exit 0. The verify desktop must run the new tests (combined
render and pixel edges are GPU-observed there for the first time).
Hop-label pixels in the combined frame remain covered by `smoke:mac-hop`
and the host_draw overlay path rather than this offscreen encode.

## Retry: verify failures in `.raven/vim-status.lcucevgt` (native + mutations)

Fresh verify evidence (`.raven/vim-status-check.log`) showed the new GPU
tests failing on the desktop. Fixes (this turn):

- `vspx_dist2` (`odin/mac/vim_status_pixels_test.odin`) compared BGRA
  readback bytes against straight RGBA channels without swapping R/B, so
  the pure red/blue role colors in `..._roles_and_gaps` measured as
  background (green passed only because R=B=0 is symmetric). Distance now
  swaps R/B, matching `vspx_near`.
- Combined pixel test captured `seam` from the absent-bar layout
  (= full pixel height), so the seam-inside-target assertion failed, the
  present-bar `stats.seam` comparison mismatched, and indexing the border
  row at `seam == pixel_h` trapped out of bounds. The absent split now
  asserts `!present && seam == pixel_h`; `seam` is captured from the
  present layout before rendering.
- `overlay_quads` (`odin/mac/frames.odin`) still returned 1 after a
  zero-size suspension: `metalview` suspension keeps the stale committed
  frame (stamp invalidated, `committed` stays true, content retained), so
  intersection alone is not empty. It now returns 0 when the view is
  suspended or uncommitted. The lifecycle test's `!committed` expectation
  was likewise wrong against metalview semantics; it now asserts
  `suspended && !geometry_fresh` with invalid tracked geometry.
- Edge sweep now covers every `below = 0..7` band (added 80/160/240px
  fractional-height cases) and asserts all eight bands were seen.
- Equal-revision damage is now observable windowlessly: `request_damage`
  increments `h.damage_requests` before the window nil-check, and
  `test_native_vim_status_equal_revision_damage` requires the counter to
  advance across an operator-pending `d` and Escape at an unchanged
  revision. The mutation phase therefore kills
  `editor-equal-revision-damage-drop` with that unit oracle instead of
  the smoke (whose `smoke_acted` requests damage itself and masked the
  mutant; the smoke run passed under the mutant). New `UNIT_MUTANTS`
  phase in `mutation_check.py` (baseline/mutant/restored, `run_mac_test`
  shared with the pixel phase); `test_check.py` mutation-table
  expectation includes `UNIT_MUTANTS` in `check.MUTANT_NAMES` order.
- Smoke mutant fragments corrected to the strengthened smoke's actual
  diagnostics (verified against the `lcucevgt` mutant logs):
  `editor-status-stats-drop` → "the completed frame emitted no visible
  status quads"; `editor-actual-emission-drop` → "encode failed". The
  kill condition is now `rc != 0 and fragment in output` (the baseline
  passes, so a fragment-bearing failure is discriminating).

Local evidence this turn (sandbox has no Metal device; device creation
fails with `Unavailable`/`no Metal renderer` as in prior turns):

- `odin build odin/mac -vet -o:speed`: exit 0.
- `odin test odin/mac -vet` (equal-revision and edge tests): compile
  clean under `-vet`, stop only at Metal fixture creation.
- `odin test odin/vim_status -vet`: 23/23.
- `python3 -B odin/vim_status/test_check.py`: 8 tests OK.

Handed to the verify node: rerun full `check.py` publication (native
pixel/host slices now include `test_native_vim_status_equal_revision_damage`;
mutations stage now 15 named mutants incl. the unit phase) and the desktop
suite. If the equal-revision unit oracle still passes under its mutant on
the desktop (some other damage source inside the key path), the remaining
action is to narrow the counter to the `vim_key_down_inner` call site.

## Retry: verify failure in `.raven/vim-status.mzaoxdjr` (native, 1 test)

Fresh verify evidence (`.raven/vim-status-check.log`) ran every stage:
lean, vectors, quint, replay, debug, speed, deps, mutations (15 mutants
killed, incl. `editor-equal-revision-damage-drop` by the unit oracle and
`editor-actual-emission-drop` by the strengthened smoke), and editor
(`smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop` all pass) are green. The
native stage failed on exactly one assertion:

```
[hop_native_test.odin:1189:test_native_vim_status_reveal_and_failed_key()]
reveal scrolled to the caret after resume
```

Root cause is in the test setup, not production: `reveal_after_edit`
correctly refreshes geometry and calls `engine_scroll_to_caret`, but the
windowless fixture never commits a frame, so the engine viewport height
stays at its 600pt default (`editor.config_default`) instead of the
200pt window's editor-pane height. A 30-line insert (caret bottom
~500-620pt) therefore legitimately reveals nothing against a 600pt
viewport. The fix establishes the same state a committed frame publishes
in production (`editor_scene` adapter_commit ->
`engine_set_viewport_height`): after the first successful
`refresh_geometry`, the test sets the engine viewport height to
`f32(layout.editor.height)` from `host_params`, with a comment recording
why. No production code changed this turn; the suspended/failed refresh
assertions in the same test are unaffected (they capture and compare the
scroll value, and the final reveal-to-caret-at-0 assertion still holds).

Local evidence this turn (sandbox has no Metal device):

- `odin check odin/mac -vet`: exit 0 (`.raven/vim-status-mac-check3.log`).
- `odin test odin/mac -vet` (only `test_native_vim_status_reveal_and_failed_key`):
  compiles clean under `-vet` (an initial `f64`/`f32` argument error was
  caught by this run and fixed with the same cast `geometry.odin` uses),
  then stops at fixture creation in this sandbox
  (`.raven/vim-status-reveal.log`: `no Metal renderer`). The desktop run
  in `mzaoxdjr` reached the assertion itself, so it is the conclusive
  rerun for this fix.
- `odin test odin/vim_status -vet`: 23/23 (`.raven/vim-status-unit3.log`).
- `python3 -B odin/vim_status/test_check.py`: 8 tests OK
  (`.raven/vim-status-testcheck3.log`).
- `odin build odin/mac -vet -o:speed`: exit 0 (`.raven/vim-status-build3.log`).

Handed to the verify/test node (exact remaining behavior):

1. Rerun full `check.py` publication over the frozen inputs. In
   `mzaoxdjr` every stage except native already passed with these inputs
   (native pixel slice 11/11, host slice 6/7 with only the test above
   failing, pass-hook 1/1, metalview 110/110, mutations and editor
   green), so the expected delta is the native host slice going 7/7.
2. Confirm `test_native_vim_status_reveal_and_failed_key` passes on the
   desktop with the viewport-height setup above. If it still does not
   scroll, the remaining suspect is the native `insertText:` path not
   landing the caret after the inserted lines under suspension; probe by
   asserting `engine_scroll_top` after a non-suspended reveal of the same
   insert before changing production `reveal_after_edit`.

## Retry: verify failure in `.raven/vim-status.hetta7z5` (native, reveal test)

The fresh verify run passed the pixel slice (11/11) and the pass-hook
test; the native stage failed on the same single assertion as before:
`test_native_vim_status_reveal_and_failed_key` — "reveal scrolled to the
caret after resume" (`hop_native_test.odin:1197`). The viewport-height
setup from the previous retry was present but insufficient, because the
test's edit never landed at all:

- Root cause: the test suspended the view and then sent a native
  `insertText:` carrying thirty `\n` bytes. The Gekko IME session is a
  single-line model and rejects commit text containing a hard break
  (`ime.insert_text` -> `.Hard_Break`; replicated without Metal through
  `odin/mac/sync` in `.raven/probe/sync_probe.odin`: insert error
  `Hard_Break`, document unchanged, caret still at offset 0). With no
  edit landed, `reveal_after_edit` correctly had nothing to reveal on
  resume. Production paths never commit newlines this way (Enter goes
  through the newline command), so this was a test-setup defect, not a
  production reveal bug; the earlier editor-only probe
  (`.raven/probe/editor_probe.odin`) confirmed `engine_scroll_to_caret`
  itself scrolls correctly once an edit and caret exist.

- Fix (test only, `odin/mac/hop_native_test.odin`): the tall document is
  now loaded whole with `editor.engine_set_doc` (40 lines), the caret is
  placed at the document end, the session is resynced via
  `after_engine_change(h, false)`, Vim Insert is entered, and a single
  native `x` insert under suspension is the edit. The test now asserts
  the insert landed (`len + 1`) while suspended with scroll still 0, and
  the resume-reveal assertion reports scroll/viewport/head/line-count
  values on failure. The suspended/failed-refresh and failed-key parts
  of the test are unchanged. The sync-layer probe of the new sequence
  shows the insert landing at the last line with reveal scrolling from
  0 to 644pt at a 176pt viewport.

Local evidence this turn (sandbox has no Metal device):

- `odin test odin/mac -vet` (only `test_native_vim_status_reveal_and_failed_key`):
  compiles clean under `-vet`, stops only at fixture creation
  (`no Metal renderer`). Desktop rerun required.
- Sync/editor probes (`.raven/probe/sync_probe.odin`,
  `.raven/probe/editor_probe.odin`): new sequence lands and reveals;
  old sequence reproduces `.Hard_Break`.
- `odin test odin/vim_status -vet`: 23/23.
- `python3 -B odin/vim_status/test_check.py`: 8 tests OK.
- `odin build odin/mac -vet -o:speed`: exit 0.

Handed to the verify node: rerun full `check.py` publication. In
`hetta7z5` the pixel slice (11/11), pass-hook test, lean, vectors,
quint, replay, debug, speed, deps, and mutations stages were already
green with these inputs apart from the reveal test; the expected delta
is the native host slice going 7/7 and the manifest publishing. If the
reveal assertion still fails on the desktop, its failure line now
prints scroll, viewport, head, and line count to distinguish a blocked
insert from a viewport or refresh problem.

## Retry: verify failure in `.raven/vim-status.jn3p6knk` (native, reveal test)

The fresh verify run passed the pixel slice (11/11) and the pass-hook
test; the native stage failed on the same reveal test at the earlier
suspended-insert assertion (`hop_native_test.odin:1205`):
`engine_scroll_top` was 645, expected 0. The new tall-document setup
lands the edit, so the remaining defect was setup ordering:

- Entering Insert with `i` is a Vim `move_to(head)` effect
  (`odin/vim/vim.odin` dispatch), and the engine's Move case calls
  `engine_scroll_to_caret` (`odin/editor/editor.odin`): with the caret
  at the end of the tall document the engine scrolls to 645 before the
  test suspends. A no-Metal probe (`.raven/probe/i_scroll_probe.odin`,
  log `.raven/vim-status-probe.log`) shows the sequence directly:
  `engine_set_selection` leaves scroll at 0, `i` consumes and scrolls
  to 644 (176pt probe viewport), `engine_apply_edit` (the suspended
  native insert path through the sync layer) does not scroll.
- Fix (test only, `odin/mac/hop_native_test.odin`): after the Insert
  mode assertion, reset with `editor.engine_scroll_to(&h.eng, 0)` and
  assert 0, isolating the host helper under test
  (`host_sync_notify(.Edited)` -> `reveal_after_edit`, whose refresh
  returns `.Suspended` and leaves scroll untouched). No production
  code changed; resume-reveal and failed-refresh assertions unchanged.

Local evidence this turn (sandbox has no Metal device):

- `odin test odin/mac -vet` (only `test_native_vim_status_reveal_and_failed_key`):
  compiles clean under `-vet`, stops only at fixture creation
  (`no Metal renderer`, `.raven/vim-status-reveal-fix.log`). Desktop
  rerun required; the probe above is the conclusive non-GPU evidence
  for the scroll source.
- `odin check odin/mac -vet`: exit 0 (`.raven/vim-status-mac-check4.log`).
- `odin test odin/vim_status -vet`: 23/23 (`.raven/vim-status-unit4.log`).
- `python3 -B odin/vim_status/test_check.py`: 8 tests OK
  (`.raven/vim-status-testcheck4.log`).
- `odin build odin/mac -vet -o:speed`: exit 0 (`.raven/vim-status-build4.log`).

Handed to the verify node: rerun full `check.py` publication over the
frozen inputs. In `jn3p6knk` every stage except native already passed
(pixel slice 11/11, pass-hook 1/1, metalview 110/110, mac route/sync
slices green); the expected delta is the native host slice going 7/7
and the manifest publishing.

## Retry: review findings in `odin/vim_status/review.md` (2d22hpwc)

Both remaining weak-oracle findings fixed; no other production behavior
changed.

- Equal-revision damage oracle (`odin/mac/host.odin`,
  `odin/mac/vim_native.odin`, `odin/mac/hop_native_test.odin`): the
  detached `h.vim_damage_requests` increment outside `request_damage(h)`
  is removed. `request_damage` now increments `h.damage_requests` itself
  (`if !h.failed { h.damage_requests += 1 }` before the `h.win == nil`
  return, so windowless fixtures still count), and
  `test_native_vim_status_equal_revision_damage` asserts
  `h.damage_requests` advances across operator-pending `d` and Escape at
  an equal revision. That call site is the only `request_damage` executed
  during `d`/Escape in the test (the geometry-error call is not taken on
  the success path; neither key edits, so no sync-notify damage fires).
- Mutation control (`odin/vim_status/mutation_check.py`,
  `odin/vim_status/test_check.py`): `editor-equal-revision-damage-drop`
  now mutates only the production `request_damage(h)` line, gating it on
  `d.rev_after != d.rev_before`. Removing or revision-gating that call
  alone now fails the unit oracle, since the counter lives inside
  `request_damage`. `test_check.py` asserts `damage_requests` is in
  `host.odin` and `vim_damage_requests` is absent from `vim_native.odin`.
- Badge role color (`odin/mac/vim_status_pixels_test.odin`):
  `test_vim_status_bar_pixels_roles_and_gaps` now also asserts
  `bfill > 0 && bink > 0` for
  `vspx_cell_counts(bimg, 800, badge.scissor, theme.badge_bg, theme.badge_text)`,
  proving badge glyphs render in the distinct yellow `badge_text`, not
  `theme.text`.

Local evidence this turn (sandbox has no Metal device; GPU fixtures trap
at creation exactly as in prior turns — desktop rerun required):

- `odin check odin/mac -vet`: exit 0
  (`.raven/vim-status-damagefix-check.log`).
- `odin test odin/vim_status -vet -o:none` (seed 12345): 23/23.
- `python3 -B odin/vim_status/test_check.py`: 8 tests OK; unit-mutant
  fragment unique in production (count 1) via `mutation_check.UNIT_MUTANTS`.
- `odin build odin/mac -vet -o:speed`: exit 0 (duplicate `-lobjc` ld
  warning only).
- `test_native_vim_status_equal_revision_damage` and
  `test_vim_status_bar_pixels_roles_and_gaps`: compile clean under
  `-vet`, stop only at Metal fixture creation (`no Metal renderer` /
  `gputest.init: Unavailable`); unsandboxed retry refused (approval
  prompts disabled). Not a pass — handed to the verify node.

Handed to the verify node: rerun fresh `check.py` publication plus all
7 regression tasks over the updated tree. The mutations stage must now
kill `editor-equal-revision-damage-drop` by gating only `request_damage`;
if any other damage source in the `d`/Escape key path masks it on the
desktop, that is the remaining blocker to report.

## Retry: verify failure in `.raven/vim-status.czrsq3re` (editor timeouts)

Fresh verify evidence (`.raven/vim-status-check.log`, evidence
`.raven/vim-status.czrsq3re/report.json`) ran all ten stages: lean,
vectors, quint, replay, debug, speed, deps, native (incl. the
reveal, equal-revision-damage, badge-role and combined-pixel tests on
the desktop), and mutations (15 mutants) all exit 0. The only failure
is the editor stage: `smoke:mac` and `smoke:mac-vim` each exceeded the
180-second per-command timeout (`command_statuses.editor =
[0, 124, 124, 0]`), while `smoke:mac-hop` — building the identical
`.raven/emaki` binary — passed in 153.94s total.

This is a build-time margin failure in the harness, not a production
hang: each smoke task re-runs `build:mac` (`odin build odin/mac -vet
-o:speed`), and a timed local rebuild of the unchanged tree takes
~137s wall (27s user), i.e. a cold or loaded verify node crosses the
180s limit during compilation before any smoke binary starts (no
smoke traceback appears, which the in-task 25s/35s python timeouts
would have produced). No production behavior changed since the
reviewed `bjjgmtfn` publication, and the desktop native/mutation
stages above exercised the current tree green.

Local evidence this turn (sandbox has no Metal device; smokes stop at
`no Metal device available` in 0.16s, as in prior turns):

- `odin build odin/mac -vet -o:speed`: exit 0, 137s wall
  (`.raven/emaki` rebuilt; ld duplicate-`-lobjc` warning only).
- `odin test odin/vim_status -vet -o:none` (seed 12345): 23/23,
  exit 0 (`.raven/checks/vim-status-none.log`).
- `python3 -B odin/vim_status/test_check.py`: 8 tests OK, exit 0
  (`.raven/checks/test-check.log`).

Exact blocker handed to the test node (integrated harness, not
production): give the editor-stage smoke builds adequate headroom —
e.g. raise `command_timeout` for the `smoke:mac*` commands in
`odin/vim_status/check.py`, or build `.raven/emaki` once for the
stage and reuse it across the three smokes — then rerun full
`check.py` publication. Verify node: rerun the desktop suite over
the frozen inputs; expected delta is only the editor stage going
green (all other stages already passed in `czrsq3re`).

## Retry: verify failure in `.raven/vim-status.1l2att0v` (native duplicate + mutations timeout)

Fresh verify evidence (`.raven/vim-status-check.log`, evidence
`.raven/vim-status.1l2att0v/report.json`) passed lean, vectors,
quint, replay, debug, speed, deps and editor. Two failures remain:

1. Native: `test_vim_status_bar_pixels_duplicate_sharing_and_stale`
   expected uploads/valid/hits/misses = 2/2/2/2, got 3/3/1/3.
   Root cause is the test setup, not production: it sets
   `theme.text` and `theme.message_text` to the shared gray but not
   `theme.pending_text`, so the pending run's cache key correctly
   differs in color from the body run (the cache key includes color
   by design; `cache-find-scale` and the role-color pixel tests
   depend on it). The stated intent — all four runs share bytes,
   scale and color, giving two uploads (right-shorten pair and
   left-shorten pair) — now holds in the setup:
   `theme.pending_text = shared` in
   `odin/mac/vim_status_pixels_test.odin`. No production code or
   expectation changed.
2. Mutations: stage exceeded the 900s `command_timeout` in the
   final unit phase. Evidence artifacts in the 1l2att0v
   mutations-work tree show every killed mutant through the pixel
   phase (both editor mutants killed by their expected smoke
   fragments, pixel mutant killed, baselines/restores pass); the
   four `-o:speed` mac smoke builds dominate (~3.5 min each). Fixes
   in the harness (for test-node review): mutation smoke builds use
   `-o:none` (measured ~5s isolated vs ~198s wall at speed; the
   shipping speed smoke is already covered by the editor stage),
   the mutations stage timeout is 1500s in `check.py` with the
   matching assertion in `test_check.py`, and mutation progress
   prints are flushed so a future kill still leaves markers.

Local evidence this turn (sandbox has no Metal device, as in prior
turns; GPU checks stop at device creation and are handed over):

- `odin test odin/mac -vet ... -define:ODIN_TEST_NAMES=main.test_vim_status_bar_pixels_duplicate_sharing_and_stale`:
  compiles/vets clean, fails only at `gputest.init: Unavailable`
  before any assertion. Not a pass — verify desktop must rerun.
- `odin test odin/vim_status -vet -o:none` seed 12345: 23/23 pass.
- `python3 -B odin/vim_status/test_check.py`: 12 tests OK.
- `python3 -B odin/vim_status/mutation_check.py --work-dir .raven/fixcheck/mutwork`
  (log `.raven/fixcheck/mutation-local.log`): exit 1 solely from
  sandbox device absence — all 11 vim_status mutants killed,
  `RESTORED-PASS`, and GPU-phase baselines fail at
  `no Metal device available` / `gputest.init: Unavailable`
  (not at any oracle assertion). Full harness wall ~4 min locally,
  vs >15 min at `-o:speed` on the desktop.

Handed to the test/verify nodes: review the three harness/test
deltas above (`vim_status_pixels_test.odin` pending_text setup,
`mutation_check.py` `-o:none` + flush, `check.py`/`test_check.py`
1500s mutations timeout), then rerun fresh full `check.py`
publication. Expected delta from 1l2att0v: native duplicate test
green (2/2/2/2) and mutations stage completes all 15 mutants
within budget. No production behavior changed this retry.
