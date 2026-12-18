# Terminal parity — implementation report (post-review revision)

This revision addresses the rejection in [review.md](review.md) (`approved: false`
on frozen commit `1d036c8`, evidence `.raven/terminal-parity.p1nw71xg/`). The prior
13-gate verification, P2/P3/P4 evidence, E3 tracked-image closure, `2x`
`vim_prompt_header` pixels and the historical scope reconciliation from that run
remain valid and are not re-litigated here. The three substantive blockers were
acceptance-test/oracle gaps, not production defects found by this pass: every new
test below exercises existing production paths, and no production file changed.
All edits are test files under `odin/terminal/view` and `odin/terminal/app` plus
this report and [tests.md](tests.md). No commits; no dependency, compiler,
workflow or submodule changes.

## Finding closure

### 1. V1/V2 rendered caret/header and V6 oversized rows

**Real shaped caret readbacks.** New
[parity_caret_pixels_test.odin](../view/parity_caret_pixels_test.odin)
(`parity_caret_pixels_1x/2x`, `parity_caret_rtl_shaped_1x/2x`) renders aligned
focused-vs-blurred frames at 1x and 2x for every caret shape on both row roles:
Bar (Insert) at prompt EOL and over prompt and transcript glyphs, Block
(Normal) on a transcript glyph (red stem visible over the violet block), on
the prompt glyph (prompt-tint stem over the block asserted as pixels inside
the block box), at prompt and transcript EOL, and over a real shaped
combining cluster (`e` + U+0301 in the prompt tail, cluster width measured
from `text.line_stops`); Underline (Operator-Pending) on prompt and
transcript glyphs and at prompt EOL, with no cyan in the top half of the row
(Replace shares the same paint case but has no entry key in this baseline —
see the test comment); and Visual selection genuinely under the Block caret
(directed selection reversed so the head glyph lies inside the selection
interval, with block fill asserted inside the selection box and selection
fill beside it). Blurred frames must contain zero caret pixels
(cyan for Bar/Underline, `BLOCK_CARET` for Block), untouched neighbor cells
beside the caret quad are compared focused-vs-blurred (blurred ink present,
changed pixels beyond the current-row tint delta bounded), every caret advance on the row is snapshotted
before blur and required identical after, and `outside_content == 0` on every
frame. The RTL cases shape a real Hebrew run on transcript and prompt rows:
stops inside the run are counted, `caret_at` anchors both logical ends at the
run's visual left edge with the stops spanning > 2 cells around that anchor,
the first glyph's cluster width comes from the shaped stops, and the Block
caret pass above runs at that glyph. The existing
synthetic `parity_caret_*_test.odin` helper tests are retained as pure-helper
coverage; the rendered equivalents now exist alongside them. The rendered
prompt/transcript ink-over-block checks also discharge the rendered half of
`parity_prompt_contrast_test.odin` / `parity_contrast_test.odin`, which remain
the independent WCAG constant checks.

**Header status pixels and intermediate clipping.** New
[parity_header_status_pixels_test.odin](../view/parity_header_status_pixels_test.odin)
(`parity_header_status_pixels_1x/2x`, `parity_header_intermediate_clip_1x/2x`):
idle control shows zero accent ink right of the mode badge; running and
cancelling show accent-ink pixels left of the Hop button with the status sprite
actually drawn that frame (`header_drawn` over `v.draws`); the intermediate
width is derived from the measured wide mode/hint label widths
(`min(PAD + mode_w + 30, 2*PAD + BUTTON_W - 4)`), keeps the button hidden,
draws the mode badge, leaks zero non-header-background pixels at or beyond the
right reserve, and clips hint ink below the wide render at the same width.
[parity_narrow_header_test.odin](../view/parity_narrow_header_test.odin) no
longer discards pixels in any of its four tests: the narrow running frame
asserts image width, header background, zero gold button pixels, and zero
accent pixels at or beyond the 90pt reserve boundary; the running,
cancelling and labels-with-space tests assert zero header ink at narrow
widths (5pt/20pt — suspended clear-only frames; see the retry section at
the end of this report) and accent/status ink with the label sprite
actually drawn at the 1200pt control.

**V6 oversized rows.** Appended to [strips_test.odin](../view/strips_test.odin):

