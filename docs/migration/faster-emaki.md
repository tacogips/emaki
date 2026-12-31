# Faster Emaki checks

Design for slice `faster-emaki`, base `d840983443aba3903d7650fb6280b63bb309dd00`. It changes how checks are started.
The approved implementation changes check tooling and configuration. Section 17 records the implementation and its verification.

## 1. Verified gap

| # | Today | Where |
|---|---|---|
| 1 | Tasks simulate, test and replay models that `raven verify` also simulates, tests and replays. | 62 lines of `mise.toml` (for example 825, 1279, 1569, 2130-2144) and the scripts in section 8 |
| 1 | `formal_part.proved` guards Lean proofs only. Nothing refuses a model part that is missing, skipped or weaker. | `scripts/formal_part.py:12` |
| 2 | About 200 inline `odin build/test` commands and 146 Python files compile privately. Only `test:lasso` and `verify:emcore-parity` use `raven builds odin`. No compile slot limit is set. | `mise.toml:1436-1437`, `[env]` at `mise.toml:29` |
| 2 | `check_jobs.test_binary` compiles a private test program in every task. | `scripts/check_jobs.py:76` |
| 3 | `verify:formal` runs `bin/raven verify --jobs 4`. | `mise.toml`, task `verify:formal` |
| 4 | `bin/raven` is built with `-o:none`. | `mise.toml`, task `build:cli` |
| 5 | `test:release` accepts stored Raven passes. | `mise.toml`, task `test:release` |
| 6 | `test:workspace-host` 484 s, `test:sprite-cache` 392 s, `verify:formal` 726 s (suite log 30: 197 tasks, 7584 task seconds). | log 30 |

Facts about the pinned Raven that decide the design:

- A model part typechecks the model, runs its `run` definitions, and simulates 1000 samples of 60 steps with seed 12345
  and 100 traces (`vendor/raven/formal/discover.odin:153-156`, `cli/verify_steps.odin`). `raven quint check` is only
  `quint typecheck` (`cli/quint.odin:145`).
- `raven.json` may hold several configurations for a model, but **a replay uses the first one only**
  (`vendor/raven/formal/replay.odin:265`). An extra seed can move there for its invariant, not for its replay.
- `raven verify` without `--jobs` uses `min(cores, 4)`. It does not yet measure the machine, so item 3 keeps 4.
- `-vet-packages:` makes a build uncacheable (`cli/builds_odin_inputs.odin`). Emaki uses it 114 times.
- Raven identifies the compiler as the `odin` on `PATH` unless `RAVEN_TOOL_ODIN` is set. A wrapper on `PATH` alone made
  6 of 8 stored parts of `odin/diagram_command` run again. With `RAVEN_TOOL_ODIN` naming the real compiler, 8 of 8 were reused.
- Odin follows `../a` from the path as written, not from the target of a symlink. With `mut/odin/b` linked to the original `b`, and
  `mut/odin/a` changed, `odin test mut/odin/b` compiled the changed `a` (tried). Mutant trees with such links are common here:
  `odin/sprite_cache/check.py:466`, `odin/document_view/check.py:510`, `odin/element_host/check.py:667`, `odin/pdf_embed/check.py:558`.

## 2. User journey

1. A developer runs `mise run test:strip-window`. The first run compiles; the second starts the stored programs. All tests run both times.
2. They run `mise run verify:strip`. It prints that the model is checked by `verify:formal` and the command for that part
   alone (`bin/raven verify odin/strip`), then runs the native tests.
3. They reduce a model's samples in `raven.json`. Both the task and `verify:check-modes` fail and name the model.
4. They run `mise run test`. Each model and proof runs once, equal programs compile once.
5. Before a release `mise run test:release` runs every Raven part fresh, all modes and all fault controls.

## 3. Invariants

- **I1** No sample, step, seed, trace, witness or test is lost. A removed run has a row in `scripts/formal_parts.json`,
  and Raven's own plan contains a part at least as strong.
- **I2** "At least as strong" means the same model, seed and invariant, and no fewer samples, steps and traces. Walks of 60 steps
  are not the same walks as those of 40 steps; they are at least as many and as long. This is a statement about strength, not identity.
- **I3** Every test runs on every call. Only compilation is reused.
- **I4** A program built from a copy of the source outside the checkout never enters the shared store. This includes a link inside
  the checkout that leads out, and a linked package in a mutant tree, which leads in but compiles the mutant's neighbours.
- **I5** A failed compile, vet or test keeps a non-zero status. A selected test name that does not exist fails
  (measured: status 1; plain `odin test` returned 0).
- **I6** Raven's compiler identity is the real compiler, inside and outside mise.
- **I7** Optimized code is compiled only in the release check, except the tool `bin/raven`.

## 4. Boundaries and interfaces

Only scripts and configuration change; no Odin package gains a dependency.

- `scripts/compiler/odin`: command with the interface of `odin`. `build` and `test` go to `raven builds odin` when possible;
  everything else reaches the real compiler unchanged. `CHECK_ODIN_DIRECT=1` disables sharing.
- `scripts/odin_paths.py`: adds `in_checkout(path, root) -> bool`, the only definition of "inside the checkout" (section 9). The wrapper and
  `check_jobs.test_binary` both use it. Its existing functions and commands do not change.
- `scripts/formal_part.py`: keeps `proved(path, *, report=None)`; adds `modelled(path, *, report=None)`, `planned(listing) -> list[str]`,
  `requirements()`, `configs(path)`, `covers(config, need)`. Commands: `formal_part.py PROOF.lean`, `formal_part.py MODEL.qnt`, `formal_part.py --plan`.
- `scripts/formal_parts.json`: object from model path to a row:
  `replay` (directory that must replay it), `replayed` (minimum of the first configuration), `simulate` (list of minimums),
  `runs` (names that must be run, and replayed if the row has a `replay`), `min_runs`, `tested` (names that any configuration must run). Missing numbers in a minimum are 0, seed 12345, invariant `safe`.
- `scripts/check_jobs.py`: `test_binary(package, binary, tests, flags, *, keep=False, **options)`. Same result pair as today.

## 5. Ownership and failure paths

- The wrapper owns nothing and replaces itself with `exec`, so signals, timeouts and status codes reach the caller as before.
  Raven owns the store, its locks and eviction. The program copied to `-out:` belongs to the task.
