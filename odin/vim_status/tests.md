# Test-node increment after comm-000333 (native duplicate + mutations timeout; desktop rerun pending)

Re-reviewed the implement handoff against the last verify audit
(`.raven/vim-status.1l2att0v/`: lean/vectors/quint/replay/debug/speed/
deps/editor 0, native 1, mutations 124 at the 900s cap). Re-hashing
that audit's `report.json` fingerprints against the current tree shows
exactly five changed inputs: `odin/mac/vim_status_pixels_test.odin`
(`theme.pending_text = shared` at line 508), `odin/vim_status/check.py`
(mutations timeout 1500s), `odin/vim_status/mutation_check.py`
(`-o:none` smoke builds, flushed progress), `odin/vim_status/test_check.py`
(1500s assertion), and `implementation.md`. No production file changed,
so no mutant fragment, oracle test, count, witness, or gate moved.

Both root causes re-verified from source and the 1l2att0v artifacts:

- **Duplicate sharing:** `default_theme()` (`theme.odin:12-15`) has
  `text=.90`, `message_text=.80`, `pending_text=.90`. The test overrode
  `text`/`message_text` to the shared `.42` but left `pending_text=.90`,
  so the Pending run's cache key (color included, `presenter.odin:131`)
  differed from the Body run's `.42` and could not share — exactly the
  desktop's 3 uploads / 3 valid / 1 hit / 3 misses. Setting
  `pending_text = shared` makes the stated all-same-color intent hold;
  the 2/2/2/2 expectation is unchanged and no check was weakened.
- **Mutations timeout:** the 1l2att0v work tree holds passing unit
  baseline/restored logs, both editor-mutant smoke logs carrying their
  expected fragments (`encode failed`;
  `the completed frame emitted no visible status quads`), passing pixel
  baseline/restored logs, and the pixel mutant killed by
  `bottom row carries the theme background` — but only `unit-baseline.log`
  in the final phase, i.e. the stage died during the unit-mutant build.
  The stage log lost every marker because buffered stdout was discarded
  on the 900s kill; the flush change preserves them now.

Review note on `-o:none` for the mutation smoke builds: neither editor
mutant is optimization-sensitive (both are killed by logic-level smoke
assertions, and the pixel/unit phases already ran `-o:none`), the
shipping `-o:speed` smokes remain covered by the editor stage's mise
tasks, each isolated build keeps its 300s bound, and 1500s is stage
headroom rather than a hang mask. Accepted as harness-only.

Independent evidence in this node (`.raven/testnode-1l2att0v-fix/`,
seed 12345, fail-on-bad-memory, foreground, no Metal device here):
`test_check.py` 12 tests OK exit 0; package `odin/vim_status` 23/23 in
both `-o:none` and `-o:speed` exit 0; `odin check odin/mac -vet` exit 0.
The fixed duplicate pixel test compiles/vets clean under the exact
filtered native invocation and stops at `gputest.init: Unavailable`
before any assertion (exit 1, `dup-pixel.log`) — not a pass. Full
`mutation_check.py` rerun: exit 1, wall 198s, all 11 unit mutants
`MUTANT-KILLED` with named tests/fragments, `RESTORED-PASS`, and no
restored-copy hash mismatch; every mac-phase run now builds in ~7s at
`-o:none` (artifact timestamps) and fails only at device creation
(`no Metal device available` / `gputest.init: Unavailable` /
`no Metal renderer`), so no GPU-phase kill is claimed here.

Explicitly handed to the verify node (owns the long foreground run and
window activation): rerun fresh full `check.py` publication over the
frozen inputs — expected delta from 1l2att0v is the native pixel slice
11/11 with the duplicate test at 2/2/2/2 and the mutations stage
completing all 15 mutants within budget. No manifest is claimed here.

# Test-node increment after comm-000319 (Insert-Move scroll reset; desktop rerun pending)

Re-reviewed the implement handoff against the last verify audit
(`.raven/vim-status.jn3p6knk/`: lean/vectors/quint/replay/debug/speed/
deps/mutations/editor 0, native 1 on exactly
`test_native_vim_status_reveal_and_failed_key` — "expected
`engine_scroll_top` to be 0, got 645" at `hop_native_test.odin:1205`, in
both the 61-test `test:mac` run and the filtered 7-test host slice;
pixels 11/11, metalview 110/110, pass-hook 1/1 all passed there).
Re-hashing that audit's `report.json` fingerprints against the current
tree shows exactly two changed inputs: `odin/mac/hop_native_test.odin`
(after entering Insert via `i` at line 1194, the test now resets scroll
with `editor.engine_scroll_to(&h.eng, 0)` and asserts 0 at lines
1201-1202, because the `i` Move effect scrolls to the caret inside the
engine before suspension, so the suspended-insert assertion at line
1211 now isolates the host helper `reveal_after_edit`) and
`implementation.md`. No production file, driver gate, count, witness, or
mutant changed since the 9/10-stage audit — in particular every mutant
target fragment and its oracle test (including
`test_native_vim_status_equal_revision_damage`) is byte-identical to
the inputs whose mutations stage exited 0 in `jn3p6knk`, so no mutation
control was weakened or moved and none is re-claimed here beyond that
fingerprint equality. Inventories rechecked against the driver:
`MISSING` empty, 7 `HOST_TESTS`, 11 `PIXEL_TESTS`, pass-hook singleton,
package 23 / consumer 24, 11 Quint witnesses, 15 mutant names.

Independent evidence in this node (`.raven/testnode-reveal3/`, seed
12345, fail-on-bad-memory, foreground): `test_check.py` 8 OK exit 0;
package `odin/vim_status` 23/23 in both `-o:none` and `-o:speed`;
`odin check odin/mac -vet` exit 0; speed build of `odin/mac` exit 0.
The fixed reveal test compiles and vets clean under the exact filtered
host-slice invocation (`-define:ODIN_TEST_NAMES=main.test_native_vim_status_reveal_and_failed_key`)
and traps only at fixture creation (`no Metal renderer`, exit 133,
`reveal.log`) — this worker has no Metal device, so the assertion has
not executed here. The implement node's no-Metal probe
(`.raven/vim-status-probe.log`) separately showed selection alone leaves
scroll at 0, `i` scrolls (engine Move), `engine_scroll_to(0)` resets,
and `engine_apply_edit` (the suspended insert path) does not scroll.

Explicitly handed to the verify node (owns the long foreground run and
window activation): rerun full `check.py` publication over the frozen
inputs — expected delta is the native stage going 0 with the host slice
7/7. If the resume-reveal assertion still fails, its diagnostic at line
1216 prints scroll/viewport/head/line-count; if the suspended-insert
assertion at line 1211 fails instead, probe the
`host_sync_notify -> reveal_after_edit` path before touching production.
No manifest is claimed here.

# Test-node increment after comm-000316 (single-line IME reveal fix; desktop rerun pending)

Re-reviewed the latest implement handoff against the last verify audit
(`.raven/vim-status.hetta7z5/`: lean/vectors/quint/replay/debug/speed/
deps/mutations/editor 0, native 1 on exactly
`test_native_vim_status_reveal_and_failed_key`). Re-hashing that audit's
`report.json` fingerprints against the current tree shows exactly two
changed inputs: `odin/mac/hop_native_test.odin` (the reveal test now
loads a 40-line document via `engine_set_doc`, places the caret at the
end, resyncs, enters Insert, and inserts a single native `x` under
suspension — because the single-line Gekko IME session rejects the old
30-newline `insertText:`, replicated as `.Hard_Break` with the document
unchanged) and `implementation.md`. No production file, driver gate,
count, witness, or mutant changed since the 9/10-stage audit, so no
`check.py`/`mutation_check.py` edit was needed and nothing was weakened.
Inventories rechecked against the driver: `MISSING` empty, 7
`HOST_TESTS`, 11 `PIXEL_TESTS`, pass-hook singleton, package 23 /
consumer 24, 11 Quint witnesses, 15 mutant names (2+11+1+1 across the
four phases). The changed hunk touches only the reveal test; no mutant
fragment or oracle test (including
`test_native_vim_status_equal_revision_damage` in the same file) moved.

Independent evidence in this node (`.raven/testnode-reveal2/`, seed
12345, fail-on-bad-memory, foreground): the sync-layer probe
(`sync-probe.log`, exit 0) drives production `odin/mac/sync` without
Metal — `set_doc` 40 lines, Insert entered, resync, single native `x`
insert lands (`Edited`, doc len 201, caret 201), scroll stays 0 under
suspension and `engine_scroll_to_caret` scrolls 0 → 644 at a 176pt
viewport. This is the same sequence the fixed host test now performs;
it proves the edit lands and reveal scrolls at the sync/engine layer,
not through the host fixture. `test_check.py` 8 OK exit 0; package
`odin/vim_status` 23/23 in both `-o:none` and `-o:speed`;
`odin check odin/mac -vet` and speed build exit 0; Lean prove exit 0
(212 declarations, 170 theorems, only
propext/Classical.choice/Quot.sound); `raven-quint check` exit 0.

The fixed reveal test itself compiles and vets clean under
`odin test odin/mac -vet` with the exact filtered name and traps only
at fixture creation (`no Metal renderer`, exit 133, `reveal.log`) —
this worker has no Metal device, so the assertion has not executed
here. The hetta7z5 desktop run already proved the same test reached
the assertion under Metal, and the only change since is the edit
mechanism the probe above exercised.

Explicitly handed to the verify node (owns the long foreground run and
window activation): rerun full `check.py` publication over the frozen
inputs — expected delta is the native host slice going 7/7. If the
resume-reveal assertion still fails, its diagnostic now prints
scroll/viewport/head/line-count; per implementation.md the fallback is
to probe `reveal_after_edit` with a non-suspended insert before
touching production. No manifest is claimed here.

# Test-node increment after comm-000313 (reveal fix; desktop rerun pending)

Re-reviewed the implement handoff against the last verify audit
(`.raven/vim-status.mzaoxdjr/`, statuses: lean/vectors/quint/replay/debug/
speed/deps/mutations/editor 0, native 1 on exactly
`test_native_vim_status_reveal_and_failed_key`). Input fingerprints in that
audit's `report.json` were re-hashed against the current tree: the only
changed inputs are `odin/mac/hop_native_test.odin` (the viewport-height test
setup at line 1182, `engine_set_viewport_height` from `host_params` layout,
matching production `adapter_commit`) and `implementation.md`. No production
behavior, driver gate, count, or mutant changed since the 9/10-stage audit,
so no `check.py`/`mutation_check.py` edit was needed. Inventories rechecked
against the driver: 7 `HOST_TESTS`, 11 `PIXEL_TESTS`, pass-hook
`test_pass_hook_real_encode`, package 23 / consumer 24 (`ODIN_TEST_COUNTS`),
`MISSING` empty, 15 mutant names. Nothing was weakened.

Focused foreground evidence in this node (`.raven/testnode-final/`, seed
12345, fail-on-bad-memory): `test_check.py` 8 OK exit 0; Lean prove exit 0
(212 declarations, 170 theorems, only propext/Classical.choice/Quot.sound);
`vectors.py --check` exit 0 and differential vectors `Finished 1 test` in
both builds; Quint check exit 0, 11/11 witnesses incl. `capacityPressure`,
100x60 simulate exit 0; package `odin/vim_status` 23/23 in `-o:none` and
`-o:speed`; replay 100 random + 11 directed traces, `Finished 3 tests` in
both builds; `odin check odin/mac -vet` and speed build exit 0; deps closure
and `mise run verify:packages` exit 0; standalone consumer run exit 0.
Consumer suite here: 23/24, only `presenter_gpu_lifecycle` fails at
`gputest.init: Unavailable` (no Metal device in this sandbox), and the fixed
reveal test compiles under `-vet` and traps only at fixture creation
(`no Metal renderer`, exit 133) — selection and compilation proven, not the
assertion.

Mutation harness (`.raven/testnode-final/mutation.log`, exit 1 here by
design): unit phase `BASELINE-PASS`, all 11 unit `MUTANT-KILLED` with their
named tests/fragments, `RESTORED-PASS`. The editor/pixel/unit mac phases
report `MUTANT-SURVIVED` because every baseline run stops at Metal device
creation in this sandbox; the harness requires a passing baseline before any
kill, so no kill is claimed here. The same 15 mutants were killed on the
desktop in `mzaoxdjr` (mutations stage exit 0); the only changed file since
does not touch any mutant fragment or its oracle test.

Explicitly handed to the verify node (owns the long foreground run and
window activation): rerun full `check.py` publication over the frozen
inputs — expected delta is the native host slice going 7/7 with the reveal
fix. Fallback if it still fails, per implementation.md: assert
`engine_scroll_top` after a non-suspended reveal of the same insert before
changing production `reveal_after_edit`. No manifest is claimed here.

# Test-node increment after comm-000307 (audit still incomplete in this node)

This node reviewed the implement handoff (production guards in
`odin/mac/frames.odin`/`host.odin`/`geometry.odin`, strengthened
`--smoke-vim` oracles, pixel/host tests, and two editor mutants) against
`check.py` and closed the remaining driver-side holes. No production
behavior was changed here; all edits are to the evidence driver
(`odin/vim_status/check.py`, `mutation_check.py`, `test_check.py`).

## Driver gaps closed

- **Host tests now have execution evidence, not just compilation.**
  `check.py` gains `HOST_TESTS` (the six `test_native_vim_status_*`
  windowless-host tests in `odin/mac/hop_native_test.odin`:
  host_exclusions, lifecycle, caret_hit_and_overlay,
  reveal_and_failed_key, abandonment_retires, combined_pixels). The
  `native` stage appends a filtered inline run
  (`-define:ODIN_TEST_NAMES=main.<each>`) and requires an exact
  `Finished 6 tests ... All tests were successful.` slice via the new
  generic `suite_passed(text, count)` ( singular/plural aware;
  `pixel_suite_passed` is now a wrapper). Previously these tests ran
  only inside `test:mac`, so deleting one would have stayed silent.
  `test_check.py` asserts each proc exists in `hop_native_test.odin`.
- **Metalview real-encode pass hook gets the same treatment.**
  `PASS_HOOK_TESTS = ('test_pass_hook_real_encode',)` runs filtered as
  `metalview.test_pass_hook_real_encode` in the `native` stage and
  requires the exact one-test success slice.
- **Pixel-level mutation control added.** `bar-background-fill-swap`
  paints the bar background quad with `theme.border`
  (`odin/vim_status/presenter.odin`); emission statistics are
  unchanged, so only the pixel oracle (`bottom row carries the theme
  background` in `test_vim_status_bar_pixels`) can kill it.
  `mutation_check.py` runs pixel baseline -> mutant -> restored on the
  isolated mac copy and prints `PIXEL-BASELINE-PASS`,
  `MUTANT-KILLED bar-background-fill-swap`, `PIXEL-RESTORED-PASS`;
  `check.py` `MUTANT_NAMES` now has 15 entries and requires the marker.
- **Isolated mac copy fixed for test builds.** The first pixel-phase
  run failed to compile in the copy (`Path does not exist:
  ../../vendor/raven/quint-odin`, `../../../tests/render_frame` from
  dependency test files). `MAC_COPY_DIRS` now also copies
  `vendor/raven/quint-odin` and `tests/render_frame`. Verified in the
  repaired copy: baseline and mutant both compile and stop only at
  `gputest.init: Unavailable` in this sandbox.

## Evidence in this node (`.raven/testnode1/`, foreground, seed 12345)

| Check | Result | Log |
|---|---|---|
| `raven-lean prove proofs/Bounds.lean` | exit 0, 212 declarations / 170 theorems, only propext/Classical.choice/Quot.sound | `lean.log` |
| `proofs/vectors.py --check`; differential vectors `-o:none` and `-o:speed` | exit 0; `Finished 1 test ... successful` in both | `vectors-py.log`, `vec-none.log`, `vec-speed.log` |
| `raven-quint check cache.qnt`; directed witnesses | exit 0; 11/11 `ok ... passed 1 test(s)` incl. `capacityPressure` | `quint-check.log`, `quint-witness.log` |
| Quint replay generation (100 random 60-step + 11 directed traces), Odin replay `-o:none` | exit 0; `Finished 3 tests ... successful` | `replay-quint.log`, `replay-directed.log`, `replay-odin.log` |
| `odin/vim_status` unit, `-o:none` and `-o:speed` | exit 0, 23/23 in both | `unit.log`, `unit-speed.log` |
| `odin/vim_status/consumer` standalone run; speed suite | run exit 0; suite 24 tests, only `presenter_gpu_lifecycle` fails at `gputest.init: Unavailable` (sandbox has no Metal) | `consumer-run.log`, `consumer-speed.log` |
| deps closure (`deps.py ... --require odin/vim_status --forbid-tests-under odin`) | exit 0 | `deps.log` |
| `odin check odin/mac -vet` | exit 0 | `mac-vet.log` |
| `test_check.py` (after each driver edit) | exit 0, 8 tests OK | `test_check.log`, `test_check2.log`, `test_check3.log` |

Filtered-selection probes (sandbox, compile + selection only):
the six host tests are selected (`0 of 6 tests had finished`) and trap
at the fixture's `no Metal renderer`; the pass-hook test is selected
(`Finished 1 test`, `gt.init ... Unavailable`). These prove the new
`check.py` filters match real tests; they do not prove the tests pass.

## Mutation controls (`.raven/testnode1/mutation.log`, harness exit 1 here)

Unit phase on the isolated copy passes fully: `BASELINE-PASS`,
all 11 unit mutants `MUTANT-KILLED` (including
`lease-release-generation`, `lease-generation-reuse`, `seam-rounding`,
`cache-find-scale`, `victim-reader-protection`,
`admission-publish-before-callback`), `RESTORED-PASS`, and the restored
copy is hash-identical to production for the unit closure.

The mac/pixel phases fail closed in this sandbox, exactly as designed:
smoke builds succeed but every run stops at `no Metal device
available`, and the pixel runs stop at `gputest.init: Unavailable`
(after the copy fix above). The harness therefore prints
`MUTANT-SURVIVED` for the three smoke mutants and
`bar-background-fill-swap` and exits 1 — no kill is claimed here.
Note on cost: the pixel phase adds three `odin test odin/mac` builds
to the `mutations` stage (900s cap in `check.py`); builds in the copy
were incremental and fast locally, but the verify node should watch
the stage time on its first desktop run.

## Explicitly not verified here (verify node owns)

- Full `check.py` publication over the current inputs (all 10 stages,
  fresh `EMAKI_VIM_STATUS_EVIDENCE` under `.raven`). The last complete
  audit (`.raven/vim-status.hiyso83w/`) predates the comm-000307
  implement changes and this node's driver changes, so it is not
  evidence for the current tree.
- `native` stage on Metal: `test:mac` + `test:metalview` under
  `MTL_DEBUG_LAYER=1`, the 11-test pixel slice, the new 6-test host
  slice (first execution anywhere with a device), and the pass-hook
  real-encode slice.
- `editor` stage: `test:vim-route`, `smoke:mac`, `smoke:mac-vim`
  (requires `smoke-vim status bar rendered: uploads=<nonzero>`), and
  `smoke:mac-hop`.
- `mutations` mac/pixel phases on Metal: `EDITOR-BASELINE-PASS`, the
  three smoke kills, `EDITOR-RESTORED-PASS`, `PIXEL-BASELINE-PASS`,
  `MUTANT-KILLED bar-background-fill-swap`, `PIXEL-RESTORED-PASS`,
  restored copies hash-identical to production.
- Consumer `presenter_gpu_lifecycle` under Metal.

No manifest is claimed by this node.

# Lean/Quint coverage-split lift and capacityPressure (audit still incomplete in this node)

Reviewed the implement handoff against `design.md` lines 123-124, which
deliberately keep IEEE narrowing and the Odin decoder outside the Lean
theorems and model the reduced Quint domain separately from physical
bounds. Both outside-theorem areas have independent production covers:
`proofs/vectors.py` models IEEE-754 f64 with explicit f32 narrowing and
strict scalar validation and is asserted against production in both
builds, and the Odin lease/cache tests cover all sixteen pages plus
`max(u64)` exhaustion while `replay_test.odin` enforces the reduced
generation bound and asserts pages 2..15 stay invalid. On that review,
`check.py` now includes `capacityPressure` in `QUINT_WITNESSES` and
`MISSING` is empty; `test_check.py` asserts the empty set and that every
listed witness exists as a `run` in `cache.qnt`. No gate was weakened:
the lean stage still proves `Bounds.lean`, the quint stage still
requires each witness's `ok ... passed 1 test(s)` line, and the replay
stage now also generates and replays the `capacityPressure` trace.

Increment evidence added in this node (`.raven/vim-status-testlift/`,
foreground, seed 12345): driver unit suite exit 0, 8 tests
(`driver-unit.log`); mutation controls exit 0 with `BASELINE-PASS`,
all six `MUTANT-KILLED` markers, and `RESTORED-PASS` on the isolated
copy (`mutations.log`); Lean prove exit 0 (212 declarations, 170
theorems, only propext/Classical.choice/Quot.sound), vectors `--check`
exit 0, Quint check exit 0 (`lean-vectors-quint.log`); 11 Quint
witnesses exit 0 (`quint11.log`); directed plus 100x60 random replay
exit 0 in both builds (`replay2.log`; the first focused replay attempt
in `replay.log` failed only because random traces had not been
generated in that run); package and consumer suites exit 0, 23 tests
each in both builds (`focused.log`); dependency closure exit 0
(`deps.log`). Native probe (`native.log`): `odin build odin/mac -vet`
exit 0, and the filtered pixel pair compiled and vetted but failed
only at `gputest.init: Unavailable` in this sandbox (exit 1) — the
pixel assertions still require the Metal desktop verify run, which
also owns the fresh frozen-input full audit. No manifest is claimed.

# GPU pixel and rendered-editor increments (audit still incomplete)

Added `odin/mac/vim_status_pixels_test.odin`: two tests drive the production
presenter path (`vs.prepare_bar` -> `vs.emit` -> `vs.register` -> `vs.retire`)
through the public Gekko `gputest` fixture (offscreen color, clear, stage,
commit, wait, BGRA readback; no native handle in the test). The main scenario
(400x200 logical at 2x) asserts clear above the seam, theme border and
background rows, badge fill plus ink, failed-search message and pending-key
ink in their own runs, lease/reader release after retirement, cached uploads,
and that an unchanged second frame hits the cache with no new rasterizations;
the narrow scenario (60x30 at 2x) asserts seam, border, and background pixels
at tiny width. Fixture native counts must balance.

Extended `--smoke-vim` in `odin/mac/vim_smoke.odin`: at the settled
`Idle_Escape` step it reads production `vs.cache_stats(&h.vim_bar)`, prints
`smoke-vim status bar rendered: uploads=...`, and fails unless uploads and
cached textures/cells are nonzero with no leases or readers outstanding.

`check.py` now runs the two pixel tests as an explicit filtered command in
the `native` stage and requires `Finished 2 tests ... All tests were
successful.`; the `editor` stage requires the smoke render marker with
nonzero uploads. `native` and `editor` are removed from `MISSING`; only
`lean` and `quint` remain.

Evidence in this node (`.raven/vim-status-native-run1/`): Metal is
concretely unavailable to this test worker — the existing
`gputest.test_command_clear_readback_and_balance` probe exited 1 with
`gputest.init: Unavailable` (`gputest.log`, also
`.raven/vim-status-native-probe/gputest.log`). The filtered mac run
(`mac-filtered.log`, exit 1) compiled and vetted all three tests, passed
`test_status_bar_window_boundaries`, and failed both pixel tests only at
`gputest.init: Unavailable`; one compile error (extra argument in two
`vspx_pixel` calls) was fixed before that run. `odin build odin/mac -vet`
exited 0 (`build-mac.log`, smoke change compiles), the mac dependency
closure check exited 0 (`deps-mac.log`), and the driver unit suite exited 0
with 6 tests (`driver-unit.log`). The pixel assertions themselves have not
yet executed against a device; the verify/desktop node must run the
`native` and `editor` stages, where they fail closed if Metal or a window
is unavailable.

# Mutation controls and raster pixel increment (audit still incomplete)

Implemented the missing mutation stage. `mutation_check.py` copies the
production closure (`odin/vim_status`, `odin/vim`, `odin/document`,
`vendor/gekko/{gpu,text,atlas,metal,paths}`, `vendor/raven/quint-odin`) into
a fresh isolated tree under the evidence directory, requires a passing
23-test baseline, applies six single-line mutants there only, and requires
each to exit nonzero reporting its named test with the expected fragment:
search-backward prefix (`formatter_contract`), split quarter edge
(`split_contract`), lease-release generation check (`lease_lifetime`),
cache-find scale (`cache_reader_protection`), suffix-pen clamp
(`test_overlong_suffix_uses_full_advance`), and bounded-text control space
(`bounded_text_contract`). Pristine bytes are then restored, hash-checked
identical to production for every copied directory, and the suite must pass
again. Raw mutant output is kept in hashed artifact logs inside the work
tree; the stage log carries summary markers (`BASELINE-PASS`,
`MUTANT-KILLED <name>`, `RESTORED-PASS`) that `check.py` now requires, and
`bad_diagnostics` stays clean on that log. `mutations` is removed from
`MISSING`; its stage bound is 600s. Standalone run: exit 0, complete log
`.raven/vim-status-mut-run1/mutations.log` (an earlier run exited 1 because
a relative `-out:` path resolved inside the work tree; fixed by resolving
the work directory, then rerun from a fresh copy).

Added `test_raster_bitmap_ink_pixels` against production
`raster_candidate`: BGRA premultiplied bitmap pixels must contain ink on
transparent ground, with red ink only in channel 2 and blue ink only in
channel 0. Package count is now 23 in both builds; `ODIN_TEST_COUNTS` and
the `test_check.py` inventory were updated to `(23, 23)`, plus a mutation
table regression (fragments unique in production, expected tests present,
summaries diagnostic-clean).

Focused foreground evidence in `.raven/vim-status-mut-run1/` (seed 12345,
fail-on-bad-memory): package debug exit 0, 23 tests
(`focused-none.log`); package speed exit 0, 23 tests
(`focused-speed.log`); consumer debug and speed exit 0, 23 tests each
(`consumer-none.log`, `consumer-speed.log`); standalone consumer exit 0
(`standalone-none.log`); driver unit suite exit 0, 6 tests
(`driver-unit.log`, includes the earlier syntax-error reruns in
`focused-none.log` history). Three compile errors in the new raster test
(array-literal loop, channel variable, `u8`/`int` comparison) and one wrong
channel-order assumption (RGBA vs BGRA) were fixed before the passing runs;
production sources were not changed for these fixes. No full `check.py`
audit was run in this node: the verify node owns the long foreground run
and window activation.