- `oversized_ascii_command_64k` — exactly 65,536 prompt bytes (A/B/C runs with
  distinct first/middle/last samples). One rig shapes once and renders at 1x
  and 2x; the prompt entry must be sliced (`strips >= 1`, whole texture nil,
  every slot within `STRIP_BYTE_LIMIT` with a live texture); each sample is
  scrolled into view with ink present, its caret advance unchanged, the input
  still exactly 65,536 bytes, no ink outside the content clip, `text.hit_test`
  alignment at the sample caret and in-glyph, and surrounding-row ink gated
  on viewport overlap (baseline ink at scroll 0, zero when scrolled off);
  replacing the tail with short text recovers one whole sprite.
- `oversized_output_512k_colored_samples` — a 521,708-byte no-LF decoded row
  (2,500-glyph red/green/blue CJK sample segments separated by
  grapheme-cluster bulk, `vs16_cluster` in strips_test.odin — see Timing).
  One rig shapes once, renders both scales, scrolls each colored sample into
  sliced strips, checks its dominant channel, unchanged advance, hit_test
  alignment, and surrounding banner/prompt row ink under the same overlap
  gate, and a trimmed `clear` completion recovers a short document.
- `strip_styled_unicode_seam_matches_single_sprite` — styled (bold+italic+red)
  CJK/combining/Arabic-joining row: single-sprite reference at a 4,301pt
  viewport, forced slice latch, exact pixel equality in the seam band at 1x/2x.

**Over-budget hull refusal.** Appended to
[parity_strip_hull_test.odin](../view/parity_strip_hull_test.odin):
`parity_strip_hull_over_budget_refusal_real_line` shapes a real line
(Hebrew island + grapheme-cluster bulk + Hebrew island, 288,022 bytes), verifies
`strip_hull` spans both islands by more than `STRIP_BYTE_LIMIT`, then calls the
real `build_strip` over the full width and requires refusal with the slot
untouched (no raster, no upload, zeroed `from/to/pen_x`).

### 2. Emphasis E7–E9

**E7 matrix** — appended to [emphasis_test.odin](../view/emphasis_test.odin)
(`gpu_emphasis_matrix_1x/2x`, prints `emphasis_e7_*` lines with boxes, masses,
slants, deltas and tolerances): adjacent distinct red/green/blue segments keep
their own dominant channel; equal-color alternating bold/plain pairs (bold
heavier by >2%, plain gaps matching the control within 15%); SGR 22 resets bold
only (reset half within 15% of plain mass); SGR 23 resets italic only (slant
delta ≥ 0.5 logical pt); blink off hides only the blinking row, reshapes
exactly one row, leaves the plain row within 2%, and restores on blink-on;
concealed+underline+strike has zero ink including below the glyph band while
the unconcealed decorated row keeps decoration ink; a bold+italic span crossing
LF styles the continuation row (mass and slant vs the plain control); canonical
`text.hit_test` round trips at every distinct caret on plain and SGR-22 rows;
selection-only change adds zero shaping/raster/sprite work with selection fill
present; distinct colors mixed with bold/italic/bold+italic segments keep
their hue and gain weight/slant; blink-off with underline+strike
(`\x1b[5;4;9m`) hides glyphs and decorations and reshapes exactly the two
blink rows; italic overhang extent and mass are invariant under an actual
24pt horizontal scroll on a 90-glyph row wider than the viewport
(`scroll_x` asserted to survive encode, box shift asserted) within 1 device px.

**E7 Unicode breadth** — appended to
[emphasis_wide_test.odin](../view/emphasis_wide_test.odin)
(`gpu_emphasis_wide_unicode_matrix_1x/2x`): variation-selector, ZWJ-emoji,
joining Arabic (ink asserted), mark-only collapse (positions/bounds), tab and
control-replacement samples, each paired plain-vs-bold with neighbor mass/
centroid, caret-position and clip assertions from the existing wide harness;
plus italic-only (slant, not weight) and bold+italic (both) cases on wide
Japanese and decomposed combining sequences.

**E8 cache** — appended to [emphasis_cache_test.odin](../view/emphasis_cache_test.odin):

- `admission_bound_pre_resize_and_shrink_at_17` (device-free): zero visible rows
  bind at exactly 17; after shrinking from 18 entries to the 17 bound with the
  retire slot full, `view_admit` refuses and all owners are retained; one
  settled collect frees exactly one eviction; growth stays refused at the bound
  until a collect drops the cache to 16.
