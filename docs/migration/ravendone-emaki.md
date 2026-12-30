# Emaki on the raven commands, without `.raven`

Formal verification passed at gate attempt 2 on the earlier pins. The full suite and formal verification remain open on base `486311be` with Raven `26b6bd4` and Gekko `e8aa78c`.
The original audit used base `4420d85c` and Raven `a3db4be` (Quint 0.35.0, Veil 2.0). Reference texts are in
`vendor/raven`: README (Verify a project, Check a Quint model, Update a project with a coding agent) and
`docs/migration/raven-{veil,init,native,verify,direct-output}.md`. P1 to P12 below are the patterns of
raven-native.md section 10. There is no Rust reference for this slice. The reference is what the tasks check
at the base commit.

## 1. Verified gap

| Gap | Evidence at the base commit |
| --- | --- |
| No task that needs Raven can start | `mise.toml:445`, `:450` call `vendor/raven/cli/build_paths.py`, and `:457`, `:476` hash it as a build input. The pinned Raven has no such file |
| Other uses of deleted helpers | the search U1 in section 6. `codegen.py`, `shrink.py`, `audit_axioms.py` and the `active_home` import are used as well |
| Setup cannot finish in a fresh clone | `scripts/raven-setup.py:10` links `lean-odin/{audit_axioms.py,bindings.py}`, which no longer exist |
| The first binary is built inside the link | `mise.toml:476` builds `.raven/raven`. 1112 tracked files outside vendor contain `.raven`; 230 of them are no Markdown (173 Python, 38 Odin, 12 shell, 3 Lean, 2 Quint, `mise.toml`, `.gitignore`) |
| No task covers all formal files | `verify` and the first step of `test` run only the four starter steps on the demo model. `raven verify --list` finds 492 parts |
| One product check needs Java | `odin/document/check.py:49-59` (TLC on `history.qnt`). The other two uses are for the demo: `mise.toml:430`, `tests/stage3_quint_connect.py:67-68` |
| The same formal work is written out per task | 240 lines of `mise.toml` have one of the four shapes of rule T4: 87 proofs, 69 model typechecks, 61 replays of 100 random traces, 23 simulations |

The list in raven-native.md is from an older commit. Lines have moved, but U1 finds no other file except `.ign/ign-files.json`.

Measured in a scratch clone during the design, without a `.raven` link and with an unoptimized `raven`:

- `raven veil install --check`: ready. `raven init` in the clone, after the two `.gitignore` lines are gone, creates
  `quint-odin/` and no link. With the lines still there it creates both links.
- With the demo removed and the `raven.json` of section 5: 498 parts, 27 skipped, 0 unresolved. At the base commit 26 entries are unresolved.
- All 20 replays of checked-in traces pass. So do the replays configured in section 5 that were run: `window_replay`,
  both of `video_pass`, `clipboard_replay`, `navigation_replay` with its three models, `wake_replay`, `lasso_retained` and `video/replay`.
- No model, proof or replay failed. The parts that ran are 101 builds, 88 of 117 models, 67 of 132 proofs, 3 definitions, 34 replays,
  the Veil check and the codegen check. The rest was cut off by a time limit and **has not been run yet**.
  This includes both replays that need `-collection:emaki=odin`: one failed to build before the flag was in `raven.json`, and the build was not repeated.
- Time with a load of 40 to 48 on 10 cores: about 40 s for a proof and 25 s for a model. In a quieter phase 8 to 20 s and 3 to 15 s.

## 2. User journey

```text
git clone --recurse-submodules URL && cd emaki
mise trust && mise install
mise run build:cli          # builds bin/raven, no link
bin/raven veil install      # once per machine
mise run verify:formal      # all models, proofs, generated files and replays
bin/raven verify odin/hop   # only one package while working on it
mise run test
```

`bin/raven home` prints the output directory. An older checkout runs `bin/raven builds unlink` once, after removing the
links of the old setup script (section 8, step 9).

## 3. Invariants

1. **Nothing is lost.** Every model, proof, generated file, replay and trace of the base commit that is not demo is a part of
   `raven verify --list`, or is under `skip` with the task that checks it. A native test, mutation control, coverage count,
   recorded answer or exported oracle leaves no task.
2. **One lookup.** The output directory comes from the `raven` command: `RAVEN_OUTPUT_DIR` in a child of raven,
   `raven home --create` elsewhere. No script computes it, and none falls back to `.raven`. A check that must not write before it accepts a
   checkout uses the two read-only lookups `raven home` and `raven builds path`, never `--create`.
3. **Names stay separate.** `.raven/X` becomes `<output>/X` with the same `X`. A name that was private because of the working
   directory gets a process id or a random part (rule O).
4. **A staged tree never writes outside its run.** Raven started in a copied tree has `RAVEN_BUILD_ROOT` set to a directory of the
   private run. Without it Raven would create a directory for that temporary path in the user's build root.
5. **Consumers.** Files that other repositories call (section 7) keep their path, arguments and result, also when the consumer
   still has its own `.raven`.
6. **A verdict is reported, never adjusted.** No proof, bound or invariant changes in this slice. One model is corrected: `odin/document_pdf/host.qnt`
   answered `no_frame` to input before the first document, where the panel and its documented error answer `disagree`. Random replay reached this case for the first time (section 13).

