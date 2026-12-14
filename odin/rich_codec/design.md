# emaki-doc-v1 persistence

Design freeze for package `rich_codec`, Odin dev-2026-12 on 64-bit macOS.
Headless, including when used by Metal clients. The coordinator owns file
I/O, CLI, Rust comparisons, mise tasks and integration. Production needs
only Odin libraries, `../rich` and `../drawing`. No renderer, application
state, dependency changes, general JSON API or verification runtime.

## Review and compatibility boundary

Reviewed against `.raven/emaki-baseline/crates/emaki-core/src/` files
`rich/persist.rs` (schema, validation, equality and test), `rich/json.rs`
(grammar, cursor and writer), `rich/persist_canvas.rs` (nested types and
errors), `rich.rs` and `canvas.rs` (widths, defaults and restore). The
integration contracts are `../rich/design.md` and `../drawing/design.md`.
Checked the former against `../rich/rich.odin`. Drawing is being developed
in parallel. Only its frozen public interface is assumed.

Rust assigns rich rows directly. It accepts empty, reversed or out-of-text
spans, shared anchors and anchors without a placeholder. Odin's live store
requires valid ranges and unique U+FFFC anchors. **Decode preserves the
wire rows. Restore is an explicit second transaction.** This permits a
coordinator to compare even those Rust files without manufacturing an
invalid live store. Canvas restore is part of decode in both languages.

## Frozen public API

Declarations omit bodies and private owner fields. Import as
`import codec "../rich_codec"` from a sibling. All procedures take
non-nil pointers to distinct objects unless borrowing as specified below.

```odin
import "base:runtime"
import rich "../rich"
import drawing "../drawing"

Error :: enum u8 {
    None, Syntax, Schema, Invalid_Utf8, Invalid_Data,
    Limit_Exceeded, Overflow, Out_Of_Memory,
}
Persist_Error :: struct {
    code: Error,
    offset: int,
    message: string,
    duplicate_id: u64,
}
Doc_View :: struct {
    doc_format: string,
    language: rich.Opt(string),
    text: string,
    spans: []rich.Rich_Span,
    blocks: []rich.Block_Entry,
    elements: []rich.Rich_Element,
    canvases: []drawing.Canvas_Doc,
}
Doc_Envelope :: struct { /* private, zero-declarable owner */ }
Encoded :: struct { /* private, zero-declarable owner */ }

decode :: proc(dst: ^Doc_Envelope, input: string,
               allocator := context.allocator) -> Persist_Error
view :: proc(doc: ^Doc_Envelope) -> Doc_View
restore_store :: proc(dst: ^rich.Rich_Store, doc: ^Doc_Envelope) -> rich.Error
destroy :: proc(doc: ^Doc_Envelope)
encode :: proc(dst: ^Encoded, src: Doc_View,
               allocator := context.allocator) -> Persist_Error
json :: proc(data: ^Encoded) -> string
encoded_destroy :: proc(data: ^Encoded)
error_message :: proc(err: Persist_Error, buf: ^[64]u8) -> string
```

* Only `.None` succeeds, returning the zero error. Errors own no memory.
  `message` is static, including predeclared missing-field strings. For
  duplicate shape IDs it is the prefix `invalid canvas: DuplicateId` and
  `duplicate_id` supplies N, including zero. Otherwise that field is zero.
  `error_message` returns the full Rust message, writing the decimal
  suffix and prefix into caller storage for this case. Keep the buffer
  alive through use. No trailing NUL required.
* Start both owners at zero. Decode and encode accept zero or live
  destinations and replace on success. Destroy routines reset to zero
  and tolerate repeated calls. Zero yields empty views and empty bytes.
  Require a live document for restore. Views, nested owners and output
  bytes are read-only borrows until successful replacement or destruction.
  Never shallow-copy a live owner or destroy a borrowed canvas.
* For comparison call `decode(&doc, file_bytes)`, inspect `view(&doc)`,
  call `encode(&out, view(&doc))` and read `json(&out)`. Check each
  status before consuming results. Defer both destroys. Compare offsets
  and `error_message` on rejection. For live export construct a Doc_View
  with current metadata, paired text, `rich.spans(s)`, `rich.blocks(s)`,
  `rich.elements(s)` and the live canvas slice. Require initialized
  canvases and strictly increasing block lines as in both view sources.
  Reject unordered or repeated export lines, invalid tags, nil variants
  or impossible element identities as .Invalid_Data. Raw span and
  anchor ranges remain unrestricted. No implicit validation via edits.