- `blinking_clear_refusal_collects_only_on_settled_snapshot` (device-free):
  long-to-short release under pin refusal retains both blinking owners invalid
  with `view_has_blink == false`; an unsettled snapshot collects zero; settled
  passes release exactly one owner per freed slot (3 retirements total).
- `emphasis_independent_pixel_dimension_resize` (GPU): `pixel_w`-only then
  `pixel_h`-only device changes at stable logical metrics each encode, with
  metrics recorded on the view after each resize, then recovery at 1x. Each
  asymmetric step asserts the effective scale (`{2,1}` then `{2,2}` then
  `{1,1}`), positive `sprites_retired`/`sprites_made` deltas with
  `rows_shaped` unchanged, and cache occupancy within the admission bound.
- `emphasis_unrelated_append_keeps_rows_warm` (GPU): appending prompt text
  keeps all four transcript entries identical with at most one sprite/reshaped
  row (the prompt row).

**E9 fault injection** — appended to [emphasis_fault_test.odin](../view/emphasis_fault_test.odin):

- `emphasis_fault_live_ime_concat`: with a live mark, faulting the checked
  row-source concatenation refuses with core tail/revision/selection untouched;
  retry joins the live text through the real cache path and cancel still works.
- `emphasis_fault_encode_allocations_submit_nothing_partial`: countdown walk
  over cold encodes on the real Metal target with minimal container
  capacities installed so one encode genuinely grows the cache map, labels
  map and quads/draws storage; the cache is released+collected before every
  attempt (clean cold reset), every failure is a fired fault with
  `frames_encoded` unchanged and both quads/draws cleared, the succeeding
  attempt asserts the fault never fired, growth past the installed
  capacities is asserted, and retained cache entries are coherent.
  `emphasis_fault_encode_exceeds_factory_capacities` separately proves one
  tall encode exceeds the factory capacities (cache >64 entries, quads
  >256, draws >128) with 160 rows of eight ANSI-background segments.
- `emphasis_fault_label_allocations`: distinct Hop-slot labels first grow
  the labels map past its factory capacity of 16; a `view_label` countdown
  walk over a new Hop label fails nil with the map size unchanged and
  succeeds unfaulted; a live Hop encode walk (hop_prepare digit-label
  allocation) rejects whole frames and recaptures cleanly with badges
  drawn; a header mode change under the same walk rejects whole frames
  with zero partial submission, then encodes.
- `emphasis_fault_composite_rejection`: unready painter at encode time on a
  fully warm frame fails with `Frame_Failure.Encode`, one rejection counted,
  no encoded frame, lists cleared; restoring the painter recovers.
- `emphasis_fault_pin_refusal_precedes_raster`: with the retire list full,
  `entry_ensure_sprites` refuses before any raster/upload counter moves
  (`Frame_Failure.Retained`); after a settled collect the same entry
  rasterizes exactly once.

### 3. Weak view/app oracles

**IME range** — appended to [parity_ime_range_test.odin](../view/parity_ime_range_test.odin):
`parity_ime_geometry_multibyte_and_screen_faults` (1x and 2x on fresh rigs)
probes `proj_caret`/`proj_hit` at every scalar boundary of a multibyte tail —
monotone x, collapsed rects, exact hit round trips, range widths equal to
shaped advances within 1pt, 2x width within 1pt of 1x (logical invariance),
mid-emoji ranges refused, refusing and NaN screen converters failing both
probes closed, and recovery after clearing them.
`parity_ime_composing_geometry_and_reject_count` resolves the marked range
against the live spliced source, round-trips its hit, and requires an invalid
commit to increment `proj.rejects` by exactly one with dirty+pending-cancel.
`parity_ime_mark_oom_rolls_back` faults the mark-path live allocation through
the view allocator: previous live bytes (empty), core, revision and selection
are preserved, flush resyncs, and the identical mark then publishes.

**Mark reveal** — appended to [parity_mark_reveal_test.odin](../view/parity_mark_reveal_test.odin):
`parity_mark_reveal_rendered_1x/2x` scrolls the prompt out, marks, and requires
the next real frame to bring the prompt row back into `[first, end)` with the
preedit underline painted inside the content clip; core revision/input
unchanged. `parity_hop_invalidated_by_horizontal_reveal_1x/2x` starts a real
Hop capture while `scroll_x == hop_scroll == 0` with the caret off-screen
right (snapshot asserted live, scroll unmoved), then sets only
`reveal_x`: the revealing frame's own `reveal_x` must move `scroll_x` into
the caret-visible range, reject, end Hop (owner no longer Hop), and the
following frame encodes cleanly with zero badge pixels and `scroll_x > 0`.

