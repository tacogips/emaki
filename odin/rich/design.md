# Rich store and playback contract

Design only. Package `rich` targets Odin dev-2026-12 on 64-bit macOS with
Metal clients. It depends on `../document` and Odin libraries. It owns no
window, decoder, clock, file, history, renderer or verification runtime.
The coordinator owns Rust fixtures, task integration and the full suite.

Reviewed against Emaki 6937479572a8e8fa83aecd514469fa73a44d409d under
`.raven/emaki-baseline`, specifically `crates/emaki-core/src/rich.rs`,
`rich/playback.rs` including all five unit tests, `doc.rs`, `palette.rs`,
`rich/persist.rs` for the handoff, `tests/lean_oracle.rs::rich`,
`proofs/Main.lean::runRich` and `proofs/Emaki/Rich.lean`. Local contracts
are `ODIN-MIGRATION.md`, `ODIN-PARITY.md`, `odin/document` and the replay
and verification pattern in `odin/diff`. JSON, canvas persistence and
GUI work remain separate. Lean's PDF variants have no corresponding
Rust rich variant here. Preserve opaque Custom data without interpreting it.

## Frozen public interface

Signatures below omit bodies. Import `"base:runtime"` and
`document "../document"`. The three owner structs Rich_Store, Text_Buffer,
Media_Playback and their internal storage are package-controlled
(the three named types are public, zero-declarable structs). All other
public types and fields follow. Enum order and union alternatives are fixed.
Options use named fields, with zero meaning absent. Ignore absent input
values and canonicalize them to zero. Rgba indices are red, green, blue,
alpha in order.