- `bin/raven` missing (while `build:cli` runs, or in a fresh clone): real compiler.
- Compiler not found: message and status 1. The wrapper removes its own directory from `PATH` first, so it cannot call itself.
- Raven slots are the innermost lock. A `check_jobs.limited` holder may wait for a slot; a slot holder never waits for `limited`. No cycle.
- A `-define:` holding a private run path gives a new program each run. This is correct, but saves nothing; the 2 GB store evicts old entries.
- `formal_part.py --plan` fails if `raven verify --list` fails; an empty listing makes every row fail.

## 6. What Lean and Quint must establish

Nothing new. The change has no new state machine: locking and publication are Raven's and are checked there. Existing models and
proofs must all still run, which is what I1 and the guard establish. Ordinary tests cover the wrapper and the guard.

## 7. Files

Add: `scripts/compiler/odin` (executable), `scripts/formal_parts.json`, `tests/check_modes/test_compiler.py`.

Change: `mise.toml`, `raven.json`, `scripts/formal_part.py`, `scripts/odin_paths.py`, `scripts/check_jobs.py`, `scripts/build_once.py`, `scripts/suite_times.py` (reason text only, when
measured), `tests/check_modes/check.py`, `tests/check_modes/test_controls.py`, `tests/build_once/test_hop_graph.py`,
`tests/check_jobs/test_pool.py`, `odin/widgets/check_test.py`, `odin/sprite_cache/test_check.py`, and the check scripts in section 8.

## 8. Which runs go and what still finds the defect

Rules. **R1** typecheck of a tree model: Raven's model part. **R2** safe simulation without exported traces: Raven's simulation.
**R3** seeded replay with seed 12345: Raven's replay part. **R4** directed runs, replay build and replay whose traces serve nothing else:
Raven's replay part. **R5** if a later step edits or reads only some traces, export only those (`--match '^(a|b)$'`).
**R6** keep traces used for coverage counts, evidence, altered-trace checks, witness searches (`no_*`, `never_*`, `witness_*`) and altered models.
Tests of a replay driver (`odin test .../replay`) always stay; Raven does not run them.

### 8.1 Tasks: remove the directed runs, replay build and replay (R4)

The listed replay directory is what Raven runs today (checked with `raven verify --list`). It becomes `replay` of the row.
Copy every scenario name that the task requires today into `runs`; use `min_runs` for the count.

| Task | Model | Raven replay | min_runs | Keep in the task |
|---|---|---|---|---|
| `test:diagram-command` | `odin/diagram_command/command.qnt` | `odin/diagram_command/replay` | 10 | tests, replay build with dependency export, headless check |
| `test:diagram-input` | `odin/diagram_input/input.qnt` | `odin/diagram_input/replay` | 1 | tests; checked-in trace is also a Raven replay |
| `test:diagram-window` | `odin/diagram_window/window.qnt` | `odin/diagram_window/replay` | 14 | all tests |
| `test:diff` | `odin/diff/diff.qnt` | `odin/diff/replay` | 15 | tests |
| `test:rich` | `odin/rich/rich.qnt` | `odin/rich/replay` | 5 | tests |
| `test:stream` | `odin/stream/stream.qnt` | `odin/stream/replay` | 5 | tests, proof guard |
| `test:window-commands` | `odin/window_commands/commands.qnt` | `odin/window_commands/replay` | 7 | tests |
| `test:rich-codec` | `odin/rich_codec/codec.qnt` | `odin/rich_codec/replay` | all `_run` | tests; see 8.2. Put every `_refusal` name in `tested` |
| `test:drawing` | `odin/drawing/drawing.qnt` | `odin/drawing/replay` | 5 | tests; see 8.2 |
| `test:drawing-view` | `odin/drawing_view/frame.qnt` | `odin/drawing_view/replay` | 3 | tests; see 8.2 |
| `test:drawing-input` | `odin/drawing_input/input.qnt` | `odin/drawing_input/replay` | 9 | tests; see 8.2 |
| `test:rich-commands` | `odin/rich_commands/commands.qnt` | `odin/rich_commands/replay` | 5 | tests |
| `test:mac` | `odin/mac/input.qnt` | `odin/mac/replay` | 3 | tests, checked-in trace replay and its build |
| `test:vim-route` | `odin/mac/vim_route.qnt` | `odin/mac/vim_replay` | 1 | tests |
| `test:vim-binding` | `odin/editor/vim_binding.qnt` | `odin/editor/vim_replay` | 3 | tests |
| `test:editor-styles` | `odin/editor/styles.qnt` | `odin/editor/style_replay` | 6 | tests |
| `test:metal-styles` | `odin/metalview/styles.qnt` | `odin/metalview/style_replay` | 16 | tests |
| `test:pdf-window` | `odin/pdf_bridge/window.qnt` | `odin/pdf_bridge/window_replay` | 6 | API and consumer runs |
| `test:lasso`, `verify:emcore-parity` | `odin/lasso/session.qnt` | `odin/lasso/replay` | 10 | tests; `test:lasso` keeps the build for `otool` |
| `verify:lasso-copy` | `odin/lasso/retained.qnt` | `tests/lasso_retained` | 1 | the guard call |
| `verify:bento-grid` | `odin/bento_grid/grid.qnt` | `odin/bento_grid/replay` | 8 | tests, build and `otool` |
| `verify:strip` | `odin/strip/strip.qnt` | `odin/strip/replay` | 6 | driver tests |
| `verify:strip-window` | `odin/strip_window/window.qnt` | `odin/strip_window/replay` | 16 | driver tests |
| `verify:mac-hop` | `odin/mac/hop_route.qnt` | `odin/mac/hop_replay` | 14 | tests, build and rejection of the altered trace |
| `replay:hop` | `odin/hop/session.qnt` | `odin/hop/replay` | 42 | closure check, tests, build, three stored traces, rejection |
| `verify:strip-layout` | `odin/strip_layout/layout.qnt` | `odin/strip_layout/replay` | 11 | tests, build, rejection |
| `test:vim` (`tests/vim_oracle/witnesses.py`) | `odin/vim/vim.qnt` | `odin/vim/replay` | 12 | everything except the witness replay build; `REQUIRED` moves to `runs` |
| `test:rich-images` | `odin/rich_images/cache.qnt` | none | 2 | tests; `simulate: [{samples: 500, steps: 40}]` |
| `test:rich-editor` | `odin/rich_editor/editor.qnt` | `odin/rich_editor/replay` | 9 | all completion and canvas traces (Odin tests read them) |

`odin/window_commands` has 7 runs in the first configuration; put all its `_run` names in `tested`. If any row reports a different count, correct the row from
`raven verify --list` and the model source, and say so; never lower a count to make the guard pass.

### 8.2 Speed replays

