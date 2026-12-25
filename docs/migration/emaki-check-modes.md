# Check modes: `-o:none` by default, `-o:speed` in the release check

Base `c57d9cb3`. User decision of 2026-12-25: optimized builds are for the release check only.
No product code changes and no new low-level code.

Words used here:

- *Default run*: `ODIN_CHECK_RELEASE` is unset or empty.
- *Release run*: `ODIN_CHECK_RELEASE=1`. Any other value is an error.
- *Optimized*: `-o:speed`, `-o:size` or `-o:aggressive`.

## Current gap

Each check decides its own modes, and almost all of them compile twice. `git grep ODIN_CHECK_RELEASE`
finds nothing. A prototype of the static scan below found 204 places in 98 Python and shell files,
plus the inline commands of 52 tasks in `mise.toml`. The forms are:

| Form | Example |
|---|---|
| Python loop | `odin/composer/check.py:77`, `tests/justify_oracle/check.py:6` |
| Module constant | `odin/page_images/check.py:39`, `odin/markup/check.py:37`, `odin/page_catalog/check.py:55` |
| Required stage "speed" | `odin/widgets/check.py:25`, `tests/reading_session/check.py:42`, `tests/reading_media/check.py:42` |
| Fixed count of two builds | `odin/video_source/region/check.py:316,533,606,680,730` |
| Comparison between modes | `odin/text_cache/check.py:124`, `odin/page_catalog/check.py:636,777`, `odin/terminal/emphasis/check.py:347`, `tests/core_oracle/check.sh:31` |
| Built once, only optimized | `odin/widgets/check.py:208`, `odin/bento_view/check.py:147`, `tests/drawing-layout/check.py:683` |
| Shell loop in a task | `mise.toml:177,218,1216,1716,2325` |
| Second command line in a task | `mise.toml:382,787,834,969,1753` |
| Reached through another script | `mise run test` → `verify:space`, `verify:reader-guard` → `.riela/workflows/{space-core:65,space-editor:67,space-paint:74,reader-interrupt:69}/verify.py` |

## User journey

1. `mise run test`, or any single check, compiles nothing optimized.
2. Before a release: `mise run test:release`, or `ODIN_CHECK_RELEASE=1 mise run verify:widgets` for one check.
   It runs what the same task runs today.
3. `ODIN_CHECK_RELEASE=true mise run verify:list-nav` stops with an error that names the variable.
4. Someone adds a check with `-o:speed`. `mise run verify:check-modes` fails with `file:line` and the helper to use.

## Invariants

1. Only `scripts/check_modes.py` reads the variable.
2. The default run of a check outside the exceptions table has no optimized compile. The release run has the same
   compiles as today, in the same order. The only difference is the output path of three smoke binaries.
3. Seeds, replays, sanitizer flags, mutation controls and assertions are the same in both runs. Exceptions are
   assertions that compare two modes or read timings.
4. Printed text, stage lists, counts and manifests name the modes that ran.
5. A stage that is absent in the default run is never recorded as passed. In the release run, a missing speed stage is
   still a failure.
6. No check passes with an empty mode list.
7. Product builds started by users keep their mode and output path.

There is no state machine or arithmetic here, so no Lean or Quint work. Existing proofs and models stay as they are.

## Helper: `scripts/check_modes.py`

One file is both the Python module and the shell form. No Odin package boundary changes. The code below was run in a
scratch directory with the variable unset, empty, `1`, `0` and `true`, and gave the results in the table after it.