**App** — appended to the named app parity files, all through real
callback/runner paths. The pre-existing field-mutation tests were also
converted where a real path exists:
[parity_text_ingress_test.odin](../app/parity_text_ingress_test.odin)'s
pending-cancel tests now inject `view_proj_cancel` from the view allocator
during a genuine IME mark hook (the allocation inside `proj_changed`, with
`in_hook > 0` genuinely held), instead of setting `in_hook` by hand;
`parity_commands_reject_callback_reentry` now nests commands/teardown
inside a real clipboard write (in_command) and inside runner start during a
fresh Return dispatch (in_key);
`parity_teardown_waits_for_command` observes the refusal from inside a
real Copy callback; `parity_failed_host_does_not_retry` builds a real held
envelope with four counted OOM retries and proves the count freezes once
the host fails. The one remaining direct record installation is the
wrong-kind refusal in [parity_identity_test.odin](../app/parity_identity_test.odin),
documented there as a defensive invariant that dispatch (fresh serial per
request) cannot produce. The trace driver's enter/leave depth operations
remain model-driven by design (P2 replay).

- [parity_ime_replacement_test.odin](../app/parity_ime_replacement_test.odin):
  `parity_ime_insert_over_active_mark` (exactly one guarded commit, marked
  bytes never in the core), `parity_ime_insert_stale_blur_and_invalid`
  (out-of-range replacement, LF/NUL/malformed payloads, blurred commit —
  the invalid-payload case is flushed to a clean valid projection first so
  the blur alone dirties it; core bytes/revision preserved, projection
  resyncs on flush, next commit lands), `parity_ime_insert_oom_preserves_core`
  (fault-armed IME session allocator through `host_init`, retry commits),
  `parity_ime_insert_text_oom_preserves_core` (allocations faulted directly
  inside `ime.insert_text`: session-accepts/hook-refuses attempts leave the
  core byte-identical and resync, the unfaulted attempt lands).
- [parity_clipboard_test.odin](../app/parity_clipboard_test.odin):
  `parity_crossing_cut_zero_writes` (mem writes counter and sentinel data
  unchanged for a prompt-crossing cut) and
  `parity_failed_clipboard_write_preserves_document` (`fail_write` for Copy
  and Cut: document bytes, revision, selection and prior clipboard data all
  preserved, zero copies/cuts counted).
- [parity_identity_test.odin](../app/parity_identity_test.odin):
  `parity_held_retry_exhaustion_fails_closed` drives the real fake-runner
  envelope with the first allocation faulted on every attempt (re-armed per
  service): the envelope is retained with zero releases, attempts
  1..64 retry, the 65th (`MAX_HELD_FAILS + 1`) fails the host closed, further
  services are inert, and close/teardown releases the held envelope.

### 4. Timing constraint discovered (no production change)

`text.line_init` is quadratic in caret stops (one
`CTLineGetOffsetForStringIndex` walk per stop in Gekko's `build_stops`,
outside the editable scope). Measured this session at `-o:speed` with Menlo
13: 65,536 ASCII glyphs shape in 77s once (the 64 KiB command test shapes
once and reuses the line across scales/scrolls); 30,000 CJK glyphs take 17s,
so the originally drafted 174k-glyph 512 KiB row would need ~10 minutes per
shape per mode and the 88k-glyph hull line took 608s — together far beyond
the verify gate's 1200s budget for `test:terminal-native` (both modes,
serial). The oversized tests therefore carry their bulk as extended
grapheme clusters (`vs16_cluster`: one base letter + 20,800 variation
selectors = 62,401 document bytes in a single caret-stop interval of ~1
cell advance). The rows, decoded bytes, strip slicing, hull computation and
refusals are all exercised on the real production paths; only the shaping
stop count differs from a glyph-per-stop row. Measured on the final
construction (device-free probe through session completion, layout and
shaping): 521,708-byte row, layout 0.11s, full shape 5.4s (7,509 stops,
97,562pt advance), sample hull slices ≤124,901 bytes shaping in <1s each;
the hull refusal test runs in 1.2s (was 608s). No production change was made
to Gekko shaping, and no change to the coordinator's gate deadlines is
required.

## Verification evidence (this session)

