# Undo by edit and an in-place text splice

Slice `emaki-undo-by-edit`, base `69a548ae`, designed 2026-12-31, revised the same day after the design review (section 13).
Line numbers are those of the base.

This slice delivers steps 1 and 2 of work order B2 completely and hands step 3 over in writing (section 11).
The text stays one contiguous buffer. The rich editor, `odin/protocol` and their snapshot history do not change.

Checked prototypes lie in `prototype/` of the slice's notes directory. Copy them, do not retype them:

| File | Goes to | State |
|---|---|---|
| `EditHistory.lean` | `odin/document/proofs/Emaki/` | proved, 52 theorems, axiom audit clean |
| `undo_cases.qnt` | `odin/editor/` | 4 named runs pass; 1,000 random samples hold; 104 traces replay on the **base** engine |
| `code_ime.qnt` | `odin/workspace_host/` | 21 named runs pass; 300 random samples hold |
| `CodeIme.lean`, `CodeImeOracle.lean` | `odin/workspace_host/proofs/` | proved; the oracle prints the numbers of section 7.3 |

## 1. The gap, verified in the code

| # | Fact | Where |
|---|---|---|
| G1 | A recorded edit is charged `128 + len(before) + len(after)` and copies both texts | `odin/document/history.odin:113-118`, `:132-142` |
| G2 | From 16 MiB on, one letter exceeds the 32 MiB budget, so nothing can be undone | `history.odin:34`; `odin/editor/editor.odin:729-738`, `:758-760` |
| G3 | Every edit builds a new text and scans all of it twice for LF | `odin/document/document.odin:491-498`, `:542-558` |
| G4 | Undo restores the recorded text, also after unrecorded edits. A bare inverse edit is wrong | `editor.odin:894-922`; `editor.qnt` `do_undo`, `do_redo` |
| G5 | Restore publishes `.Reset`, resets the lexer, keeps composition and raw decorations | `editor.odin:922-926`, `:1474-1485` |
| G6 | An insertion may borrow from the document, from the decoration store or from a redo entry that the edit frees | `editor.odin:649-651`; `styles_review_test.odin:109-140` |
| G7 | The IME decides a settlement by comparing both whole texts of the newest entry | `odin/workspace_host/code_ime/code_ime.odin:271-279` |
| G8 | `code_ime.qnt` and `CodeIme.lean` charge both documents | `code_ime.qnt` `charge`; `CodeIme.lean` `charge`, `cost`, `settleIn` |

**Found here, missing in both research reports:**

- **A load is an unrecorded edit.** `engine_set_doc` replaces the whole text and keeps both stacks
  (`editor.odin:440-473`, `inv_load` in `editor.qnt`). The bridge must therefore cover loads.
- **The random replay hardly tests this.** The 100 traces of `editor.qnt` (seed 12345) contain 14 successful `replace`
  steps. Nearly every restore that crosses an unrecorded change does so because of a load. `undo_cases.qnt` imports the
  unchanged oracle and draws only valid edits: 1,953 edits, 385 undos and 195 redos across unrecorded changes.
- **`History` is shared.** `rich_commands/commands.odin:430-444` and `protocol/engine.odin:598-608` need whole texts. So
  the snapshot entry stays, and the code engine gets a second kind of entry on the same stacks.

## 2. User journey

1. The user opens a 16 MiB log and types 1,000 letters. Today none can be undone. Afterwards all can, one by one, and redone.
2. The user composes Japanese text in the Code pane of a large file and settles it. Today the settlement is refused when
   both texts exceed the budget. Afterwards it is accepted.
3. The program makes an unrecorded change or reloads the text, and the user presses undo. The result is the recorded text
   and selection, exactly as today.
4. A letter in a 16 MiB file moves the text after the caret once and reads no unchanged byte.

## 3. Invariants

- **I1 Exact restore.** Undo gives the recorded before text and selection, redo the after text and selection, whatever
  unrecorded edits or loads happened since.
- **I2 Same publication.** Revision, transition (`.Edit` or `.Reset`), line count, scroll, composition, lexer and
  decorations change as today.
- **I3 Budget.** `total` = charges of all entries + charge of the pending steps, and `total <= budget` after every operation.
- **I4 All or nothing.** If any allocation is refused, then text, line index, both stacks, pending steps, selection,
  composition, decorations, revision and transition are unchanged, and earlier borrows of the document stay valid.
- **I5 Index.** After every edit `line_starts` equals a fresh build.
- **I6 No scan.** An edit reads no unchanged text byte except to move it. LF and UTF-8 checks read only edit texts.
- **I7 Pending only with entries.** If both stacks are empty, there are no pending steps and `at_before` is false.
- **I8** `at_before` implies that the redo stack is not empty.

## 4. The history

### 4.1 State

A **step** is `(from, removed, inserted)`. The **anchor** is the last recorded or restored text. **Pending** steps lead from
the anchor to the live text. The **bridge** of an entry leads from the after text of the entry below it to its own before text.

`at_before` says which text the anchor is: the before text of the next redo entry (after an undo) or the after text of the
newest undo entry (after a recorded edit or a redo).

| Operation | Steps applied to the live text | Afterwards |
|---|---|---|
| undo | pending backwards; if `at_before`, the bridge of the redo top backwards; the undo top backwards | entry moves to redo, pending empty, `at_before = true` |
| redo | pending backwards; if not `at_before`, the bridge of the redo top forwards; the redo top forwards | entry moves to undo, pending empty, `at_before = false` |
| recorded edit | the edit | new entry with bridge `(at_before ? bridge of the redo top : none) + pending`, and no bridge when the undo stack is empty; redo and pending cleared, `at_before = false` |
| unrecorded edit, load | the edit | one more pending step if any entry is retained, else nothing |