```python
"""Decide the Odin optimization modes of checks. ODIN_CHECK_RELEASE=1 selects the release check."""
import os
import shlex
import sys

ENV = "ODIN_CHECK_RELEASE"


def release():
    """True in the release check. Unset or empty is the default; other values are an error."""
    value = os.environ.get(ENV, "")
    if value not in ("", "1"):
        print(f'{ENV} must be "1", empty or unset, not {value!r}', file=sys.stderr)
        raise SystemExit(2)
    return value == "1"


def select(checked, speed):
    """The unoptimized entry, followed by the optimized one in the release check."""
    return (checked, speed) if release() else (checked,)


def modes():
    return select("none", "speed")


def product():
    """Mode of a binary a check builds once: -o:none, or today's -o:speed in the release check."""
    return modes()[-1]


def main(argv):
    if argv[:1] == ["--release-only"] and len(argv) > 1:
        if release():
            os.execvp(argv[1], argv[1:])
        print("release check only, not run:", shlex.join(argv[1:]), flush=True)
    elif argv == ["--product"]:
        print(product())
    elif not argv:
        print(*modes())
    elif len(argv) == 2 and "--release-only" not in argv:
        print(*select(*argv))
    else:
        print("usage: check_modes.py [--product | CHECKED SPEED | --release-only COMMAND...]", file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
```

| Shell form | Default | Release |
|---|---|---|
| `python3 -B scripts/check_modes.py` | `none` | `none speed` |
| `… check_modes.py -debug -o:speed` | `-debug` | `-debug -o:speed` |
| `… check_modes.py --product` | `none` | `speed` |
| `… check_modes.py --release-only CMD…` | prints the skipped command, exit 0 | becomes `CMD`, with its status |
| any form, other value | exit 2 | exit 2 |

**Assign first, then loop:**

```sh
modes=$(python3 -B scripts/check_modes.py)
for mode in $modes; do
```

`for mode in $(python3 …)` hides a helper failure even under `set -e`. In the scratch test with the value `0` it ran no
iteration and exited 0. The static check rejects that form. For the same reason, write
`mode=$(… --product)` on its own line and not inside an `odin` command.

`--release-only` is allowed only in a task that also has the unoptimized command, never as the whole task.

**Python import.** Use `sys.path.append(str(ROOT / "scripts"))` and `import check_modes`. Append, so that local module
names win. Skip the append where `scripts` is already on the path. The variable reaches child processes: no check
replaces the environment with a fixed list.

## Tasks

S means the task is reached by `mise run test`. "debug" is `-debug`, which also means `-o:none`.
"plain" is a command without `-o:`; see "Left open".

### Ordinary checks: one mode by default, two in release

| Tasks | Default | Release |
|---|---|---|
| S, scripts: `verify:composer` `verify:machine` `verify:markup-cache` `verify:typeset` `verify:page-images` `verify:gekko-image-codec` `verify:page-catalog` `verify:element-host` `verify:document-view` `verify:file-editor` `verify:list-nav` `verify:markup` `verify:gekko-geometry` `verify:gekko-text-input` `verify:text-cache` `verify:font-catalog` `test:rich-layout-native` `verify:djot-constructs` `verify:markup-styles` `verify:workspace-video` `verify:reading-session` `verify:reading-media` `verify:pdf-embed` `verify:document-pdf` `verify:viewer-source` `verify:scan-reader` `verify:file-window` `test:core-oracle` | none or debug | the same, then speed |
| S, oracles: `parity:` `stream` `vim` `diff` `rich` `drawing` `rich-codec` `justify` `drawing-input` `typography` `rich-commands` `charts` `pdf-viewport` `pdf-cache` `rich-layout` `rich-editor` `strip` `gesture` `strip-layout` `chart-palette` `hop` `lasso` `format` | none | none, speed |
| S, shell loops: `test:lasso` `test:format-native` `test:strip` `test:gesture` `test:strip-layout` `test:strip-controller-host` `test:sprite-cache` `test:strip-window` `test:chart-interaction` `test:terminal-core` `test:chart-painter` `test:terminal-native` `verify:hop` `verify:bento-grid` `verify:editable-lasso` `verify:editable-layout` `verify:code-ime` `verify:code-editor` `verify:stream-pane` `test:workspace-host` | none | none, speed |
| S, shell loops with debug: `test:video-pass` `test:inline-video` `test:rich-editor` `verify:viewer-blocks` `verify:emcore-parity` | debug | debug, speed |
| S, two command lines: `test:document-host-contracts` `test:drawing` `test:rich-codec` `test:drawing-view` | debug | debug, speed |
| S, two command lines: `test:justify` `test:drawing-input` `test:drawing-roundtrip` `test:typography` `test:drawing-window` `test:rich-commands` `test:charts` `test:pdf-viewport` `test:pdf-cache` `test:pdf-source` `test:pdf-reader` `test:rich-paint` `test:protocol` | first line unchanged, debug or plain | first line, then speed |
| S, through `.riela/workflows/*/verify.py`: `verify:space` `verify:reader-guard` | none | none, speed |
| Not S: `verify:media-playback` `verify:sprite-cache` `parity:diagram-edit` `parity:diagram-jsonl` `parity:diagram-command` | none | none, speed |

