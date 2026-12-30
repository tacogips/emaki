# Fault controls on request, and a test suite within its time budget

Slice `controls-emaki`, base `b7032032`. This changes checks, tasks, two Lean proof
scripts and `AGENTS.md`. Implementation also expresses diagram-watch padding as
`max(a, BLOCK_HEADER)`, matching the existing proof's padding rule, and reads font
axes from the font file (section 6). No Odin public interface changes.

A **fault control** breaks a copy of our own code, model, proof or replay program on
purpose and requires a check to notice. It tests the check, not the product. A
**refusal test** gives an unbroken program bad input (a damaged file, a tampered
trace, wrong arguments) and requires a refusal. It tests the product.

## 1. What is wrong today

Every ordinary run executes all fault controls, proves many Lean files twice and
compiles some packages again only to choose other tests.

| Fact | Evidence |
|---|---|
| No switch for controls exists | `scripts/check_modes.py` knows only `ODIN_CHECK_RELEASE` |
| Six mutants cost twelve full test builds, each with its own clean baseline | `odin/sprite_cache/check.py:479`, called at `:497` |
| Ten native, two replay and one model control, two whole clean suites, a leaky consumer | `odin/markup_cache/check.py:82`, `:753`, `:790` |
| Thirteen mutants, a broken model, two whole clean suites, a leaky consumer | `odin/typeset/check.py:719`, `:725`, `:742`, `:753`, `:770`, `:870` |
| Forty launches of Quint for forty traces, done for two models | `odin/typeset/check.py:638`, `:833` |
| 377 of 485 s of `verify:diagram-watch` are two proofs `verify:formal` also proves | `odin/diagram_watch/check.py:87`, `:89`; step logs of the run below |
| About 45 more places prove a file that `verify:formal` proves | section 6 |
| One package compiled again only for other test names or another trace folder | `odin/element_host/check.py:384`, `odin/document_view/check.py:306`, `test:rich-editor` |
| Two long steps run alone after everything else | `run` of `[tasks.test]`, `mise.toml:398` |
| Private worker counts | `tests/rust_free/mutations.py:77` (3), `tests/djot_rest/check.py:116` (3), `tests/emaki_rest_media/check.py:64` (3), `tests/rich_blocks/controls.py:124` (3), `tests/code_pane/check.py:17` (3), `tests/workspace_panes/check.py:52` (3), `tests/markup_styles/check.py:112` (4), `odin/widgets/tests/export_traces.py:62` (2) |
| Nothing in the repository notices a task that takes too long | only the external gate prints a list |

Tasks above 300 s in the last recorded run (`notes/ravendone-emaki/verify-4.log`, four
jobs, load up to 42, so the times are inflated): `verify:typeset` 1399, `test:sprite-cache`
668, `verify:diagram-watch` 486, `verify:markup-cache` 459, `verify:widgets` 402,
`verify:page-images` 372, `verify:scan-reader` 369, `verify:viewer-source` 326,
`verify:markup` 319. That run stopped `verify:formal`; it has no complete suite time.

`parity:rich-layout` (269 s there) needs no change: alone, its build takes 0.6 s and its
comparison 32 s. The brief's 310 s was load.

## 2. Journey

1. A developer runs `mise run verify:typeset`. All real tests, models and replays run. One
   line says: `verify:typeset: 13 fault controls left out; run them with
   ODIN_CHECK_CONTROLS=1 mise run verify:typeset`.
2. They change a line that a control replaces. The ordinary run fails at once, without
   compiling: `fault control skipped-reap: text occurs 0 times in odin/typeset/model.odin, expected 1`.
3. They adjust the control and run the printed command. Every fault must be detected.
4. Before a release, `mise run test:release` runs everything, controls included.
   `mise run test:controls` runs the suite with controls but without optimized builds.
5. `mise run test:timed` runs the suite on an idle machine and fails if a task without a
   written reason took more than five minutes.

## 3. Invariants

- **I1** `controls()` is true exactly when `ODIN_CHECK_CONTROLS` is `1` or `release()` is true.
  Any value other than unset, empty or `1` in either variable is an error with status 2.
- **I2** With controls off, no fault is built, run, simulated or proved.
- **I3** With controls off, every real test, proof, model, replay and refusal test that ran
  before still runs. Proofs may run in `verify:formal` instead (section 6).
- **I4** Every run checks every text a control replaces, with its exact count. A missing
  text, a missing file and an empty table are failures.