An empty edit makes no step and no entry, recorded or not. It still raises the revision, as today.

### 4.2 Charge and eviction

```
step charge = 24 + removed + inserted           (24 = size_of(Edit_Step))
entry       = 128 + removed + inserted + the step charges of its bridge
pending     = the step charges of the pending steps
```

The brief says "bridge bytes". They include the 24 byte record, because otherwise many one-letter steps would hold about 25
times the memory that they are charged.

Eviction keeps today's order: oldest undo entries first, then oldest redo entries, while `total > budget`; `reduced` is set.
Three cases are decided **before** anything is copied:

| Case | Condition | Result |
|---|---|---|
| Evicted | recorded, `128 + removed + inserted > budget` | both stacks and pending empty, `total = 0`, `reduced = true`. The edit is applied. Same as today |
| Alone | recorded, own part fits but with its bridge it exceeds the budget | all older entries would go anyway: clear both stacks, store the entry without a bridge, `reduced = true` |
| Dropped | unrecorded, all pending charges exceed the budget | both stacks and pending empty, `reduced = true` |

When trimming empties both stacks, pending is cleared too (I7).

**Consequence to state openly.** Without unrecorded edits every entry costs at most what it costs today
(`charge_le_snapshot`), so no undo step is lost. With large unrecorded replacements the bridge costs memory that today's
history does not count. Several complete replacements of a file of many MiB can then evict entries that survive today. I1
still holds for all that remain. The only production load through `engine_set_doc` is `metalview/input.odin:414`.

## 5. Public API

### 5.1 `odin/document/history.odin` (snapshot history: same behaviour)

- `History_Entry` gains `edits: ^Edit_Payload` (nil for a snapshot). `entry_destroy`, `entry_clone`, `entry_equal` and
  `retain_stack` handle both kinds.
- `History` gains `linked: bool`, set only by `edit_history_init`. `history_push`, `history_push_evicted`, `history_undo`,
  `history_redo`, `history_trim`, `history_reset`, `history_clone` and `history_clone_projection` begin with
  `ensure(!h.linked, ...)`: on a linked history they would break the chain of steps. Their bodies move into private
  procedures that `edit_history.odin` shares (`push_entry`, `trim`, `clear_stacks`, the clone helpers).
- `entry_view`, `entry_matches_view`, and through them `history_undo_at` and `history_redo_at`, `ensure` that the entry is a
  snapshot (`edits == nil`), so nobody reads empty texts by mistake.
- `move_top` reads `payload.refs` (`:575`), which is a nil dereference for an edit entry. Add the private
  `entry_refs(e) -> uint`, which reads the count of whichever payload is present, and use it there. `retain_stack` (`:255-256`)
  has the same dereference. A plain `History` with edit entries, as in `document/replay`, runs through `move_top`.
- `push_entry` keeps the redo clearing that `stale-redo` in `tests/code_editor/check.py` removes, and the engine reaches it
  through `edit_history_commit_record`. Otherwise that control no longer tests the Code pane.
- Depth, total, budget and `reduced` queries work for both.

### 5.2 `odin/document/edit_history.odin` (new)

```odin
Edit_Step :: struct {from, removed, inserted: uint} // lengths in bytes
EDIT_STEP_BYTES :: uint(size_of(Edit_Step))
#assert(size_of(Edit_Step) == 24)

// steps = the bridge, then the entry's own step. text = removed then inserted bytes of each step, in step order.
// lifetime: reference counted like Snapshot_Payload; allocator outlives the last reference.
Edit_Payload :: struct {steps: []Edit_Step, text: []u8, allocator: runtime.Allocator, refs: uint}

Edit_History :: struct {
	using core: History,        // ^Edit_History converts to ^History; total includes pending_bytes
	steps: [dynamic]Edit_Step,  // pending
	text:  [dynamic]u8,         // pending, laid out like Edit_Payload.text
	pending_bytes: uint,
	at_before: bool,
}

// Borrowed; expires on the next mutation.
Edit_View :: struct {
	from: uint, removed, inserted: string,
	before_sel, after_sel: Selection,
	bytes: uint, bridge: []Edit_Step, bridge_text: []u8,
}

edit_history_init             :: proc(h: ^Edit_History, budget := DEFAULT_HISTORY_BYTES, allocator := context.allocator)
edit_history_destroy          :: proc(h: ^Edit_History)
edit_history_reset            :: proc(h: ^Edit_History)
edit_history_clone            :: proc(dst, src: ^Edit_History, allocator := context.allocator) -> Error // deep
edit_history_clone_projection :: proc(dst, src: ^Edit_History, allocator := context.allocator) -> Error // shares payloads, copies pending
// ^History, so that they also serve a plain History with edit entries. They ensure an edit entry.
edit_history_undo_at          :: proc(h: ^History, index: uint) -> (Edit_View, bool) // 0 = oldest
edit_history_redo_at          :: proc(h: ^History, index: uint) -> (Edit_View, bool)
edit_entry_view               :: proc(e: ^History_Entry) -> Edit_View // a popped entry; borrowed from e
// Whether s points into the storage (up to its capacity) of the pending text. False for an empty s.
edit_history_borrows_pending  :: proc(h: ^Edit_History, s: string) -> bool
edit_entry_init               :: proc(e: ^History_Entry, from: uint, removed, inserted: string, before_sel, after_sel: Selection, allocator := context.allocator) -> Error // no bridge

// Recorded edit. stage is fallible and changes nothing visible, commit cannot fail.
Edit_Record_Kind :: enum u8 {Keep, Alone, Evicted}
Edit_Record :: struct {kind: Edit_Record_Kind, entry: History_Entry}
edit_history_stage_record   :: proc(h: ^Edit_History, from: uint, removed, inserted: string, before_sel, after_sel: Selection) -> (Edit_Record, Error)
edit_history_commit_record  :: proc(h: ^Edit_History, r: ^Edit_Record)
edit_record_destroy         :: proc(r: ^Edit_Record) // harmless on a committed or zero record

// Unrecorded edit or load.
Edit_Pending_Kind :: enum u8 {None, Keep, Drop}
Edit_Pending :: struct {kind: Edit_Pending_Kind, step: Edit_Step}
edit_history_stage_pending  :: proc(h: ^Edit_History, from: uint, removed, inserted: string) -> (Edit_Pending, Error)
edit_history_commit_pending :: proc(h: ^Edit_History, p: Edit_Pending)

// Restore. At most three parts, each a run of steps in one direction.
Edit_Route_Part :: struct {steps: []Edit_Step, text: []u8, backward: bool}
Edit_Route :: struct {parts: [3]Edit_Route_Part, count: int, sel: Selection}
edit_history_stage_restore  :: proc(h: ^Edit_History, undo: bool) -> (route: Edit_Route, found: bool, err: Error)
edit_history_commit_restore :: proc(h: ^Edit_History, undo: bool)
```