`verify:markup-styles` runs speed first today, and keeps that order in release (`reversed`).

### Checks with something more

| Task | Default | Release |
|---|---|---|
| S `verify:widgets` | debug stage; replay runner and benchmark in none | debug and speed stages; runner and benchmark in speed |
| S `verify:video-source` | debug stages, region included; no speed or benchmark stage | as today |
| S `verify:drawing-layout` | debug; driver and mutants in none | debug, speed; driver and mutants in speed |
| S `verify:terminal-emphasis`, `verify:bento-view` | none; app or example in none | none, speed; app or example in speed |
| `verify:ffmpeg-source` | none; child fixture in none | none, speed; child in speed |
| `parity:diagram-svg` | none; numbers helper in none | none, speed; helper in speed |
| `parity:drawing-metal`, `verify:paint-pixels` | none | speed |
| `smoke:mac` `smoke:mac-vim` `smoke:mac-hop` `smoke:strip-window` `smoke:drawing-window` | none, from new `build:*-check` tasks | speed |
| `smoke:chart-metal` `smoke:terminal-native` `smoke:bento-view` | none | speed |

### New tasks

| Task | Default | Release |
|---|---|---|
| `test:release` | sets the variable and runs `mise run test` | the same |
| S `verify:check-modes` | compiles nothing | compiles nothing |
| `build:mac-check`, `build:strip-window-check`, S `build:drawing-window-check` | none | speed |

### Exceptions: optimized in both runs

| Task | Reason |
|---|---|
| `build:mac`, `build:strip-window`, `build:drawing-window` | Products that users start. No check depends on them after this slice. |
| `bench:sprites`, `bench:diagram-interleave`, `bench:drawing-metal` | A person starts them to measure optimized code. Not in the suite. |
| Timing commands of `bench/rich_paint/run_ab.py` (all except `pixels`) | The same. No task runs them. |

All other tasks have no optimized build and do not change. `scripts/odin-build.py`, `build:cli`, the Homebrew release
skill and `.github/workflows/verify.yml` do not change either. CI runs `mise run test`, so it becomes a default run.

### Benchmarks inside checks

- `verify:widgets` keeps its benchmark in the default run, in `-o:none`. `valid_benchmark` has no time limit, and it
  holds the only assertions for warm calls, bytes, encoders and submits (`odin/widgets/check.py:135`).
- `odin/sprite_cache/check.py:486-487` stays in both runs with `product()`, because it also asserts counters.
- The video-source benchmark (`odin/video_source/check.py:255`) and the region benchmark move to the release run. Their
  subject is timing of the optimized decoder path, and today they run only in speed.

## Exact `mise.toml` additions

```toml
[tasks."verify:check-modes"]
description = "Reject checks that compile optimized code outside the release check"
run = "python3 -B tests/check_modes/check.py"

[tasks."test:release"]
description = "Run the whole suite in the default and optimized builds before a release"
run = "ODIN_CHECK_RELEASE=1 mise run test"

[tasks."build:mac-check"]
depends = ["builds:prepare"]
description = "Build native Emaki for the smoke checks"
run = '''
set -eu
mkdir -p .raven
mode=$(python3 -B scripts/check_modes.py --product)
odin build odin/mac -vet -o:"$mode" -out:.raven/emaki-check
'''
```

Add `"verify:check-modes"` to `[tasks.test]` `depends`. The variable is set in the command because a task's `env` does not
reach its dependencies. `build:strip-window-check` (`odin/strip_window/app`, `.raven/strip-window-check`) and
`build:drawing-window-check` (`odin/drawing_window/app`, `.raven/drawing-window-check`) have the same form.

