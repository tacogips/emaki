# Document and history implementation record

Baseline `6937479572a8e8fa83aecd514469fa73a44d409d` (read from `.raven/emaki-baseline`).
Design: [design.md](design.md).

See [verification evidence](tests.md).

## Files (all under `odin/document`)

| File | Contents |
| --- | --- |
| `document.odin` | package `document`: `Edit`, `Owned_Edit`, `Assoc`, `Selection`, `Range`, `User_Event`, `allow_transaction`, `Document`, line index, boundary and position queries, transactional `document_apply_edit`. |
| `history.odin` | `History_Entry`, `History`: init, destroy, clone, push, trim, undo, redo, reset, read-only stack views. |
| `document_test.odin`, `history_test.odin`, `helpers_test.odin` | unit, exhaustive, differential, oracle-row and allocation-failure tests. |
| `proofs/Emaki/Doc.lean`, `proofs/Emaki/History.lean` | byte-identical copies of the baseline proofs (namespaces `Emaki.Doc`, `Emaki.History`, `import Emaki.Doc`). |
| `history.qnt` | bounded Quint model, invariant `safe`. |
| `replay/main.odin` | typed `Driver` replay of ITF traces against a real `History`. |
| `guards/main.odin` | out-of-process cases that must trap on re-init, self-clone and clone onto a live destination. |
| `check.py` | foreground runner: one log per step under `.raven` (includes `guards`, TLC `quint-verify`). |

`odin/document/tests` is reserved for minimized confirmed regressions and is not created.

## Decisions

- **Rust → Odin types.** `usize` is `uint` (a `#assert` requires 64 bits). Offsets are
  compared with or clamped to the length before conversion to `int` for slicing.
  `Edit.insert` is a borrowed `string`; `Owned_Edit` owns a copy.
- **Storage.** `Document` holds `[dynamic]u8` text and `[dynamic]uint` line starts; the
  allocator lives in the arrays. A `ready` flag marks an initialized owner and a zeroed struct is
  uninitialized (use-before-init is an `assert`, so `-disable-assert` removes it).
- **UTF-8 safety.** `document_init` and `edit_to_owned`/`document_apply_edit` validate with
  `utf8.valid_string` (NUL and U+FFFD accepted, overlongs, surrogates, truncation and
  > U+10FFFF rejected, no lossy decoding). Boundary test is Rust's `is_char_boundary`:
  0 and N are boundaries, anything past N is not, otherwise the byte is not a continuation byte.
- **`document_apply_edit`** returns `(applied, err)`: bounds/boundary rejection is
  `(false, .None)`, a malformed insertion is `(false, .Invalid_Utf8)`, resource failures are
  `(false, .Overflow | .Out_Of_Memory)`. All rejections leave the document unchanged. The new text
  and index are built in fresh storage and swapped last, so an insertion borrowed from the
  document itself is safe.
- **`edit_map_pos`** returns `(mapped, ok)`; `ok` is false for an unordered edit or when the result
  does not fit in `uint` (the offset never wraps). `range_map_through` forwards `ok`.
- **History orientation.** Both stacks are oldest-first with the back as the next pop. Lean's
  lists are head-first, so Lean's `done` is the reverse of this package's `done`; the oracle
  test checks the mapping.
- **Ownership.** `history_push` consumes the entry only on `.None` (reserve happens before any
  mutation). `history_undo/redo` clone the top, reserve the opposite stack, then commit by
  moves, so any failure changes nothing. The caller owns the returned entry, which stores its
  own allocator and stays valid after `history_reset` / `history_destroy`.
- **Arithmetic.** Saturating add on push and saturating subtract when draining and trimming,
  as in Rust. Pushing charges `UINT_MAX` and 1 at budget `UINT_MAX` leaves the cached total
  saturated and evicts nothing; this is tested separately and is outside the Lean Nat model.