No new Lean or Quint is needed: the slice adds no state machine and no arithmetic. The existing models and proofs are its subject.

## 4. Boundaries and interfaces

No Odin package is added and no import between packages changes. No public API changes.

**`scripts/raven_home.py`** (new) is the one place for Python:

```python
ROOT: Path                      # this checkout
def raven(checkout=ROOT) -> Path
    # checkout/bin/raven if executable, else ROOT/bin/raven, else shutil.which("raven");
    # otherwise ValueError("raven not found; run mise run build:cli")
def output_dir(checkout=ROOT, env=None) -> Path
    # `raven home --create --project checkout`, resolved. ValueError with raven's stderr unless
    # it exits 0 and prints exactly one absolute path of a directory.
def active_dir(checkout=ROOT, env=None) -> Path
    # `raven home --project checkout`, without --create. Read only. Same checks on the text; the directory may be missing.
def configured_dir(checkout=ROOT, env=None) -> Path
    # `raven builds path --project checkout`. Read only. Same checks on the text; the directory may be missing.
```

`output_dir` is the only one that writes. Run in the design with a private project and build root: `home` and `builds path` leave the tree
unchanged and print the same path when there is no `.raven`, also while the directory is missing. `home` prints the target of a wrong link and the path of a
local `.raven` directory, and exits 1 for a dangling link. `RAVEN_OUTPUT_DIR` in the environment does not change its answer.

It does not read `RAVEN_OUTPUT_DIR`. An inherited value would make two checkouts share output when a driver of this repository runs
below a task of a consumer. Importing the module runs nothing. Failure path: `ValueError`, which the drivers already
report as a refused setup. All calls have the timeout of `scripts/check_jobs.py`.

**Shell**: `out=$(bin/raven home --create)`, quoted at each use. `scripts/raven_home.sh` goes; it has three callers.

**Odin tests**: `os.get_env("RAVEN_OUTPUT_DIR")`; when it is empty, the system's temporary directory. So a plain `odin test` works,
also in a consumer. Each test package has its own small procedure, because the mutation drivers copy single packages into staged trees
and a shared package would be missing there.

```odin
// Raven names its output directory for the programs it starts. A plain `odin test` uses the system's one.
// Resolved, because the no-follow file code under test refuses a link at any depth.
test_root :: proc() -> string {
	dir := os.get_env("RAVEN_OUTPUT_DIR", context.temp_allocator)
	if dir == "" {
		system, err := os.temp_directory(context.temp_allocator)
		if err != nil {return ""}
		dir = system
	}
	root, err := os.get_absolute_path(dir, context.temp_allocator)
	return "" if err != nil else root
}
```

Ownership: the text belongs to the temporary allocator of the test. An empty result must fail the test, not continue in the working
directory. Built and run in the design: a link in `RAVEN_OUTPUT_DIR` is resolved, and without the variable the temporary directory is used.

**Production Odin**: only `SMOKE_FIXTURE_PATH` in `odin/drawing_window/smoke.odin:30` changes, to
`"drawing-window-smoke/fixture.json"`. It is relative to the private working directory that `tests/codec_oracle/window.py` creates,
so it needs no lookup. `run.odin:8` and `window.py:13` follow. The literal comparison at `smoke.odin:535` and `run.odin:89` stays.

## 5. `raven.json` and the tasks

### `raven.json`

Reasons are written out in the file. `T` is the task or driver that checks the file today; the implementer confirms each with `git grep`.

