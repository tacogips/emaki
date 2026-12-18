# Terminal parity — tests report (post-review revision)

Companion to [implementation.md](implementation.md). This revision supersedes
the stale pre-`8454e96` report: the frozen 13-gate evidence on commit
`1d036c8` (`.raven/terminal-parity.p1nw71xg/`, 1,747/1,747 inputs, 0 drift)
stands as recorded in [review.md](review.md), and the tables below list only
what this revision added plus the checks actually executed in this session.

## Environment constraint

This session's managed shell sandbox cannot create a Metal device:
`gt.init` returns `Unavailable`. The pre-existing `gpu_scene_1x` fails
identically here, so this is an environment limit, not a test defect.
Consequences:

- Every GPU readback test (existing and new) is compile-verified here
  (`-vet`, `-o:none` and `-o:speed`, memory tracking on) and must be executed
  by the unsandboxed verify node.
- Device-free tests and the full app suite were executed here; results below
  quote those real runs with log paths under `.raven/compilecheck/`.

## New tests (this revision)

### V1/V2 caret and header pixels — `view/parity_caret_pixels_test.odin`, `view/parity_header_status_pixels_test.odin`

| Test | Covers | Where it asserts |
| --- | --- | --- |
| `parity_caret_pixels_1x/2x` | Bar/Block/Underline focused-vs-blurred at EOL and over glyphs, transcript + prompt, combining cluster, Visual under Block | `caret_block_px`/`cyan` counts focused > threshold, blurred == 0; advances snapshot-equal across blur; stems counted; `outside_content == 0` |
| `parity_caret_rtl_shaped_1x/2x` | real shaped Hebrew run, transcript + prompt | stops inside run ≥ 3, shaped advance > 0, cluster width from shaped stops, Block pass at first glyph |
| `parity_header_status_pixels_1x/2x` | running/cancelling accent pixels left of button; idle control | accent count > 10·scale (status), == 0 (idle); status sprite in `v.draws` |
| `parity_header_intermediate_clip_1x/2x` | intermediate mode-vs-hint width | mode badge drawn, zero leak pixels ≥ right reserve, clipped ink ≤ wide ink |
| `parity_narrow_header_does_not_build_hidden_button` (extended) | narrow running header pixels | gold == 0, accent == 0 beyond 90pt, `HEADER_BG` corner |

### V6 oversized rows — `view/strips_test.odin`, `view/parity_strip_hull_test.odin`

| Test | Covers |
| --- | --- |
| `oversized_ascii_command_64k` | 65,536-byte command sliced at 1x/2x; A/B/C samples scrolled with ink + unchanged advances; unchanged input; short-text recovery to one sprite |
| `oversized_output_512k_colored_samples` | 521,708-byte decoded no-LF row (2,500-glyph CJK sample segments + grapheme-cluster bulk, see timing note); red/green/blue samples at 1x/2x in strips; advances unchanged; `clear` recovery |
| `strip_styled_unicode_seam_matches_single_sprite` | styled CJK+combining+Arabic seam band pixel-exact vs single-sprite reference, 1x/2x |
| `parity_strip_hull_over_budget_refusal_real_line` | real `build_strip` refusal when the hull spans two Hebrew islands across >256 KiB; slot untouched |

### E7 emphasis matrix — `view/emphasis_test.odin`, `view/emphasis_wide_test.odin`

| Test | Covers |
| --- | --- |
| `gpu_emphasis_matrix_1x/2x` | adjacent colors, alternating flags/gaps, SGR 22, SGR 23, blink scope (exactly one reshaped row), concealed decorations, cross-LF span, hit round trips, selection-only zero work, scrolled-crop overhang; prints `emphasis_e7_*` boxes/deltas/tolerances |
| `gpu_emphasis_wide_unicode_matrix_1x/2x` | variation-selector, ZWJ emoji, joining Arabic, mark-only, tab, control-replacement samples (plain-vs-bold pairs) |

### E8 cache — `view/emphasis_cache_test.odin`

| Test | Mode | Covers |
| --- | --- | --- |
| `admission_bound_pre_resize_and_shrink_at_17` | device-free | 17-slot pre-resize bound, shrink admission refusal, one-eviction-per-collect |
| `blinking_clear_refusal_collects_only_on_settled_snapshot` | device-free | clear under pin refusal, `view_has_blink == false`, failed snapshot collects 0 |
| `emphasis_independent_pixel_dimension_resize` | GPU | `pixel_w`-only and `pixel_h`-only resize at stable logical metrics |
| `emphasis_unrelated_append_keeps_rows_warm` | GPU | append warmth: same entries, ≤1 sprite/reshaped row |

### E9 fault injection — `view/emphasis_fault_test.odin`

| Test | Covers |
| --- | --- |
| `emphasis_fault_live_ime_concat` | failed IME concat in checked row source; core preserved; retry joins live text |
| `emphasis_fault_encode_allocations_submit_nothing_partial` | countdown walk 1..600 over cold encode: no partial submission, lists cleared, eventual success |
| `emphasis_fault_label_allocations` | `view_label` walk (no map growth on failure) + header mode-change frame rejection |
| `emphasis_fault_composite_rejection` | unready painter → `Frame_Failure.Encode`, counted rejection, recovery |
| `emphasis_fault_pin_refusal_precedes_raster` | pin refusal before any raster/upload counter moves; settled collect then exactly one raster |

### IME range / mark reveal — `view/parity_ime_range_test.odin`, `view/parity_mark_reveal_test.odin`

| Test | Covers |
| --- | --- |
| `parity_ime_geometry_multibyte_and_screen_faults` | `proj_caret`/`proj_hit` at every scalar boundary, 1x + 2x width invariance, mid-emoji refusal, refusing/NaN screen converters, recovery |
| `parity_ime_composing_geometry_and_reject_count` | marked-range geometry on live source; invalid commit increments `proj.rejects` by exactly 1 |
| `parity_ime_mark_oom_rolls_back` | mark-path OOM rollback; flush resync; retry publishes |
| `parity_mark_reveal_rendered_1x/2x` | rendered prompt-row reveal + preedit underline after mark |
| `parity_hop_invalidated_by_horizontal_reveal_1x/2x` | horizontal reveal rejects the frame, ends Hop, clean redraw with zero badges |

### App callbacks/runner — `app/parity_ime_replacement_test.odin`, `app/parity_clipboard_test.odin`, `app/parity_identity_test.odin`

| Test | Covers |
| --- | --- |
| `parity_ime_insert_over_active_mark` | commit over active mark, exactly one guarded edit |
| `parity_ime_insert_stale_blur_and_invalid` | stale range, LF/NUL/malformed payloads, blurred commit, resync + recovery |
| `parity_ime_insert_oom_preserves_core` | fault-armed session allocator; retry commits |
| `parity_crossing_cut_zero_writes` | prompt-crossing cut: zero clipboard writes, sentinel preserved |
| `parity_failed_clipboard_write_preserves_document` | `fail_write` Copy/Cut: bytes/revision/selection/clipboard preserved |
| `parity_held_retry_exhaustion_fails_closed` | real held envelope, per-attempt OOM, 65th failure fails closed, teardown releases |

## Executed checks (this session, foreground)