* `restore_store` calls `rich.store_restore` on a caller-initialized
  destination, passing text and the three view slices. Forward its error
  unchanged. On success the store outlives the envelope independently.
  The caller must also copy text before releasing the envelope if needed.
  Each invalid range or anchor described above produces .Invalid_Data
  on restore. Interior byte span endpoints are legal within bounds.
  Prefix resets to zero, next ID is max(1, largest + 1), empty gives 1.
  Each video alone receives a fresh Unloaded playback independent of
  its persisted playing and position. No registration, clamping or seeks.

## Reviewed wire invariants

Every listed key is required, including nullable keys marked with `?`.
Null alone means absence. Present empty strings, false, transparent black
and zero remain present. Ignore inactive variant fields. The root is
compact UTF-8 JSON in exactly this order, with no newline or BOM, as
illustrated by the minimal accepted file.

```json
{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}
```

Only format is fixed. docFormat and text are arbitrary strings and
language is a nullable string. The other four fields are arrays.
Nested objects use Rust BTreeMap lexical key order as listed below.
S means string, B boolean, U u64, P 64-bit uint, F finite binary32.
Arrays preserve order except blocks, whose last row per numeric line
wins and whose resulting keys ascend. Validate every block before
collapsing duplicates. Keep explicit defaults.

| Record | Keys in output order and types |
|---|---|
| Span | bold B?, color Color?, fontSize F?, from P, highlight Color?, inclusive B, italic B?, strike B?, to P, underline B? |
| Block | align S (left/center/right/justify), background Color?, headingLevel u8, indent F, line P, spaceAfter F, spaceBefore F |
| Element | anchor P (pos), display S (inline/block), id U, media Media, metrics Metrics |
| Metrics | ascent F, height F, width F |
| Media image | alt S, kind "image", src S |
| Media video | durationMs U, kind "video", playing B, positionMs U, poster S?, src S |
| Media canvas | canvasId U, kind "canvas", title S |
| Media custom | customKind S, kind "custom", payload S |
| Canvas | camera Camera, id U, shapes Shape[], title S |
| Camera | panX F, panY F, zoom F |
| Shape | fill Color?, id U, kind Geometry, stroke Color, strokeWidth F |
| Geometry freehand | kind "freehand", points Point[] |
| Geometry corners | a Point, b Point, kind "rect"/"ellipse"/"line"/"arrow" |
| Geometry text | h F, kind "text", label S, origin Point, w F |
| Point | x F, y F |
| Color | a F, b F, g F, r F |

Map camelCase to snake_case, customKind to Custom.kind and channels
r,g,b,a to lanes 0,1,2,3 of the respective package. Preserve stored
metrics, styles, out-of-UI dimensions, raw camera, z-order, points and
opaque payload bytes. No Unicode normalization, markup interpretation,
media loading or canvas reference integrity checks. Repeated canvas
document IDs and unresolved references are legal. Write only current
`drawing.shapes`. Omit tool, selection, active style, history, next
counters, prefix and runtime playback. Preserve legacy video fields.

Let M = 18446744073709551615. Element IDs are unique and below M.
After each complete element check duplicate then checked successor
before validating the next row. Use a bounded ordered index or sort
the successfully parsed prefix by (ID,index) to find the earliest
second occurrence before a pending later error. Never reorder output.
Each canvas independently calls `drawing.canvas_restore` on a zero
slot with its ID, title, camera and ordered shapes. First repeated
shape ID wins over exhaustion anywhere in that canvas. Otherwise
reject M as a shape ID. Zero IDs and gaps survive, next shape ID
is max + 1 or 1 for empty. Defaults and empty history come from restore.
Document IDs, references, line keys and video times can equal M.

For successful round trips compare persistent fields recursively,
including option presence and float bits. Normalize by discarding
unknown fields, resolving duplicate keys and lines, resetting transient
state and mapping nonfinite export lanes to positive zero. For admissible
sizes and sufficient memory, decoding an encoding gives this projection.
Encoding again is byte stable. Rust equality alone misses signed zero.

## Syntax, numbers and diagnostics

Validate UTF-8 and parse one entire JSON value before schema checks.
Use an iterative stack and flat token spans with subtree ends. Retain
number lexemes. Scan each object for the finite set of relevant decoded
keys, keeping the last occurrence even for escaped spellings. Validate
syntax everywhere, including unknown keys, shadowed fields and ignored
arrays. Only winning values undergo schema checks. No hash iteration
order, recursion on hostile input or conversion of unknown numbers.