```odin
OBJECT_REPLACEMENT_CHAR :: '\uFFFC'
PLACEHOLDER :: "\uFFFC"
Error :: enum u8 {
    None, Invalid_Utf8, Invalid_Edit, Invalid_Data, Overflow,
    Id_Exhausted, Out_Of_Memory,
}
Opt :: struct($T: typeid) { present: bool, value: T }
Rgba :: [4]f32
Element_Display :: enum u8 { Inline, Block }
Image :: struct { src, alt: string }
Video :: struct {
    src: string,
    poster: Opt(string),
    duration_ms: u64,
    playing: bool,
    position_ms: u64,
}
Canvas :: struct { canvas_id: u64, title: string }
Custom :: struct { kind, payload: string }
Media_Kind :: union { Image, Video, Canvas, Custom }
Element_Metrics :: struct { width, height, ascent: f32 }
Rich_Span :: struct {
    from, to: uint,
    inclusive: bool,
    bold, italic, underline, strike: Opt(bool),
    font_size: Opt(f32),
    color, highlight: Opt(Rgba),
}
Block_Align :: enum u8 { Left, Center, Right, Justify }
Block_Layout :: struct {
    align: Block_Align,
    indent, space_before, space_after: f32,
    heading_level: u8,
    background: Opt(Rgba),
}
Block_Entry :: struct { line: uint, layout: Block_Layout }
Rich_Element :: struct {
    id: u64,
    pos: uint,
    display: Element_Display,
    media: Media_Kind,
    metrics: Element_Metrics,
}
Playback_State :: enum u8 {
    Unloaded, Loading, Ready, Playing, Paused, Ended, Unavailable,
}
Playback_View :: struct {
    state: Playback_State,
    reason: string,
    position_slot: u64,
    rate: u32,
    last_slot: u64,
    last_slot_exact: bool,
    duration_ms: u64,
    resume_state: Playback_State,
    resume_reason: string,
}

clamp_metrics :: proc(width, height, ascent: f32) -> Element_Metrics
clamp_block :: proc(layout: Block_Layout) -> Block_Layout
clamp_font_size :: proc(size: f32) -> f32
resolve_opt_bool :: proc(inherited, override_value: Opt(bool)) -> Opt(bool)
map_span :: proc(span: Rich_Span, edit: document.Edit) -> (out: Rich_Span, keep: bool, err: Error)
map_element :: proc(el: Rich_Element, edit: document.Edit) -> (out: Rich_Element, keep: bool, err: Error)

store_init :: proc(s: ^Rich_Store, allocator := context.allocator)
store_init_default :: proc(s: ^Rich_Store, allocator := context.allocator)
store_destroy :: proc(s: ^Rich_Store)
store_clone :: proc(dst, src: ^Rich_Store, allocator := context.allocator) -> Error
store_restore :: proc(s: ^Rich_Store, text: string, rows: []Rich_Span, layouts: []Block_Entry, items: []Rich_Element) -> Error
spans :: proc(s: ^Rich_Store) -> []Rich_Span
blocks :: proc(s: ^Rich_Store) -> []Block_Entry
block :: proc(s: ^Rich_Store, line: uint) -> Block_Layout
elements :: proc(s: ^Rich_Store) -> []Rich_Element
next_id :: proc(s: ^Rich_Store) -> u64
fixed_prefix :: proc(s: ^Rich_Store) -> uint
playback :: proc(s: ^Rich_Store, id: u64) -> (view: Playback_View, found: bool)
playback_mut :: proc(s: ^Rich_Store, id: u64) -> ^Media_Playback
add_span :: proc(s: ^Rich_Store, span: Rich_Span, doc_len: uint) -> (added: bool, err: Error)
set_block :: proc(s: ^Rich_Store, line: uint, layout: Block_Layout) -> Error
insert_element :: proc(s: ^Rich_Store, doc: ^document.Document, pos: uint, display: Element_Display, media: Media_Kind, metrics: Element_Metrics) -> (id: u64, err: Error)
append_element :: proc(s: ^Rich_Store, text: ^Text_Buffer, display: Element_Display, media: Media_Kind, metrics: Element_Metrics) -> (id: u64, err: Error)
map_through_edit :: proc(s: ^Rich_Store, edit: document.Edit) -> Error
apply_edit :: proc(s: ^Rich_Store, doc: ^document.Document, edit: document.Edit) -> (applied: bool, err: Error)
replace_elements :: proc(s: ^Rich_Store, text: string, items: []Rich_Element) -> Error
toggle_video_playback :: proc(s: ^Rich_Store, id: u64) -> bool
seek_video :: proc(s: ^Rich_Store, id, position_ms: u64)

buffer_init :: proc(b: ^Text_Buffer, text: string, allocator := context.allocator) -> Error
buffer_destroy :: proc(b: ^Text_Buffer)
buffer_text :: proc(b: ^Text_Buffer) -> string
buffer_append :: proc(b: ^Text_Buffer, suffix: string) -> Error

playback_init :: proc(p: ^Media_Playback, allocator := context.allocator)
playback_destroy :: proc(p: ^Media_Playback)
playback_clone :: proc(dst, src: ^Media_Playback, allocator := context.allocator) -> Error
playback_view :: proc(p: ^Media_Playback) -> Playback_View
position_ms :: proc(p: ^Media_Playback) -> u64
slot_for_ms :: proc(p: ^Media_Playback, t_ms: u64) -> u64
loaded :: proc(p: ^Media_Playback, duration_ms: u64, rate: u32)
play :: proc(p: ^Media_Playback)
pause :: proc(p: ^Media_Playback)
seek :: proc(p: ^Media_Playback, t_ms: u64) -> u64
begin_loading :: proc(p: ^Media_Playback) -> Error
presented :: proc(p: ^Media_Playback, slot: u64) -> Error
stream_ended :: proc(p: ^Media_Playback, last_presented: Opt(u64)) -> Error
failed :: proc(p: ^Media_Playback, reason: string) -> Error
controls_enabled :: proc(p: ^Media_Playback) -> bool
```

For example, use `var s: rich.Rich_Store`, `rich.store_init(&s)` and
`defer rich.store_destroy(&s)`. Pass `rich.Image{src="a", alt=""}` as
media and `rich.Opt(u64){present=true, value=0}` for a present slot zero.
Only .None denotes success. Errors zero all other returns. A drop or
absent lookup also returns a zero value and false. ID zero can succeed.

## Reviewed invariants and operation semantics

### Store, styles and coordinates

* `store_init` matches new (next ID 1). `store_init_default` matches
  derived Default (0), used by Rust clients. Everything else starts empty,
  prefix zero. A successful registration consumes the current ID once,
  increments it and appends in registration order even at byte zero.
  Deletion never recycles IDs. Every live ID and anchor is unique.
  The side table contains exactly one playback per video and no other IDs.