- **I5** A left-out control is never reported as passed.
- **I6** With controls on, every control that existed at the base still exists and must be detected.
- **I7** A check that started no real test fails, with controls on or off.
- **I8** Compilations and test programs started through `scripts/check_jobs.py` never hold
  more units than the machine has cores, over all tasks of the checkout.

## 4. Interfaces

Odin package boundaries and public APIs stay in place. The shared Python modules live in `scripts/`.

**`check_modes.py`** (extended)

```python
CONTROLS_ENV = "ODIN_CHECK_CONTROLS"
def controls() -> bool      # I1; always validates both variables
```

Move the validation of `release()` into `_flag(name)` and use it twice. `controls()` must
evaluate both flags before combining them, so a bad value cannot hide behind the other one.
Shell form: `check_modes.py controls` prints `1` or an empty line, status 0; status 2 for a
bad value. Handle it before the two-argument form and add it to the usage text.

**`fault_controls.py`** (new; standard library and `check_modes` only)

```python
class AnchorError(Exception): ...
def anchors(table, root=ROOT) -> int
def wanted(task, table, root=ROOT) -> bool
```

`table` is an iterable of `(name, file, text)` or `(name, file, text, count)`; `count`
defaults to 1. `file` is relative to `root` or absolute. `anchors` reads each file once,
collects **all** mismatches and raises one `AnchorError`, one line per mismatch in the form
of section 2. It also raises for an empty table, a duplicate name, an empty text and a count
below 1. It returns the number of entries.

`wanted` calls `anchors` first in every mode, then returns `check_modes.controls()`. When that
is false it prints the line of section 2, built from `CONTROLS_ENV`. It never catches an error.

**`formal_part.py`** (new)

```python
def proved(path) -> None
```

It stands where a check used to run `raven lean prove path`. It raises `ValueError` unless the
file exists, contains a `theorem`, is not below a `skip` entry of `raven.json`, and
`[tasks.test]` in `mise.toml` depends on `verify:formal`. Then it prints
`PATH: proved by verify:formal; alone: bin/raven lean prove PATH`.

**`check_jobs.py`** (extended)

```python
UNITS = os.cpu_count() or 1
def limited(units=1)        # context manager
def run_limited(argv, units=1, **options) -> CompletedProcess
```

`limited` holds `units` locks among the files `0` to `UNITS-1` in `<root>/limit/`, where
`<root>` is what `scripts/odin_paths.py` prints. Rules:

- Take `queue.lock` exclusively first and keep it until all units are held. Requests are then
  served one at a time, so two half-served requests cannot block each other.
- Try each unit with `LOCK_EX | LOCK_NB`; keep what was obtained, sleep 50 ms, repeat.
- Each call opens its own descriptors, so threads of one process compete correctly. The
  system frees the units when the process dies. Never delete the lock files.
- `units` outside 1..`UNITS` is a `ValueError`. A nested call in the same thread is a
  `RuntimeError`. Hold units around one child process only, never around a pool.
- Waiting does not count against the child's timeout.

A build with `-thread-count:1`, a test program and a Quint simulation take 1 unit. A raw build
without a thread limit takes `max(1, UNITS // 2)`. `test_binary` uses `run_limited(…, 1)` for
both of its children; its arguments and result stay as they are. `workers()` stays the size of
every pool; private counts go.

**`suite_times.py`** (new)

```
suite_times.py run [--jobs N]    run `mise run --jobs N test` in the foreground
suite_times.py log FILE          judge a saved log
```

- `LIMIT = 300`. `REASONS = {task: reason}`. An empty reason or a name that is no task fails.
- Parse `[TASK] Finished in …` with hours, minutes, seconds and milliseconds. Accept prefixes
  of nested runs and use the innermost task name. No such line at all is a failure.
- `run` passes output through as it arrives and saves it below the Raven output directory.
  Default for N is `max(2, 2 * cores // 5)`, which is 4 on this machine.
- Print start load, wall time, processor time of the children (`getrusage`), swap before and
  after (`sysctl -n vm.swapusage`), the ten slowest tasks, and each task above the limit with
  its reason or `NO REASON`.
- Status: the suite's own status if it failed, else 1 for a task without a reason, else 0.
  When `controls()` is true, print but do not fail: the limit is for the ordinary run.

It cannot be part of `test`, because a task cannot see the times of the run it belongs to.

## 5. Which checks change

Put the gate at the **call site** of the control stage, not inside the stage. Unit tests such
as `scripts/test_riela_codex.py:295` and `tests/catalog-view/test_gate.py:309` call the stage
directly and must keep working. The usual change is:

```python
if fault_controls.wanted("verify:typeset", CONTROL_TEXTS):
    stage_controls()
```

