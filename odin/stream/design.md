# Stream history and composer

This source review defines the proposed contract for package `emaki_stream` in
`odin/stream` on 64-bit macOS with Odin dev-2026-12. Only this design is in
scope for this stage. Implementation, proofs, replay and example below are
acceptance criteria for later stages.

## Scope and references

Under `.raven/emaki-baseline`, use `crates/emaki-core/src/stream.rs` for the
state, default, transitions, equality, cloning, predicate and unit sequences.
Use sibling `doc.rs` and `vim.rs` for value semantics. Compare the stream
portion of `crates/emaki-core/tests/lean_oracle/stream_lasso.rs` with
`proofs/Main.lean` (`runStream`) and `proofs/Emaki/Chat.lean`. The consumer
contract comes from `crates/emaki-gpui/src/kit/stream_composer.rs`.
Follow `odin/document/document.odin` for borrowed edits, selections and errors.

Keep the package independent of IO, verification runtimes, Metal and GUI
services. Exclude lasso, editor widgets, rendering, event delivery, networking
and Vim command processing. Keep all future sources local to this package,
generated artifacts under `.raven` and suite integration with the coordinator.

## Invariants reviewed against Rust

1. Default has ordered empty history H, next_id 0, empty composer C,
   selection (0,0), absent nav_index and Insert mode. Each entry exposes u64
   id, role (System, User, Assistant), UTF-8 content and streaming flag. Keep
   all mode values (Normal, Insert, Replace, Visual, VisualLine,
   OperatorPending). Only Insert and Normal arise from default.
2. Match `is_well_formed` exactly. Both selection endpoints are at most
   C's byte length, all IDs are strictly below next_id and pairwise distinct.
   Test this predicate independently on constructed values. It does not
   require dense IDs, ordered IDs, scalar-aligned selection, valid navigation,
   a particular mode or a role/flag relationship.
3. The stronger reachable invariant follows by induction. Only start and
   nonempty submit add one entry, always at the tail with the old next_id.
   Thus next_id = |H| and H[i].id = i. Existing indices and roles persist.
   Only Assistant can stream, multiple assistants may stream concurrently,
   and a finalized entry never changes. System is representable but never
   created by these transitions. Present navigation is in range and implies
   Normal. History growth preserves the selected index.
4. Let T be the mathematical sum of composer bytes and all content bytes.
   Submit transfers the exact composer, preserving T. Start, finish and
   navigation preserve T. A successful edit changes T by inserted bytes
   minus removed bytes. A matching live append adds exactly its chunk length.
   All ignored operations and failures preserve the entire state. Check
   exact byte sequences as well as lengths. No runtime total is needed.

### Transition contract

All fields omitted from a change remain equal. Use explicit presence for
optional results and navigation because zero is a valid ID and index.

| Operation | Result and changes |
| --- | --- |
| edit_composer(edit, next_sel) | Require ordered in-bounds byte endpoints at UTF-8 scalar boundaries. Otherwise ignore even the selection. On acceptance splice C[0:from] + insert + C[to:end] and clamp each supplied endpoint independently to the new byte length. Even an empty or same-text edit sets the selection. |
| submit_composer() | Empty returns absent unchanged. Otherwise return old next_id, append (id, User, old C, false), increment next_id once, clear C and reset selection to (0,0). Preserve whitespace, navigation and mode. |
| start_stream() | Return old next_id, append (id, Assistant, empty, true) and increment next_id once. Keep any draft and selection. |
| append_stream_by_id(id, chunk) | Concatenate to each entry satisfying matching ID and streaming. Missing, finished and future IDs have no effect and queue nothing. No implicit newest target or extra role guard. |
| finish_stream_by_id(id) | Clear streaming on every matching ID. Repeated finish, stale IDs and late appends are harmless. |
| navigate_history(idx) | Empty history is unchanged. Otherwise set nav_index to present min(idx, count − 1) and mode to Normal. Never load history into C. No other operation resets navigation or mode. |

Rust scans even hand-built histories. Use the dense lookup only for
package-controlled reachable owners, comparing the u64 ID against count
before indexing. If supporting arbitrary imported states, use a full matching
scan there, including duplicates. Never infer density from the Rust predicate.