## Static check: `tests/check_modes/check.py`

No compile and no network; the target is under 10 s. It runs three parts, and any failure gives exit 1.

**1. Helper tests**, each in a subprocess: the shell-form table above for unset, empty, `1`, `0`, `true`, `" 1"` and `2`;
`--release-only false` gives 0 by default and 1 in release; a `set -eu` script that assigns first and then loops stops
with status 2 for the value `0`.

**2. Scan** of `git ls-files -co --exclude-standard` for `*.py`, `*.sh` and `mise.toml`. Skip `vendor/`, `docs/`,
`.claude/`, `.codex/`, `.agents/`, and `.riela/` except the four `verify.py` files named above.

- Python, with `ast`. Flag a string constant that contains `-o:speed`, `-o:size` or `-o:aggressive`, docstrings excluded.
  Flag the constants `"speed"`, `"size"` and `"aggressive"` in the iterable of a `for` or comprehension, in the value of
  an assignment, or as a call argument.
- Not flagged in Python: code inside a `check_modes.select(…)` call; the body of `if check_modes.release():`; a line
  with a `# check-modes: <reason>` comment. An empty reason is an error. Print the number of markers.
- Shell files and task `run` text: flag an optimized flag, or the word `speed` in a `for … in` list, unless the command
  goes through `check_modes.py`. A comparison such as `[ "$mode" = speed ]` and the flag it selects on the same line
  are allowed.
- Flag every `for … in $(…check_modes…)`.
- Flag `--release-only` in a task without another `odin` command or, for `parity:format`, the unoptimized call of the
  same script.
- `ODIN_CHECK_RELEASE` may appear only in the helper, `tests/check_modes/`, the `test:release` line, and the harness
  tests listed below.
- `test:release` has exactly the `run` above, `test` does not set the variable, and `test` depends on
  `verify:check-modes`.
- Whole files and tasks that are allowed, each with a reason in one dictionary. An entry that no longer matches
  anything is an error. Tasks: the exceptions table. Files: `tests/metal_bench/compare.sh`,
  `odin/video_source/region/benchmark/{run,audit}.py`, and these harness tests, which use text or fakes and compile
  nothing: `odin/widgets/check_test.py`, `odin/video_source/{check_test,verify_vectors_test}.py`,
  `odin/video_source/region/check_test.py`, `odin/font_catalog/test_native_check.py`, `odin/document_host/test_gate.py`,
  `tests/catalog-view/test_gate.py`.

The checker must not flag itself: build its planted strings from parts, such as `"-o:" + "speed"`.

**3. Mutation controls** on copies in a temporary directory. Each control must fail with the expected `file:line` and
rule, and the restored copy must pass:

| Control | Expected rejection |
|---|---|
| Add an `odin build … -o:speed` call to a copy of `odin/list_nav/check.py` | optimized flag |
| Restore `("none", "speed")` in a copy of `tests/justify_oracle/check.py` | private mode list |
| Put `for mode in none speed` back in a copy of `mise.toml` | private mode list, with the task name |
| Put `for mode in $(python3 -B scripts/check_modes.py)` in a copy of `mise.toml` | hidden helper failure |
| Helper copy that accepts `true` | helper tests fail |
| Helper copy that returns both modes by default | helper tests fail |

**`--list`** prints, for each helper call and each task line that uses the helper, `path:line`, the default entries and
the release entries. Literal arguments are evaluated by calling the helper under both settings. An empty default entry, or
an optimized flag in one, is an error, except for `if check_modes.release():` bodies and `--release-only`, which print
`release only`. This output is the evidence for scripts that are not run in this slice.

The scan reads source text. It cannot see a mode built from parts at run time.

## Ownership and failure paths

- The caller's environment owns the setting, and nothing writes it except `test:release`. A script reads it through the
  helper at start, so a bad value stops the script before it creates evidence.
- A failure in one mode only is a finding. Report the task, mode and log. Do not add a marker, a retry or a wider limit
  to hide it. None was seen while writing this design, but no check was run.