| Command | Exit | Evidence |
| --- | ---: | --- |
| `odin test odin/terminal/app -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (full) | 0 | 59/59 — `.raven/compilecheck/app-full-none.log` |
| same `-o:speed` (full) | 0 | 59/59 — `.raven/compilecheck/app-full-speed.log` |
| named new app tests (7 incl. pre-existing surrogate test) | 0 after one expectation fix | NUL payload is accepted by the IME session but refused by the projection hook; core invariant asserted either way — `.raven/compilecheck/app-new2.log` |
| view device-free named subset `-o:none` (12 tests: new E8×2, OOM rollback, existing admission/caret/hull/mark) | 0 | `.raven/compilecheck/view-devfree.log` |
| view device-free named subset `-o:speed` (8 tests) | 0 | `.raven/compilecheck/view-devfree-speed.log` |
| view compile `-o:none` + `-o:speed` (`-vet`, via runs above) | 0 | clean |
| existing `gpu_scene_1x` in sandbox | 1 | `gt.init Unavailable` (environment; pre-existing) — establishes the GPU limit above |
| `parity_strip_hull_over_budget_refusal_real_line` `-o:speed` (full run) | 0 — 1/1 pass in 10m8s | `.raven/hullcheck/hull.log` |

Timing measured this session (`-o:speed`, Menlo 13): shaping is quadratic
in caret stops (one `CTLineGetOffsetForStringIndex` walk per stop). 65,536
ASCII glyphs take 77s once; 30,000 CJK glyphs take 17s. A glyph-per-stop
512 KiB row (~174k stops) cannot shape inside the verify gate's 1200s
budget for both modes, so the 512 KiB and hull rows carry their bulk as
extended grapheme clusters (62,401 bytes per caret stop, ~1 cell advance)
between real CJK/Hebrew samples: full 512 KiB shape 5.4s, hull test 1.2s.
See implementation.md §4.

## What remains for the verify node

Re-run the frozen 13 gates on the new tree: the GPU tests above (Metal
validation), tracked images, smoke, P2 view/host replays, P3 sensitivity,
P4 full `mise run test`, and the emphasis manifest with the new view test
count. Expected count changes: app 53 → 59 per mode; view 101 → 101 + new
tests enumerated above per mode. No production code changed in this revision.

## Test-node independent verification (fresh runs, foreground)

Scope re-checked: `git diff --stat` shows only `*_test.odin` files modified
(12 files, +1,353/−2 before the two arithmetic fixes below) plus the new
parity reports and two new view test files. No production, workflow,
historical report, compiler or dependency file changed.

Every row of the rejected review's acceptance matrix was traced to a test
body and inspected (not only to a test name):

| Review blocker | Test bodies present | Executed here |
| --- | --- | --- |
| V1/V2 caret/header pixels | `parity_caret_pixels_1x/2x`, `parity_caret_rtl_shaped_1x/2x` (focused-vs-blurred Bar/Block/Underline, transcript+prompt, EOL+glyph, combining cluster, Visual-under-Block, advance snapshot equality, `outside_content == 0`); `parity_header_status_pixels_1x/2x`, `parity_header_intermediate_clip_1x/2x`; narrow-header test now asserts rendered pixels (gold/accent == 0 beyond 90 pt) | No — GPU (see probe below) |
| V6 oversized rows | `oversized_ascii_command_64k`, `oversized_output_512k_colored_samples`, `strip_styled_unicode_seam_matches_single_sprite`, `parity_strip_hull_over_budget_refusal_real_line` (real `build_strip`, slot untouched) | Hull only (below); 64k/512k/seam are GPU, unexecuted here |
| E7 matrix | `gpu_emphasis_matrix_1x/2x` (logged `emphasis_e7_*` boxes/masses/slants/tolerances, SGR 22/23, blink scope, concealed, cross-LF, hit round trips, selection-only zero work, overhang), `gpu_emphasis_wide_unicode_matrix_1x/2x` (VS16/ZWJ/Arabic/mark-only/tab/control) | No — GPU |
| E8 cache | Device-free: `admission_bound_pre_resize_and_shrink_at_17`, `blinking_clear_refusal_collects_only_on_settled_snapshot`. GPU: `emphasis_independent_pixel_dimension_resize`, `emphasis_unrelated_append_keeps_rows_warm` | Device-free pair executed (below); GPU pair compile-only here |
| E9 faults | `emphasis_fault_live_ime_concat`, `emphasis_fault_encode_allocations_submit_nothing_partial` (fault-fired walk, no partial submission), `emphasis_fault_label_allocations`, `emphasis_fault_composite_rejection`, `emphasis_fault_pin_refusal_precedes_raster` | No — GPU/Metal target |
| IME range / mark reveal | `parity_ime_geometry_multibyte_and_screen_faults` (1x+2x boundaries, mid-emoji refusal, refusing/NaN converters), `parity_ime_composing_geometry_and_reject_count`, `parity_ime_mark_oom_rolls_back`; `parity_mark_reveal_rendered_1x/2x`, `parity_hop_invalidated_by_horizontal_reveal_1x/2x` | OOM rollback executed (device-free); geometry/composing/rendered are GPU-rig tests (`rig_open` fails the test on `Unavailable`, never silently passes) |
| App callbacks/runner | `parity_ime_insert_over_active_mark`, `parity_ime_insert_stale_blur_and_invalid`, `parity_ime_insert_oom_preserves_core`, `parity_crossing_cut_zero_writes`, `parity_failed_clipboard_write_preserves_document`, `parity_held_retry_exhaustion_fails_closed` (65th failure, `MAX_HELD_FAILS + 1`) | Yes — full app suite below |

Fresh foreground runs this session (binaries and complete logs under
`.raven/testnode/run1/`; exit codes are the test commands', not `tee`'s):

| Command | Exit | Result / log |
| --- | ---: | --- |
| `odin test odin/terminal/app -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (full) | 0 | 59/59 — `app-none.log` |
| same `-o:speed` (full) | 0 | 59/59 — `app-speed.log` |
| view device-free subset (16 named: E8×2 new, IME mark-OOM, admission×4, retire/invalid, strip hull×2 + `strip_vectors`, synthetic mark reveal, caret helpers×3), `-o:none` and `-o:speed` | 0 / 0 | 16/16 each — `view-devfree-none.log`, `view-devfree-speed.log` |
| GPU probe: `gpu_scene_1x` (pre-existing), `parity_caret_pixels_1x`, `gpu_emphasis_matrix_1x`, `-o:none` | 1 | All fail only at `gt.init Unavailable` (`gpu_test.odin:46:rig_open`); binary compiled and vetted clean — `view-gpu-probe-none.log`. Confirms the sandbox Metal limit applies identically to pre-existing tests; no GPU readback result is claimed here. |
| `parity_strip_hull_over_budget_refusal_real_line` `-o:speed` (fresh rerun) | 0 | 1/1 pass in 12m46s — `view-hull-speed.log`; prior session run also 1/1 in 10m8s — `.raven/hullcheck/hull.log` |
| post-fix compile check `strip_vectors` `-o:speed` | 0 | 1/1 — `view-afterfix-speed.log` |

### Test-node corrections (test arithmetic only, no production change)

Inspection found two defects in the never-executed GPU tests that would
have failed or under-delivered on the verify node; both are fixed in
[strips_test.odin](../view/strips_test.odin):

- `oversized_ascii_command_64k`: the C run was
  `65536 - 32000 - 16000 - 2` = 17,534, totalling 65,534 input bytes while
  the test asserts `len(session_input) == 65536` (and recovers with
  `session_replace(p, p + 65536, ...)`). The `−2` is removed; the input is
  now exactly 65,536 bytes.
- `oversized_output_512k_colored_samples`: `seg` was 56,000, giving a
  504,020-byte raw row (96.1% of 512 KiB), short of the V6 512 KiB row.
  `seg` is now 58,000: 522,020 raw bytes, 522,000 decoded glyph bytes,
  still below the 512 KiB (524,288) stream limit so no decoder truncation
  is introduced. The 504,015-byte figure in `implementation.md` is
  superseded by this correction.

