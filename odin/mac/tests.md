# Tests and evidence: odin/mac

## Status

Independent review (review.md) ran the suites before the R2 fixes: `odin/mac` 18/18,
`sync` 22/22, `replay` 7/7 with 0 B leaked, Lean 72 theorems, 4732 native ranges agree, Quint
`safe` 100x60 with 0 replay diffs. **R2 (this step) added tests and changed code in a session
where the shell refused `odin` ("requires approval"), so the R2 additions below were never
compiled or run.** Run the commands at the end.

R2 additions (unverified): `commands_test` Tab, document start/end selectors and Cmd+arrow
equivalents (`test_command_arrow_equivalents`); `main_test` emoji smoke fixture and title
truncation (`test_title_truncation_keeps_valid_utf8`); `file_test` hard link, special mode bit,
parent replacement, fsync failure and saved mode; `sync_test` Escape cancel, idle Escape and
selector forwarding through `native_command`.

## Existing tests (from earlier steps, also never run)

* `sync/sync_test.odin`: unit scan example, native range with base, combining/tab/empty scan,
  segments, projection, mark/commit/undo with UTF-16 history (the Rust
  `ime_mark_and_commit_use_utf16_and_history` example), empty mark and unmark, explicit range
  over mark, cross-row replacement, cancel across reversed rows, rejected range, allocation
  failure, engine failure latch, hook outside a transaction, paste, cheap reprojection.
* `replay/replay_test.odin`: ID round trip, malformed input, design example, split surrogate,
  cancel across rows, corrupted expectation, unfocused input.
* `file_test.odin`: path split, open rejections, byte and mode round trip, short writes, stale
  baseline, swapped destination, change between stage and rename, rename failure, post-rename
  failure, scratch has no destination.
* `main_test.odin`: accepted and rejected command lines, smoke fixture shape.

## Added in this step

### `sync/boundary_test.odin`

Oracle: a boundary table built from `for r, i in string`, which shares no code with
`byte_of_unit`, `unit_of_byte` or the text package index table.

| Test | Kind | What it covers |
| --- | --- | --- |
| `test_differential_scan_vs_boundary_table` | differential, exhaustive | Every string of up to 4 scalars over `a é 猫 😀 U+0301 \t` (1, 2, 3 and 4 byte scalars, a combining mark, a tab), with every prefix. `byte_of_unit` and `unit_of_byte` against the table for units -1 through length+1. Round trip. Bytes inside a scalar are refused. |
| `test_differential_index_table_vs_boundary_table` | differential, exhaustive | Same corpus. Production path `doc_range_of_native` (session `Index_Table` plus `ime.resolve_range` plus base translation with base 3 and a trailing suffix) for every (location, length), including past the end. Accepted exactly when both endpoints are boundaries, with the exact document bytes; otherwise `.Native`. |
| `test_malformed_bytes_are_refused_by_the_scan` | boundary | Lone continuation, truncated 3 and 4 byte sequences, overlong lead, and a valid prefix before damage. |
| `test_local_to_doc_boundaries` | boundary table | Empty document, empty segment at the end, segment reaching the end, hi beyond segment, negative and reversed endpoints, base beyond the document, segment overrunning the document, negative base, segment and document, `max(int)` edges with no wrap, and no endpoint leak on error. `geometry_ok` corners. |
| `test_differential_segments` | differential, exhaustive | All 10^4 strings of 4 pieces from `a 猫 CR NEL LS PS VT FF 😀 \t`, every scalar-aligned caret. `segment_around` against a brute-force oracle (stop before a break at the caret, start after a break ending at it). |
| `test_segment_alignment_and_clamping` | boundary | Caret outside the row clamps, a row that excludes neighbours, `align_down` and `align_up` never split a scalar and respect their bounds. |

### `commands_test.odin`

Ports of the pure parts of the Rust `code_editor/dispatch.rs` behavior.

| Test | What it covers |
| --- | --- |
| `test_selector_mapping_table` | Every NSResponder selector in `command_of_selector`, with the Shift (`AndModifySelection`) variants keeping the anchor (`extend`). |
| `test_selector_boundaries` | Unknown, empty, case-variant and colon-less selectors fall through; only movements extend. |
| `test_shortcut_table` | Cmd shortcuts including Cmd+Z and Cmd+Shift+Z, case-insensitivity, and Cmd+Shift+other rejected. |
| `test_save_is_reachable_only_through_explicit_commands` | Differential scan of printable ASCII with and without Shift: Save comes only from unshifted `s`. |

### `main_test.odin` (appended)

`test_cli_boundaries`: `--` makes `--smoke` and `--` literal paths, empty argv, a Unicode path,
single-dash and `=` switch forms, no path or mode leaks on rejection, plus an exhaustive
differential of all argv of up to three tokens over `"" -- --smoke -x p` against the documented
grammar.

## Not covered

* Native AppKit paths (marked-text calls, first rect, wheel, drag) and the smoke run. They need
  a window server and were not launched.
* Wheel sign and unit conversion and drag-extends-from-press are in host and metalview code
  with no pure seam. A seam would need a source change, which this step did not make.
* Quint model and replay: `input.qnt` has never been typechecked.

## Commands to run (foreground, repository root, logs under `.raven`)

```sh
mise exec -- odin check odin/mac
mise exec -- odin test odin/mac/sync -out:.raven/mac-sync-test
mise exec -- odin test odin/mac -out:.raven/mac-test
mise exec -- odin check odin/mac/replay
mise exec -- odin test odin/mac/replay -out:.raven/mac-replay-test
mise exec -- .raven/raven quint check odin/mac/input.qnt
mise exec -- .raven/raven quint simulate odin/mac/input.qnt safe 5 20 12345
# fast backend (the Raven TypeScript backend is slow on this model; see review.md #10):
quint run odin/mac/input.qnt --backend rust --invariant safe --max-samples 100 --max-steps 60 --seed 12345
RAVEN_RUNNER=odin/mac/replay mise exec -- .raven/raven quint test odin/mac/input.qnt safe 100 60 12345
mise exec -- .raven/raven lean prove odin/mac/proofs/Offsets.lean
```

Compile risks I can name in the new tests: `free_all(context.temp_allocator)` inside the
differential helpers may collide with the test runner's own temp use; if it does, drop the
`defer free_all` and allocate the boundary table with `context.allocator` and delete it.
`test_save_is_reachable_only_through_explicit_commands` calls `strings.to_lower` with the temp
allocator inside `command_of_shortcut`, so memory-tracking runs may report temp growth.