- `.riela/workflows/*/verify.py` for older slices (widgets, video, vim-status, document-host and others) validate stored
  evidence, and several expect a speed stage. Do not edit them. Run them with `ODIN_CHECK_RELEASE=1`.
- The smoke binaries get their own paths, so a check never replaces a user's `.raven/emaki`.

## Gekko gaps

None. This slice touches no Metal, framework or low-level code. Bukko, Noko and Gekko will hold a small helper with the
same variable; the brief asks for one per repository, so that is not listed as duplication.

## Files

Add: `scripts/check_modes.py`, `tests/check_modes/check.py`.
Change: `mise.toml`, `AGENTS.md`, and the scripts named in the steps below. Delete nothing.

## Implementation steps

1. Add the helper exactly as above. Add `tests/check_modes/check.py` with all three parts and `--list`. Run it: it must
   fail and list the current sites. Keep that list as the work list; it should be close to the 204 sites of the
   prototype.

2. **Simple loops.** Replace `("none", "speed")` with `check_modes.modes()` in: `odin/composer/check.py` (3),
   `odin/list_nav/check.py:46`, `odin/page_images/check.py:39`, `odin/editor_video/verify_vectors.py`,
   `odin/editable_lasso/replay/mutate.py`, `odin/video_source/{verify_vectors,verify_lifecycle}.py`,
   `odin/media_playback/check.py:43`, `odin/media_playback/audio_tail/controls.py:53`, `tests/workspace_input.py:43`,
   `tests/rich_layout_integration/controls.py`, `tests/diagram_edit_oracle/{check,command/cases}.py`,
   every `tests/*_oracle/check.py` in the scan output, `tests/{gekko_geometry,gekko_image_codec,gekko_text_input}/check.py`,
   `tests/{code_editor,code_ime,stream_pane,file_editor,file_window,scan_reader,viewer_source,djot_constructs}/check.py`,
   `tests/ffmpeg_source/check.py:41`, `tests/markup_styles/check.py:112` (`reversed`), and the four `.riela` files.
   `tests/strip_oracle`, `gesture_oracle` and `strip_layout_oracle/check.sh` use the shell form.

3. **Pairs of name and flags.** Wrap the two existing entries in `check_modes.select(A, B)` and change nothing else in
   the entries: `odin/{machine,markup,markup_cache,typeset,element_host,document_view,pdf_embed,document_pdf,document_host,page_catalog}/check.py`,
   `odin/pdf_embed/verify_vectors.py`, `tests/{pdf_embed,document_pdf}/replay/check.py`, `tests/workspace_host/video/check.py`,
   `odin/widgets/tests/{dependencies,vectors/check}.py`, and `odin/terminal/emphasis/check.py:46` (`dict(select(…))`).
   Functions that map a chosen mode to flags, such as `odin/media_playback/check.py:544` and
   `odin/document_host/check.py:646`, keep the flag with a marker. Merge the five copies in `media_playback/check.py` into
   one local function first.

4. **Built once, optimized.** Use `"-o:" + check_modes.product()` at `odin/widgets/check.py:208,362`,
   `odin/bento_view/check.py:147`, `odin/terminal/emphasis/check.py:355`, `odin/sprite_cache/check.py:486-487`,
   `tests/drawing-layout/check.py:683,722,744,751`, `tests/catalog-view/check.py:515,1956`,
   `tests/ffmpeg_source/check.py:525`, `tests/diagram_edit_oracle/svg/cases.py:63`, `tests/drawing_bench/check.py:45`
   (keep speed when `--suite` is given), and `bench/rich_paint/run_ab.py:129` (only for `pixels`; pass the mode in).

5. **Comparisons between modes.** They run only when two modes ran, and the default output says that one mode ran.
   - `odin/text_cache/check.py:120-127`; `odin/page_catalog/check.py:636,777` (compare every mode that ran with
     debug); `odin/terminal/emphasis/check.py:347`.
   - `tests/core_oracle/check.sh`: use `modes=$(… debug speed)`; build `rows-speed` with `--release-only`; run both
     `cmp` commands only in release; print `$modes` in the two `echo` lines. Lean is still compared in every mode.
   - `odin/font_catalog/catalog_check.py:73,154-156`: loop over the modes and name them in `SUMMARY`.