Rules for the bodies:

- `stage_record` allocates the payload, its steps and its text at their exact sizes, then calls `reserve_one` on the undo
  stack as its **last** step. `Evicted` allocates nothing.
- `stage_pending` reserves room in `steps`, then in `text`, and writes the new step and bytes **behind** the current lengths.
  The reserve may move `h.text` and free the old array. So `removed` and `inserted` must not point into it: the procedure
  `ensure`s `!edit_history_borrows_pending` for both, and the caller copies first (section 6). Both arrays grow
  geometrically, like `reserve_one`.
  `commit_pending` only raises the lengths, adds the charge and trims. So the removed bytes are copied before the splice moves
  them, and a refusal after staging needs no undo.
- `stage_record` never grows the pending arrays and copies its strings into the payload, so its arguments may borrow from
  anywhere in the history. Growing the undo stack moves entry records, not the payloads that hold the bytes.
- `stage_restore` reserves one slot on the destination stack. Restore moves the entry; it does not clone it. A payload shared
  with a projection keeps its reference count.
- Clearing pending keeps the arrays, but frees them when the text capacity exceeds 64 KiB.
- All sums of lengths are checked before adding and give `.Overflow`.

### 5.3 `odin/document/splice.odin` (new)

```odin
Edit_Shape :: struct {first_line, last_line, text_len, line_count: uint}
// Validates like document_apply_edit. ok = false with .None is a rejection. Reads only the insertion.
document_edit_shape       :: proc(doc: ^Document, edit: Edit) -> (shape: Edit_Shape, ok: bool, err: Error)
// The scalar boundary at or before offset in the text that the valid edit will give. Reads at most 4 bytes per call.
document_clamp_after_edit :: proc(doc: ^Document, edit: Edit, offset: uint) -> uint
// Whether s points into the storage of doc.
document_borrows          :: proc(doc: ^Document, s: string) -> bool

// Staged larger storage; zero when the present capacity suffices.
Document_Room :: struct {text: [dynamic]u8, line_starts: [dynamic]uint}
document_room_stage   :: proc(doc: ^Document, text_len, line_count: uint) -> (Document_Room, Error)
document_room_commit  :: proc(doc: ^Document, room: ^Document_Room) // cannot fail
document_room_destroy :: proc(room: ^Document_Room)

// In place. Cannot fail: the caller has reserved. Asserts range, boundaries and capacity.
document_splice :: proc(doc: ^Document, from, to: uint, insert: string)

// Smallest single replacement on scalar boundaries. Moved from code_ime.
text_replacement :: proc(a, z: string) -> (from, to: uint, text: string)
```

- `document_apply_edit` keeps its contract: shape, copy the insertion if `document_borrows`, stage room, commit room, splice.
- `document_build_edit` goes. Its only callers are `document_apply_edit`, the engine and one test.
- `document_room_stage` allocates **new** arrays of `needed + needed/8 + 64` elements and never grows the live ones, because
  I4 keeps borrows valid. If the second allocation is refused, it frees the first. All size arithmetic is checked, and
  `MAX_TEXT_LEN` holds.
- `document_splice`: with `a` the first index whose start is `> from` and `b` the first whose start is `> to`, starts
  `[a, b)` go, `from + i + 1` for each LF at `i` of the insertion come in, and later starts shift by the length difference.
  `a` and `b` come from binary searches. The text tail moves with one `copy`.
- `first_line` = line at `from`. `last_line` = `first_line` + LFs of the insertion. Both equal today's transition values.

### 5.4 `odin/document/edit_texts` (new package, observers only)