`test:drawing`, `test:drawing-view`, `test:drawing-input` and `test:rich-codec` replay the same traces a second time with `-o:speed` in the
release check. Keep that part: put the `quint test --out-itf` and the speed replay inside one
`if [ "$(python3 -B scripts/check_modes.py --product)" = speed ]; then ... fi` block. The rule in `tests/check_modes/check.py:225` still finds
the ordinary `odin test` beside it.

### 8.3 Tasks that keep traces and lose only duplicates

Every task here that loses a run gets a row in `formal_parts.json` and calls `python -B scripts/formal_part.py MODEL` where the run was.

- Replace the full export by the needed trace (R5) and keep the altered-trace check:
  `test:drawing-window` (`reverse_completion_run`), `test:rich-paint` (`lifecycle_run`), `verify:diagram-camera` (`limitsTest`),
  `verify:gesture` (`snapTest`), `verify:strip-controller` (`staleTimerTest`), `verify:history-cursor` (`wrapTest`),
  `verify:stream-history` (`dragHoldsViewTest`).
- Keep all traces, because a script reads or alters them: `test:pdf-cache`, `test:pdf-reader`, `test:pdf-replay`, `verify:format`, `verify:protocol`,
  `verify:terminal-core`, `verify:terminal-native`, `verify:chart-lifetime`, `verify:workspace-wake`, `verify:editable-lasso`.
- `verify:chart-interaction` (`odin/chart_view/chart.qnt`): keep directed traces; drop the 1000x60 run (R2).
- `verify:code-ime`, `verify:code-editor`, `verify:document-blocks`: keep the traces; drop only `raven quint replay` of them (R4). Rows, checked with
  `raven verify --list`: `odin/workspace_host/code_ime.qnt` with `odin/workspace_host/code_ime_replay`, `min_runs` 21; `odin/code_editor/code_editor.qnt` with
  `odin/code_editor/replay`, 5; `odin/document_blocks/players/players.qnt` with `odin/document_blocks/players/replay`, 6 (its six required names go into `runs`).
- `verify:rich-blocks` (`odin/rich_media/loader.qnt`): `check.py` and `controls.py` do not read traces: drop both lines.
- `verify:workspace-panes` (`odin/workspace_host/canvas.qnt`): drop the export, 2000x40 run, replay and 100x40 replay. Needs `{samples:2000}` in `raven.json`.
- `verify:viewer-blocks` (`odin/viewer_blocks/lease.qnt`): move the three 1000x60 runs with seeds 17, 41, 97 to `raven.json`. Keep the three
  `raven quint test` lines: Raven cannot replay these seeds.
- `test:video-pass`: no change; seeds 17, 83, 211 are replayed and Raven has only 12345.

### 8.4 Scripts

| Script | Remove |
|---|---|
| `odin/bento_view/check.py:128,143,145` | check, 100x60 replay, 1000x60 run |
| `odin/diagram_watch/check.py:91,92,130` | three checks. Then window and consumer runs and replays (`:102-160`) if a search finds no other reader of their logs or runners; otherwise leave them and list them |
| `odin/diagram_edit/check.py:38-39,49` | Lean run (use `formal_part.proved`), typecheck, untraced directed runs |
| `odin/document_host/check.py:704,913` | typechecks |
| `odin/document_view/check.py:426-427`, `odin/element_host/check.py:485-486`, `tests/file_editor/check.py:403-404`, `tests/file_window/check.py:305` | typechecks |
| `odin/list_nav/check.py:503`, `odin/terminal/emphasis/check.py:444`, `odin/page_catalog/check.py:716`, `tests/catalog-view/check.py:860`, `tests/ffmpeg_source/check.py:444`, `tests/scan_reader/check.py:406`, `tests/djot_rest/check.py:105`, `tests/workspace_host/video/check.py:151` | typecheck only |
| `odin/page_images/check.py:479,486` | typecheck; `leaseStable` run moves to `raven.json` |
| `odin/document_pdf/check.py:332-334`, `odin/pdf_embed/check.py:388-390` | the whole `model()` step |
| `odin/markup/check.py:384-386`, `odin/markup_cache/check.py:597-599`, `odin/typeset/check.py:621-623,816-818` | typechecks and the safe run |
| `odin/sprite_cache/check.py:342-346` | typecheck and safe run |
| `odin/machine/check.py:93,94,122` | check, codegen check and seed 12345 replay; keep seed 4242 |
| `odin/font_catalog/catalog_check.py:148,177` | check; 1000x30 run with seed 12345; keep seeds 17 and 693747 |
| `tests/emaki_viewer/controls.py:119-121` | check and 1000-sample run |
| `tests/reading_session/check.py:246,279`, `tests/silent_editor/check.py:131,174`, `tests/viewer_source/check.py:214,354` | check and the 100x60 replay with seed 12345 |
| `odin/widgets/check.py:208,209,223` and its `lean prove`/`audit` | use both guards; keep the `.olean` build. Update the expected counts in `odin/widgets/check_test.py` |

Before removing a step, search its log name and output path (`git grep`). If anything else reads it, keep it and record that.

Unchanged with a reason: `odin/text_cache/check.py` (changed model copy), `odin/video_source/**` (evidence manifests), `tests/catalog-view/check.py:2044-2149`
(evidence), `odin/page_catalog/check.py:731-799` (compares two replays), `odin/document/check.py` (its formal steps are not in `test`), every witness search.

### 8.5 Additions to `raven.json`

Add under `models` (tried in a scratch copy: 519 parts instead of 497, none unresolved):

```json
"odin/sprite_cache/cache.qnt": {"samples": 2000},
"odin/workspace_host/canvas.qnt": {"samples": 2000},
"odin/markup/markup.qnt": [{}, {"seed": 194, "samples": 2000}],
"odin/markup_cache/cache.qnt": [{}, {"seed": 194, "samples": 2000}],
"odin/typeset/typeset.qnt": [{}, {"seed": 194, "samples": 3000}],
"odin/typeset/grammar.qnt": [{}, {"seed": 194, "samples": 3000}],
"odin/page_images/images.qnt": [{}, {"seed": 165, "samples": 2000, "invariant": "leaseStable"}],
"odin/pdf_embed/embed.qnt": [{}, {"seed": 20261221, "samples": 200}],
"odin/document_pdf/host.qnt": [{}, {"seed": 20261222, "samples": 200}],
"odin/viewer_blocks/lease.qnt": [{}, {"seed": 17, "samples": 1000}, {"seed": 41, "samples": 1000}, {"seed": 97, "samples": 1000}]
```

Each gets a row with the same numbers in `simulate`. The first configuration stays the default, so existing replays do not change.
Before editing a script, compare its seed constant with this list; the script is authoritative.