Commands were run in the foreground. This session's shell sandbox cannot create
a Metal device (`gt.init` returns `Unavailable` — the pre-existing
`gpu_scene_1x` fails identically here), so GPU readback tests are
compile-verified here and must be executed by the unsandboxed verify node;
device-free subsets and the full app suite were executed.

| Check | Result |
| --- | --- |
| `odin test odin/terminal/app` (full, `-vet`, memory tracking, fail-on-bad-memory) `-o:none` | 60/60 pass, log `.raven/parity-fix1/app-none.log` |
| same, `-o:speed` | 60/60 pass, log `.raven/parity-fix1/app-speed.log` |
| converted ingress/reentry/identity tests named run | 5/5 pass (after fixing Copy's documented `false` return and dispatch's synchronous rejection application, both read from production) |
| view device-free subset (16 named: new E8×2, hull×3, IME mark-OOM, admission/retire/caret/mark existing), `-o:none` and `-o:speed` | 16/16 pass each, logs `.raven/finalcheck/view-devfree-{none,speed}.log` |
| view + app compile (`-vet`, both modes via the runs above) | clean — every new GPU test compiles and vets in both modes |
| full view suite in sandbox | GPU readback tests fail at `gt.init Unavailable` in this sandbox, pre-existing `gpu_scene_1x` identically; they must execute on the verify node |
| hull refusal real-line test at `-o:speed` | 1/1 pass in 1.2s (cluster-bulk construction), exit 0 |
| 512 KiB construction probe (session completion + layout + shaping + hulls, device-free, temporary test since removed) | decoded row 521,708 bytes; shape 5.4s; sample hulls ≤124,901 bytes < `STRIP_BYTE_LIMIT` |

A final inspection pass over the new GPU tests (which cannot execute in
this sandbox) fixed five defects found by reading against production:
the RTL caret assertion direction (byte-ordered stops move left in RTL
runs), the E7 color-segment channel assertion, the wide control-sample
case (BEL and NEL never reach a row; U+2028 survives and displays as U+FFFD),
a mid-emoji IME range that was actually a valid boundary, the
`parity_status_drawn` map-iteration pointer comparison, and a
pre-existing emphasis work test whose needle loop had been narrowed to a
string absent from its fixture (restored to `ROW_NEEDLES`).

No production behavior changed, so the frozen 13-gate evidence on `1d036c8`
(P1 proofs, P2/P3 replays and sensitivity, P4 full suite, E3 tracked images,
smoke, package closure) is unaffected except that the view/app test counts
grow: app 53 → 60 per mode; view gains the tests enumerated in tests.md.
Re-verification on one frozen tree remains the verify node's job; this report
does not claim a green 13-gate run.

## Retry corrections after verify run `.raven/terminal-parity.792i7x5h/`

The unsandboxed verify run on this tree executed the new GPU tests and
failed 8 of 133 view tests (`test:terminal-native` exit 1; complete log
`.raven/terminal-parity.792i7x5h/test-terminal-native.log`). All eight
were test defects, traced below; no production file changed. Detail in
[tests.md](tests.md) ("Implement retry corrections").

- E7 color segments: the locate needle matched the alternating-flags row;
  now the full 12-glyph needle, with argmax channel counting sized to the
  Nord palette gaps in `sgr.odin` (green G−R is only 27).
- Blink restore: measured through a row entry freed by the blink-off
  rebuild; the test now re-locates after each toggle.
- Cross-LF slant: continuation sample now mirrors the base italic control
  (`xx ` prefix, 12 glyphs from byte 3).
- Wide joining-Arabic: `span_box` collapses for RTL runs because
  `caret_at` anchors both ends at the left edge; the sample box falls back
  to the shaped stops' extent.
- Wide control sample: U+0085 is dropped by the decoder as a C1 control;
  the sample is now U+2028, which the decoder emits and layout displays
  as U+FFFD.
- RTL caret: assert Gekko's left-edge anchoring and the stops span,
  instead of a decreasing-caret assumption the shaped line does not have.
- 512 KiB row: length bound arithmetic corrected (521,728 raw bytes) and
  the green predicate lowered inside the palette's actual G−R gap.
- Live-IME fault test: free the retry's owned joined source (the 20B leak).

