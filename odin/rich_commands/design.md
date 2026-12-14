# Rich commands for a headless editor

This design freezes the coordinator interface for Odin dev-2026-12 on 64-bit macOS. A Metal client can call it without a window, renderer or event loop. The package owns editing, rich history, composition, in-memory persistence and the arithmetic of paragraph stacking. The coordinator owns external fixtures, references, integration tasks and the full suite. Exclude clipboard, keyboard dispatch, shaping, segmentation, geometry queries, drawing gestures, playback scheduling and file I/O.

Reviewed with `git show` at `6937479572a8e8fa83aecd514469fa73a44d409d` under `crates/emaki-gpui/src/kit/` against `rich_editor/{commands,history_tests,stack_rules}.rs`, `rich_editor.rs` and the offset, selection, replacement and unmark functions and tests in `input.rs`. The local contracts are the designs and sources in `../document`, `../editor`, `../rich`, `../rich_codec` and `../drawing`. The following are requirements for implementation and verification. This stage supplies only the design.

## Frozen public declarations

Import as `import rc "../rich_commands"` from a sibling. Procedure bodies and private owner fields are omitted. `Rich_Commands` is a zero-declarable struct with package-controlled internals. All other public fields and enum orders are shown. No mutable engine, history or store handle escapes. Rich edits go through this interface.

```odin
package rich_commands

import "base:runtime"
import document "../document"
import rich "../rich"
import codec "../rich_codec"
import drawing "../drawing"

RICH_HISTORY_MAX_ENTRIES :: 1000
Error :: enum u8 {
    None, Invalid_Utf8, Invalid_Data, Overflow, Id_Exhausted, Out_Of_Memory,
}
Inline_Style :: enum u8 { Bold, Italic, Underline, Strike }
UTF16_Range :: struct { from, to: uint }
Optional_Range :: rich.Opt(UTF16_Range)
IME_Mode :: enum u8 { Commit, Mark }
History_State :: struct {
    undo, redo: int,
    undo_text, redo_text: int,
    core_undo, core_redo, core_bytes: uint,
    reduced: bool,
}
Rich_Commands :: struct { /* private */ }

init :: proc(c: ^Rich_Commands, text: string, store: ^rich.Rich_Store = nil,
             allocator := context.allocator) -> Error
destroy :: proc(c: ^Rich_Commands)
text :: proc(c: ^Rich_Commands) -> string
selection :: proc(c: ^Rich_Commands) -> document.Selection
set_selection :: proc(c: ^Rich_Commands, sel: document.Selection)
selected_text :: proc(c: ^Rich_Commands) -> string
revision :: proc(c: ^Rich_Commands) -> u64
history :: proc(c: ^Rich_Commands) -> History_State
spans :: proc(c: ^Rich_Commands) -> []rich.Rich_Span
blocks :: proc(c: ^Rich_Commands) -> []rich.Block_Entry
block :: proc(c: ^Rich_Commands, line: uint) -> rich.Block_Layout
elements :: proc(c: ^Rich_Commands) -> []rich.Rich_Element
next_id :: proc(c: ^Rich_Commands) -> u64
canvases :: proc(c: ^Rich_Commands) -> []drawing.Canvas_Doc
append_canvas :: proc(c: ^Rich_Commands, canvas: ^drawing.Canvas_Doc) -> Error

edit_pushes_history :: proc(returned, record_history: bool, change: document.Edit) -> bool
edit :: proc(c: ^Rich_Commands, change: document.Edit, next: document.Selection,
             event: document.User_Event) -> (applied: bool, err: Error)
insert :: proc(c: ^Rich_Commands, value: string) -> (applied: bool, err: Error)
insert_element :: proc(c: ^Rich_Commands, media: rich.Media_Kind) -> (applied: bool, err: Error)
toggle_style :: proc(c: ^Rich_Commands, style: Inline_Style) -> (applied: bool, err: Error)
set_block_align :: proc(c: ^Rich_Commands, align: rich.Block_Align) -> (applied: bool, err: Error)
undo :: proc(c: ^Rich_Commands) -> (applied: bool, err: Error)
redo :: proc(c: ^Rich_Commands) -> (applied: bool, err: Error)

utf16_to_byte :: proc(value: string, units: uint) -> uint
byte_to_utf16 :: proc(value: string, offset: uint) -> uint
utf16_range_to_bytes :: proc(value: string, r: UTF16_Range) -> document.Range
bytes_range_to_utf16 :: proc(value: string, r: document.Range) -> UTF16_Range
text_for_range :: proc(c: ^Rich_Commands, r: UTF16_Range) -> (value: string, actual: UTF16_Range)
selected_text_range :: proc(c: ^Rich_Commands) -> UTF16_Range
marked_text_range :: proc(c: ^Rich_Commands) -> Optional_Range
replace_ime :: proc(c: ^Rich_Commands, target: Optional_Range, value: string,
                    mode: IME_Mode, relative: Optional_Range = {}) -> (applied: bool, err: Error)
unmark_text :: proc(c: ^Rich_Commands)

load_json :: proc(c: ^Rich_Commands, input: string) -> codec.Persist_Error
to_json :: proc(c: ^Rich_Commands, dst: ^codec.Encoded,
                allocator := context.allocator) -> codec.Persist_Error

IRect :: struct { x, y, w, h: i32 }
Paragraph_Stack :: struct { origin_y, height: f32 }
stack_init :: proc(origin_y: f32) -> Paragraph_Stack
stack_y :: proc(s: ^Paragraph_Stack) -> f32
stack_height :: proc(s: ^Paragraph_Stack) -> f32
push_text :: proc(s: ^Paragraph_Stack, height: f32)
push_block :: proc(s: ^Paragraph_Stack, x, width: i32, height: f32) -> IRect
```