No Emaki task has a loop of N processes with `--max-samples=1`; that pattern is in Bukko. The Emaki uses are directed runs, where one sample is the whole test.

## 9. The compiler wrapper

First add to `scripts/odin_paths.py`:

```python
def in_checkout(path, root):
    """True when the path is reached through the checkout (or an alias of it) and also ends in it.

    A link that leads out fails the first test. A package that a mutant tree links back to the checkout
    fails the second: Odin resolves its `../` imports in the mutant tree."""
    root, path = Path(root).resolve(), Path(os.path.abspath(path))
    return path.resolve().is_relative_to(root) and any(p.resolve() == root for p in (path, *path.parents))
```

Both tests are needed. This rule was tried on real links:

| Path | `abspath` only | `resolve()` only | `in_checkout` | Correct |
|---|---|---|---|---|
| package in the checkout; link to another package in it | in | in | in | in |
| the same package through a symlinked root (`~/.builds`, `/var`) | **out** | in | in | in |
| link in the checkout to a tree outside | **in** | out | out | out |
| package in a mutant tree | out | out | out | out |
| package that a mutant tree links back to the checkout, absolute or relative to that tree | out | **in** | out | out |

The design review proposed `Path(path).resolve().is_relative_to(ROOT)` alone. It repairs rows 2 and 3, but breaks the last row, so it is not used alone.

`scripts/compiler/odin`, mode 755. Both blocks were taken from this document and run with a fake Raven and compiler: every path in the table was routed as
stated, and the two link mutants of section 12 were each routed wrongly, so the tests can detect them. An earlier version with the same translation
built and tested five real packages; this version has not built a real one.

```python
#!/usr/bin/env python3
"""The `odin` that mise tasks find first: equal programs compile once, through `raven builds odin`.

Tests still run on every call. What Raven cannot build, and every copy of the source outside this
checkout, goes to the real compiler. CHECK_ODIN_DIRECT=1 sends everything there.
"""
import os
from pathlib import Path
import shutil
import subprocess
import sys

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.dont_write_bytecode = True
sys.path.insert(0, str(ROOT / "scripts"))
from odin_paths import in_checkout  # noqa: E402

RAVEN = ROOT / "bin/raven"
# Raven cannot store a build with -warnings-as-errors, and the checks that use it audit the exact compiler output.
PRIVATE = ("-build-mode", "-overlay", "-keep-", "-export-", "-show-", "-print-linker-flags", "-file", "-warnings-as-errors")
RUNTIME = {"NAMES": "tests", "THREADS": "threads", "RANDOM_SEED": "seed"}


def inside(path):
    return in_checkout(path, ROOT)


def shared(verb, package, flags):
    """True when Raven may build this program and share it."""
    collections = [f.split("=", 1)[1] for f in flags if f.startswith("-collection:") and "=" in f]
    return (os.environ.get("CHECK_ODIN_DIRECT") != "1" and RAVEN.is_file()
            and inside(package) and Path(package).is_dir()
            and Path(package).resolve() != (ROOT / "vendor/raven/cli").resolve()
            and all(map(inside, collections))
            and not any(f.startswith(PRIVATE) for f in flags)
            and (verb == "test" or any(f.startswith("-out:") for f in flags)))


def plan(verb, package, rest):
    """The optional vet command and the Raven command."""
    cut = rest.index("--") if "--" in rest else len(rest)
    flags, program = [], []
    for flag in rest[:cut]:
        if verb == "test":
            if flag.startswith("-out:"):
                continue
            name, _, value = flag.removeprefix("-define:ODIN_TEST_").partition("=")
            if flag.startswith("-define:ODIN_TEST_") and name in RUNTIME:
                program.append(f"-{RUNTIME[name]}:{value}")
                continue
        flags.append(flag)
    vet = None
    if any(f.startswith("-vet-packages:") for f in flags):
        # Raven cannot store a build with this flag, so the checker applies it first.
        vet = ["check", package, *(f for f in flags if not f.startswith(("-out:", "-o:", "-debug")))]
        if verb == "test":
            vet.append("-no-entry-point")
        flags = [f for f in flags if not f.startswith("-vet")]
    program += rest[cut + 1:]
    return vet, ["builds", "odin", verb, package, *flags, *(["--", *program] if program else [])]


def compiler():
    paths = [p for p in os.environ.get("PATH", "").split(os.pathsep) if Path(p or ".").resolve() != HERE]
    os.environ["PATH"] = os.pathsep.join(paths)
    found = os.environ.get("RAVEN_TOOL_ODIN") or shutil.which("odin")
    if not found:
        sys.exit("odin: the compiler is not on PATH; run through `mise exec --` or `mise run`")
    return found


def main(argv):
    real = compiler()
    if len(argv) < 2 or argv[0] not in ("build", "test"):
        os.execv(real, [real, *argv])
    verb, package, rest = argv[0], argv[1], argv[2:]
    cut = rest.index("--") if "--" in rest else len(rest)
    if not shared(verb, package, rest[:cut]):
        os.execv(real, [real, *argv])
    os.environ["RAVEN_TOOL_ODIN"] = real
    vet, command = plan(verb, package, rest)
    if vet:
        code = subprocess.run([real, *vet]).returncode
        if code:
            sys.exit(code if code > 0 else 128 - code)
    if verb == "build":
        os.dup2(os.open(os.devnull, os.O_WRONLY), 1)  # Raven prints the path; odin prints nothing.
    os.execv(RAVEN, [str(RAVEN), *command])


if __name__ == "__main__":
    main(sys.argv[1:])
```

Activation in `mise.toml` (tried with mise 2026.12.20: tasks and `mise exec` find the wrapper, `RAVEN_TOOL_ODIN` is the real file,
about 0.07 s more for each `mise run`):

```toml
[env]
_.path = ["./scripts/compiler", "./bin"]
# Raven must identify the compiler itself, not the wrapper that comes first on PATH.
RAVEN_TOOL_ODIN = { value = "{{ exec(command='mise which odin 2>/dev/null || true') }}", tools = true }
RAVEN_COMPILE_SLOTS = "3"
```

Three slots: the suite runs four tasks at once and one Odin build can use every core. The default lock directory is shared by all checkouts of the user, which is intended.

Consequences to keep in mind:

- Existing commands need no edit, including `-define:ODIN_TEST_NAMES=`, which becomes a run-time selection.
- `mise which odin` returns the real compiler; scripts that use it stay private (section 16).
- `raven quint test/replay` builds its runner with the real compiler, privately.
- Raven writes its own notices to stderr: "compiled each time: ..." whenever it cannot store a build, and "waiting for one of N compilations"
  whenever all slots are taken. The second depends on the load of the machine. A command whose output is audited exactly must therefore not go through Raven.