| Key | Entries |
| --- | --- |
| `models` | `odin/document/history.qnt`: `{"verify": ["safe"]}` |
| `models` with `runs`, a regular expression in place of all runs | `odin/protocol/protocol.qnt`: `_run$`, because `nl5`, `nl10` and `nl40` are fragments without `init`. `odin/rich_codec/codec.qnt`: `_run$`, and as a second entry `_refusal$`. `odin/window_commands/commands.qnt`: the seven runs that can be replayed by name, and as a second entry `_run$`, which checks all eight. A replay uses the first entry only; `duplicate_key_run` opens a live window again, which the runner refuses |
| `replays` (model beside the runner unless given) | `odin/pdf_bridge/window_replay`: `window.qnt`; `odin/video_pass/decisions/ownership_replay`: `ownership.qnt`; `odin/video_pass/decisions/replay`: `disposition.qnt`; `odin/workspace_host/{clipboard_replay: clipboard.qnt, replay: workspace.qnt, wake_replay: wake.qnt}`; `odin/workspace_host/navigation_replay`: `reading/pair.qnt`, `reading/embed.qnt`, `diagram_pane/fit.qnt`; `tests/lasso_retained`: `odin/lasso/retained.qnt`; `tests/workspace_host/video/replay`: `odin/workspace_host/video/mount.qnt` |
| `replays` with `"flags": ["-collection:emaki=odin"]` | `tests/pdf_embed/replay`: `odin/pdf_embed/embed.qnt`; `tests/document_pdf/replay`: `odin/document_pdf/host.qnt` |
| `replays` with `"-define:TERMINAL_TRACK_IMAGES=true"` | `odin/terminal/emphasis/replay`: `odin/terminal/emphasis/cache.qnt` |
| `traces` | `odin/lasso/tests/immediate.itf.json`, `odin/strip/tests/basic.itf.json`, `odin/strip_controller/tests`, `odin/strip_gesture/tests`: the `replay` beside `tests`; `tests/typeset/traces/prepare.itf.json`: `odin/typeset/replay` |
| `skip`: altered on purpose, T expects the mismatch | `odin/hop/tests/altered-{selection,rust-jump,rust-narrowed}.itf.json`, `odin/lasso/tests/altered-selection.itf.json`, `odin/strip/tests/altered-camera.itf.json`, `odin/strip_gesture/tests/altered-camera.itf.json`, `odin/strip_layout/tests/altered-divider.itf.json`, `tests/regression/mac-hop-caret-mutant.itf.json`, `tests/typeset/traces/{prepare-altered-phase,grammar-depth-altered}.itf.json` |
| `skip`: replayed by an `odin test` or a staged driver | `tests/typeset/traces/grammar-depth.itf.json`, `odin/vim_status/tests`, `odin/video_source/region/tests/skip.itf.json`, `tests/catalog-view/hidden-replace.itf.json` |
| `skip`: no program in the checkout | `tests/catalog-view/replay` (its `main` appears only when `check.py` stages it), `tests/ffmpeg_source/replay` (`check.py` generates the decoders in a private copy) |
| `skip`: replay needs values of the build | `odin/text_cache/replay`: `cache.qnt` holds zero as a placeholder for two charges. `verify:text-cache` writes the measured charges into a private copy and replays that. Model and proof stay in the plan |
| `skip`: Lean programs with imports from other roots | `tests/core_oracle/{Oracle,HopDecorOracle}.lean`, `tests/{document,history,mac_offsets}_oracle/Oracle.lean` |
| `skip`: Lean fragment checked in its compilation unit | `odin/workspace_host/proofs/StripReturn.lean`: `test:workspace-host` concatenates it after `Workspace.lean` and proves the resulting file |

The directory entries cover driver-owned replay directories and the Vim status trace corpus. Every Vim status trace is loaded by `replay_test.odin`.

### `verify:formal`, exactly

```toml
[tasks."verify:formal"]
description = "Check every model, proof, generated file and replay that Raven finds; raven.json holds what discovery cannot place"
depends = ["builds:prepare"]
run = "bin/raven verify --jobs 4"
```

It is added to `[tasks.test] depends`. Only one part uses Veil, so four jobs are never two exhaustive searches.

### Bootstrap

```toml
[tasks."raven:checkout"]
run = "git submodule update --init -- vendor/raven"

[tasks."build:cli"]
depends = ["raven:checkout"]
# run: the present build_once call with --out bin/raven --install, `odin build vendor/raven/cli -o:none -out:{out}`,
# and in sources and --input every pattern (16 at Raven 26b6bd4) of `[tasks."build:raven"] sources` in vendor/raven/mise.toml, each below vendor/raven/

[tasks."builds:prepare"]
depends = ["build:cli"]
run = "bin/raven init"          # the output directory and quint-odin/; no link

[tasks."builds:migrate"]
depends = ["build:cli"]
run = "bin/raven builds migrate"

[tasks."build:port-raven"]
depends = ["builds:prepare"]    # name kept for the tasks that depend on it; builds nothing itself
```

The programs under `odin/machine/replay`, `tests/document_pdf/replay`, `tests/pdf_embed/replay` and `tests/ffmpeg_source/replay` import the root `quint-odin`; the
generator writes that path, so `raven init` is needed. All others import `vendor/raven/quint-odin`. No program mixes the two; keep it so.

### Tasks that lose their content

The base 486311be has already removed these names together with the demo. The branch does not define them again, and the gate compares with
that base, so no `allowRemovedTasks` is needed.

| Task | State | Covered by |
| --- | --- | --- |
| `verify`, `prove`, `replay`, `model` | removed by the base | they checked only the demo model and proof |
| `test:itf`, `test:quint` | removed by the base | tests of Raven's own decoder and generator, which run in Raven's repository; `codegen odin/machine/replay/raven.model.json` covers our use |
| `verify:lean` | removed by the base | `bin/raven lean prove FILE`; every proof is a part of `verify:formal` |
| `run` | removed by the base | ran the demo only |
| `build` | `depends = ["build:mac"]`, as in the base | builds the Emaki application; the Raven CLI is `build:cli` |

`[tasks.test] run` keeps `verify:space`, `verify:reader-guard` and `tests/test_catalog_timeout.py`. The starter `raven verify`, `tests/build_paths.py`,
`tests/negative.py` and the eight IR steps on the two examples go with the demo.

## 6. Which files change: the rules

Run each search again before and after. Exclude `vendor` in all of them.

**U1, deleted helpers** (must be empty at the end, apart from Markdown):

```text
git grep -n -E 'build_paths|audit_axioms|lean-odin/bindings\.py|codegen\.py|shrink\.py|run_dir\.py|raven-setup|raven_home\.sh' -- ':!vendor' ':!*.md'
```

**U2, the link** (the files that change are its result at the base commit, 230):

```text
git grep -l -F '.raven' -- ':!vendor' ':!*.md'
```

**T, `mise.toml`**