Keep each control's own `count(old) != 1` guard. Pass every replaced text in the table,
including those not in the tuple lists: leaky consumers, broken models, altered theorems, and
`#config`/`get_env` switches (use the text of the switch itself).

### 5.1 Only the control stage is gated

| File | Controls |
|---|---|
| `odin/document_host/check.py` | `MUTANTS` :579, `REPLAY_MUTANTS` :761, `PUB_MUTANTS`, `INT_MUTANTS` :795, both overlay mutants |
| `odin/document_view/check.py` | `MUTATIONS` :533. `FAULT_TESTS` :62 are allocation tests and stay |
| `odin/element_host/check.py` | `mutation_table` :699, `replay_mutation` :568. `FAULT_TESTS` :69 stay |
| `odin/font_catalog/catalog_check.py` | six mutants |
| `odin/list_nav/check.py` | `stage_mutants` :661 with `shrink_control` |
| `odin/page_catalog/check.py` | `stage_mutants` :881. `stage_staging` :862 is a clean run; see 5.2 |
| `odin/pdf_embed/check.py` | `mutations` :681. `REPLAY_CONTROLS` :69 are tampered replays and stay |
| `odin/terminal/emphasis/check.py` | `stage_controls` :644 with the Lean mutant and its restored proof |
| `odin/text_cache/check.py`, `odin/sprite_cache/check.py` | `negative_controls`. `tamper` stays |
| `odin/typeset/check.py` | :719 replay, :725 model, grammar mutants, `stage_controls` :870. Altered traces :681 to :717 stay |
| `odin/markup/check.py`, `odin/markup_cache/check.py` | false theorem, broken Quint rule, leaky consumer, replay and native mutants, the planted race of the thread check. Tampered oracle lines and traces stay; the clean thread check stays |
| `odin/page_images/check.py` | `control_quint_mutant` :618, `control_replay_audit` :643. The three input controls :544, :582, :601 stay |
| `odin/diagram_watch/check.py` | the five `replay-negative-*` steps. They alter what the replay program observes |
| `odin/media_playback/check.py`, `audio_tail/controls.py`, `reader_guard/controls.py` | program mutants |
| `odin/pdf_bridge/controls.py`, `odin/space/controls.py`, `odin/space_editor/controls.py`, `odin/space_paint/controls.py` | program mutants |
| `odin/video_pass/ownership_mutations.py`, `native_mutations.py`, `odin/editable_lasso/replay/mutate.py` | everything; the script gates itself, `mise.toml` keeps calling it |
| `odin/video_source/verify_mutations.py`, `verify_lifecycle.py` :178, `region/check.py`, `region/commands/audit.py` :267, `region/mutations/run.py` | program and model mutants. The altered traces stay |
| `odin/editor_video/verify_proofs.py` | the altered publication theorem |
| `tests/` `code_editor`, `code_ime`, `djot_constructs`, `djot_rest`, `emaki_rest_media`, `emaki_rest_panes`, `ffmpeg_fallback`, `ffmpeg_source`, `file_editor`, `file_window`, `last_markup`, `markup_rest`, `pdf_hit_outline`, `reading_media`, `reading_session`, `scan_reader`, `silent_editor`, `source_editor`, `stream_history`, `typeset_full` (`check.py` and `latex_check.py`), `viewer_source`, `drawing-layout`, `catalog-view`, `document_pdf/replay`, `workspace_host/video` | the mutant tables and stages |
| `tests/document_blocks/controls.py`, `tests/rich_blocks/controls.py`, `tests/rich_editor/canvas_mutations.py`, `tests/rich_layout_integration/controls.py`, `tests/workspace_panes/check.py`, `tests/workspace_silent_guard.py` | the mutants; the real suites run in the caller |
| `tests/gekko_geometry`, `gekko_text_input`, `gekko_image_codec` | compiled mutants. Planted text that only the boundary scan reads stays |
| `tests/rust_free/mutations.py` | `changed_svg`. Damaged recordings and the planted call stay |

`mise.toml`, `verify:viewer-blocks`: assign `controls=$(python3 -B scripts/check_modes.py controls)`
on its own line under `set -eu`, then `if [ -n "$controls" ]` around the `mutate.py` loop. Add the
form `mutate.py guard` that calls `wanted` for its table; call it in every run.

### 5.2 Real tests that live inside controls

Gating the whole function here would delete a real test.