Fresh evidence this session (sandbox; Metal unavailable here, so GPU
readbacks are compile/vet-verified in both modes and must re-execute on
the verify node): app suite 59/59 in both modes
(`.raven/parity-fix2/app-{none,speed}.log`, exit 0); fixed GPU tests
compile and vet clean at `-o:none` and `-o:speed` with memory tracking,
failing only at `gt.init Unavailable`
(`.raven/parity-fix2/compile2.log`); full view suite shows no non-GPU
failure besides the environment-gated replay test
(`.raven/parity-fix2/devfree-{none,speed}.log`).

## Retry corrections after review `.raven/terminal-parity.o2jsmj4h/`

The frozen 13-gate run passed every gate, but independent inspection
rejected three masked/no-op oracles and the remaining E7–E9 and V1/V2/V6
gaps listed in [review.md](review.md). All are test defects; no
production file changed. Corrections, by required action:

1. **No-op oracles fixed.**
   - E7 overhang: a new 90-glyph italic row wider than the viewport;
     `scroll_x == 24` is asserted to survive encode, the scrolled box
     shift is asserted (`sb.l < base_box.l`, ≈24pt·scale), and extent/mass
     invariance is compared across the real scroll (no reset before locate).
   - Hop reveal: Hop now starts at `scroll_x == hop_scroll == 0` with the
     caret off-screen right; the snapshot is asserted live entering the
     revealing frame and only `reveal_x` is set — `reveal_x` itself must
     move `scroll_x` (asserted, caret ends inside the view) to invalidate.
   - Blurred IME commit: the projection is flushed and asserted valid
     (clean, non-dirty) after the invalid-payload case and before blur, so
     the blur alone dirties it; `parity_ime_insert_text_oom_preserves_core`
     faults `ime.insert_text` directly (walk logged in the test log:
     countdowns 1–3 session-allocation refusals, 4–5 hook refusals with
     dirty+pending, 6 lands unfaulted; core byte-identical throughout).
2. **E7–E9 gaps closed.** E9 encode walk installs minimal capacities so a
   cold encode grows the cache/labels maps and quads/draws storage, resets
   the cache (release + settled collect) before every attempt, and asserts
   `!hit` on success plus actual growth; a tall 160-row encode proves the
   factory capacities are exceeded (cache >64, quads >256, draws >128);
   Hop-slot labels grow the labels map past 16 and a live Hop encode walk
   faults digit-label allocation paths with clean recapture. E8 resize
   asserts scale `{2,1}`/`{2,2}`, sprite retire/rebuild deltas with zero
   reshapes, and occupancy within the admission bound per step. E7 adds
   color+bold/italic/bold+italic segments, blink-off with
   underline+strike, and italic/bold+italic wide cases (Japanese and
   combining; Gekko applies synthetic shear in its rasterizer, so slant
   is font-independent).
3. **V1/V2/V6 gaps closed.** Prompt-tint stem over Block is now pixel-
   asserted inside the block box; Visual selection is reversed so the
   head lies inside the selection interval (block fill asserted within
   the selection box); untouched neighbor cells are compared
   focused-vs-blurred in `check_caret_case` (tint-delta-bounded changed
   pixels, blurred ink present); Bar and Underline on transcript glyphs
   and Block at transcript EOL are covered. All four narrow-header tests
   assert rendered pixels. Oversized-row tests assert surrounding-row ink
   gated on viewport overlap (baseline at scroll 0; short rows are
   legitimately off-screen at extreme sample scrolls) and `text.hit_test`
   alignment at each sample caret and in-glyph.

Fresh evidence this session (foreground; sandbox has no Metal device, so
GPU readbacks are compile/vet-verified in both modes here and must
re-execute on the verify node): full app suite **60/60 in both modes**
(`.raven/parity-fix1/app-{none,speed}.log`, exit 0 — the new
`insert_text` OOM walk and the resynced blur case run causally there);
full view suite at `-o:none` shows no failure besides `gt.init
Unavailable` (sandbox GPU) and the environment-gated replay test
(`.raven/parity-fix1/view-none.log`); view compiles/vets clean in both
modes with memory tracking (`.raven/parity-fix1/view-check2.log`,
`.raven/parity-fix1/view-speed-check.log`). Test counts grow by one app
test (`parity_ime_insert_text_oom_preserves_core`) and one view test
(`emphasis_fault_encode_exceeds_factory_capacities`); the 13-gate frozen
verification remains the verify node's job and is not claimed here.

## Retry corrections after verify run `.raven/terminal-parity.bsn446oa/`