```odin
// Both whole texts of every retained entry, oldest first. ok is false when a removed text does not stand where its step says.
stack :: proc(h: ^document.Edit_History, live: string, undo: bool, allocator := context.allocator) -> (entries: []document.History_Entry_View, ok: bool)
```

It walks the chain from the live text by plain concatenation and must **not** call `document_splice` or the restore code: it
is how the unchanged whole-text oracle judges the new history. Production packages may not import it; the task enforces this
for `odin/document` and `odin/editor`.

### 5.5 `odin/editor`

- `Engine.history` becomes `document.Edit_History`. `engine_history` returns `^document.Edit_History`. Callers that read
  depths, total or budget compile unchanged (checked: a `using` field converts the pointer).
- `engine_apply_edit`, `engine_set_doc` and `restore` move to the new file `odin/editor/edit.odin`, because `editor.odin` has
  1,535 lines. Signatures stay.

### 5.6 `odin/workspace_host/code_ime`

- `replacement :: document.text_replacement`, so the vectors and tests keep their name.
- `recorded(c, from, removed, inserted)` checks that the undo depth is above 0 and that the **own** step of the newest undo entry
  equals `(from, removed, inserted)`, read with `edit_history_undo_at`. `project` passes `base[from:to]` as `removed`. The bridge is
  not looked at. An entry legitimately carries one after an unrecorded edit, a load, or the undo of an entry with a bridge,
  and today such a settlement is accepted.
- This suffices to detect an eviction: section 4.2 empties both stacks when the own part does not fit, so the depth is 0. In the
  case Alone the entry stays without a bridge and its own undo is exact, so the settlement is accepted.

## 6. Order of work inside the engine, ownership and failure

**`engine_apply_edit`**

1. Read-only filter and revision limit, as today.
2. `document_edit_shape`. Then the next selection with `document_clamp_after_edit`, and the mapped composition.
3. Copy the insertion if `document_borrows(&e.doc, edit.insert)` or `edit_history_borrows_pending(&e.history, edit.insert)`, and
   use only the copy from here on. The document storage is replaced or moved before the insertion is read, and `stage_pending`
   may free the old pending array in step 4, before `document_splice` reads the insertion in step 5.
4. Fallible, in this order: `document_room_stage`, decoration clone and mapping, then `stage_record` or `stage_pending`. The
   history comes last, because its stack reserve may replace the stack's storage.
5. Commit, nothing can fail: `document_room_commit`, `document_splice`, **then** the history commit, then decorations and the
   other fields. The history commit frees redo entries and the decoration swap frees old tables; the insertion may borrow
   from either (G6), so the splice must read it first. This covers payloads and markers without a copy, because nothing in
   step 4 frees or moves them.

`heightmap.set_line_count` still traps when its allocation is refused. That is documented behaviour and stays.

**`engine_set_doc`**: `document_init(&staged, text)`, the baseline copy,
`from, to, ins := text_replacement(document_text(&e.doc), document_text(&staged))`, `stage_pending`; then swap and commit. The second
argument is the staged text, **not** the parameter `text`: the caller may have borrowed `text` from the pending bytes, and `ins` would
borrow from them too. `removed` borrows from `e.doc`, `ins` from `staged`, and both live until the swap. Skip the comparison when
both stacks are empty. A load reads whole texts, which is allowed.

**`restore`**

1. Depth and revision checks, `stage_restore`.
2. Walk the route once over lengths and the LFs of the step texts to find the largest text length and line count on the way.
   Stage room for both.
3. Commit: room, one `document_splice` per step, then `commit_restore`. The route borrows pending and the payloads, so
   nothing may be freed before the last splice.
4. Selection clamp by length, line count, reveal and `publish_reset`, as today.

| Owner | Owns | Released by |
|---|---|---|
| `Engine` | document, `Edit_History` | `engine_destroy` |
| `Edit_History` | stacks, pending arrays, one reference per payload | `edit_history_destroy` |
| `Edit_Record` | the staged entry | commit moves it, else `edit_record_destroy` |
| `Document_Room` | staged arrays | commit moves them, else `document_room_destroy` |
| procedure frame | copy of a borrowed insertion | `defer delete` |

Do not free or assign a named result in a `defer`. Every borrowed pointer or slice kept in a struct gets a `// lifetime:`
comment. No threads take part. The reference counts keep today's rule: the caller serializes access.

## 7. Models and proofs

### 7.1 Lean

`EditHistory.lean` proves, over texts as character lists:

- `inverse_edit`: the inverse edit of a well-formed edit restores the text.
- `Path.forward_eq`, `Path.backward_eq`: a run of steps can be replayed in both directions.
- `undo_refines`, `redo_refines`, `record_refines`, `unrecorded_refines`: with the relation `Rep`, each operation of section
  4.1 matches the snapshot history, for any bridge and pending steps. A load is one unrecorded edit.
- `drop_done_refines`, `drop_undone_refines`, `empty_refines`: evicting one entry keeps the relation.
- `charge_le_snapshot`: without a bridge the charge is at most the old one.

`History.lean` takes the charge as a parameter and needs no change to its theorems. Extend only the comment of `bytes`.

Not proved: byte offsets against characters, the eviction loop with pending charges as a whole (only its single steps), the
line index and memory. The random Odin tests cover these.

### 7.2 Quint

- `editor.qnt` stays byte for byte unchanged.
- `undo_cases.qnt` imports it. Runs: `unrecordedBetweenTest`, `bridgeBothWaysTest`, `branchAfterUndoTest`, `loadBetweenTest`,
  and the random step `mix`.