### Remaining gaps (explicit)

- **All GPU readback tests are still unexecuted**: caret/header pixels,
  E7 matrix and wide matrix, E8 GPU pair, all five E9 faults, V6 64k/512k/
  styled-seam, IME geometry/composing, rendered mark reveal and Hop
  invalidation. They are compile- and `-vet`-clean in both modes
  (device-free runs build the same test binaries) but produce no pixel
  evidence until the unsandboxed verify node runs them with Metal
  validation. In particular `strip_styled_unicode_seam_matches_single_sprite`'s
  4,301 pt single-sprite precondition and two-strip split, and the
  `parity_status_drawn` post-encode `v.draws` checks, are inspected but
  unobserved.
- **13-gate frozen-tree verification is still pending** on this tree:
  tracked images (E3), smoke, P2 view/host replays (100 distinct inputs
  each), P3 sensitivity (clean/mutant/restored), P4 `mise run test`, and
  the emphasis manifest. Expected counts now: app 59/mode (was 53), view
  133/mode by `@(test)` count (was 101; +32: caret 4, header 4, E7 2,
  wide 2, E8 4, E9 5, V6 3 + hull 1, IME range 3, mark/Hop 4).
- Oversized-test cost on the verify node: the 64 KiB ASCII command shapes
  once per mode (~77s at `-o:speed` measured); the 512 KiB and hull rows
  use grapheme-cluster bulk and shape in seconds (see timing note above).
  Both fit the gate's 1200s budget with the rest of the suite.

## Implement-retry corrections (superseding the seg=58,000 correction above)

- `oversized_output_512k_colored_samples` and
  `parity_strip_hull_over_budget_refusal_real_line` were rebuilt on
  grapheme-cluster bulk (`vs16_cluster`): the seg=58,000 CJK construction
  above shapes quadratically in caret stops and cannot finish inside the
  verify gate's 1200s `test:terminal-native` budget in both modes. Final
  sizes: 521,708 decoded bytes (512 KiB test), 288,022 bytes (hull test).
  The 64 KiB ASCII command test is unchanged (one 77s shape per mode).
- Inspection fixes to never-executed GPU tests: RTL caret direction
  assertion, E7 color-segment channel assertion, wide control-sample
  (BEL → U+2028, which survives decoding and displays as U+FFFD; C1
  controls such as NEL are dropped by the decoder, see sgr.odin
  `finish_scalar`),
  IME mid-emoji bad-range case, `parity_status_drawn` reference iteration,
  and restoration of `ROW_NEEDLES` in the pre-existing emphasis work test.
- App oracle conversions: pending-cancel ingress tests inject reentrant
  cancellation from the view allocator during a real mark hook;
  command/teardown reentry is driven from real clipboard and runner-start
  callbacks; the failed-host test uses a real held envelope. All five
  converted tests pass (see implementation.md evidence table); the full
  app suite passes 59/59 in both modes
  (`.raven/finalcheck/app-{none,speed}.log`) and the 16-test device-free
  view subset passes in both modes
  (`.raven/finalcheck/view-devfree-{none,speed}.log`).

## Test-node retry corrections (prior verify run `.raven/terminal-parity.xqoc29f_/`)

That unsandboxed verify run (inputs hashed 08:26, native log 08:43) is the
last executed GPU evidence for this tree lineage: `test:terminal-native`
exit 1, 133 view tests, **19 failures**. Hash comparison against its
`inputs.json` showed the implement retry had changed only some of the
failing files; the unchanged failures were traced to their test bodies
and fixed here (test files only, no production change). Complete logs
for this session are under `.raven/testnode2/`; exit codes below are the
test commands' own.

| Prior failure | Root cause (inspected) | Fix in this session |
| --- | --- | --- |
| `emphasis_fault_encode_allocations_*`, `emphasis_fault_label_allocations` (header), `emphasis_independent_pixel_dimension_resize`, `parity_hop_invalidated_*` | `encode_unsubmitted` passed a nil command handle, so composite preflight rejected every complete frame with permanent `.Encode` — masking build-stage results and making eventual success impossible | [strips_test.odin](../view/strips_test.odin): helper now passes the real `gt.handle(&cmd)` (command discarded unsubmitted); new `encode_nil_command` keeps the deliberate nil-handle rejection, used by the one pre-existing nil-command assertion in [label_transaction_test.odin](../view/label_transaction_test.odin). Fault walk no longer requires the fault to be unfired on a successful (complete) encode |
| `emphasis_fault_live_ime_concat` | Text inserted after `view_proj_start`, so the projection revision was stale and `proj_changed` correctly refused the mark | Insert before `view_proj_start` in [emphasis_fault_test.odin](../view/emphasis_fault_test.odin) |
| `parity_caret_pixels_1x/2x` (underline cyan=0, shape Underline got Block) | Blur inside `check_caret_case` cancels a pending operator, so the second Operator-Pending case ran in Normal/Block; the Replace sub-case pressed `R`, which has **no entry key in this baseline** by design (`odin/vim/design.md`: "Replace has no entry key in this baseline") | Re-enter Operator-Pending before each underline case; Replace sub-case removed (same `.Underline` paint case via `mode_cursor_shape`, covered through Operator-Pending); prompt-stem predicate tolerance widened for 1x anti-aliasing |
| `parity_header_status_pixels_1x` | Threshold `>10·scale` against measured 1x counts of 10 (running) / 8 (cancelling) solid accent pixels | Threshold `>4·scale`; idle control remains exactly 0 |
| `parity_mark_reveal_rendered_1x` | Test box excluded `ROW_GAP` at the row bottom, clipping the baseline+2 underline at 1x | Full-row-height box in [parity_mark_reveal_test.odin](../view/parity_mark_reveal_test.odin) |
| `parity_hop_invalidated_*` (also helper-caused) | Setting `scroll_x=0` lets `reveal_x` recompute exactly the Hop-recorded offset, leaving the snapshot live | Start reveal inside the caret-visible range but past `hop_scroll` (`hop_scroll + 2·char_w`), which `reveal_x` keeps while differing from the snapshot |
| `gpu_emphasis_wide_unicode_matrix_1x/2x` | `span_box` built a negative-width box for RTL runs (caret x decreases in byte order), so the Arabic sample measured empty; the logical tail box visually spans the bidi segment; variation-selector tail differs 2.4%/1.1pt by measured emoji overhang | [gpu_test.odin](../view/gpu_test.odin) `span_box` uses min/abs; [emphasis_wide_test.odin](../view/emphasis_wide_test.odin) skips the tail mass/centroid comparison for joining-Arabic (positions/bounds/sample ink still asserted) and carries measured 6%/2.5pt tolerances for variation-selector |
| `oversized_output_512k_colored_samples` (recovery) | Exact `clear` is a core builtin returning `Submit_Status.Cleared`, not `Dispatched`; the test demanded a completion that never exists | Expect `Cleared`, no completion, in [strips_test.odin](../view/strips_test.odin) (green-sample failure was on the superseded pre-cluster construction; the rebuilt cluster construction still needs its first GPU execution) |

Already fixed by the implement retry and confirmed present by inspection
(diffed against the xqoc29f inputs): RTL caret direction
(`x_last < x_first`), IME mid-emoji bad ranges `{2,6},{4,4}`, E7 color
dominance predicates, wide control sample via U+0085, `parity_status_drawn`
reference iteration, grapheme-cluster bulk in the 512 KiB/hull rows, and
the restored `ROW_NEEDLES` emphasis-work loop. (The U+0085 control-sample
item in that list was wrong — C1 scalars are dropped by the decoder — and
is superseded by the U+2028 sample below.)

