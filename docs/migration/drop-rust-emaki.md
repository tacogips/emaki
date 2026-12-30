# Compare with stored Rust answers instead of a Rust build

Owner decision of 2026-12-30: Rust is not needed any more. After this slice no Emaki task,
script or test builds or runs Rust. Every comparison with the original Rust code reads answers
that were recorded one last time and are stored beside the test. The method and the loader
follow the finished Bukko slice (`tests/recorded.py`, `tests/rust_free/`); they are copied, not
imported.

The slice changes tests, tasks and instructions. The only production file touched is a comment
in `odin/vim/unicode.odin`.

## 1. Verified current gap

Base `cf34476b8adc3d4e8527bfca12eb759927878cf1`. `git ls-files`, without `vendor/`, `docs/` and
`.riela/`, has 37 Rust source files: 35 `.rs`, `odin/list_nav/compare/rust_driver.rs.in` and
`tests/markup_djot/reference/Cargo.toml`. None of them is a sample document, so none has to stay.
The scan of section 6 also finds 62 lines that name a Rust tool. The active calls:

| Place | What it does today |
| --- | --- |
| `odin/list_nav/check.py:172-175,506` | checks the `rustc` version, compiles a spliced driver |
| `odin/machine/check.py:139-144` | compiles the pinned file plus `tests/machine/vectors.rs`, runs its unit tests |
| `tests/chart_palette_oracle/check.py:48`, `tests/terminal_oracle/check.py:43` | compile a driver kept as text in the script |
| `tests/charts_oracle/check.py:20`, `tests/pdf_cache_oracle/check.py:23`, `tests/pdf_viewport_oracle/check.py:27`, `tests/rich_layout_oracle/check.py:62`, `tests/protocol_oracle/check.py:11`, `tests/stream_oracle/check.py:51`, `tests/format_oracle/check.py:80` | compile `reference.rs` |
| `tests/rich_commands_oracle/check.py:14` | compiles the whole Rust core; `tests/rich_editor_oracle/check.py:11` imports its command through `runpy`, which hides a second build |
| `tests/{codec,diff,drawing,drawing_input,justify,rich,typography,vim}_oracle/reference.py` | compile `reference.rs`; `tests/typography_oracle/check.py:11` also compiles `tables.rs` |
| `tests/codec_oracle/window.py:71` | `smoke:drawing-window` asks the Rust codec for the expected file |
| `tests/{gesture,hop,lasso,strip_layout}_oracle/reference.sh` | compile `reference.rs`; hop and lasso are called from `mise.toml` (`parity:hop`, `parity:lasso`) |
| `tests/{highlight,strip}_oracle/check.sh:10` | compile `reference.rs` |
| `tests/router_oracle/check.sh:11-33`, `tests/diagram_edit_oracle/check.py:26-60`, `command/cases.py:43`, `svg/cases.py:39,68` | Cargo builds with cached crates |
| `tests/vim_oracle/unicode/check.py:11` | compiles `unicode/reference.rs`; the printed table is written but never compared |
| `tests/markup_djot/regen.py` | Cargo build that makes `reference.txt` |
| `tests/rich_blocks/rust_document.py:47` | makes `rust-document.json` |

Not calls, but part of the slice: `tests/typeset_full/check.py:217` looks for fonts under
`CARGO_HOME`; `odin/diagram_svg/testdata/rust_cases_driver.rs` made a stored file.

What stays, because it compiles nothing:

- `git show` and `git cat-file` of the pinned Rust text (`tests/catalog-view/check.py`,
  `scripts/gauge_parity.py`, `scripts/check_odin_parity.py`, `scripts/migration_inventory.py`,
  `odin/diagram_watch/check.py`, the task `reference:strip`).
- `--backend rust` and `rust-evaluator-*`: Quint's own prebuilt evaluator.
- Rust as a language that Emaki highlights, formats and edits.
- `.riela/` and design, review and migration records.

**Vendored code.** `gekko`, `odin-pdf` and `raven` contain no Rust source and no call of a Rust
tool. Nothing vendored builds with Rust.

