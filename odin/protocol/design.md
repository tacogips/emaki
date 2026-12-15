# Headless command protocol

Design for Odin dev-2026-12 on 64-bit macOS. The Metal host, a remote client
and a deterministic replay runner should all observe the same transitions.
This is a source review and acceptance contract. No implementation or
verification result is implied.

## Boundary and source review

The baseline is 6937479 under `.raven/protocol-reference/crates/emaki-core/src`.
`protocol.rs` defines 20 commands, three media alternatives, two target kinds,
dispatch, two sequence runners and a frame. `protocol/wire.rs` supplies field
order and signedness. `protocol/tests.rs` supplies six regression scenarios.
Retain those operations and frame observations. Replace the escaped line
grammar and the lossy single-change classification. No wire compatibility,
transport, file access, media decoding, playback clock, layout provider,
Gekko, AppKit, Metal or GPU dependency. Canvas commands edit the independent
drawing, never a fourth InsertElement media kind.

One package owns the public Command, Engine, codec and observation API.
Keep representation helpers private. A separate importing consumer and
`replay/` use only public operations. Follow ODIN-PACKAGES.md. As in
`rich_editor/compose.odin`, compose around `rich_commands` (rc). Use
`document` for byte boundaries and selections, `rich` for element mapping,
validation and seek, `editor` for defaults and differential behavior,
`drawing`, `stream` and `lasso` for their respective operations. Accept
their headless transitive dependencies. Keep model and verification imports
out of production. No second mutable editor, parallel undo log or cloned
backend for change detection.

The following decisions resolve conflicts found in the sources.

* Rust predicts history pushes and remaps only when bytes differ. rc.edit
  records nonempty identical replacements and maps the replaced interval.
  Let rc own the paired history. Distinguish an identical replacement from
  an empty insertion at a caret.
* rc.insert_element replaces a selection with a block. Protocol insertion
  preserves selected text, inserts inline at an independent anchor and must
  undo to the original directed selection. Temporarily moving the caret
  before recording history would save the wrong selection.
* rc.transition swaps entire stores, including next ID and video position.
  IDs issued on abandoned branches must stay retired. A seek is runtime
  state of that identity and survives unrelated undo and redo.
* Rust can report changes for repeated seeks, empty composer edits and
  repeated lasso hits, yet miss scrolling or clearing a lasso. Stream finish
  reports a match even on a completed entry. Derive patches from effects.

## Public calls and lifetimes

Expose init, destroy, dispatch(Command), dispatch_encoded([]u8), encode,
decode, snapshot and indexed row accessors. A direct or coded sequence is
an ordered fold of the same dispatcher. Return one result per attempted
command, stop on first error and report its index. Earlier commits stand.
A caller retaining a sequence must keep all future inputs valid across
earlier mutations. A single call may freely alias live engine views.

Use a native Odin union of 20 named payload structs, including distinct
empty structs. InsertElement contains a union of rich.Image, rich.Video
and rich.Custom. Lasso uses lasso.Point and a box with a TextSpan or
MediaElement union, converted to lasso.Target in checked scratch storage.
No public untyped payloads. A nil union is invalid. Use an explicit option
for poster and for returned IDs. Zero is a valid stream ID.

* Engine, Encoded and Decoded are zero-initializable single-owner values.
  No copying live owners, concurrent mutation or reentry. Store a supplied
  free-capable allocator whose state outlives each owner. Init copies
  validated initial text, starts rc with nil store, drawing ID 0 and empty
  title, a fresh stream, zero scroll and absent lasso. Partial init unwinds
  to zero. Each destroy recursively releases and zeroes, safe to repeat.
* Encode into independently owned exact bytes. Decoded owns a frame copy
  and aligned typed lasso arrays. Strings borrow the copy. A command view
  expires on successful replacement or destroy of Decoded. Build outputs
  separately before retiring even an aliased live destination. Failure
  preserves destination and views. Release all staging on every exit.
  dispatch_encoded keeps decoded storage alive through dispatch.
* Direct arguments, including nested data, are read-only for the call.
  Stage every retained value before its source can be invalidated. Delegate
  self-borrowing to owners with explicit alias guarantees. Never read an old
  borrowed row after mutation. Snapshot is a read-only, allocation-free view
  with scalar values and borrowed rows or indexed access. It expires on
  the next changed dispatch or destroy. A consumer needing persistence
  copies the desired fields before dispatch. Patch and result are values.