1. `.raven/raven` becomes `bin/raven`, also in `shell`.
2. `.raven/X` becomes `"$RAVEN_OUTPUT_DIR/X"`, and `mktemp -d .raven/X.XXXXXXXX` becomes `mktemp -d "$RAVEN_OUTPUT_DIR/X.XXXXXXXX"`. Remove `mkdir -p .raven`.
   Inside `'single quotes'` change to double quotes, so that `{test}` stays literal and the variable expands. Exception: a path in the Python text of a
   `python -c "..."` line (`smoke:mac`, `smoke:mac-vim`, `smoke:mac-hop`, `smoke:diagram-window`) would end the outer quotes. There write
   `import os, subprocess; subprocess.run([os.environ['RAVEN_OUTPUT_DIR'] + '/emaki-check', ...])`.
3. A task that uses rule 2 and has no `shell` gets `shell = "bin/raven builds run -- sh -e -c"`. In a list every entry is a separate child with a
   separate `RAVEN_RUN_DIR`, so names shared between entries stay in `RAVEN_OUTPUT_DIR`.
4. Delete a line only if it has one of these exact shapes and the file is a part of `raven verify --list`:

   | Line | Part that covers it |
   | --- | --- |
   | `raven lean prove F` | `proof F` |
   | `raven quint check M` | `model M` (its first step) |
   | `RAVEN_RUNNER=R raven quint test M safe 100 60 12345` | `model M (simulate 1000x60…)` and `replay R (M)`: also 100 traces, 60 steps, seed 12345 |
   | `quint run M --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust` | `model M (simulate 1000x60…)` |

   Resolve `$p`, `$q`, `$model` and `$h` before comparing. **Keep** other seeds, steps and counts, loops, directed `quint test … --out-itf` (their traces feed counts and
   mutation controls), every `odin build|test`, and a `raven lean prove` that a later line of the same task needs for its `.olean`.
5. A task left with no command gets `depends = ["verify:formal"]`, plus its former dependencies.
6. Remove `java` from `[tools]` once U3 is empty.

**U3, Java:** `git grep -n -E 'backend[= ",]+(tlc|apalache)|apalache-mc |^java' -- mise.toml '*.py' '*.sh' ':!vendor'`

**P, Python** (including the scripts below `.riela/workflows`, since tasks and tests call several of them)

1. `".raven/raven"`, `ROOT / ".raven/raven"`, `ROOT / ".raven" / "raven"` become `raven_home.raven()`; in an argument list `str(...)`.
   So does the same path built from a variable for the link (`RAVEN / "raven"`, `self.home / "raven"`, `admitted / "raven"`): search `git grep -n -F '/ "raven"' -- '*.py'`.
2. `ROOT / ".raven"`, `Path(".raven")` and `dir=".raven"` become `raven_home.output_dir()`. `.raven/X` in a string, also in `-out:.raven/X`, becomes a path below it.
   A module that others import or that a consumer loads makes the lookup inside a function, not at import.
3. `from build_paths import active_home` and `active_home(D)` become `raven_home.output_dir(D)`; `--print-path` becomes `configured_dir`.
4. P5: `[raven, "lean", "audit-file", "axioms"|"defs", F]`. P6: `[raven, "quint", "codegen"|"check-codegen", M]`. P7 and P8: `[raven, "quint", "shrink", T, N, "--runner", B]`.
5. Staged trees: no `.raven` directory or link in the copy. Every raven command with the copy as working directory gets `RAVEN_BUILD_ROOT=<private run>/raven`.
   `raven_env` in `tests/reading_session/owned_scratch.py` already does this.
6. Drop `lean-odin`, `proofs`, `specs`, `replay` and `ir` from the lists of root directories that drivers link, copy or hash (search
   `git grep -n -E '"(lean-odin|proofs|specs|replay|ir)"|'"'lean-odin'"' -- '*.py'`; package directories of the same name stay). Raven carries its audit program itself.
7. Parsers of `ITF directory` (`scripts/checkout_simulation.py:54`, `odin/page_catalog/check.py:732`) accept an absolute path that can hold spaces. `(\S+)` is wrong there.
8. Messages and docstrings say "the output directory (`raven home`)".
9. The output directory is not below the checkout. Look at each hit of
   `git grep -n -E 'relative_to\(ROOT\)|relpath\(|name [!=]= "\.raven"|RAVEN\.resolve\(\)' -- '*.py' ':!vendor'` whose path is an output:
   - `tests/silent_editor/check.py:251`, `tests/viewer_source/check.py:533`: `relative_to(ROOT)` would raise `ValueError`; print the absolute log path.
   - `tests/workspace_host/video/check.py:384`: drop the line, `run` stays absolute.
   - `tests/catalog-view/check.py:1761-1782`, `:1882-1886`: the layout `<root>/.raven/<run>/replay` cannot occur any more. Remove that branch; every staged driver is in the mirror
     layout `x/y/replay`, depth 3, which the check already uses today when the link points outside the checkout. The refusals in `test_gate.py` stay.
   - `odin/sprite_cache/check.py:275`: `relpath` stays correct, because both ends are resolved.

**S, shell:** the 12 scripts take `out=$(bin/raven home --create)` and `"$out/X"`. `visibility_check.sh` needs more, see the special cases.