## Reviewed invariants and transitions

### Document and store

* Start at directed byte selection (0,0), revision zero, no mark, empty history and no canvases. A nil store means `rich.store_init` (first ID 1). Otherwise validate pairing with the supplied text and deep-clone the live store, including its next ID and runtime playback. Keep valid UTF-8 throughout. Clamp each selection endpoint independently to length and floor to a scalar boundary. Use min and max only for reading or replacing the selected interval. LF belongs to the preceding line.
* `edit` uses the writable default editor policy and records history. Accept exactly ordered, in-bounds scalar boundary cuts [f,t) with valid insertion. Bad cuts return (false,.None). Malformed UTF-8 is an error. Produce old prefix + insertion + old suffix and clamp the supplied next selection in that result. Map any raw composition with document Before/After biases. Advance revision once even for a valid empty edit. `insert` uses .Input_Type and collapses at f + inserted byte count, including deletion by empty string.
* A history push requires returned AND record_history AND (f != t OR insertion nonempty). Identical nonempty replacement counts. A successful empty edit can move selection and leaves the rich store and both histories untouched. Each changing call groups all its effects into one Text event. Pass through all six document events. Neither repeated typing nor adjacent IME calls coalesce in this baseline. No clock or implicit batch.
* For each push map the store through the exact old-coordinate edit. Span start uses After, end uses Before unless inclusive, then After. Drop mapped start >= end, preserve survivor order and attributes. Block keys stay at their original line indices. Drop elements whose old position lies in [f,t), including associated playback. Map other positions After. Each registered element has a unique ID and distinct position pointing at the three bytes of U+FFFC. Literal placeholders need no registration. Spans are bounded nonempty byte intervals. Imported endpoints may be interior bytes and must never be used unchecked for slicing.
* `insert_element` stages deletion of the ordered selection and its store mapping, then `rich.insert_element` at f on the resulting document and store. Use .Block, the provided media and `rich.clamp_metrics(320, 200, 200)`. Publish one core replacement with U+FFFC, .Input_Type and cursor f+3. The two store mappings matter when deletion collapses a span that direct replacement would retain. Undo restores the entire previous store including ID allocation state.
* `toggle_style` rejects an empty selection without touching redo. Scan spans in reverse storage order. Use the first span covering the **whole** selection with the requested attribute present, including explicit false. Default false. Append a noninclusive span on the ordered range specifying only the negated attribute. Keep overlaps, partial covers, colors, highlights and sizes intact. `set_block_align` reads the block at the head line, changes only alignment and calls `rich.set_block` with its normal clamping. Even repeating an alignment records one Format. Both commands leave selection, mark, text and revision alone.