Whitespace is SP, HT, LF or CR. Accept lowercase null/true/false and
JSON numbers matching `-?(0|[1-9][0-9]*)([.][0-9]+)?([eE][+-]?[0-9]+)?`.
Reject comments, trailing commas, bare keys, NaN, Infinity and extensions.
Accept escapes for quote, reverse solidus, solidus, b/f/n/r/t and
four hex digits after u. Combine high then low surrogate as
0x10000 + (high − 0xD800) × 1024 + low − 0xDC00. Reject lone halves,
raw controls and invalid scalar encodings. Write quote and backslash
escaped, use the five short controls, lowercase four-digit Unicode escapes
for remaining C0 controls and literal UTF-8 otherwise, including slash,
U+2028, U+FFFC and supplementary characters. Strings are length counted.

* Integer conversion uses checked decimal accumulation. Before digit d
  require acc ≤ (limit − d) div 10. Reject fractions and exponents even
  if integral, and any minus including -0 for unsigned. Use magnitude
  2^63 for negative i64 and 2^63−1 for positive, handling min directly.
  Emit by unsigned div/mod 10 with a separate sign. Signed conversion
  is a private tested primitive. No v1 field has signed integer type.
  Never route through a float, machine signed index or quoted number.
* Parse F from the exact decimal rational directly to nearest binary32,
  ties to even. Track sign separately, including underflow and -0.
  Strip zeroes, classify by adjusted decimal exponent, saturating huge
  exponent magnitudes only beyond cancellation by the entire token.
  For nonzero magnitude adjusted exponent below −46 gives zero and
  above 38 gives overflow. Otherwise compare exact integer-scaled
  decimals to dyadic boundaries using bounded limbs and powers of
  2 and 5. Binary search positive finite bit patterns, compare to
  adjacent midpoints including zero and the virtual successor 2^128.
  Reject rounding to infinity. No f64 intermediate or fast-math.
* For finite output use the shortest decimal significand in the
  corresponding rounding interval (even endpoints inclusive, odd
  excluded), testing 1 through 9 digits with exact scaled bounds.
  Choose the nearest candidate, ties toward larger magnitude as for
  Rust Display. Render fixed decimal, no redundant fractional zeros,
  preserve -0. Check halfway spellings against Rust explicitly.
  Write each NaN or infinity as 0. Byte parity is the target, including
  subnormals. Any spelling discrepancy needs a recorded fixture.

Offsets are zero-based UTF-8 byte cursors, EOF allowed. Syntax uses the
first failure in `json.rs`. Consume whitespace where the parser does.
Do not advance over a mismatching delimiter or bad hex digit.

| Syntax condition | Exact message and position |
|---|---|
| Bad value, literal mismatch, remaining bytes | `expected JSON value` at value start, `invalid literal` at literal start, `trailing input` at first remaining byte |
| Object key, separator, end | `expected string`, `expected colon`, `expected comma or closing brace` at current cursor |
| Array separator or end | `expected comma or closing bracket` at cursor. After comma parse another value |
| Number | `leading zero` at second digit, `expected digit`, `expected fractional digit`, `expected exponent digit` where digit required |
| String | `unterminated string` or `unterminated escape` at EOF, `unescaped control character` on byte, `invalid escape` after one escape byte |
| Unicode | `incomplete Unicode escape` at EOF, `invalid Unicode escape` on bad digit, `expected low surrogate` after any matched backslash, `invalid low surrogate` after second quad, `unexpected low surrogate` after first, `invalid Unicode scalar` after conversion if unreachable guard fails |

Schema errors always have offset zero. Validate arrays in input order.
The following is **read order**, independent of serialized order.

1. Root format (wrong string gives `unsupported format`), spans,
   blocks, elements, docFormat, language, text, canvases.
2. Span from, to, inclusive, bold, italic, underline, strike, fontSize,
   color, highlight. Block align, line, indent, spaceBefore, spaceAfter,
   headingLevel, background. Color r,g,b,a. Bad align gives
   `invalid alignment`.
3. Element media.kind then src/alt, src/poster/durationMs/playing/positionMs,
   canvasId/title or customKind/payload respectively. Then display, fetch
   metrics, read id and anchor, then metrics width, height, ascent.
   Tags give `invalid media kind` or `invalid display`. ID errors are
   `duplicate element id` and `element id space exhausted`.
4. Canvas camera panX, panY, zoom, then shapes, id, title and restore.
   Shape kind.kind then points, a/b or origin/w/h/label, then id,
   stroke, fill, strokeWidth. Point x then y. Errors include
   `unknown shape kind`, `invalid canvas: DuplicateId(N)` and
   `invalid canvas: IdSpaceExhausted`.