* The caller pairs the store with the corresponding valid UTF-8 text and
  passes its current byte length. Each anchor starts EF BF BC at a scalar
  boundary. Literal unregistered U+FFFC is legal. Spans are byte metadata.
  Accept exactly `from < to <= doc_len`, including interior byte offsets.
  Otherwise return false, .None. Never slice with unchecked span endpoints.
  Preserve overlaps, duplicates and insertion order. Clamp only present
  font sizes to [1,400]. Each optional field is independent, including
  explicit false overriding inherited true. resolve_opt_bool takes the
  override if present, else the inherited value.
* Blocks are sparse, ordered by ascending unsigned line, last write wins.
  Even an explicit zero layout remains enumerable. Missing reads yield
  Left, all zero, absent background. set_block uses clamp_block, preserving
  alignment and background, independently bounding indent and both spaces
  to [0,4000] and heading to [0,6]. Edits never shift or prune line keys.
* clamp_metrics bounds width to [1,4000], height to [1,10000], ascent to
  [0,clamped height]. Registration stores supplied metrics verbatim, as
  Rust does. The metrics theorem applies to clamped inputs. Use f32 ordered
  comparisons, preserving fractions, signed zero on equality and untouched
  colors. Infinities clamp to endpoints. Preserve a NaN argument in its
  lane. Rust panics on NaN height as ascent's upper bound. Define that
  case to keep NaN height and apply only the lower bound to ascent.
  This total extension is outside differential parity.

### Mapping and transactions

Use document.Edit with f = from, t = to and k = len(insert) bytes.
Call document.edit_map_pos. The following table fixes the branch order.

| Old p | Before | After |
|---|---|---|
| p < f | p | p |
| p > t | p − (t − f) + k | same |
| p = f < t | f | f |
| f < t = p | f + k | f + k |
| f < p < t or p = f = t | f | f + k |

1. map_span maps start After and end After if inclusive, Before otherwise.
   Drop iff mapped start ≥ mapped end. Map even empty standalone inputs
   before testing. Preserve all other fields. map_element first drops iff
   f ≤ pos < t, otherwise maps After, preserving all other fields. These
   are numeric helpers, with borrowed media in the result. Neither reads
   a document. Reject reversed edits with .Invalid_Edit, malformed insert
   with .Invalid_Utf8 and unrepresentable mapped results with .Overflow.
   Use checked unsigned arithmetic even beyond EOF.
2. map_through_edit performs only the store half. Require a valid edit
   of the paired old text from the caller, who keeps insert live through
   the call. Without text it cannot check EOF or scalar boundaries.
   Preflight all maps before changing anything. Stable compact survivors,
   dispose removed media and playback, preserve surviving playback exactly,
   reset prefix to zero even for identity. Never register inserted text.
   In particular replacement of an anchor by identical bytes removes it.
   A surviving prefix ends before f and surviving suffix starts at or
   after f+k. This preserves distinct anchors and the untouched three bytes.
3. apply_edit is the atomic paired path. Check numeric bounds and both
   boundaries first, returning false, .None on rejection as document does.
   Validate insert, resulting length and mappings. Use document_apply_edit
   as the last fallible operation and forward its result and like-named
   errors. Commit the prechecked store mapping only on true, .None.
   Cache offsets and k or the mapped positions before document mutation.
   Never reread insert after freeing its source. A valid empty edit succeeds.
4. insert_element floors pos with document_clamp_char_boundary (first cap
   at EOF). Prepare registration, apply [pos,pos) → PLACEHOLDER atomically
   as above, then register at pos without remapping the new element. A
   prior anchor there moves by three. Text, LF index and store commit together.
5. Text_Buffer owns growable UTF-8 bytes. Init copies text, buffer_append
   copies a valid suffix, including self-borrows, without touching the store.
   Plain tail growth can intentionally leave old span ends unchanged.
   For non-tail changes use the document path and rebuild the buffer from
   its text, or supply a correctly mapped store with a fresh buffer.
   append_element appends exactly three bytes at old length n, registers
   at n and leaves prior elements and owned payload addresses intact.
   Existing anchors are < n. For nonempty bounded spans only inclusive
   ends equal to n grow by three. Scan from fixed_prefix, set it to the
   first grown index or span count if none. Earlier spans are exclusive
   or already end before the tail and cannot grow on subsequent appends.
   Adding spans at the back preserves this fact. Use geometric growth,
   no rescan of prior text or closed prefix, no deep clone of old payloads.
   Compare against general insertion modulo prefix and document indexing.