* Validate first, then reserve and prepare, then perform the last fallible
  owner operation. After success only infallible moves, scalar updates and
  frees remain. No allocation to discover a patch after commit. Check size,
  index, revision and ID arithmetic before narrowing or incrementing. Map
  invalid command, malformed frame, invalid UTF-8, limit, missing block,
  invalid data, exhaustion, overflow and allocation errors distinctly.
  Errors carry no changes or ID and preserve all state, prior views and
  future history behavior. A legal miss is a successful empty patch.
  Never turn an unavailable dependency or failed allocation into a miss.

## Canonical command bytes, version 1

One slice is one frame. Bytes 0..3 are ASCII EMP followed by byte 1.
Byte 4 is the command tag below (decimal). Payload follows immediately.
All multibyte scalars are little endian, signed integers use two's
complement. U is u64, I is i32, L is i64, B is one byte 0 or 1.
S is a u32 byte length followed by exactly that many valid UTF-8 bytes.
No normalization, terminator, escape, alignment, padding or implicit fields.
All text including custom payload uses S. Embedded NUL, CR/LF, whitespace,
backslashes and literal U+FFFC are ordinary bytes. Invalid UTF-8 is refused.
Offsets and indices use U with checked conversion to uint. IDs and times
remain u64. Empty cells consume zero bytes.

| Tag | Command | Fields in order |
|---|---|---|
| 1 | InsertText | S text |
| 2 | DeleteBackward | |
| 3 | DeleteForward | |
| 4 | SetSelection | U anchor, U head |
| 5 | Undo | |
| 6 | Redo | |
| 7 | ScrollTo | L top |
| 8 | InsertElement | U anchor, media |
| 9 | SeekVideo | U id, U t_ms |
| 10 | CanvasAddRect | I x0, I y0, I x1, I y1 |
| 11 | CanvasDelete | U id |
| 12 | CanvasUndo | |
| 13 | CanvasRedo | |
| 14 | ComposerInsert | S text |
| 15 | Submit | |
| 16 | StartStream | |
| 17 | AppendStream | U id, S chunk |
| 18 | FinishStream | U id |
| 19 | NavigateHistory | U index |
| 20 | LassoSelect | u32 point count, points, u32 target count, targets |

Media begins with one byte. 1 Image carries S src, S alt. 2 Video carries
S src, B poster_present, S poster only when present, U duration_ms,
B playing, U position_ms. 3 Custom carries S kind, S payload. Require
zero-length inactive poster on direct input. Preserve initial video fields
exactly, including present empty poster and position beyond duration.
A point is I x, I y. A target is four I endpoints in rectangle order,
then byte 1 and U block_id, U from, U to for text, or byte 2 and U id
for media. Preserve order, duplicates and raw endpoints.

Maximum frame including header is 1,048,576 bytes, each S at most
262,144 bytes, each lasso count at most 4,096. This also bounds the
point/target product. Apply identical encoded-size and field checks to
direct commands and encoding. These are per-command limits, independent
of accumulated state. Check the outer bound before scanning. First pass
without allocation must consume the whole frame, validate every tag,
flag, length, scalar and UTF-8 field, and reject trailing bytes. Check
width against remaining before advancing. Reserve four bytes for target
count when checking points, use minimum 25 bytes per target then validate
each actual alternative. Check typed allocation products separately.
No native struct casts. Reject unknown versions, legacy lines, prefixes,
concatenations and alternate spellings. For example, empty InsertText is
`45 4d 50 01 01 00 00 00 00` in hex. Require both
decode(encode(c)) = c by value and encode(decode(b)) = b for accepted b.

## Reviewed transition invariants

Define F as the following complete public projection. Patch is a set of
changed groups plus the resulting document revision. Return a separate
optional newly issued ID with domain on creation only. For each group g,
g belongs to the patch iff F_before[g] differs by value from F_after[g].
The revision field is metadata even for an empty patch. Replacing just
the marked groups from the new snapshot reconstructs the entire new F.
A client can therefore refresh multiple groups in one step.