**Generated Odin sources (P and S):** a relative import must resolve inside its own staged tree, never through the position of the output directory in the checkout. Search:
`git grep -n -E 'import [a-z_ ]*"(\.\./)+(odin|vendor)/' -- '*.py' '*.sh' ':!vendor'`. Checked one by one: only `visibility_check.sh:46` depends on the position. `pdf_bridge`, `space`, `space_editor` and `space_paint`
`controls.py` and `tests/ffmpeg_source/check.py:415` import from a mirror that holds its own `odin` and `vendor`; the line in `tests/drawing-layout/check.py` only compares source text.

**O, Odin:** a comment that names a command gets `-out:"$(raven home --create)/X"` or loses the option. A path used at run time goes through `test_root`. In the search
`git grep -n -F '".raven' -- '*.odin'` these are `examples/rich_editor/main_test.odin`, `odin/diagram_view/bench_interleave/main_test.odin`, `odin/diagram_window/file_test.odin`,
`odin/document_file/file_test.odin`, `odin/drawing_window/sandbox_test.odin`, `odin/mac/file_test.odin`, `odin/window_commands/cli/main_test.odin`; and, with a format string,
three files in `odin/video_pass`. `window_commands` uses a fixed name: add the process id. The others already have a process id or a random part.
References to the old baseline in comments (`.raven/emaki-baseline/...`) become "the Lean baseline of commit 6937479".

**D, documents:** README, AGENTS.md, `ODIN-MIGRATION.md`, `ODIN-PACKAGES.md`, `.agents/skills/odin-package-design/SKILL.md` and the Raven skills below `.claude` and `.codex`.
Copy `raven-ir`, `raven-lean`, `raven-quint` and `scripts/deps.py` (P12) from `vendor/raven`, after checking with `diff` that no Emaki text is lost.
All other Markdown and the prompts below `.riela` are records of finished work and stay unchanged.

### Special cases

- `odin/document/check.py`: remove `checker_endpoint` and the step `quint-verify`, also as argument in `mise.toml:501`, which becomes `check.py guards`. The part `check odin/document/history.qnt (safe: veil)` replaces it.
- `odin/format/oracle/visibility_check.sh` (`mise.toml:1640`): the probes are generated two levels below the checkout and import `../../../odin/format` (lines 13-19, 46). In the output directory that path does not exist.
  `write_probe` writes `import format "emaki:format"`, `check_probe` runs `odin check "$1" -collection:emaki="$PWD/odin"`, and the comment about the two levels goes. Run in the design on a copy with the work
  directory outside the checkout and a space in its path: with the old import the control probe fails, with the new one the script prints `visibility_check: ok`.
- `odin/media_playback/check.py` `admit_placement` must not write, also when it accepts. It calls `configured_dir(repo, env)` and `active_dir(repo, env)`, never `output_dir`. It turns their `ValueError` into
  `PlacementError`, requires that both paths are existing directories and `samefile`, and returns the resolved one. The lookup of the slot goes, because `raven home` already follows an old link.
  A missing directory is refused with the hint `mise run builds:prepare`. `Gate.environment` no longer builds a missing Raven into the output directory; it uses `raven_home.raven(REPO)`.
  `tests/ffmpeg_source/check.py` `admit` shares the function and checks that `raven_home.raven(REPO)` is executable in place of `admitted / "raven"`; a `ValueError` is a refusal there too.
- `odin/media_playback/check_placement_test.py` and `tests/ffmpeg_source/check_placement_test.py`: the synthetic checkout gets a copy of the real `bin/raven` where the test is about settings and links (the copy ran in the design without a
  `vendor` directory and with an empty environment, and did not call `python3`), and a stub `bin/raven` where the test needs a wrong answer. `raven_home.py` joins the copied files. `snapshot(self.base) == before` stays in every refusal.

  | Case today | Case afterwards |
  | --- | --- |
  | wrong local directory, wrong link, dangling link, invalid settings | unchanged, with the real binary: another path from `raven home`, or exit 1 |
  | missing slot (output directory exists, no `.raven`) | this is now the normal state and must be **admitted** |
  | none | output directory missing and no `.raven`: refused, and the directory is still missing. This case fails if admission uses `--create` |
  | failed lookup with plausible output; stale active home | stub that exits 1 for `home` or for `builds path`; stub that prints two different directories |
  | ffmpeg: `raven` not executable, missing, or a directory | the same three for `bin/raven`, with no other `raven` in `PATH` |
  | ffmpeg: drift under the private HOME | stub that answers by `HOME` |

- `scripts/run_riela_codex.py`, `riela_codex.py`, `riela_codex_followup.py` and `test_riela_codex.py` work on checkouts of **other** repositories that can still have the link. They keep
  reading a link, ask `raven builds path --project D` for the destination, and accept a managed checkout without a link. The lookup runs in the private probe directory when one has been allocated.
  The generated parity gate uses the output passed to a Raven child or asks the target project's CLI for its output. Continuation looks up the project in its current working directory.
- `tests/reading_session/owned_scratch.py` `link_problem`: Bukko calls it (`tests/epub_handoff/check.py:278`). Keep the signature and the check of an existing link. Without a link the answer is `None`
  only if the private root contains a directory `<project name>-<16 hex digits>`, otherwise a text as today.