6. **Assertions tied to speed by accident.** Keep them in the default run.
   - `odin/sprite_cache/check.py:223`: the link check runs for the last mode, not for `"speed"`.
   - `odin/markup_cache/check.py:680`: the corrupt-trace control runs for every binary that was built.
   - `odin/page_images/check.py:407` and `tests/scan_reader/check.py:339`: keep the repeat count of each mode that runs
     (3 and 2 for none).

7. **Stage lists.** `"speed"` is required exactly in release.
   - `odin/widgets/check.py`: `REQUIRED`, `MISSING`, the stage loop (244) and the vector outputs (284). Add
     `"release": true|false` to the manifest.
   - `odin/video_source/check.py`: `REQUIRED` without speed and benchmark by default, the replay loop, the vector text in
     `logic()`, and `runtime("speed", "speed")` only in release. Add the same manifest field.
   - `odin/markup_cache/check.py:883`, `tests/reading_session/check.py:42,462`,
     `tests/reading_media/check.py:42,292,329,469`. A missing speed binary in release must still be an error.
   - `odin/vim_status/check.py:15,122,281-321,370,394`, `odin/video_pass/gates.py:18,245,276,285-293`,
     `tests/catalog-view/check.py:897,2307`, `odin/document_host/check.py:694,739,773,901,952,996`. No task runs these
     directly, but people do. Take the modes from the module's own list where a test injects globals.

8. **Region checks.** In `odin/video_source/region/check.py` replace fixed counts with a count from the number of modes
   `n`: 316 `1+n`, 533 `2n`, 606 `4n`, 680 `2n`, 730 `n`, and the native stage totals. Check
   each against the command list it counts. Leave 269 (two Lean audits), 299 (two packages), 415, 728, 747 (four benchmark
   steps) and 757: they do not count modes. Loops: 293, 374-379,
   593, 669, 694, 700, 771. The benchmark stage is release only. Do the same in `region/regression.py:28`,
   `verify_decisions.py:17`, `tests/run.py:220`, `commands/audit.py:264,316,323,335` and `mutations/run.py:157`. The two
   `PASS` lines that say "both builds" or `builds=2` print the mode names, and their readers expect the same text.
   The totals `mutations=8 baseline=8 restored=8` cover two builds: compute them from the runs made, and require
   4 per mode in the reader.

9. **Harness tests.** `odin/widgets/check_test.py`, `odin/video_source/check_test.py`,
   `odin/video_source/verify_vectors_test.py`, `odin/video_source/region/check_test.py`,
   `odin/font_catalog/test_native_check.py`, `odin/document_host/test_gate.py` and `tests/catalog-view/test_gate.py`
   assert today's shape. Set `ODIN_CHECK_RELEASE=1` for the existing cases before the module under test is imported, and
   keep every assertion. Add default cases for widgets, video source, region and native_check: no optimized flag in any
   recorded command; success without a speed stage; a missing debug stage still fails; the value `0` fails.
   Tests that copy a check to an isolated checkout must also copy `scripts/check_modes.py`:
   `odin/video_source/check_test.py:348`, `odin/media_playback/check_placement_test.py:66` and
   `tests/ffmpeg_source/check_placement_test.py:26`.