| File | What must still run |
|---|---|
| `tests/emaki_viewer/controls.py`, `tests/emaki_reading/controls.py` | the model and all baseline suites; gate only the second submit loop |
| `tests/markup_styles/check.py` | the `suite` jobs; gate the `mutations` job |
| `tests/stream_pane/check.py` with `controls.py` | the native scenarios |
| `odin/workspace_host/decision_controls.py` | the `baseline` build with its three tests, and the matcher self-test at the start of `check` |
| `tests/code_pane/check.py` | nothing extra **only if** the task's own suite already runs every test named in `MUTATIONS`; confirm it, else keep `baseline` |
| `odin/page_catalog/check.py` | `stage_staging`, unless its rows and replays equal the checkout run; it proves the package builds outside the checkout |
| `odin/markup_cache/check.py`, `odin/typeset/check.py` | nothing extra: `control-original-1` and `-2` repeat `stage_tests` on a byte-identical copy |
| `odin/vim_status/mutation_check.py`, `odin/widgets/tests/witness/check.py` | the clean run counts as part of the control; confirm the same test runs in another stage |

For each row write in the implementation report which command runs the real test now.

### 5.3 Checks that demand evidence of a control stage

`odin/widgets/check.py` (:29, :360), `odin/vim_status/check.py` (:25, :379, :466),
`odin/video_source/check.py` (:32, :180), `odin/video_source/region/check.py` (:34, :868) and
`odin/markup_cache/check.py` (:885) fail when the stage or its marker is missing. With controls
off, take the stage out of the **required** set and record it as `left out`. Do not record it as
passed (I5). Their unit tests assert the full stage list: run those with
`ODIN_CHECK_CONTROLS=1` in the patched environment, and add one case with it off.

Two more kinds of reader were missed in the first version of this design:

- **Evidence verifiers.** `.riela/workflows/` `document-host`, `document-view`, `element-host`, `vim-status`,
  `catalog-replay` and `video-region` read a manifest. With controls off they accept exactly
  `skipped == ["mutations"]` and a stage list without it. The driver must write that, in its failure
  manifest too: `document_host` and `document_view` did not.
- **Callers and unit tests of a control driver.** `odin/document_pdf/check.py` demands the lines of
  `tests/document_pdf/replay/check.py`. `tests/code_pane/test_check.py`, `odin/vim_status/test_check.py` and
  `odin/document_host/test_gate.py` run a control driver with stubbed processes. The unit tests start no
  compiler, so they stay in every run and switch the controls on for themselves.

The controls of `space*` and `reader_guard` are started by `.riela/workflows/*/verify.py`; read that
file first and make it accept the left-out line where it demands a marker.

### 5.4 Refusal tests, unchanged in every run

`odin/bento_view/check.py`, `odin/machine/check.py`, `odin/pdf_source/replay/controls.py`,
`odin/widgets/tests/replay_controls.py`, `odin/workspace_host/{wake,navigation}_replay/controls.py`,
`tests/pdf_cache_oracle/mutations.py`, `tests/pdf_viewport_oracle/reader_mutations.py`,
`tests/rich_layout_oracle/paint_mutations.py`, `tests/quint/replay_control.py`,
`tests/codec_oracle/window_tamper.py`, `tests/recorded.py --reject`, the altered traces in
`verify:format`, `verify:gesture`, `verify:strip-layout`, `verify:strip-controller`,
`verify:protocol`, `verify:diagram-camera`, `replay:hop`, `verify:mac-hop`, and every allocation-failure sweep.

If a control does not fit either list, ask: is the **program** altered or its **input**? The program: gate it.

## 6. Work removed from every run

**Lean proofs run once.** The recorded part list of `raven verify`
(`notes/raven-reuse-inputs/base-emaki.txt`, 131 proofs) contains the files below. Replace
the `raven lean prove` call by `formal_part.proved(path)`:

- `odin/`: `sprite_cache/check.py:438`, `element_host/check.py:253`, `font_catalog/catalog_check.py:143`,
  `diagram_watch/check.py:87` and `:89`, `list_nav/check.py:489`, `media_playback/check.py:468`,
  `composer/check.py:41`, `document_host/check.py:354`, `terminal/emphasis/check.py:401`,
  `markup/check.py` and `markup_cache/check.py` (the proof of the package only), `machine/check.py:90`,
  `bento_view/check.py:155`, `page_catalog/check.py:668`, `page_images/check.py:274`,
  `document_view/check.py:215`, `text_cache/check.py:366`, `typeset/check.py` (`stage_lean`),
  `document_pdf/check.py:327`, `video_source/check.py:165`, `video_source/region/check.py:262`,
  `vim_status/check.py:351`, `editor_video/verify_proofs.py` (unaltered files).