Code and rich consumers skip empty external text even with a pending draft.
For nonempty text they replace the entire draft with that text, set a cursor
at its byte length and submit. Clear the external editor and emit the original
text and ID only on presence. A history snapshot is an independent deep copy.
Test this sequence without implementing UI. The two calls have separate
commit points. A failed submit leaves the successfully replaced draft intact.

### Offset and error boundary

Reuse `document.Edit`, `document.Selection`, `edit_is_wf` and
`selection_clamp` directly. Rust usize maps to uint, String input to a
call-scoped string, Range to half-open byte offsets. Compare unsigned values
before converting to int. At 0 and EOF the boundary is valid. At an interior
offset of valid text reject continuation bytes. Never sort, snap or map the
requested selection. In `a漢😀b` scalar boundaries are [0,1,4,8,9].
Replacing [1,4) by 😀 gives length 10 and (99,2) becomes (10,2).
An edit using 2 as an endpoint now fails.

For a Lean scalar index i use the UTF-8 byte length of the first i scalars
in the corresponding text, using old text for edit bounds and new text for
selection. Interior byte positions have no scalar inverse. Test them directly.
Use byte storage without a document line index or its allocation limit.

Report errors separately from absence and ignored operations. For Odin-only
inputs reject malformed insertions and chunks with Invalid_Utf8 before
transition dispatch, including stale targets. Accept NUL and encoded U+FFFD.
Never repair or normalize bytes. Check next_id before increment, count before
growth, splice length after subtraction, chunk addition, capacity rounding
and capacity times element size against the relevant u64 or int limit.
Fall back to exact required capacity if only geometric rounding overflows.
Return Overflow before wrapping and Out_Of_Memory on allocation failure.
Empty submit needs no successor. These error paths extend Rust's input domain.

## Ownership and cost

Initialize a fresh owner with a stored allocator that outlives it. Mutate by
pointer. A zeroed owner is uninitialized. Defer destruction after successful
init or clone. Release each buffer, entry and pointer table once and zero
the owner. Plain assignment aliases storage. Deep clone all owned bytes
and entries, unwinding partial clones on failure. Equality compares logical
values including option tags, independent of capacity, addresses and allocator.

Use a geometrically growing array of pointers to separately owned stable
entries. Grow each content buffer independently. Table growth copies only
pointers. Submit prepares the entry and table space before moving the composer
buffer and clearing its source. Start prepares an empty entry. Publish count
and next_id only after all fallible work. Release provisional allocations on
every failure. Never copy history for rollback or snapshot it on ordinary updates.

Expose read-only indexed access with absence out of range. Entry addresses
survive table growth until destruction. Borrowed text expires on successful
mutation of its buffer or owner destruction. Inputs can alias any live view.
Stage the entire splice before replacing C. For growing append, copy old
bytes and chunk into new storage while old bytes remain live, then swap and
free. With spare capacity use overlap-safe copy before publishing length.
Failure preserves prior borrows and ownership. Never retain caller storage.
For reachable histories target lookup and finish are constant time. Across
appends to one initially empty entry, growth copies O(total bytes) with
O(log(total bytes + 1)) allocations. No per-chunk scan of prior content.

## Acceptance matrix