### Playback

The two video interfaces are independent. Register the supplied Video
unchanged, even when already playing or beyond duration. toggle_video_playback
flips only Video.playing and returns its new value (false on miss or
non-video). seek_video sets only Video.position_ms to min(request,duration_ms)
and otherwise does nothing. Neither drives the slot state nor observes
controls_enabled. Each new video gets a zero Playback_View, both tags
Unloaded, exactly like standalone playback_init. Missing playback_mut
returns nil. A reason belongs only to its corresponding Unavailable tag,
including an empty reason. Clear it on leaving that tag.

Let M = 2^64−1. Evaluate products and divisions in u128 before narrowing.
position_ms is zero at rate zero, else min(M, floor(position_slot × 1000 /
rate)). slot_for_ms is min(last_slot, floor(t_ms × rate / 1000)).
Both are independent of state and exactness. All unspecified fields persist.

| Call | Effect, for every starting state unless qualified |
|---|---|
| loaded(d,r) | Store duration d and rate r. Set last_slot = min(M, max(0, ceil(d × r / 1000) − 1)), exact false, Ready. Preserve position and resume even on reload. |
| play | Ready or Paused → Playing. Ended resets position to zero and enters Playing. Otherwise unchanged. |
| pause | Only Playing → Paused. |
| seek(t) | Assign and return slot_for_ms(t) even while disabled. Only Ended → Paused. |
| begin_loading | Save current tag and reason into resume unless already Loading. Enter Loading. |
| presented(x) | Set position to x verbatim. Only from Loading restore saved tag and reason. Retain resume. |
| stream_ended(Some(x)) | Set position and last_slot to x, exact true, Ended. |
| stream_ended(None) | Enter Unavailable("no video frames"), retaining position, last_slot and exactness. |
| failed(reason) | Enter Unavailable with precisely the supplied UTF-8 bytes. |
| controls_enabled | True exactly for Ready, Playing, Paused and Ended. |

A stale position after reload, an out-of-estimate presented frame, and
stale resume after another transition are all observable in Rust. Never
assert position ≤ last_slot globally. Do assert it immediately after seek.
Resume cannot itself become Loading. Repeated begin_loading cannot erase
the original saved error. Check private Rust resume by a subsequent
presentation while loading or in a fixture local to the Rust module.

## Ownership, failure and follow-up access

* Init and clone destinations are fresh zero owners, distinct from the
  source. Empty store and playback init allocate nothing. Clone all arrays,
  strings, poster, current and resume reasons independently, preserving
  prefix, next ID and full playback. Use buffer_init on buffer_text for a
  buffer copy. Failed construction leaves zero. Destroy releases children
  before containers and zeros the owner, safe also on zero. Defer destroy
  immediately after acquisition. Never shallow-copy owners except to move
  and clear the source. Use the owner's stored freeing, error-reporting
  allocator throughout its lifetime, including playback owned by a store.
* Inputs borrow for the call, possibly from the very owner being changed.
  Validate every incoming retained string as UTF-8, including all active
  media fields and reasons. Accept NUL, U+FFFD and empty strings. Reject
  malformed bytes with .Invalid_Utf8 and nil media with .Invalid_Data.
  Numeric map helpers transport payloads unchanged. Views, including
  nested strings and slices, are read-only borrows until successful
  mutation or destruction. playback_mut grants an exclusive temporary
  borrow for playback operations only. Never destroy or reinitialize it.
  Reacquire after store mutation. No concurrent mutation.
* Check sizes, counts, growth, byte products and uint-to-int conversion
  before allocating or slicing. Use document.MAX_TEXT_LEN for paired
  text and buffers. Return .Overflow for size limits, .Out_Of_Memory for
  allocator errors. Rust's unchecked next_id increment can panic or wrap.
  Reject registration at M with .Id_Exhausted before text mutation,
  matching the requirement that a successor exist in persist.rs. M−1
  may be issued. Lookups, line keys, canvas IDs, times and slots accept M.
  ID exhaustion is distinct from time saturation.