- `tests/`: `silent_editor/check.py:125`, `file_editor/check.py:214`, `file_window/check.py:140`,
  `ffmpeg_source/check.py:281`, `reading_session/check.py:212`, `reading_media/check.py:253`,
  `workspace_host/video/check.py:108`, `scan_reader/check.py:289`, `catalog-view/check.py:481` and `:2035`.
- `mise.toml`: the four proofs of `test:video-pass`, and those of `test:document`, `test:stream`,
  `verify:editable-lasso`, `prove:mac-offsets`. In shell use `python3 -B scripts/formal_part.py PATH`.

Keep every theorem-name check, axiom report, vector generation and comparison around these calls.
If a later step imports the compiled module that `prove` left behind, replace the call by
`raven lean olean PATH` plus `proved(PATH)`. Files not in the recorded list, staged or altered copies and
generated files (`$d/StripReturn.lean`, `drawing-layout`'s `Adapter.lean`, `reading_session/check.py:227`)
keep their proof. `odin/pdf_embed/check.py:381` (`Embed.lean`) is in the list: change it.
`tests/viewer_source/check.py:203` (`ViewerSource.lean`) is in the list: change it. `verify:lean` keeps proving `Machine.lean`: it tests that command.

**Models stay where they are.** `raven verify` simulates 1,000 samples of 60 steps by default. Several
tasks use more samples, other seeds or other invariants. Moving them without loss needs entries in
`raven.json`, which this slice must not change. See section 12.

**Faster proofs, statements unchanged.** Measured with `lean FILE`, processor time:

| Theorem | Cause | Before | After |
|---|---|---:|---:|
| `drawing_window/Window.lean`: `read_only_baseline`, `dirty_close_needs_discard` | `omega` splits the whole invariant | file 30 to 31 s | file 9.4 s |
| `diagram_watch/Watch.lean`: `align_bit_trick` | one `decide` over a quantifier of 4,097 cases | file 17.0 s | file 5.4 s |

All three were tried in complete copies of their files, which compile without a message. The two
values of a row were measured at different machine loads; repeat them on the same state for the report.
`diagram_window/Window.lean` stays: the same change saved only 11.2 to 10.3 s.

`read_only_baseline` in `drawing_window`: replace the two lines `have hi := inv_reach h` and
`unfold Inv at hi` by

```lean
  have hi : s.saving = 1 → s.editable = 1 := by
    obtain ⟨_, _, _, _, _, _, _, _, _, _, hv, _⟩ := inv_reach h
    exact hv
```

`dirty_close_needs_discard`: replace its whole proof by

```lean
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, hd⟩ := inv_reach h
  exact hd hp he hc
```

`align_bit_trick`: put this before it, remove its `set_option … in`, and keep its statement:

```lean
def alignRow (a : Nat) : Bool :=
  (a != 0 && (a &&& (a - 1)) == 0) == alignOk a
def alignRows : Nat → Bool
  | 0 => true
  | n + 1 => alignRow n && alignRows n
theorem alignRows_all : ∀ n, alignRows n = true → ∀ a, a < n → alignRow a = true := by
  intro n
  induction n with
  | zero => intro _ a h; omega
  | succ n ih =>
    intro h a ha
    simp only [alignRows, Bool.and_eq_true] at h
    by_cases e : a = n
    · rw [e]; exact h.1
    · exact ih h.2 a (by omega)
set_option maxRecDepth 16384 in
theorem alignRows_ok : alignRows 4097 = true := by decide +kernel
-- proof of align_bit_trick:
  intro a
  have h := alignRows_all 4097 alignRows_ok a.val a.isLt
  simp only [alignRow, beq_iff_eq] at h
  rw [← h]; simp
```

**Compile once.**

- `test:rich-editor`: `odin/rich_editor` is built twice per mode, for `EMAKI_COMPLETION_DIR` and for
  `EMAKI_CANVAS_DIR`. Generate both sets of traces first, build once with both defines, run the whole
  suite once. The log must show `canvas_authority_replay` and the completion replay.
- `element_host/check.py:384`, `document_view/check.py:306`: reuse the suite program of that mode and
  select the fault sweeps with `-tests:`. Compare all other flags first; if one differs, leave the build.
- `odin/lasso/replay` is built and tested with equal flags in `test:lasso` and `verify:emcore-parity`:
  use `bin/raven builds odin build|test … -- …` in both. This was tried on `odin/list_nav`: the second
  call reused the program, and an unknown test name failed with status 1.
- `odin/sprite_cache/check.py`: with controls on, build one clean copy and use it as baseline for all six.

**Other.** `odin/typeset/check.py:638` and `:833`: one Quint run with `--max-samples=40 --n-traces=40`
and the same step count instead of forty launches. The checks for 40 traces, 30 different shapes and
full coverage stay. If one of them then fails, restore the forty launches and report it.

**Font axes.** `test:rich-layout-native` took 915 s in the complete run. One test,
`edited_chains_match_whole_layout`, took 545 s of it alone, and about nine tenths of that was
`CTFontCopyVariationAxes`: 1.5 ms for every family member at every whole build, in the product as well.
`rich_layout` now reads the limits from the font's `fvar` table when all of them are whole numbers, and asks
CoreText otherwise. Over 737 installed fonts both sources agree on every accepted table; CoreText rounds
fractional limits (Skia), so those keep the old path. The final parser also checks the
instance-record extent. Weight matching consumes the same validated axis set as
face identity and releases its own CFNumber key. A malformed sibling axis can
therefore disqualify a weight axis, matching face identity's existing validation.
The native task passed 158 layout tests and 40 integration tests in 12.69 s wall
time, compared with the earlier 915 s run under load. The differential test still
made all 2,394 comparisons. Two added tests cover malformed tables and compare the
accepted tables with CoreText for installed fonts at four sizes.

**Fixed sleeps: nothing to change.** The Odin and Python sleeps found are polls of 0.5 to 50 ms, or
children that must be ended by a timeout. None is a wait of a fixed length worth removing.

## 7. Order and concurrency

| Step after the dependencies of `test` | Decision |
|---|---|
| `mise run verify:space` | into `depends`. Private directories, no window, nothing orders it |
| `mise run verify:reader-guard` | into `depends`, same reason. Drop its own `scripts/test_verify_space.py`: `verify:space` runs the same file |
| `python -B tests/test_catalog_timeout.py` | stays last and alone. It gives a Python child 0.5 s to start and print (`:47`); a busy machine makes that fail. It takes 7.5 s |

`[tasks.test]` keeps every present dependency and `run = ["python -B tests/test_catalog_timeout.py"]`,
with this reason as a comment. No other task of `test` was found to need the screen or a quiet
machine; those that do are already in `UNREACHED`.

## 8. Tasks and rules

Exact content of the task the gate names (it exists; it gains the second command):

```toml
[tasks."verify:check-modes"]
description = "Reject private optimization modes, controls that ignore ODIN_CHECK_CONTROLS, and defects of the shared job limit and time budget"
run = [
  "python -B tests/check_modes/check.py",
  "python -B tests/check_modes/test_controls.py",
]
```

New tasks:

```toml
[tasks."test:controls"]
description = "Run the suite with every fault control"
run = "ODIN_CHECK_CONTROLS=1 mise run test"

[tasks."test:timed"]
description = "Run the suite on an idle machine and fail on a task above five minutes without a reason"
run = "python3 -B scripts/suite_times.py run"
```

`test:release` keeps its exact text and includes the controls through I1. Add `test:controls` and
`test:timed` to the "runs `test` itself" group in `tests/suite_tasks/check.py`.

New static rules in `tests/check_modes/check.py` (478 lines; put the code in the new module
`tests/check_modes/controls_rule.py` and call it from `main`):

- The text `ODIN_CHECK_CONTROLS` occurs outside `scripts/check_modes.py` only in the exact `run` line of
  `test:controls`. Tests build the name from `check_modes.CONTROLS_ENV`.
- `CONTROL_FILES = {file: task}` lists every file of 5.1 and 5.2. Each must exist, name an existing
  task, and contain a call of `fault_controls.wanted` found by `ast`, not by text.
- `INPUT_FILES = {file: reason}` lists 5.4.
- A Python file below `odin/`, `tests/` or `scripts/` that assigns a module name matching
  `MUTANT|MUTATION|CONTROLS|FAULTS|PLANTED|NEGATIVES`, or compares `.count(x)` with a number and also
  calls `.replace(`, must be in one of the two lists. A listed file that no longer matches fails.

`AGENTS.md`: in "Time budget", replace the item on injected faults by:

> Injected faults prove that a check can fail. An ordinary run leaves them out and says so. Run the
> task with `ODIN_CHECK_CONTROLS=1` when you changed that check, its model or a line that its controls
> replace. Run `mise run test:controls` (or `test:release`, which includes it) before a release. Never
> delete a control. Gate them with `scripts/fault_controls.py`. Tests that refuse bad input always run.

Add one line: `mise run test:timed` checks the budget on an idle machine.

## 9. Ownership and failure paths

- A control works on a copy below its private run directory and removes only that. It never writes to
  the checkout. This does not change.
- `AnchorError` ends the check before any build with a list of all stale controls.
- A bad value of either variable ends every check with status 2, before work starts.
- A killed check frees its units because the system closes its descriptors. Python children do not
  inherit them. A child that outlives its parent is not counted; this is accepted.
- `suite_times.py run` forwards an interrupt to its child, waits for it, and still reports the log path.

## 10. What needs Lean or Quint

Nothing new. The switch has no state. The job limit is a lock in the kernel plus one queue file; its
only property, I8, is tested directly with real processes. The changed proofs keep their statements,
so Lean itself checks them.

## 11. Acceptance

Expected values come from the rules above, not from running the new code.

| # | Test in `tests/check_modes/test_controls.py` | Expected |
|---|---|---|
| T1 | all 9 pairs of unset, empty, `1` for the two variables | true in the 5 pairs that contain a `1`, false in 4 |
| T2 | `0`, `true`, ` 1`, `2` in either variable, the other unset or `1`; function and shell form | status 2, the variable is named, stdout empty |
| T3 | shell form | `1` or empty, status 0 |
| T4 | a file with `ab ab b`: text `ab`, counts 1, 2, 3 | error "occurs 2 times", passes, error |
| T5 | two stale entries, a missing file, an empty table, a duplicate name | one error naming both; errors |
| T6 | `wanted` off and on; stale text with controls off | False with one line holding task, number and command; True without it; error |
| T7 | `proved` for a real proof, a missing file, a file without theorem, a skipped path, a `test` without `verify:formal` | passes, then four errors |
| T8 | limit with 4 units in a temporary directory: 6 processes that each hold 2 units for 0.1 s and log start and end | never more than 2 at once, all 6 finish |
| T9 | a process holding all units is killed; a second one waits | the second one obtains them within 2 s |
| T10 | nested `limited`; 0 units; `UNITS + 1` | `RuntimeError`, `ValueError`, `ValueError` |
| T11 | log lines `1h 2m 3.5s`, `5m 0.0s`, `5m 0.1s`, `850ms`, `[test] [a:b] Finished in 6m 1s` | 3723.5; 300 allowed; 300.1 above; 0.85; task `a:b`, 361 |
| T12 | slow task without a reason, with one, with controls on; stale reason; log without lines | 1, 0, 0, 1, 1 |
| T13 | planted sources: control file without `wanted`; `wanted` only in a comment; unlisted file with `MUTANTS`; the variable in another task | one finding each; the restored copy has none |

**Fault controls of this slice.** Each alters a copy and must make the named test fail. They compile
nothing and take under a second, but they are controls: run them through `wanted("verify:check-modes", …)`.

| # | Change | Detected by |
|---|---|---|
| M1 | `controls()` ignores `release()` | T1 |
| M2 | `controls()` returns before validating the second variable | T2 |
| M3 | the anchor comparison accepts more than the expected count | T4 |
| M4 | `wanted` skips `anchors` when controls are off | T6 |
| M5 | a unit lock is taken shared instead of exclusive | T8 |
| M6 | the parser ignores minutes | T11 |

The existing controls of `check.py` compile nothing. Gate them too, so the rule has no exception.

**Proof on three tasks of different kinds**, run one at a time on the same machine state, each with
controls off and on; report wall time, processor time and the detected faults:

1. `test:sprite-cache`: altered native code, 6 faults.
2. `verify:page-images`: an altered Quint model and an altered replay program.
3. `verify:terminal-emphasis`: 5 altered packages and an altered Lean proof.

For each, also change one replaced text in a scratch copy and show that the ordinary run fails before
compiling. Report `verify:diagram-watch` and both Lean files before and after.

## 12. Implementation steps

Do not run `raven verify`, `verify:formal`, `test` or a task that depends on them before the gate. Do
not touch `vendor/`, `raven.json` or the Raven tasks. Run one task at a time and keep each log in the notes directory.

1. Save the control inventory of the base: file, table and number of entries. It is the reference for I6.
2. Extend `check_modes.py`. Write `fault_controls.py` and T1 to T6. Run `test_controls.py`.
3. Write `formal_part.py` with T7.
4. Extend `check_jobs.py` with T8 to T10. Convert `test_binary` and the private worker counts of section 1.
   Put every compile, test program and Quint call in those pools through `run_limited`. Run `tests/check_jobs/test_pool.py`.
5. Gate the files of 5.1 in the order of the table. After each file run its unit test if there is one,
   and `python -B -c` an import plus `anchors(table)`. Do not run each whole task.
6. Do the files of 5.2 and 5.3 one by one. Read each file completely first.
7. Write `controls_rule.py`, its two lists and T13. The rule must report a file you forgot, so write the
   lists from its findings and compare them with step 1.
8. Change the proofs in the two Lean files. Compile each with `lean FILE`; compare the `theorem` lines
   with the base: only the new lemmas may differ.
9. Replace the repeated proofs of section 6. Check each path against the recorded list.
10. Do the compile-once changes and the Quint change in `typeset`.
11. Change `mise.toml`, `tests/suite_tasks/check.py` and `AGENTS.md`.
12. Write `suite_times.py` with T11 and T12. Test `log` on `notes/ravendone-emaki/verify-4.log`: it must
    name the nine tasks of section 1. Start with `REASONS = {"verify:formal": "a first run proves and
    checks everything; a repeated run reuses its results"}` and add no other reason without a measurement.
13. Run the type check of the role rules, `verify:check-modes`, `verify:suite-tasks`, the shared safety
    check, then the three tasks of section 11 and `verify:diagram-watch`, `test:rich-editor`,
    `verify:emaki-viewer`, `verify:emaki-reading`, `verify:widgets`, one after another.
14. Compare the control inventory with step 1: same names, same number.
15. In the report list every changed file, the real test behind each row of 5.2, all times, and what did not run.

Steps 1 to 7 and 11 are the core. If time runs out, finish them for **all** files, because the rule of
step 7 fails for a partial change. Drop step 10 first and report it.

**Files.** New: `scripts/fault_controls.py`, `scripts/formal_part.py`, `scripts/suite_times.py`,
`tests/check_modes/controls_rule.py`, `tests/check_modes/test_controls.py`. Changed: `scripts/check_modes.py`,
`scripts/check_jobs.py`, `tests/check_modes/check.py`, `tests/suite_tasks/check.py`, `mise.toml`,
`AGENTS.md`, the two Lean files, the files of sections 5 and 6 with their unit tests. No tracked file is deleted.

## 13. Left open on purpose

- **The 30 and 10 minute totals are not shown yet.** They need one complete run on an idle machine, with
  Raven repaired and its reuse in place: `mise run test:timed`, twice. No estimate is given here.
- **Models that run both in a task and in `raven verify`.** Next step, once `raven.json` may change: give
  each model there the largest sample count, seeds and invariants its task uses, then drop the task's run.
- Raven's axiom audit costs about 4.4 s of processor time per proof (`notes/raven-later.md`). That is Raven's work.
- The time budget on a busy machine: wall times then prove nothing. `test:timed` prints the load and leaves the judgement to the reader.
- Not read line by line for this design: `media_playback`, `pdf_bridge`, `space*`, `vim_status`,
  `scan_reader`, `catalog-view`, `drawing-layout`, `reading_*`, `file_*`, `video_source/region`. Their entries
  come from the inventory of tables and function names. Step 6's rule "read the file completely first" applies to them too.

## Implementation evidence

The three paired checks completed successfully with the ordinary and enabled
settings. The elapsed measurements came from one checkout and do not establish
the idle-machine suite budget.

| Task | Ordinary wall time | Enabled wall time | Faults detected when enabled |
|---|---:|---:|---:|
| `test:sprite-cache` | 79.01 s | 81.36 s | 6 |
| `verify:page-images` | 21.72 s | 36.57 s | 4 |
| `verify:terminal-emphasis` | 15.07 s | 39.00 s | 6 |

The ordinary page-images run also refused the altered oracle and ITF inputs.
Scratch copies with stale anchors for all three tasks failed validation before
any compiler invocation. The existing theorem statements in both changed Lean
files were compared with the base and the changed files passed standalone Lean
checks. The combined rich-editor build replayed 101 completion traces and 105
canvas traces. The ordinary typeset check passed with one sampling invocation
per model, 40 traces each, and the original coverage checks.

Raven's aggregate verification and the repository-wide cold and unchanged
timings remain open for the independent gate. The timing report records the
1,266 s cold formal run after the Raven update, when every stored result was new.

## 14. Gekko gaps

None: this slice needs no drawing or system primitive.

**Duplicated between the projects.** Emaki, Bukko and Gekko each hold their own `check_modes.py`, and
now their own control switch. Bukko's `tests/test_binary.py` and this `check_jobs.py` solve the same two problems, one
compiled program per package and a limit on jobs. `raven builds odin` already offers both (`--slots`).
Once Raven is stable, move the limit and the program reuse there and delete the private versions. Keep
`controls()` identical in the three projects until then: same variable, same values, same errors.
