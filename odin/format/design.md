# Headless document formatting

This design covers the future `emaki_format` package on Odin dev-2026-12.
The design step adds only this document. The coordinator owns Rust differential
testing, task registration and the full suite. No editor mutation, cursor
remapping, file discovery, GUI, Gekko, Metal, foreign runtime or new dependency
belongs in the formatter.

## Contract review

The executable reference is
`.raven/format-reference/crates/emaki-core/src/format.rs`, including both
document entry points. The corresponding
`.raven/format-reference/proofs/Emaki/Format.lean` proves properties of
horizontal trimming, line count and clamped selections. It defines general
semantic preservation and idempotence predicates without proving them for the
syntax formatters. The identity example does not describe Rust plain text.
The following invariants come from reviewing those sources against
`odin/highlight/types.odin` and the package boundaries in `ODIN-PACKAGES.md`.

1. **Dispatch and determinism.** Import `highlight "../highlight"` and accept
   its `Language_Id` directly. The five cases below are exhaustive. For valid
   UTF-8 and sufficient resources the result depends only on the input bytes,
   mode and checked flag. Checked and unchecked results agree outside JSON
   and on every accepted JSON document.
2. **Byte fidelity.** Copy retained source spans verbatim. Never normalize
   Unicode, decode then re-encode escapes, sort keys, coerce numbers or insert
   an implicit CLI newline. All positions are zero-based input byte offsets.
   EOF is `len(text)`. A valid encoded U+FFFD is ordinary content.
3. **Progress and bounds.** Each scan consumes bytes, finishes a pending
   container transition or stops with a result. Cursors stay in
   `[0, len(text)]`. Use checked lookahead and an explicit heap stack for
   strict JSON. No call chain grows with input depth. Each frame corresponds
   to one unmatched opener, so depth is bounded by input bytes. Indentation
   cannot underflow. Check addition, multiplication, capacity growth and
   conversion to Odin `int` before allocation or indexing.
4. **Atomic ownership.** An error exposes no output. The input and any
   previously owned result remain byte-for-byte intact. A success owns its
   bytes independently of the source, even for unchanged text. Empty success
   is distinguished from failure by status.

## API and lifetime

Expose `format_document` and `format_document_checked` taking language,
borrowed `string` and explicit `runtime.Allocator`, returning a fresh
`Output` and `Diagnostic` by value. Keep scanners, frames and emitters
package-private. Keep the Rust helpers internal, including the width parameter.
The only project import in production is highlight, which already imports
document. No highlighter state or document instance is required.

`Output` owns a dynamic byte array carrying its allocator. Treat it as
move-only. Views expire at `output_destroy(&out)`, which frees and zeroes
the owner and tolerates a second call. The allocator must outlive the owner.
A diagnostic contains a status, byte offset and static message. Use
`.None` with zero offset and empty message on success, `.Invalid_Json`
with Rust's first error and message, or `.Invalid_Utf8` at the start of the
first malformed sequence. Use offset zero for `.Overflow` and
`.Out_Of_Memory`. Validate UTF-8 before any syntax work in every mode.
This explicitly handles bytes excluded by Rust's `&str` type.

Use the supplied allocator for frames and staged output. Defer cleanup on
every return, transferring only the complete output on success. Check every
growth and write, including partial append failures. Validate checked JSON
before emitting. For unchecked JSON determine fallback before expanding
indentation. A counting pass with the same layout rules can preflight exact
output size and reserve once. Budget O(input + output) time, O(depth) strict
validation scratch and constant additional scan state. Deep pretty output can
be quadratic. Return a resource error on unrepresentable size or failed
allocation without imposing a new syntax depth limit. A caller replacing an
owner must stage the return separately and release the old owner only after
success.

## Mode rules

### PlainText

Split on LF including the final empty field, strip only suffix ASCII spaces
and tabs from each field and join with LF. Preserve every LF and all CR
bytes. In particular, spaces immediately before CRLF survive.

### Rust and TypeScript

Use Rust `str::lines` behavior here and in Markdown. Empty input has no
rows, LF terminates a row, CR immediately before LF belongs to the separator,
and final LF adds no phantom row. Emit LF before each retained row with
original index greater than zero. If input ends in LF and output does not,
append one LF. This can shorten trailing blank runs. Do not promise whole
document idempotence for these line rules.