- **Trim** computes the eviction counts first and compacts each stack once, zeroing the
  stale tail so no owner is destroyed twice. Evicting any entry, including a zero-charge one,
  sets `reduced`.
- **Lean `Char` vs UTF-8.** The Lean proofs count `List Char` scalars; Odin counts bytes.
  `B(s,i)` (`scalar_to_byte` in the tests) is the byte length of the first `i` scalars. The
  bridge `mapBytes(encodeEdit(s,e), a, B(s,i)) = B(applyEdit(s,e), mapPos(e,a,i))` is **not**
  proved in Lean here. It is checked by the differential test `test_utf8_bridge_differential` and
  by `test_oracle_doc_rows`, which compare byte-level results with an independent restatement of
  Lean's `mapPos` on scalar offsets. The independent review ran them (41/41 at the time), and
  `tests/document_oracle/check.sh` additionally compares 300 `Doc` rows with executed `Emaki.Doc`.
- **Replay.** `history.qnt` records `op`, `budget`, `key`, both stacks, `reduced`, `has_ret`, `ret`,
  `total` and witness copies of the pre-state. `replay/main.odin` applies only the decoded
  `op`/`budget`/`key`, reads the actual stacks through `history_undo_at/redo_at`, and maps entries
  to catalog keys only after matching strings, selections and charge. Actions, expected state
  and the witnesses are decoded by hand (reviewed adapters) because codegen could not be run, so
  there is no `*.gen.odin` file and no codegen drift check for this package.
- **Proof scope.** The Lean files are the baseline proofs, unchanged. They cover the numeric model,
  trim termination and bound, push/undo/redo round trips (exact Nat sums). They do not cover
  UTF-8 boundaries, memory safety, allocator rollback or machine arithmetic.

## Port coverage

Rust `doc.rs` and `history.rs` public API: `Edit::{new,is_wf,map_pos}`, `Selection::{cursor,new,from,to,is_empty,clamp}`,
`Range::{new,overlaps,map_through}`, `UserEvent::is_user_edit`, `allow_transaction`,
`Document::{new,as_str,len,is_empty,line_count,line_range,line_text,line_at_offset,offset_to_line_col,line_col_to_offset,clamp_char_boundary,prev_char_boundary,next_char_boundary,apply_edit}`,
`HistoryEntry::new`, `History::{new,budget,total_bytes,reduced,undo_depth,redo_depth,push,trim,undo,redo,reset}`
map to the procedures of the same names with the `document_`/`history_`/`entry_`/`edit_`/`selection_`/`range_`
prefix. All five Rust unit tests are ported (`test_edit_length_and_map_pos`,
`test_replacement_endpoints_ignore_association`, `test_line_indexing_and_utf8`,
`test_readonly_filter_matches_spec`, `test_undo_redo_roundtrip_and_budget`). The Rust test's comment
about 400 bytes is wrong: the charges are 131, 133 and 135 (sum 399); at budget 350 only the first is evicted
and 268 is retained, and the test asserts that.

Lean theorems (19) are in the two proof files unchanged: `applyEdit_length`, `mapPos_replace_endpoints`,
`mapPos_le_newLen`, `mapPos_mono`, `Selection.clamp_wf`, `Selection.range_wf`, `lineCount_pos`,
`readonly_rejects_user_edit`, `readonly_allows_selection`, `readonly_allows_programmatic`,
`Range.mapThrough_wf`, `dropOldest_length_lt`, `stackBytes_dropOldest_le`, `trimLoop_le_budget`,
`History.trim_le_budget`, `History.push_le_budget`, `History.reset_empty`,
`History.undo_redo_roundtrip`, `EditorHistoryState.live_undo_redo_roundtrip`.

## Tests

- Rust ports above; all 24 read-only filter combinations; the design's mapping table; exhaustive
  monotonicity, `Before <= After` and bounds over a small box; overflow never wraps; selection and
  range semantics (direction, touching and point overlap, collapsed composition).