Remaining explicit gates in `check.py` `MISSING`: `lean` (floating-point
projection and UTF-8 decoder correspondence outside the integer theorems),
`quint` (reduced two-page domain and generation bound), `native`
(GPU-uploaded pixel fixtures and Metal-validation cache/lifetime checks;
only CPU raster ink pixels are now covered), and `editor` (rendered native
Vim window assertions; windowless dispatch including failed search in both
directions is covered by the consumer suite and status hit geometry by the
mac suite, but no rendered-window assertion runs in this audit). Lease
lifetime, cache admission, and presenter ticket paths are covered by the
package suite and are exercised on the isolated copy by the baseline,
lease, and cache mutants above.

# Current independent audit (incomplete)

Extended the external consumer's production `split` checks for zero logical
and drawable dimensions on each axis, with and without the bar. The corrected
consumer suite passed 23 tests in each build: exit 0 in
`.raven/vim-status-audit-current/consumer-none.log` and
`.raven/vim-status-audit-current/consumer-speed.log`.

The driver regression suite passed (exit 0), complete log
`.raven/vim-status-audit-current/driver-unit.log`. The evidence driver exited
1, complete log `.raven/vim-status-audit-current/driver.log`; stage commands,
statuses, fingerprints and logs are under
`.raven/vim-status-audit-current-evidence.MEt5gMdJ/`. The initial consumer
test had a syntax error during that run; its correction changed an input during
the audit, so the driver correctly rejected freshness. The later focused runs
above verify the correction but do not replace a fresh full audit. Lean and
the reduced Quint commands exited 0; dependency checks passed; native commands
exited 1, and the mac, Vim and Hop smoke commands exited 1. Vim-route passed
100 seeded traces with zero reported leaks and bad frees. No manifest was
published. `mise run test` exited 1: four sprite-cache tests reported
`gputest.init: Unavailable`; complete log
`.raven/vim-status-audit-current/repository.log`.

The driver explicitly fails on the still-missing production-corresponding
geometry and UTF-8 proofs and differential vectors; the full presenter, edit,
failure and lease model and production replay; public Gekko pixel, clipping,
allocation and in-flight lifetime checks; pristine, mutant and restored
controls; and rendered editor assertions for dispatch, failed search, resize,
scale, pointer, Hop, IME and retirement. These omissions are not explained by
the unavailable GPU. A working Metal environment and a fresh verify-only run
are also required. This retry did not complete those independent checks.

# Independent audit after implement attempt 290

The requested independent coverage remains incomplete. No new checks or driver
changes were made in this attempt; the existing driver was executed against the
current production files and continues to fail closed on missing coverage.

- Evidence driver: exit 1, complete log
  `.raven/vim-status-audit-290/driver.log`; detailed logs, input fingerprints,
  tools, seed and statuses are in `.raven/vim-status-audit-290-evidence.zud4DOMk/`.
  Debug, speed and dependencies passed. Lean and the three reduced Quint
  commands exited 0 but their completeness gates failed. Native commands exited
  1 and 1. Vim-route exited 0, including 100 seeded traces with zero reported
  leaks and bad frees; mac, Vim and Hop window smokes each exited 1. The Hop
  smoke reported no Metal device and stopped at Start, so it does not resolve
  the earlier phase mismatch. No manifest was published. This report edit
  postdates the driver's fingerprints and is not fresh acceptance evidence.
- `mise run test`: exit 1, complete log
  `.raven/vim-status-audit-290/repository.log`. Four sprite-cache tests failed
  because `gputest.init` returned `Unavailable`.

The driver explicitly rejects the remaining work: production-corresponding
geometry and UTF-8 proofs and differential vectors in both builds; a complete
presenter/edit/failure/lease model and production replay of directed and seeded
traces; public Gekko pixel, clipping, allocation and in-flight lifetime fixtures;
pristine, precisely failing mutant and restored controls; and rendered native
editor assertions covering dispatch, failed search, geometry, pointer, Hop, IME
and retirement. These missing checks are independent of the unavailable Metal
device. Successful native execution and a fresh verify-only manifest remain
necessary after the coverage is implemented.

# Independent audit after implement attempt 287

The audit remains incomplete. Extended the existing external consumer test of
production `split` to reject NaN, positive and negative infinity, and a finite
logical dimension too large to represent as `f32`. Both debug and speed suites
passed these cases. This does not establish the missing proof correspondence or
native rendering coverage.

Foreground commands and complete logs, with terminal exit statuses:

- Driver regression suite: exit 0, five tests,
  `.raven/vim-status-audit-287/driver-unit.log`.
- Evidence driver: exit 1, `.raven/vim-status-audit-287/driver.log`.
  The complete stage logs, command statuses, tool versions, seed and input
  fingerprints are in `.raven/vim-status-audit-287-evidence.KlyxVcFX/`.
  Debug, speed and dependency stages passed. Lean and the three reduced Quint
  commands exited 0 but failed their completeness gates. Both native commands
  exited 1; Vim-route exited 0 with 100 seeded traces and no reported leaks or
  bad frees, and the three native window smokes each exited 1. No manifest was
  published. This report edit postdates the input fingerprint, so the run is
  not fresh acceptance evidence for the current files.
- `mise run test`: exit 1, `.raven/vim-status-audit-287/repository.log`;
  four sprite-cache tests reported `gputest.init: Unavailable`.

The driver explicitly rejects these outstanding requirements:

1. Production-corresponding floating-point geometry and UTF-8 contracts and
   proofs; independent Lean/production differential vectors in both builds.
2. Full presenter, edit, damage, failure and lease Quint protocol and a
   production replay adapter comparing every observable on directed and seeded
   Rust-evaluator traces.
3. Public Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight lifetime fixtures under Metal validation.
4. Pristine, precisely failing mutant and restored controls, and rendered native
   editor assertions covering dispatch, failed search, resize, scale, pointer,
   Hop, IME and retirement; investigate the earlier Hop phase mismatch.
5. A working Metal environment and a fresh verify-only successful manifest.
   GPU unavailability does not account for the missing proofs, replay or tests.

# Independent audit after implement attempt 284

The audit remains incomplete. Corrected the duplicated malformed UTF-8 boundary
case in `line_test.odin`: production `bounded_text` is now checked for invalid
bytes immediately after and before a three-byte scalar. This is a unit check,
not a proof of decoder correspondence or native rendering.

Foreground verification, complete logs and terminal statuses:

- Driver regression suite: exit 0, `.raven/vim-status-audit-284/driver-unit.log`.
- Evidence driver: exit 1, `.raven/vim-status-audit-284/driver.log`; complete
  stage logs, commands, fingerprints, tool versions, seed and statuses are in
  `.raven/vim-status-audit-284-evidence.ap5y_hxw/`. Debug, speed and dependency
  stages passed. Lean and all three reduced Quint commands exited 0, but their
  completeness gates failed. Native commands exited 1 and 1; Vim-route exited
  0 with 100 seeded traces and no reported leaks or bad frees, while mac, Vim
  and Hop window smokes each exited 1. No manifest was published. The UTF-8
  test change and this report postdate the fingerprint, so this is not fresh
  acceptance evidence for the current files.
- After the UTF-8 test correction, the focused package suite passed in debug
  and speed (18 tests each), exit 0: `.raven/vim-status-audit-284/focused-debug.log`
  and `.raven/vim-status-audit-284/focused-speed.log`.
- `mise run test` after the correction exited 1:
  `.raven/vim-status-audit-284/repository-after.log`. Four sprite-cache cases
  could not initialize the GPU fixture (`gputest.init: Unavailable`).

The driver explicitly rejects these unresolved requirements:

1. Production-corresponding floating-point geometry and UTF-8 contracts and
   proofs; independent differential Lean/production vectors in both builds.
2. Full presenter, edit, damage, failure and lease Quint protocol and a
   production replay adapter comparing each observable on directed and seeded
   Rust-evaluator traces.
3. Public Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight lifetime fixtures under Metal validation.
4. Pristine, precisely failing mutant and restored controls, and rendered native
   editor assertions covering dispatch, failed search, resize, scale, pointer,
   Hop, IME and retirement; investigate the earlier Hop phase mismatch.
5. A working Metal environment and a fresh verify-only successful manifest.
   GPU unavailability does not account for the missing proofs, replay or tests.

# Independent audit after implement attempt 281

The independent audit remains incomplete. Extended the evidence driver's
failure-diagnostic gate to reject nonzero error and failure summaries, including
`errors: 1`, `failed=2`, and `2 failures`; regression cases also cover zero
counts. No production proof, replay, native fixture, mutation control, or
rendered-editor assertion was added in this retry.

Foreground verification, complete logs and terminal statuses:

- Driver regression suite: exit 0, five tests:
  `.raven/vim-status-audit-281/driver-unit.log`.
- Evidence driver: exit 1, no manifest:
  `.raven/vim-status-audit-281/driver.log`. Stage logs, fingerprints, tools,
  seed and statuses are in `.raven/vim-status-audit-281-evidence.540SC6UY/`.
  Debug, speed and dependencies passed. The existing Lean and three reduced
  Quint commands passed but their completeness gates failed. Native commands
  exited 1 and 1; Vim-route exited 0, while mac, Vim and Hop smokes each exited
  1. This report edit postdates the input fingerprint and is not acceptance
  evidence.
- `mise run test`: exit 1, `.raven/vim-status-audit-281/repository.log`;
  four sprite-cache tests reported `gputest.init: Unavailable`.

The driver explicitly rejects these remaining production-backed gaps:

1. Full floating-point geometry and UTF-8 contracts corresponding to production,
   plus independent Lean/production differential vectors in debug and speed.
2. Full presenter, edits, damage, failure and lease protocol model and a
   production replay adapter comparing all observables on directed and seeded
   Rust-evaluator traces.
3. Public Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight lifetime fixtures under Metal validation.
4. Pristine, precisely failing mutant and restored controls, and rendered native
   editor assertions for dispatch, failed search, resize, scale, pointer, Hop,
   IME and retirement; investigate the earlier Hop phase mismatch.
5. A working Metal environment and fresh verify-only successful manifest.
   Metal unavailability does not explain the missing proofs, replay or checks.

# Independent audit after implement attempt 278

The independent audit remains incomplete. The evidence driver now rejects
`panic:`, `fatal error:`, and whitespace-delimited skip diagnostics even when a
command reports success. Regression cases exercise these gates. No production
proof, replay, native fixture, mutation control, or rendered-editor assertion
was added in this retry.

Foreground results, including complete logs and terminal statuses:

- Driver regression tests: exit 0, five tests;
  `.raven/vim-status-audit-278/driver-unit.log`.
- Evidence driver: exit 1; `.raven/vim-status-audit-278/driver.log`.
  Stage logs, commands, tool versions, seed, input fingerprints and statuses
  are in `.raven/vim-status-audit-278-evidence.f5nl_e7y/`. Debug, speed and
  dependency stages passed. The Lean command and three reduced Quint commands
  passed but their completeness gates failed. Both native commands failed;
  Vim-route passed 100 traces with zero reported leaks and bad frees, and all
  three native window smoke commands failed. No manifest was published. This
  report edit postdates the driver's fingerprint; it is not acceptance evidence.
- `mise run test`: exit 1; `.raven/vim-status-audit-278/repository.log`.
  Four sprite-cache cases could not initialize the Metal fixture.

Remaining work, explicitly rejected by the driver:

1. Production-corresponding floating-point geometry and UTF-8 proofs and
   independent Lean versus production differential vectors in both builds.
2. The complete presenter, edits, damage, failure and lease protocol model,
   and a production replay adapter comparing every observable on directed
   and seeded Rust-evaluator traces.
3. Public Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight lifetime fixtures under Metal validation.
4. Pristine, precisely failing mutant and restored controls, plus rendered
   native editor assertions for dispatch, failed search, resize, scale,
   pointer, Hop, IME and retirement; investigate the earlier Hop mismatch.
5. A working Metal environment and a fresh verify-only successful manifest.
   Metal unavailability does not account for missing proof and replay work.

# Independent audit after implement attempt 275

The independent audit remains incomplete. Hardened `check.py` to reject
bracketed `[ERROR]` and `[FAIL]` diagnostics even if a command returns zero,
with regression cases in `test_check.py`. Driver unit tests exited 0; complete
log: `.raven/vim-status-audit-275/driver-unit.log`.

The foreground evidence driver exited 1, with no manifest. Its complete log
is `.raven/vim-status-audit-275/driver.log`; stage logs, fingerprints, command
statuses and tool versions are in
`.raven/vim-status-audit-275-evidence.D48bGDNT/`. The Lean command and all
three reduced Quint commands exited 0, but their completeness gates failed.
Debug, speed and dependency checks exited 0. Both native commands exited 1;
Vim-route exited 0, while all three native window smokes exited 1. This driver
run preceded the diagnostic fix and this report edit, so its fingerprints are
not fresh acceptance evidence. `mise run test` exited 1 because four sprite-cache
tests reported `gputest.init: Unavailable`; complete log:
`.raven/vim-status-audit-275/repository.log`.

The driver continues to fail explicitly on these outstanding requirements:

1. Production-corresponding floating-point geometry and UTF-8 proofs and
   independent Lean versus Odin differential vectors in both builds.
2. The full presenter/edit/damage/failure/lease Quint protocol and a production
   replay adapter comparing every observable on directed and seeded traces.
3. Public Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight resource lifetime fixtures under Metal validation.
4. Pristine, precisely failing mutant and restored controls; rendered native
   editor assertions for dispatch, failed search, resizing, scale, pointer,
   Hop, IME and retirement; investigation of the prior Hop phase mismatch.
5. A working Metal environment and a fresh verify-only successful manifest.
   GPU unavailability does not explain the missing proof, replay or coverage.

# Independent audit after implement attempt 272

Extended the production lease test with a matrix over every live phase and
every target phase. It checks that only the three forward transitions succeed,
that invalid transitions and stale releases preserve page pins, and that
cancellation or retirement releases the active pin in every live phase. This
is unit coverage of the actual lease operations, not presenter replay or GPU
lifetime evidence.

Foreground verification and complete logs (paths relative to the checkout):

- Driver unit tests: exit 0, five tests,
  `.raven/vim-status-audit-current/driver-unit.log`.
- Focused package: exit 0, 18 tests,
  `.raven/vim-status-audit-current/focused.log`.
- `mise run test`: exit 1, `.raven/vim-status-audit-current/repository.log`;
  four sprite-cache tests could not initialize `gputest`.
- Evidence driver: exit 1, `.raven/vim-status-audit-current/driver.log`.
  Complete stage logs, inputs, tool versions, seed and command statuses are in
  `.raven/vim-status-audit-current-evidence.0AORwIlO/`. Lean and three reduced
  Quint commands exited 0 but failed completeness gates. Debug, speed and
  dependency stages passed; both native commands exited 1. Vim-route exited 0,
  and all three window smokes exited 1. No manifest was published. This report
  edit postdates the driver's fingerprints, so it is not fresh acceptance
  evidence.

Outstanding production-backed work, still explicitly rejected by the driver:

1. Prove floating-point geometry and UTF-8 contracts corresponding to Odin and
   run independent Lean versus production differential vectors in both builds.
2. Complete the presenter, edits, damage, failure and lease model; expose a
   production replay adapter and compare each observable on directed and
   seeded Rust-evaluator traces.
3. Implement public Gekko pixel, clipping, contrast, allocation, cache,
   rollback, cancellation and in-flight lifetime fixtures under Metal validation.
4. Add pristine, precisely failing mutant and restored controls, and rendered
   native editor assertions covering input, failed search, resizing, scale,
   pointer, Hop, IME and retirement. Investigate the earlier Hop phase mismatch.
5. Run the native checks on a working Metal device and verify fresh, verify-only
   manifest publication. GPU unavailability does not explain the missing
   proofs, replay, mutations or coverage.

# Independent audit after implement attempt 269

Extended the existing production-controller dispatch test to cover a backward
search prompt and failed search, including the rendered line's prefix, final
message and empty pending keys. This is formatter/dispatch coverage; it does not
assert rendered pixels. Both debug and speed runs passed 18 package tests and
23 external consumer tests, and each standalone consumer exited 0.

Foreground verification, with complete logs and terminal statuses:

- The first consumer compilation exited 1 due to a test syntax error, corrected
  before the driver run: `.raven/vim-status-test-270/consumer.log`.
- The evidence driver exited 1 and published no manifest:
  `.raven/vim-status-test-270/driver.log`. Its commands, seed, fingerprints,
  tool versions and statuses are in
  `.raven/vim-status-test-270-evidence.T1Z33GBT/report.json`, with complete
  stage logs in the same directory. The Lean command and all three reduced
  Quint commands exited 0, but their completeness gates failed. Debug, speed
  and dependency stages passed. Both native commands exited 1. Vim-route
  exited 0 with 100 seeded traces and zero reported leaks and bad frees; all
  three window smokes exited 1. This report edit postdates the input
  fingerprint, so the run is not fresh acceptance evidence.
- `mise run test` exited 1: `.raven/vim-status-test-270/repository.log`.
  Four sprite-cache tests reported `gputest.init: Unavailable`.

Required production-backed work, with explicit failure gates retained:

1. Finish production-corresponding floating-point geometry and UTF-8 proofs,
   and run independent differential vectors against Odin in both builds.
2. Complete the presenter/edit/damage/failure/lease model and production
   replay adapter, comparing every observable after directed and seeded traces.
3. Add public Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight lifetime checks under Metal validation.
4. Add pristine, precisely failing mutant and restored controls, and rendered
   editor assertions covering dispatch, failed search, resize, scale, pointer,
   Hop, IME and retirement; investigate the earlier Hop phase mismatch.
5. Run native checks on a working Metal device and validate verify-only
   manifest publication and freshness end to end. GPU unavailability does not
   explain the missing proofs, replay or coverage.

# Independent audit after implement attempt 266

The audit remains incomplete. Hardened the evidence driver's diagnostic gate
against zero-test summaries such as `Ran 0 tests`, `executed 0 checks`, and
`0 tests were run`. The driver unit tests passed (exit 0;
`.raven/vim-status-independent-266/driver-unit.log`).

The foreground driver exited 1 and published no manifest
(`.raven/vim-status-independent-266/driver.log`). Its stage logs, fingerprints,
commands, seed and statuses are in
`.raven/vim-status-independent-266-evidence.bJ7ynnGd/`. The driver correctly
reported that its Python inputs changed during the run; this run is not fresh
acceptance evidence. Lean and the three reduced Quint commands exited 0 but
failed their completeness gates. Debug, speed and dependency commands all
exited 0. Both native tasks exited 1; Vim-route exited 0 with 100 seeded traces
and zero reported leaks and bad frees; all three native smokes exited 1.
`mise run test` exited 1 (`.raven/vim-status-independent-266/repository.log`);
four sprite-cache tests could not initialize the GPU fixture.

Outstanding production-backed handoff, with explicit failure gates retained:

1. Complete geometry and UTF-8 contracts tied to production and differential
   vectors against Odin in both builds.
2. Complete the presenter, edit, damage, failure and lease model and implement
   a production replay adapter comparing all observables after directed and
   seeded Rust-evaluator traces.
3. Add public Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight lifetime fixtures under Metal validation.
4. Add pristine, precisely failing mutant and restored controls; add rendered
   native editor assertions for dispatch, failed search, resize, scale, pointer,
   Hop, IME and frame retirement, and investigate the prior Hop phase mismatch.
5. Run native checks on a working Metal device and validate verify-only manifest
   publication and freshness end to end. GPU availability does not account for
   the missing proof, replay and independent coverage.

# Independent audit after implement attempt 263

The audit remains incomplete. Hardened `check.py` to reject hard-linked stage
logs, matching the verify node's requirement that evidence have a single link.
Added a regression in `test_check.py`; the five driver unit tests passed (exit 0,
`.raven/vim-status-independent-263/driver-unit.log`). This does not supply the
missing production-backed coverage.

The foreground driver exited 1 and published no manifest:
`.raven/vim-status-independent-263/driver.log`. Full stage logs, fingerprints,
commands, seed, tool versions and command statuses are in
`.raven/vim-status-independent-263-evidence.QETsf7of/report.json` and its
sibling logs. This report edit postdates the input fingerprint, so the run is not
fresh acceptance evidence. Lean and all three reduced Quint commands exited 0,
but their completeness gates failed. Debug, speed and dependencies passed all
commands. Both native commands exited 1; Vim-route exited 0 with 100 seeded
traces and zero reported leaks and bad frees, and each of the three native smokes
exited 1. `mise run test` exited 1, with four sprite-cache tests reporting
`gputest.init: Unavailable`; complete log:
`.raven/vim-status-independent-263/repository.log`.

Required production-backed handoff (failure gates remain active):

1. Complete geometry and UTF-8 contracts tied to production and differential
   vectors against Odin in both builds.
2. Complete the presenter, edit, damage, failure and lease model and a production
   replay adapter comparing all observables after directed and seeded traces.
3. Add public Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight lifetime fixtures under Metal validation.
4. Add pristine, precisely failing mutant and restored controls, plus rendered
   native editor assertions for dispatch, failed search, resize, scale, pointer,
   Hop, IME and frame retirement. Investigate the prior Hop phase mismatch.
5. Run native checks on a working Metal device and validate verify-only manifest
   publication and freshness end to end. The GPU failure does not explain the
   missing coverage, proofs or replay API.

# Session 7: independent verification after implement retry 257

The independent audit remains incomplete. No new tests or driver changes were
completed in this retry. The existing driver fails explicitly for each missing
coverage area; no manifest was published. Its full foreground run exited 1:
`.raven/vim-status-test-turn-257/driver.log`. The evidence directory is
`.raven/vim-status-test-257.MmVzGzF0/`; `report.json` records the input
fingerprints, tools, commands, seed, exit statuses and stage logs. This report
edit postdates that fingerprint, so this is not fresh acceptance evidence.

- Lean axiom audit and the three reduced Quint commands exited 0, but their
  completeness gates failed. Differential vectors and production replay are
  absent and explicitly fail.
- Debug and speed each passed the package and external consumer suites and
  standalone consumer; dependency checks passed. All commands exited 0.
- Both native regressions exited 1. The Vim-route regression exited 0 with
  100 seeded replays and zero reported leaks and bad frees; all three native
  smoke commands exited 1. See `native.log` and `editor.log` in the evidence
  directory for complete output. Native fixture availability does not explain
  the missing tests.
- `mise run test` exited 1: four sprite-cache tests reported
  `gputest.init: Unavailable`. Complete log:
  `.raven/vim-status-test-turn-257/repository.log`.

Required production-backed work before acceptance:

1. Prove the actual floating-point geometry and UTF-8 contracts and execute
   independent differential vectors against production Odin in both builds.
2. Complete the presenter, edit, damage, failure and lease model and its
   production replay adapter; compare every observable after directed and seeded
   Rust-evaluator actions.
3. Implement public Gekko pixel, clipping, contrast, cache, allocation,
   rollback, cancellation and in-flight lifetime fixtures under Metal
   validation, including leak and unchanged-frame accounting.
4. Implement pristine, precisely failing mutant and restored controls. Assert
   rendered native editor behavior for dispatch, failed search, resize, scale,
   pointer, Hop, IME and frame retirement; investigate the previous Hop phase
   mismatch.
5. Run native checks on a working Metal device and validate verify-only manifest
   publication and freshness end to end. Keep the existing explicit failure
   gates until the corresponding coverage exists and passes.

# Current independent audit

The audit remains incomplete. Hardened the evidence driver's diagnostic gate to
reject standalone `SKIP` and `SKIPPED` lines, with regression cases in
`test_check.py`. The four driver unit tests passed (exit 0).

The foreground driver exited 1 and published no manifest. Complete wrapper log:
`.raven/vim-status-independent-turn/driver.log`; stage logs, commands, exit
statuses, tool versions, seed and fingerprints are in
`.raven/vim-status-independent-evidence.5nB9AsTC/report.json` and sibling
logs. This report edit postdates the fingerprint and therefore the run is not
fresh acceptance evidence. Lean and reduced Quint commands exited 0 but their
coverage gates failed. Debug, speed and dependencies passed; both builds ran 18
package and 23 external consumer tests and the standalone consumer. Vim-route
passed; both native tasks and all three native smoke commands exited 1. Native
fixtures reported unavailable Metal. The repository test exited 1, with four
sprite-cache tests reporting `gputest.init: Unavailable`; complete log:
`.raven/vim-status-independent-turn/repository.log`.

Required handoff, with explicit driver failure gates retained:

1. Prove production-corresponding floating-point geometry and UTF-8 contracts
   and run independent differential vectors against Odin in both builds.
2. Complete the presenter, edit, damage, failure and lease model and replay
   directed and seeded Rust-evaluator traces against production after each step.
3. Implement public Gekko pixel, clipping, contrast, cache, allocation, rollback,
   cancellation and in-flight lifetime checks under Metal validation.
4. Implement pristine, precisely failing mutant and restored controls, and
   rendered editor assertions for dispatch, failed search, resizing, scale,
   pointer, Hop, IME and frame retirement. Investigate the prior Hop mismatch.
5. Run native checks on a working Metal device and validate verify-only manifest
   publication and freshness end to end. Metal availability does not explain
   the missing coverage or production replay API.

# Session 7: byte-level capacity checks and audit

Added `bounded_text_capacity_contents`, exercising production `bounded_text`
for every byte budget from 0 through 512 at both edges. It compares exact
sanitized UTF-8 bytes against independently specified fragments, including
cuts inside multibyte scalars. Updated the exact package test inventory in
`check.py` and its regression expectations. This test does not establish the
missing proof correspondence or native rendering behavior.

Foreground runs, complete logs and terminal statuses:

- Focused package: exit 0, 18 tests;
  `.raven/vim-status-test-session7-new/focused-fixed.log`. The first compile
  attempt exited 1 due to untyped literal casts, corrected before this run;
  `.raven/vim-status-test-session7-new/focused.log`.