That run (all 13 gates; `test:terminal-native` exit 1) failed 8 of 134
view tests on the review-fix tree above. All eight were test-oracle
defects in the newly added tests, traced from the raw log; no
production file changed.

- **Narrow header (3 tests).** At widths 5/20 pt the content rect is
  invalid (`width <= 2*PAD`), so production encodes a suspended
  clear-only BG frame and never reaches `paint_header`; the new
  oracle wrongly expected pure `HEADER_BG` pixels (full-band "ink"
  170/680/2720 px, accent 0). `narrow_header_ink` now counts pixels
  that are neither `HEADER_BG` nor `BG`, which is 0 for the suspended
  frame and > 0 at the wide control — still a rendered-pixel
  assertion in all four tests.
- **E7 color×flags (matrix 1x/2x).** The bold+italic blue segment was
  compared against a plain FG control: coverage is red-channel lift,
  and blue ink (#81a1c1, R 129) can never outweigh FG (R 216) even
  emboldened; its exact (unpadded) box also clipped italic overhang
  at the adjacent segments. The plain-color and color+flag rows are
  now space-separated (`tailpcol`/`tailmix`, offsets 3/8/13) and each
  flagged segment is compared with the same-color plain segment in a
  padded box (0.4-cell pad, as in the base `sample_box`): hue in the
  exact box, weight/slant versus the same-color control.
- **Wide italic/bold+italic neighbours (unicode matrix 1x/2x).**
  Italic shear of the styled wide/combining sample legitimately
  overhangs into the following tail box (measured: japanese-italic
  tail mass +2.8%/+2.4%, japanese-bolditalic +8.1%/+6.8% with
  centroid shifts 1.7/2.9 device px, combining-bolditalic
  +2.8%/+3.1%, <=1.4 px). Those three cases now carry measured
  `neighbor_tol_pct`/`centroid_tol` values (0.06/2.5, 0.10/3.5,
  0.06/2.0) instead of the 2%/1px default, documented inline.
- **Fault label walks (`emphasis_fault_label_allocations`).** The Hop
  walk succeeded at countdown 16 and the header walk at countdown 1
  while `f.hit` was set: the fault fired in a tolerated post-encode
  allocation (eviction after the composite), so the frame encoded
  whole. Both walks now treat success-with-hit as "countdown not yet
  past every faultable allocation" — rebaseline `frames_encoded`
  and keep walking until a success with `!f.hit`; failures still
  require a fired fault, unchanged `frames_encoded`, and cleared
  quads/draws.

Evidence this session (foreground; sandbox has no Metal device, so
GPU readbacks again compile/vet here and must re-execute on the
verify node): named 8-test run builds and vets clean in both modes,
failing only at `gt.init Unavailable`
(`.raven/parity-fix3/view-retry-none.log`); full app suite 60/60 in
both modes (`.raven/parity-fix3/app-{none,speed}.log`, exit 0). No
13-gate run is claimed here.

## Implementation retry verification in restricted environment

A fresh foreground verifier run used `ODIN_BUILD_ROOT=/private/tmp/terminal-parity-builds` and a private run directory for `TMPDIR`, `TMP`, and `TEMP`. Its complete index is `.raven/terminal-parity-check.log`, with evidence under `.raven/terminal-parity.g7aifx1e/`. `test:terminal-core` exited 0 (71 tests in each mode, Rust oracle 1,331 streams and 48,037 splits); `verify:terminal-core` exited 0 (audited Lean dependencies, 8 directed and 100 randomized replays, and clean/mutant/restored controls). `test:terminal-native` exited 1: the Metal test device was unavailable (`gt.init Unavailable`), and the environment-gated view replay also failed initialization. No later gate ran. The verifier process itself exited 0 while printing `passed: false`; callers must inspect the verdict and index, not its process exit alone. The complete wrapper output is `.raven/terminal-parity-implement-verifier.log`.

The required standalone `mise run test` exited 1 at `test:sprite-cache`: four native tests could not initialize the GPU (`gputest.init: Unavailable`). Its complete log including exit status is `.raven/terminal-parity-implement-mise-test.log`. These failures do not establish a production regression, but they leave the current corrected pixel oracles, native smoke, remaining replay and sensitivity gates, and full suite unverified. The prior successful Metal run predates the latest test edits and cannot close them. Fresh frozen-tree verification on a Metal-capable environment and independent review remain required.