### Paired history

Each side is ordered oldest to newest with the back next to pop. Each rich entry has kind Text or Format and logical before/after store snapshots. Core entries carry before/after text and directed selections. `history` reports rich lengths, their Text counts, actual core depths, both stacks' total core charge and sticky reduction flag.

1. On push discard rich redo, append undo, then drop from the front to at most 1,000 entries including formats. Format never touches core, so stale core redo may remain inaccessible. Only a new core push clears that redo. Use `document.DEFAULT_HISTORY_BYTES` (32 MiB), charge 128 + both byte lengths, and core eviction rules. Determine push from the predicate above even when depth and charge are unchanged.
2. After a Text push and every successful undo or redo reconcile each side separately. While Text count exceeds that side's core depth remove the **front entry**, including any leading formats encountered. Stop immediately at the bound. The remaining Text projection pairs in order with the reachable suffix of the corresponding core stack. Equality of depths is unnecessary. If a new core entry itself exceeds budget the edit still commits and reconciliation removes its unreachable history.
3. Undo consumes the rich back, restores before and moves the entry to redo. Redo uses after and moves it to undo. Only Text moves one matching core entry, restores its document and selection and advances revision once. Format changes only store and rich history. Preserve raw composition through both transitions. Empty rich source returns false even with spare core history. Missing core partner must leave both sides intact. Never replay an inverse against unrelated bytes. Selection changes do not create history.

### UTF-16 and marked replacement

Standalone conversions require valid UTF-8. For each scalar prefix count bytes and UTF-16 units (one for BMP, two for supplementary). Choose the greatest prefix fitting the requested coordinate, clamping oversized inputs at EOF. Convert endpoints independently, preserving direction. `text_for_range` raises the converted end to at least start and returns the borrowed slice and its actual UTF-16 boundaries. Selected range uses ordered selection. Marked range converts raw composition against current text, flooring and clamping even after undo leaves stale offsets.

Resolve explicit target first, then mark, then selected range. An explicitly present 0..0 wins. Convert on the old document once and collapse reversed replacement at its start. Apply the same edit to text and rich data with .Input_Type and post-insert cursor. Only on success perform the following metadata changes.

* .Commit represents Rust None, ignores relative and clears composition.
* .Mark with absent relative represents Some(None). Mark the whole insertion in bytes if nonempty, otherwise clear. With present relative, convert **inside the inserted string**, then add the insertion start to each endpoint and set directed selection. Precompute before retiring any aliased input. The core after-selection remains the original end cursor for redo.
* `unmark_text` only clears composition. Neither mark adjustment nor unmark creates a separate revision or history entry.

### Paragraph arithmetic

Start accumulated height at zero. Return origin plus accumulated height for y and accumulated height alone for height. Add text height directly in f32. For a block return x and width unchanged, floor the current y, and use max(ceil(requested height),1) for h. Match Rust saturating float-to-i32 casts (NaN converts to zero after any max operation). Advance by the returned integer h converted to f32. Never round the running text height.

## Ownership and failure boundaries

Use a zero destination for init and initialized owners for queries and mutations. Destroy recursively and zero, safe to repeat. Owners are single-writer, non-reentrant and never shallow-copied by callers. The supplied free-capable allocator and its state outlive the owner. All strings, nested media, canvas titles, shape data and trace inputs are borrowed only for the call. Read-only query results including nested slices expire on successful mutation or destruction. Allow input aliasing existing views. Preserve prior views on rejection or failure. Absent options ignore payload and return canonical zero. Check additions, capacities, uint-to-int conversions, ID and revision exhaustion before mutation. Return false with the corresponding error on failed commands, .Invalid_Data for incompatible live rows or media, and .None on ordinary rejection.

Use `document.Document` and `document.History` directly for the headless editor state, following `editor.engine_apply_edit` and restore, with `editor.Engine` as a differential test oracle. The engine's heightmap allocates on line-count changes and traps on allocation failure. Keeping layout out of the transaction permits recoverable allocation tests across newline edits. Use document selection, range mapping, transaction and history operations. Avoid a second implementation of history accounting.