- Every such command found carries `-warnings-as-errors`, and only the video packages use that flag (`odin/video_source/**`, `odin/video_pass/gates.py`).
  The wrapper sends the flag to the real compiler. The first version left this to each caller, no caller was changed, and `verify:video-source` failed
  (gate run 3). What is lost: these builds take no Raven slot; `verify:video-source` runs them one after another. What could have been saved: at most a part of the
  30 s that its twelve logged Odin commands took in that run, test runs included.

## 10. The model guard

Append to `scripts/formal_part.py`. Tried against the real listing: six correct rows accepted, and too few samples, a seed that is not
replayed, an undeclared run and a wrong replay directory refused.

```python
TABLE = "scripts/formal_parts.json"
DEFAULTS = {"samples": 1000, "traces": 100, "steps": 60, "seed": 12345, "invariant": "safe"}  # Raven's


def requirements():
    return json.loads((ROOT / TABLE).read_text())


def configs(path):
    found = json.loads((ROOT / "raven.json").read_text()).get("models", {}).get(path, {})
    return [{**DEFAULTS, **item} for item in (found if isinstance(found, list) else [found])]


def covers(config, need):
    """At least as many samples, steps and traces, with the same seed and invariant."""
    need = {"samples": 0, "traces": 0, "steps": 0, "seed": DEFAULTS["seed"], "invariant": "safe", **need}
    return (config["seed"] == need["seed"] and config["invariant"] == need["invariant"]
            and all(config[name] >= need[name] for name in ("samples", "traces", "steps")))


def modelled(path, *, report=None):
    """Refuse to leave a model to verify:formal unless raven.json gives it what the task needs."""
    row = requirements().get(path)
    if row is None:
        raise ValueError(f"{TABLE} has no row for {path}")
    if not (ROOT / path).is_file():
        raise ValueError(f"missing model: {path}")
    skip = json.loads((ROOT / "raven.json").read_text()).get("skip", {})
    for part in filter(None, (path, row.get("replay"))):
        if any(Path(part).is_relative_to(name) for name in skip):
            raise ValueError(f"skipped in raven.json: {part}")
    have = configs(path)
    for need in row.get("simulate", []):
        if not any(covers(config, need) for config in have):
            raise ValueError(f"raven.json is weaker than {need} for {path}")
    # Raven replays the traces of the first configuration only.
    if row.get("replay") and not covers(have[0], row.get("replayed", {})):
        raise ValueError(f"the replayed configuration is weaker than {row['replayed']} for {path}")
    declared = set(re.findall(r"(?m)^\s*run\s+(\w+)", (ROOT / path).read_text()))
    chosen = have[:1] if row.get("replay") else have
    ran = {name for name in declared if any(re.search(c.get("runs", ""), name) for c in chosen)}
    missing = set(row.get("runs", [])) - ran
    if missing or len(ran) < row.get("min_runs", 0):
        raise ValueError(f"{path}: {len(ran)} runs, missing {sorted(missing)}")
    tested = {name for name in declared if any(re.search(c.get("runs", ""), name) for c in have)}
    if set(row.get("tested", [])) - tested:
        raise ValueError(f"{path}: not tested: {sorted(set(row['tested']) - tested)}")
    if "verify:formal" not in tomllib.loads((ROOT / "mise.toml").read_text())["tasks"].get("test", {}).get("depends", []):
        raise ValueError("test must depend on verify:formal")
    notice = f"{path}: checked by verify:formal; alone: bin/raven verify {Path(path).parent}"
    (report or (lambda text: print(text, flush=True)))(notice)


def planned(listing):
    """Compare every row with the parts Raven really runs."""
    models, replays = {}, set()
    for line in listing.splitlines():
        if found := re.match(r"model\s+(\S+\.qnt) \(simulate (\d+)x(\d+)", line):
            models.setdefault(found[1], []).append((int(found[2]), int(found[3])))
        elif found := re.match(r"replay\s+(\S+) \((\S+\.qnt)\)", line):
            replays.add((found[2], found[1]))
    wrong = []
    for path, row in requirements().items():
        expected = [(c["samples"], c["steps"]) for c in configs(path)]
        if sorted(models.get(path, [])) != sorted(expected):
            wrong.append(f"{path}: Raven plans {models.get(path)}, raven.json says {expected}")
        if row.get("replay") and (path, row["replay"]) not in replays:
            wrong.append(f"{path}: Raven does not replay it through {row['replay']}")
    return wrong
```

Add `import subprocess` and replace the `__main__` block:

```python
if __name__ == "__main__":
    if sys.argv[1] == "--plan":
        for name in requirements():
            modelled(name, report=lambda text: None)
        done = subprocess.run([ROOT / "bin/raven", "verify", "--list"], cwd=ROOT, stdout=subprocess.PIPE, text=True)
        problems = planned(done.stdout) + ([f"raven verify --list: status {done.returncode}"] if done.returncode else [])
        if problems:
            sys.exit("\n".join(problems))
        print(f"{len(requirements())} models left to verify:formal are in Raven's plan")
    elif sys.argv[1].endswith(".qnt"):
        modelled(sys.argv[1])
    else:
        proved(sys.argv[1])
```

## 11. Exact task contents

```toml
[tasks."verify:check-modes"]
description = "Reject private optimization modes, fault controls that ignore the shared switch, models that verify:formal no longer covers, and defects of the compiler wrapper, job limit and time budget"
depends = ["builds:prepare"]
run = [
  "python -B tests/check_modes/check.py",
  "python -B tests/check_modes/test_controls.py",
  "python -B scripts/formal_part.py --plan",
]
```

- `verify:formal`: command unchanged. Add the comment `# Four until Raven chooses the number from the machine.`
- `build:cli`: only `-o:none` becomes `-o:size` at the end of `run`.
- `test:release`: `run = "ODIN_CHECK_RELEASE=1 RAVEN_VERIFY_FRESH=1 mise run test"`

## 12. Acceptance tests

Expected values come from the interface of `odin`, from Raven's listing or from hand-written tables, not from the new code.

`tests/check_modes/test_compiler.py` (unittest) copies the wrapper to `T/scripts/compiler/odin` and `scripts/odin_paths.py` to `T/scripts`, with fake `T/bin/raven` and a fake compiler that record
their arguments as JSON and return a chosen status. T contains a space. Cases:

| Input | Expected |
|---|---|
| `version`, `check p`, `run p`, `build p` without `-out:` | compiler, same arguments |
| `test p -vet -out:x -define:ODIN_TEST_NAMES=a.b -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_RANDOM_SEED=7 -define:ODIN_TEST_INLINE=true` | Raven: `builds odin test p -vet -define:ODIN_TEST_INLINE=true -- -tests:a.b -threads:1 -seed:7` |
| `build p -vet -vet-packages:main -o:none -out:x` | compiler `check p -vet -vet-packages:main`, then Raven `builds odin build p -o:none -out:x` |
| the same, check returns 1 | status 1, Raven not started |
| `test p -vet-packages:main` | the check has `-no-entry-point` |
| package outside T; collection outside T | compiler only |
| `T/out`, a link to a copy tree outside T, then `T/out/odin/p`; the same link as a collection | compiler only |
| copy tree M outside T with a changed `odin/a` and a link `odin/p` to `T/odin/p`: `M/odin/p`, and `odin/p` with M as directory | compiler only |
| `L/odin/p` and `-collection:x=L/odin`, where `L` is a link to T | Raven, same arguments |
| `L/vendor/raven/cli` | compiler only |
| each of `-build-mode:test`, `-keep-executable`, `-export-dependencies:json`, `-overlay:x`, `-file`, `-warnings-as-errors` | compiler only |
| `build p -vet -warnings-as-errors -o:none -out:x` | compiler, same arguments; stderr is only what the compiler wrote |
| `vendor/raven/cli`; `CHECK_ODIN_DIRECT=1`; `bin/raven` missing | compiler only |
| Raven returns 1 or 7 | same status |
| Raven prints on stdout during `build` | stdout empty; during `test` it is kept |
| `RAVEN_TOOL_ODIN` unset, wrapper first on `PATH` | the fake compiler is found, no recursion |

Class `Formal` in `test_controls.py` gets `test_models` with a temporary root: a correct row passes; missing file, no row, skipped model, skipped replay,
999 of 1000 samples, 59 of 60 steps, other seed, other invariant, a replay minimum met only by the second configuration, a missing run,
too few runs, a `tested` name that no configuration selects, and `test` without `verify:formal` each raise `ValueError`. `test_plan` feeds a hand-written listing and expects one problem for a missing replay, one for
other numbers and none for a correct listing.

`tests/check_modes/check.py`: add `"build:cli": "the tool every check starts; it is not code under test"` to `ALLOWED_TASKS` and change `TEST_RELEASE_RUN`.
`tests/build_once/test_hop_graph.py`: expected export count becomes 0 everywhere; read the eight `rustAbc*Test` names and `min_runs` from `formal_parts.json`
and compare `min_runs` with the number of declared runs. In `test_parents_keep_their_own_work` (line 70) the only `quint replay` of `verify:code-editor` is gone,
so expect `scripts/formal_part.py odin/code_editor/code_editor.qnt` and `tests/code_editor/check.py` there, and that the row of this model has `replay` `odin/code_editor/replay`.
Keep all other assertions. They still hold: `verify:emcore-parity` keeps `odin test odin/lasso/replay`, and `replay:hop` keeps its `mktemp -d`,
the three stored traces and the rejected one.

No other test file was found that expects a removed command: `git grep` over the Python tests for the removed Quint, Lean and task texts
gave only `test_hop_graph.py` and `odin/widgets/check_test.py`; the test files beside the scripts of 8.4 were searched too. Before removing a step, search again for its label and counts.

**Mutation controls** (new rows in `MUTATION_PLANS`; they run only with `ODIN_CHECK_CONTROLS=1`):

| Label | File | Change | Test that must fail |
|---|---|---|---|
| `weaker-model` | `scripts/formal_part.py` | `config[name] >= need[name]` to `config[name] >= 0` | `Formal.test_models` |
| `second-config-replay` | `scripts/formal_part.py` | `not covers(have[0], row.get("replayed", {}))` to `not any(covers(c, row.get("replayed", {})) for c in have)` | `Formal.test_models` |
| `ignore-plan` | `scripts/formal_part.py` | `not in replays` to `in ()` | `Formal.test_plan` |
| `share-audited` | `scripts/compiler/odin` | `, "-warnings-as-errors"` to nothing | `Compiler.test_direct` |
| `share-mutants` | `scripts/compiler/odin` | `and inside(package) and` to `and` | `Compiler.test_outside` |
| `share-link-out` | `scripts/odin_paths.py` | `path.resolve().is_relative_to(root) and` to nothing | `Compiler.test_links` |
| `share-linked-mutant` | `scripts/odin_paths.py` | `and any(p.resolve() == root for p in (path, *path.parents))` to nothing | `Compiler.test_links` |
| `ignore-vet` | `scripts/compiler/odin` | `if code:` to `if False:` | `Compiler.test_vet` |

`verify_mutants` starts `test_controls.py` with a test name, so import class `Compiler` there from `test_compiler.py` (this also runs it in every ordinary `verify:check-modes`), and copy `test_compiler.py`,
`scripts/compiler/odin` (with its mode), `scripts/odin_paths.py` (if the runner does not copy it already) and an empty `scripts/formal_parts.json` into the private root. `test_models` must write its own table. Each mutant must
fail by an assertion, not by an error; the existing runner enforces this.

## 13. Implementation steps

Do the steps in order. After each, run only the named check.

1. `build:cli` to `-o:size`; `ALLOWED_TASKS` entry. In `scripts/build_once.py` start the build with `CHECK_ODIN_DIRECT=1` in its environment.
   Run `mise run build:cli`, `python -B tests/build_once/test_build_once.py`, `python -B tests/check_modes/check.py`.
2. `test:release` command and `TEST_RELEASE_RUN`. Run `python -B tests/check_modes/check.py`.
3. Add the comment to `verify:formal`. Keep `--jobs 4`.
4. Add `in_checkout` to `scripts/odin_paths.py`. Add `scripts/compiler/odin` and set its mode with `chmod 755`. Add `test_compiler.py`. Run it.
5. Add the `[env]` lines. Check `mise exec -- sh -c 'command -v odin; echo "$RAVEN_TOOL_ODIN"'`: the wrapper, then a path in the mise installation.
   Run `bin/raven verify odin/diagram_command` in a shell without mise, then `mise exec -- bin/raven verify --list odin/diagram_command`: all parts reused.