- `verify:paint-pixels` depends on `build:cli`. Its two staged builds each write the binary and dependency manifest under that stage's artifact directory.
- `tests/build_once`: `TASKS` has one build. The fake project gets a file for each pattern of `sources`. A test compares `sources` and `--input` with `build:raven` of the pinned Raven, so that a new pin cannot leave a pattern out. `test_hop_graph.py` expects one directed export and no proof or seeded replay in
  `mise.toml`, and asserts that `verify:formal` is in the closure of `test`.
- `tests/suite_tasks/check.py` checks that the migrated graph still reaches all tasks required by `test`.

### The demo that goes

The owner approved it. A search for each path outside the demo itself, vendor, Markdown, `.ign` and the `docs/migration/*.tsv` tables found only the lines given here. Repeat it at the end.

| Path | Uses outside the demo |
| --- | --- |
| `src`, `counter`, `lean-odin/lean.odin`, `replay/main.odin`, `specs`, `examples/counter_declarative`, `examples/kv_lease` | only the `mise.toml` lines that go |
| `proofs/Verified.lean` | `mise.toml:435` (default argument). Other hits are package files of the same name |
| `examples/gate_controller`, `examples/fixed_arrays` | `mise.toml:400-407` |
| `tests/negative.py`, `tests/stage2_itf.py`, `tests/stage3_quint_connect.py`, `tests/build_paths.py` | `mise.toml:398`, `:399`, `:413`, `:418` |
| `tests/tamper_kv.py`, `tests/_port_base_common.py`, `tests/itf`, `tests/codegen_negative`, `tests/parity_native` | none |
| `tests/regression/{counter_cap_mutant,gate_*,kv_keep_expired_mutant,rate_limiter_*}.itf.json` | none |
| `scripts/raven-setup.py` | `mise.toml:440` |
| `scripts/raven_home.sh` | three oracle scripts, changed by rule S |

Except for the five Python drivers and `raven-setup.py` these files are byte-equal to `vendor/raven`. The drivers are older versions of the files there. Remove the entries in `.ign/ign-files.json` too.
From `.gitignore` go `.raven`, `_apalache-out` and the block "Compatibility paths".

### Guard: `tests/raven_output/check.py` and the task `verify:raven-output`

It fails when a tracked file outside vendor matches U1, or contains `.raven` as a path. Markdown is checked only for the documents of rule D, where a line may name `.raven` only
together with `raven builds unlink`. Python, shell, TOML, Odin and `.gitignore` are checked completely. A small table in the file lists exceptions with a reason each: the four `riela_codex` files,
`owned_scratch.py` and its test, exclusion lists such as `.agents/odin-safety/check.py:20`, and the check itself. An exception without a match is an error. The task joins `[tasks.test] depends`.

### Lean and the linker in isolated drivers

A driver gives the Lean compiler to its children with `lean_tools.pin`: `RAVEN_TOOL_LEAN` names it and Lean's `bin` stays off `PATH`, because that
directory also holds a `clang`, which would link our programs. The driver calls Lean by the path in `RAVEN_TOOL_LEAN`, not by name.
Without that directory the linker's `clang` can be a mise shim. A driver that also changes HOME loses the user's trust in `mise.toml`, and the shim
then refuses to start. Such a driver sets `MISE_TRUSTED_CONFIG_PATHS` to the checkout for its children.

## 7. Consumers

Read only; none of them is edited.

| Consumer | Calls | Must change with the new pin |
| --- | --- | --- |
| bukko | `odin/pdf_source` with its proof, model, replay and `replay/controls.py` (`mise.toml:1211-1230`), `tests/macos_activation/foreground.py`, `tests/reading_session/owned_scratch.py` | nothing for these: paths, arguments and results stay. Its own Raven pin is a separate step |
| noko | imports of Odin packages, and `deps.py` options that name them | nothing |
| nodetto-app | reads `odin/diagram/proofs/Geometry.lean` and copies `odin/diagram*` | nothing |

No consumer calls a task, `.raven` or a helper script of this repository. The implementer runs the three searches again and records them in the notes.

## 8. Implementation order

Work in this order; run the type check of the brief after each step that touches Odin.

1. Save `raven verify --list`, the output of U1, U2 and U3 and the parsed `mise.toml` of the base commit in the notes. `raven veil install --check` must say `ready`; otherwise stop and report.
2. Bootstrap tasks, `scripts/raven_home.py`, `tests/build_once`. Check: `mise run builds:prepare`, then `mise run verify:build-once`.
3. Delete the demo, one group of the table at a time with its search. Task names as in section 5.
4. `raven.json` and `verify:formal`. `bin/raven verify --list` must exit 0 with `0 unresolved`. Compare with the list of step 1: a part may be missing only if it is demo or under `skip`.
5. Rule T by a throwaway script in `$TMPDIR` that prints every deleted line with its part. Review that output and put it into the notes. Then rule S.
6. Rule P: first items 1 to 3 by the same means, then items 4 to 8 and the special cases by hand. After each driver compile it with `python3 -B -m py_compile` into `$TMPDIR` and run its unit tests.
7. Rule O and the smoke path.
8. Guard check, then rule D with the "fewer runs" block below.
9. In this checkout: remove the links `ir`, `quint-odin` and `lean-odin/*`, run `bin/raven builds unlink`, then `mise run builds:prepare`. `raven home` must print the same directory as before; it did in the design
   (`raven builds path` equals the target of the link). README gets these lines for existing checkouts.