| Group | Values |
|---|---|
| Document | UTF-8 text, rc revision, complete rc.history including effective and core depths, charge and reduction |
| Selection | directed anchor and head in bytes, selected substring |
| Scroll | effective f32 top |
| Rich | ordered IDs, positions, display, metrics, all media fields including poster presence and current video state, next public ID |
| Canvas | ordered shape IDs and rectangle endpoints, fill, next ID, undo and redo depths |
| Composer | draft, directed byte selection, optional navigation index, mode |
| Entries | ordered stream ID, role, content and streaming flag per row, next ID |
| Lasso | optional result, expanded text, block ranges, ordered media IDs and crop |

Use saved scalar facts, affected-row comparisons and owner guarantees to
compute this delta. For restored rich rows, stage a comparison image if
needed before crossing the commit point. Compare nested values, never
pointer identity or hashes alone. No whole-stream copy for an append.
An unchanged patch must also leave future dispatch behavior unchanged.
For equal initial states and valid commands, direct and coded paths must
agree after every prefix on error, issued ID, patch, F and continuations,
assuming sufficient resources. Test allocation failures separately since
the codec adds allocation sites.

### Document and media

1. Clamp each selection endpoint independently down to a UTF-8 boundary
   with rc.set_selection. Insert replaces the ordered range and collapses
   after inserted bytes. Delete a selection or use document previous/next
   scalar boundary on the rc document, rc.edit with the matching event and
   cursor at the lower bound. Skip empty cuts with empty insertion before
   rc can advance revision. A nonempty replacement, even byte-identical,
   advances revision once and records history. A typed marker has no
   registration. Replacing a registered marker with raw U+FFFC removes
   its identity. Undo restores it.
2. Keep rc as sole history owner. Use rc.undo/redo and its effective
   depths, including the 1,000-entry rich cap and document byte trimming.
   Never fall through to older core-only history. A committed new edit
   clears redo. Selection, scroll, seek, lasso, stream and canvas do not.
   Every restored anchor points to one distinct complete marker in that
   image. Successful undo/redo advances revision once.
3. For inline insertion floor the explicit anchor p. Prepare a fresh
   rich store for the post-insertion text. Use document operations on
   temporary text, rich.map_element on existing rows for the insertion,
   then append the new row with the engine's next public ID, .Inline
   and rich.clamp_metrics(1,1,1). Validate and deep-own via
   rich.store_restore. Protocol exposes no formatting or runtime player
   commands, so spans and blocks are empty and playback side tables use
   defaults. Call rc.edit once for [p,p) with rich.PLACEHOLDER and cursor
   p+3 while the original selection is still live. On success exchange
   the prepared whole store with the mapped live store and destroy the
   displaced one. The rc history image already owns the genuine prior
   store. Isolate this integration in one private adapter. rc has no
   public inline registration hook. Use the exposed document for reads
   and the store for this ownership transfer and rich.seek_video only.
   Never write private stack entries, store arrays or allocator counters.
4. Issue public rich IDs monotonically from 1, increment only on commit,
   refuse exhaustion. Never derive the next ID from a restored store.
   Seek requires a live Video with that ID. Compare min(t,duration) to
   current position before changing anything. Preserve playing, revision
   and stacks. Keep the latest changed seek per ID outside undoable
   content, reserve before first use and reapply via rich.seek_video
   when that ID returns from history. Only scalar ID/time pairs persist,
   at most one per ever-seeked ID until destroy. This trades session
   storage for stable replay across removal and restoration. Never apply
   to an absent, abandoned or different element.
5. Use editor.config_default line height and DEFAULT_VIEWPORT_HEIGHT
   (20 and 600). For the uniform headless surface clamp f32(top) to
   [0,max(0,line_count*20-600)]. Re-clamp after document changes, reveal
   the head row on text insertion, deletion and history traversal using
   the editor's top/bottom rule. Explicit selection and inline insertion
   do not request reveal. Use document line queries. Verify against
   editor.Engine on ordinary traces. Its heightmap growth can trap on
   allocation failure, so keep that engine out of the live transaction.

### Independent domains

* Drawing owns add_shape(Rect with endpoints converted to f32 and absent
  fill), delete_shape, undo and redo. Preserve endpoint order and native
  rounding. First ID is 1. Return it from add. Deletion and restoration
  preserve order and identity. Undo never lowers next_shape_id.