- Full driver: exit 1, no manifest;
  `.raven/vim-status-test-session7-new/driver.log`. Stage logs, command
  statuses, fingerprints, tool versions and seed are in
  `.raven/vim-status-test-session7-evidence.ZgGkesf4/report.json` and sibling
  logs. Lean and reduced Quint commands exited 0 but their completeness gates
  failed. Debug, speed and dependencies passed; each build ran 18 package tests,
  23 external consumer tests and the standalone consumer. Vim-route passed.
  Both native commands and all three window smokes exited 1: Metal fixtures
  or device initialization were unavailable. The report records separate
  missing-coverage failures. This report edit postdates the input fingerprint,
  so the driver run is not fresh acceptance evidence.
- `mise run test`: exit 1;
  `.raven/vim-status-test-session7-new/repository.log`. Four sprite-cache
  tests reported `gputest.init: Unavailable`.

Precise outstanding handoff, with failure gates retained:

1. Prove the actual Odin floating-point geometry and UTF-8 selection contracts,
   and run independent differential vectors against production in both builds.
2. Complete the presenter/edit/damage/failure/lease Quint protocol and replay
   directed and seeded Rust-evaluator traces through a production adapter,
   comparing every observable after each operation.
3. Add public Gekko pixel and clipping/contrast fixtures, cache and allocation
   checks, rollback/cancellation and in-flight resource lifetime checks under
   Metal validation, including leak and unchanged-frame accounting.
4. Add pristine, precisely failing mutant and restored controls, and rendered
   editor assertions for dispatch, failed search, resize, fractional scale,
   pointer, Hop, IME and frame retirement. Investigate the earlier Hop mismatch.
5. Run the native regressions on a working Metal device, and validate verify-only
   successful manifest publication and freshness end to end. Metal failure does
   not account for the missing APIs, proof correspondence or test coverage.

# Independent audit: retirement-order coverage

Extended the production lease-table test to enumerate all 24 frame retirement
orders with all 16 pages shared by four registered frames. After each retirement
it checks every reader mask, reuses the retired slot, and verifies that a stale
completion cannot release the new generation. This exercises the production
lease operations, but does not establish GPU lifetime or presenter replay.

Foreground verification, with complete logs and exit statuses:

- Focused package: exit 0, 17 tests;
  `.raven/vim-status-independent-current/focused.log`.
- Evidence driver: exit 1, no manifest;
  `.raven/vim-status-independent-current/driver.log`. Stage logs, commands,
  statuses, fingerprints and tool versions are in
  `.raven/vim-status-independent-evidence.bpF9gnb5/`. Debug and speed each
  passed both suites and the standalone consumer; dependencies passed. The
  reduced Quint checks passed but the full-model gate failed. Lean timed out
  (124); its partial-proof gate also failed. Native commands exited 1 with
  unavailable Metal fixtures. Vim route passed; all three smoke commands
  timed out (124). Timeouts are inconclusive, not passes or proof of failure.
- `mise run test`: exit 1, `.raven/vim-status-independent-current/repository.log`;
  four sprite-cache tests reported `gputest.init: Unavailable`.

This report was edited after the driver's input fingerprint, so that run is
not fresh acceptance evidence. Required work remains: production-corresponding
geometry and UTF-8 proofs and differential vectors in both builds; full
presenter/edit/damage/failure/lease model and directed and seeded production
replay; public Gekko pixel, clipping, contrast, cache, allocation, rollback,
cancellation and in-flight lifetime fixtures; pristine, precise mutant and
restored controls; and rendered native editor assertions for dispatch, failed
search, resize, scale, pointer, Hop, IME and retirement. Investigate the prior
Hop phase mismatch, run native checks on a working Metal device, allow enough
time for Lean and smoke builds, and validate verify-only manifest publication
and freshness end to end. Missing coverage is independent of Metal availability.

# Independent audit: current diagnostic regression

The requested independent audit remains incomplete. The driver now rejects
line-start `FAIL:`, `FAILED:`, `ERROR:`, and unittest `FAILED (...)` markers
even when a command exits zero. Regression cases exercise these markers in
`test_check.py`; the four driver unit tests passed in the dependency stage.
Existing missing-coverage gates remain in place.

The foreground driver exited 1 and published no manifest. Its complete wrapper
log is `.raven/vim-status-audit-current/driver.log`; command statuses, input
fingerprints, tool versions and distinct stage logs are in
`.raven/vim-status-evidence.wBy7kuNt/`. This report edit postdates the input
fingerprint, so the run is not fresh acceptance evidence.

- Debug and speed each passed 17 package and 22 consumer tests and the
  standalone consumer; dependency checks passed (all exit 0).
- Quint's three commands exited 0, but the full-model gate remains failed.
  Lean timed out at 60 seconds (124), which is inconclusive. Vectors and replay
  remain explicit missing-coverage failures.
- Both native commands exited 1; the fixture reports unavailable Metal. All
  three native smoke builds timed out at 60 seconds (124). Vim-route exited 0
  with 100 replayed traces, zero reported leaks and bad frees. Mutation and
  rendered-editor coverage gates remain failed.
- `mise run test` exited 1; four sprite-cache tests could not initialize the
  GPU fixture. Complete log: `.raven/vim-status-audit-current/repository.log`.

Required handoff: production-corresponding geometry and UTF-8 proofs and
independent differential vectors in both builds; complete presenter, edit,
damage, failure and lease model and directed/seeded production replay; public
Gekko pixel, clipping, contrast, allocation, cache, rollback, cancellation and
in-flight lifetime checks; pristine, precise mutant and restored controls; and
rendered editor assertions for dispatch, failed search, scale, resize, pointer,
Hop, IME and retirement. Investigate the earlier Hop phase mismatch, allow
sufficient time for Lean and smoke builds, and validate verify-only manifest
publication and freshness end to end. Run native checks on a working Metal
device. Metal availability does not account for the missing checks or APIs.

# Independent audit: latest foreground verification

The requested independent coverage remains incomplete. No test or driver code
was changed in this retry. The existing driver retains explicit failure gates
for missing production-backed coverage and published no manifest.

The foreground driver exited 1; complete wrapper log:
`.raven/vim-status-test-latest-turn/driver.log`. Stage logs, input fingerprints,
commands, tool versions and statuses are in
`.raven/vim-status-evidence.9h7T6mwg/report.json` and sibling logs. This report
edit postdates the recorded inputs, so the run is not fresh acceptance evidence.
Debug and speed each passed package and external consumer tests and the standalone
consumer; dependencies passed. The reduced Quint check, directed witnesses and
seeded simulations passed, but do not cover the missing production replay. Vim
route passed. Lean and all three native smoke builds timed out at 60 seconds
(exit 124); these results are inconclusive, not passes. Both native commands
exited 1 with unavailable Metal fixtures. The required `mise run test` exited 1:
four sprite-cache tests could not initialize the GPU fixture. Complete log:
`.raven/vim-status-test-latest-turn/repository.log`.

Required handoff before acceptance:

1. Complete production-corresponding geometry and UTF-8 contracts and proofs,
   and independent differential vectors against Odin in debug and speed.
2. Complete the presenter, edit, damage, failure and lease model and replay
   directed and seeded traces against production, comparing every observable.
3. Implement public Gekko pixel, clipping, contrast, allocation, warm-cache,
   rollback, cancellation and in-flight lifetime checks, plus pristine, precisely
   failing mutant and restored controls.
4. Assert rendered native editor dispatch, failed search, resizing, scale,
   pointer, Hop, IME and frame retirement. Investigate the previous Hop phase
   mismatch and run native checks on a working Metal device.
5. Investigate the Lean and smoke build timeouts and validate verify-only
   publication and freshness end to end. Keep all missing-coverage failure gates
   until the corresponding production checks exist and pass.

The configured build root rejected creation of the private run directory; the
completed run used an isolated build root under `/private/tmp`. Metal
unavailability does not explain the missing proofs, replay or fixtures.

# Independent audit: current foreground handoff

The requested independent coverage remains incomplete; no production or test
implementation was added in this retry. The existing driver retains explicit
failure gates. A complete foreground run exited 1 and published no manifest:
`.raven/vim-status-test-current-turn/driver-valid.log`. Its stage logs and
`report.json` are in `.raven/vim-status-valid-evidence.Q3MCAgUg/`. This report
edit postdates the input fingerprint, so that run is not fresh acceptance
evidence.

Debug, speed and dependency stages exited 0. Each build ran 17 package tests,
22 external-consumer tests and the standalone consumer. The reduced Quint
check, nine witnesses and 100 seeded simulations exited 0, but its full-model
gate remains failed. Vim-route exited 0 with 100 replayed traces, zero reported
leaks and bad frees. Lean and each of the three smoke builds reached the
60-second limit (exit 124); these are inconclusive, not passing checks. Both
native commands exited 1 with unavailable GPU fixtures. The required `mise run
test` exited 1 because four sprite-cache tests reported `gputest.init:
Unavailable`; complete log `.raven/vim-status-test-current-turn/repository-valid.log`.

An earlier attempt used an empty temporary-directory variable after the
configured build root denied directory creation; its exit-1 results in
`.raven/vim-status-test-current-turn/driver.log` and `repository.log` are not
valid native or build evidence. The completed run above used an isolated
directory under `/private/tmp`.

Required production-backed handoff remains: geometry and UTF-8 proofs tied to
Odin and differential vectors in both builds; a complete presenter, edit,
damage, failure and lease model with directed and seeded production replay;
public Gekko pixel, clipping, contrast, cache, allocation, rollback,
cancellation and in-flight fixtures; pristine, precisely failing mutant and
restored controls; and rendered editor assertions for dispatch, failed search,
resize, scale, pointer, Hop, IME and retirement. Run native checks on a working
Metal device, investigate the earlier Hop mismatch, and rerun Lean and the
smokes with sufficient time. Verify-only publication and freshness still need
end-to-end validation. Missing coverage is independent of the GPU failure.

# Independent audit: session 6 foreground run

Fixed the evidence driver's skipped-check diagnostic to reject Python unittest's
`OK (skipped=1)` form; added positive and zero-count regression cases. The
production driver unit suite passed as part of the dependency stage.

The complete foreground driver exited 1, with no manifest. Its wrapper log is
`.raven/vim-status-audit-session6-latest/driver.log`; stage logs, command statuses,
input fingerprints and tool versions are in
`.raven/vim-status-audit-evidence.TB5anRSu/report.json` and its sibling logs.
This report edit postdates that run's input fingerprint. Results:

- Debug and speed: exit 0 each; 17 package tests, 22 external-consumer tests,
  and the standalone consumer passed in each build. Dependency stage exit 0.
- Lean command timed out (124); its partial proof also has an explicit coverage
  failure. Quint check, nine witnesses and seeded simulation exited 0, but the
  incomplete model gate fails the stage. Vectors and replay explicitly fail.
- Native tasks both exited 1 with unavailable Metal fixtures and missing fixture
  coverage. Editor route exited 0 (100 replayed traces, zero leaks and bad frees);
  all three smoke tasks timed out (124) while building. These limits do not prove
  the smoke tests would fail if allowed longer. Mutation controls remain missing.
- `mise run test` exited 1: four sprite-cache tests could not initialize
  `gputest` (`Unavailable`). Complete log:
  `.raven/vim-status-audit-session6-latest/repository.log`.

Outstanding production-backed coverage: geometry and UTF-8 contracts tied to
Odin and differential vectors in both builds; the complete presenter, edit,
damage, failure and lease model and directed/seeded production replay adapter;
public Gekko pixel, clipping, contrast, cache, allocation, rollback, cancellation
and in-flight fixtures; pristine, precise mutant and restored controls; and
rendered-window assertions for dispatch, failed search, resize, scale, pointer,
Hop, IME and retirement. Run the native checks on a Metal-capable host and
investigate the Lean audit and smoke build durations. Missing production coverage
is independent of Metal availability. Verify-only successful manifest publication
has not been established. No integrated acceptance is claimed.

# Independent audit: bounded foreground run

The driver now terminates and reaps a timed-out command's process group and
records exit 124, allowing later stages to execute instead of indefinitely
blocking on the Lean wrapper. The timeout regression and the other three
`test_check.py` tests passed as part of the dependency stage (exit 0;
`.raven/vim-status-bounded.feNQ93xZ/deps.log`). Limits are 60 seconds per Lean,
native, and editor command, and 180 seconds for other stage commands. A timeout
is a failure, not evidence that the underlying check would fail given more time.

The complete foreground driver exited 1; its log is
`.raven/vim-status-audit-bounded/driver.log` and its evidence and command
statuses are under `.raven/vim-status-bounded.feNQ93xZ/` in `report.json` and
individual stage logs. No manifest was published. This report edit occurred
after the run and therefore changes a fingerprinted input.

- Debug and speed stages passed, each running 17 production package tests,
  22 external-consumer tests, and the standalone consumer (all exit 0).
  Dependency stage commands also all exited 0.
- The reduced Quint model check, nine directed Rust evaluator witnesses, and
  100 seeded simulations exited 0. The stage still fails its full-model gate.
- Lean exceeded 60 seconds (exit 124). Vectors, replay and mutations explicitly
  fail because their required checks are missing. They did not run commands.
- Native commands both exited 1. Hop route and Metalview fixtures reported
  `gt.init` unavailable. The native stage also fails its coverage gate.
- All four editor commands (Vim route and three smoke tasks) reached the
  60-second limit and exited 124; their partial logs cannot establish results.
- `mise run test` exited 1: four sprite-cache tests reported
  `gputest.init: Unavailable`; complete log
  `.raven/vim-status-audit-bounded/repository.log`.

The independent audit remains incomplete. Required production-backed work:
full geometry and UTF-8 proofs corresponding to Odin and differential vectors
in both builds; complete presenter/edit/damage/failure/lease model and replay
of directed and seeded traces against production; public Gekko pixel, contrast,
clipping, warm-cache, allocation, rollback, cancellation and in-flight checks;
pristine, precisely failing mutant and restored controls; and rendered editor
assertions for dispatch, failed search, resizing, scaling, pointer, Hop, IME and
frame retirement. Investigate the Lean audit delay and run the timed-out route
and smoke regressions to completion with appropriate limits on a Metal-capable
host. Verify-only successful publication and freshness still need end-to-end
validation. Missing coverage is independent of Metal unavailability. No
integrated acceptance is claimed.

# Independent audit: latest independent run

Extended the driver's diagnostic checks to reject positive leak counts written
as `1 leak(s)`, `16 bytes leaked`, or `2 leaked blocks`, with regression
examples. The unit suite passed, exit 0, complete log
`.raven/vim-status-independent-current/unit.log`. The external production
consumer passed 22 tests in each build, exit 0, complete logs
`.raven/vim-status-independent-current/consumer-none.log` and
`.raven/vim-status-independent-current/consumer-speed.log`.

`mise run test` exited 1: four sprite-cache tests could not initialize the
Metal fixture. Complete log `.raven/vim-status-independent-current/repository.log`.
The fresh driver was interrupted in its Lean stage after it did not return;
terminal exit 130. The incomplete wrapper log is
`.raven/vim-status-independent-current/driver.log`, and the partial Lean log is
`.raven/vim-status-independent-evidence.igo7S0sx/lean.log`. No subsequent
stage ran and no manifest was produced. This report edit postdates that run.

The independent audit remains incomplete: production-corresponding geometry
and UTF-8 proofs and differential vectors in both builds; a complete presenter,
edit, damage, failure and lease model and production replay; public Gekko pixel,
clipping, contrast, allocation, cache, rollback, cancellation and in-flight
fixtures; pristine, precisely failing mutant and restored controls; rendered
editor dispatch, failed-search, geometry, scale, pointer, Hop, IME and frame
retirement checks; and end-to-end verify-only publication and freshness checks.
Investigate the Lean wrapper non-return and previous Hop mismatch, then run the
full driver and native regressions with a working Metal device. The existing
explicit missing-coverage gates remain in place. No integrated acceptance is
claimed.

# Independent audit: current retry

Corrected the driver's diagnostic scanner to accept a zero count in “0 leaked
allocations”, while still rejecting a positive count including 10. The driver
unit suite passed, exit 0 (`.raven/vim-status-audit-final-turn/unit-final.log`).
The external production consumer passed 22 tests in debug, exit 0
(`.raven/vim-status-audit-final-turn/consumer.log`). The isolated verifier unit
suite passed, exit 0 (`.raven/vim-status-audit-final-turn/verify-unit.log`);
this does not establish production manifest publication. `mise run test` exited
1: four sprite-cache tests could not initialize the Metal fixture
(`.raven/vim-status-audit-final-turn/repository-final.log`).

The fresh full driver was interrupted with terminal exit 130 while the Lean
kernel audit remained active after printing theorem dependencies. Its incomplete
wrapper log is `.raven/vim-status-audit-final-turn/driver.log`; the partial stage
log is `.raven/vim-status-final-evidence.96ZUf4wF/lean.log`. No later stages ran,
no manifest was published, and the attempt predates the diagnostic correction.
The kernel audit subprocess captures its output until exit, so the printed
list is not evidence of successful completion.

The independent audit remains incomplete. Required production-backed work:
full geometry and UTF-8 proofs tied to Odin and differential vectors in both
builds; complete presenter, edit, damage, failure and lifetime model and
production replay of directed and seeded traces; public Gekko pixel, clipping,
contrast, allocation, cache, rollback, cancellation and in-flight fixtures;
pristine, precisely failing mutant and restored controls; rendered editor
assertions for real dispatch, failed search, geometry, scale, pointer, Hop,
IME and frame retirement. Investigate the Lean audit non-return and prior Hop
phase mismatch, then run the complete fresh driver and native regressions on a
Metal-capable host. Verify-only successful publication remains unvalidated.
Retain explicit missing-coverage gates; Metal unavailability does not explain
missing production coverage. No integrated acceptance is claimed.

# Independent audit: lease invalid requests

Added a production lease regression covering out-of-range slots and pages and
stale generations while a live lease pins page 15. It checks that rejected
requests leave that pin and phase intact and that normal release clears it.
This is a unit-level check, not presenter or GPU replay.

The updated package suite passed all 17 tests in debug and speed, exit 0;
complete logs `.raven/vim-status-test-lease-audit/final-none.log` and
`.raven/vim-status-test-lease-audit/final-speed.log`.

The driver unit tests and isolated verifier tests passed, exit 0; complete logs
`.raven/vim-status-test-lease-audit/unit.log` and `verify-unit.log`. Before the
lease test edit, the full driver was interrupted in the Lean wrapper after it
printed theorem dependencies but did not return. The foreground session exited
130; `.raven/vim-status-test-lease-audit/driver.log` and the stage log in the
path recorded by `evidence-path.txt` are incomplete. No manifest was published;
that attempt also predates the test and report edits. `mise run test` after the
edit exited 1: four sprite-cache cases could not initialize the GPU fixture;
complete log `.raven/vim-status-test-lease-audit/repository-final.log`.

Required production-backed work remains: full geometry and text proofs tied to
production and differential vectors in both builds; complete presenter, edit,
damage, failure, and lease model and directed and seeded production replay;
public Gekko pixel, clipping, contrast, cache, allocation, cancellation,
rollback and in-flight fixtures; rendered editor input, failed-search, resize,
scale, pointer, Hop, IME and retirement assertions; and pristine, precise mutant
and restored controls. Keep the driver's explicit missing-coverage failures.
Diagnose the Lean wrapper non-return, run a fresh complete driver, validate the
verify-only successful manifest path, and run native regressions on a working
Metal host. The device failure does not explain missing implementation. No
integrated acceptance is claimed.

# Independent audit: current foreground run

The driver now rejects positive leak counts in the form `1 leaked resource` or
`2 leaked objects`; its unit test covers these and a zero count. Driver unit
tests passed, exit 0, `.raven/vim-status-audit-this-turn/unit-final.log`. The
existing verifier's isolated acceptance-path tests passed, exit 0,
`.raven/vim-status-audit-this-turn/verify-unit.log`; this is not a successful
production manifest publication.

Production package tests passed 17 cases and external consumer tests passed
22 cases, in both debug and speed, exit 0. Complete logs are
`.raven/vim-status-audit-this-turn/package-none.log`, `package-speed.log`,
`consumer-none.log`, and `consumer-speed.log` (the latter three in the same
directory). `mise run test` exited 1 because four sprite-cache tests could not
initialize the Metal fixture; complete log
`.raven/vim-status-audit-this-turn/repository.log`.

The fresh driver was interrupted after the Lean wrapper printed its theorem
dependencies but did not return. The foreground session terminated on
interrupt, without a numeric shell status; its incomplete log is
`.raven/vim-status-audit-this-turn/driver.log`, and the partial stage log is
`.raven/vim-status-current-audit.uZiNetQm/lean.log`. Later stages did not run
and no manifest was published. This report edit postdates its fingerprints.

Outstanding production-backed work remains: full geometry and UTF-8 proofs
and differential vectors in both builds; the complete presenter, edit, damage,
failure and lifetime model and directed and seeded production replay adapter;
public Gekko pixel, clipping, contrast, allocation, cache, in-flight, rollback
and cancellation fixtures; rendered editor input, failed-search, resize,
scale, hit-test, Hop, IME and retirement assertions; and pristine, precisely
failing mutant and restored controls. The driver's explicit coverage gates
must remain until these checks exist and pass. Diagnose the Lean wrapper delay
and earlier Hop mismatch, validate fresh verify-only publication end to end,
and execute all native regressions on a Metal-capable host. Metal
unavailability does not account for the missing coverage. No integrated
acceptance is claimed.

# Independent audit: backing-scale boundary

Added an external-consumer test against production `split`: a backing scale of
64 is accepted on each axis and 64.01 is rejected, both with and without the
status bar. Updated the driver's reviewed consumer inventory from 21 to 22.
The corrected consumer suite passed in debug and speed, 22 tests each, exit 0:
`.raven/vim-status-test-scale/consumer-none-final.log` and
`.raven/vim-status-test-scale/consumer-speed-final.log`. The first run exposed
a syntax error in the new test and exited 1; it was corrected before these
passing runs. Driver unit tests passed, exit 0:
`.raven/vim-status-test-scale/unit.log`. `mise run test` exited 1 because four
sprite-cache tests reported `gputest.init: Unavailable`; complete log:
`.raven/vim-status-test-scale/repository.log`.

A fresh full driver attempt was interrupted, terminal exit 130, after the Lean
command printed theorem dependencies but did not return. Its incomplete driver
log is `.raven/vim-status-test-scale/driver-final.log`, and its partial stage
log is `.raven/vim-status-scale-final.jPob6YGm/lean.log`. No later stages ran
and no manifest was published. The earlier attempt was also interrupted (exit
130) after a source correction made its fingerprint stale. These are not
passing checks. This report edit postdates the fresh attempt's fingerprint.

The requested independent audit and driver remain incomplete. Before removing
any fail-closed gate, the handoff requires: production-corresponding geometry
and UTF-8 proofs and differential vectors in both builds; the complete presenter,
edit, damage, failure and lifetime model and directed and seeded production
replay; public Gekko pixel, clipping, contrast, allocation, cache, failure,
cancellation and in-flight fixtures; pristine, precisely failing mutant and
restored controls; and rendered native editor assertions for actual dispatch,
failed search, geometry, scaling, pointer, Hop, IME and frame retirement. The
verify-only publication and freshness path needs end-to-end validation. Diagnose
the non-returning Lean wrapper and the previous Hop mismatch, then run the full
driver and native regressions on a Metal-capable host. Metal unavailability does
not explain the missing coverage. No integrated acceptance is claimed.

# Independent audit: latest foreground retry

The driver unit suite passed (exit 0), complete log
`.raven/vim-status-audit-session/unit.log`. `mise run test` exited 1: four
sprite-cache tests could not initialize the Metal fixture. Complete log:
`.raven/vim-status-audit-session/repository.log`.

The fresh driver was interrupted after the Lean wrapper printed theorem
dependencies but remained active. The foreground session terminated with exit
130; `.raven/vim-status-audit-session/driver.log` is the incomplete wrapper
log and `.raven/vim-status-audit-session-evidence.hE9sVSeo/lean.log` is the
partial stage log. No later stage ran and no manifest was published. The
configured build volume rejected creation of a private run directory; this
attempt used an isolated `/private/tmp` build root. This report edit postdates
the attempt's fingerprints.

The independent checks and driver are not complete. Required handoff:
production-corresponding geometry and UTF-8 proofs and differential vectors in
both builds; the complete presenter, edit, damage, failure and lifetime model
and production replay of directed and seeded traces; public Gekko pixel,
clipping, contrast, allocation, cache, failure, cancellation and in-flight
fixtures; rendered editor dispatch, failed search, geometry, scale, pointer,
Hop, IME and retirement assertions; and pristine, precisely failing mutant and
restored controls. The driver explicitly fails these missing areas. Its
verify-only successful publication and freshness path still needs validation.
Investigate the Lean wrapper delay and earlier Hop phase mismatch, and run the
full fresh audit and native regressions on a Metal-capable host. Metal
unavailability does not account for the missing coverage. No integrated
acceptance is claimed.

# Independent audit: bad-free diagnostic and foreground retry

The evidence driver now rejects positive counts written as `1 bad free` or
`2 bad frees`, and its diagnostic regression covers both along with the zero
count. The driver unit suite passed (exit 0), complete log
`.raven/vim-status-audit-new-turn/unit.log`. `mise run test` exited 1; four
sprite-cache tests reported `gputest.init: Unavailable`. Complete log:
`.raven/vim-status-audit-new-turn/repository.log`.

The fresh driver was interrupted while `raven-lean prove` had printed theorem
dependencies but had not returned. The foreground session ended on interrupt;
the shell did not capture a numeric exit status. The incomplete wrapper log is
`.raven/vim-status-audit-new-turn/driver.log` and the partial Lean log is
`.raven/vim-status-new-turn.VpNtBzDE/lean.log`. No later stages ran and no
manifest was published. This report postdates the driver's fingerprint.

Outstanding work remains: production-corresponding geometry and UTF-8 proofs
and differential vectors in both builds; the complete presenter, edit, damage,
failure and lifetime model and production replay; public Gekko pixel, contrast,
clipping, allocation, cache, failure, cancellation and in-flight checks;
rendered editor dispatch, failed-search, geometry, scale, pointer, Hop, IME and
retirement checks; and pristine, precisely failing mutant and restored controls.
The driver must continue to fail those stages until production-backed coverage
exists. Diagnose the Lean wrapper delay and previous Hop phase mismatch, verify
the success-only publication path, and run a fresh full audit and native
regressions on a working Metal host. No integrated acceptance is claimed.

# Independent audit: current capacity inventory

The production suite now contains 17 tests. Updated the fail-closed driver's
reviewed inventory and its positive and negative inventory tests accordingly;
the consumer inventory remains 19. The driver unit suite passed, exit 0:
`.raven/vim-status-audit-latest/unit.log`.

