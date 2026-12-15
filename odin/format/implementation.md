# Headless document formatting: implementation notes

Package `emaki_format` (Odin dev-2026-12, macOS), implementing `design.md`.
Port of `crates/emaki-core/src/format.rs` at Emaki 6937479 (reference copy under
`.raven/format-reference`). The headless package has no GUI dependency.

## Verification

Run `mise run test:format-native` and `mise run verify:format`. The second round passed
50 native tests in both builds. Each build matched 285 reference cases
against the Rust formatter in `tests/format_oracle`. The CLI script checks
raw output, error status, malformed input, short reads and closed streams.
Raven audited 196 Lean theorems. Nine named traces and 100 generated traces
replayed without tracked leaks or bad frees. The 1,000-sample Quint run
passed after restricting the diagnostic offset bound to calls with live
input. The retained regression checks that releasing input preserves a
previous error offset and rejects a mutated offset.

## Files

| File | Purpose |
| --- | --- |
| `format.odin` | the whole public API: `Status`, `Diagnostic`, `Output`, `output_*`, `format_document*` (round 2 moved everything else out, see `implementation-r2.md`) |
| `engine.odin` | `#+private`: UTF-8 validator, counting/writing sink, all five modes, strict JSON validator |
| `format_test.odin` | `#+private` unit tests: every mode, offsets, UTF-8, deep input, allocation-failure sweeps, overflow |
| `format_independent_test.odin` | `#+private` independent reference model, generators, differential, boundary, allocation and integration tests (26 tests) |
| `oracle/main.odin` | external consumer CLI (`#+build darwin`, libc `read`/`write`) |
| `oracle/check.sh` | CLI contract checks (exit status, raw stdout and stderr) |
| `oracle/visibility_check.sh` | importer probe: an external package cannot name any internal declaration |
| `design.md`, `tests.md`, `review.md` | contract, test report, round-1 review (historical); round 2: `implementation-r2.md`, `tests-r2.md`, `review-r2.md` |
| `proofs/Format.lean` | standalone Lean 4 proofs (no imports, no `sorry`, no axioms) |
| `format.qnt` | bounded Quint model, invariant `safe`, named runs `*Test` |
| `replay/main.odin` | typed ITF replay against the real package |

## API

```odin
format_document         :: proc(lang: highlight.Language_Id, text: string, allocator: runtime.Allocator) -> (Output, Diagnostic)
format_document_checked :: proc(...same...)            // JSON is strictly validated first
output_bytes / output_string :: proc(^Output) -> []u8 / string   // borrowed views
output_destroy          :: proc(^Output)                // frees, zeroes, safe to repeat
Status :: enum { None, Invalid_Json, Invalid_Utf8, Overflow, Out_Of_Memory }
Diagnostic :: struct { status: Status, offset: uint, message: string }  // message is static
```

An error returns a zero `Output`, so nothing is exposed and the caller's earlier owner and the
borrowed input are untouched. A caller replacing an owner stages the new result and destroys the old
one only after success (the replay does exactly this, with the old owner borrowed as the input).
Success with empty output returns a zero `Output` and does not allocate.

## How it works

* **Validation order.** UTF-8 is validated first in every mode and entry point (strict: no overlongs,
  encoded surrogates or values above U+10FFFF), then checked JSON.
* **Two passes, one allocation.** Every mode is a function `text -> Sink`. Pass 1 runs it in counting
  mode (O(1) per indentation run) to get the exact size, to choose the unchecked-JSON fallback before
  any indentation is expanded, and to detect overflow. Pass 2 writes into one buffer allocated with
  exactly that size, so a write cannot reallocate; the only allocations are that buffer and, for
  checked JSON with a nonempty container, one bit store for the validator's frames (round 1 used a
  growing `[dynamic]u8` of opener bytes; see `implementation-r2.md`). Both passes are the same
  deterministic function, and a size mismatch is reported as `Overflow` and cleaned up.
* **No recursion.** Strict JSON uses an explicit stack of one bit per unmatched container (object or
  array) and a three-state machine (`Value`, `Key`, `After`). Unchecked layout uses a depth counter.
  Deep input cannot overflow the call stack; deep valid output is quadratic in size and is bounded
  only by memory or `Overflow`.
* **Checked arithmetic.** The sink rejects totals above `max(int)` and indentation products that
  overflow `uint`; counting a huge indent is O(1).

## Differences from Rust (deliberate or documented)

1. **Malformed UTF-8** is an explicit error (`Invalid_Utf8`, offset of the first bad sequence); Rust
   cannot receive it because it takes `&str`. In JSON mode the oracle reports it like a JSON error.
2. **PlainText:** Rust's final "append LF if input ended in LF and output did not" branch can never
   fire (the last field is empty, so the output already ends in LF). It is documented and omitted.
3. **`str::lines`** is reproduced as the design specifies (CR before LF belongs to the separator; a
   bare final CR stays in the row). Code modes still trim Unicode `White_Space` from both ends, so a
   trailing CR is removed there; Markdown trims only ASCII space and tab, so it is kept.