* A failure preserves text and index, buffer, all store fields, playback,
  input ownership and existing borrows. Stage copies and any grown backing
  arrays separately, checking every allocation. Shallow staged relocations
  borrow old children until commit. Rollback frees only scratch and newly
  acquired children. Do not reserve live arrays ahead of another fallible
  step. After the last possible failure publish prepared storage, move
  retained owners, clear stale slots and release replaced owners once.
  In particular clone a reason before replacing the source, and prepare
  restored reasons before changing position. No unchecked allocating
  append, map insertion or implicit string clone. Sorted arrays suffice
  for sparse keys and allow allocation-free removal.
* Future serializers read document_text, spans, blocks and elements,
  including Video metadata. Skip transient playback, prefix and next ID.
  store_restore atomically replaces an initialized store from decoded
  rows. Preserve supplied ordering for spans/elements and raw stored
  values without reclamping, last block per line wins. Start prefix at
  zero, next ID at max(1, max supplied ID + 1), using 1 for empty.
  Rebuild default playback for each video. Reject M with .Id_Exhausted,
  duplicate IDs, duplicate anchors, missing placeholders and spans outside
  the nonempty byte range contract with .Invalid_Data. Rust persistence
  accepts some structurally invalid rows. This stricter import protects
  the append and mapping preconditions. No JSON parsing in this package.
* Future GUI reads borrowed views and edits a separate list of element
  values, then calls replace_elements with the current text. This is the
  checked equivalent of elements_mut for reorder, removal, reanchoring,
  payload, variant, display and metric changes. Validate as for restore,
  retaining spans, blocks and prefix. Preserve playback by ID for
  video-to-video, create default on entry and free on exit. Keep next ID
  at least its former value and above all supplied IDs. New IDs must be
  ≥ old next ID. Use restore for a whole foreign snapshot. Arbitrary Rust
  vector mutation can break uniqueness, leave orphan playback or skip
  registration. These corrupt states are intentionally excluded. Use
  store_clone with document_clone for independent live snapshots.

## Proof and replay obligations

In `proofs/Rich.lean` use a self-contained Raven Lean mathematical model
with document's replacement endpoint branches. Check with axiom audit,
no sorry, admits or new axioms. No native Lean runtime or FFI. Port the
applicable Rich.lean claims clampMetrics_wf, clampFontSize_bounds,
mapRichSpan_wf, clampBlockLayout_wf, resolveOptBool_explicit_false,
mapRichElement_wf, mapRichElement_append and mapRichSpan_append.
Strengthen surviving spans to strict order. Prove survivor position
injectivity and exclusion from the inserted interval, preservation of the
placeholder slice for boundary edits and freshness of the registered ID.
Use arbitrary inserted length for the append laws, specialize to three
bytes. Prove the prefix skip condition is preserved by tail growth.
For playback prove the positive-product last-slot identity
ceil(P/1000)−1 = floor((P−1)/1000), the zero case, saturation bounds,
seek bound and that u64 × u32 plus 999 and u64 × 1000 fit u128.

The original Lean uses List Char and Nat. Translate a boundary i by the
encoded byte length of the first i scalars in the corresponding old or
new document. Prefix and suffix splits commute with encoding at those
boundaries. Interior-byte spans require a numeric byte model. Check
UTF-8 refinement natively. Nat clamp proofs cover integral inputs only.
Report f32, memory safety, implementation fidelity and finite trace
coverage separately. The original RichElement.wf alone proves neither
placeholder identity nor uniqueness.

In `rich.qnt` define init, step and safe. Use independent byte lists
(including multibyte scalars and literal placeholders), ordered records,
sparse block keys, next ID, prefix, video metadata and keyed playback
including both reasons. Start with op = "init", empty new store and text.
Record op, every input and optional results in each post-state with
canonical unused fields. Choose finite catalogs for styles, media, edits,
times, rates and reasons. Bound text to 24 bytes, spans to 6, live elements
to 4, issued IDs to 64. Include misses and a reset to keep step enabled.
Generate edits from boundary pairs plus rejected attempts. Include both
insert and append, plain tail growth, add, set, general edits, toggle,
legacy seek and every playback transition. Use small integers for ITF
and exact natural arithmetic. Exercise machine maxima outside the model.

safe checks well-formed bytes, spans, unique anchored IDs below next,
prefix eligibility, key order, video domain equality, clamp bounds on
clamped inputs, playback tags/reasons and resume legality. Check transition
witnesses against the previous state for stable survivor order, endpoint
bias, append equivalence to full mapping, no changes on rejection, fresh
IDs, playback retention, seek and reload effects. Include directed
`anchors_run`, `prefix_run`, `styles_run`, `playback_run` and
`failure_resume_run` covering ties, deletion, reset, repeated loading,
both end cases and removal. Every directed name ends in `_run`.