`mise run test` exited 1: four sprite-cache tests could not initialize the
Metal fixture. Complete log: `.raven/vim-status-audit-latest/repository.log`.

A fresh full driver attempt was interrupted with terminal exit 130 after its
Lean wrapper printed theorem dependencies but did not return. Its incomplete
log is `.raven/vim-status-audit-latest/driver-final.log`, with stage output in
`.raven/vim-status-independent.5psmt8nx/lean.log`. This is not passing evidence.
An earlier wrapper attempt also exited 130. No manifest was published.

To exercise the remaining checks, a separately labeled partial invocation ran
the existing driver with the Lean stage omitted. It was interrupted with
terminal exit 130 during `smoke:mac-vim`; it did not finish and cannot publish
integrated evidence. Its log is `.raven/vim-status-audit-latest/partial.log`;
stage logs are under `.raven/vim-status-partial.1_v8ydq1/`. Results already
completed in those stage logs:

- Debug and speed: production package 17 tests, external consumer 19 tests,
  standalone consumer, all commands exit 0 (`debug.log`, `speed.log`).
- Reduced Quint model: eight directed witnesses and 100 seeded simulations
  passed, all commands exit 0; the stage fails its missing full-model gate
  (`quint.log`).
- Dependency checks: all three commands exit 0 (`deps.log`).
- Native: mac and metalview commands exit 1; GPU fixtures unavailable
  (`native.log`).
- Vim-route: exit 0, 100 traces, zero leaks and bad frees (`editor.log`).
  `smoke:mac` exited 1; `smoke:mac-vim` was interrupted and `smoke:mac-hop`
  did not run. The editor stage log is incomplete.

Required handoff: complete production-corresponding geometry and UTF-8 Lean
contracts and differential vectors in both builds; complete the presenter,
cache, edit, damage, failure and lifetime model and replay directed and seeded
traces against production observables; implement Gekko pixel, contrast,
clipping, allocation, warm-cache, in-flight, rollback and cancellation checks;
add rendered native editor input, failed-search, geometry, scale, pointer,
Hop, IME and retirement assertions; implement pristine, precisely failing
mutant and restored controls. Diagnose the Lean wrapper non-return and the
earlier Hop phase mismatch, then run a fresh full driver and all native
regressions on a working Metal host. The existing missing-coverage gates must
remain until actual production checks satisfy them. Verify-only publication
and a full fresh successful manifest remain unverified. No integrated success
is claimed.

# Independent audit: control-range boundaries

Added a production `bounded_text` vector for both edges of the C0, C1 and
Unicode line-separator replacement ranges, including neighboring characters
that must remain unchanged. This is a concrete decoder and sanitizer test; it
is not a proof of production correspondence.

- Production package: debug and speed each passed 16 tests, exit 0; complete
  logs `.raven/vim-status-audit-current-turn/vim_status-none-final.log` and
  `.raven/vim-status-audit-current-turn/vim_status-speed.log`.
- External consumer: debug and speed each passed 19 tests, exit 0; complete
  logs `.raven/vim-status-audit-current-turn/vim_status-consumer-none.log` and
  `.raven/vim-status-audit-current-turn/vim_status-consumer-speed.log`.
- Eight directed reduced-model Rust evaluator witnesses passed, exit 0;
  `.raven/vim-status-audit-current-turn/quint.log`. This is not production replay.
- Driver unit tests passed, exit 0; `.raven/vim-status-audit-current-turn/unit.log`.
- `mise run test` exited 1; four sprite-cache tests could not initialize Metal.
  Complete log `.raven/vim-status-audit-current-turn/repository-final.log`.
- The driver was interrupted with terminal exit 130 after the Lean wrapper
  printed theorem dependencies but did not return. Its incomplete wrapper log
  is `.raven/vim-status-audit-current-turn/driver.log`; the evidence directory
  is recorded in `.raven/vim-status-audit-current-turn/evidence-path.txt`.
  No later stages ran and no manifest was published. The test and report edits
  postdate that attempt, so its fingerprint is stale as well.

Required handoff: complete production-corresponding geometry and UTF-8 proofs
and differential vectors in both builds; finish the presenter, edit, damage,
failure and lifetime model and directed and seeded production replay adapter;
implement Gekko pixel, contrast, clipping, allocation, warm-cache, in-flight,
cancellation and failure checks; add rendered native editor input, failed
search, resizing, scale, pointer, Hop, IME and retirement assertions; and add
pristine, precisely failing mutant and restored controls. The driver retains
explicit missing-coverage failures. Investigate the Lean wrapper's non-return
and the earlier Hop phase mismatch, validate the verify-only successful
publication path, and run fresh integrated and native checks on a working Metal
host. No integrated acceptance is claimed.

# Independent audit: upload rollback witness

The driver now requires the `uploadFailureRollback` directed Quint witness in
addition to the prior seven. All eight passed using the Rust evaluator (exit 0,
`.raven/vim-status-audit-upload/witnesses.log`). This validates the reduced model
only, not production replay. Driver unit tests passed (exit 0,
`.raven/vim-status-audit-upload/unit.log`). `mise run test` exited 1 because
four sprite-cache tests reported `gputest.init: Unavailable`; complete log
`.raven/vim-status-audit-upload/repository.log`.

The fresh driver was interrupted while its Lean wrapper had not returned;
the foreground command exited 130. The incomplete driver and stage logs are
`.raven/vim-status-audit-upload/driver.log` and
`.raven/vim-status-upload-evidence.N3M1sXgl/lean.log`. No manifest was published.
An initial attempt could not create its private run directory on the configured
volume and was interrupted; the completed checks used a private run under
`/private/tmp`. The report update also invalidates that attempt's fingerprint.

Required handoff remains:

1. Complete geometry and text Lean contracts and establish correspondence with
   production; run independent production differential vectors in both builds.
2. Complete the presenter, cache, edit, damage, and failure model and typed
   production replay comparing every observable after directed and seeded steps.
3. Implement public Gekko pixel, clipping, allocation, warm-cache, failure,
   cancellation, and in-flight checks. Add rendered native Vim editor input,
   failed-search, resize, scale, pointer, Hop, IME, and retirement assertions.
   Run on a working Metal host and investigate the earlier Hop phase mismatch.
4. Implement pristine, precisely failing mutant, and restored controls. Retain
   the explicit missing-coverage failures until checks exist. Validate the
   verify-only publication success path and rerun the complete fresh audit and
   native regressions; diagnose the non-returning Lean wrapper.

No integrated acceptance is claimed.

# Independent audit: generation exhaustion inventory

The production evidence driver now requires the `generationExhaustion` directed
Quint witness. All seven directed witnesses passed with the Rust evaluator
(exit 0, `.raven/vim-status-audit-dec17-current/quint.log`). This exercises
the reduced model, not production replay. The driver unit suite passed (exit 0,
`.raven/vim-status-audit-dec17-current/unit.log`). Production package and
external consumer tests passed in both debug and speed (four exit-0 logs in
`.raven/vim-status-audit-dec17-current/`).

`mise run test` exited 1: four sprite-cache tests could not initialize Metal
(`gputest.init: Unavailable`). Complete log and status:
`.raven/vim-status-audit-dec17-current/repository.log`. The full driver stalled
in the Lean wrapper and was interrupted; the owning foreground command exited
130. Its partial output is `.raven/vim-status-audit-dec17-current/driver.log`
and `.raven/vim-status-evidence.ukjr5rob/lean.log`; neither is passing
evidence. No manifest was published. This report postdates the attempted
fingerprint, so a new audit is required even if that attempt is resumed.

Required handoff remains:

1. Complete the geometry and text Lean contracts with production correspondence
   and independent differential vectors against production in both builds.
2. Complete the presenter, cache, edit, damage, failure and lifetime model; add
   typed directed and seeded replay against production observables after each
   transition. The seven witnesses cover only the reduced model.
3. Add production-backed public Gekko pixel, clipping, contrast, allocation,
   cache, in-flight, failure and cancellation checks; add rendered native Vim
   editor input, failed-search, resize, scale, pointer, Hop, IME and retirement
   assertions. Diagnose the earlier Hop phase mismatch and execute on a host
   with working Metal.
4. Add pristine, precisely failing mutant and restored controls; replace the
   driver's explicit missing-coverage failures only with real production checks.
   Verify verify-node-only atomic publication and a fresh success path. Diagnose
   the Lean wrapper stall and rerun the complete driver and native regressions.

No integrated acceptance is claimed.

# Independent audit: completed foreground run

Added production `bounded_text` cases for zero-byte budgets, multibyte scalars at both selection edges, control replacement, empty input, and invalid budgets. The production package passed all 16 tests in debug and speed (exit 0): `.raven/vim-status-audit-turn/package-none.log` and `.raven/vim-status-audit-turn/package-speed.log`. Driver unit tests passed (exit 0): `.raven/vim-status-audit-turn/unit.log`. `mise run test` exited 1: four sprite-cache tests reported `gputest.init: Unavailable`, complete log `.raven/vim-status-audit-turn/repository-final.log`. An earlier attempt failed because its temporary root was not writable; the completed runs used a private writable build root.

The foreground driver completed with exit 1: `.raven/vim-status-audit-turn/check.log`. Its stage logs, commands, exit statuses and input fingerprints are in `.raven/vim-status-turn.cEoN261P/`; no manifest was published. Debug, speed and dependency stages passed. Partial Lean and reduced Quint commands passed, but their coverage gates failed. Native mac and metalview commands each exited 1. Vim-route passed 100 traces with zero leaks and bad frees; all three smoke commands exited 1 with no Metal device available. The Lean wrapper did return in this run. This report edit postdates the recorded fingerprint, so this is historical evidence, not a fresh acceptance run.

Required production handoff:

1. Prove the complete geometry and UTF-8 selection, sanitization, clipping, buffer and retry contracts with production correspondence; run independent differential vectors against production in debug and speed.
2. Complete the presenter, cache, edit, damage, failure and lifetime model and implement typed production replay of directed and seeded traces, comparing every observable.
3. Implement public Gekko pixel, clipping, contrast, allocation, warm-cache, upload, in-flight, failure and cancellation checks and rendered native editor assertions for dispatch, failed search, resize, scale, pointer, Hop, IME and retirement. Run on a working Metal host and resolve the earlier Hop phase mismatch.
4. Implement pristine, precisely failing mutant and restored controls. Replace the driver's explicit missing-coverage failures only with real production checks. Verify the success-only, verify-node publication and freshness path, then rerun and inspect the entire fresh audit and native regression group.

These coverage and production dependencies remain unfinished; no integrated acceptance is claimed.

# Independent audit: current run

## Stale-generation witness audit

The driver now requires `stalePreparation` in addition to the five existing
directed witnesses. The Rust evaluator passed all six (exit 0,
`.raven/vim-status-final-quint.log`); this exercises the reduced model, not
production replay. Driver unit tests passed (exit 0,
`.raven/vim-status-final-unit.log`). Production package and external consumer
tests passed in both debug and speed (16 and 19 tests respectively, exit 0);
complete logs are `.raven/vim-status-final-{none,speed}-odin-vim_status.log`
and `.raven/vim-status-final-{none,speed}-odin-vim_status-consumer.log`.

`mise run test` exited 1: four sprite-cache tests could not initialize Metal.
The complete log is `.raven/vim-status-final-repository.log`. The fresh driver
attempt was interrupted (exit 130) after the Lean wrapper printed its axiom
audit but did not return. Its partial stage output is
`.raven/vim-status-final-audit.lws5SSfc/lean.log`; it is not proof evidence.
No integrated manifest was produced. An earlier attempt could not create its
temporary directory at the configured build root and was interrupted (exit
130); the retry used a private writable build root.

Outstanding handoff: establish full geometry and text proofs and differential
vectors against production in both builds; complete the presenter, edit and
failure model and production replay of directed and random traces; implement
public Gekko pixel, clipping, contrast, cache, allocation, in-flight, failure
and cancellation checks; add rendered native editor input, failed-search,
geometry, Hop, IME and lifecycle assertions; implement pristine, precisely
failing mutant and restored controls. The driver's missing-coverage gates must
remain failures until those checks exist. Diagnose the non-returning Lean
wrapper and the earlier Hop phase mismatch, validate verify-only publication,
and run the complete fresh audit and native regressions on a working Metal host.

## Foreground seam retry

The production macOS seam boundary regression passed (one test, exit 0):
`.raven/vim-status-independent-focused.log`. The evidence driver unit suite
passed (three tests, exit 0): `.raven/vim-status-independent-unit.log`.
`mise run test` exited 1: four sprite-cache tests reported
`gputest.init: Unavailable`; complete log
`.raven/vim-status-independent-repository.log`.

A fresh driver attempt was interrupted with terminal exit 130 after the Lean
wrapper printed the axiom audit and did not return. Its incomplete output is
`.raven/vim-status-independent-current.log`, with the partial stage log under
`.raven/vim-status-independent.OtUaEUQu/lean.log`. No later driver stages ran,
and no manifest was published. These are not complete verification evidence.
The current driver explicitly fails the missing coverage listed below; no new
production coverage or driver implementation was added in this retry.

The outstanding handoff is unchanged: finish geometry and UTF-8 proofs and
production differential vectors in both build modes; implement the complete
presenter, edit and failure model and production replay; add production Gekko
pixel, cache, allocation and lifetime checks and rendered editor assertions;
and provide precise pristine, failing mutant and restored controls. Investigate
the Lean wrapper's failure to return and the earlier Hop phase mismatch, then
run the complete driver and native regressions on a host with working Metal.
Verify the success-only publication path through the verify node. None of these
requirements is established by the seam regression.

## Complete foreground audit: four cache witnesses

The driver now runs and requires the `outOfOrderPublication` Rust-evaluator
witness alongside the other three directed cache witnesses. This checks the
reduced model only, not the production presenter. All four passed separately
(exit 0, `.raven/vim-status-audit-latest/quint.log`) and in the driver.
The driver unit tests passed (exit 0, `.raven/vim-status-audit-latest/unit.log`).

The fresh driver completed with exit 1; complete log
`.raven/vim-status-audit-latest/check.log` and stage logs and report in
`.raven/vim-status-audit.d1L99EPd/`. Lean and its axiom audit, all three Quint
commands, debug and speed production package and external consumer tests,
standalone consumers, and dependency checks exited 0. The model and proof stages
still fail their explicit coverage gates. Vim-route exited 0 with 100 replayed
traces, zero leaks and zero bad frees. Mac and metalview suites exited 1; GPU
fixtures returned `Unavailable`. All three smoke commands exited 1 because no
Metal device was available. The separate `mise run test` exited 1 due to four
sprite-cache GPU fixture failures; complete log
`.raven/vim-status-audit-latest/mise-test.log`. No manifest was published.
This report was updated after the audit, so its input fingerprint is historical;
a fresh audit is required for acceptance.

Outstanding production coverage and dependencies:

1. Full geometry and UTF-8 contracts with proofs and differential vectors
   executed against production Odin in debug and speed; current arithmetic
   lemmas do not establish correspondence with production.
2. Complete presenter/cache/edit/damage/failure model and production replay
   adapter comparing observables after every directed and seeded transition.
3. Public Gekko fixture tests for pixels, clipping, unchanged-frame work,
   allocation, cache bounds, failure, cancellation and in-flight lifetime.
4. Rendered native Vim window assertions for input and failed search, resize,
   scale, pointer, Hop, IME and retirement; rerun on a working Metal host and
   investigate the prior Hop phase mismatch.
5. Precisely identified pristine, failing mutant and restored controls, plus
   success-path validation of freshness and atomic verify-only publication.

The driver's explicit missing-coverage gates remain failures. This work has not
completed the requested independent coverage or acceptance evidence.

## Foreground retry: non-Vim geometry (incomplete)

Added an external consumer check over 3,200 non-Vim geometry combinations.
It checks that the editor retains the drawable and that scales above the API's
64 limit are rejected. The first oracle incorrectly expected those scales to
succeed; both initial runs failed, and the corrected runs passed. This is a
geometry API check, not a rendered-window test.

- Driver unit tests: exit 0, `.raven/vim-status-independent-dec17/driver-unit.log`.
- Consumer debug and speed: exit 0, 19 tests each, complete logs
  `.raven/vim-status-independent-dec17/consumer-none-final.log` and
  `.raven/vim-status-independent-dec17/consumer-speed-final.log`.
- `mise run test`: exit 1, `.raven/vim-status-independent-dec17/repository.log`;
  four sprite-cache tests reported `gputest.init: Unavailable`.
- The fresh driver was interrupted while the Lean wrapper had not returned;
  `.raven/vim-status-independent-dec17/check.log` and
  `.raven/vim-status-independent-evidence.Hv31XY0g/lean.log` are incomplete.
  No terminal driver status was captured and no manifest was published.

The handoff remains: full Lean geometry and text contracts and production
vectors in both builds; full presenter, edit and failure model and directed
and random production replay; production Gekko pixel, clipping, cache,
allocation, failure and in-flight checks; rendered editor input, failed
search, resize, scale, pointer, Hop, IME and lifecycle tests; and pristine,
precisely failing mutant and restored controls. The driver explicitly fails
these missing coverage stages. Its publication path and freshness guarantees
still require successful end-to-end verification by the verify node. Run a
complete fresh audit and native regressions on a working Metal host.

## Foreground retry: skip diagnostics and production suites (incomplete)