Trim Unicode White_Space at both ends of each code row. Preserve empty rows
without indentation or level changes. For a nonempty row count consecutive
initial `}`, `]`, `)` bytes as L. Emit four spaces per
`max(0, level - L)` followed by the trimmed bytes. Scan the full trimmed row
from neutral state. Single and double quotes protect delimiters and `//`,
backslash inside a quote skips the next byte if present, and unquoted `//`
ends counting. Count all three opener and closer kinds together. Next level
is `max(0, level + opens - closes)`, including the leading closes exactly
once. No per-character clamping. This is a line heuristic. Rust lifetimes,
raw strings, block comments, template literals and multiline strings get no
extra parsing. Interior bytes survive, but trimming and reindentation can
affect multiline literal contents.

### Markdown

Trim only trailing ASCII spaces and tabs. Keep the first empty row in each
run, including leading runs, and apply the shared line ending rule. The Rust
counter skips every blank after the first despite its comment. Preserve
leading content whitespace. Fences and two-space hard breaks receive the
same treatment as other rows.

### Json

Checked validation requires one value followed only by JSON whitespace
(space, tab, LF, CR). At root track value then EOF. Frames distinguish
initial key/value or end, mandatory key/value after comma, colon, object
value, and comma or matching end. Completing a child resumes its parent's
separator state. Only the initial position permits closing without an item.
Check punctuation where expected and report the current cursor before
consuming an offending byte. Match literal bytes in order. Numbers follow
`-?(0|[1-9][0-9]*)([.][0-9]+)?([eE][+-]?[0-9]+)?`. Reject a second
integer digit after leading zero there. Require digits after decimal point
and exponent sign. Strings reject raw controls below 0x20 and allow only
quote, backslash, slash, b, f, n, r, t or u followed by four hex digits
after backslash. Accept isolated escaped surrogate units as Rust does.
Duplicate keys remain ordered.

Layout skips Rust ASCII whitespace outside strings (JSON whitespace plus
form feed). Copy quoted spans including backslash and the following scalar
unchanged. Compact matching empty containers. Other opens emit the opener,
increase depth and start a new line. Closes decrease depth saturating at
zero and start a new line before the closer. Commas start a new line after
the comma. Each new line gets two spaces per current depth. Emit one space
after each colon. Copy other scalars and terminate nonempty output with LF
if missing. Valid JSON preserves the ordered token spellings and formatting
it twice gives identical bytes.

Unchecked layout uses a depth counter without delimiter matching except for
empty pairs. An unterminated string or nonzero final depth selects plain
trimming of the original input. A stray closer or mismatched pair can still
produce layout. Keep this behavior separate from the strict oracle. On
checked failure the caller retains the original document by declining to
commit any output, consistent with the Lean invalid-input intent.

## External consumers

`oracle/` is a separate main package. Map exactly one lowercase argument
`plain`, `json`, `rust`, `typescript` or `markdown` to the corresponding enum
(`language_name(.PlainText)` spells it `plaintext`). Read binary stdin through
EOF, including NUL, call the public checked API and write all result bytes
with short-write handling. Exit 0 with empty stderr. Invalid JSON exits 2
with only decimal offset and LF on stderr and no stdout. Use the same
offset protocol for malformed UTF-8 in JSON mode. For other malformed UTF-8,
usage, resource and I/O errors use exit 1 and a stderr diagnostic. No stdout
before format success. A failed stream write may already have sent a prefix.
Return the status from a helper so deferred input and output cleanup runs
before process exit.

## Verification scope

In `proofs/Format.lean` use standalone pure definitions and induction without
admits, sorry or new axioms. Prove suffix trimming is nonexpanding, idempotent
and preserves the ordered non-horizontal characters. Lift to LF fields with
separator count preserved. Prove Markdown blank compression on trimmed rows
preserves nonblank rows in order and leaves no adjacent blanks. Prove the
code indentation and next-level bounds with natural subtraction. For JSON
define layout over structural tokens and opaque lexemes with explicit
whitespace events. Prove erasing layout whitespace recovers the exact token
sequence and reapplying layout after erasure is stable. State tokenization
and well-formedness assumptions. These results do not verify the byte parser,
native arithmetic, memory handling or CLI. No Lean linkage is needed.

In `format.qnt` model a bounded client with a retained result and last call.
Generate short byte lists from line fragments, quoted atoms, nested JSON
constructors and targeted corruptions. Compute expected bytes from independent
row operations and JSON tree rendering, and offsets from the length of the
valid prefix at construction. Include checked and unchecked calls, reformat
of retained output, injected first-allocation failure on nonempty output,
and release. Record `op = "init"` initially and all action inputs in each
post-state. Define `safe` to check status and offset bounds, exact successful
commit, preservation of the previous owner on error, absence of partial
results, release to empty and stability on valid JSON reformat. Record prior
state for transition checks. Cover these paths with named runs
`plainTest`, `markdownTest`, `rustTest`, `typescriptTest`, `nestedJsonTest`,
`escapeOffsetTest`, `fallbackTest` and `rollbackReleaseTest`.