* ComposerInsert calls stream_edit_composer on the ordered selection,
  cursor at start plus inserted byte count. Skip an empty caret edit.
  Submit uses stream_submit_composer. Empty draft does nothing. Otherwise
  move it to a completed User entry, reset draft and cursor and retain
  mode and navigation. StartStream creates an empty streaming Assistant
  without submitting. Both return their actual IDs from one sequence
  starting at 0. Validate chunks even for stale IDs. Only nonempty
  appends to active IDs change content. Only an active finish changes a
  flag. Inspect stream_entry_by_id before mutation. NavigateHistory uses
  stream_navigate_history, clamps to last row, selects Normal and keeps
  draft. Compare both navigation and mode. Empty history is unchanged.
* LassoSelect calls lasso.extract with current document as the sole
  block, ID 0. Preserve native signed geometry, reversed-span handling,
  sentence expansion, media-only results and duplicate hit order. Media
  IDs are surface inputs. A hit on unavailable text is Missing_Block.
  Stage and compare the complete owned Selection, freeing an equal
  candidate or the displaced result with selection_destroy. No hits
  clears a previous result. Presence follows has_crop, including empty
  text. This is the last extraction, a historical value independent of
  later edits. Never use its ranges to slice a newer document.

## Acceptance matrix

Each row is a required witness. Derive fixtures from the reference
operations and the byte table above independently of production helpers.
Hand-write both typed inputs and literal byte vectors, with expected
results and observations. Feed the two forms to separately initialized
engines. Check decode against the typed fixture, encode against the literal,
and dispatch both. Deep-copy F before each step in the harness. Derive
expected changed groups independently by field comparison, reconstruct F
from the patch and refreshed groups, and compare to both live snapshots.
Use explicit expected states as well so two paths sharing a bug fail.

| Area | Required cases and checks |
|---|---|
| Inventory | Every tag 1 through 20, each media and target tag, both poster cases including Some(""), both bool values, mixed targets. Require coverage by explicit name and number. Include a real effect for every mutator and legal misses where applicable. |
| Reference suite | Port every_variant_roundtrips, fixed_seed_roundtrips_and_execution (500 steps, xorshift seed 0x12345678), malformed_rejected, stream_scenario, unicode_whitespace_and_rich_undo and identical_replacement_then_undo_keeps_element. Check every prefix. Reject all legacy malformed lines and binary analogues. |
| Text and scroll | Empty and multiline text, LF, CRLF, spaces, tab, backslash, NUL, NBSP, em space, combining sequences, emoji, CJK, U+FFFD and U+FFFC. Sweep reversed selections, interior bytes and max U. Delete both directions at boundaries. Compare with editor on 40 lines including negative and maximum L, clamped repeats, caret reveal and shrinking content. |
| History and identity | In hello insert video 1 at 0, select 3..4, replace h by h, undo, seek 1, undo insertion, verify stale seek misses, redo and verify latest position. Undo then branch to video 2, seek 1 must miss. Repeat with reversed nonempty selection away from anchor and verify exact undo selection. Stack multiple anchors at one byte, move, delete, restore, replace marker by raw marker. Force byte eviction and 1,001 pushes, exhaust effective undo, redo and branch. |
| Media | Inspect all fields for empty image src, custom delimiters, absent vs empty poster, playing, zero duration, maximum U times, oversized initial position, clamped and repeated seek, seek on image or missing ID. Seek across unrelated edit, undo, redo and deletion. No text revision for seek. |
| Stream | Start 0, append hi, empty submit leaves 0 active. Interleave another start, nonempty submit and out-of-order appends. Check roles, returned IDs, draft, cursor, mode, index and flags. Finish twice, append empty, stale, future, finished, User and malformed chunks. Navigate empty, maximum, repeated and with live draft. |
| Drawing | Signed extrema, reversed and degenerate rectangles, two adds, delete first, restore order, redo, undo and branch. Missing delete and empty traversals yield no patch. Verify next ID and independence from same-numbered media and stream rows. |
| Extraction | Mixed polygon from reference, edge touch, fewer than three points, raw reversed spans, interior Unicode offsets, maximal coordinates, repeated media, same text with different crop, media-only hit, equal repeat, miss clears once. Missing block hit fails atomically, non-hit is ignored. Edit after hit and check historical bytes. |
| Canonical refusal | Every strict prefix and extra suffix, wrong magic/version, invalid outer and nested tags, flag 2, missing poster bytes, overlong UTF-8, surrogate, lone continuation, truncated scalar, endian-sensitive vectors, u32 max lengths/counts, exact bounds and one beyond for each limit. Exercise outer size with several fields where realizable, otherwise oversized garbage. Check no allocation on rejected frame scan. Reject invalid direct unions and inactive data too. |
| Aliasing and failure | Poison and free source bytes after each call. Reuse live document and media strings, composer and entry substrings during growth, lasso text, encoded and decoded buffers during replacement. Fail each successive allocation in init, encode, decode, coded dispatch, anchor insert, seek table growth, edit, undo/redo, drawing branch, submit, append and extraction. Check old borrows, bytes, full F, subsequent undo/redo and retry against control. Test exhaustion via private fixtures. Destroy twice and require zero leaks. |
| Consumer and cost | Import from a separate main package, create, encode, decode, dispatch, inspect rows and IDs, handle errors and release all owners. Check private helpers stay hidden. Inspect transitive source list and linked libraries. Growing unrelated stream or canvas data must not cause copies on seek, navigation or append. |