**Bukko.** From `vendor/emaki` it uses only `tests/{macos_activation,reading_session,rich_capture}`
and packages under `odin/`. It names `router_oracle/{check.sh,reference.rs}` only in documents, a
stored digest and strings of its own scan test. No path deleted here is used by it.

**Tasks.** Every task name stays. There is no `removed-tasks.txt`.

## 2. User journey

1. A contributor without Rust installed runs `mise run test`. Every `parity:*` task runs, compares
   Odin with the stored answers and names the first case that differs.
2. Someone changes an Odin rule. The comparison fails as it did against the live program.
3. Someone edits, truncates or removes a stored answer, or adds a script that calls a Rust tool.
   `mise run verify:rust-free` fails and prints `path:line: rule`.
4. Someone wants to know where an answer came from. `recorded/recorded.json` beside the test names
   the date, the toolchain, the pinned commit and blobs, and the digest of the deleted helper.

## 3. Invariants

1. No tracked file outside `vendor/`, `docs/` and `.riela/` is Rust source or names a Rust tool in
   a command, a task or an instruction.
2. A stored file is used only after its size and SHA-256 match `recorded.json`. The manifest names
   exactly the files beside it.
3. A comparison covers at least the inputs of today and is as strict as today: exact bytes, except
   JSON values for command replies and 1e-9 for route coordinates, as now.
4. Each comparison refuses one changed answer and names its case. The controls that exist stay.
5. Odin runs in every mode of `scripts/check_modes.py`, as now.
6. No recording holds a machine path, a user name or a host name.

## 4. Package boundaries and public API

No Odin package gains or loses an import or a declaration. Two Python modules are new.

`tests/recorded.py`:

```python
record(directory) -> dict                    # manifest; exact, plain file names, no duplicates
load(directory, name) -> bytes               # unpacked bytes after size and SHA-256
bundle(directory, name) -> dict[str, bytes]  # members of a stored {file name: text} object
unpack(directory, out) -> dict[str, Path]    # writes every file and every bundle member
flip(data, where) -> bytes                   # where: byte offset, or regex whose group 1 ends at the byte
reject_changed_file(path, where, argv, witness)            # COMMAND must fail and print witness
reject_changed_answer(compare, answer, where, witness)     # compare(changed) must raise with witness
```

Shell tasks use the same code:
`python3 -B tests/recorded.py DIRECTORY OUT` and
`python3 -B tests/recorded.py --reject FILE REGEX WITNESS -- COMMAND...`.

`tests/rust_free/check.py` has `scan(root)`, `scan_file(root, name, vendored)`,
`vendor_scripts(root)`, `scan_records(root, names, required)` and the list `RECORDS`.

`recorded.json`:

```json
{"recorded": "2026-12-30", "toolchain": "rustc 1.100.1 (20ddd0171 2026-11-25)", "note": "...",
 "commit": "6937479572a8e8fa83aecd514469fa73a44d409d",
 "sources": {"path at that commit": "git object id"},
 "helper": {"helper path": "sha256"},
 "files": {"cases.txt": {"stored": "cases.txt.xz", "bytes": 659531, "sha256": "...", "bundle": true}}}
```

`bundle` is present only for a JSON object of file names and texts. A file above 64 KiB is stored
as `.xz`.

## 5. Ownership and failure paths

- Stored files are read only. Comparisons write unpacked copies to a private temporary directory
  (`TemporaryDirectory()` or `$RAVEN_RUN_DIR`), never into `recorded/`.
- `reject_changed_file` changes the unpacked copy and restores it in `finally`.
- Missing manifest, extra file, missing file, symbolic link, broken compression, wrong size or
  wrong digest: `ValueError` naming the file. No comparison falls back to a smaller set.
- A changed answer that is accepted, or refused without naming its case, is a failure.
- Two comparisons can run at the same time, since each has its own directory. The fixed
  directories `.raven/<name>-oracle` are no longer used, except `.raven/vim-oracle` for the task
  `oracle:vim`.
- No thread, allocation, `defer` or foreign callback changes in Odin code.

## 6. Recordings

The recordings are made and checked. They are in the notes directory of this slice,
`recording/final/`, laid out like the checkout: 34 directories, 65 files, 45 MB unpacked, 3.9 MB
stored. `prototype/` beside it holds `tests/recorded.py`, `tests/rust_free/` and the two converted
checks used as patterns below. Copy these files; do not type them again.