5. Use `missing KEY` with exact wire spelling, `expected object`,
   `expected array`, `expected string`, `expected boolean` or
   `expected number` on type mismatch. Rich numeric conversion failure
   gives `invalid number`, overflow to infinity `non-finite number`.
   Canvas unsigned fields use `expected unsigned integer` for both
   type and conversion errors. Canvas F uses `expected number` for
   conversion and `number out of range` for infinity.

## Resource and ownership invariants

Intentional extensions to Rust's error domain are invalid UTF-8 (Rust
receives str), finite budgets, checked size overflow, invalid caller
data and recoverable allocator failure. Messages respectively
`invalid UTF-8`, `limit exceeded`, `size overflow`, `invalid data` and
`out of memory`. Use first invalid sequence start on input UTF-8 error,
offending opener or token start for parse limits and zero for other
local errors. Budget failures may preempt Rust diagnostics.

* Inclusive limits per call are 64 MiB input, 64 MiB encoded output,
  128 open containers counting the root, 1,000,000 JSON values plus
  keys combined, 1,024 bytes per number including unknown values.
  Apply value/key count to export too. Size-check before reading
  oversized input, reserving, growing, multiplying or converting
  lengths. Reject excessive depth before push and number length
  during scanning. Size scratch from bounded tokens and strings.
  Use checked contiguous slices, linear scans for fixed schemas and
  O(n log n) worst-case sort for bulk identity/line checks. No storage
  proportional to numeric ID, exponent, line or anchor. Output expansion
  can exceed the byte budget even for accepted input.
* Use the supplied free-capable allocator for all scratch and results,
  including nested restores. It must outlive its owners. Serialized,
  non-reentrant use only. Store allocator per owner. Check every
  allocation, including temporary indices, unescaping, strings and
  output. No unchecked append, implicit formatting allocation or panic
  on bad data. Count and validate output, then write into an exact
  allocation with the same traversal and checked cursor.
* Build privately with cleanup installed before each fallible stage.
  Scratch tokens may borrow input. Independent result allocations own
  metadata, text, rows, every media string including poster and custom
  data, and the canvas array. Drawing deep-copies titles, labels and
  points. Track initialized counts, destroy each completed canvas once
  and free only acquired payloads. Avoid sharing even aliased sources.
  Free scratch on every exit. No result depends on a trace arena.
* Keep old owners intact through the last input read and fallible step,
  including self-borrowed input, then transfer staged ownership, clear
  moved headers and release old storage with its own allocator. Failure
  preserves all old bytes, addresses, views, histories and playback.
  Encode never mutates source or depends on it after return. Map sibling
  resource failures by name. Restore errors stay in the rich domain.

## Verification contract

Future `proofs/Codec.lean` uses Raven Lean with no sorry, admits or
added axioms. Define mathematical specifications independently of
bounded implementations. Prove the decimal prefix invariant, checked
step iff in range, signed extrema, parse/print inverses and overflow
rejection. For binary32 prove scaled comparisons preserve rational order,
exponent shortcuts and limb bounds suffice, midpoint selection implements
nearest-even including subnormal and overflow boundaries, and the
selected shortest candidate lies in the correct interval with no shorter
candidate. Prove finite bit round trip including the separate zero sign.
For strings prove surrogate split/join and unescape(escape(s)) = s on
scalar sequences, with cursor bounds and progress for token scanning.
For records prove last-key selection and last-line normalization are
idempotent and canonical emission followed by projection preserves
supported fields. Test the corresponding Odin procedures with boundary
vectors. These proofs concern pure algorithms. Allocator behavior, ABI,
compiler correspondence and Rust byte equality need separate checks.

Future `codec.qnt` defines `init`, `step` and invariant `safe`. Start
with op = "init", empty owners and no error. Use a finite table of
literal documents, malformed inputs and independently specified exact
canonical outputs. Record op and all inputs in each post-state, including
fixture, source choice and forced allocation failure. Model decode,
encode, decode saved output, restore, destroy each owner and reuse.
Guard operations requiring a live source. Invariant checks live flags,
matching persistent projection, error class/message/offset, saved output
independence and unchanged destination on failure using pre-step snapshots.
A saved encoding may describe an earlier document. Avoid large JSON
integers in the trace transport by representing document bytes as strings.

`replay/main.odin` imports the production package and
`../../../vendor/raven/quint-odin`. Use typed Driver callbacks as in
`../diff/replay`. Apply only decoded action inputs, compare every
observable at init and after every step, including actual encoded bytes,
view contents, restore status, next IDs, playback and history observations.
Track successful owner lifetimes separately, clone retained trace data,
clean up on mismatch and between traces. Exercise real failing allocators.
Keep deterministic seeds and failing ITF under .raven, shrink and replay
before and after a fix. Regression promotion under tests requires a later
implementation stage. Model coverage is finite and separate from proofs.