- `history.qnt`: the catalogue becomes edit entries. `CHARGE = [130, 129, 129, 135, 266, 130]`. Correct the header table: three
  entries cost at least 387 > 265, so at most two are retained and the budgets stay. `document/replay` builds its entries with
  `edit_entry_init` on a plain `History` and compares step, texts, selections and charge with its own table. It reads the stacks
  with `edit_history_undo_at` and `edit_history_redo_at`, and the popped entry (`main.odin:334`) with `edit_entry_view`.
- The snapshot charge of the rich editor keeps its unit tests in `history_test.odin`. Do not remove them.

`raven.json`:

```json
"models":  "odin/editor/undo_cases.qnt": {"runs": "Test$", "init": "start", "step": "mix", "invariant": "safeCases"}
"replays": "odin/editor/replay": {"inputs": [], "models": ["odin/editor/editor.qnt", "odin/editor/undo_cases.qnt"]}
```

`raven verify --list odin/editor` was run with these lines: it plans the simulation, the runs and both replays, 0 unresolved.

`scripts/formal_parts.json`:

```json
"odin/document/history.qnt": {"replay": "odin/document/replay"},
"odin/editor/undo_cases.qnt": {"min_runs": 4, "replay": "odin/editor/replay", "simulate": [{"init": "start", "step": "mix", "invariant": "safeCases", "samples": 1000, "traces": 100, "steps": 60}], "replayed": {"init": "start", "step": "mix", "invariant": "safeCases", "samples": 1000, "traces": 100, "steps": 60}, "runs": ["branchAfterUndoTest", "bridgeBothWaysTest", "loadBetweenTest", "unrecordedBetweenTest"]}
```

### 7.3 IME charge

`charge = 128 + removed + inserted` of the one replacement. By hand, with `A😀e◌́Z` as the seed:

- `e◌́` (1 + 2 bytes) becomes `かな` (6 bytes): 137. Refused at 136, accepted at 137.
- `かな` inserted after `x`: 134. The older entry `e◌́` to `x` costs 128 + 3 + 1 = 132. Both fit at 266, one at 265.

The Lean oracle prints the same limits. `budgetEvictTest` uses 134. The random budgets become `{0, 132, 270, 33554432}`.

## 8. Tests

Expected values come from literals, from a naive model inside the test or from the oracle, never from the code under test. Run
with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

### 8.1 Fails before, passes after

| Test | Expectation |
|---|---|
| `editor.thousand_letters_undo_at_16_mib` | 16 MiB of 16 byte lines. 1,000 recorded one-letter edits at spread places: depth 1,000, total 129,000, `reduced` false. 1,000 undos give the source, 1,000 redos the edited text built by the test, with the right selection each time. On the base the depth is 0 after the first letter; the test stops there |
| `editor.letter_cost_does_not_depend_on_the_file` | 1 MiB and 16 MiB, after one warm-up edit: a letter copies 1 byte into the history, scans at most 2 bytes for LF, makes the same allocation requests at both sizes and requests at most 1 KiB in all. Moved bytes are `(n - at) + 8 * (rows - row - 1)`, computed by the test |
| `emaki_code_ime.settles_in_a_file_above_half_the_budget` | Text of 1 MiB, budget 1 MiB: refused today. With budget `128 + removed + inserted` accepted, with one byte less refused and unchanged |

Counters, `when ODIN_TEST`, `@(thread_local)`, in `document`: `text_scanned` (bytes read to find LF), `text_moved` (bytes moved in
text and index), and the existing `history_snapshot_bytes` (text bytes copied into entries or pending).

### 8.2 Behaviour that must stay

| Test | What it does |
|---|---|
| `document.splice_matches_fresh_build` | 10,000 random edits on texts up to 2 KiB of ASCII, LF, CRLF, 2 to 4 byte scalars and combining marks. After each, text and index equal `document_init` of a text built by concatenation. Every tenth insertion borrows from the document |
| `document.splice_index_edges` | By hand: LF removed at both ends of the range, insertion at 0 and at EOF, last LF removed, range that ends right after an LF, empty text |
| `document.room_refusal_keeps_borrows` | Refuse each allocation of `document_apply_edit`. Text, index, their pointers and capacities are unchanged; then the same edit succeeds |
| `editor.random_history_matches_whole_texts` | 20 seeds of 500 operations: recorded, unrecorded, load, undo, redo, at budgets 300, 2,000 and 32 MiB. Reference: a list of whole texts with charges computed from section 4.2, bridges kept as plain lists. Compares text, selection, depths, total, `reduced`, transition kind and, through `edit_texts`, all entries |
| `editor.depth_is_never_below_the_snapshot_history` | The same operations without unrecorded ones, next to a snapshot `History` with the same budget: the depth is at least as large |
| `editor.budget_cases` | Evicted, Alone and Dropped of section 4.2, each at the limit and one byte beyond |
| `editor.refused_edit_leaves_everything` | Refuse every allocation index of a recorded edit, an unrecorded edit, a load, an undo and a redo that crosses a bridge. Compare I4, including pending steps, `at_before` and the document pointer; then the operation succeeds. Decorations are present |
| `editor.insertion_may_borrow_anything` | Insertions that borrow from the document, a marker text, a redo entry and the pending text, each as a recorded and as an unrecorded edit, and a load of a text that borrows from the pending text. In the pending cases the test first fills the array to its capacity, so that staging must grow it, and checks that its address changed |
| `editor.shared_payload_restores` | A projection clone and its source undo and redo independently and are destroyed in both orders |