4. **Markdown** keeps the first blank row of every run (including a leading run) and, as in Rust,
   still counts skipped rows in the "original index > 0" newline rule. The Rust comment ("collapse 3+
   blank lines to 2") does not match this behavior; behavior was kept.
5. **Rust/TypeScript** keep the heuristic scan exactly: quotes `"` and `'` protect delimiters and
   `//`, a backslash in a quote skips one byte, closers are not clamped per character, the leading
   closers are counted once. Lifetimes, raw strings, block comments and multiline literals get no
   extra parsing. Whole-document idempotence of these two modes is neither proved nor promised.
   (Round 1 attributed this to "trailing blank runs can shorten"; that is not the mechanism and is
   corrected in `implementation-r2.md`.)
6. **JSON layout** is byte-wise inside strings (`\` copies the next byte); because input is valid
   UTF-8 and escapes are single bytes or leading bytes followed by continuation bytes, this equals
   Rust's char-wise copy. Whitespace outside strings is Rust `is_ascii_whitespace` (including form
   feed), while the strict validator accepts only space, tab, LF and CR.
7. **Unchecked JSON** falls back to plain trimming when a string is open or the final depth is nonzero;
   a stray closer or mismatched pair still lays out (depth saturates at zero), exactly as Rust.
8. **Language dispatch** is exhaustive over `highlight.Language_Id`; an out-of-range enum value behaves
   as PlainText.
9. The width parameter of Rust `format_braced_code` is the internal constant `CODE_INDENT_WIDTH = 4`.

## Oracle CLI

`format-oracle MODE < in > out` with `MODE` in `plain json rust typescript markdown`. Reads stdin to EOF
(NUL included), calls `format_document_checked`, writes exactly the result bytes (looping over short
writes, retrying `EINTR`). Exit 0 with empty stderr on success. Invalid JSON, and malformed UTF-8 in
json mode, print the decimal byte offset and LF to stderr and exit 2 with empty stdout. Usage errors,
malformed UTF-8 in other modes, resource errors and I/O errors exit 1 with one stderr line. Nothing is
written to stdout before formatting succeeds. `run()` returns the status so deferred cleanup runs
before `os.exit`.

## Proof scope (`proofs/Format.lean`)

Proved (by induction/`simp`/`omega`, baseline trim lemmas kept verbatim):

* horizontal trim: nonexpanding, idempotent, preserves ordered non-horizontal characters;
* LF fields: field count, LF separator count and non-horizontal characters preserved, output never
  grows, second pass identical;
* Markdown compression: nonblank trimmed rows preserved in order, no adjacent blank rows, never more
  rows, first row kept;
* level arithmetic with natural subtraction: row indent at most the level, next level bounded and
  exactly accounted unless it saturates;
* JSON layout over tokens and opaque lexemes: erasing layout recovers the exact token sequence for
  every depth and pending state; formatting twice is the identity; the fallback depth counter is
  bounded by opens and closes; unbalanced input cannot reach depth zero. Concrete `decide` examples
  include `[{},[]]`.

Assumed, not proved: the byte scanner splits fields, rows and tokens as modeled, string and number
lexemes are opaque (copied verbatim), and the strict validator, UTF-8 decoding, native arithmetic,
allocation, the sink and the CLI are covered only by tests and the replay.

## Quint model and replay

`format.qnt` models one retained owner and the calls above. Expected bytes come from independent
byte-list row operations (`lines_of`, `rtrim_h`, `trim_u`, bracket scan, blank-run compression) and a
JSON tree renderer (`arr`, `obj`, `leaf`, `pretty`); expected offsets are the valid-prefix length plus
a fixed delta for each targeted corruption (`TAILS`), the truncation point, or the trailing-garbage
position. Allocation failure is injected only where the output is nonempty. `safe` checks status and
offset bounds, exact successful commit, owner preservation and no output on error, reformat stability,
release-to-empty and the init state. Named runs (nine): `plainTest`, `markdownTest`, `rustTest`,
`typescriptTest`, `nestedJsonTest`, `escapeOffsetTest`, `fallbackTest`, `rollbackReleaseTest`,
`releaseDiagnosticTest`. The
model alphabet is ASCII plus the corruption bytes; Unicode `White_Space` beyond ASCII is covered only
by the Odin unit tests.

`replay/main.odin` decodes operation inputs only, drives real calls through a fail-first-allocation
allocator, reformats the actual retained bytes in place, and compares op, inputs, retained bytes,
ownership (`cap(held.data) > 0`), produced bytes, status, offset and the pre-state witnesses at init and
after every action, rejecting unknown ops, unknown languages, non-byte values and non-canonical
release/init inputs. `held_lang` and `held_stable` are model bookkeeping (decoded, not observed). The
driver's tracking allocator fails the run on leaks or bad frees, and `cleanup` runs on every path.

## Known gaps

* The allocation sweeps assume the allocator procedure sees `Alloc`/`Resize` modes as written in
  `fail_proc`; a different dynamic-array growth strategy only changes how many ordinals fail, not the
  assertions.