### Acceptance matrix

| Case | Required evidence |
|---|---|
| `lifecycle_run` | Minimal root, decode A, encode, replace by B, destroy document, decode saved A, destroy output, repeated destroy and reuse. Exact bytes and independent state after each step |
| `invalid_run` | Reject bad syntax, missing required nullable key, wrong format and bad nested tag over a live result. Preserve old view and saved output, then succeed on fresh input |
| `restore_run` | Valid video and sparse shapes restore with default playback and empty history. Wire-only bad anchor or span round trips but live restore preserves prior store on rejection |
| `failure_run` | Fail first allocation of replacement decode and encode, preserve both owners, retry with working allocator and release in either order |
| Rust `persist_round_trip_rich_and_canvas` | Reproduce 漢😀 plus three placeholders, image/video/custom, false underline, center block, camera (2,−4,1.5), rect IDs 3 and 7, unknown nested key and wrong format. Truncated `{"format": ` gives `expected JSON value` at 11 |
| All records | Both displays, four alignments, all span options independently absent and present, duplicate lines and explicit default, all four media including dangling canvas, null/empty poster, playing beyond duration, custom NUL. All six shape tags, empty and repeated points, flipped corners, Unicode labels, absent/transparent fill, raw zoom and negative sizes. Change transient state and verify unchanged bytes |
| JSON baseline tests | `json_surrogate_and_escaped_strings` and `json_rejects_invalid_syntax_with_offsets`. Check 😀 from paired escapes, every C0, slash, quotes, backslash, U+FFFD, lone halves, malformed hex, invalid UTF-8 and multibyte prefixes. For `[1,]`, `{"a":1,}`, `01`, `1.`, `true false` require offsets 3,7,1,2,5 respectively |
| Parser and schema failures | Each diagnostic above, all truncated prefixes, every required key removed, wrong types and nulls, duplicate escaped keys, malformed ignored values, several errors together to check precedence, reversed input key order |
| Identity and widths | 0, 1, 2^53±1, i64 min/max, M−1, M, adjacent overflows, -0, fraction/exponent misuse, 255/256. Duplicate element before later malformed row, M before duplicate, shape [M,3,3], multiple repeated groups, same IDs across separate canvases |
| Binary32 | Bitwise ±0, adjacent subnormals, normal boundary, max finite, midpoint and one decimal unit either side, long mantissas, extreme signed exponents, underflow/overflow, double rounding traps, shortest ties, NaN and both infinities per export lane. Seeded random finite bit patterns and Rust decimal fixtures |
| Resources and ownership | At and just over each limit including ignored data, huge unterminated nesting, expansion on escaping, checked arithmetic helpers, nil tags. Poison source and scratch, borrow from old owner, retain store after destroy, mutate independent sources. Fail each allocation in turn through first success including late canvas, nested labels, poster, sort and output, alternate allocators, verify original addresses, no leaks or double free and successful retry |
| Coordinator differential | Read actual baseline files both ways. Compare Rust decode → Rust encode with Odin decode → Odin encode byte for byte, cross-read both outputs and compare persistent fields and float bits. Match Rust failures by message and offset. Record budget and live-store restrictions separately |

### Future foreground commands

From repository root in the existing mise environment, after implementation
and drawing availability. Keep each complete stdout/stderr log under
`.raven` and record its full path, command, seed and terminal exit status.
Poll any yielded handle until exit. Missing traces, partial logs or a
nonzero status cannot establish a pass.

```sh
.raven/raven lean prove odin/rich_codec/proofs/Codec.lean
.raven/raven quint check odin/rich_codec/codec.qnt
traces=$(mktemp -d .raven/rich-codec.XXXXXXXX)
quint test odin/rich_codec/codec.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
odin test odin/rich_codec -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-debug
odin test odin/rich_codec -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-speed
odin build odin/rich_codec/replay -debug -vet -out:.raven/rich-codec-replay-debug
.raven/rich-codec-replay-debug "$traces"/*_run.itf.json
odin build odin/rich_codec/replay -o:speed -vet -out:.raven/rich-codec-replay-speed
.raven/rich-codec-replay-speed "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/rich_codec/replay .raven/raven quint test odin/rich_codec/codec.qnt safe 100 60 12345
```

Design stage only. No implementation, proof, replay, comparison or test
result is claimed. The coordinator runs `mise run test` after integration.