Stage the candidate document, selection, composition and owned rich snapshot, plus space for rich stack movement, before the last fallible core push or history transfer. A compact implementation can move the old live store into the entry and swap it with the live store on undo/redo, retaining only the opposite image per entry. This works because store changes always participate in the ordered log. Keep canvases separate. Prepare restores from the peeked core snapshot while it is valid. After core success perform only infallible moves, trimming and destruction. Defer cleanup of every temporary and zero moved sources. Release evictions and discarded redo exactly once. No per-edit JSON, canvas tree copy or cloning all prior history. Core text snapshots and rich store clones follow the native contracts.

`append_canvas` deep-restores the supplied drawing's persisted state via `drawing.canvas_restore` with ID, title, camera and ordered shapes. Canvas edit history is outside the envelope. Preserve insertion order and repeated canvas IDs. No command history for attachment. Anchor removal, undo, redo and save never purge the pool.

* Load via `codec.decode` into a temporary envelope, then `codec.restore_store` into a fresh initialized store. Build fresh text state and owned copies of **all** decoded drawings, including unreferenced ones. Commit together, resetting selection, composition, revision and both histories as at init. Discard incoming language and document format after decode. Preserve codec errors verbatim. Map subsequent validation failures to .Invalid_Data and resource errors to their codec equivalents with offset zero and static messages. The live store rejects malformed spans and conflicting or missing anchors that Rust wire parsing alone accepts. Reject atomically without repairing or dropping rows.
* Save via `codec.encode` from a `codec.Doc_View` over current text and store, doc_format "rich", absent language. Include each pool row once in pool order iff any current Canvas media references its canvas ID. Multiple anchors do not multiply rows. Missing drawings produce no synthetic records. A temporary filtered array may borrow drawing headers for synchronous encode only. Free just that array. Preserve codec limits, schema and diagnostics. Zero or live dst is replaced only on success. Caller reads `codec.json(dst)` and releases with `codec.encoded_destroy`. Output survives controller mutation and destruction.

## Acceptance matrix

| Area | Required witness and observable result |
| --- | --- |
| Rust command tests | Reproduce all four tests in commands.rs. Insert image at byte 5 of Hello LF World, round-trip, delete across lines, undo and redo. In one LF two undo image, branch with X, bold then center, reverse and replay all three, branch with Y and reject redo. |
| Anchor and style | In AB insert image at 1, bold bytes 4..5, mark x at 0. Anchor moves to 2 and span starts at 5. Save/load, commit identical x, unmark, undo twice to anchored AB, undo bold and redo three times. Check every anchor byte after each step. Also replace a selection covering styled media and test raw U+FFFC. |
| Canvas | ID 42 Sketch, attach after insertion. Save, undo, redo, select all and delete, undo. Expect saved counts 1,0,1,0,1. Compare nondefault camera, ordered shapes, nested strings, fills and IDs after reload. Exercise unrelated, missing, shared and repeated IDs. |
| History tests | Port push_detection_and_ordered_history and all three history_tests.rs cases. Use a private budget of 160 with the three 8-byte replacements through anchored defgh, abcdefgh and abcdefgX. Last two depths stay 1 and charge 144. Undo restores abcdefgh without media, second undo fails, redo and undo agree. Format after text undo leaves core redo 1 and rich redo 0. Push 1,001 formats and check oldest eviction. Add leading format trimming, mixed cap and oversized newest entry. |
| Editor parity | Compare every event with default editor on accepted empty, identical, reversed or interior cuts, malformed insertion, directed oversized selection, LF, CRLF, NUL and U+FFFD. Check revision, selection, composition and core depths. Two typed inserts take two undos. |
| Formatting | All four flags, explicit false, newer absent flag, partial overlaps, exclusive and inclusive endpoints, collapsed deletion, repeated alignment, backward multiline selection with head on LF and trailing empty line. Compare full rows and untouched fields. |
| IME | Port both input.rs boundary and mark/commit tests. In a😀b, unit 2 and byte 3 floor to byte/unit 1, 1..3 reads 😀. Mark 猫, commit 犬, undo to 猫, empty mark deletes. For 日😀本𐐷 use byte boundaries [0,3,7,10,14] and unit boundaries [0,1,3,4,6]. Sweep interiors, EOF, max(uint), reversed ranges, combining marks, explicit override, mark fallback, relative selection, stale mark and redo cursor. |
| Stack | A U+FFFC B at origin 5 with byte runs 0..1 and 4..5, text heights 12, marker 1..4 ID 7, block (10,17,80,19). Row y values 5 and 36, total 43. Add fractional negative origin, fractional heights, zero, negative and saturation cases. |
| Ownership | Overwrite and free source buffers immediately, including nested media and canvas data. Exercise self-borrowed edit, relative IME, canvas append and load. Sweep failing allocator through each allocation of init, growth, branch, undo, redo, format, elements, append, decode, restore and save over live output. Compare complete pre-state, old views, future undo/redo, destination bytes and outstanding allocations. Retry successfully and destroy twice. Include invalid wire, valid wire with invalid live anchors, duplicate shape ID and exhausted IDs. |
| Cost | Hold text and store fixed while increasing unrelated drawing payload. Verify ordinary edit allocations do not scale with drawing bytes. Inspect edit paths for serialization and history-wide clones. |