10. Acceptance tests of section 9, then the notes of section 10.

AGENTS.md gets this block, and its sentences about `.raven` name `raven home`:

```text
## Fewer runs

- While coding: `odin check` and the tests of the changed package.
- Part finished: `raven verify PACKAGE`, only the models and proofs of that part.
- Review: read the logs. Repeat only what is missing, failed or outdated.
- Same inputs, options and Raven commit already passed: reuse the result.
- Complete test suite: once, before the merge.
- At most two exhaustive searches at a time, three minutes each. No verdict is never a pass.
```

## 9. Acceptance tests

| Test | Expectation and where it comes from |
| --- | --- |
| A1 fresh clone in `$TMPDIR`, `RAVEN_BUILD_ROOT` private, commands of section 2 up to `raven verify --list` | exit 0; no `.raven` and no `_apalache-out`; `git status --short` empty |
| A2 `history.qnt` | `holds safe: veil, 1944 states`. TLC at the base commit: no error, 1944 distinct states, depth 7, queue empty. Equal numbers show that the same states are covered |
| A3 `mise run verify:formal` | 0 failed, blocked and unresolved |
| A4 completeness | for each deleted line of rule T4 the part exists in the list; the script of step 5 compares the two sets |
| A5 parallel names | two runs of `odin test odin/window_commands/cli` with the same `RAVEN_OUTPUT_DIR` at the same time pass |
| A6 consumer | `link_problem` returns `None` for a project with a link into the private root and for one without a link but with the output directory, and a text for a link elsewhere and for neither |
| A7 smoke parser | `logic_test.odin` passes; the old path `.raven/drawing-window-smoke/fixture.json` is refused |
| A8 `sh odin/format/oracle/visibility_check.sh` with the output directory outside the checkout | `visibility_check: ok`, as at the base commit |
| A9 both `check_placement_test.py` | all cases of the table in section 6 pass; every refusal leaves the fixture unchanged |
| A10 the changed drivers | every task whose driver changed runs once; the full `mise run test` is left to the gate |
| A11 the rest of `test` | every task in the closure of `test` has one recorded pass on the final sources, from the gate or a direct run; stopped runs do not count |

Mutation controls, each on a private copy:

- C1: in `history.qnt` let `trim_all` apply `trim_step` once instead of three times. `raven quint refute COPY safe --main history` must exit 0: one step leaves the entry of charge 266, and no budget is above 265.
  Run in the design: `violated safe: simulator, 56 states, seed 42`.
- C2: remove one entry from `replays` in `raven.json`. `raven verify --list` must exit 1 and name that directory as `unresolved`.
- C3: put `-out:.raven/x` into a copy of `mise.toml`, and a call of `shrink.py` into a copy of a driver. The guard must fail and name file and line for both.
- C4: replay `tests/regression/mac-hop-caret-mutant.itf.json` with the runner of `odin/mac/hop_replay`. It must exit 1, as `verify:mac-hop` expects today.
- C5: put `--create` into `active_dir`. The case "output directory missing" of `check_placement_test.py` must fail.
- C6: put the old relative import back into `visibility_check.sh`. The control probe must fail.

## 10. What the notes must contain

- Old and new verdict per model. Known now: `history.qnt` holds in TLC and in Veil, 1944 states each. `counter.qnt` (42 states) and `kv_lease.qnt` (4938 states) hold in Veil and leave with the demo.
  The other 115 product models were only simulated before and are simulated with at least the same samples now.
- Remaining Java: none expected.
- Checks without a verdict: none known. List each one that appears, with its old check kept.
- Runs saved per `mise run test`: the lines deleted by rule T4 (at most 240), one TLC run and the demo steps, against the parts of `verify:formal` that no task ran before.
- Each removed task with its covering line, the deleted files with their searches, and the consumer table.
- Duration of `verify:formal`. The gate gives the whole `test` 90 minutes. At the load of the design `verify:formal` alone would take about 40 minutes, but it replaces the lines of rule T4.
  If the limit is near, report it; do not leave parts out.

### Raven defect to report

`"lean": {FILE: {"root": DIR}}` fails when FILE is not below DIR, although the README shows exactly this form (`tests/oracle/Oracle.lean` with root `odin/ui/proofs`).
Example: `a/proofs/P.lean`, `t/Oracle.lean` with `import P`, and `{"version":1,"lean":{"t/Oracle.lean":{"root":"a/proofs"}}}`. `raven verify --list` plans the part; `raven verify` fails it with exit 2 and
`t/Oracle.lean is not under RAVEN_LEAN_SRC=a/proofs`. Seen here with four oracles. They are under `skip`, because their tasks compile and run them.

## 11. Gekko gaps

The baseline geometry scan flagged `layer_words_same_line` in `odin/page/text_place.odin`.
The procedure compares the signed overlap of two `u16` intervals with half of the smaller extent.
The scan's `ALLOWED` table records that procedure and the interval rule it uses.
The pinned Gekko API has rectangle intersection. The page code needs the signed overlap of two normalized coordinate intervals, with an API such as
`interval_overlap(a0, a1, b0, b1: u16) -> int`. Reading order and the half-width threshold belong to the page's text grouping rule.