10. **`mise.toml`, line by line, with no reformatting.**
    - Loops over `none speed`: insert the assignment line and use `for mode in $modes`. Lines 1216, 1243, 1256, 1370,
      1432, 1479, 1515, 1531, 1607, 1694, 1716, 1813, 1851, 1908, 1966, 2000, 2116, 2393, 2398, 2432, 2459, 2490, 2522.
      One assignment is enough for 2393 and 2398.
    - Lines 177 and 218: `modes=$(python3 -B scripts/check_modes.py -debug -o:speed)`.
    - Lines 1185, 1198 and 2542: `modes=$(python3 -B scripts/check_modes.py debug speed)`. The flag lines stay.
    - Line 2325 has spaces in an entry. Use the names `debug speed`, and set `flags="-debug -o:none"` or
      `flags="-o:speed"` in the loop, as line 2543 does.
    - Second command lines: put `python3 -B scripts/check_modes.py --release-only ` before `odin` or `python` at 382,
      787, 791, 810, 815, 834, 847, 850, 867, 877, 882, 901, 929, 969, 981, 993, 1023, 1045, 1085, 1142, 1420 and 1753.
      Do the same for the replay runs at 796, 820, 855 and 887.
    - 1924, 1983, 2030: `mode=$(… --product)` on its own line, then `-o:"$mode"`.
    - Add the tasks above. The five smoke tasks depend on and run the `-check` binaries. `test:drawing-window` depends on
      `build:drawing-window-check`; it only needs the link to succeed.
    - Descriptions at 51, 235, 802, 1094, 1807, 2334, 2349 and 2583: replace "checked and speed builds" and similar with
      "the selected build modes".

11. **`AGENTS.md`**, after the first paragraph:

    ```
    Checks compile with -o:none; `mise run test:release` (ODIN_CHECK_RELEASE=1) adds the optimized builds before a release.
    Take modes from scripts/check_modes.py, never from a private list; `mise run verify:check-modes` enforces this.
    ```

12. Correct comments and docstrings that promise both builds in each file you touch.

## Acceptance

Expected values come from the user's rule and from the commands at `c57d9cb3`, not from the new helper's output.
The machine is overloaded: at most 2 jobs, no whole suite, one small optimized build.

1. `mise run verify:check-modes` passes, with all six controls rejected and their restored copies accepted.
2. Release switch on one small package. Run the changed line of `test:justify` directly:
   `python3 -B scripts/check_modes.py --release-only odin test odin/justify -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/justify-speed`.
   Unset: the skipped command is printed and no output file appears. `1`: the tests run. `0`: exit 2.
3. `python3 -B tests/check_modes/check.py --list`, saved to the notes directory. Compare its release column with the modes
   in the old source (`git show c57d9cb3:<file>`) for every site. A difference outside the tables above is a defect.
4. `mise run verify:widgets` in the default run: the manifest has `failures: []`, no speed stage and `"release": false`,
   and `grep -r -- -o:speed` finds nothing in the logs of real commands. `check_test.py` uses fakes and is run
   separately.
5. The harness tests of step 9 pass in both settings, except those that need a device or an optimized build. List each
   one that was not run.
6. `mise run verify:packages` passes. `mise tasks` still lists all 209 old tasks and five new ones.

Report every other task as not run.

## Left open

- **Plain commands.** 124 `odin` command lines in 79 tasks have no `-o:` flag and no `-debug`. Odin then uses
  `-o:minimal`, which is not optimized but is also not literally `-o:none`. This slice leaves them, because the release
  run must match today, and the vendored Raven runner builds its replays the same way. In two small samples `minimal`
  and `none` took about the same time. The user may want an explicit `-o:none` later; that would be a separate change to
  those lines. The static check does not report them.
- The whole suite in either setting, and any gain in suite time. Neither was measured.
- The smoke tasks have time limits (25 to 60 s) that were set with optimized binaries. If one fails in `-o:none`, report it.
- Where a scheduled `mise run test:release` runs. CI does only the default run after this slice.
- Names in the sibling repositories. Only the variable and its meaning are shared.

## Implementation notes

Differences from the text above:

- The scan flags `"size"` and `"aggressive"` only in a literal tuple, list or set that also names an unoptimized
  mode. As ordinary words they matched a Lean table name and a print header.
- `odin/video_source/verify_vectors_test.py` is not a fake harness: the video-source gate runs it on real rows.
  It takes `check_modes.modes()` and is not allowlisted.
- `bench:sprites`, `bench:drawing-metal` and `odin/document_host/test_gate.py` need no allowlist entry: nothing
  in them matches.
- `bench/rich_paint/run_ab.py` records the mode of each staged binary, so `--reuse` cannot time a `-o:none` one.

Found, not caused by this slice: `odin/document_host/test_gate.py` stops with `NameError: log_output` at base
`c57d9cb3` too, so its later cases do not run.