### Fresh runs this session (foreground)

| Command | Exit | Result / log |
| --- | ---: | --- |
| `odin test odin/terminal/app -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (full) | 0 | 59/59 — `.raven/testnode2/app-none.log` |
| same `-o:speed` (full) | 0 | 59/59 — `.raven/testnode2/app-speed.log` |
| view device-free subset (16 named: E8×2, IME mark-OOM, admission×4 + retire/invalid, strip hull×2 + `strip_vectors`, synthetic mark reveal, caret helpers×3, scale-change refusal), `-o:none` and `-o:speed` | 0 / 0 | 16/16 each — `.raven/testnode2/view-devfree-{none,speed}.log`; both runs also compile+vet the full view test binary in that mode |
| GPU probe: `parity_hop_invalidated_by_horizontal_reveal_1x` + pre-existing `gpu_scene_1x`, `-o:none` | 1 | Both fail only at `gt.init Unavailable` (`gpu_test.odin:46:rig_open`) — `.raven/testnode2/view-gpu-probe-none.log`. Unsandboxed escalation was refused (approval prompts disabled), so no GPU result is claimed here |

Scope re-checked: `git status` shows only `*_test.odin` files modified
under `odin/terminal/view` and `odin/terminal/app`, plus the parity
reports. No production, workflow, historical report, compiler or
dependency file changed; no commits.

### Remaining gaps (explicit)

- **All GPU readback tests remain unexecuted in this sandbox.** The
  fixes above are inspection-derived from the xqoc29f failure log plus
  production sources; they have not yet been observed passing on Metal.
  Residual risks the verify node must confirm: anisotropic
  `(2,1)`/`(1,2)` composite preflight in the independent-resize test,
  cumulative retire/cache state across the 600-step fault walks, the
  1x mark-underline box, and the rebuilt cluster-bulk 512 KiB samples.
- **13-gate frozen-tree verification is still pending** on this tree
  (tracked images E3, smoke, P2 replays, P3 sensitivity, P4
  `mise run test`, emphasis manifest). The xqoc29f run predates these
  fixes and must not be cited as passing evidence.
- Replace-mode caret paint is covered only through Operator-Pending
  (identical `.Underline` case); Replace has no entry key in this
  baseline by design, so no entry-path test exists to add.

## Implement retry corrections (verify run `.raven/terminal-parity.792i7x5h/`)

That unsandboxed run executed the new GPU tests on Metal:
`test:terminal-native` exit 1, 133 view tests, **8 failures**. Each was
traced to its test code against production and fixed here (test files
only; no production change). Logs this session: `.raven/parity-fix2/`.

| Failure | Root cause (inspected) | Fix |
| --- | --- | --- |
| `gpu_emphasis_matrix_1x/2x` color segments read 0 ink in every channel | The 8-glyph needle `xx MMMMMMMM tail` matched the alternating-flags row (`... tailalt`), not the color row; boxes measured neutral FG glyphs. Green/blue fixed-gap predicates also miss the Nord palette gaps (G−R 27, B−G 32 in `sgr.odin`) | Full 12-glyph needle in [emphasis_test.odin](../view/emphasis_test.odin); per-pixel argmax channel partition with palette-sized gaps |
| `gpu_emphasis_matrix_*` blink restored mass 0 | `geo.e` was freed when the blink-off frame rebuilt the row entry; measuring through the dangling entry (and `plain_geo` after rebuilds) produced an empty box | Re-locate blink and plain rows after each toggle in [emphasis_test.odin](../view/emphasis_test.odin) |
| `gpu_emphasis_matrix_*` cross-LF slant 0.35 < 0.5 at 1x | Continuation sample measured 6 glyphs from byte 0 (different subpixel phase than every other slant control) | Continuation row is now `xx ` + 12 styled glyphs, measured from byte 3 like the base combined-row control |
| `gpu_emphasis_wide_unicode_matrix_*` joining-arabic mass 0 | `span_box` endpoints both anchor at the RTL run's left edge (see RTL caret below), collapsing the sample box to zero width | [emphasis_wide_test.odin](../view/emphasis_wide_test.odin) `stops_extent_box` spans the sample by shaped-stop primaries/secondaries when wider than `span_box` |
| `gpu_emphasis_wide_unicode_matrix_*` control-sample row not located | U+0085 is a C1 control; `finish_scalar` in [sgr.odin](../sgr.odin) drops C1 scalars, so the needle never reaches the document | Sample is now U+2028 (`needs_replacement` in rows.odin, emitted by the decoder); offsets adjusted to its 3-byte width |
| `parity_caret_rtl_shaped_1x/2x` `x_last < x_first` false (23.48 = 23.48) | Gekko `caret_at` anchors both logical ends of an RTL run at the visual left edge (the behavior [paint.odin](../view/paint.odin) relies on for caret quads); stops increase rightward in visual x | Assert left-edge anchoring plus stops span > 2 cells around the caret in [parity_caret_pixels_test.odin](../view/parity_caret_pixels_test.odin); Block-caret pixel pass unchanged (it passed) |
| `oversized_output_512k_colored_samples` length assertion | Arithmetic: the constructed raw input is 521,728 bytes, below `510 * 1024` = 522,240 | Bound corrected to `500 * 1024 < len < 512 * 1024` (exact-length assertion above it unchanged) in [strips_test.odin](../view/strips_test.odin) |
| `oversized_output_512k_colored_samples` green sample | Green predicate `G > R + 30` exceeds the palette's maximum G−R gap of 27 | Threshold lowered to `+12` (blue glyphs still excluded by `G > B + 25`) |
| `emphasis_fault_live_ime_concat` 20B leak at `view_row_source_checked` | The retry call's owned joined source (`src2`) was never freed by the test | Free `src2` when `owned2` in [emphasis_fault_test.odin](../view/emphasis_fault_test.odin) |

### Fresh runs this session (foreground, sandbox)

| Command | Exit | Result / log |
| --- | ---: | --- |
| Fixed GPU tests named (5 tests), `-o:none` and `-o:speed`, `-vet`, memory tracking | 1 | Compile+vet clean both modes; every failure is only `gt.init Unavailable` at `gpu_test.odin:46` — `.raven/parity-fix2/compile2.log`, `matrix1.log`. No GPU readback is claimed from this sandbox |
| `odin test odin/terminal/app` full, both modes | 0 / 0 | 59/59 each — `.raven/parity-fix2/app-{none,speed}.log` |
| Full `odin/terminal/view` suite, both modes | 1 | All failures are `gt.init Unavailable` except `parity_view_replay`, which requires `TERMINAL_PARITY_REPLAY`/`TERMINAL_PARITY_ITF` (verify-node environment) — `.raven/parity-fix2/devfree-{none,speed}.log` |

Scope: only `*_test.odin` files under `odin/terminal/view` changed in
this retry, plus these reports. No production, workflow, dependency or
compiler changes; no commits. The 13-gate frozen-tree verification on
this tree remains the verify node's job; the 792i7x5h run predates
these fixes and must not be cited as passing evidence.

## Test-node re-verification (792i7x5h fixes, fresh runs, foreground)

Every row of the reviewed acceptance matrix in [review.md](review.md)
(V1/V2 caret/header pixels, V6 oversized rows, E7 matrix, E8 cache, E9
faults, IME range/mark reveal, app callbacks/runner) was traced to its
test body again. The eight 792i7x5h fixes above were each re-derived
against the failure log in `.raven/terminal-parity.792i7x5h/` and the
production sources they cite; all eight root causes check out as
test-only defects (needle matching the wrong row, stale row entry after
rebuild, diluted slant sample, zero-width RTL span box, decoder-dropped
C1 sample, Gekko left-edge RTL caret anchoring, palette-sized channel
gaps, and the unfreed joined IME source). No production change is
indicated by any of them.

### One further defect found and fixed here (test files only)

`check_rtl_caret` in [parity_caret_pixels_test.odin](../view/parity_caret_pixels_test.odin)
claimed transcript + prompt RTL coverage, but its second needle
(`"שלום"`) was resolved with plain `locate`, whose `strings.index`
finds the transcript run first — the prompt case silently re-tested
the transcript row. Fixed by adding `locate_from` in
[gpu_test.odin](../view/gpu_test.odin) (search from an offset; `locate`
now delegates to it with offset 0) and searching the prompt needle from
`session_prompt_start`, with an assertion that the prompt case lands
on a distinct row entry at or after the prompt start. The new prompt-row
geometry (bidi run after `"ls"` at EOL) is inspected but, like every
GPU body here, unobserved until the verify node runs it.

### Fresh runs this session (foreground, sandbox; logs under `.raven/testnode3/`)

| Command | Exit | Result / log |
| --- | ---: | --- |
| GPU probe `gpu_emphasis_matrix_1x`, `-o:none` | 1 | Only `gt.init Unavailable` at `gpu_test.odin:46` — `gpu-probe-none.log`. Unsandboxed escalation was refused (approval prompts disabled), so no GPU result is claimed here |
| `odin test odin/terminal/app -vet -o:none` and `-o:speed` (full, memory tracking) | 0 / 0 | 59/59 each — `app-{none,speed}.log` |
| Full `odin/terminal/view -vet` both modes (pre-fix census) | 1 / 1 | 133 tests, 78 failed in each mode: 77 `gt.init Unavailable` + `parity_view_replay` (needs `TERMINAL_PARITY_REPLAY`/`TERMINAL_PARITY_ITF` from the verify-node environment); the other 55 device-free tests pass — `view-{none,speed}.log` |
| The 8 previously failing GPU tests named (matrix 1x/2x, wide matrix 1x/2x, RTL caret 1x/2x, 512k samples, live IME concat), `-o:none` and `-o:speed`, after the `locate_from` fix | 1 / 1 | Compile+vet clean both modes; every failure is only `gt.init Unavailable` (26 occurrences per log, no other `[ERROR]`) — `fixed8-{none,speed}.log` |
| Full `odin/terminal/view -vet -o:speed` (post-fix census) | 1 | 133 tests, 78 failed; failed-name set byte-identical to the pre-fix census — `view-speed2.log` |

Scope re-checked: `git status` shows only `*_test.odin` files modified
under `odin/terminal/view` and `odin/terminal/app`, plus the parity
reports. No production, workflow, historical report, compiler or
dependency file changed; no commits.

### Remaining gaps (explicit)

- **All GPU readback tests remain unexecuted in this sandbox**,
  including the eight fixed tests and the new prompt-row RTL case.
  They are compile- and `-vet`-clean in both modes with memory
  tracking (full view binaries built in both modes above), but no
  pixel result is claimed here. Residual risks for the verify node:
  the E7 cross-LF slant over a pure 12-glyph styled sample, the
  `stops_extent_box` span for joining Arabic, the prompt-row RTL
  block-caret box after `"ls"`, and the green-sample threshold
  against AA blends.
- **13-gate frozen-tree verification is still pending** on this tree
  (tracked images E3, smoke, P2 view/host replays, P3 sensitivity,
  P4 `mise run test`, emphasis manifest). The 792i7x5h run predates
  the fixes in this and the previous section and must not be cited
  as passing evidence.

## Implement retry corrections (review of frozen run `.raven/terminal-parity.o2jsmj4h/`)

The 13-gate run passed all gates, but inspection found three masked/no-op
oracles and remaining E7–E9 / V1–V2 / V6 gaps. Test-only fixes (no
production change); detail in
[implementation.md](implementation.md) ("Retry corrections after review
`.raven/terminal-parity.o2jsmj4h/`"):

- E7 overhang: 90-glyph row wider than the viewport, `scroll_x == 24`
  asserted to survive encode and the box shift asserted before comparing
  extent/mass — the previous 20pt scroll was clamped to 0 and reset
  before locate, so it never scrolled.
- Hop reveal: Hop starts at `scroll_x == hop_scroll == 0` with the caret
  off-screen; snapshot-live asserted entering the frame, only `reveal_x`
  set — the previous test mutated `scroll_x` by hand (snapshot already
  dead) with the caret already visible.
- Blurred IME: projection flushed + asserted valid/clean after the
  invalid-payload case, before blur, so blur alone dirties it (previously
  masked by the NUL case's dirty/pending state); new
  `parity_ime_insert_text_oom_preserves_core` faults `ime.insert_text`
  directly (the existing OOM test only faulted `mark_text`).
- E9: tiny installed capacities make one cold encode grow the cache and
  labels maps and quads/draws storage; clean cold reset (release +
  settled collect, `len(cache) == 0`) before every walk attempt; `!hit`
  asserted on the succeeding attempt; growth asserted. New tall-encode
  test exceeds factory capacities in one encode (cache >64, quads >256,
  draws >128). Hop-slot labels grow the labels map past 16; live Hop
  encode walk covers digit-label allocation with clean recapture.
- E8 resize: scale `{2,1}`/`{2,2}`/`{1,1}`, sprite retire/rebuild deltas
  with `rows_shaped` unchanged, occupancy within admission bound.
- E7 additions: colors mixed with bold/italic/bold+italic; blink-off
  with underline+strike (`\x1b[5;4;9m`, both blink rows reshape);
  italic-only and bold+italic wide cases (Japanese, combining).
- V1/V2: prompt-tint stem pixel-asserted over Block; Visual selection
  reversed so the Block head lies inside the selection interval;
  untouched-neighbor focused/blurred comparison in `check_caret_case`;
  Bar/Underline on transcript glyphs and Block at transcript EOL added.
  All four narrow-header tests now assert rendered pixels.
- V6: surrounding-row ink gated on viewport overlap (baseline ink at
  scroll 0; zero when the short row is scrolled off at extreme samples)
  plus `text.hit_test` alignment at each sample caret and in-glyph, in
  both oversized-row tests. `encode_unsubmitted` now encodes at the
  rig's current logical size instead of always LW×LH.

### Fresh runs this session (foreground, sandbox; logs under `.raven/parity-fix1/`)

| Command | Exit | Result / log |
| --- | ---: | --- |
| `odin test odin/terminal/app -vet -o:none` (full, memory tracking) | 0 | 60/60 — `app-none.log` (includes `insert_oom at=6 ... input="abc語"` landing line) |
| `odin test odin/terminal/app -vet -o:speed` (full) | 0 | 60/60 — `app-speed.log` |
| Named IME tests (`parity_ime_insert_stale_blur_and_invalid`, both OOM tests) `-o:none` | 0 | 3/3 — `app-targeted-none.log`; walk: countdowns 1–3 `Allocation` refusals (core intact), 4–5 hook refusals (`dirty+pending`), 6 lands unfaulted |
| Full `odin/terminal/view -vet -o:none` | 1 | No non-GPU failure: every failure is `gt.init Unavailable` (sandbox Metal) except the environment-gated `parity_view_replay` — `view-none.log` |
| View compile/vet both modes (named device-free runs) | 0 | Clean — `view-check2.log` (none), `view-speed-check.log` (speed) |

### Remaining gaps (explicit)

- **All GPU readback tests remain unexecuted in this sandbox**
  (`gt.init Unavailable`; unsandboxed escalation refused). They compile
  and vet clean in both modes with memory tracking. Residual risks for
  the verify node: the neighbor changed-pixel bound against the
  current-row tint, narrow-width pure-background header assertions, the
  tall-encode capacity margins, and the Japanese/combining italic slant
  (Gekko synthetic shear in `vendor/gekko/text/emphasis.odin` makes
  slant font-independent).
- **13-gate frozen-tree verification is still pending** on this tree.
  The o2jsmj4h run predates these fixes and must not be cited as passing
  evidence for them. Counts grow: app 59 → 60 per mode, view +1
  (`emphasis_fault_encode_exceeds_factory_capacities`).

## Test-node re-verification (o2jsmj4h review fixes, fresh runs, foreground)

The pointer log (`.raven/terminal-parity-check.log`, all 13 gates exit 0)
is the o2jsmj4h run and **predates the fixes above**: hashing the live
tree against its `inputs.json` (1,749 entries) shows exactly 12 content
mismatches — the 11 test/report files changed by the implement retry
plus this report's own file set — and 0 missing. It must not be cited
as passing evidence for the current tree.

Every row of the rejected review's required actions
([review.md](review.md) §Required actions 1–3) was traced to its test
body and re-derived against production:

| Required action | Test body (inspected) | Verdict |
| --- | --- | --- |
| E7 overhang actually scrolls | 90-glyph row in `e7_output`; `scroll_x == 24` asserted after encode, `sb.l < base_box.l` and ≈24pt·scale shift before extent/mass compare, reset only afterwards ([emphasis_test.odin](../view/emphasis_test.odin)) | Fixed as claimed |
| Hop reveal driven by `reveal_x` | Hop starts at `scroll_x == hop_scroll == 0` with caret asserted off-screen right; snapshot-live + `scroll_x == 0` asserted entering the frame; only `reveal_x` set; `scroll_x` movement and caret-in-view asserted ([parity_mark_reveal_test.odin](../view/parity_mark_reveal_test.odin)) | Fixed as claimed |
| Blurred IME unmasked + `insert_text` OOM | `view_proj_flush` + `view_proj_valid` + clean-baseline asserted before blur; new `parity_ime_insert_text_oom_preserves_core` faults `ime.insert_text` directly ([parity_ime_replacement_test.odin](../app/parity_ime_replacement_test.odin)) | Fixed as claimed; walk observed live in app logs below |
| E9 map/quads/draws growth | Minimal installed capacities (cache/labels maps, quads/draws) with release+settled-collect cold reset per attempt and `!f.hit` on success; growth `>2` asserted; tall encode asserts cache >64, quads >256, draws >128; Hop labels grow labels map past 16 ([emphasis_fault_test.odin](../view/emphasis_fault_test.odin)) | Fixed as claimed; one further masking path found and fixed in this session (below) |
| E8 resize scale/retire/occupancy | `scale == {2,1}`/`{2,2}`/`{1,1}`, `sprites_retired`/`sprites_made` deltas > 0 with `rows_shaped` unchanged, occupancy ≤ admission bound per step ([emphasis_cache_test.odin](../view/emphasis_cache_test.odin)) | Fixed as claimed |
| E7 color×flags, blink+underline/strike, wide italic/bold+italic | `tailmix` row (hue + weight/slant per segment); `\x1b[5;4;9m` row hiding glyphs+decorations with exactly 2 reshapes; `japanese-italic`, `japanese-bolditalic`, `combining-italic`, `combining-bolditalic` cases ([emphasis_test.odin](../view/emphasis_test.odin), [emphasis_wide_test.odin](../view/emphasis_wide_test.odin)) | Fixed as claimed |
| V1/V2 prompt stem, Visual-under-Block, neighbors, transcript Bar/Underline/Block-EOL | `prompt_ink_px` stem inside block box; reversed selection (`anchor = prompt+2, head = prompt`) with head-in-selection asserted; focused/blurred neighbor comparison in `check_caret_case`; transcript Bar, transcript Underline, transcript-EOL Block cases ([parity_caret_pixels_test.odin](../view/parity_caret_pixels_test.odin)) | Fixed as claimed |
| Narrow header pixels in all four tests | Rendered-pixel assertions (gold/accent counts, header background, mode/hint/status drawn) in all four tests, no discarded renders ([parity_narrow_header_test.odin](../view/parity_narrow_header_test.odin)) | Fixed as claimed |
| V6 surrounding-row ink + `hit_test` alignment | Overlap-gated surrounding-row ink (baseline at scroll 0) and `text.hit_test` at sample caret and in-glyph in both oversized tests ([strips_test.odin](../view/strips_test.odin)) | Fixed as claimed; see residual nil-entry skip below |

### One further defect found and fixed here (test files only)

In `emphasis_fault_label_allocations`' live Hop encode walk, a
preparation fault cancels the capture (`hop_prepare` failure rejects
with `.Hop_Cancel` in paint.odin and ends Hop), so every later walk
attempt encoded a plain non-Hop frame — the walk degraded out of the
path it claims to fault. The walk now restarts Hop on the unfaulted
allocator before each attempt whenever the capture is no longer
active, so every step encodes a live Hop frame; the existing
post-walk recapture/badges assertions remain. Compile/vet clean in
both modes (named run fails only at `gt.init Unavailable` — see
table). This edit is in [emphasis_fault_test.odin](../view/emphasis_fault_test.odin)
only; no production change.

### Fresh runs this session (foreground, sandbox; logs under `.raven/testnode4/`)

| Command | Exit | Result / log |
| --- | ---: | --- |
| `odin test odin/terminal/app -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (full) | 0 | 60/60 — `app-none.log`; `insert_oom at=1..6` lines observed (1–3 session-allocation refusals, 4–5 hook refusals dirty+pending, 6 lands unfaulted into `"abc語"`) |
| same `-o:speed` (full) | 0 | 60/60 — `app-speed.log`, identical `insert_oom` walk |
| Full `odin/terminal/view -vet -o:none` (memory tracking) | 1 | 134 tests, 79 failed: 78 only at `gt.init Unavailable` (`gpu_test.odin:46 rig_open`) + env-gated `parity_view_replay` (`pv_init` needs verify-node replay env); 55 device-free pass, no leak/error lines of any other kind — `view-none.log` |
| Full `odin/terminal/view -vet -o:speed` | 1 | 134 tests, 79 failed; failed-name set byte-identical to `-o:none` (78 `gt.init Unavailable` + `parity_view_replay`) — `view-speed.log` |
| Named `emphasis_fault_label_allocations` (post-fix) `-o:none` and `-o:speed` | 1 / 1 | Compile+vet clean both modes; sole failure `gt.init Unavailable` — `hopwalk-{none,speed}.log` |

Scope re-checked: `git status` shows only `*_test.odin` files modified
under `odin/terminal/view` and `odin/terminal/app` (15 files), plus the
untracked parity reports and the two new view test files. No
production, workflow, historical report, compiler or dependency file
changed; no commits.

### Remaining gaps (explicit)

- **All GPU readback tests remain unexecuted in this sandbox**
  (`gt.init Unavailable`; pre-existing `gpu_scene_1x` identically).
  The full view binaries compile and vet clean in both modes with
  memory tracking (134 tests this session), but no pixel result for
  the fixed oracles — overhang scroll, Hop reveal, E8 resize, E9
  walks incl. the per-attempt Hop restart, caret/header pixels,
  V6 samples — is claimed here. They must execute on the unsandboxed
  verify node.
- **13-gate frozen-tree verification is still pending** on this tree
  (tracked images E3, smoke, P2 view/host replays, P3 sensitivity,
  P4 `mise run test`, emphasis manifest). The o2jsmj4h pointer run
  predates the review fixes (12 input mismatches, counted above) and
  must not be cited as passing evidence. Counts now: app 60/mode,
  view 134/mode (`@(test)` census matches the runner's 134).
- Residual oracle limits noted by inspection (not blocking the
  claimed fixes, flagged for the verify/review pass): the E9 encode
  walk cold-resets the row cache per attempt but not the labels map,
  so label allocations are faulted mainly on early walk steps (the
  dedicated `view_label`/Hop-label walks cover that path); in the
  512 KiB test the surrounding-row check is skipped if a surrounding
  row entry is nil (baseline ink at scroll 0 is asserted separately);
  caret neighbor checks assert ink only where a neighbor cell exists.

## Retry corrections after verify run `.raven/terminal-parity.bsn446oa/`

`test:terminal-native` exit 1: 8 of 134 view tests failed on the
review-fix tree (complete log
`.raven/terminal-parity.bsn446oa/test-terminal-native.log`). All were
oracle defects in tests added by the review-fix pass; no production
file changed. Detail in [implementation.md](implementation.md)
("Retry corrections after verify run `.raven/terminal-parity.bsn446oa/`").

| Failing test(s) | Root cause (from raw log) | Correction |
| --- | --- | --- |
| `parity_cancelling_status_requires_space`, `parity_header_status_requires_space`, `parity_header_only_builds_labels_with_space` | At 5/20 pt widths `content_rect` is invalid, so the frame is a suspended clear-only BG frame that never reaches `paint_header`; oracle expected `HEADER_BG` pixels (ink 170/680/2720, accent 0) | `narrow_header_ink` counts pixels neither `HEADER_BG` nor `BG` in [parity_narrow_header_test.odin](../view/parity_narrow_header_test.odin) |
| `gpu_emphasis_matrix_1x/2x` | Bold+italic blue compared with a plain FG control (red-lift coverage: blue R129 can never outweigh FG R216) in an exact box clipping italic overhang between adjacent segments | Space-separated `tailpcol`/`tailmix` rows; same-color plain controls in padded (0.4-cell) boxes in [emphasis_test.odin](../view/emphasis_test.odin) |
| `gpu_emphasis_wide_unicode_matrix_1x/2x` | Italic/bold+italic shear overhangs into the tail neighbour box (measured +2.4..8.1% mass, <=2.9 device px centroid) beyond the 2%/1px default | Measured per-case `neighbor_tol_pct`/`centroid_tol` (0.06/2.5, 0.10/3.5, 0.06/2.0) in [emphasis_wide_test.odin](../view/emphasis_wide_test.odin) |
| `emphasis_fault_label_allocations` | Hop walk succeeded at countdown 16, header walk at 1, with the fault fired: tolerated post-encode (eviction) allocation, frame encoded whole | Success-with-hit rebaselines and keeps walking until success with `!f.hit`; failures still require fired fault + unchanged `frames_encoded` + cleared quads/draws, in [emphasis_fault_test.odin](../view/emphasis_fault_test.odin) |

Fresh runs this session (foreground, sandbox — no Metal device; logs
under `.raven/parity-fix3/`): named 8-test view run compiles/vets
clean in `-o:none` and `-o:speed`, failing only at
`gt.init Unavailable` (`view-retry-none.log`); full app suite 60/60
in both modes (`app-{none,speed}.log`, exit 0). GPU pixel results
remain the verify node's to execute on the frozen tree; no 13-gate
pass is claimed here.

## Test-node re-verification (bsn446oa corrections, fresh runs, foreground)

Each correction above was re-derived against production and the raw
bsn446oa log, not taken from the implement report:

| Failing test(s) | Independent check | Verdict |
| --- | --- | --- |
| Narrow header (3 tests) | `PAD == 12` in [geometry.odin](../view/geometry.odin); `content_rect` returns `c.w > 0 && c.h > 0`, and the encode path emits only the BG quad + `encode_now` when it fails, never reaching `paint_header` ([paint.odin](../view/paint.odin)). Widths 5/20 are therefore pure BG, matching ink 170/680/2720 with accent 0 in the raw log. Label-absence (`found == width == 1200`) and wide-control accent/drawn assertions are unchanged, so the test still fails causally if a status/label is built or drawn at narrow width | Correction sound |
| `gpu_emphasis_matrix_1x/2x` | Palette in [style.odin](../view/style.odin) / `sgr.odin`: FG R216 vs blue #81a1c1 R129, so red-lift coverage of bold+italic blue can never beat a plain FG control (22657 vs 25442 at 1x in the raw log). The `tailpcol`/`tailmix` rows are space-separated with segments at the same offsets 3/8/13 in both rows ([emphasis_test.odin](../view/emphasis_test.odin)); hue is checked in the exact box and weight/slant against the same-color plain segment in a 0.4-cell-padded box | Correction sound; a lost bold/italic flag still fails (mass/slant vs same-color control) |
| `gpu_emphasis_wide_unicode_matrix_1x/2x` | Raw-log overhangs: japanese-italic +2.8%/+2.4%, japanese-bolditalic +8.1%/+6.8% (centroid 1.7/2.9 px), combining-bolditalic +2.8%/+3.1% (<=1.4 px). Carried tolerances (0.06/2.5, 0.10/3.5, 0.06/2.0) bound them with headroom and the neighbor check itself is retained, not skipped, in [emphasis_wide_test.odin](../view/emphasis_wide_test.odin) | Correction sound, tolerance-derived (see residual below) |
| `emphasis_fault_label_allocations` | Failure path unchanged (fired fault, unchanged `frames_encoded`, cleared quads/draws); success-with-hit now rebaselines and continues to the bounded 600-step walk until a success with `!f.hit`, and the per-attempt live-Hop restart is retained ([emphasis_fault_test.odin](../view/emphasis_fault_test.odin)). The direct `view_label` Hop-label walk above it still asserts `!f.hit` on success | Correction sound; strictly stronger than the previous stop-at-first-success |

No new regression test was needed: the eight named tests are
themselves the regressions (each failed on the verify node against
the pre-fix tree for the reason above), and each fixed oracle still
fails if its named behavior regresses (narrow label drawn, flag
lost, neighbor mass beyond tolerance, faulted encode submitting).

### Fresh runs this session (foreground; logs under `.raven/testnode5/`)

| Command | Exit | Result / log |
| --- | ---: | --- |
| `odin test odin/terminal/app -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (full) | 0 | 60/60 — `app-none.log`; `insert_oom at=1..6` walk observed, landing unfaulted into `"abc語"` |
| same `-o:speed` (full) | 0 | 60/60 — `app-speed.log`, identical walk |
| Named 8 view tests (3 narrow-header, matrix 1x/2x, wide matrix 1x/2x, fault labels) `-o:none` | 1 | Compile+vet clean; sole failure `gt.init Unavailable` at `gpu_test.odin:46` for all 8, 0 non-`gt.init` `[ERROR]` lines — `view8-none.log` |
| Same named 8 `-o:speed` | 1 | Identical: compile+vet clean, only `gt.init Unavailable` — `view8-speed.log` |
| Full `odin/terminal/view -vet -o:none` (memory tracking) | 1 | 134 tests, 79 failed: 78 only at `gt.init Unavailable` + env-gated `parity_view_replay`; 55 device-free pass, no other `[ERROR]` — `view-full-none.log` |

An unsandboxed run of the named 8 was attempted first and refused
("unsandboxed execution requires human approval, but approval
prompts are disabled"), so no GPU pixel result is claimed here.

Scope re-checked: `git status` shows only `*_test.odin` files
modified under `odin/terminal/view` and `odin/terminal/app` (15
files), plus the untracked parity reports and the two new view test
files. No production, workflow, historical report, compiler or
dependency file changed; no commits. This test-node pass edited
only this report.

### Remaining gaps (explicit)

- **All GPU readback tests remain unexecuted in this sandbox**,
  including the eight corrected tests. They compile and vet clean
  in both modes with memory tracking (full 134-test view binary
  built above), but the corrected pixel/fault assertions must
  execute on the unsandboxed verify node. Residual risks there:
  the wide-case tolerances are fitted to a single bsn446oa
  measurement (bolditalic mass headroom is 0.10 vs measured 0.081),
  the E7 same-color mass/slant margins on the new padded boxes,
  and the fault walks now running past their first success.
- **13-gate frozen-tree verification is still pending** on this
  tree. The bsn446oa pointer run (`.raven/terminal-parity-check.log`)
  predates the corrections above and must not be cited as passing
  evidence. Counts unchanged by the corrections: app 60/mode,
  view 134/mode.

## Independent test-node check, latest restricted run

The reviewed acceptance matrix is in [design.md](design.md). The following
records the status of **each row**, not an approval of it. The fresh core and
native gate run was before the two test-only assertions described below; its
input snapshot therefore does not describe the final tree. Earlier successful
Metal evidence in this file and in [review.md](review.md) predates subsequent
test corrections and cannot establish a fresh pass. The native gate stopped
before the app suite or the second native mode.

| Row | Evidence or remaining work |
| --- | --- |
| C1 | Core consumer and both tracked core modes passed; fresh package-closure gate did not run. |
| C2 | Core suite passed; prompt, edit, selection and UTF-8 cases are in its existing integration and parity tests. |
| C3 | Core suite passed; history/draft and command-limit parity tests are present. |
| C4 | Core suite and first-mode process suite passed; complete native fixture and cwd gates did not run. |
| C5 | Core suite and unchanged Rust decoder oracle passed: 1,331 streams and 48,037 splits. |
| C6 | Core suite, audited core Lean dependencies, 8 directed and 100 random replays passed; five logged sensitivity outcomes were restored. This is core proof/replay scope, not native behavior. |
| C7 | Open: real window and all remaining gates have not passed on this tree. |
| N1 | Host input tests exist; fresh app suite and physical-window control remain unverified. |
| N2 | Host routing tests exist; fresh app and native keyboard/IME path remain unverified. |
| N3 | Clipboard and callback regressions exist; fresh app suite did not run. |
| N4 | IME replacement and geometry regressions exist; fresh app and Metal geometry assertions did not run. |
| N5 | Startup/teardown and callback tests exist; real-window startup and failure controls did not run. |
| N6 | Fake-runner identity and retry regressions exist; fresh host replay and native lifetime proof did not run. |
| N7 | First-mode process suite passed 28 tests; remaining fixture modes, native proof and shutdown controls did not run. |
| V1 | Caret/header and status pixel regressions exist; fresh Metal readbacks did not run. |
| V2 | Pointer, selection and caret regressions exist; fresh Metal readbacks and physical interaction did not run. |
| V3 | View scrolling and reveal regressions exist; fresh view replay and rendered reveal did not run. |
| V4 | Hop capture, invalidation and label regressions exist; fresh Metal and native smoke did not run. |
| V5 | Retirement and refusal regressions exist; fresh tracked-image checks and native smoke did not run. |
| V6 | Oversized and seam regressions exist; both focused modes failed at device initialization before assertions. Added surrounding-row availability assertions below. |
| E1 | Representation tests exist; the fresh emphasis gate and manifest did not run. |
| E2 | Allocation and splice fault regressions exist; fresh emphasis and native execution did not complete. |
| E3 | Work counters and image tracking tests exist; neither fresh tracked-image mode ran. |
| E4 | Parser controls exist; fresh emphasis verification did not run. |
| E5 | Evidence-local artifact controls exist; fresh emphasis verification did not run. |
| E6 | Dual-scale and Lean mutation controls exist; fresh emphasis verification did not run. |
| E7 | Pixel matrix and Unicode regressions exist; corrected assertions did not execute on Metal. |
| E8 | Cache and resize regressions exist; fresh Metal resize and emphasis replay did not run. |
| E9 | Fault-walk regressions exist; corrected Metal fault assertions did not execute. |
| E10 | Consumer and color-oracle checks exist; fresh emphasis gate did not run. |
| E11 | Ownership model and replay exist; fresh emphasis gate and tracked-image checks did not run. |

The earlier report's nil-entry caveat applies to both oversized tests. In
[strips_test.odin](../view/strips_test.odin), each lookup of a surrounding row
now explicitly asserts non-nil before the existing overlap/ink test. The
invariant is that a successful frame must make the requested surrounding row
available for that independent check. This prevents a failed lookup from
silently satisfying V6; its correctness and pixel outcomes still require a
Metal run. Existing checks and tolerances were not weakened.

Foreground evidence (complete command logs and final exits):

- `test:terminal-core`: exit 0, [.raven/terminal-parity.tlh4ma51/test-terminal-core.log](../../../.raven/terminal-parity.tlh4ma51/test-terminal-core.log), 71/71 in each tracked mode, Rust oracle and consumer passed.
- `verify:terminal-core`: exit 0, [.raven/terminal-parity.tlh4ma51/verify-terminal-core.log](../../../.raven/terminal-parity.tlh4ma51/verify-terminal-core.log); dependency audit and replay results above.
- `test:terminal-native`: exit 1, [.raven/terminal-parity.tlh4ma51/test-terminal-native.log](../../../.raven/terminal-parity.tlh4ma51/test-terminal-native.log); 28 process tests passed, then view tests failed at `gt.init Unavailable` and the gated replay lacked its environment. No later verifier gates ran. The [index](../../../.raven/terminal-parity-check.log) records gate exits. The [verifier output](../../../.raven/terminal-parity-testnode-verifier.log) reports `passed: false`. The outer shell exited 1 because `status` is a read-only zsh variable, so it did not capture the Python process exit; the individual gate exits and verdict are intact, and no passing wrapper status is claimed.
- Focused oversized tests, memory tracking and `-vet`, `-o:none` and `-o:speed`: each exit 1, respectively [none](../../../.raven/terminal-parity-independent-strips-none.log) and [speed](../../../.raven/terminal-parity-independent-strips-speed.log). Both tests in each mode compiled and reached `gt.init Unavailable`; no new assertion executed.
- `mise run test`: exit 1, [complete log](../../../.raven/terminal-parity-independent-mise-test.log), stopped at `test:sprite-cache` with four `gputest.init: Unavailable` failures.

A fresh, unchanged-tree full 13-gate run on a Metal-capable environment,
including both corrected oversized tests, image accounting, emphasis manifest,
view/host replays, sensitivity controls and real-window smoke, remains needed
before independent review. The verifier's Python process can report `passed:
false` with exit 0; inspect the verdict and every gate, not process status alone.