6. Run `mise run test:strip-window` twice. Second run: no compilation, same test counts. Record wall, CPU (`/usr/bin/time -l`) and load for both.
7. `check_jobs.test_binary`: add `keep=False`. If `keep` is false and `in_checkout(..., ROOT)` holds for the package and every `-collection:` directory
   (a relative path counts from the `cwd` option, if given), run once
   `[ROOT/"bin/raven", "builds", "odin", "test", package, "-thread-count:1", *flags, "--", "-threads:1", "-tests:..."]` under `limited(UNITS // 2 or 1)`.
   Turn `-define:ODIN_TEST_RANDOM_SEED=N` in `flags` into `-seed:N`. Omit `-tests:` for an empty list. Otherwise use today's code.
   In `tests/emaki_reading/controls.py` pass `keep=check_modes.controls()`, because `run_control` starts that file again. The caller tasks must depend on
   `build:cli` directly or through another task; add the dependency where it is missing.
   Extend `tests/check_jobs/test_pool.py`: a tree package gives one Raven command with run-time selection; a package outside `ROOT`, a linked package in a mutant tree, or `keep=True` gives today's two commands.
8. Add the guard, its table, tests and mutants (sections 10 and 12), first with the rows for `odin/strip/strip.qnt` and `odin/hop/session.qnt`. Set the new `verify:check-modes`.
   Run `mise run verify:check-modes`, then once with `ODIN_CHECK_CONTROLS=1`.
9. Edit `raven.json` (8.5) and run `bin/raven verify` for only the changed packages. All must pass before a script loses its run.
10. Apply 8.1 to 8.3 one task at a time: add the row, call `python -B scripts/formal_part.py MODEL` in the task, remove the lines, run the task. `depends` of `[tasks.test]` and task names do not change.
    With `replay:hop` and `verify:code-editor` update `test_hop_graph.py` and run `python -B tests/build_once/test_hop_graph.py`.
11. Apply 8.4 in the same way; in Python call `formal_part.modelled(path)`.
12. `test:workspace-host` (`mise.toml:2116-2160`): keep the three navigation exports and their controls. Remove the clipboard export and replay. For `workspace.qnt` export only
    `--match '^(captureReplies|permissionBeforeCancel)Test$'`, which is what `tests/workspace_replay.py` reads. Remove the inline count script, `raven quint replay` and the 100x60 replay;
    unset `RAVEN_RUNNER` with them. Rows: `workspace.qnt` with `replay` `odin/workspace_host/replay`, `replayed` 100/100/60, `min_runs` 44; `clipboard.qnt` with
    `odin/workspace_host/clipboard_replay`, `min_runs` 2. Keep the `StripReturn` proof (it is a joined file Raven does not see), the replay build and every probe and test.
13. `test:sprite-cache` (`odin/sprite_cache/check.py`): remove `strip/consumer` and `strip/example` from `odin_tests`; for `strip` only build the program
    (`odin build ... -build-mode:test`, same flags without `-keep-executable`) and register it in `BINARIES` for the GPU selection. The dropped runs remain in `test:strip-window`, which runs the same three packages in the same modes with the
    bad-memory failure. That task uses the default thread count, not one thread; if a package needs one thread, add the define there. Keep `strip+instr`.
    Do not copy the Lean vectors (about 76,000 lines) to the log; write their count.
    Update `odin/sprite_cache/test_check.py` in the same step; `test:sprite-cache` runs it first (`mise.toml:1771`). Each mode now has six suite
    programs: five `odin test` (library, library+instr, consumer, replay, strip+instr) and one `odin build -build-mode:test` (strip), plus one app build:
    - `test_eight_builds_...` becomes `test_six_builds_...`: 6 builds and 6 different outputs for each mode. Still 2 instrumented and 12 selected runs.
      Add: exactly one build for each mode has `-build-mode:test`, its target is `strip`, it starts nothing itself, and there are 5 runs without a selection.
    - `test_the_app_build_...`: `first` is `6 * len(modes)`. An app is a `build` without `-build-mode:test`; every other record is a suite program.
      Expect `(6 * len(modes), len(modes))`. The checks of outputs, linkage and kept programs do not change.
    - `test_a_changed_binary_is_not_reused`: change the files at 6 builds and 5 runs. With 8 and 8 it would never act and the test would fail.
    - `Recorder` already records a `build` without a run, so it needs no change. `GPU_TESTS` and its expected list stay as they are.
    Run `python -B odin/sprite_cache/test_check.py`, then `mise run test:sprite-cache`.
14. Measure tasks 12 and 13 alone and record load. If one still exceeds 300 s, name its largest step in the report. Do not reduce any count.
15. Run the package checks named in AGENTS.md for changed files, `mise run verify:rust-free`, `mise run verify:check-modes` with controls, then `mise run test` once. Report failures as failures.

If time ends early, steps 1 to 8 are the complete minimum; list the remaining rows.

## 14. Measurements

| What | Before | After | Load |
|---|---|---|---|
| Build `bin/raven` with `-o:size` | not measured | 20.2 s, 17.6 CPU s | 7-9 |
| `raven verify --list` | 9.5 s, 8.4 CPU s | 2.3-3.9 s, 2.4-2.8 CPU s | 7-9 |
| Traces for `workspace.qnt` | 44 traces: over 100 s (stopped), 92 CPU s; 174 s in a suite log | 2 traces: 28.6 s, 34.7 CPU s | 17 |
| `odin/sprite_cache` tests | 2.3 s, 2.7 CPU s | stored 1.6 s, 1.3 CPU s | 23 |
| `odin/rich_editor` tests | 7.3 s, 13.0 CPU s | stored 3.1 s, 5.6 CPU s | 23 |
| `odin/pdf_reader/replay` build | 0.7 s, 2.4 CPU s | first 3.2 s, stored 1.1 s, 0.9 CPU s | 23 |

Small programs gain CPU time, not wall time, and the first shared build is slower. In the `rich_editor` trial 9 to 10 tests failed with and without sharing under the flags
used there; the cause was not investigated. In suite log 30 the dropped strip runs took 50.3 s and 12.8 s.

Gate run 3 (2026-12-31, 1, 5 and 15 minute load 18, 29 and 33 just after it) took 2162 s with one failed task, `verify:video-source`. All 507 formal parts ran and none was reused, so this is
the time of a first run. Above 300 s: `verify:formal` 1016 s, `test:workspace-host` 324 s, `verify:space` 302 s. `test:sprite-cache` took 229 s.
The 30 minute budget was missed in this run. The time on an idle machine and the time of an unchanged second run are **not measured**.

## 15. Design review

| Finding | Result |
|---|---|
| 1. `inside` compares a resolved root with an unresolved path | Correct. Repaired with a stricter rule than proposed, because `resolve()` alone shares linked mutants (section 9) |
| 2. Step 13 breaks `odin/sprite_cache/test_check.py` | Correct. Step 13 and section 7 now include it. Building `odin/strip_window` with `-build-mode:test` and selecting one GPU test at run time was tried and passed |
| 3. `test_hop_graph.py:70` expects the removed replay | Correct. Section 12 replaces the expectation; 8.3 now names the rows |