## Proof and replay gates

In `proofs/Commands.lean` prove prefix floor, monotonicity, clamping and exact boundary round trips for lists of valid scalar widths, including surrogate interiors and relative insertion offsets. Prove ordered nonempty bounded toggle intervals, whole-cover last-present lookup and inversion, and bounded survivors under both end biases with collapse removal. For ordered tagged stacks prove push detection, cap and front trimming preserve suffix pairing, format leaves core untouched, branch clears rich redo and reachable undo/redo exchange restores paired content under the stated budget and partner premises. Use unbounded naturals with explicit representability assumptions for Odin. No sorry, admits or new axioms. These theorems do not establish allocator, JSON, floating point or native implementation correctness.

In `commands.qnt` define independent scalar-token text with derived byte and unit widths, directed selection, raw mark, ordered styles, block alignment, anchors, separate core and rich stacks with small reachable budgets and caps, and explicit operation inputs in each post-state starting with op = "init". Define `safe` over current and saved states for boundary validity in each own text, span bounds, registered markers, cap, charge and paired suffix order. Allow stale raw composition and surplus core redo. Match any reduced limits with a private test configuration or keep random traces within real limits and exercise eviction separately. Include executable `*_run` cases for mixed formatting and branching, IME over supplementary text, anchor movement, empty edits and undo/redo.

The `replay/` runner must initialize the actual controller, dispatch only decoded inputs and compare initial and every resulting observable including application result, text, selection, mark, style rows, block values, anchors and both histories' depths. Derive actual values from controller queries. Reject malformed actions and demonstrate a tampered expected field fails. Random runs must report actual successful changes by kind, including edit, format, mark, commit, undo and redo, with mixed histories in individual traces. Require positive counts and reachable divergence after undo. Preserve failing seed, step and ITF under `.raven`, shrink deterministic failures with the compiled runner and replay the minimized witness before and after correction.

### Planned foreground verification

Run from the repository root in the existing mise environment after implementation. Use a fresh trace directory. Record each command, seed, terminal exit status and complete log path under `.raven`. An incomplete log or empty trace set fails the gate. The coordinator runs `mise run test`.

```sh
odin test odin/rich_commands -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-debug
odin test odin/rich_commands -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-speed
.raven/raven lean prove odin/rich_commands/proofs/Commands.lean
.raven/raven quint check odin/rich_commands/commands.qnt
odin build odin/rich_commands/replay -o:speed -vet -vet-packages:main -out:.raven/rich-commands-replay
traces=$(mktemp -d .raven/rich-commands.XXXXXXXX)
quint test odin/rich_commands/commands.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
.raven/rich-commands-replay "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/rich_commands/replay .raven/raven quint test odin/rich_commands/commands.qnt safe 100 60 12345
```