Expanded the evidence driver's skip detection for reports such as `1 test was
skipped`, `2 checks were skipped`, and `tests skipped: 3`, and added controls
for those formats and a zero count. The driver unit test exited 0; complete log
`.raven/vim-status-test-this-turn/driver-unit-final.log`. An initial test run
exited 1 because the existing generic pattern rejected `tests skipped: 0`; that
test defect was corrected before the final run.

Production status package and external consumer tests each passed in debug and
speed, with 16 and 18 tests respectively and exit 0. Complete logs are
`.raven/vim-status-test-this-turn/{none,speed}-odin-vim_status.log` and
`.raven/vim-status-test-this-turn/{none,speed}-odin-vim_status-consumer.log`.
`mise run test` exited 1; complete log
`.raven/vim-status-test-this-turn/repository.log`. Four sprite-cache tests
failed because `gputest.init` reported `Unavailable`.

The fresh driver attempt was interrupted with exit 130 while `raven-lean prove`
was still running after printing theorem dependencies. Its incomplete log is
`.raven/vim-status-test-this-turn/check.log`, and the partial Lean stage log is
`.raven/vim-status-test-turn.d7tenF5I/lean.log`. Neither is passing evidence;
the driver and this report changed after the attempt. No manifest was produced.

Required handoff remains: full geometry and UTF-8 proofs and debug/speed
production differential vectors; a complete presenter, cache, edit, damage and
failure model with directed and seeded production replay; public Gekko pixel,
clipping, allocation, warm-cache, failure, cancellation and in-flight checks;
rendered native Vim window input, failed search, geometry, Hop, IME and lifecycle
checks; and pristine, precisely failing mutant and restored controls. Replace
the driver's explicit missing-coverage failures only after implementing those
checks, finish and test its verify-only publication and freshness contract,
and rerun the audit and native regressions on a working Metal host. The current
driver is fail-closed and does not supply integrated success evidence.

## Test inventory gate retry (incomplete)

The evidence driver now requires the debug and speed logs to contain exactly
the reviewed production package and external consumer success summaries: 16
and 18 tests, in that order. Missing, extra, reduced, or unsuccessful summaries
fail the stage. The driver unit test covers those cases; its complete log is
`.raven/vim-status-test-inventory/driver-unit.log` (exit 0, three tests).
This count gate does not prove the tests cover the requested native behavior.

The fresh driver attempt was interrupted (exit 130) after the Lean wrapper
printed theorem dependencies but failed to exit. Its incomplete log is
`.raven/vim-status-test-inventory/check.log`; the partial stage output is in
`.raven/vim-status-inventory.vqkTVLYx/lean.log`. It is not acceptance evidence;
no manifest was published. `mise run test` exited 1 with four sprite-cache
tests reporting `gputest.init: Unavailable`; complete log:
`.raven/vim-status-test-inventory/mise-test.log`.

The debug production package (16 tests) and external consumer (18 tests)
both exited 0; complete logs are `.raven/vim-status-test-inventory/none-odin-vim_status.log`
and `.raven/vim-status-test-inventory/none-odin-vim_status-consumer.log`.
The speed package build did not finish and was interrupted (exit 130):
`.raven/vim-status-test-inventory/speed-odin-vim_status.log` is incomplete;
the speed consumer did not run. Neither interrupted command is a pass.

Required handoff remains: full Lean geometry and text contracts with vectors
against production in both builds; complete presenter/edit Quint model and
production replay of directed and seeded traces; production Gekko pixel,
cache, allocation, failure and in-flight checks; native rendered editor input,
geometry and lifecycle checks; and precise pristine, failing mutant and
restored controls. Replace the driver's explicit missing-coverage failures only
when those checks exist, then run the full driver and native regressions on a
working Metal host. Only the verify node may publish integrated evidence.

## Foreground audit retry: diagnostic and stage results (incomplete)

The driver now rejects a standalone `Validation error` diagnostic, with a
regression case in `test_check.py`. Its two tests passed, exit 0; complete log
`.raven/vim-status-test-current-run/driver-unit.log`. An experimental command
timeout was removed after a wrapper continued writing after its timeout; it did
not safely account for child processes. The audit was run with that experimental
version, so the timed-out commands are incomplete and its fingerprints became
stale when the timeout was removed. Do not use it as acceptance evidence.

The audit exited 1; complete driver log
`.raven/vim-status-test-current-run/check.log`, and per-stage logs and report in
`.raven/vim-status-evidence.PvYm3h49/`. Debug and speed production package,
consumer, and standalone checks passed; dependency checks passed. The reduced
Quint model's three Rust witnesses and seed 12345 simulation passed, but the
coverage gate failed. Vim-route passed 100 replay traces with zero reported
leaks and bad frees. Mac and metalview tests failed; the three smoke commands
and Lean wrapper timed out during this experimental run and are incomplete.
No manifest was published. `mise run test` exited 1; complete log
`.raven/vim-status-test-current-run/mise-test.log`: four sprite-cache tests
reported `gputest.init: Unavailable`.

Handoff still required, against production rather than substitutes:

1. Full Lean geometry and UTF-8 contracts and differential vectors in both
   build modes; current proofs do not establish correspondence to Odin.
2. Complete presenter and edit model and production replay adapter comparing
   all observables for directed and seeded traces.
3. Public Gekko pixel, clipping, cache, allocation, failure and in-flight
   checks under Metal validation; rendered native window input, search, resize,
   scale, pointer, Hop, IME and retirement checks on a working Metal host.
4. Precise pristine, failing mutant and restored controls. Replace each explicit
   missing-coverage gate with its real check, then run a fresh audit and the
   unchanged regressions. Only the verify node may publish integrated evidence.

The driver is fail-closed, not complete: its missing stages are explicit
failures and no successful integrated evidence is claimed.

## Diagnostic audit retry, 2026-12-17 (incomplete)

The evidence driver's diagnostic gate now rejects nonzero leak and bad-free
counts, failed-test summaries, and Metal validation errors, with positive and
zero-count controls. `python3 -B odin/vim_status/test_check.py` exited 0;
complete log `.raven/vim-status-test-20261217/diagnostics.log`.

The fresh driver run was interrupted with exit 130 after the Lean stage printed
axiom dependencies but did not finish; `.raven/vim-status-test-20261217/check-clean.log`
and `.raven/vim-status-evidence.6wxvOJSI/lean.log` are incomplete logs, not
passing evidence. An earlier attempt also exited 130 after its temporary
directory creation was denied. No manifest was published. `mise run test`
exited 1; complete log `.raven/vim-status-test-20261217/mise-test-final.log`.
Four sprite-cache tests could not initialize the Metal fixture.

Still required: full Lean geometry and UTF-8 contracts and debug/speed
production differential vectors; complete presenter and edit model and
production replay; public Gekko pixel, cache, allocation, cancellation and
failure checks; rendered native editor input and geometry tests; precise
pristine/mutant/restored controls; and a completed success-capable evidence
driver with verified freshness and publication. The current driver's explicit
missing-coverage gates remain in place. Run all stages on a working Metal host.
This retry does not complete the independent checks or the evidence driver.

## Foreground retry: snapshot ownership and model witnesses

Added an external consumer test of the production formatter's borrowed snapshot
fields and caller-owned output. The driver now runs both directed cache model
witnesses through the Rust evaluator. Neither check establishes rendering or
production model replay.

The fresh driver exited 1; complete log `.raven/vim-status-test-current/check.log`
and stage logs and report under `.raven/vim-status-evidence.KomAnF9d/`. Debug
and speed each passed 13 package tests, 16 consumer tests and the standalone
consumer. Dependency checks passed. Both Rust-evaluator witnesses and seeded
100-trace simulation passed, while the model coverage gate correctly failed.
Vim-route passed 100 replays with zero reported leaks and bad frees; mac and
metalview fixture tests and all three native smokes failed. No manifest was
published. This report edit postdates the fingerprints: acceptance requires a
new audit after all source and report changes.

`python3 -B odin/vim_status/test_check.py` exited 0, complete log
`.raven/vim-status-test-current/path.log`. `mise run test` exited 1, complete
log `.raven/vim-status-test-current/mise-test.log`: four sprite-cache tests
reported `gputest.init: Unavailable`.

Required handoff remains:

1. Complete the full Lean geometry and UTF-8 contracts and differential vectors
   against production Odin in debug and speed.
2. Complete the presenter/edit cache model and a production transition replay
   adapter, including directed and seeded traces and all observable comparisons.
3. Add public Gekko pixel, clipping, lifetime, resource failure, cancellation,
   allocation and warm-cache checks under Metal validation; add instrumentation
   where production APIs cannot expose the required measurements.
4. Add rendered native window assertions for key transitions, failed searches,
   resize, scale, pointer, Hop, IME and retirement, then run on a working Metal
   host alongside all native regressions.
5. Add pristine, targeted failing mutant and restored controls. Finish the
   driver with actual coverage stages, robust diagnostic and skip detection,
   tool and input fingerprints, freshness checks and a verify-only atomic
   success manifest. It currently deliberately fails missing stages and has no
   success-capable publication path.

## Foreground audit: production theme contrast

Added an external-consumer test calculating WCAG relative luminance from the
production default theme and checking all four text/background pairs against
4.5:1. This tests palette values, not rendered pixels or compositing.

The fresh driver run exited 1; complete log
`.raven/vim-status-audit-latest/check-clean.log`, stage logs and report in
`.raven/vim-status-evidence.M92U2fzM/`. Debug and speed each passed 13 package
tests, 15 consumer tests and the standalone consumer; dependency checks passed.
The partial Lean proof and axiom audit passed, but the full Lean stage failed
its coverage gate. Vim-route passed, including 100 replayed traces with zero
reported leaks or bad frees. Mac and metalview tests and all three window
smokes failed; Metal was unavailable. `mise run test` exited 1, complete log
`.raven/vim-status-audit-latest/mise-test.log`, with four sprite-cache tests
reporting `gputest.init: Unavailable`. An earlier run was interrupted with exit
130 after its temporary directory could not be created; it is not evidence.
No manifest was published. This report edit postdates the input fingerprints,
so fresh evidence is required after the remaining work.

Handoff, still incomplete:

1. Complete Lean geometry and UTF-8 contracts and production differential
   vectors in debug and speed; the existing arithmetic lemmas are partial.
2. Implement the Quint cache and edit model, Rust-evaluated directed and seeded
   traces, and a replay adapter exercising production transitions.
3. Add public Gekko pixel, clipping, contrast, allocation, warm-cache, resource
   failure, cancellation and in-flight tests under Metal validation, plus
   rendered native Vim window input, failed-search, resize, pointer, Hop and
   IME assertions. Supply missing allocation instrumentation as needed.
4. Implement pristine, precisely failing mutant and restored controls. Replace
   the driver's unconditional missing-coverage gates with real checks; finish
   its comprehensive diagnostics, tool and input fingerprints, freshness and
   verify-only manifest contract. The current driver fails closed and has no
   success-capable manifest path.
5. Run the complete audit and native regression group on a working Metal host,
   inspect fresh evidence, and publish only after every required stage passes.

## Current foreground retry: partial Lean proof execution

The driver now runs `raven-lean prove` on the production-adjacent arithmetic
bounds proof and fingerprints `lean-odin`. The proof and axiom audit exited 0,
but the Lean stage still fails because this is not the full geometry and text
contract. Corrected the driver's failure wording after the run so a missing
coverage gate is not reported as a failed command. The evidence-path gate test
exited 0, complete log `.raven/vim-status-test-current-turn/path-test.log`.

The foreground audit exited 1, complete log
`.raven/vim-status-test-current-turn/check.log`, with per-stage logs and report
under `.raven/vim-status-evidence.lS9KMCW5/`. Debug, speed and dependency
checks passed; the Vim-route regression passed. Mac and metalview native
checks and all three smoke commands failed in the unavailable Metal environment.
The Lean, vectors, Quint, replay, native, mutations and editor stages failed;
no manifest was published. `mise run test` exited 1: complete log
`.raven/vim-status-test-current-turn/mise-test.log`; four sprite-cache tests
reported `gputest.init: Unavailable`. The wording fix and this report postdate
the audit, so its input fingerprints are stale and a fresh run is required.

Outstanding: independent production-backed pixel, clipping, contrast, allocation,
warm-cache, in-flight, cancellation and failure checks; rendered editor input,
refresh, resize, pointer, Hop and IME coverage; full Lean text and geometry
contracts and debug/speed differential vectors; Quint cache/edit model with
Rust-evaluated directed and seeded production replay; pristine, precise mutant
and restored controls. Implement the corresponding driver stages and a
success-capable verify-only manifest path with comprehensive fingerprint,
diagnostic, skip and freshness checks. Run all stages and native regressions on
a Metal host. This retry did not implement those independent tests or complete
the evidence driver.

Status: incomplete; no integrated manifest was published. Added external production
checks for invalid presenter initialization and a grid of 9,163 geometry cases
using an independent pixel-center count. Corrected the initial test oracle's
floating-point projection ordering after its first run failed; the completed
checks pass in both debug and speed. Added path-gate cases for a symlinked parent
and a regular file; `python3 -B odin/vim_status/test_check.py` exited 0, complete
log `.raven/vim-status-independent-current/path-test.log`.

The foreground driver exited 1; complete log
`.raven/vim-status-independent-current/audit.log`, with stage logs and report in
`.raven/vim-status-independent-final.KBr4tkcT/`. Debug and speed each passed 13
package tests, 14 external consumer tests and the standalone consumer, and deps
passed. `test:vim-route` passed; `test:mac`, `test:metalview`, `smoke:mac`,
`smoke:mac-vim` and `smoke:mac-hop` exited 1. Metal fixtures reported
`Unavailable`. The path-gate test and this report were edited after that audit,
so its fingerprints are stale and the audit must be repeated for acceptance.
`mise run test` exited 1; complete log
`.raven/vim-status-independent-current/mise-test.log`: four sprite-cache tests
failed because `gputest.init` was unavailable. Toolchain cache and file-event
diagnostics also occurred.

Required handoff remains: production native editor integration and rendered
smoke; public Gekko pixel, clipping, leak, failure and in-flight checks with
allocation counters and Metal validation; Lean bounds and production vectors;
Quint model, Rust evaluator and production replay; targeted mutation controls.
The driver currently explicitly fails those seven stages rather than executing
missing artifacts; its success-capable stage wiring, comprehensive diagnostics,
fingerprints and verify-only publication contract still need completion. These
are missing implementation and test coverage, independent of Metal availability.
Run the full audit and all regressions with fresh evidence after completing them.

# Latest independent audit: fractional geometry

Added six external-consumer production geometry vectors at fractional scales,
tiny heights and a one-pixel drawable. The half-pixel case uses Gekko's
pixel-center convention. Expanded the driver's input fingerprints to include
vendor/raven, proofs, specs and replay; this is not a complete toolchain audit.

Foreground `check.py` exited 1, complete log
`.raven/vim-status-audit-turn-current/check.log`; stage logs and report are in
`.raven/vim-status-evidence.Htjv5j2O/`. Debug and speed each passed 12 package
and 11 external consumer tests and the standalone consumer. Dependency checks
and vim-route passed. Mac and metalview native fixture checks failed, and all
three native smokes failed because Metal was unavailable. Lean, vectors, Quint,
replay, native, mutations and editor stages explicitly failed for missing
coverage. No manifest was published. This report edit changes a fingerprinted
input, so rerun with fresh evidence after completing the work.

`mise run test` exited 1, complete log
`.raven/vim-status-audit-turn-current/mise-test.log`: four sprite-cache tests
reported `gputest.init: Unavailable`. The first focused test run exited 1 at a
bad half-pixel expectation, corrected before the successful debug and speed
runs; its complete log is `.raven/vim-status-audit-turn-current/consumer.log`.

Outstanding: public presenter and native integration; production-backed pixel,
lifetime, cache, warm-frame, resize, input and rendered-window smoke checks;
Lean proofs and differential vectors; Quint model, Rust evaluator and production
replay; pristine, targeted mutant and restored controls. Replace unconditional
missing-stage failures with real production checks, finish comprehensive input
and tool fingerprints, diagnostic and freshness checks and verify-only
publication, and run native checks on a Metal host. The driver remains
fail-closed and is not a complete success-capable evidence driver.

# Independent checks and handoff: latest run

Added an external consumer grid covering 198 integral-scale production geometry
cases, checking the expected 25-logical-pixel bar and projected seam. Added a
real-filesystem test of the production evidence-directory gate, and included it
in the driver's dependency stage. It covers empty, nonempty, relative, outside,
missing and symlink paths. It does not establish the driver's publication or
freshness guarantees.

The foreground audit exited 1; complete log `.raven/vim-status-audit-turn/check.log`,
with stage logs and report in `.raven/vim-status-evidence.qoq4uAbZ/`. Debug and
speed each passed 11 package tests, 10 external consumer tests and the standalone
consumer. Dependency and package checks passed, as did `test:vim-route`. Mac and
metalview fixture tests failed with `Unavailable`, and all three native smoke
commands failed because no Metal device was available. Seven stages explicitly
failed for missing coverage; no manifest was published. This report edit postdates
the input fingerprint, so a future audit must use a fresh evidence directory.
`mise run test` exited 1, complete log `.raven/vim-status-audit-turn/mise-test.log`;
four sprite-cache tests failed at `gputest.init: Unavailable`.

Outstanding: implement the public presenter and editor lifecycle, geometry,
input and invalidation integration; real public-Gekko pixel and resource tests,
rendered native window smoke, frame retirement, bounded cache and warm-frame
work checks; Lean bounds and axiom audit plus production vectors in both modes;
Quint cache/edit model and Rust-evaluator directed and seeded production replay;
and pristine, precise mutant and restored controls. Replace the driver's seven
unconditional missing-stage failures with these real checks and complete tool
and input fingerprints, diagnostic and freshness gates, and verify-only
publication. Repeat native tests on a Metal host. The current driver remains
incomplete and fail-closed; these results do not establish rendering or integrated
success.

# Independent checks and handoff

## Foreground audit: native regressions included

The evidence driver now executes the existing mac and metalview tests, route
regression, package-boundary check, and all three native smoke commands, even
while the presenter is absent. Each command and exit status is recorded in its
stage log. The native and editor stages still fail explicitly for missing
production coverage, regardless of those command results.

Fresh driver exit 1: `.raven/vim-status-audit-executed/check.log`, with stage
logs and report in `.raven/vim-status-evidence.i3ZW4i9M/`. Debug and speed each
passed 11 package tests, 9 external consumer tests and the standalone
consumer; dependency closure and `verify:packages` passed. `test:vim-route`
passed. `test:mac` failed 4 tests and `test:metalview` failed 84 tests with
unavailable GPU fixtures. All three mac smoke commands failed because no Metal
device was available. `mise run test` exit 1, complete log
`.raven/vim-status-audit-executed/test.log`, with four sprite-cache GPU fixture
failures. No manifest was published. This report edit postdates the input hashes;
fresh evidence must be generated after all changes.

The independent suite and driver are still incomplete: implement public
presenter and host integration before production-backed pixel, cache, frame
retirement, allocation/upload, resize, input and rendered-window assertions can
run. Supply Lean bounds and axiom audit with production differential vectors in
both modes; Quint cache/edit model, Rust evaluator and production replay; and
pristine, targeted mutant and restored controls. Replace the five unconditional
missing-stage failures with real commands and replace native/editor missing
coverage failures with those real checks. Finish comprehensive input/tool
fingerprints, diagnostics, freshness and verify-only publication gates. Repeat
all checks on a Metal host. Existing formatter and regression checks cannot
establish the missing rendered feature. No integrated evidence is claimed.


## Latest independent retry: failed cache admission

Added a production cache test for a failed replacement after an existing hit
has been pinned. It checks that the miss is not published, the existing key
survives, cancellation releases only the failed frame's pin, and another frame's
pin remains until its own release. This tests private production bookkeeping;
it does not exercise GPU resources or the missing presenter.

Fresh `check.py` exited 1: `.raven/vim-status-test-final/check.log`; its stage
logs and report are in `.raven/vim-status-evidence.hKvwiwBu/`. Debug and speed
each passed 10 package tests, 9 consumer tests and the standalone consumer;
dependency closure passed. Lean, vectors, Quint, replay, native, mutations and
editor stages failed explicitly as unimplemented. No manifest was published.
The report edit changes a fingerprinted input after this run; future evidence
must use a fresh directory and rerun the audit. An earlier attempt
(`.raven/vim-status-evidence.GMomPdoR/`) had an invalid temporary directory
because the configured external build root was inaccessible; its failed
debug/speed runs are not evidence. The successful rerun used a private build
root under `.raven` and removed only its own temporary run directory.

Foreground regressions, with complete logs and exit statuses under
`.raven/vim-status-test-final/`: `test:vim-route` and `verify:packages` exited
0; `test:mac`, `test:metalview`, `smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop`
and `test` exited 1. The GPU fixtures reported `Unavailable`; all three smokes
reported no Metal device; `test` stopped at four sprite-cache fixture failures.

Handoff: finish the public presenter and native editor integration, including
input, geometry, invalidation, cache and frame retirement. Add production-based
pixel, lifetime, bounded work and rendered-window checks on a Metal host. Supply
Lean theorems and production differential vectors, Quint model and Rust-driven
production replay, and pristine/mutant/restored controls. Replace the driver's
seven unconditional missing-stage failures with actual checks, complete tool and
input fingerprints, skip/diagnostic and freshness validation, and enforce
verify-node-only publication. The current driver remains fail-closed but is not
a complete evidence driver; no rendered behavior or integrated success is
established.

## Current audit: reference theme

Added an external consumer test comparing all seven public production default
theme colors and alpha values with the immutable Rust reference at 6937479.
This checks theme data, not rendered pixels or color conversion.

Fresh `check.py` exited 1; complete output is
`.raven/vim-status-audit-current/check.log` and stage logs and input hashes are
in `.raven/vim-status-evidence.yl0bg_n9/`. Debug and speed passed eight package
tests, nine external consumer tests and the standalone consumer, with memory
tracking and seed 12345. The production dependency closure passed. Seven stages
explicitly fail; no manifest was published. The `mise run test` command exited
1, complete log `.raven/vim-status-audit-current/test.log`: four sprite-cache
tests reported `gputest.init: Unavailable`. Xcode and mise also emitted cache
and filesystem diagnostics. This report edit postdates the recorded input
fingerprints; a new evidence directory and full rerun are required.

Precise remaining work: implement the presenter and connect the native editor,
geometry, input, invalidation, frame retirement and cache; add independent
public-Gekko pixel, cache, failure and rendered native window checks; implement
Lean bounds, axiom audit and production differential vectors in both builds;
implement the Quint model, Rust evaluator and production replay for directed
and seeded traces; add pristine, failing mutant and restored controls; replace
the seven unconditional failure stages in `check.py` with actual commands and
complete its fingerprints, diagnostic, freshness and publication checks; then
run the route, mac, metalview, package and three smoke regressions on a Metal
host. None of these is established by the formatter or theme tests. The driver
is fail-closed but is not a completed evidence driver.

## Current independent run

Added an external production-formatter check for a 900-byte backward-search
prompt ending in a multibyte character, preserving all bytes, prompt priority,
pending keys, and suppression of a stale message. The driver now fingerprints
all `odin`, Gekko, scripts, tests, package-audit inputs, workflow inputs and
selected root configuration files. This is still not a complete toolchain or
dependency fingerprint.

Fresh driver: exit 1, complete output `.raven/vim-status-test-current/check.log`,
stage logs and report `.raven/vim-status-evidence.ZPanwZLC/`. Debug and speed
passed, including the new consumer test and standalone consumer; dependency
closure passed. Lean, vectors, Quint, replay, native, mutations and editor
remain explicit failures. No manifest was published. This report was edited
after that run, so the recorded input fingerprints are no longer current and
the audit must be repeated for any future evidence.

Regression commands, all complete logs under `.raven/vim-status-test-current/`:
`test:vim-route` and `verify:packages` exited 0 (`test-vim-route.log`,
`verify-packages.log`). `test:mac` and `test:metalview` exited 1: their Gekko
fixtures returned `Unavailable` (`test-mac.log`, `test-metalview.log`).
`smoke:mac`, `smoke:mac-vim` and `smoke:mac-hop` exited 1 because no Metal
device was available (`smoke-mac.log`, `smoke-mac-vim.log`, `smoke-mac-hop.log`).
`mise run test` exited 1 at four sprite-cache fixture failures (`test.log`).

Handoff remains: implement the public presenter and lifecycle APIs, production
editor and geometry integration, independent Gekko pixel/cache/retirement and
native rendered smoke assertions; Lean bounds and production vectors in both
builds; the Quint cache/edit model, Rust-evaluator traces and production replay;
six mutation controls; and actual driver commands for all seven missing stages.
Complete driver input/tool fingerprints, diagnostic and freshness gates and
verify-only publication before treating its success path as evidence. Run all
native checks on a host with Metal. The existing tests cannot validate an API
or rendering path that does not yet exist.

## Latest retry

Added production-controller checks for the Rust reference's insert, visual,
line-visual and operator-pending cases, each with a fresh document and
controller. Added every insufficient buffer capacity and exact capacity for a
non-ASCII label, checking that failed writes preserve the entire buffer and
that empty message and pending strings are suppressed. These supplement the
previous count, prompt and failed-search controller checks; they do not test
native key routing or rendering.

The fresh audit exited 1, with complete output in
`.raven/vim-status-test-latest/check.log` and stage logs and input hashes in
`.raven/vim-status-evidence.DI00vZaM/`. Debug and speed each passed 3 package
tests, 5 external consumer tests and the standalone production consumer, with
seed 12345 and allocation tracking for tests. The production dependency
closure check passed. The driver now runs the standalone consumer in both
builds, fingerprints additional presentation and workflow inputs, and has an
atomic manifest publication path gated on all stages passing. Seven stages
remain explicit unconditional failures, so that path cannot currently run.

`mise run test` exited 1; complete log
`.raven/vim-status-test-latest/mise-test.log`. Four sprite-cache native tests
failed at `gputest.init: Unavailable`. The Xcode toolchain also emitted cache
and file-event diagnostics. No integrated evidence was published.

The driver still needs real implementations of the seven missing stages,
complete input and tool fingerprints and comprehensive failure/skip and stale
evidence checks before its success path is trustworthy. Native fixtures and
the editor smoke depend on the unfinished presenter and host integration. The
Lean proofs and vectors, Quint model and Rust-evaluator replay, mutation
controls, and their production adapters are also absent. The full list below
remains open; these gaps cannot be inferred from formatter unit tests.

Status: incomplete. No integrated evidence or manifest has been published.
The production presenter and native editor integration do not exist yet, so
rendering and input behavior cannot be checked against production.

## Executed checks

- `EMAKI_VIM_STATUS_EVIDENCE="$PWD/.raven/vim-status-check-run-2" python3 -B odin/vim_status/check.py`: exit 1. Complete output: `.raven/vim-status-check-2.log`; per-stage logs and fingerprints: `.raven/vim-status-check-run-2/`. The driver explicitly reports missing stages and never publishes a manifest in its current incomplete form. Debug and speed each passed the two package and two external consumer tests, with leak tracking enabled and seed 12345. These are snapshot vectors, not real key dispatch.
- `mise exec -- odin run odin/vim_status/consumer -vet -out:.raven/vim-status-tests/standalone`: exit 0; `.raven/vim-status-tests/standalone.log`. This is a standalone consumer of the production formatter.
- Production dependency closure audit: exit 0; `.raven/vim-status-check-run-2/deps.log`. It includes `odin/document`, `odin/vim`, `odin/vim_status`, and Gekko gpu, metal and text; no test files appear in the production closure.
- `mise run test`: exit 1; complete `.raven/vim-status-tests/mise-test.log`. Four existing sprite-cache native tests report `gputest.init: Unavailable`. This is not a passing repository check.

The consumer checks Rust reference labels and prompt prefixes, non-ASCII text, message and pending values, and geometry at 1x, 2x, fractional scale and one pixel. The fractional half-pixel seam is 862 under Gekko's documented pixel-center rule. The package tests additionally check atomic insufficient-buffer behavior and absent/suspended geometry. They do not establish rendering, real dispatch, or proof coverage.

## Required follow-up

1. Implement the production themed presenter, cache and native editor frame, geometry, input and invalidation integration. Exercise actual commands, searches including failure, resize, scale changes, scrolling, pointer, Hop and IME.
2. Add independent public Gekko pixel fixtures, long and narrow clipping, contrast, warm-frame upload/allocation and bounded in-flight/cache tests, and rendered native window smoke with Metal validation and leak/failure/cancellation checks.
3. Prove text and geometry bounds in Lean; add independent differential vectors against production in both build modes and audit axioms.
4. Implement the Quint cache/edit model, directed and seeded Rust evaluator traces, production replay adapter, and pristine, precisely failing mutant and restored controls.
5. Complete `check.py` stage implementations, diagnostic and stale-input validation, tool/version and command recording, and atomic success-only manifest publication with exactly the specified stage logs. The current driver deliberately fails the missing stages unconditionally and cannot publish success; rerun it with a new absolute empty symlink-free directory under `.raven` after the missing work is implemented.
6. Run and inspect fresh integrated evidence, unchanged vim-route, mac, metalview, package boundary and three native smoke regressions. Rerun the full repository suite in an environment with available Metal.

## Current retry

Added an external consumer test that calls the production Vim controller and
formatter for `2g`, an Ex prompt, and a failed search. It checks each snapshot
before the next mutation, including `Pattern not found: z`. It does not exercise
native key routing or rendering. The focused consumer run exited 0 (three tests):
`.raven/vim-status-test-retry/consumer.log`.

The fresh audit exited 1: `.raven/vim-status-test-retry/check.log`; its full
per-stage logs and `report.json` are under
`.raven/vim-status-test-evidence.hGXaVSI0/`. Debug and speed each passed two
package and three external consumer tests with seed 12345 and allocation tracking;
the dependency audit passed. The driver now records Odin and mise version command
statuses, checks tested input hashes again after execution, and fails on selected
native failure or leak diagnostics. These checks do not establish that all possible
diagnostics are detected. No manifest was published.

`mise run test` exited 1; complete log
`.raven/vim-status-test-retry/mise-test.log`. Four sprite-cache native tests
failed because `gputest.init` returned `Unavailable`. The configured build root
on the external volume was not writable in this execution environment, so this
retry resolved a private build root beneath `.raven` before creating its temporary
run directory.

The outstanding work remains the six items above. In particular `check.py` is
still fail-closed, not a completed success-capable evidence driver: replace each
unconditional missing-stage failure with actual production checks and complete
success-only atomic manifest publication, comprehensive diagnostics, tool and
input coverage and stale-evidence validation. The missing presenter and editor,
Lean proofs, Quint model and production replay must exist before those checks can
be executed. Native pixel, frame lifetime, cache, input route, geometry integration,
mutant controls and smoke coverage remain absent; no integrated verification can
be claimed from the passing formatter tests.

## Independent audit, latest run

Added external-consumer checks of the production split for suspension,
invalid dimensions and scale, size limit, resizing, 1x/2x/fractional targets,
shared seam and no-bar geometry. Focused consumer test: exit 0, six tests,
complete log `.raven/vim-status-independent/consumer.log`. The evidence driver
now fingerprints `odin/hop` and detects newly added as well as removed or
modified files in its fingerprinted trees during a run. This is not a complete
fingerprint of all build inputs.

Fresh driver run: exit 1, complete log `.raven/vim-status-independent/audit.log`;
stage logs and report are in `.raven/vim-status-independent.1jubns98/`.
Debug, speed and dependency stages passed; Lean, vectors, Quint, replay,
native, mutations and editor explicitly failed. No manifest was published.
`mise run test`: exit 1, complete log
`.raven/vim-status-independent/mise-test.log`; four sprite-cache tests failed
because `gputest.init` returned `Unavailable`.

Remaining handoff: the presenter and native host API and rendering do not exist;
public Gekko pixel and native smoke checks, cache and lifetime instrumentation,
Lean theorems and differential vectors, Quint model and production replay,
mutation controls and their real driver commands remain absent. The current
driver intentionally unconditionally fails these seven stages; its success
path, complete input/tool fingerprinting, native diagnostic checks and stale
evidence validation remain unfinished. The required route, mac, metalview,
package and three native smoke regression group has not been run in this audit.
The geometry cases above do not test actual editor layout, pointer, Hop or IME.

## Independent audit: prompt capacities and regression rerun

Added an external production formatter check for every insufficient capacity
and exact capacity for each Ex, forward-search and backward-search prefix with
a multibyte prompt. Failure must leave the entire destination unchanged. The
check driver also detects the `gt.init(...) ... Unavailable` fixture diagnostic.

The audit before that diagnostic-only driver edit exited 1; complete log
`.raven/vim-status-audit-new/check.log`, evidence
`.raven/vim-status-evidence.5cgmbfxl/`. Debug and speed each passed seven
package tests, eight consumer tests and the standalone consumer; the production
dependency audit passed. Seven stages failed explicitly as missing, and no
manifest was published. Input fingerprints from that audit predate the driver
and report edits and are not current.

The following foreground regressions have complete logs under
`.raven/vim-status-audit-new/`: `test:vim-route` and `verify:packages` exited 0;
`test:mac`, `test:metalview`, `smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop`,
and `test` exited 1. Native fixtures reported `Unavailable`; the repository
suite failed in the sprite-cache native tests. Each log records its exit status.

The precise outstanding production and verification work remains the six-item
handoff above. In particular the driver still has seven unconditional missing
stages and cannot produce integrated evidence; the presenter and native editor
integration, pixel and lifecycle tests, proofs and production vectors, model
and replay, and mutation controls must be implemented. Complete driver input
and tool fingerprints, diagnostics and freshness gates, then run all stages and
native regressions on a host with Metal. The current formatter tests do not
establish rendered behavior.

After the diagnostic change, the fresh driver rerun exited 1 with the same
seven explicit missing stages; debug, speed and dependency stages passed.
Complete log `.raven/vim-status-audit-new/final-check.log`; stage logs and
report `.raven/vim-status-evidence.qmq2_y8x/`. No manifest was published.
This final note changes an input fingerprint after the run, so future evidence
requires another fresh run.

## Presenter audit, latest run

The public presenter now exists. Added an external consumer test of its
uninitialized API: prepare, emit, register, cancel, retire and destroy reject
use before initialization; empty cache statistics remain zero. This does not
exercise an initialized presenter, GPU work, or editor integration. The driver's
native missing-coverage message now reflects the existing presenter. Removed its
manifest-writing path: integrated publication is reserved for the verify node.
The driver is still incomplete and fail-closed, not a completed evidence driver.

Foreground audit exited 1: `.raven/vim-status-audit-presenter/check.log`; complete
stage logs and report are in `.raven/vim-status-presenter-evidence.SINIPdfa/`.
Debug and speed each passed 13 package tests, 12 external consumer tests and
the standalone consumer. Dependency checks and vim-route passed. Mac and
metalview fixture checks and all three native smokes exited 1; Metal was
unavailable. The audit explicitly failed lean, vectors, quint, replay, native,
mutations and editor. No manifest was published. `mise run test` exited 1:
`.raven/vim-status-audit-presenter/mise-test.log`; four sprite-cache fixtures
reported `gputest.init: Unavailable`. This report changes a fingerprinted input
following the audit, so fresh evidence is required after the remaining work.

Outstanding handoff:

1. Integrate presenter lifecycle, geometry, invalidation and actual key dispatch
   into the native editor, including frame retirement, resize, pointer, Hop and
   IME behavior; add a rendered Vim window smoke and failed-search checks.
2. Add production-backed Gekko pixel, clipping, contrast, resource failure,
   cancellation and in-flight cache tests, with warm-frame allocation, shaping,
   rasterization and upload counters. Execute under Metal validation on a host
   with an available device.
3. Supply Lean geometry and text bounds and axiom audit, production differential
   vectors in debug and speed, Quint cache/edit model, Rust evaluator, and
   production replay for directed and seeded traces; add pristine, targeted
   failing mutant and restored controls.
4. Replace the seven unconditional missing-coverage gates with real checks;
   complete tool and input fingerprints, diagnostics, freshness and skip gates,
   and coordinate a success candidate with verify-only manifest publication.
   Repeat the complete independent checks and required regressions with fresh
   evidence. Current checks do not establish these requirements.

## Native integration audit

The native editor now calls the presenter; earlier handoffs claiming that the
presenter and host do not exist are stale. The evidence driver was corrected to
report the remaining editor coverage instead. This audit did not add independent
pixel, lifetime, or formal checks and does not establish shipping readiness.

Foreground `python3 -B odin/vim_status/check.py` exited 1; complete log:
`.raven/vim-status-test-native-audit/check.log`. Its stage logs and report are
under `.raven/vim-status-native-audit.kgf5fq33/`. Debug and speed each passed
13 package tests, 14 external-consumer tests and the standalone consumer; the
dependency audit and `test:vim-route` passed. `test:mac`, `test:metalview`,
`smoke:mac`, `smoke:mac-vim` and `smoke:mac-hop` exited 1; native fixtures
reported `Unavailable` and window smokes lacked a Metal renderer. The seven
lean, vectors, quint, replay, native, mutations and editor stages failed; no
manifest was published. Xcode and mise also reported filesystem/cache errors.
`mise run test` exited 1: `.raven/vim-status-test-native-audit/mise-test.log`;
four sprite-cache tests reported `gputest.init: Unavailable`.

The following work remains, independently of GPU availability:

1. Add production-backed Gekko pixel, clipping, contrast, allocation, warm
   cache, bounded in-flight, failure and cancellation checks; add rendered
   native Vim-window assertions covering actual input, resize, scale, pointer,
   Hop and IME behavior, including command and failed-search refresh.
2. Supply Lean geometry and text bounds, audit axioms, and compare differential
   vectors with production Odin in both build modes.
3. Supply the Quint cache/edit model, Rust-evaluated directed and seeded traces,
   and a production replay adapter; add pristine, targeted failing mutant and
   restored controls.
4. Replace the driver's unconditional missing-stage gates with those real
   checks, complete tool/input fingerprint and diagnostic/skip/freshness gates,
   and implement a success path coordinated with the verify node's manifest
   contract. The present driver cannot publish a manifest, while verify.py
   requires one; it is fail-closed, not a complete evidence driver.
5. Run all checks and the native regression group on a working Metal host,
   inspect complete fresh evidence and only then permit integrated publication.

This report edit postdates the audit's input fingerprints, so a fresh audit is
required for any future evidence.

## Independent audit: reduced model commands

The driver now executes the reduced cache model's Raven type check, Rust
`sharingAndStale` witness, and 100 seeded 60-step simulations. It still fails
the Quint stage explicitly because the model omits editor changes, failures,
and the complete presenter protocol. The first audit selected no witness due
to Quint's default name filter; its log retains that failure. The filter was
corrected, and the corrected witness ran independently with exit 0; complete
log `.raven/vim-status-independent-current/quint-witness.log`.

The audit's stage logs are in `.raven/vim-status-independent-evidence.wf8aal66/`.
The debug and speed package and consumer checks and dependency audit passed;
the partial Lean proof and axiom audit passed, while the full-contract gate
remains failing. The audit's fingerprints are stale because the driver was
corrected during the run. This is not integrated evidence. The required
`mise run test` exited 1, complete log
`.raven/vim-status-independent-current/mise-test.log`; four sprite-cache
fixtures reported `gputest.init: Unavailable`.

Outstanding: production differential vectors for complete Lean geometry and
text contracts in both builds; a complete cache/edit/failure model and typed
production replay for directed and seeded traces; independent public-Gekko
pixel, clipping, contrast, failure, cancellation, in-flight and allocation
checks; rendered native Vim window checks covering key dispatch, failed search,
resize, scale, pointer, Hop and IME; precise pristine/mutant/restored controls;
and the driver's actual commands, freshness, diagnostic and publication
coordination for all missing stages. The current missing-coverage gates and
verify-only publication mismatch remain unresolved. Repeat the full audit and
native regressions on a working Metal host after these are implemented.

## Independent audit: damage witness selection

The driver now selects all three existing Rust-evaluator witnesses, including
`oldFramePreservesDamage`, and requires an explicit successful result for each.
This prevents a zero-test Quint invocation from satisfying that part of the
check. The three witnesses and 100 seeded 60-step model traces passed in
`.raven/vim-status-test-evidence.t5cW1PMB/quint.log`; this is reduced-model
coverage, not production replay. The partial Lean proof and axiom audit exited
0; debug, speed and dependency commands each exited 0. Native fixture commands
exited 1. `test:vim-route` exited 0. The mac and Vim smokes exited 1, and the
Hop smoke was interrupted. The complete audit did not finish: the foreground
driver was interrupted (exit 130) during the Hop build after an extended quiet
period. Its partial logs are under `.raven/vim-status-test-evidence.t5cW1PMB/`;
there is no completed driver status, report, or manifest. An earlier run with
an invalid temporary directory was also interrupted and is not evidence.

`mise run test` exited 1, complete log
`.raven/vim-status-test-current/mise-test-final.log`: four sprite-cache tests
reported `gputest.init: Unavailable`. The build root was resolved through
`scripts/odin_paths.py` with `ODIN_BUILD_ROOT=/private/tmp/vim-status-builds`;
the isolated temporary run was removed on exit.

Remaining handoff, all required before acceptance:

1. Complete Lean geometry and text contracts and production differential
   vectors in debug and speed; the current arithmetic lemmas are partial.
2. Complete the presenter/edit/failure Quint model and production-backed replay
   of directed and seeded traces; add pristine, targeted mutant, and restored
   controls with exact failure assertions.
3. Implement public Gekko pixel, clipping, contrast, allocation, warm-cache,
   in-flight lifetime and failure/cancellation checks, and rendered native Vim
   window assertions for dispatch, failed search, resizing, scale, pointer, Hop
   and IME. Execute with Metal validation on a host with an available device.
4. Complete the driver stages and verify-only manifest coordination, including
   tool fingerprints, skip/diagnostic and freshness checks. Rerun the entire
   driver with a fresh evidence directory and inspect every completed log and
   the mac, metalview, package boundary and three native smoke regressions.
   The current fail-closed placeholders do not constitute those checks.

## Independent audit: current attempt

The evidence driver now writes the required stage mapping and metadata to a
fresh temporary file and atomically renames it to `manifest.json` only after
all stages, tool probes and input freshness checks succeed. The existing
missing-coverage gates remain unconditional, so this path cannot currently
be reached; it has not been exercised as an integrated success. The workflow
verify node invokes the driver. No manifest was published in this attempt.

Foreground checks (terminal status and full output in each log):

- Evidence-path gate test: exit 0, `.raven/vim-status-test-this-turn/driver-tests.log`.
- External production consumer: exit 0, 16 tests,
  `.raven/vim-status-test-this-turn/consumer.log`.
- `mise run test`: exit 1, `.raven/vim-status-test-this-turn/repository.log`;
  four sprite-cache tests report `gputest.init: Unavailable`.
- Full driver: interrupted, exit 130,
  `.raven/vim-status-test-this-turn/check.log`; partial stage output is in
  `.raven/vim-status-test-evidence.2ztt61bf/`. Lean produced no result before
  interruption. This is incomplete evidence and does not verify any stage.

Outstanding production and test coverage is unchanged: full Lean geometry and
text contracts plus debug/speed production differential vectors; complete Quint
presenter and edit/failure model and typed production replay; pristine, precise
mutant and restored controls; public Gekko pixel, clipping, contrast, allocation,
warm-cache, in-flight and failure checks; and rendered native window tests for
input, failed search, resize, scale, pointer, Hop and IME. The driver still
unconditionally fails the seven corresponding stages, and needs complete tool
fingerprinting, comprehensive diagnostic and skip gates, and a tested success
path. The full native regression group and a fresh uninterrupted audit must be
run on an available Metal host. This report is not acceptance evidence.

## Independent audit: diagnostic gate and completed stages

The evidence driver now rejects explicit skipped-check diagnostics as well as
native failure and leak diagnostics. Its real evidence-directory gate and
representative diagnostic tests passed: exit 0, complete log
`.raven/vim-status-test-final/driver-tests.log`. Diagnostic pattern matching is
not exhaustive and must not substitute for explicit stage coverage checks.

The full driver reached its final incomplete report and did not publish a
manifest. Complete stage logs and `report.json` are in
`.raven/vim-status-final-evidence.lRbQdjQX/`; driver output is
`.raven/vim-status-test-final/check.log`. The shell wrapper failed with exit 1
because `status` is read-only in zsh before it recorded the driver's terminal
status. Therefore the driver's own exit status was not captured, and this run
is not valid complete exit-status evidence. The report records debug, speed,
and deps as passing and the other seven stages as failing. The proof and its
axiom audit and all three model witnesses and simulation commands exited 0;
they cover only the partial contracts and reduced model. `test:vim-route`
exited 0; native tests and all three window smokes exited 1, with no Metal
device available. The wrapper's isolated temporary directory was removed.

`mise run test` exited 1; complete log
`.raven/vim-status-test-final/repository.log`. Four sprite-cache tests failed
because `gputest.init` returned `Unavailable`.

Required follow-up remains: (1) complete geometry and text Lean contracts and
production differential vectors in debug and speed; (2) complete the presenter,
edit and failure model and a typed production replay of directed and seeded
traces; (3) implement production-backed public Gekko pixel, clipping, contrast,
allocation, warm-cache, in-flight, failure and cancellation checks; (4) add
rendered native Vim-window assertions for actual dispatch, failed search,
resize, scale, pointer, Hop and IME; (5) implement precise pristine, mutant and
restored controls; (6) replace the driver's seven unconditional missing gates
with real coverage commands, complete tool/input fingerprinting and diagnostic
and skip validation, and exercise its success-only manifest path through verify;
(7) rerun the audit and native regressions on a working Metal host, with a
wrapper that records the driver's terminal exit. The report edit postdates the
input fingerprint, so this evidence is stale for any future acceptance run.

## Independent audit: fresh foreground run

The driver now sets `MTL_DEBUG_LAYER=1` for native and editor commands and
records Lean and Quint versions. It fingerprints `bin/`, including the Raven
wrappers, because those wrappers do not implement a version option. The first
attempt at probing their versions reported usage with exit 2; that test defect
was corrected after the run. The corrected driver has not been rerun end to end,
and this report edit and the correction postdate the recorded input fingerprint.

Foreground run: `.raven/vim-status-independent-current/check-final.log`, exit 1;
complete stage logs and `report.json` are in
`.raven/vim-status-independent-evidence.JrzncJqa/`. No manifest was published.
Debug, speed and dependency stages exited 0; each build ran the production
package tests, external consumer tests and standalone consumer. The reduced
Quint model's three witnesses and seeded simulation passed, and the partial Lean
proof and axiom audit passed, but those stages failed their coverage gates.
`test:vim-route` exited 0. `test:mac`, `test:metalview`, and all three mac smoke
commands exited 1; native fixture output reports Metal unavailable. The complete
repository test log is `.raven/vim-status-independent-current/repository.log`,
exit 1, with four sprite-cache tests failing `gputest.init: Unavailable`.
The evidence-path and diagnostic unit tests exited 0 in
`.raven/vim-status-independent-current/driver-tests.log`.

Required handoff, still incomplete:

1. Prove the complete production geometry, UTF-8 selection, clipping, buffer and
   retry contracts; provide independent Lean-to-production differential vectors
   in debug and speed. Current lemmas have conditional arithmetic scope only.
2. Complete the presenter, cache, damage, failure and edit state model and expose
   the production transitions and observations needed for typed directed and
   seeded random replay. Add pristine, precise mutant and restored controls.
3. Build public Gekko fixture tests for real pixels, clipping and contrast, warm
   cache and upload counts, allocation/free accounting, in-flight leases,
   cancellation and failure paths. The present counters lack allocation/free
   accounting. Run with Metal validation on a host with an available device.
4. Add a rendered native Vim window test of actual dispatch and failed search,
   resize and scale, pointer mapping, Hop, IME and frame retirement. Current
   smoke commands do not establish rendered bar behavior.
5. Replace each unconditional missing-coverage gate with the corresponding real
   production-backed check; complete diagnostic and skip detection, verify-only
   publication coordination and success-path testing. Run the corrected driver
   and verify workflow with fresh evidence, then inspect the stage and regression
   logs. This failed audit is not acceptance evidence.
# Independent audit: current foreground run

The diagnostic gate now rejects `SKIP:` / `Skipping:` and explicit zero-test
results. Its production gate tests passed (exit 0), with complete output in
`.raven/vim-status-test-latest/driver-tests.log`.

The foreground evidence driver completed with exit 1; complete output is
`.raven/vim-status-test-latest/check.log`, and the fresh stage logs and report
are in `.raven/vim-status-audit.byiy_ac_/`. No manifest was published. Debug,
speed, and dependency stages passed. The partial Lean proof and axiom audit,
all three reduced-model witnesses, and the seeded simulation exited 0, but the
Lean and Quint coverage gates correctly failed. `test:vim-route` passed;
`test:mac`, `test:metalview`, and all three native smokes exited 1 with Metal
unavailable. `mise run test` exited 1; its complete log is
`.raven/vim-status-test-latest/repository.log`, with four sprite-cache tests
reporting `gputest.init: Unavailable`. This report edit postdates the recorded
input fingerprints, so the audit cannot be reused as fresh acceptance evidence.

Outstanding coverage, not supplied by this audit:

1. Complete geometry and text proofs and production differential vectors in
   debug and speed, including UTF-8, clipping, buffer and retry behavior.
2. Complete the presenter/edit/failure Quint model and a typed production replay
   adapter for directed and seeded traces; add pristine, precisely failing
   mutant and restored controls.
3. Add production-backed public Gekko pixel, clipping, contrast, warm-cache,
   allocation, in-flight, failure and cancellation checks, and rendered native
   Vim window assertions for input, failed search, resize, scale, pointer, Hop,
   IME and retirement. Execute them on a host with a working Metal device.
4. Replace the driver's seven unconditional missing-coverage gates with those
   production checks; complete diagnostic and tool-fingerprint coverage and
   exercise the success-only manifest path through the verify node. Repeat the
   full audit and inspect fresh logs and native regressions before acceptance.


## Independent audit: nonfinite geometry and evidence gates

Added external-consumer checks against `status.split` for NaN and both
infinities on either axis, with and without a bar, and against `write_left`
for preservation of the destination tail after successful writes. The driver
also rejects zero-check result diagnostics and records an explicit failing
status in missing-stage logs. The evidence gate unit tests passed (exit 0),
complete log `.raven/vim-status-test-parity-current/driver-tests.log`.

The complete foreground driver exited 1; its output and terminal status are in
`.raven/vim-status-test-parity-current/check.log`. Fresh stage logs and the
report are in `.raven/vim-status-parity-evidence.PnSOwnuR/`. No manifest was
published. Debug and speed each passed 16 production package tests, 18 external
consumer tests and the standalone consumer; dependency checks passed. The
partial Lean audit, reduced Quint witnesses and simulation passed their commands
but not the required coverage gates. The Vim route regression passed. Mac and
metalview native tests and all three mac window smokes exited 1; native fixtures
reported an unavailable Metal device. The driver logs also contain mise cache
permission and Xcode filesystem diagnostics. `mise run test` exited 1, complete
log `.raven/vim-status-test-parity-current/repository.log`; four sprite-cache
tests failed at `gputest.init: Unavailable`.

This report edit postdates the input fingerprint. The run is not fresh acceptance
evidence. Required work remains:

1. Complete Lean geometry and text contracts and production differential
   vectors in debug and speed; current arithmetic proofs do not establish
   correspondence with the production implementation.
2. Complete the presenter/edit/failure Quint model and a typed adapter applying
   directed and seeded random traces to production transitions and observations.
3. Implement production-backed Gekko pixel, clipping, contrast, warm-cache,
   allocation, in-flight lease, failure and cancellation tests, and rendered
   native Vim window assertions for actual input, failed search, resize, scale,
   pointer, Hop, IME and retirement. A working Metal device is required to run
   these checks, but the tests themselves are still missing.
4. Add pristine, precisely failing mutant and restored controls. Replace the
   driver's seven missing-coverage gates with real commands, complete its
   diagnostic and fingerprint checks, and test the verify-only success and
   manifest publication path. The current unconditional gates intentionally
   prevent integrated success.
5. Repeat the complete audit and native regression group on a working Metal
   host and inspect fresh logs before acceptance.
# Independent audit: command status accounting

The evidence driver records the exit status of every command in stage order in
`command_statuses`, in addition to the aggregate stage status. An empty list
identifies a stage for which no production check exists; it is not a pass.
The existing evidence-path and diagnostic tests passed (exit 0), with complete
output in `.raven/vim-status-test-current-run/driver-tests.log`.

The foreground driver completed with exit 1, recorded in
`.raven/vim-status-test-current-run/check.log`. Its fresh logs and report are
in `.raven/vim-status-current.krSfby3V/`; no manifest was published. Debug,
speed and dependency stages passed. The partial Lean audit and all three
reduced-model commands exited 0 but failed their coverage gates. Vim-route
exited 0; mac and metalview tests and the three window smokes exited 1. The
repository suite exited 1, with complete output and terminal status in
`.raven/vim-status-test-current-run/repository.log`: four sprite-cache tests
could not initialize the Metal fixture. Native output also contains environment
and cache permission diagnostics. This report edit postdates the audit input
fingerprints, so the evidence is not fresh for acceptance.

The following production-backed coverage remains required:

1. Complete Lean geometry and text contracts, including decoding, clipping,
   buffer bounds and retry; compare independent vectors to production in both
   debug and speed builds.
2. Complete the presenter, cache, edit, damage and failure Quint model and a
   typed production replay adapter for directed and seeded random traces.
3. Add public Gekko pixel, contrast, clipping, warm-cache, allocation, in-flight,
   cancellation and failure tests, plus a rendered native Vim window test for
   dispatch, failed search, resize, scale, pointer, Hop, IME and retirement.
4. Add pristine, precisely failing mutant and restored controls; replace the
   driver's missing-coverage gates with actual checks and test the success-only
   manifest path through verify. Run the full audit and native regressions on a
   working Metal host and inspect fresh evidence.


## Foreground retry: skipped diagnostics

The driver now rejects `SKIPPED:` and positive `test(s) skipped` diagnostics;
the gate tests retain the zero-skipped control. An initial rule incorrectly
rejected `tests skipped: 0`; that defect was fixed. The corrected driver tests
exited 0, with complete output and terminal status in
`.raven/vim-status-test-dec17/driver-tests-final.log`.

The fresh driver attempt was interrupted while the Lean wrapper had printed
its axiom report but had not returned. Its output is
`.raven/vim-status-test-dec17/check.log`, with partial stage output in
`.raven/vim-status-dec17.ye7TY5Xv/lean.log`. The interrupt prevented the shell
from recording a terminal driver exit status. The driver was also edited after
the attempt began, making its fingerprints stale. This is incomplete evidence;
no manifest was published. An earlier attempt used an inaccessible build root
and was interrupted; it is not evidence.

`mise run test` exited 1, complete log
`.raven/vim-status-test-dec17/repository-final.log`: four sprite-cache tests
failed because `gputest.init` returned `Unavailable`.

The requested independent coverage remains incomplete: full geometry and text
proofs and production differential vectors in both modes; full presenter,
cache, edit and failure model and directed and random production replay; Gekko
pixel, clipping, contrast, allocation, warm-cache, in-flight and failure tests;
rendered native Vim window input, failed search, resize, scale, pointer, Hop,
IME and retirement tests; and pristine, precisely failing mutant and restored
controls. The driver explicitly fails the missing stages; its full success
path and verify-only publication still need a production-backed run. Execute
and inspect a fresh complete audit and native regressions on a working Metal
host before acceptance.

## Foreground audit: diagnostic accounting

The driver now rejects positive `tests failed: N` and `N test(s) failed`
diagnostics, and zero `test(s)`/`check(s)` execution summaries. Controls
confirm zero failures remain acceptable. The driver gate tests completed with
exit 0; complete log `.raven/vim-status-test-turn/driver-tests.log`.

The preceding full driver run completed with exit 1; complete output and
terminal status are in `.raven/vim-status-test-turn/check.log`, and stage logs
and report are in `.raven/vim-status-turn.r8kqs5xt/`. Debug, speed and deps
passed. Lean and Quint commands passed only their partial proof and reduced
model, and their coverage gates failed. The Vim-route regression passed;
mac and metalview tests and all three native smoke commands failed. Native
fixtures reported Metal unavailable. No manifest was published. The driver and
this report changed after that audit, so its fingerprints are stale and it is
not acceptance evidence. `mise run test` exited 1, complete log
`.raven/vim-status-test-turn/repository.log`; four sprite-cache fixtures reported
`gputest.init: Unavailable`.

Handoff remains required: complete geometry and text Lean contracts and
production differential vectors in both builds; complete presenter, cache, edit,
damage and failure model and production replay of directed and seeded traces;
implement public Gekko pixel, clipping, contrast, allocation, warm-cache,
in-flight, cancellation and failure checks; implement rendered native Vim
window dispatch, failed-search, resize, scale, pointer, Hop, IME and retirement
checks; implement pristine, precise mutant and restored controls. Replace the
corresponding explicit missing-coverage gates only with those real checks, test
the verify-only success and manifest path, and run a fresh complete audit and
native regressions on a working Metal host. The existing placeholders fail
closed and do not establish coverage.

## Foreground audit: bracketed skip diagnostics

The evidence driver now rejects bracketed `[SKIP]` and `[SKIPPED]` markers.
The regression exercises the production diagnostic parser and retains the
existing zero-skipped controls. `python3 -B odin/vim_status/test_check.py`
completed with exit 0; complete log `.raven/vim-status-test-turn/driver-tests-final.log`.
`mise run test` completed with exit 1; complete log
`.raven/vim-status-test-turn/repository-current.log`. Four sprite-cache tests
could not initialize the Metal fixture (`gputest.init: Unavailable`).

The first full audit attempt was interrupted (terminal exit 130) while the
Lean audit was unfinished; its log is not passing evidence. A subsequent
foreground audit was started before this driver and report edit, so its input
fingerprints are stale and cannot be used for acceptance even if individual
commands succeed. No successful integrated manifest is claimed.

The handoff remains: prove the complete production geometry and UTF-8 text
contracts and run independent differential vectors in both builds; complete the
presenter/cache/edit/damage/failure Quint model and replay directed and seeded
traces through a production adapter; implement Gekko pixel, contrast, clipping,
cache, allocation, in-flight, cancellation and failure checks; exercise rendered
native Vim dispatch, failed search, resizing, scale, pointer, Hop, IME and
retirement; and implement pristine, precisely failing mutant and restored
controls. Replace the driver's explicit missing-coverage failures only after
those checks exist, enforce verify-node-only manifest publication, and run the
full audit and native regressions on a working Metal host. The Hop phase
mismatch remains unresolved.

The subsequent audit completed with exit 1; its complete wrapper output is
`.raven/vim-status-test-turn/check-final.log` and stage logs and statuses are in
`.raven/vim-status-audit.vg46136f/`. Debug, speed, and dependency stages exited
0; Lean and all three reduced Quint commands exited 0 but their coverage gates
failed. Vim-route exited 0. Both native tasks and all three macOS smoke tasks
exited 1; the smokes report no Metal device. The audit detected the changed
`check.py`, `test_check.py`, and `tests.md` fingerprints and published no
manifest. A fresh full run is still required after all coverage is implemented.

## Foreground retry: diagnostic formats and current production suites

The driver now rejects `1 test(s) was skipped` and `skipped 2 checks`, with
regression cases in its own unit suite. This closes two diagnostic parsing gaps;
it does not establish any of the missing acceptance coverage.

- Driver unit suite: exit 0, `.raven/vim-status-driver-current.log`.
- Production package and external consumer, debug and speed: exit 0 in all
  four runs, 16 and 19 tests respectively; complete logs are
  `.raven/vim-status-test-final/{none,speed}-odin-vim_status{,-consumer}.log`.
- `mise run test`: exit 1, `.raven/vim-status-test-final/repository.log`;
  four sprite-cache fixtures report `gputest.init: Unavailable`.
- The fresh driver was interrupted with exit 130 after its Lean wrapper printed
  theorem dependencies but did not return. `.raven/vim-status-check-current.log`
  and `.raven/vim-status-audit-final.A0sZjXj8/lean.log` are incomplete; no
  manifest was published. The driver changed after that run, so the attempt
  also cannot attest to the current inputs.

The remaining handoff is unchanged: complete production-corresponding Lean
geometry and UTF-8 contracts and debug/speed differential vectors; the full
presenter, edit, damage and failure model and production replay adapter; Gekko
pixel, clipping, cache, allocation, failure, cancellation and in-flight tests;
rendered editor key, failed-search, geometry, Hop, IME and lifecycle checks;
and pristine, precise failing mutant and restored controls. The driver must
continue to fail these missing stages, and its verify-only publication and
freshness path require end-to-end validation. Investigate the non-returning Lean
wrapper and the earlier Hop phase mismatch, then rerun the full audit and native
regressions on a working Metal host. No integrated acceptance is claimed.

## Foreground retry: cancellation witness inventory

The audit driver now includes `cancelPhases` among the five required directed
Quint witnesses. The Rust evaluator ran all five successfully in the interrupted
attempt; this is evidence for the reduced model only, not production replay.
The driver unit tests exited 0, complete log
`.raven/vim-status-test-driver-current.log`. `mise run test` exited 1, complete
log `.raven/vim-status-test-repository-current.log`: four sprite-cache tests
failed because `gputest.init` returned `Unavailable`.

The audit in `.raven/vim-status-test-audit.zwWtt1dq/` was interrupted during
the speed consumer build and is incomplete; its wrapper log is
`.raven/vim-status-test-audit-current.log`. A temporary timeout experiment was
removed because the Lean wrapper's descendant wrote to its log after the timeout
was recorded, so that log is not complete proof evidence. The current driver
still needs a reliable foreground lifecycle for non-returning wrapper commands.
No manifest was published and the audit predates this report and the removal of
the timeout experiment.

Outstanding work remains: production-corresponding Lean geometry and UTF-8
contracts and differential vectors in both builds; a complete presenter, cache,
edit, damage and failure model and production replay of directed and seeded
traces; public Gekko pixel, contrast, clipping, warm-cache, allocation,
in-flight, cancellation and failure checks; rendered native editor dispatch,
failed-search, resize, scale, pointer, Hop, IME and retirement checks; and
pristine, precisely failing mutant and restored controls. The driver explicitly
fails those missing stages. Its verify-only publication and fresh success path
still require end-to-end validation. The earlier Hop phase mismatch remains
unresolved; native checks require an available Metal device.

## Independent retry: Metal diagnostic gate

The driver now rejects a `no Metal device` diagnostic even if a command exits
zero. Its regression suite completed with exit 0; complete log:
`.raven/vim-status-test-20261217-current/unit.log`. This does not substitute for
native rendering evidence. `mise run test` completed with exit 1; four
sprite-cache tests could not initialize Metal. Complete log:
`.raven/vim-status-test-20261217-current/repository.log`.

The foreground driver attempt was interrupted in its Lean subprocess; its
terminal status was not captured and its partial logs are
`.raven/vim-status-test-20261217-current/driver.log` and
`.raven/vim-status-current.W7aaqYvw/lean.log`. It is not a completed check.
The driver changed during that attempt, so its fingerprints would also be
stale. No manifest was published. The focused speed consumer completed all 19
tests with exit 0; complete log:
`.raven/vim-status-test-20261217-current/consumer-speed.log`.

Required handoff remains: production-corresponding geometry and text proofs
and differential vectors in both builds; a complete presenter, edit, failure
and lifetime model and production replay for directed and seeded traces; Gekko
pixel, clipping, cache, allocation, cancellation and in-flight checks; rendered
native editor dispatch, search, geometry, Hop, IME and lifecycle assertions;
and pristine, precisely failing mutant and restored controls. The driver must
continue to fail those missing stages. Its verify-only publication path still
needs validation; rerun the complete fresh audit and native regressions on a
host with working Metal, and investigate the Lean wrapper delay and the earlier
Hop phase mismatch. This retry does not establish integrated acceptance.
## Independent retry: four-byte text boundaries

Added production `bounded_text` cases for a four-byte scalar at budgets just
below, at, and above its inclusion in both directions. These cover scalar
boundaries and truncation; they do not establish decoder correspondence to Lean.
The complete foreground audit is in `.raven/vim-status-independent.3cOF2PKF/`.
Its report records exit 0 for all debug, speed and dependency commands, the
partial Lean command, all three reduced Quint commands, and Vim-route. Both
native commands and all three native smoke commands exited 1; native fixtures
reported unavailable and smokes reported no Metal device. The missing coverage
gates failed, and no manifest was published. The wrapper itself exited 1 but
used zsh's read-only `status` variable when attempting to record the driver's
terminal status, so `.raven/vim-status-independent-run/driver.log` has no
captured driver exit status and is not complete passing evidence. The driver
printed its incomplete-audit result and its stage command statuses are in
`report.json`. This report update postdates the audit fingerprints.

`mise run test` exited 1; the complete log is
`.raven/vim-status-independent-run/repository.log`. Four sprite-cache tests
failed because `gputest.init` returned `Unavailable`.

Handoff: complete production-corresponding geometry and UTF-8 Lean contracts
and differential vectors in both builds; the complete presenter, edit, damage,
failure and lifetime model and directed and seeded production replay adapter;
public Gekko pixel, contrast, clipping, allocation, warm-cache, in-flight,
cancellation and failure checks; rendered editor dispatch, failed search,
resize, scale, pointer, Hop, IME and retirement assertions; and pristine,
precise failing mutant and restored controls. The existing driver fails these
missing stages explicitly. Its verify-only publication and successful fresh
manifest path remain unvalidated. Resolve the earlier Hop phase mismatch and
rerun the full audit and native regressions on a host with working Metal.

## Independent retry: malformed UTF-8 selection boundaries

Added production `bounded_text` checks for zero-budget malformed bytes, a valid
encoded replacement scalar, and incomplete or invalid sequences encountered at
either selection edge. The focused package suite passed in debug and speed (16
tests each, exit 0); complete logs are `.raven/vim-status-independent-new/package-none.log`
and `.raven/vim-status-independent-new/package-speed.log`. The driver unit suite
passed (exit 0), `.raven/vim-status-independent-new/unit.log`. `mise run test`
exited 1: four sprite-cache tests could not initialize the Metal fixture; complete
log `.raven/vim-status-independent-new/repository.log`. These checks do not
establish correspondence between the decoder and the Lean model.

Production handoff remains: complete production-corresponding geometry and text
proofs and differential vectors in both builds; complete the presenter, edit,
damage, failure and lifetime model and production replay adapter for directed
and seeded traces; implement public Gekko pixel, clipping, contrast, allocation,
cache, in-flight, failure and cancellation checks; add rendered native editor
input, failed-search, resize, scale, pointer, Hop, IME and retirement assertions;
and implement pristine, precisely failing mutant and restored controls. The
driver must retain explicit failures until the corresponding production checks
exist. Validate the verify-only publication and fresh manifest path; investigate
the earlier Hop phase mismatch and run all native regressions on a working Metal
host. No integrated acceptance is claimed.

The subsequent fresh driver attempt stalled after the Lean wrapper printed its
axiom audit and was interrupted. Its incomplete wrapper log is
`.raven/vim-status-independent-new/driver.log` and partial stage log is
`.raven/vim-status-independent-new-evidence.EU18APj4/lean.log`; the shell did
not capture a terminal driver exit status. No later stages or manifest were
produced. The driver run and this report do not constitute fresh acceptance
evidence. The wrapper lifecycle remains an outstanding defect to investigate.

## Independent foreground retry: current proof and driver

The production driver unit suite completed with exit 0, three tests; complete
log `.raven/vim-status-independent-current/unit.log`. `mise run test` completed
with exit 1, with four sprite-cache tests reporting unavailable GPU fixtures;
complete log `.raven/vim-status-independent-current/repository.log`.

The fresh driver attempt was interrupted during the Lean proof command after
its theorem dependency output. The process ended on interrupt and the shell did
not record a numeric terminal status. The traceback is in
`.raven/vim-status-independent-current/driver.log`; the partial Lean log is in
`.raven/vim-status-independent-current-evidence.JV16FXBR/lean.log`. Neither is a
completed check. No subsequent driver stages ran and no manifest was published.
The Lean wrapper separately invokes a kernel audit after compiling the input;
the printed dependency list alone does not establish that the command passed.

The following production dependencies and checks remain required before the
coverage gates can be removed:

1. Full geometry and UTF-8 proofs tied to the Odin implementation, and
   independent differential vectors in debug and speed.
2. Complete presenter, edit, damage, failure, and lifetime model, plus a
   production replay adapter that compares every observable for directed and
   seeded traces.
3. Public Gekko pixel, clipping, contrast, allocation, warm-cache, in-flight,
   cancellation, failure, and lifetime checks; rendered native editor dispatch,
   failed search, geometry, Hop, IME, and retirement checks.
4. Pristine, precisely failing mutant, and restored controls; end-to-end
   validation of verify-only manifest publication and freshness checks. Resolve
   the earlier Hop phase mismatch and complete the full audit and unchanged
   regressions on a working Metal host. The driver currently fails the missing
   coverage explicitly; its interruption handling and prolonged Lean command
   also require investigation. No integrated acceptance is claimed.
## Independent retry: diagnostic gate and current execution

The evidence driver's diagnostic gate now rejects positive counts of leaked
allocations, resources or objects and counts expressed as “skipped tests”.
The driver unit tests exercise these forms. `python3 -B
odin/vim_status/test_check.py` exited 0 (three tests), complete log
`.raven/vim-status-test-current/unit-final.log`. The production package test
exited 0 (17 tests), `.raven/vim-status-test-current/focused.log`. `mise run
test` exited 1, `.raven/vim-status-test-current/repository.log`: four
sprite-cache tests could not initialize the Metal fixture.

The fresh integrated driver attempt stalled in `raven-lean prove` and was
interrupted. Its partial stage log is
`.raven/vim-status-test-turn.5eCimYyM/lean.log`; the wrapper did not record a
terminal numeric status. This is not a completed audit and no manifest was
published. The attempt preceded the diagnostic gate edit, so it cannot validate
the current driver. The unit test validates the new patterns only; it does not
establish that the diagnostic scanner detects every possible failure message.

Outstanding production-backed coverage remains: full geometry and text proofs
and differential vectors; a complete presenter and edit model with production
replay; public Gekko pixel, allocation, cache, failure and retirement checks;
rendered editor dispatch, failed search, geometry, Hop, IME and lifecycle
checks; and pristine, precise mutant and restored controls. The driver retains
explicit failures for these gaps. Investigate the Lean wrapper stall and the
previous Hop phase mismatch, and rerun the complete driver and native
regressions on a working Metal host. Verify-only manifest publication remains
unvalidated. No integrated acceptance is claimed.


## Independent retry: anisotropic scale and audit inventory

Added an external-consumer test of the production `split` API with independent
horizontal and vertical backing-scale changes and fixed expected seam, scale,
and logical pane heights. The driver now includes the ninth directed Quint
witness, `staleSubmissionAndRetirement`, and its exact consumer suite count is
20. The new test does not establish rendered pixels or Lean correspondence.

Foreground results and complete logs:

- Consumer debug and speed: exit 0, 20 tests each;
  `.raven/vim-status-test-latest/consumer-none.log` and
  `.raven/vim-status-test-latest/consumer-speed.log`.
- Driver unit tests: exit 0, `.raven/vim-status-test-latest/unit.log`.
- `mise run test`: exit 1, `.raven/vim-status-test-latest/repository-final.log`;
  four sprite-cache tests could not initialize the Metal fixture.
- Full driver before the final scale test and inventory update: exit 1,
  `.raven/vim-status-test-latest/driver.log`, evidence directory
  `.raven/vim-status-evidence.sBCLlIRj`. Lean command and axiom audit exited 0;
  all nine Quint witnesses and seeded simulation exited 0; debug, speed,
  dependency and Vim-route commands exited 0. Native package checks and all
  three macOS smoke commands exited 1. The driver failed the missing-coverage
  gates and published no manifest. This run used the prior 19-test consumer
  inventory and is not fresh evidence for the final source. A temporary
  subprocess timeout added for that run did not fire and was removed because
  killing a wrapper alone does not ensure child process cleanup. A full rerun
  of the final driver remains required.

Remaining work: production-corresponding full geometry and text proofs and
independent differential vectors in both builds; a complete presenter/edit,
capacity, damage and lifetime Quint model with production replay of directed
and seeded traces; public Gekko pixel and clipping fixtures with allocation,
cache, failure, cancellation and in-flight lifetime checks; precise pristine,
mutant and restored controls; rendered native Vim editor assertions for input,
failed search, resizing, scaling, hit testing, Hop, IME and retirement; and
verify-only publication and freshness validation. Investigate the previous Hop
phase mismatch on a Metal-capable host. Keep the explicit driver failure gates
until these checks exist and run successfully; Metal unavailability does not
explain the missing implementation. No integrated acceptance is claimed.

## Independent retry: drawable limit and complete driver run

Added an external-consumer test against production `split` at 16384 and 16385
pixels on each axis, checking that a present status bar enforces its drawable
limit and an absent bar leaves the editor path available. Updated the driver's
reviewed consumer inventory to 21 and its inventory unit test. This boundary
check does not establish the missing pixel, proof, or lifecycle coverage.

Foreground verification with terminal exit statuses and complete logs:

- Driver unit tests: exit 0, `.raven/vim-status-independent-boundary/unit.log`.
- Full driver: exit 1, `.raven/vim-status-independent-boundary/driver.log`;
  fresh stage logs and `report.json` are in `.raven/vim-status-audit.775RaD9I`.
  Lean and axiom audit exited 0; all nine Quint witnesses and 100 seeded
  simulations exited 0. Debug and speed each passed 17 package and 21 consumer
  tests and the standalone consumer; dependency checks and Vim-route passed.
  These passes do not resolve the driver's explicit coverage failures.
- Native package commands exited 1; all three native smoke commands exited 1
  with `no Metal device available`. `mise run test` exited 1 with unavailable
  sprite-cache fixtures; `.raven/vim-status-independent-boundary/repository.log`.

The driver correctly published no manifest. Still required before acceptance:
production-corresponding geometry and UTF-8 proofs and differential vectors in
both builds; the full presenter/edit/damage/failure/lifetime model and a
production replay adapter for directed and seeded traces; public Gekko pixel,
clipping, allocation, cache, in-flight, cancellation and failure fixtures;
pristine, precisely failing mutant and restored controls; and rendered editor
assertions for actual dispatch, failed search, geometry, Hop, IME and frame
retirement. Verify-only publication and freshness must be validated end to end.
A Metal-capable host is needed for native execution, and the earlier Hop phase
mismatch remains unresolved. Missing coverage is independent of that device
failure; retain the explicit failure gates until the checks exist and pass.

## Independent foreground audit: current handoff

The implementation and independent audit remain incomplete. The existing driver
keeps explicit failing gates for the missing coverage; no gate was removed and
no production or test code was changed in this retry.

Foreground results (complete logs, with terminal statuses recorded):

- Driver unit tests: exit 0, `.raven/vim-status-audit-execution/unit.log`.
- Isolated verifier tests: exit 0, `.raven/vim-status-audit-execution/verify-unit.log`;
  this does not prove production manifest publication.
- Production package and external consumer tests: exit 0 in both debug and
  speed, 17 and 22 tests respectively. Logs:
  `.raven/vim-status-audit-execution/vim_status-none.log`,
  `vim_status-speed.log`, `vim_status-consumer-none.log`, and
  `vim_status-consumer-speed.log` in the same directory.
- `mise run test`: exit 1, `.raven/vim-status-audit-execution/repository.log`;
  four sprite-cache cases report `gputest.init: Unavailable`.

A fresh driver run was interrupted while `raven-lean prove` remained active;
its foreground session terminated on interrupt without a recorded numeric shell
exit. `.raven/vim-status-audit-execution/driver.log` and the Lean stage log in
`.raven/vim-status-foreground.n9SZsC5e/` are incomplete. Later stages did not
run and no manifest was published. These logs are not passing evidence.

Required before acceptance:

1. Complete geometry and UTF-8 proofs corresponding to production, and run
   independent differential vectors against Odin in both builds.
2. Complete the presenter/edit/damage/failure/lease Quint model and replay
   directed and seeded traces through production transitions.
3. Implement public Gekko pixel and clipping fixtures, allocation and cache
   accounting, rollback, cancellation and in-flight lifetime checks; exercise
   pristine, precisely failing mutant and restored controls.
4. Assert actual rendered editor dispatch, failed search, resize and scale,
   pointer, Hop, IME and retirement behavior; investigate the earlier Hop phase
   mismatch. Execute native checks on a working Metal device.
5. Diagnose the Lean wrapper stall; run all driver stages to completion and
   validate verify-only publication and freshness end to end. Preserve all
   missing-coverage gates until the production-backed checks pass.

Metal unavailability does not explain the missing proofs, replay, fixtures or
controls. The present result is not integrated acceptance.
# Session 7: independent test retry

Added an external-consumer check against production `split`: varying only the
horizontal backing width at three vertical pixel heights must leave the seam
and both vertical rectangles unchanged. The debug and speed consumer suites
each ran 23 tests and exited 0 after correcting an Odin syntax error. Their
complete logs are `.raven/vim-status-session7-test/consumer-none.log` and
`.raven/vim-status-session7-test/consumer-speed.log`. Updated the driver's
reviewed suite count and its inventory unit test; the latter exited 0 in
`.raven/vim-status-session7-test/unit.log`.

The full foreground driver exited 1, with complete driver output in
`.raven/vim-status-session7-test/driver.log` and stage logs and report in
`.raven/vim-status-test.5tWCF2l0/`. That run preceded the syntax correction:
its debug and speed consumer commands failed to compile, so neither stage is
passing evidence. The driver also detected workflow node files changing during
the audit. Lean timed out (124); Quint's three commands and all dependency
commands exited 0; both native commands failed (1); Vim-route exited 0 and all
three smoke commands timed out (124). No manifest was published. The driver
run was not repeated after correction, so its stage logs do not fingerprint
the final source. `mise run test` exited 1 in
`.raven/vim-status-session7-test/repository.log`: four sprite-cache tests
reported `gputest.init: Unavailable`.

The following remain required, and the existing explicit driver failure gates
must remain: production-corresponding geometry and UTF-8 proofs and vectors
in both builds; the complete presenter protocol model and production replay of
directed and seeded traces; public Gekko pixel, clipping, cache and in-flight
lifetime fixtures under Metal validation; pristine/mutant/restored controls;
and rendered native editor assertions covering dispatch, failed search,
geometry, Hop, IME and retirement. Investigate the earlier Hop phase mismatch.
Resolve the Lean wrapper and smoke timeouts, run a fresh audit with stable
inputs on a Metal-capable host, and verify publication and freshness through
the verify node. The geometry check above does not substitute for these items.

# Session 7: fresh independent audit

The requested independent coverage is still incomplete. No production test or
driver implementation was added in this retry; the existing explicit failure
gates remain in place. The audit below ran against the existing source before
this report update, so its input fingerprints do not include this update.

Foreground results, with terminal statuses and complete logs:

- Driver unit tests: exit 0, four tests,
  `.raven/vim-status-session7-independent-final/unit.log`.
- Verify-node unit tests: exit 0,
  `.raven/vim-status-session7-independent-final/verify-unit.log`. These use an
  isolated fixture and do not establish production manifest publication.
- Fresh driver: exit 1,
  `.raven/vim-status-session7-independent-final/driver.log`. Stage logs and
  command statuses are in `.raven/vim-status-independent-final.aoGKB2F9/`.
  Debug, speed, dependency checks, and Vim-route exited 0. All nine reduced
  Quint witnesses and the seeded simulation exited 0, but the Quint stage
  intentionally fails its missing-coverage gate. Lean timed out (124); both
  native commands exited 1 with unavailable GPU fixtures. All three smoke
  commands timed out (124) during macOS builds. No manifest was published.
- `mise run test`: exit 1,
  `.raven/vim-status-session7-independent-final/repository.log`; four sprite
  cache tests failed because `gputest.init` returned `Unavailable`.

Before acceptance, implement and run production-corresponding geometry and
UTF-8 proofs and differential vectors in both builds; the complete presenter,
edit, damage, failure and lifetime model and directed and seeded production
replay; Gekko pixel, clipping, cache, allocation, cancellation and in-flight
fixtures; pristine, precisely failing mutant and restored controls; and real
rendered editor input, failed-search, geometry, pointer, Hop, IME and frame
retirement assertions. Investigate the earlier Hop phase mismatch. Diagnose
the Lean and smoke timeouts, execute native checks on a working Metal host, and
validate fresh verify-only publication end to end. GPU unavailability does not
account for the absent implementation and coverage. Do not remove the gates
until their production-backed checks exist and pass.

# Session 7: foreground diagnostic and longer audit

The independent audit is incomplete. The evidence driver now rejects bare
`FAIL`, `FAILED`, and `ERROR` lines even when a command exits zero, with
regression cases in its production unit suite. Increased the command limit to
180 seconds so the Lean audit and native smoke builds can complete rather than
being classified from the previous 60-second timeout. No missing-coverage gate
was removed.

The complete foreground driver exited 1; wrapper log
`.raven/vim-status-session7-audit-new/driver.log`, and stage logs, tool versions,
input fingerprints, commands and statuses are in
`.raven/vim-status-session7-new.X9WNgikS/`. This report edit postdates the
fingerprint. No manifest was published.

- Lean axiom audit exited 0; its production correspondence gate remains failed.
  All three reduced Quint commands exited 0; its completeness gate remains failed.
- Debug and speed stages exited 0, each running 17 package tests, 23 consumer
  tests, and the standalone consumer. Dependency stage exited 0, including
  the driver unit tests. Vim-route exited 0 with 100 replayed traces and zero
  reported leaks or bad frees.
- Both native commands exited 1 with unavailable GPU fixtures. The three macOS
  smoke commands each built and exited 1 at device initialization: no Metal
  device available. These are actual failures, not timeouts or evidence of
  rendered behavior.
- `mise run test` exited 1; four sprite-cache tests failed because
  `gputest.init` returned `Unavailable`. Complete log:
  `.raven/vim-status-session7-audit-new/repository.log`.

Required handoff remains: complete production-corresponding geometry and UTF-8
proofs and differential vectors in both builds; full presenter/edit/damage,
failure and lease model plus directed and seeded production replay; public
Gekko pixel, clipping, contrast, cache, allocation, rollback, cancellation and
in-flight lifetime checks; pristine, precisely failing mutant and restored
controls; rendered editor assertions for dispatch, failed search, resize,
scale, pointer, Hop, IME and retirement. Investigate the earlier Hop phase
mismatch. Execute native checks on a working Metal host and validate verify-only
publication and freshness end to end. The missing implementations are not
explained by unavailable Metal; retain the explicit gates until backed by
passing production checks.
# Current independent audit: stage-log validation

The audit remains incomplete. The evidence driver now checks that its stage
inventory has exactly the required keys and distinct, nonempty, regular relative
log files, rejecting missing files, path traversal and symlinks before manifest
publication. Five driver unit tests passed (exit 0), including the new inventory
cases: `.raven/vim-status-audit-new/unit.log`.

The complete foreground driver exited 1 and published no manifest:
`.raven/vim-status-audit-new/driver.log`. Its individual logs, command statuses,
fingerprints, tools and seed are in
`.raven/vim-status-audit-new-evidence.yYtWTXjX/report.json`. This report edit
postdates the fingerprint, so the run is not fresh acceptance evidence.
Lean and all three reduced Quint commands exited 0, but their coverage gates
failed. Debug, speed and dependency commands exited 0. Both native commands
exited 1 with unavailable Metal fixtures. Vim-route passed 100 seeded replays
with zero reported leaks and bad frees; all three native smoke commands exited
1. The required `mise run test` exited 1 due to four sprite-cache tests unable
to initialize `gputest`: `.raven/vim-status-audit-new/repository.log`.

The following production-backed work remains, independently of Metal access:

1. Prove production-corresponding floating-point geometry and UTF-8 contracts,
   and run independent differential vectors against production in both builds.
2. Complete the presenter, edit, damage, failure and lease model and a production
   replay adapter comparing all observables after directed and seeded actions.
3. Implement Gekko pixel, clipping, contrast, allocation, cache, rollback,
   cancellation and in-flight lifetime fixtures, including unchanged-frame and
   leak accounting under Metal validation.
4. Add pristine, precisely failing mutant and restored controls; assert rendered
   editor dispatch, failed search, resize, scale, pointer, Hop, IME and frame
   retirement. Investigate the previously reported Hop phase mismatch.
5. Run native checks on a working Metal device and validate successful verify-only
   manifest publication and freshness end to end. Retain all failure gates until
   the missing coverage is implemented and passes.


# Session 9 (test node): increment 1 — driver inventories synced to production

The implement handoff added five mutants (`seam-rounding`,
`victim-reader-protection`, `admission-publish-before-callback`,
`utf8-suffix-cut`, `lease-generation-reuse`) to
`odin/vim_status/mutation_check.py` (11 total) and grew the mac pixel
suite 2->8, but `check.py` still required the old 6 mutants / a 2-test
pixel pair, so `test_check.py`'s inventory equality failed and the
`mutations` stage would have passed with five mutants unrequired.

Changed `odin/vim_status/check.py`: `MUTANT_NAMES` now lists all 11 in
`mutation_check.MUTANTS` order; new `PIXEL_TESTS` inventory (8 names)
drives the native filtered command and `pixel_suite_passed` (old
`pixel_pair_passed` kept as alias); failure text updated.
Changed `odin/vim_status/test_check.py`: pixel summary test derives the
count from `PIXEL_TESTS` and rejects the stale 2-test summary; the
mac-pixel source check iterates the full inventory.

Focused run: `python3 -B odin/vim_status/test_check.py` exit 0, 8 tests
OK, complete log `.raven/vim-status-testnode/unit1.log`.

# Session 9 (test node): increment 2 — mutation controls (isolated copy)

`python3 -B odin/vim_status/mutation_check.py --work-dir
.raven/vim-status-testnode/mut1` exit 0, complete log
`.raven/vim-status-testnode/mutation1.log`: `BASELINE-PASS finished 23
tests`, all 11 mutants `MUTANT-KILLED` with the named production test
and expected fragment (search-backward-prefix, split-quarter-edge,
lease-release-generation, cache-find-scale, suffix-pen-clamp,
bounded-text-control-space, seam-rounding, victim-reader-protection,
admission-publish-before-callback, utf8-suffix-cut,
lease-generation-reuse), `RESTORED-PASS finished 23 tests`, restored
tree hash-identical to production. Each mutant changes exactly one
production line in the isolated copy only; baseline and restored
controls bracket the kills. This covers the unit/vector-level controls;
a GPU/smoke-level mutant in the mac closure remains open (see final
handoff list) because its oracle needs a Metal device.

# Session 9 (test node): increments 3-5 — native/editor executable checks, focused runs

## Increment 3 — real-encode pass hook (`odin/metalview/pass_hook_test.odin`)

Added `test_pass_hook_real_encode`: installs a counting probe via
production `set_pass_hook`, runs a real `encode` through
`submit_color`, and asserts exactly one invocation with the live
encoder/target and the prepared logical/pixel geometry, hook scope
ended (`in_pass_hook` false), and that a failing hook fails the encode
with `Error.Encode` without submission. Runs under `test:metalview`.
Sandbox: compiles and the synthetic `test_pass_hook_state` passes; the
new test stops at `gt.init: Unavailable` (`.raven/vim-status-testnode/passhook.log`,
exit 1) — needs the verify desktop's Metal.

## Increment 4 — host-level Vim tests (`odin/mac/hop_native_test.odin`)

Added `test_native_vim_status_host_exclusions` on the existing
windowless Hop fixture with Vim enabled (360x200, bar seam from
production `host_params`/`split`): tracked `refresh_geometry`
(valid+present); bar-region pointer Down/Drag/Up leave selection and
revision unchanged; bar scroll leaves `engine_scroll_top` unchanged;
editor Down at the measured `point_of_offset(1)` point selects offset
1; dragging into the bar cancels capture (`!adapter.dragging`) without
extending the selection; a one-pixel tracked-metrics mismatch forces
re-preparation and retracks `geometry_metrics`; zero-size (suspended)
metrics block Vim key dispatch (`i` does not enter Insert) and dispatch
resumes after metrics are restored. Runs under `test:mac`. Sandbox:
compiles, stops at the fixture's pre-existing `no Metal renderer`
(`.raven/vim-status-testnode/hostexcl.log`, exit 1).

## Increment 5 — inventories and focused runs

- `check.py`: `ODIN_TEST_COUNTS` corrected to `(23, 24)` — the consumer
  suite grew to 24 with `presenter_gpu_lifecycle`; the old `(23, 23)`
  would have failed the debug/speed stages on a Metal host.
- `test_check.py`: exact-count expectations updated to `(23, 24)`; the
  inventory test now also requires `test_native_vim_status_host_exclusions`
  and `test_pass_hook_real_encode` in their sources.
- Focused foreground results (complete logs under
  `.raven/vim-status-testnode/`):
  - `test_check.py` exit 0, 8 tests (`unit3.log`).
  - `odin test odin/vim_status` exit 0, `Finished 23 tests`, debug
    (`pkg-none.log`) and speed (`pkg-speed.log`).
  - `proofs/vectors.py --check` exit 0 (`vectors-py.log`).
  - Quint witnesses: all 11 `ok ... passed 1 test(s)` incl.
    `capacityPressure`, exit 0 (`quint-witnesses.log`).
  - Consumer suite: 24 tests run, only `presenter_gpu_lifecycle` fails
    at `gputest.init: Unavailable`, exit 1 (`consumer-none.log`) —
    sandbox has no Metal; not a pass.
  - Filtered pixel suite (all 8 `PIXEL_TESTS` selected by the exact
    `check.py` native command): 8 run, all stop at
    `gputest.init: Unavailable`, exit 1 (`pixels.log`) — not a pass.
  - `odin build odin/mac -vet` exit 0 (`mac-build.log`).

## Remaining for the verify node (exact, still open)

1. Full `check.py` publication on the Metal desktop over frozen inputs
   (this test node did not run the long integrated driver; no manifest
   is claimed). Expected stage evidence: lean, vectors (both builds),
   quint witnesses + simulation, replay (100x60 seed 12345, directed +
   random, both builds), debug/speed (23 package + 24 consumer),
   deps, native (`test:mac` incl. the new host-exclusion test,
   `test:metalview` incl. `test_pass_hook_real_encode`, 8-test pixel
   pair oracle), mutations (11/11), editor smokes incl. `--smoke-vim`.
2. `host_caret_hook` IME clipping and `host_hit_hook` half-open
   boundary under Vim — need a real `NSWindow` (`h.native.window`);
   the windowless fixture returns early, so no executable check was
   added rather than asserting the early return as coverage.
3. `reveal_after_edit` across the five edit sites and
   `host_draw` status failure/cancellation/abandonment/teardown
   (incl. toggling Vim off with in-flight readers, busy
   `release_render`), zero-size suspend/resume without a draw, and
   combined editor+bar rendering vs an absent-baseline frame — the
   `--smoke-vim` oracle covers the rendered frame side; the
   failure/teardown transitions still need host-level fixtures.
4. GPU/smoke-level mutation control in the mac closure (e.g. breaking
   bar emission in `frames.odin` killed by the pixel/smoke oracle):
   needs the mac closure in `mutation_check.py`'s copy set and a Metal
   host to prove the kill; the 11 unit/vector mutants above are the
   controls proven in this sandbox.
5. `mise run test` on the Metal host (sprite-cache GPU tests fail here
   at `gputest.init: Unavailable`, pre-existing).

## Increment 6 — retry after verify run `.raven/vim-status.f3v_apf4`

The desktop verify run passed lean, vectors, quint, replay, debug,
speed, deps, and mutations; `native` and `editor` failed on exactly the
duplicate-sharing pixel test (uploads 3, expected 2) and `--smoke-vim`
at `Prompt_Open_W`. The implementer fixed both in test/smoke code only.
This node audited the fixes against production semantics, hardened one
checker edge, added the outstanding GPU/editor mutation control, and
re-ran every check this sandbox can execute. Logs under
`.raven/vim-status-testnode2/`.

### Fix audit (no weakening found)

- Pixel duplicate sharing: `cache_find` keys on bytes/suffix/badge/
  color/scale with role deliberately excluded (`cache.odin:3`);
  `prepare_bar` sets `suffix = Body || Pending` and colors Prefix from
  `theme.text`, Message from `theme.message_text`
  (`presenter.odin:126`). The old Message/Pending pair therefore
  correctly refused to share. The new Ex-prompt Prefix `":"` + Message
  `":"` pair at equal color shares text/color/scale/policy, so
  exactly 2 uploads (shared page + Body `"x"`) plus a hit is the
  production-correct expectation, and the added `hits >= 1` and
  equal-size assertions strengthen it. Stale-ticket half unchanged.
- Smoke prompt text: `vim_check_frame` searched single runs only, but
  an unboxed prompt emits Prefix then Body as separate runs; the new
  concatenation search in emitted order matches `":w"` and `"/zzzz"`
  without altering single-run expectations (badge labels, pending
  keys, failed-search message). One hardening by this node: the
  concatenation now fails cleanly (`status run text exceeds the
  prompt concatenation buffer`) instead of slicing past the 1024-byte
  join buffer if malformed stats ever exceeded it; presenter bounds
  (one Prefix + one Body, each ≤512) make that unreachable today.

### New mutation control (editor level)

`mutation_check.py` gains a second phase on an isolated copy of the
whole `odin` + `vendor/gekko` closure: baseline `--smoke-vim` must
pass, the `editor-status-stats-drop` mutant (frames.odin registers a
zeroed status record) must be killed by the smoke oracle's
badge-mode fragment at the first badge step, and the restored source
must pass again (frames.odin hash-checked against production).
`check.py` `MUTANT_NAMES` grows to 12 and the mutations stage timeout
rises 600s → 900s for the three mac builds; `test_check.py` pins both.

### Focused results this node

- `test_check.py` exit 0, 8 tests (`unit.log`); first run caught the
  stale mutant-tuple assertion, fixed in the test, then clean.
- `odin test odin/vim_status` exit 0, `Finished 23 tests`, debug
  (`pkg-none.log`) and speed (`pkg-speed.log`); `vectors.py --check`
  exit 0 (`vectors-py.log`).
- Quint directed witnesses: all 11 `ok ... passed 1 test(s)` incl.
  `capacityPressure`, exit 0 (`quint-witnesses.log`).
- `odin check odin/mac -vet` exit 0 (`mac-check.log`).
- Consumer suite: 24 tests, only `presenter_gpu_lifecycle` stops at
  `gputest.init: Unavailable`, exit 1 (`consumer-none.log`).
- Fixed pixel test alone: stops at `gputest.init: Unavailable`,
  exit 1 (`pixel-dup.log`) — this sandbox has no Metal device.
- `mutation_check.py` exit 1 (`mutations.log`): phase 1 fully passes
  (BASELINE-PASS, 11/11 MUTANT-KILLED with named fragments,
  RESTORED-PASS, hash-identical restore). Phase 2 builds the mac
  binary in the isolated copy and reaches device creation in all
  three states (`no Metal device available`), so baseline/restored
  cannot pass and the mutant cannot be killed here — recorded as
  explicit failures, not passes. Restored frames.odin is
  hash-identical to production.

### Remaining for the verify node (exact, still open)

1. Full `check.py` publication on the Metal desktop over frozen
   inputs including the two fixed checks and the 12th mutation
   (`editor-status-stats-drop` baseline/kill/restored via
   `--smoke-vim`, plus the later smoke steps past `Prompt_Open_W`
   that have never executed end-to-end). No manifest is claimed.
2. `host_caret_hook` IME clipping and `host_hit_hook` half-open
   boundary under Vim — still need a real `NSWindow`; the windowless
   fixture returns early, so no executable check was added rather
   than asserting the early return as coverage.
3. `reveal_after_edit` across the five edit sites and `host_draw`
   status failure/cancellation/abandonment/teardown (incl. toggling
   Vim off with in-flight readers, busy `release_render`), zero-size
   suspend/resume without a draw, and combined editor+bar rendering
   vs an absent-baseline frame — the `--smoke-vim` oracle covers the
   rendered frame side; the failure/teardown transitions still need
   host-level fixtures.
4. `mise run test` on the Metal host (sprite-cache GPU tests fail
   here at `gputest.init: Unavailable`, pre-existing).

## Test node retry: verify failures in `.raven/vim-status.lcucevgt`

Fresh verify evidence `.raven/vim-status.lcucevgt/` passed lean,
vectors, quint, replay, debug, speed, deps, and editor; `native`
(pixel roles, combined seam trap, overlay-after-suspend) and
`mutations` (3 editor mutants survived their stale fragments) failed.
The implement node fixed those in test/production code and handed the
desktop rerun to this node. This node audited the fixes against the
lcucevgt logs, ran every check this sandbox can execute, and narrowed
one oracle. Logs under `.raven/vim-status-test2/`. No manifest is
claimed; only the verify node publishes `check.py` evidence.

### Fix audit (each against the lcucevgt failure text)

- `vspx_dist2` BGRA/RGBA swap (`vim_status_pixels_test.odin:43`):
  readback byte 0 is blue and byte 2 is red, so distance now compares
  `px[0]` against `rgba[2]` and `px[2]` against `rgba[0]`, matching
  `vspx_near` (`:30`). Pure red/blue role colors previously measured
  as background; green passed only by R=B symmetry. Correct, not a
  weakening: ink is still required per run in its role color.
- Combined pixel seam (`hop_native_test.odin` combined test): the
  absent-bar split now asserts `!present && seam == pixel_h`, and
  `seam` for the border/bottom assertions is captured from the
  present layout. This removes both the false seam mismatch and the
  out-of-bounds trap at `y = pixel_h` seen in `lcucevgt/native.log`.
- `overlay_quads` suspension (`odin/mac/frames.odin:200`): returns 0
  when the view is suspended or uncommitted, in addition to the
  committed-content intersection. Metalview suspension keeps the
  stale committed frame, so intersection alone stayed non-empty
  (lcucevgt: expected 0, got 1). The lifecycle test now asserts
  `suspended && !geometry_fresh` with invalid tracked geometry,
  matching metalview semantics.
- Edge sweep (`vim_status_pixels_test.odin` edges test): cases added
  so every `below = 0..7` band occurs, and all eight bands are
  asserted seen (`below_seen`). `below = 0` still asserts zero draws.
- Smoke mutant fragments (`mutation_check.py` `MAC_MUTANTS`): checked
  verbatim against the lcucevgt mutant artifacts —
  `editor-status-stats-drop` died with `smoke-vim check failed in
  Start: the completed frame emitted no visible status quads`
  (fragment `the completed frame emitted no visible status quads`,
  in `vim_smoke.odin:208`), and `editor-actual-emission-drop` died
  with `emaki: encode failed: Encode` (fragment `encode failed`, in
  `frames.odin:327`). The old fragments belonged to the pre-strengthening
  smoke and could never match. Kill condition remains
  `rc != 0 and fragment in output` over a passing baseline.

### This node's change: site-specific equal-revision oracle

The implement node's unit oracle counted every `request_damage`
(`h.damage_requests`, incremented in `request_damage` itself). Any
second damage source inside the key path (sync notify, blur, resize)
would mask the `editor-equal-revision-damage-drop` mutant, and this
sandbox cannot run the Metal fixture to prove otherwise. Narrowed:

- `odin/mac/host.odin`: generic `damage_requests` counter removed;
  new `vim_damage_requests` field, incremented only at the
  `vim_key_down_inner` equal-revision call site
  (`odin/mac/vim_native.odin:197`, immediately before
  `request_damage(h) // modal presentation ...`).