`insertion_may_borrow_anything` uses its own allocator. A resize always moves; every freed or left block is filled with `0xDD` and
returned to the backing allocator only when the test ends. A stale borrow then reads `0xDD` in a defined way. The bad-memory
option of the test runner alone does not prove this: it reports wrong frees, not reads after a free. (Checked with a small
program: a string into a `[dynamic]u8` reads `0xDD` after such a `reserve`, and `^Edit_History` converts to `^History`.)

### 8.3 Existing tests to adapt

These state the old cost or read whole texts from entries. Change the expectation, not the subject:

- `editor_test.odin`: `:206` and `expect_history_equal` read through `edit_texts`. `edits_past_the_history_budget_copy_no_snapshots`
  uses budgets around `128 + removed + inserted`.
- `transition_test.odin`: `transition_edit_avoids_source_copy`, `transition_refused_edit_keeps_full_history_and_retries` (new
  request list) and `transition_builder_refusals_leave_destination_empty` (now for `document_room_stage`).
- `styles_review_test.odin:133`: borrow the inserted text of the redo entry.
- `vim_binding_test.odin:48`, `mac/hop_replay/observe_test.odin`, `mac/vim_replay/observe_test.odin`: build entries with
  engine edits; plain `history_push` now refuses a linked history. Keep the subject, dead slots after an eviction.
- `code_ime_test.odin` `populate`: for each entry insert 6,000 letters recorded and remove them unrecorded. The live text is
  then the seed before and after every undo, and each entry but the oldest has a bridge. Compare payload pointers for
  sharing.
- `projection_and_settlement_match_hand_written_states`: the entry of the first settlement after `populate` with 2 or 128 entries takes
  over the bridge of the redo top, one removal of 6,000 letters. By hand: `e◌́` (3 bytes) becomes `x`, so its charge is
  `128 + 4 = 132` with no populated entries and `132 + 24 + 6000 = 6156` otherwise, and it copies 4 or 6,004 bytes. The later
  entries have no bridge: `漢` and `に` cost 131, `y`, `Q` and `z` 129. The budget that holds one entry becomes `128 + 1`. Undo copies
  0 bytes, because it moves the entry. This test and `refused_settlement_keeps_populated_history` are the regression tests for a settlement
  with a bridge; do not avoid the bridge in `populate`.
- `code_ime_test.odin:267-388`, `seed_retained` and its two tests, `projection_retains_snapshot_storage`: they push snapshots onto the history
  of an engine, which is now refused, or compare text pointers of snapshots. Seed through the engine as `populate` does.
  `Seed_Step` becomes `{None, Record, Unrecorded, Undo}`; the expected step numbers are 1, 2 and `2 * COUNT + 1`. The deep reference comes from
  `edit_history_clone`.
- Replays `editor`, `style_replay`, `vim_replay`, `code_editor`, `mac`, `mac/vim_replay`, `workspace_host/code_ime_replay`: read
  the stacks through `edit_texts.stack` with the text of the engine that owns the history. A false `ok` is a mismatch.

### 8.4 Mutation controls

In `tests/code_undo/check.py`, gated by `scripts/fault_controls.py`. An ordinary run checks the anchors and says that the controls
were left out.

| Name | Fault | Must fail |
|---|---|---|
| `undo-skips-bridge` | undo leaves out the bridge of the redo top | `bridgeBothWaysTest`, field `st.text` |
| `undo-keeps-pending` | the pending part is left out of the route | `unrecordedBetweenTest`, `st.text` |
| `branch-forgets-old-bridge` | a new entry after an undo takes only the pending steps | `branchAfterUndoTest` |
| `load-without-step` | `engine_set_doc` stages no pending step | `loadBetweenTest` |
| `free-bridge` | the bridge is not charged | `editor.budget_cases` |
| `pending-borrow-dangles` | step 3 of `engine_apply_edit` tests only `document_borrows`, and the `ensure` in `stage_pending` is left out | `editor.insertion_may_borrow_anything` |
| `index-not-shifted` | later line starts are not shifted | `document.splice_matches_fresh_build` |
| `room-replaces-early` | `document_room_stage` grows the live text array | `document.room_refusal_keeps_borrows` |

Each control changes one place (`pending-borrow-dangles` two) in a private copy of the needed packages, builds one binary with `-o:none` and must fail with the
named test or field. A compile error is not a pass. Follow `tests/code_editor/check.py` (`CleanRunner`, `require_mismatch`).

Existing checks that this slice breaks. An ordinary run validates every anchor, so each of these fails the gate if forgotten:

| Check | Change |
|---|---|
| `tests/code_editor/check.py`, `stale-redo` | The new text of the redo clearing in `push_entry`. The file stays `odin/document/history.odin` |
| `tests/code_ime/check.py`, `unrecorded-accept` | The new call of `recorded` |
| `tests/code_ime/check.py`, `unadjusted-suffix` | The line moves with `text_replacement`. Add `SPLICE = "odin/document/splice.odin"` and use it instead of `CORE` in the `wanted` table (`:214`) and for `path` in `run_mutations` (`:181`). Keep the line itself byte for byte, so `UNADJUSTED` stays |
| `tests/code_ime/test_check.py`, `code_ime` | Its fake tree holds only the files of `MUTATIONS` and `CORE`. Add `module.SPLICE` to `sources`, otherwise `run_mutations` finds no file. The counts 1 and 13 stay |
| `tests/check_modes/controls_rule.py`, `CONTROL_FILES` | Add `"tests/code_undo/check.py": "verify:code-undo"`. Without it `verify:check-modes` reports an unclassified control |
| `tests/check_modes/check.py`, 32 times `for mode in $modes` | No change, because the new task has no shell loop (section 9) |