| Evidence | Required cases and checks |
| --- | --- |
| Rust units | Reproduce empty submit, streams 0 and 1, “a” and “other”, finish 0, late “b”, unknown 99 and 猫 submit 2. Reproduce 200 wrapping u64 xorshift steps from 0x12345678 (left 13, right 7, left 17), seed % 6 operations in source order, IDs % 20 and full unsigned navigation. Check well-formedness after every step. |
| Stream oracle | Generate 240 fresh cases from 0x0123456789abcdef with the same shifts. Select a, 漢, 😀 or U+FFFC by low two bits and bits 8–9, finish by bit 16, nav by (seed >> 24) % 5, empty when zero-based i % 7 = 0. Empty submit, optional scalar edit with byte cursor, submit, start, append chunk, optional finish, append scalar, append 999, navigate. Compare independent expected rows in runStream order, including next_id, count, each id, role 0/1/2, streaming bit, scalar count and code points, composer scalar count, anchor, head, absent 0 or nav+1 and Normal bit. Also check intermediate raw bytes and selection before submit. |
| Byte matrix | Enumerate every from/to pair from 0 through EOF+1 on mixed 1/2/3/4-byte text, including reversed pairs. Independently vary anchor/head across interiors, EOF, past EOF and max(uint). Check exact splice, rejection identity, deletion, empty edits, combining marks, CRLF and no normalization. Reject isolated continuation, truncated, overlong, surrogate and above-U+10FFFF bytes atomically. |
| Isolation and consumer | Interleave two live IDs across a user submit and navigation. Finish in reverse order. Exercise empty chunks, user, stale, future then allocated, max(u64), repeated finish, empty navigation, zero, last and max(uint). Check all fields after each call. Cover both consumer tests, whitespace, replacement of existing draft, independent sessions and clone surviving original destruction. |
| Predicate and limits | Fixtures for sparse, reordered, duplicate and too-large IDs, each excessive selection endpoint, arbitrary modes, System and nonstandard flags. Test last representable successor and overflow with checked helpers or injected limits without huge allocations. |
| Ownership and cost | Self-append and substring aliases with and without growth, overlapping composer edits, cross-entry inputs, caller buffer mutation. Force table relocation. Track stable addresses, allocation counts and copied bytes over doubling runs of tiny appends with large unrelated history. |
| Fault injection | Fail each allocation in turn through first success for init, edit, submit, start, growing append and deep clone. Compare complete pre-state, borrows and live allocations, retry successfully, then destroy. Require zero leaks, invalid frees and double frees on every exit. |
| Public example | A small standalone caller under example/ submits “hi” as 0, starts 1, appends “a”, finishes, tries “b” and 99, then prints ordered (0,User,“hi”,false) and (1,Assistant,“a”,false), next_id 2 and empty composer. Check errors, defer cleanup and use only public accessors. |

## Proof and replay gates

In `proofs/Stream.lean` model ordered lists of messages and bytes with Nat
indices and explicit edit validity. Prove the four invariants above by
transition, including the exact prefix/suffix splice, transfer on submit,
unchanged old indices and new tail lookup, absent lookup beyond length,
equivalence of matching by ID and dense indexing, navigation bounds,
non-target and finalized preservation, role isolation under reachable flags,
unique IDs below next_id and checked successor below 2^64. Treat rejected
steps as identity. Audit theorem dependencies through Raven, with no sorry,
admit or new axioms. Report UTF-8 validation assumptions, machine conversions,
allocation and lifetime checks separately from the mathematical proofs.

In `stream.qnt` use an independent bounded list model with literal byte
sequences and scalar boundaries, ordered entries and explicit options. Record
op = "init" initially, then every operation and all inputs in its post-state.
Include returned ID presence/value, selection, navigation and mode. Limit
input choices to fit the model bounds without truncating real results.
Define `safe` over reachable invariants plus transition checks against the
prior state for conservation, isolation, results and ignored steps. Provide
deterministic `_run` witnesses for invalid boundaries vs interior selection,
empty submit/navigation, clamped navigation persisting through submit,
interleaved streams with intervening user entry, stale finish and late chunk.
Assert concrete expected bytes, flags and IDs in those runs.

In `replay/` decode ITF via vendored Raven Quint Odin callbacks. Initialize
a fresh real owner per trace outside the step arena. Dispatch only decoded
inputs, reject unknown operations and never construct actual results from
expected fields. Compare initialization and every post-state including all
ordered entry bytes, roles, flags, IDs, count, next_id, composer, directed
selection, optional index, mode, well-formedness and returned options/errors.
Release state even on mismatch. Require 100 traces of 60 actions at seed
12345, 100 initial comparisons and 6,000 transition comparisons. Report
sampled coverage separately from proofs. Retain failing path, seed, step and
field diff, shrink deterministic failures and replay before and after repair.
Only a minimized regression belongs under tests in a later implementation stage.

### Planned foreground checks from repository root

These commands depend on future sources. Capture each complete combined log
under `.raven/stream-<check>.log` with command and terminal exit status.
Record the full path and status per check. Missing or partial output cannot
pass. The coordinator owns `mise run test`.

```sh
odin check odin/stream -no-entry-point
odin test odin/stream -out:.raven/stream-test
odin run odin/stream/example -out:.raven/stream-example
RAVEN_LEAN_SRC=odin/stream/proofs .raven/raven lean prove odin/stream/proofs/Stream.lean
quint typecheck odin/stream/stream.qnt
quint test odin/stream/stream.qnt --main stream --match '_run$'
odin check odin/stream/replay
RAVEN_RUNNER=odin/stream/replay .raven/raven quint test odin/stream/stream.qnt safe 100 60 12345
```