## 16. Left open

- **Raven gaps** (report upstream, no vendor edit): replays of further configurations; `-vet-packages:` in the build key; a job count chosen from the machine;
  stored test programs that a caller can keep (`-build-mode:test`, `-keep-executable`); run-time compile sharing for `RAVEN_RUNNER` builds; seeds in `verify --list`.
  Because the listing has no seeds, `--plan` compares samples and steps and takes seeds from `raven.json`.
- Builds with `-warnings-as-errors` stay with the real compiler until Raven can store them and can keep its notices out of stderr (Raven gap).
- Private builds that remain: the five shell `suite()` functions (`mise.toml:2533-2790`) and about 30 scripts with `-build-mode:test`; programs built with dependency export;
  `odin run`; scripts that call `mise which odin` (`odin/media_playback`, `odin/editor_video`, `odin/video_source`, `odin/vim_status`, `tests/emaki_rest_media`, `tests/ffmpeg_fallback`,
  `tests/reading_session`). Most keep the program for a control. They still respect `check_jobs`, not Raven's slots.
- Seeds replayed in tasks: `test:video-pass`, workspace video, font catalog, machine 4242, viewer blocks. They stay until Raven replays further configurations.
- 117 models are simulated, not exhaustively checked. This is not changed here.
- `verify:formal` stays above 300 s when nothing is stored (1266 s and 726 s in logs 29 and 30). `verify:typeset` (263 s) and `verify:video-source` (256 s) are under the limit but close.
- The complete suite, the release suite and the 30 and 10 minute budgets are unverified.

**Gekko gaps:** none found; no Metal or platform code is touched.

**Duplicated code:** Emaki and Bukko each need the wrapper, `check_jobs.py`, `check_modes.py`, `fault_controls.py` and the model guard. They belong in Raven once stable. In Emaki,
78 check scripts have their own `run` helper and five tasks repeat `suite()`; merging them is a separate slice.


## 17. Implementation status

The guard covers 80 model paths, including the machine code generation entry. Native driver tests, the stored regressions that already had their own replay invocations, and trace consumers and rejection checks stay in place. The window and consumer steps in `verify:diagram-watch` retain their exact replay and allocation summaries. Their separate untraced simulations now run under Raven. Workspace keeps the navigation traces and two tamper baselines. Sprite cache keeps its random trace inventory, witnesses, reference cases and GPU comparisons.

The wrapper preserves scoped vet on Odin test compilations because a separate `odin check` excludes test-only source. Those compilations go through Raven without reuse. Scoped application builds can use the separate vet pass and share compilation. Kept test binaries, dependency exports, private or linked mutant trees and commands using the compiler by absolute path remain open for additional sharing. Release verification requests fresh formal results. Formal verification uses four jobs until the pinned Raven can select the count from the machine.

The focused plan check and its controls passed. The larger formal-configuration run passed 52 parts. Both `test:strip-window` runs passed all 95 tests. They took 23.37 s wall and 9.08 CPU s at load 19.70, and 15.03 s wall and 6.64 CPU s at load 20.13. Raven planned to reuse all eight diagram-command parts with its toolchain resolved both through mise and directly.

| Focused check | Wall time | CPU time | Initial load | Result |
|---|---:|---:|---:|---|
| Workspace host task | 493.78 s (509.44 s with dependencies) | 203.66 s with dependencies | 22.35 | Passed. The 131-test native suite took 120.34 s. Sampling showed Gekko text hit testing and CoreText dominating the sampled main thread. The 80-test consumer suite took 48.04 s. |
| Sprite cache task | 327.53 s (327.67 s with dependencies) | 118.96 s with dependencies | 39.88 | Passed. The two nine-pass benchmarks took roughly 130 s together, including compilation. |
| Sprite command harness | 45.03 s before, 0.74 s with a small source fixture | 25.79 s before, 0.24 s after | 14.47 before, 40.18 after | Passed. The fixture exercises the real digest and adds a changed-source rejection test. The full sprite task timing above includes the earlier harness. |
| Formal changes to model settings | 211.73 s | 465.21 s | 21.60 | 52 parts passed. |
| Formal checks for diagram command, workspace, machine and widgets | 617.83 s | 291.47 s | 32.46 | 24 parts passed. The workspace model took 558.6 s, including simulation and the 44 directed scenarios. |
| Final `verify:check-modes` | 40.60 s | 13.61 s | 40.79 | Passed, with 80 guarded model paths in the plan. |

### Gate run 3 correction

The compiler wrapper sends builds and tests with `-warnings-as-errors` directly to Odin. This preserves the compiler diagnostics that the video audits check. These invocations give up Raven's compile slot. Raven already compiled them every time because it could not identify the flag's inputs. The audits and checks retain their original diagnostic requirements.

| Focused check | Wall time | CPU time | Initial 1-minute load | Result |
|---|---:|---:|---:|---|
| Compiler routing regression before the fix | 9.21 s | 3.18 s | 26.96 | Exit 1 as expected. The audited build failed both the routing and empty-stderr assertions. The test invocation also reached Raven. |
| Compiler routing regression after the fix | 7.17 s | 3.32 s | 26.85 | All five tests passed. |
| Prebuild type check after the fix | 4.13 s | 2.21 s | 27.66 | Passed. Zero changed Odin packages. |
| `verify:check-modes` with controls | 36.22 s | 22.09 s | 28.17 | Passed. All 14 harness controls detected, including `share-audited`. |
| `verify:video-source` | 140.97 s | 138.17 s | 23.98 | Passed. The shared-command audit replayed 9 directed and 200 random traces. The final region regressions passed. |
| `test:video-pass` | 41.04 s | 32.59 s | 23.98 | Passed, including 30 native tests. This mise task does not invoke `odin/video_pass/gates.py`. |

The two video tasks ran concurrently in ordinary mode with optional fault controls omitted. The complete logs are recorded in the implementation notes.

Gate run 3 failed `verify:video-source` before the wrapper correction and took 2162 s under load, exceeding the 30-minute budget in that run. `verify:formal` took 1016 s with 507 parts run and zero reused. `test:workspace-host` took 324 s and `verify:space` took 302 s at a load of about 30. The idle, unchanged-suite and release measurements remain open. The independent gate owns the next complete suite run. Its stated production Odin change requirement remains open because this correction and the approved slice change check tooling.