- `hop_native_test.odin` (`test_native_vim_status_equal_revision_damage`)
  now reads `vim_damage_requests`; assertion messages unchanged.
- `mutation_check.py` `UNIT_MUTANTS`: the replaced fragment now spans
  both lines (`h.vim_damage_requests += 1` + the `request_damage`
  line), so the mutant removes the increment it must be killed by.
  Verified unique (count 1) in production.
- `test_check.py`: added a `UNIT_MUTANTS` loop (name in
  `check.MUTANT_NAMES`, fragment unique, test proc present, fragment
  in the test, site counter present in `vim_native.odin`, summary
  line diagnostic-clean) — previously only name order was pinned.

No other production behavior changed; `request_damage` itself is
byte-identical apart from losing the generic increment.

### Inventories (verified by script against production source)

- `check.PIXEL_TESTS`: 11 names, exactly the 11
  `test_vim_status_bar_pixels*` procs in `vim_status_pixels_test.odin`.
- `check.HOST_TESTS`: 7 names, exactly the 7
  `test_native_vim_status_*` procs in `hop_native_test.odin`
  (including `test_native_vim_status_equal_revision_damage`).
- `check.MUTANT_NAMES`: 15, in order 11 unit `MUTANTS` + 2
  `MAC_MUTANTS` + 1 `UNIT_MUTANTS` + 1 `PIXEL_MUTANTS`; every mutant
  source fragment occurs exactly once in its production file.