`replay/` imports the public package and `vendor/raven/quint-odin`. Decode
only operation inputs to drive real calls, allocator injection and destroy.
Reformat the actual retained bytes. Compare ownership, bytes, last result,
status, offset and prior-state witnesses at init and after every action.
Reject malformed actions. Never derive actual values from trace expectations.
Copy any retained trace data before step storage expires. Clean up on
divergence too. Demonstrate a changed expected byte or offset fails replay.

## Acceptance matrix

Examples use escaped line endings. Each row is a future check.

| Surface | Cases | Acceptance |
| --- | --- | --- |
| Plain | Empty, whitespace only, NUL, multibyte, repeated LF, `a \r\nb\t\n` | Exact bytes, last example gives `a \r\nb\n`, stable second pass |
| Both code modes | `{\nx\n}\n`, leading mixed closers, `}{`, Unicode edge spaces, CRLF, quoted escaped quotes and braces, URL and comment delimiters | Four spaces before x, no negative level, quoted or commented delimiters do not affect next row, compare trailing blank runs to Rust |
| Markdown | Leading blanks, tabs, fences, hard breaks, bare CR, `a  \n\n\n b\n` | Last case gives `a\n\n b\n`, preserve interior and leading content |
| Checked JSON success | Scalars, empty pairs, nested arrays and objects, repeated keys, `-0.50E+03`, escaped quotes, backslash parity, punctuation in strings, emoji, `\uD800` | Exact lexemes, `[{},[]]` gives `[\n  {},\n  []\n]\n`, revalidate and compare second pass |
| Checked JSON failure | Empty, `01`, `1.`, `1e+`, `truX`, `[1,]`, `{"a":1,}`, `"é"x`, `"\q"`, `"\u12Z4"` | Respectively offsets 0, 1, 2, 3, 3, 3, 7, 4, 2, 5. Also assert first cursor for controls, missing colon, mismatched closer and truncated string |
| Unchecked JSON | Open string, unfinished array, `[}`, extra closer, form feed | Original plain trim only on fallback conditions, verify strict rejection separately |
| UTF-8 | Every mode and entry point, stray continuation, overlong, truncated, encoded surrogate, above U+10FFFF, valid U+FFFD | First malformed sequence offset, no output or mutation, valid replacement character preserved |
| Resources | Deep incomplete input, deeply valid input at manageable output size, synthetic near-max size calculations, fail each allocation and resize in turn | No stack overflow, checked overflow, prior output readable even when borrowed as input, retry succeeds, double destroy safe, zero leaks or invalid frees |
| Oracle | All modes, chunked stdin, empty input, embedded NUL, malformed JSON after multibyte prefix, bad argv, I/O failure | Compare exit, raw stdout and stderr separately. Coordinator compares Rust bytes and offsets |
| Evidence | External builds, dependency report, Lean, named and sampled ITF, negative replay | No Gekko or platform dependency in formatter, all named paths exercised, divergence detected, proof scope reported separately |

### Planned commands from checkout root

Use the existing pinned tools and repository Raven binary. Save complete
foreground logs and exit statuses under `.raven` including seed and failing
trace path. Replay each named trace and require a nonempty trace set.
These commands require the future implementation.

```sh
mise exec -- odin test odin/format -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/format-tests
mise exec -- odin test odin/format -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/format-speed
mise exec -- odin build odin/format/oracle -vet -out:.raven/format-oracle
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/format/oracle --require odin/format --forbid vendor/gekko
mise exec -- .raven/raven lean prove odin/format/proofs/Format.lean
mise exec -- .raven/raven quint check odin/format/format.qnt
mise exec -- odin build odin/format/replay -vet -out:.raven/format-replay
mise exec -- quint test odin/format/format.qnt --backend typescript --out-itf '.raven/format-{test}.itf.json'
for trace in .raven/format-*Test.itf.json; do
  .raven/format-replay "$trace" || exit 1
done
RAVEN_RUNNER=odin/format/replay mise exec -- .raven/raven quint test odin/format/format.qnt safe 100 60 12345
```

The coordinator runs the differential harness and `mise run test` after
integration. No formatter test target exists at design time.