Evidence, all from 2026-12-30:

- Two complete recording runs gave identical files.
- Every Odin comparer, built with `-o:none`, accepts its recording.
- Each control of the table below fails with the given words.
- While recording, the Rust codec reopened all accepted answers unchanged, the second JSONL pass
  was unchanged, and the assertions of the router helper and both unit tests of `machine` passed.
- `regen.py` gave the stored `reference.txt` again (rustc 1.97.1, jotdown 0.10.0).
- `gen_tables.py --coverage` gave `odin/typeset/coverage_table.odin` again.
- The digests in `tests/typeset_full/recorded` were **not** measured again. That program was never
  in this repository. Its manifest says so.

Nothing is cut. `tests/diagram_edit_oracle` is the only directory above 1 MiB (1.33 MB). Its
`numbers.txt` holds 68,436 random binary64 patterns and their decimal text, which hardly compress.
Fewer patterns would weaken the test of the number formatter.

### Contents and controls

A regular expression is a Python bytes pattern with `re.M`; the last byte of group 1 is changed. A
number is a byte offset. "File" controls run the Odin comparer; "answer" controls call the Python
comparison.

| Directory | Files | Control: file, place, words required |
| --- | --- | --- |
| `tests/diff_oracle` | `cases.csv` | `^D,,a,1,(\+)a` : `tag == f[4][2 * i]`; `^H(?:,\d+){9}$(?<=(\d))` : `diff.align_hunk(h) == want` |
| `tests/drawing_oracle` | `cases.csv` | `^H,0,0,(\d)` : `step(&doc, v[1]) == v[2]`; `^C(?:,\d+){7},(\d+)$` : `world == d.Pt` |
| `tests/drawing_input_oracle` | `cases.txt` | `^0 (\d)` : `changes == v[1]`; `^\d+ 1 (?:\d+ ){5,}(\d+)$` : `transmute(u32)p.y ==` |
| `tests/justify_oracle` | `cases.txt` | `^1 (1) ` : `paragraph 1 field 1 `; `^1023 .* (\d+)$` : `paragraph 1023 field ` |
| `tests/rich_oracle` | `cases.csv` | `^S(?:,\d+){7},([2-9])$` : `got == s`; `^E(?:,\d+){4},([2-9])$` : `u64(got.pos) + 1 == v[4]`; `^M(?:,\d+){5},(\d+)$` : `m == rich.Element_Metrics`; `^P(?:,\d+){9},(\d+),` : `rich.position_ms(p) == v[9]` |
| `tests/typography_oracle` | `cases.bin`, `tables.odin` | `4` : `transmute(u32)f == number(&data)`; `-1` : `name == text(data)` |
| `tests/charts_oracle` | `cases.bin` | `16` : `format differs from Rust`; `-8` : `case 1023 at` |
| `tests/pdf_cache_oracle` | `cases.bin` | `-8` : `value differs from Rust` |
| `tests/pdf_viewport_oracle` | `cases.bin` | `88` : `case 0 at`; `-8` : `case 8191 at` |
| `tests/rich_layout_oracle` | `cases` | `-8` : `case 255 at` |
| `tests/chart_palette_oracle` | `cases.tsv` | `^[^\t\n]*\t(\d+)\t` : `palette mismatch` |
| `tests/terminal_oracle` | `vectors` | `\A.*\t(\d+)\n` : `style mismatch` |
| `tests/rich_commands_oracle` | `cases.tsv` | `^0\t1\t1\ttrue\t(\d+)\t` : `Rich edit divergence` |
| `tests/rich_editor_oracle` | `events.bin` | <code>\A(?:[^&#124;]*\&#124;){5}(\d+)\&#124;</code> : `case 0 key` |
| `tests/protocol_oracle` | `cases.tsv` | `^select\t\w+\tselection\t0\t(\d+)\t` : `Step 1 Rust` |
| `tests/vim_oracle/unicode` | `class.bin`, `unicode_ranges.odin` | `0x41` in `class.bin` : `U+0041 got` |
| `tests/strip_layout_oracle` | `expected` | `^stack 0 (\d)` : `row stack `; its three awk controls stay |
| `tests/gesture_oracle` | `cases`, `placement` | `placement`, `\A(?:-?\d+ ){6}(\d)` : `Unexpected movement or click validity`; its awk control stays |
| `tests/hop_oracle` | `targets`, `sessions`, `documents.json` (bundle, 482) | `targets`, `^(?:\d+ ){6}1 (\d+)$` : `rank 0 at`; `sessions`, ` ; 1 (\d+)$` : `differs` |
| `tests/lasso_oracle` | `geometry`, `ranges`, `text-0` to `text-6` | `geometry`, `\A(?:-?\d+ ){4}(\d)` : `geometry 0 `; `ranges`, `\A0 0 0 (\d)` : `sentence 0 ` |
| `tests/router_oracle` | `routes.txt` | answer: `\A(?:\S+ ){11}-?(\d)` : `row 0, component 0` |
| `tests/strip_oracle` | `expected` | answer: `\A\d+ (\d)` : `transition 0` |
| `tests/highlight_oracle` | `inputs.json` (bundle, 20), `expected` | answer: `\Aedit0 400(\d)` : `row 0` |
| `tests/vim_oracle` | `actions.csv`, `rust.csv` | answer: `\A\d+,(\d)` : `Event 0 ` |
| `tests/stream_oracle` | `actions.csv`, `rust.txt` | answer: `\A-1:(\d)` : `step 0` |
| `tests/format_oracle` | `cases.json` | answer: change the text of row 0 to `x` : `'plain', ''` |
| `tests/codec_oracle` | `source.jsonl`, `expected.tsv`, `edited.tsv`, `limits.jsonl`, `limits.tsv`, `window.jsonl`, `window.tsv` | answer, `expected.tsv`: `\Aok\t\{"forma(t)` : `(1, ` |
| `tests/diagram_edit_oracle` | `observe.txt` | answer: `\A\S+ -?(\d)` : `seed 0 step 0` |
| same | `fixture.jsonl`, `roundtrip.jsonl` | answer, `roundtrip.jsonl`: `-1` : `pass 1 byte` |
| same | `svg-documents.json` (bundle, 53), `svg.txt` | answer: `\A<sv(g)` : `case-0.jsonl byte 3` |
| same | `requests.jsonl`, `replies.jsonl` | answer: `"name":"Rectangl(e)"` : `request 1:` |
| same | `numbers.txt` | answer: `\A0x0+ (0)$` : `SVG decimal mismatch` |
| `tests/machine` | `vectors.txt` | answer: `\Aseq 0 (\d)` : `differs from the stored Rust vectors at row 0` |
| `odin/list_nav` | `cases.txt`, `answers.txt` | answer: `\A(?:.*\n)*?\S+ (\d)$` : the case ID of that line |
| `odin/diagram_svg/testdata` | `rust_cases.txt` | `^CASE3:.*?<path d="M(\d)` : `first difference at 221`, in `tests/rust_free/mutations.py` |
| `tests/markup_djot` | `reference.txt` | the controls of `compare.py` stay |
| `tests/rich_blocks` | `source.json`, `rust-document.json` | answer, `rust-document.json`: `\A\{"forma(t)` : `rich_blocks document` |
| `tests/typeset_full` | `rust-digests.tsv` | the checks of that suite stay; the digest guards the file |

The "file" controls and the router and SVG controls were run during design. The other "answer"
controls are new Python comparisons and are first run by the implementer.

### Scan rules

The regular expressions, skipped directories and required directories are in
`prototype/tests/rust_free/check.py`. Rules: `tool` (a Rust tool, `rust@`, `CARGO_*`, `RUSTC*`,
`mise x ... rust`, a `rust = "..."` pin), `source` (Rust source, `Cargo.toml`, `Cargo.lock`),
`vendored` (a call of a vendored script that uses a Rust tool) and `records`. Markdown is read only
at the top level, in `.agents/` and in `tests/**/README.md`. On the base the scan reports exactly
the 37 files and 62 lines of section 1. There is no exception list.

A command joined from several strings at run time cannot be seen by such a scan. Without a Rust
source file there is little left to run, and the implementer also runs the tasks once with failing
stand-ins for the tools (step 17).

## 7. Lean and Quint

Nothing new. The slice adds no state machine and no arithmetic; it changes where expected values
come from. All existing proofs, models and replays stay.

## 8. Acceptance tests

Expected values come from the original Rust program, recorded before its helpers are deleted, not
from Odin.

1. `python -B tests/rust_free/test_check.py`: rules on private trees, allowed lines, damaged, cut,
   extra and missing files.
2. `python -B tests/rust_free/check.py`: no finding.
3. `python -B tests/rust_free/mutations.py`, the mutation controls:
   - one changed byte in each of the 34 recordings: refused;
   - one removed file in each of the 34 recordings: refused;
   - a planted compiler call in `mise.toml`: refused;
   - one changed byte in the SVG answers that Odin embeds: `rich_scene_matches_rust_bytes` fails.
4. Every `parity:*` task passes and prints its refused answers.
5. The existing mutation programs still refuse their mutants: `odin/list_nav/check.py`,
   `tests/pdf_cache_oracle/mutations.py`, `tests/pdf_viewport_oracle/reader_mutations.py`,
   `tests/rich_layout_oracle/paint_mutations.py`, `tests/codec_oracle/window_tamper.py`,
   `tests/markup_djot/compare.py`.
6. New comparisons that today's tests lack: the Unicode range table of Vim against production, and
   the `rich_blocks` document and the drawing-window file through the Odin codec.

### The task

Add to `mise.toml`, and add `"verify:rust-free"` to the end of `depends` in `[tasks.test]`
(line 392):

```toml
[tasks."verify:rust-free"]
description = "Reject a tracked call of a Rust tool and a damaged or missing recording of the original answers"
depends = ["builds:prepare", "build:port-raven"]
shell = ".raven/raven builds run -- sh -e -c"
run = '''
set -eu
root=$(python3 -B scripts/odin_paths.py)
scratch=$(mktemp -d "$root/run.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
export TMPDIR="$scratch" TMP="$scratch" TEMP="$scratch"
python -B tests/rust_free/test_check.py
python -B tests/rust_free/check.py
python -B tests/rust_free/mutations.py
'''
```

## 9. Files

Add: `tests/recorded.py`, `tests/rust_free/{check,test_check,mutations}.py`,
`tests/router_oracle/check.py`, the 34 `recorded/` directories.

Delete: the 37 Rust sources of section 1; `tests/{diff,drawing,drawing_input,justify,rich,typography}_oracle/reference.py`;
`tests/codec_oracle/reference.py`; `tests/{gesture,hop,lasso,strip_layout}_oracle/reference.sh`;
`tests/router_oracle/check.sh`; `tests/{highlight,strip}_oracle/check.sh`;
`tests/highlight_oracle/mixed.txt`; `tests/rich_blocks/{rust_document.py,rust-document.json}`;
`tests/markup_djot/{regen.py,pins.json,reference.txt}`; `tests/typeset_full/rust-digests.tsv`;
`odin/diagram_svg/testdata/rust_cases.txt`.

Change: the remaining `check.py` and `cases.py` of the oracles, `tests/vim_oracle/reference.py`,
`odin/list_nav/check.py`, `odin/machine/check.py`, `tests/markup_djot/compare.py`,
`tests/typeset_full/check.py`, `tests/codec_oracle/window.py`, `.gitleaks.toml`, `mise.toml`, the
documents and comments of step 15.

## 10. Gekko gaps

The release check exposed an existing native font API gap. Emaki's rich-layout matcher
declares the CoreText weight trait directly, while the pinned Gekko font implementation
uses Odin's CoreText declaration of the same symbol. The arm64 optimized rich-editor
link reported an unresolved `_kCTFontWeightTrait.1`. The default replay passed.

The layout matcher needs a Gekko query on a resolved face that returns optional numeric
weight and width traits and the current, default and bounds of its `wght` axis.
The pinned Font API offers a discrete weight selection. The existing rich-layout
bindings are the dependency of this check, and the recording conversion can run
with the default build while the native API work stays open.

Duplicated between Emaki and Bukko after this slice: `tests/recorded.py` and the scan in
`tests/rust_free/`. Both are test tools, so Raven would be the place for one copy, not Gekko. That
is a later change in another repository.

## 11. Implementation instructions

`NOTES` is the notes directory of this slice. Keep the order: recordings first, deletion last. After
each step run the changed check with the default modes. Run independent checks in parallel, but not
more than three at a time.

1. **Copy the recordings.** `cp -R "$NOTES/recording/final/." .`, then copy
   `$NOTES/prototype/tests/recorded.py`, `tests/rust_free/`, `tests/router_oracle/check.py` and
   `tests/justify_oracle/check.py`. Run `test_check.py`. `check.py` must now print 37 `source` and
   62 `tool` lines and no `records` line (fewer `tool` lines once step 2 begins).

2. **Oracles whose Odin program reads the file.** Pattern: `prototype/tests/justify_oracle/check.py`.
   Apply it to diff, drawing, drawing_input, rich, typography, charts, pdf_cache, pdf_viewport,
   rich_layout, chart_palette, terminal, rich_commands, rich_editor and protocol:
   - remove `BASE`, `RUST`, `source()`, `reference()`, `generate()` and the driver text; unpack the
     recording to a `TemporaryDirectory()` and pass the same file name to the Odin program;
   - keep the mode loop, `odin` flags and every count that was asserted on the Rust output
     (for example 1,024 paragraphs, 4,096 NUL bytes in `events.bin`, 2,008 palette rows, the set of
     protocol commands 1 to 20 read from byte 4 of each stored frame except `reset`);
   - after the loop run each control of section 6 on the last binary;
   - keep the text `check_modes.modes()` in `tests/justify_oracle/check.py`:
     `tests/check_modes/check.py:313` plants a mutation there;
   - `rich_editor_oracle/check.py` no longer imports `rich_commands_oracle/check.py`; drop
     `--reference-only` in both, nothing uses it;
   - typography: compare `load(..., "tables.odin")` with `odin/typography/tables.odin` byte for byte;
   - terminal: `test:terminal-core` calls the same script; its command line does not change.

3. **Vim classes.** `tests/vim_oracle/unicode/check.py`: unpack, compare `unicode_ranges.odin` with
   `odin/vim/unicode_ranges.odin` byte for byte (new), run `classify` on `class.bin`, then the control.

4. **Python comparisons.** Pattern: `prototype/tests/router_oracle/check.py`. Put the comparison in a
   function that takes the stored answer, call it in every mode, then once through
   `recorded.reject_changed_answer`.
   - `stream_oracle/check.py`: read `actions.csv` and `rust.txt`; delete `inputs`, `encode` and
     `reference`; the message is `seed S step I`, counted from the rows with action `0`, which start
     each of the 32 sequences.
   - `vim_oracle/check.py`: message as now (`Event N ...`).
   - `format_oracle/check.py`: loop over the 285 stored rows; delete `corpus` and the `reference`
     mode; keep `run`, `check_cli`, the JSON value check and the counts 22, 75 and 285.
   - `highlight_oracle/check.py` (new, replaces `check.sh`): `bundle(..., "inputs.json")`, write the
     20 documents, pass them in recorded order, compare row by row; keep `> 1500` rows. Build without
     `-o`, as now. `expected` starts with the offscreen edit rows.
   - `strip_oracle/check.py` (new, replaces `check.sh`): 4,480 rows, message `transition N`.
   - `router_oracle/check.py`: already converted. It runs in the default modes; today only one build
     is run.

5. **Codec.** `codec_oracle/check.py` reads the stored files and keeps `compare()`:
   - `[exe, source, "--edit"]` equals `edited.tsv`; `[exe, source]` equals `expected.tsv`. The Rust
     reopen is covered, since Rust reopened exactly these bytes while recording. Write that in a
     comment;
   - keep `accepted >= 1041` and more than 60 rejected rows;
   - `limits.tsv` has five `ok` rows; Odin accepts the first row of `limits.jsonl` and rejects the
     other four with `limit exceeded` at 1641, 1641, 11 and 11;
   - `window.jsonl` gives `window.tsv`;
   - `tests/rich_blocks/recorded/source.json` plus a newline gives `ok\t`, `rust-document.json` and a
     newline.
   `window.py`: drop `import reference` and `expected()`. Assert that line 1 of `window.jsonl` equals
   `INITIAL`; `wanted` is line 2 of `window.tsv` without `ok\t`. Keep `smoke()`.

6. **Diagram editor.** In `tests/diagram_edit_oracle/check.py` delete `prepare` and the archive code;
   use a `TemporaryDirectory()` as `WORK`. `check_svg` and `check_commands` lose the parameters
   `manifest` and `target`.
   - `edit`: `observe.txt`, 64 x 48 rows.
   - `jsonl`: `fixture.jsonl` gives `roundtrip.jsonl`; a second Odin pass on that gives the same bytes.
   - `svg`: `bundle(..., "svg-documents.json")`, one file each, in recorded order, 53 rows; keep the
     XML parse; delete `sources`.
   - numbers: Odin output equals `numbers.txt`, 68,436 rows; keep `check_modes.product()`.
   - `command`: `requests.jsonl` (line 1 is the shape catalogue) and 211 replies, compared as JSON
     values; delete `requests`.

7. **Shell checks.** `gesture_oracle/check.sh` and `strip_layout_oracle/check.sh`: replace the
   `reference.sh` line by `python3 -B tests/recorded.py tests/<name>/recorded "$d"`, keep the line
   count of 4,096 and the awk controls, and add the control of section 6 with `--reject`. In
   `mise.toml` do the same in `parity:hop` and `parity:lasso` with `$work`; keep `depends` and the mode
   loop, and put the `--reject` lines after the loop, for example:

   ```sh
   python3 -B tests/recorded.py --reject "$work/geometry" '\A(?:-?\d+ ){4}(\d)' 'geometry 0 ' -- "$work/query" "$work"
   ```

   Keep the checks of 4,099 target rows and of an `END` row in `sessions`. Point `parity:highlight`,
   `parity:strip` and `parity:router` to the new `check.py` files.

8. **`oracle:vim`.** `tests/vim_oracle/reference.py` becomes a script that unpacks the recording to
   `.raven/vim-oracle` for inspection. The task and its reason in `tests/suite_tasks/check.py:26` stay.

9. **Machine.** In `odin/machine/check.py` replace lines 125-146 by loading `vectors.txt`, keep the
   count `30 + 64 * 13`, compare each consumer row by row and add the control.

10. **List navigation.** In `odin/list_nav/check.py`:
    - delete the `version-rustc` step, `pinned_source`, `source_item`, `FROZEN_INPUT` and the
      constants only they use. Keep the check of Quint's evaluator;
    - in `stage_compare`, after the comparisons that exist: fail if `cases.bits != 64`; load
      `cases.txt` and `answers.txt`; for each stored case that is in `cases.items`, require the same
      input line and the same expected value; with the default seed (`20261216`) require all 12,177
      stored cases to be there;
    - in every mode run the compare binary on the stored `cases.txt` and require the stored answers;
    - add the control; record the counts in `g.facts` in place of `rustc` and `original`.
    The mutants of that file stay. In `odin/list_nav/design.md:126` and `implementation.md:93` leave
    the text; they are records.

11. **Djot.** In `tests/markup_djot/compare.py` remove `SOURCE`, `REFERENCE` and `PINS`.
    `load_reference()` without arguments reads `recorded.load(HERE / "recorded", "reference.txt")` and
    builds `pins = {"jotdown": <crates["jotdown 0.10.0"] of the manifest>, "reference.txt": digest(data)}`.
    The rest of the function and all controls stay. Turn a `ValueError` of the loader into `Failure`.
    Callers (`odin/markup/check.py:646`, `tests/djot_constructs/check.py:108`,
    `tests/djot_rest/check.py:174`, `tests/last_markup/check.py:168`) do not change.

12. **Typesetting.** In `tests/typeset_full/check.py:107` read the rows through
    `recorded.load(HERE / "recorded", "rust-digests.tsv").decode()`; `latex_check.py` and
    `tests/last_markup` use the same function. In `tables()` replace the lookup under `CARGO_HOME` by
    the optional variable `TYPST_ASSETS_FONTS`, a directory with the fonts of typst-assets 0.15.1.
    Without it the stored SHA-256 decides, as today. In `.gitleaks.toml` change the path to
    `^tests/typeset_full/recorded/rust-digests\.tsv$`; otherwise a secret scan reports two file names.

13. **SVG and rich document.** `odin/diagram_svg/parity_test.odin:73` loads
    `testdata/recorded/rust_cases.txt`; correct the comment in lines 4-6.
    `examples/rich_editor/tools_test.odin:17` loads
    `../../tests/rich_blocks/recorded/rust-document.json`; replace the comment above it by one line
    that names `recorded.json`.

14. **Delete** the files of section 9. Then `git grep -n` for each deleted name outside `docs/`,
    `.riela/` and `*.md` records must find nothing but `recorded.json`.

15. **Instructions and comments.**
    - `AGENTS.md`, after the paragraph on checks: "Comparisons with the original Rust code read stored
      answers through `tests/recorded.py`. No check builds or runs Rust; `mise run verify:rust-free`
      enforces this."
    - `ODIN-MIGRATION.md:240-242`: the ranges are compared with the stored table by
      `parity:vim-unicode`; a new Unicode version needs another source.
    - `ODIN-PARITY.md:169`: link `tests/rich_layout_oracle/check.py`, described as the stored answers of
      the original splitter. Then `python3 -B scripts/check_odin_parity.py` must still print 184
      indexed, 173 reviewed, 11 open.
    - `tests/router_oracle/README.md`: rewrite for the stored routes; no Rust or Cargo requirement.
    - `tests/core_oracle/README.md`: "compiled Rust rows" becomes "stored Rust rows"; the lasso link
      goes to `../lasso_oracle/main.odin`, the strip link to `../strip_oracle/check.py`.
    - `odin/vim/unicode.odin:3-5`: "The committed static ranges come from the original Rust classifier.
      No parser or startup initialization is needed. mise run parity:vim-unicode compares the table and
      the class of every scalar with the stored answers."
    - `tests/machine/consumer/main.odin:4`: name `tests/machine/recorded`.
      `tests/highlight_oracle/edits_test.odin:8`: "Run independently of the stored answers."
    - `mise.toml`: `parity:router` at line 607 and the other `parity:*` descriptions that say Rust is
      built now say "stored answers of the original Rust code".
    - Generated headers in `odin/typography/tables.odin` and `odin/vim/unicode_ranges.odin` stay: the
      stored bytes are compared with them.

16. **Task.** Add `verify:rust-free` as in section 8. `check.py` must now pass.

17. **Checks**, each with its exit status and complete log:
    - type check of the prebuild gate; `check.py --base <base>` of the safety rules;
    - `verify:rust-free`, `verify:check-modes`, `verify:suite-tasks`, `verify:build-once`,
      `verify:packages`, `verify:safety`;
    - all `parity:*` tasks, `test:terminal-core`, `verify:machine`, `verify:list-nav`,
      `test:diagram-svg`, `smoke:drawing-window`, `verify:rich-blocks`, `verify:markup`,
      `verify:djot-constructs`, `verify:djot-rest`, `verify:last-markup`, `verify:typeset-full`,
      `verify:typeset-latex`, `test:pdf-cache`, `test:pdf-reader`, `test:rich-paint`;
    - once more the `parity:*` tasks, `verify:machine` and `verify:list-nav` with a private directory
      first in `PATH` whose `cargo`, `rustc` and `rustup` print their name to a file and exit 97. The
      file must stay absent. Keep this helper in the notes, not in the checkout;
    - `ODIN_CHECK_RELEASE=1` for the comparisons, since design ran them only with `-o:none`.
    Report anything that was not run.

## 12. Left open

- The recordings describe a fixed set of inputs. New inputs need an expected value from another
  source: a Lean model, a specification or a hand calculation.
- A later Unicode version cannot be compared with these tables. Someone has to choose a new source then.
- The page digests of `typeset_full` were not measured again.
- Design, review and migration records still show old Rust commands. They describe what was done.
- `tests/recorded.py` exists in two repositories (section 10).
- Lists of stored cases in `odin/list_nav` are for a 64-bit `int` only. The check fails on another
  target instead of skipping.