In `replay/main.odin` follow diff's typed Driver and exact-field adapters
with `import q "../../../vendor/raven/quint-odin"` and `import rich ".."`.
Reject unknown tags, malformed rows and narrowing errors. Initialize real
owners per trace. Decode actions from op and inputs alone. Drive production
calls, building the append buffer from actual document text and refreshing
the document from actual buffer bytes after append. Never load expected
outputs into actual state. Compare initialization and every step including
status, presence, returned IDs/booleans/slots, text, line starts through
line ranges, all ordered fields, prefix, next ID, playback membership for
every bounded ID, reasons, resume, controls and computed times. Keep owners
outside the step arena. Release on every exit. Report seed, trace, first
divergence and field. Shrink deterministic failures with the compiled
runner, replay before and after repair and retain only confirmed minimized
regressions under `odin/rich/tests` in the implementation phase.

## Acceptance matrix

| Evidence | Required cases and observations |
|---|---|
| Rust differential, coordinator | Compare each operation and ordered snapshot by value. Use exact UTF-8 bytes, option presence, f32 bits for finite lanes including signed zero, lossless u64, all union fields and both constructors. Probe private prefix/next via module-local tests or subsequent operations. Separate intentional corrections from parity cases. |
| Baseline tests | Recreate all assertions in rich_elements_anchor_at_ufffc_and_map_through_edits (6 → 14), rich_video_playback_side_table_tracks_removal, rich_playback_transitions, append_matches_general_insertion_at_utf8_end_with_unsorted_spans_and_edits (日本語, five appends, plain a, truncate to 3), append_leaves_prior_payload_allocations_and_closed_spans_in_place (256 × 16 KiB, compare stored addresses after acquisition, never require alias to caller). |
| Oracle and clamps | Reproduce 204 runRich cases with seed 0x0123456789abcdef and first all-zero row per lean_oracle.rs. Add negative, fractional, exact limits, above-limit, ±infinity, signed zero, NaN extension, all alignments, missing/default vs explicit blocks, override false and absent vs empty poster. |
| Native document and store | All association branches, insertion ties, replacement endpoints, collapse, repeated unsorted spans, adjacent anchors, literal U+FFFC, LF/CRLF, combining marks, emoji, past EOF and continuation insert clamp, malformed/partial/reversed edits, interior span bytes, no-op, self-borrows, near-max mapping and overflow. Verify text and line ranges, side-table pruning, stable IDs, both displays, every variant, clone, restore, reorder, variant changes and exhaustion. |
| Native playback | Cross every state with each event, zero rate/duration, 1000 and 1001 at 10, 550 → 5, slot 1 at 3 → 333 ms, exact zero vs absent, stale positions, repeated loading after failure, disabled seek, legacy independence, missing IDs, max u32 rate and max u64 operands including saturation and products exceeding u64. |
| Allocation injection | Fail each allocation ordinal through first success for both allocators, including growth, nested strings, document index, clone, restore, replace, buffer self-append, failure reason capture and restoration. Compare pre-call snapshots and live borrow addresses, retry, destroy in both orders, require no leak or double free. |
| Formal and sampled | Audited Lean goals above, Quint check, every directed ITF replayed, 100 random histories of 60 transitions each with real replay. Inspect counts and lengths. A skipped oracle, short trace set or partial log supplies no passing evidence. |

## Verification handoff

Design stage only. No production, native tests, proofs, models or runners
exist in this target yet. These commands are pending from repository root
in the configured tool environment. Run in the foreground and retain
command, terminal exit status and complete log path per gate under .raven.
The coordinator integrates tasks and runs `mise run test`.

```sh
odin check odin/rich -no-entry-point -vet
odin test odin/rich -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-tests
.raven/raven lean prove odin/rich/proofs/Rich.lean
.raven/raven quint check odin/rich/rich.qnt
odin build odin/rich/replay -vet -vet-packages:main -out:.raven/rich-replay
traces=$(mktemp -d .raven/rich.XXXXXXXX)
quint test odin/rich/rich.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
.raven/rich-replay "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/rich/replay .raven/raven quint test odin/rich/rich.qnt safe 100 60 12345
```