## 9. The task

```toml
[tasks."verify:code-undo"]
description = "Verify undo by edit and the in-place splice: proofs, whole-text oracle, refusals, work counters and mutation controls"
depends = ["builds:prepare", "build:port-raven"]
shell = "bin/raven builds run -- sh -e -c"
run = '''
set -eu
d="$RAVEN_RUN_DIR"
deps=.agents/skills/odin-package-design/scripts/deps.py
python3 -B "$deps" odin/document --forbid odin/document/edit_texts --forbid vendor/gekko --forbid-tests-under odin
python3 -B "$deps" odin/editor --require odin/document --forbid odin/document/edit_texts --forbid odin/rich_commands --forbid vendor/gekko --forbid-tests-under odin
python -B scripts/formal_part.py odin/document/proofs/Emaki/EditHistory.lean
python -B scripts/formal_part.py odin/document/history.qnt
python -B scripts/formal_part.py odin/editor/undo_cases.qnt
mkdir -p "$d/traces"
quint test odin/editor/undo_cases.qnt --backend rust --seed=12345 --match 'Test$' --out-itf "$d/traces/{test}.itf.json"
python3 -B tests/code_undo/check.py "$d/check" "$d/traces"
'''
```

The task has no `for mode in $modes` on purpose. `tests/check_modes/check.py:456-457` counts that text in `mise.toml` and expects 32. Raising
the number would also work, but two slices that each write 33 merge without a conflict and leave a wrong number. `check.py` runs
the suites itself, compiling each package once per mode:

```python
SUITES = {
    "document": ("odin/document", ["splice_matches_fresh_build", "splice_index_edges", "room_refusal_keeps_borrows"]),
    "editor": ("odin/editor", [
        "thousand_letters_undo_at_16_mib", "letter_cost_does_not_depend_on_the_file", "random_history_matches_whole_texts",
        "depth_is_never_below_the_snapshot_history", "budget_cases", "refused_edit_leaves_everything",
        "insertion_may_borrow_anything", "shared_payload_restores"]),
}


def run_suites(out):
    out.mkdir(parents=True, exist_ok=True)
    for mode in check_modes.modes():
        for name, (package, tests) in SUITES.items():
            flags = ["-vet", f"-o:{mode}", "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
            code, text = check_jobs.test_binary(package, out / f"{name}-{mode}", [f"{name}.{test}" for test in tests], flags)
            (out / f"{name}-{mode}.log").write_text(text)
            sys.stdout.write(text)
            if code or f"Finished {len(tests)} tests in" not in text:
                raise AssertionError(f"{name} {mode}: exit {code}, wanted {len(tests)} tests")
```

Add `"verify:code-undo"` to `depends` of `[tasks.test]`. `check.py` first runs the suites, then replays the four named traces on the unchanged tree and
requires exactly these four names, then runs the controls when they are wanted. The random simulation and the Lean proof run once,
in `verify:formal`; `formal_part.py` only checks that they are planned there. The report must therefore name the log of the
`bin/raven verify` run of step 11 below.

The target is under one minute with `-o:none`. The slowest part is the 16 MiB test. If it takes more than 20 seconds, report the
measurement and do not shrink the file or the 1,000 edits.

## 10. Instructions

Run the type check of the slice after every edit. Do not build to find compile errors.

**Part 1, undo by edit**

1. Copy `EditHistory.lean` and `undo_cases.qnt`; add the lines of section 7.2 to `raven.json` and `scripts/formal_parts.json`.
2. Write `thousand_letters_undo_at_16_mib` and run it once on the unchanged engine. Keep the failing log.
3. `history.odin`: add `edits` and `linked`, split out the private procedures, add the guards (5.1). Run the existing history tests.
4. Write `edit_history.odin` (5.2) and `edit_texts` (5.4).
5. Move the three procedures to `editor/edit.odin` and switch them to `Edit_History`. In this part `restore` may still stage a clone
   of the document and apply the steps with `document_apply_edit`.
6. Convert the observers and tests of 8.3 that concern the history. Write the history tests of 8.2.
7. Replay the four named traces. All must agree before part 2 starts.
8. `history.qnt`, `document/replay`, `code_ime.qnt`, `CodeIme.lean`, `CodeImeOracle.lean`, `code_ime.recorded`, and the charge sentence
   in `history.odin`, `odin/document/design.md:46`, `:80` and `odin/workspace_host/code-ime.md`.

**Part 2, in-place splice**

9. Write `splice.odin` (5.3) with its three tests, then rewrite `document_apply_edit` on it and delete `document_build_edit`. Update
   `odin/editor/design.md:28`.
10. Switch `engine_apply_edit` and `restore` to the order of section 6. Add the counters, the cost test and the refusal test; adapt
    the rest of 8.3.
11. Run `bin/raven verify odin/document odin/editor odin/workspace_host/code_ime.qnt odin/workspace_host/proofs/CodeIme.lean
    odin/workspace_host/code_ime_replay odin/code_editor odin/mac` and keep the log.

**Finish**