Emaki and Bukko both implement the `ODIN_CHECK_RELEASE` selection rule in `scripts/check_modes.py`, with distinct command-line interfaces.
Emaki and Gekko also have copies of `scripts/build_once.py`. Gekko's Raven bootstrap is covered by its own migration.

### Text cache and the shared layout tests

`verify:text-cache` ran all 138 tests of `odin/rich_layout` four times: once unchanged and once for each of three layout mutants. Each mutant is judged by one named test.
The unchanged suite is also the task `test:rich-layout-native`. `verify:font-catalog` already depends on that task and does not repeat it, and `verify:text-cache` does the same.
It keeps its own run of the tests that print the measurements and of the tests that judge the mutants. A mutant runs the test that must reject it. The set of tests, mutants and expected failures stays the same.
The shared suite uses `-debug` and Odin's default test thread count. The five focused layout tests use `-o:none` and one test thread in the default check.

## 12. Left open

- Exhaustive Veil checks for the 115 models that were only simulated. Many have growing counters and need a bounded harness, and the shared cache holds about 40 checkers at 0.1 GB each. Choose them one by one.
- Formal calls inside the Python drivers (`check.py`) that repeat parts of `verify:formal`. Their traces feed controls, so each needs its own review.
- Prompts of finished Riela workflows.
- The negative probes of `visibility_check.sh` search the compiler output for the name, but the probe's directory `neg_NAME` is in that output too. So a probe that fails for another reason passes; in the design run
  with the broken import only the control probe reported it. This is older than this slice, and the control probe guards the shared part. Record it in the notes.
- The length of `test`. The second gate run stopped it at 5,400 seconds on a machine with a load of about 48. No check had failed, and 88 of 205 tasks had not started. `verify:formal` alone took 2,763 seconds in it.


## 13. Implementation evidence

The pinned CLI bootstraps in `bin/raven`. The migrated task graph keeps the
task names of the base and adds `verify:formal` and `verify:raven-output` to
`test`. Discovery lists 497 parts, 29 skipped and zero unresolved. The plan
records where the StripReturn fragment and specialized text cache replay run.
All 233 removed formal command lines map to parts of the plan.
The starter examples and their copied harnesses were retired. The product
replays, recorded answers and mutation controls remain in the graph.

The fresh-checkout bootstrap and listing preserved source status. Both
placement suites passed. The scope checks, visibility probe, parallel
fixture test and smoke parser passed. The negative controls detected the
history mutant, missing replay mapping, obsolete paths, caret mutant,
write during placement admission and broken visibility import.

The standalone StripReturn proof failed on its references to Workspace.lean.
The preserved combined proof passed, including its axiom audit.

The first full run of `raven verify` had failures in protocol, rich codec, window commands, text cache and document PDF. The first four lacked settings that
their old tasks had: a selection of runs, or charges measured from the build. Section 5 now contains them. They are not defects of Raven.

Document PDF was a real difference. In 41 of 100 random traces the panel answered `disagree` to a press or a wheel before the first document, and the model
expected `no_frame`. The panel is right: `Disagree` means that the Host and the embeds do not hold the same document, and the model already used it for `draw`.
The model gets the same condition for input, and the new directed run `inputBeforeDocumentTest` fails without it.

The terminal emphasis replay needs its existing `-define:TERMINAL_TRACK_IMAGES=true` flag, which the manifest supplies.

The stage-local paint binary and dependency manifest were restored. The offscreen comparison passed with 54 images and zero mismatches. The Vim status stage now copies its Raven resolver.
The focused font catalog, Vim status, markup cache and video region suites passed. The region control checks the command count, working directories and refusal messages.
Both Riela continuation runs passed in private output directories without leaving fixtures in the project output. The complete Riela coordinator suite passed all 117 tests.

All 66 changed-driver tasks have passing results. Reading Session passed after its linked-home fixture was moved into its temporary directory.
The base scanner reproduced the geometry finding. With the recorded interval exception, the scan accepted 38 procedures and all four native checks passed.
The geometry check rejected all four scan controls and five native mutants.
The shared layout task passed 138 package and 40 integration tests. The focused text-cache check passed 20 cache and five layout tests,
replayed 15 directed and 50 random traces, rejected 18 altered traces and detected each of the ten mutants.
The task graph, build-once, check modes, Rust-free and Raven output guards passed. The current base comparison identifies five helper and demo files for deletion.

The two completed full formal runs exited 1. The first took 54 minutes. The gate run took 41 minutes and reported 491 passed, 5 failed and 1 blocked part.
The scoped rerun passed all 20 parts for the corrected areas. Veil held `safe` over 1,944 history states, matching the recorded TLC count.
The second gate's formal run exited zero with 497 passed and 29 skipped.
Its native suite exceeded the 5,400-second gate limit and remains open.

Gate attempt 4 reported task-graph and video-source failures after the base merge. The task graph again matches the base's demo removals and routes `build` to `build:mac`.
The bootstrap tracks all 16 Raven input patterns. Its regression failed on the four missing inputs before the fix and passed afterward.
The affected video and media drivers again use the pinned Lean executable with the checkout's native tools.
The operator stopped the attempt 4 formal run and assigned the full suite on the new pins to the `controls-emaki` slice.