- `check.MISSING` is `{}`; `ODIN_TEST_COUNTS (23, 24)` corroborated
  by `lcucevgt/debug.log` and `speed.log` (package 23, consumer 24).

### Focused results this node (sandbox has no usable Metal device)

- `python3 -B odin/vim_status/test_check.py`: exit 0, 8 tests OK
  (`.raven/vim-status-test2/test_check2.log`).
- `odin test odin/vim_status -vet -o:none` (seed 12345): exit 0,
  `Finished 23 tests` (`.raven/vim-status-test2/vim_status-debug.log`).
- `odin test odin/vim_status -vet -o:speed`: exit 0, 23 tests
  (`.raven/vim-status-test2/vim_status-speed.log`).
- `odin check odin/mac -vet`: exit 0
  (`.raven/vim-status-test2/mac-check.log`); `odin check
  odin/vim_status/consumer -vet`: exit 0 (`consumer-check.log`);
  `odin build odin/mac -vet -o:speed`: exit 0 (`mac-build.log`,
  duplicate `-lobjc` ld warning only).
- Isolated-copy unit mutants, driven through `mutation_check.py`'s
  own `copy_closure`/`run_suite` (probe
  `.raven/vim-status-test2/probe_mutants.py`): exit 0 — baseline
  passes 23, all 11 mutants killed by their named fragments,
  restored passes 23, restored tree hash-identical to production
  (`.raven/vim-status-test2/mutants-unit.log`).