12. Write `tests/code_undo/check.py`, the task and the dependency in `[tasks.test]`, and make the changes of the second table in
    section 8.4. Run
    `ODIN_CHECK_CONTROLS=1 mise run verify:code-undo` once, and `verify:code-ime` with controls too, because its model changed.
13. Run the package tests of `document`, `editor`, `workspace_host/code_ime`, `rich_commands`, `protocol`, `composer`, `terminal`, `rich`,
    `vim`, `metalview`, `code_editor` and `file_editor`: they use the changed code.
14. Run `verify:packages`, `verify:safety`, `verify:check-modes` and the safety script of the brief against the base.
15. Report each command with its log and exit status, and name what was not run. The complete `mise run test` belongs before the merge.

Files: new `odin/document/{edit_history,splice}.odin`, `odin/document/edit_history_test.odin`, `odin/document/splice_test.odin`,
`odin/document/edit_texts/edit_texts.odin`, `odin/document/proofs/Emaki/EditHistory.lean`, `odin/editor/{edit.odin,undo_test.odin,undo_cases.qnt}`,
`tests/code_undo/check.py`. Changed: the files named above, among them
`tests/code_ime/{check,test_check}.py`, `tests/code_editor/check.py` and `tests/check_modes/controls_rule.py`. No tracked file is deleted. Nothing under `vendor/`, `odin/rich*` or
`odin/protocol` changes.

## 11. Handed over: step 3, wrap and row index

Not started here. Parts 1 and 2 already change two packages, eleven observers and tests, three models and two proofs, and step 3
needs a new operation in `heightmap`, which has its own model and proofs.

What remains linear per letter after this slice:

| Where | Work |
|---|---|
| `code_rows/index.odin:50-83` | compares the text with a stored copy from both ends, copies text and rows, counts pending rows |
| `workspace_host/code_wrap.odin:55-64` | visits every line to publish heights |
| `heightmap.odin` `set_line_count`, `merge_text_heights` | rebuild all height entries and the prefix sums |
| `code_ime.odin:232-242` | clones the engine for each preview |
| `editor.odin:400-402` | compares the whole text when its length equals the clean one |

Proposed order:

1. `code_rows.apply(ix, doc, first, old_end, new_end, from, removed, insert)`: splice the row counts and the stored text in place, reserve
   first, adjust `pending` by the changed lines. The engine's `Transition` gives `first = first_line`, `new_end = last_line + 1`,
   `old_end = new_end - line_delta`. The text range is missing there: add `from`, `removed_len`, `inserted_len` to `Transition`.
2. Use it only when `kind == .Edit`, `old_revision` is the published revision and `ime.projection` is unchanged. In every other case use
   `sync`, which compares texts and so recovers from any missed step. A preview is a clone of the base, not an edit of the last
   preview, so it needs `sync` until the clone is replaced.
3. `heightmap.splice_lines(hm, first, removed, inserted, heights)`: shift the later entries and update the prefix sums from `first`.
   Prove it equal to a rebuild. `code_wrap_publish` then sends only the changed lines.
4. Counters: bytes compared and copied in `code_rows` equal the changed lines, and lines visited by the publication equal the
   changed lines, at 1 and at 16 MiB. Compare with a fresh index after 10,000 random edits.

## 12. Open, and Gekko gaps

- **Settlement above 16 MiB.** Gekko limits a text to `1 << 24` bytes (`vendor/gekko/text/index.odin:12`). This slice only removes our own
  refusal below that limit. A bounded projection of the surrounding text would be needed in Gekko.
- **Capacity after a large deletion.** The buffer keeps its capacity until the next load. Today it always has the exact size.
- **Many unrecorded edits.** An undo across `k` pending steps moves the text tail `k` times. Joining neighbouring steps would help. No
  production path makes long runs: the IME previews edit a clone.
- **Rich editor.** It keeps whole texts and today's charge and depth.
- **Duplicated code between Emaki and Bukko.** None seen in this slice; Bukko was not searched.
- No new Metal or framework binding is needed.

## 13. Findings of the design review

Each was checked in the code of the base. All three blockers are correct.

| Finding | Evidence | Correction |
|---|---|---|
| B1, an insertion borrowed from pending bytes dangles | `stage_pending` grows the array that holds them before the splice reads the insertion. The same holds for the text of a load | Copy first; `text_replacement` reads the staged text; sections 5.2, 6, 8.2 and a new control |
| B2, `recorded` refuses a settlement with a bridge | `populate` in `code_ime_test.odin:417-434` leaves such a state, and the base accepts the settlement | Only the own step counts; sections 5.6 and 8.3 |
| B3, two anchors break | `tests/code_ime/check.py:181-185`, `:214`; `tests/check_modes/check.py:456-457` | Section 8.4; the mode loop is in `check.py`, section 9 |
| Note, `move_top` with a nil payload | `history.odin:575`, also `:255-256` | `entry_refs`, section 5.1 |
| Note, replay on a plain `History` | `document/replay/main.odin:215-217`, `:334` | The readers take `^History`, and `edit_entry_view`; sections 5.2 and 7.2 |

The review named the bad-memory option as the proof for B1. It does not detect a read after a free, so section 8.2 uses a poisoning
allocator.

Found while checking, not in the review: the fake tree in `tests/code_ime/test_check.py` needs `splice.odin`; `tests/check_modes/controls_rule.py`
must list the new control driver; and three more tests in `code_ime_test.odin` push snapshots onto an engine's history or compare their
pointers. Sections 8.3 and 8.4 name them.