- Construction and rejection: malformed UTF-8 at init and at edit, interior-byte endpoints, unordered
  and out-of-range edits, NUL and U+FFFD, empty edit, self-borrowed insertion, CRLF, trailing LF, blank
  lines, empty text, extreme queries, boundary and line/column round trips, combining marks.
- Lean bridge: boundary table `[0,1,4,8,9]` for `a漢😀b` and the `[1,2) -> 😀` case (right edge to byte 5);
  an exhaustive differential over 5 texts, all scalar edits and 8 inserts; the 240 oracle `doc` rows
  (seed `0x0123456789abcdef`) against a scalar-domain reference.
- History: the 220 oracle `history` rows against a head-first Nat reference including the stack
  orientation, branch after undo, repeated moves, exact/zero/oversized budgets, zero-charge entries,
  sticky `reduced`, reset, trim of an over-budget mixed stack, saturation, clone independence, returned
  entries surviving reset/destroy, and the live editor round trip (prepare, push, publish; stage then transfer).
- Failure injection (`Fail_Alloc`, failing the n-th allocation or resize): `document_init`,
  `document_apply_edit`, `entry_init`, `entry_clone`, `history_clone`, `history_push`, `history_undo`,
  `history_redo`; each checks unchanged state, caller ownership, and (via the tracking allocator) no leaks.

The `doc` rows are also compared with executed Lean through `tests/document_oracle` (coordinator-owned).
The `history` rows (`runHistory`) are **not** yet compared with compiled Lean; the in-package
reference is a restatement of the Lean definitions in Odin, backed by `history.qnt` and the ITF replay.

## Follow-up pass: review findings 1 to 3 (ownership hardening)

API changes are limited to guards and one return type; no signature of an owning procedure changed.

1. **Init and clone guards.** `document_init`, `document_clone`, `entry_init`, `entry_init_with_bytes`,
   `entry_clone`, `history_init` and `history_clone` now `ensure(!dst.ready, ...)`, and every
   `*_clone` also `ensure(dst != src, ...)` before touching either side. `ensure` (not `assert`)
   is used so the traps survive `-disable-assert`, matching `odin/heightmap`. Legitimate reuse is
   unchanged: a destination is zeroed after `*_destroy` and after any failed init or clone, so it may
   be initialized again. The traps run in a separate process: `odin/document/guards/main.odin`
   (10 cases) is built with `-disable-assert` and driven by the new `guards` step of `check.py`,
   which requires a non-zero exit and the exact message for each case. `test_reinit_after_destroy_and_after_failed_init`
   covers the allowed reuse in-package.
2. **`check.py` `quint-verify`** now runs `--backend tlc` and no longer passes `--max-steps 8`
   (exhaustive TLC over the finite model; Apalache stalled on the list slicing).
3. **Borrowed views.** `history_undo_at` / `history_redo_at` return the new `History_Entry_View`
   (`before_doc`, `after_doc`, `before_sel`, `after_sel`, `bytes`; no `allocator`, no `ready`).
   It is not a `History_Entry`, so passing it to `entry_destroy`, `entry_clone` as destination
   or `history_push` is a compile error; making an owned copy needs an explicit `entry_init`
   from its fields. Helpers: `entry_view(^History_Entry)` borrows an owned entry as a view and
   `entry_matches_view` compares by contents. Field names are unchanged, so consumers that only read
   `.before_doc`, `.after_doc`, `.before_sel`, `.after_sel` or `.bytes` (as `odin/editor/design.md`
   describes) keep compiling; only code that declared the result as `History_Entry` must switch to
   `History_Entry_View`. `replay/main.odin` and the tests were updated accordingly.
   New tests: `test_view_does_not_own_storage`, `test_history_default_budget`.

### Ownership verification

The document suite checks init, clone and occupied undo/redo destinations
with assertions disabled. See the [test record](tests.md) for the oracle,
model checking and replay coverage.