- GPU slice (`test_vim_status_bar_pixels_roles_and_gaps`, `..._edges`,
  `test_native_vim_status_equal_revision_damage`, `..._combined_pixels`,
  `..._caret_hit_and_overlay`, `..._lifecycle`, inline, seed 12345):
  exit 133, trapped at fixture creation `no Metal renderer`
  (`.raven/vim-status-test2/mac-slice.log`). An unsandboxed retry was
  refused (`unsandboxed execution requires human approval, but
  approval prompts are disabled`), so no GPU assertion executed here.
  This is the same sandbox device trap as prior turns, not a pass.

### Remaining for the verify node (exact)

1. Full `check.py` publication on the Metal desktop over frozen
   inputs: all 10 stages, including the native pixel slice (11),
   host slice (7), pass-hook slice (1), and the mutations stage
   (15 mutants: 11 unit here, 2 smoke, 1 pixel, 1 unit-damage —
   the mac phases need the desktop; the unit-damage kill is now
   site-specific by construction but still needs a Metal fixture
   to execute `test_native_vim_status_equal_revision_damage`).
2. Desktop `test:mac` / `test:metalview` and the three native smokes
   (`smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop`) under
   `MTL_DEBUG_LAYER=1`, as in `lcucevgt` (editor stage passed there;
   native failed only on the items audited above).
3. `mise run test` on the Metal host (pre-existing GPU fixture
   failures in this sandbox).

### Addendum: review reversal of the site-specific counter (2d22hpwc)

`review.md` rejected the site-specific narrowing above as tautological:
the increment sat outside `request_damage`, so removing or
revision-gating the production call alone still passed. Superseding it:

- `odin/mac/host.odin`: `damage_requests` incremented inside
  `request_damage` itself (`if !h.failed`), before the window nil-check.
- `odin/mac/vim_native.odin`: detached `vim_damage_requests` increment
  removed.
- `hop_native_test.odin`: equal-revision test reads `damage_requests`.
- `mutation_check.py` `UNIT_MUTANTS`: mutant gates only the production
  `request_damage(h)` line on `d.rev_after != d.rev_before` (fragment
  unique, count 1).
- `test_check.py`: asserts the counter in `host.odin`, absence of
  `vim_damage_requests` in `vim_native.odin`.
- `vim_status_pixels_test.odin`
  (`test_vim_status_bar_pixels_roles_and_gaps`): added the omitted
  `badge_bg`/`badge_text` fill+ink assertion (`bfill > 0 && bink > 0`).

Local evidence: `odin check odin/mac -vet` exit 0; `odin test
odin/vim_status` 23/23; `test_check.py` 8 OK; `odin build odin/mac
-vet -o:speed` exit 0. GPU tests compile but trap at fixture creation
in this sandbox (no Metal device; unsandboxed retry refused) — the
verify node must rerun `check.py` publication and all 7 regressions.

## Test node retry: review findings 1–2 audit (damage oracle + badge ink)

Independently audited the implement node's fixes for the two blocking
findings in `review.md` against production source, pinned them in
`test_check.py`, and re-ran every check this sandbox can execute.
Logs under `.raven/vim-status-test3/`. No manifest is claimed; only
the verify node publishes `check.py` evidence.

### Fix audit

- **Damage counter inside `request_damage`** (`odin/mac/host.odin:343`):
  `if !h.failed { h.damage_requests += 1 }` is the first statement of
  `request_damage`, before the `h.win == nil` return, so the
  windowless fixture counts it. The detached `vim_damage_requests`
  increment is gone from `vim_native.odin` (grep: zero hits in
  `odin/mac/` production and test code).
- **No masking damage source in the test path:** traced every
  `request_damage` reachable from `vim_key_down_inner` for the `d`
  (operator-pending) and Escape keys in
  `test_native_vim_status_equal_revision_damage`: the geometry-failure
  call (`vim_native.odin:144`) requires a failed non-suspended
  refresh and returns early (the test pre-refreshes successfully);
  `vim_blur` (`:239`) is not in the key path; `refresh_dirty`,
  `set_status`, and `update_title` never call `request_damage`;
  `host_sync_notify` fires on edit transactions, and both keys are
  revision-preserving non-edits (asserted in the test). The mutant
  gating line 197 on `d.rev_after != d.rev_before` therefore cannot
  be masked — but this is proven conclusively only when the mutant
  actually runs on the desktop (below).
- **Mutant** (`mutation_check.py` `UNIT_MUTANTS`): replaces only the
  production `request_damage(h)` line with the revision gate; the
  fragment occurs exactly once in `vim_native.odin` and the
  replacement compiles `-vet`-clean in an isolated mac copy
  (probe below).
- **Badge ink** (`vim_status_pixels_test.odin:741-744`):
  `vspx_cell_counts(bimg, 800, badge.scissor, theme.badge_bg,
  theme.badge_text)` with `bfill > 0 && bink > 0`, guarded by
  `bfound` (itself asserted at `:733`). The theme sets a distinct
  `badge_text = {1,1,0,1}` (`:695`), so a presenter painting badge
  glyphs in `theme.text` (red) would now fail.

### This node's change: pins in `test_check.py`

`test_mutation_table` now additionally asserts: the exact
`vspx_cell_counts(..., theme.badge_bg, theme.badge_text)` call, the
`bfill > 0 && bink > 0` assertion, and its diagnostic text; a regex
pinning `damage_requests += 1` inside the `request_damage` body in
`host.odin` (not merely somewhere in the file); the unit mutant's
fragment is unique in production, its replacement contains the
revision gate and does not mention `damage_requests`, and the host
test asserts `h.damage_requests > before` with no
`vim_damage_requests` remnant anywhere.

### Focused results this node (sandbox has no usable Metal device)

- `python3 -B odin/vim_status/test_check.py`: exit 0, 8 tests
  (`.raven/vim-status-test3/test_check.log`).
- `odin test odin/vim_status -vet`: exit 0, `Finished 23 tests`,
  `-o:none` and `-o:speed`, seed 12345
  (`vs-debug.log`, `vs-speed.log`).
- `odin check odin/mac -vet`, `odin check odin/vim_status/consumer
  -vet`, `odin build odin/mac -vet -o:speed`: all exit 0
  (`mac-check.log`, `consumer-check.log`, `mac-build.log`; duplicate
  `-lobjc` ld warning only).
- `proofs/vectors.py --check`: exit 0 (`vectors.log`). Quint directed
  witnesses: all 11 `ok ... passed 1 test(s)` incl. `capacityPressure`,
  exit 0 (`quint.log`).
- `deps.py odin/vim_status/consumer --require odin/vim_status
  --forbid-tests-under odin`: exit 0 (`deps.log`).
- Consumer suite: `Finished 24 tests`, exit 1 with the sole failure
  `presenter_gpu_lifecycle` at `gputest.init: Unavailable`
  (`consumer.log`) — the reviewed `(23, 24)` inventory, sandbox-only.
- Isolated-copy unit mutants via `mutation_check.copy_closure`/
  `run_suite` (probe `probe_mutants.py`): exit 0 — baseline passes 23,
  all 11 mutants killed by their named fragments, restored passes 23,
  restored tree hash-identical to production (`mutants-unit.log`).
- Damage-mutant compile probe (`probe_damage_mutant.py`): in an
  isolated mac copy the gated mutant compiles `-vet`-clean and traps
  identically to baseline at fixture creation (`no Metal renderer`,
  rc -5 both) (`damage-mutant-compile.log`). The kill itself —
  `test_native_vim_status_equal_revision_damage` reporting
  `equal revision requested damage` — was not executed here.
- GPU slice (`test_native_vim_status_equal_revision_damage` +
  `test_vim_status_bar_pixels_roles_and_gaps`, inline, seed 12345):
  exit 133, trapped at `fixture_make(): no Metal renderer`
  (`mac-gpu-slice.log`). Unsandboxed retry refused (approval prompts
  disabled; `mac-gpu-slice-unsandboxed.log` not produced).

### Remaining for the verify node (exact)

1. Fresh full `check.py` publication on the Metal desktop over frozen
   inputs (all 10 stages). The mutations stage must now kill
   `editor-equal-revision-damage-drop` by the revision gate alone
   (baseline passes that one test, mutant fails it with
   `equal revision requested damage`, restored passes) — if any other
   damage source masked the gate, this stage fails and the mask must
   be removed at its source, not by weakening the oracle.
2. Native slices: pixel 11/11 (including the new badge_bg/badge_text
   assertion in `..._roles_and_gaps`), host 7/7, pass-hook 1/1, under
   `MTL_DEBUG_LAYER=1`; plus `test:mac`, `test:metalview`, and the
   three smokes (`smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop`).
3. All 7 regression tasks and `mise run test` on the Metal host.
   No manifest is claimed by this node.

## Test node retry: editor-stage build-once fix (czrsq3re timeout)

Desktop evidence in `.raven/vim-status.czrsq3re/report.json` is green
on 9/10 stages (lean, vectors, quint, replay, debug, speed, deps,
native, mutations — all 15 mutants killed, restored hash-identical).
The sole failure is harness margin, not production: editor
`command_statuses [0, 124, 124, 0]`. Each `smoke:mac*` mise task
depends on `build:mac`, so the stage rebuilt `.raven/emaki` three
times (~137s wall each locally) under the old 180s per-command limit;
`smoke:mac`/`smoke:mac-vim` were killed during compilation before any
smoke binary started, while identical-binary `smoke:mac-hop` passed
in 153.94s. No smoke assertion failed.

### Change (harness only, no production/assertion weakening)

- `odin/vim_status/check.py`: new `editor_commands()` used by the
  editor stage — `mise run test:vim-route`, then exactly one
  `mise run build:mac`, then the three smoke wrappers. Each wrapper
  is byte-identical to its `mise.toml` task body (same
  `.raven/emaki` binary, `--smoke`/`--smoke-vim`/`--smoke-hop` args,
  inner python timeouts 25/35/35s); only the two redundant rebuilds
  are dropped. `MTL_DEBUG_LAYER=1` handling for the stage unchanged.
- `command_timeout` for editor: `build:mac` 600s, `test:vim-route`
  300s (97s in czrsq3re), smoke wrappers 120s outer kill guard (the
  inner 25s/35s deadlines still bound the smokes themselves).
  All other stages/timeouts unchanged; `MISSING` remains `{}`.
- `odin/vim_status/test_check.py` (`test_aggregate_deadline`): pins
  the editor command list shape (one build, no `smoke:mac*` mise
  tasks), each wrapper string against both `sys.executable` form and
  the literal text in `mise.toml`, and all new timeout values.

### Focused results this node (sandbox has no usable Metal device)

- `python3 -B odin/vim_status/test_check.py`: exit 0, 8 tests OK
  (`.raven/checks/test-check-editor-fix.log`). This also re-validates
  the full mutation table (15 mutants, fragments unique), pixel/host
  inventories, and diagnostics gate against current production.
- `python3 -B odin/vim_status/proofs/vectors.py --check`: exit 0
  (`.raven/checks/vectors-editor-fix.log`).
- `odin test odin/vim_status -vet -o:none` (seed 12345): exit 0,
  `Finished 23 tests` (`.raven/checks/vim-status-editor-fix.log`).
- Wrapper probe (existing `.raven/emaki`, `--smoke-hop` wrapper
  verbatim): exit 1 in 0.33s solely at `no Metal device available`
  (`.raven/checks/editor-wrapper-probe.log`) — proves wrapper
  syntax/binary path, explicitly not a smoke pass.

### Remaining for the verify node (exact)

1. Fresh full `check.py` publication on the Metal desktop over
   frozen inputs: expected delta from czrsq3re is only the editor
   stage (one build + three reused-binary smokes) going green; all
   other stages already passed there on this tree.
2. The three smokes must still print `smoke-vim status bar rendered:
   uploads=[1-9]` on the desktop run (enforced in `check.py`).
   No manifest is claimed by this node.