## Proof and replay gates

In `proofs/Protocol.lean` model the paired document/anchor image,
directed selection, bounded undo and redo lists, monotone issue counter
and latest seek by ID. State premises for valid scalar cuts, map survival,
native history trimming and representable arithmetic. Prove by induction
over reachable transitions that all live and saved IDs are unique within
each image and below the counter, deletion removes covered identities,
and insertion after undo cannot revive an abandoned ID. Prove undo/redo
restore paired content and recorded selection subject to retained history,
while the latest seek survives for restored IDs. Include the identical
replacement and empty-edit distinction. For ordered streams prove fresh
issuance and that append/finish affect only the addressed active row,
including repeated finish and empty append. Prove patch reconstruction
and exact emptiness for these transitions using independently defined
effects and projection. Lift a one-step codec left-inverse premise to
prefix agreement. No sorry, admits or new axioms. This last theorem is
conditional on codec correctness. Native decoding, allocator behavior,
geometry and f32 conversions need executable tests.

In `protocol.qnt` use small independent scalar-token documents with byte
widths, marker identities, saved images and directed selections. Include
branching, seek, draft, interleaved streams, navigation, canvas order and
history, and fixed lasso fixtures with independently calculated outcomes.
Use explicit operation and all inputs in the post-state, starting with
op = "init". Define safe over current and saved images, fresh identities,
active-row isolation, revision and exact patch effects. Keep random state
sizes within actual native bounds. Include deterministic *_run witnesses
for all tags, stale IDs, misses, repeated commands and divergent branches.

The separate ITF runner decodes inputs only, calls real public operations
on direct and coded engines and checks init and every step against the
model. Compare all modeled fields, actual result and patch, plus full F
between engines. Never seed actual observations from expected fields.
Copy retained trace borrows. Reject malformed actions. Tamper with one
expected ID and one patch to demonstrate detection. Report per-tag counts
of successful changes, misses and errors, trace counts, seeds and maximum
depth separately from Lean coverage. Preserve failures under .raven with
step and seed. Shrink deterministic failures against the compiled runner
and replay before and after correction. Keep any approved regression
fixture under the target's tests directory.

### Planned foreground checks

Run after implementation from the checkout root in the pinned environment.
Use the resolved `$HOME/.builds/odin/emaki/tmp` for private scratch and
.raven for outputs. Record each command, terminal status and complete log
path. Missing traces, incomplete logs or a running process cannot pass.
The coordinator owns mise integration and `mise run test`.

```sh
odin test odin/protocol -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-debug
odin test odin/protocol -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-speed
odin build odin/protocol/consumer -vet -out:.raven/protocol-consumer
.raven/protocol-consumer
otool -L .raven/protocol-consumer
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/protocol/consumer --require odin/protocol --forbid vendor/gekko
.raven/raven lean prove odin/protocol/proofs/Protocol.lean
.raven/raven quint check odin/protocol/protocol.qnt
odin build odin/protocol/replay -o:speed -vet -vet-packages:main -out:.raven/protocol-replay
traces=$(mktemp -d .raven/protocol.XXXXXXXX)
quint test odin/protocol/protocol.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
.raven/protocol-replay "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/protocol/replay .raven/raven quint test odin/protocol/protocol.qnt safe 100 60 12345
```
