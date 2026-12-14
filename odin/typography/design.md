# Typography core contract

Design for Odin dev-2026-12 on 64-bit macOS. Metal clients consume plain
values. No UI, catalog, shaping, renderer, I/O, mutable globals, runtime
bindings, new dependencies or persistent state machine. Use Odin base/core.
The coordinator owns the independent Rust oracle in `tests/typography_oracle`,
task integration, parity inventory and full suite.

Reviewed against `git show 6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-core/src/typography.rs`
including all four tests, the same revision's core `lib.rs` exports and
`crates/emaki-gpui/src/fonts.rs` slot match. Follow AGENTS.md,
ODIN-MIGRATION.md and ODIN-PARITY.md. Retain the THIRD_PARTY_NOTICES.md
credit in source headers for Anomaly's Rune, rune-text and rune-core::tok
(https://github.com/anomalyco/rune, MIT, Copyright Anomaly), via Emaki.

## Frozen public Odin declarations

Import as `import t "../../odin/typography"` from the oracle. Bodies omitted.
All helpers and tables outside this list are private.

```odin
package typography

import "base:runtime"

Status :: enum u8 { Ok, Invalid_UTF8, Overflow, Allocation_Failed }
Font_Kind :: enum u8 { System, Sans, Serif, Mono, Named }
Font_Slot :: struct {
    kind: Font_Kind,
    name: string,
}
Text_Style_Spec :: struct {
    size, weight: f32,
    family: Font_Slot,
    line_height, tracking: f32,
    italic: bool,
}
Typography_Scale :: struct {
    caption, xs, sm, body, label, section, title: Text_Style_Spec,
    heading_1, heading_2, heading_3: Text_Style_Spec,
    mono_body, mono_caption: Text_Style_Spec,
}
Role :: enum u8 {
    Caption, Xs, Sm, Body, Label, Section, Title,
    Heading_1, Heading_2, Heading_3, Mono_Body, Mono_Caption,
}
Text_Direction :: enum u8 { Ltr, Rtl, Auto }
Family_List :: struct {
    names: []string,
    allocator: runtime.Allocator,
}
Collapsed_Text :: struct {
    text: string,
    owned: bool,
    allocator: runtime.Allocator,
}

named_font :: proc(name: string) -> (slot: Font_Slot, status: Status)
text_style :: proc(size, weight: f32) -> Text_Style_Spec
with_family :: proc(style: Text_Style_Spec, family: Font_Slot) -> Text_Style_Spec
mono :: proc(style: Text_Style_Spec) -> Text_Style_Spec
serif :: proc(style: Text_Style_Spec) -> Text_Style_Spec
italic :: proc(style: Text_Style_Spec) -> Text_Style_Spec
with_line_height :: proc(style: Text_Style_Spec, height: f32) -> Text_Style_Spec
with_tracking :: proc(style: Text_Style_Spec, tracking: f32) -> Text_Style_Spec
resolved_line_height :: proc(style: Text_Style_Spec) -> f32
scaled_style :: proc(style: Text_Style_Spec, factor: f32) -> Text_Style_Spec
default_scale :: proc() -> Typography_Scale
scaled_scale :: proc(scale: Typography_Scale, factor: f32) -> Typography_Scale
family_for_role :: proc(scale: Typography_Scale, role: Role) -> Font_Slot
family_list_for_slot :: proc(slot: Font_Slot, sans: ^string = nil, serif_name: ^string = nil, mono_name: ^string = nil) -> (raw: string, present: bool, status: Status)
parse_font_family_list :: proc(raw: string, allocator := context.allocator) -> (list: Family_List, status: Status)
destroy_family_list :: proc(list: ^Family_List)
first_strong_direction :: proc(text: string) -> (direction: Text_Direction, found: bool, status: Status)
direction_of :: proc(text: string) -> (direction: Text_Direction, found: bool, status: Status)
is_rtl :: proc(direction: Text_Direction) -> bool
is_whitespace_collapsed :: proc(text: string) -> (collapsed: bool, status: Status)
collapse_whitespace :: proc(text: string, allocator := context.allocator) -> (result: Collapsed_Text, status: Status)
destroy_collapsed_text :: proc(result: ^Collapsed_Text)
collapse_whitespace_owned :: proc(text: ^string, allocator := context.allocator) -> Status
```

## Values and role selection

Zero slot means System. Use `Font_Slot{kind = .Sans}` etc. Only Named
carries a name, possibly empty or a raw list. Other slots require empty
name. Compare valid slots by kind and byte content, including as map keys.
Named borrows immutable valid UTF-8 through the lifetime of every copy.
Use named_font to validate external names. Directly constructed values
must satisfy the same invariants. Style operations accept well-formed
values and allocate nothing. text_style sets System, +0 height and tracking,
and false italic. Each builder copies and replaces only its indicated field.
mono and serif replace the entire slot. italic sets true.

Use binary32 throughout, round each multiply once, preserve signed zeros,
subnormals, infinities and NaN semantics. No fast math or weight clamp.
Resolve height as height if strictly positive, else size times 1.35f32.
Scale by finite factor clamped to [0.5, 4], substituting 1 for either
infinity or NaN before multiplication. Multiply size, tracking and strictly
positive explicit height by that factor. Otherwise set height to +0,
even for NaN or negative zero. Keep weight, family and italic unchanged.
Scale each supplied field independently, including customized styles.

default_scale represents both Rust Default and DEFAULT. All tracking is
+0 and italic false. Role order matches the fields below.

| Field | Size | Weight | Height | Family |
|---|---:|---:|---:|---|
| caption | 11 | 400 | 15 | System |
| xs | 11.5 | 400 | 16 | System |
| sm | 12 | 400 | 17 | System |
| body | 12.5 | 400 | 18.5 | System |
| label | 12 | 500 | 16 | System |
| section | 11.5 | 600 | 16 | System |
| title | 14 | 600 | 20 | System |
| heading_1 | 22 | 700 | 28 | System |
| heading_2 | 18 | 600 | 24 | System |
| heading_3 | 15 | 600 | 21 | System |
| mono_body | 12.5 | 400 | 18.5 | Mono |
| mono_caption | 11.5 | 500 | 16 | Mono |

The core has named fields without a role enum. family_for_role projects
the corresponding current style's family. family_list_for_slot isolates
the pure selection before resolve_slot in fonts.rs. System returns empty
and absent. Named returns its list verbatim. Sans, Serif and Mono select
the respective override or, for nil, "sans-serif", "serif", "monospace".
An explicit empty override is present. Validate only the selected string.
Return a borrow of its bytes or a literal. No font availability queries.

## Byte, ownership and failure contracts

All external strings have readable lengths and storage. Validate strict
UTF-8 over the entire consumed string before allocating or returning any
semantic answer, even after an early strong scalar or paragraph end.
Reject overlong, truncated, surrogate, stray continuation and above-maximum
encodings. Accept literal U+FFFD and embedded NUL. Invalid_UTF8 extends
Rust's valid-str domain. On failure return zero values alongside status.
Check int counts, products and offsets before arithmetic, use Overflow
for unrepresentable sizes and Allocation_Failed for allocator refusal.
Propagate all allocation errors, including temporary keys and growth.
Use only the supplied allocator for scratch and output. Release scratch
and partial results on every exit. Require a live free-capable allocator
with successful frees, and non-nil pointers to mutable owner variables.

* Family_List owns the name slice and each exact-length string independently
  of raw. Empty list needs no backing allocation.
* Canonical collapse returns the original pointer and length, owned false,
  zero allocator and zero allocations. Changed text returns owned true
  with the supplied allocator, even when the result is empty. Allocate
  exactly the output length after counting or use empty storage for zero.
* Destroy only owned storage with its recorded allocator, then zero the
  record. Destroying zero or already cleared records is safe. Treat owners
  as move-only. Borrowed bytes must remain live and immutable while used.
* The owned counterpart takes an exclusive exact-length string allocation
  from the supplied allocator (or empty). It implements Rust's move via
  the same caller variable. Canonical input stays pointer-identical with
  no allocate/free. For changes, finish replacement before freeing the old
  allocation and updating the variable. Errors leave original bytes,
  pointer and ownership intact. Caller frees the final nonempty string once.

## Reviewed scan invariants

Each successful UTF-8 step consumes 1–4 bytes within the remaining span.
Stop at invalid input. All cuts are scalar boundaries. Use Rust's Unicode
properties for the oracle toolchain. Check Odin tables for version and
property differences, especially Alphabetic beyond general category L.
Record discrepancies and test corrections against the independent oracle.

**Families.** Maintain either no quote or one ASCII single/double delimiter.
Outside quotes either delimiter opens a quote and comma flushes. Inside,
only the matching delimiter closes. Omit delimiters, concatenate fragments,
copy everything else including opposite quotes and backslashes. Flush
at EOF even when unmatched. Trim Unicode White_Space, strip all contiguous
single/double quotes at both ends, then trim whitespace once more. Drop
empty and all-Control (0000–001F, 007F–009F) results. Preserve mixed
controls. After each flush the output holds exactly the first surviving
spelling per lowercase key in input order. Use ASCII lowercase for ASCII,
otherwise Rust str::to_lowercase including expansions and contextual
Greek final sigma. No normalization, locale tailoring or full case folding.

**Direction.** direction_of delegates to first_strong_direction. Default
Ltr, is_rtl true only for Rtl. Return Ltr with found false for None,
never infer Auto. Initially zero, depth counts unmatched openers in the
consumed prefix. Use int bounded by consumed bytes to avoid u32 wrap on
extreme nesting. Apply these rules in order (inclusive hex ranges).

1. 2066, 2067, 2068 increment depth. 2069 decrements with floor zero.
2. At positive depth ignore all other scalars, including paragraph ends.
3. At zero, 000A, 000D, 0085, 2029 terminate with None. 2028 continues.
4. Return Rtl for any scalar in 0590–08FF, FB1D–FDFF, FE70–FEFF,
   10800–10FFF or 1E800–1EFFF, including digits, marks and FEFF.
5. Otherwise ASCII letters or Unicode Alphabetic give Ltr. Skip the rest.
   EOF gives None. The earliest decision is final for valid input.

**Whitespace.** Collapsible means 0009–000D, 0020, 0085, 1680,
2000–2006, 2008–200A, 2028, 2029, 205F or 3000. Preserve NBSP 00A0,
figure space 2007, narrow NBSP 202F, ZWJ and every other noncollapsible
scalar byte-for-byte. A base excludes controls and 2028/2029. A mark is
exactly 0300–036F, 1AB0–1AFF, 1DC0–1DFF, 20D0–20FF or FE20–FE2F.

Keep the normalized committed prefix plus a pending run summarized by
the base flag of its **last** scalar. Emit one ASCII space before the
next noncollapsible scalar if pending and either output exists or the
last flag is true and that scalar is a mark. Then copy the scalar and
clear pending. Discard pending at EOF. Each inserted byte pays for at
least one consumed byte. Output length never exceeds input length.

Canonical iff every collapsible scalar is an isolated ASCII space with
a following noncollapsible scalar and any initial space precedes a mark.
Empty is canonical. ASCII can check edges, repeated spaces and 09–0D
directly. The Unicode check must accept the initial space plus mark
and resume with no pending space. This predicate must equal the fixed
points of collapse, including for the owned entry point.

## Raven Lean obligations

In `odin/typography/proofs/Typography.lean` model finite scalar lists with
positive UTF-8 widths, explicit whitespace/base/mark predicates and ordered
direction events. Audit axioms with Raven. No sorry, admit or new axioms.
Keep theorems independent of runtime bindings.

* Prove the pending-run fold agrees with a maximal-run specification,
  preserving the noncollapsible subsequence and bounding encoded length.
  Prove canonical output and identity on canonical inputs, deriving
  idempotence and the borrow predicate in both directions. Include the
  leading mark exception and the last-base overwrite in the model.
* Define an independent projection of visible events using prefix depth
  with saturating close. Prove the depth scan returns the first visible
  strong event before a visible paragraph end, or none. Establish the
  depth bound and that inserting a balanced isolate before a visible
  suffix hides its contents, even with nested breaks.
* Prove successful steps strictly decrease remaining bytes without
  overshooting, and the scan terminates within input byte length in
  steps, including delimiter-only, neutral and pending-run paths.
  Invalid decoding terminates immediately. Relate this to each actual
  scanner loop in review.

These proofs assume correct decoding, widths and scalar classification.
Test those assumptions, Odin memory behavior, parser lowercase data and
binary32 execution separately. No Quint replay for this stateless API.

## Acceptance matrix

Port every assertion under the original four test names. Escapes below
denote actual input characters. Compare valid cases against the pinned
Rust implementation. The coordinator supplies the oracle independently.
Check Odin-only error and lifetime behavior natively.

| Test or dimension | Required observations |
|---|---|
| parses_css_font_family_lists_with_quotes_and_dedup | Quoted SF Pro Text and Hiragino Sans, duplicate sf pro text and Menlo yield three ordered names. Empty segments, tab and empty quotes yield none. Inter, quoted Noto Sans JP and sans-serif yield three. |
| typography_scale_scales_cleanly_and_resolves_line_heights | Body resolves to 18.5, new(10,400) to 13.5. At 1.12 body size is within 1e-4 of 14 and resolved height within 1e-4 of 18.5 × 1.12. |
| whitespace_collapsing_borrows_when_canonical_and_preserves_nbsp | Borrow "Hello world". Collapse "  Hello\t\n\u3000world  " to it. "100\u00A0km\nper\thour" keeps NBSP and separates words with spaces. " \u0301a" is canonical and unchanged. |
| first_strong_direction_handles_ltr_rtl_cjk_and_isolates | Hello and 日本語 Ltr, مرحبا and שלום Rtl, 12345 absent, LRI abc PDI space مرحبا Rtl. |
| Values and roles | All table cells and zero defaults, all builders chained without mutating inputs, named equality by content, every role with distinct custom family, all slots with nil, empty and populated overrides. |
| Float differential | Compare f32 bits except NaN by class. Exercise adjacent floats around both clamps, ±0, negative, tiny, maximum finite, ±infinity, NaN, overflow and underflow in factors and fields. Check resolution before and after scaling. |
| Families | Quoted comma, opposite quotes, adjacent fragments, unmatched quotes, literal backslash, repeated edge quotes, NBSP trimming, controls alone and mixed, non-ASCII duplicates, İ vs i + dot, final sigma, ß vs ss, distinct composed/decomposed forms. Release source before reading owned results. |
| Direction | Both APIs, all is_rtl values, every interval endpoint and neighbors, Arabic digits, Hebrew marks, BOM, non-letter Alphabetic, emoji, each opener, nested and unclosed spans, excess PDI, each separator inside/outside, LS vs PS, strong before break. |
| Collapse properties | Empty, all whitespace, every range boundary and neighbor, CRLF, VT, FF, NEL, LS, PS, preserved spaces, ZWJ, NUL, every mark block, " \t\u0301" loses the prefix while "\t \u0301" retains one space. Compare both paths, fixed points, byte bounds, pointer identity and ownership flags. |
| Invalid UTF-8 | Each malformed class at start, middle and end, including after decisive prefixes, across all raw string APIs and selected overrides. Assert zero result, no allocation, unchanged owned input. Contrast valid replacement character. |
| Allocation injection | Count calls and live bytes, fail each allocation ordinal through first success for parser, changed collapse and owned replacement. Verify exact frees, no partial escape, owner retry and repeated destroy. With a rejecting allocator canonical ASCII and Unicode succeed with zero calls. Test size guards near max int without fabricating invalid slices. |
| Progress and differential | Exhaust short mixed alphabets, deterministic long runs, nested isolates and quote-heavy lists. Compare bytes, order, flags and style fields. Record seed, counts, Unicode versions and minimized mismatches separately from proof evidence. |

## Foreground verification plan

Run from the repository root once implementation, tests and Raven exist.
Use a fresh complete log for each invocation and record its path and exit
status. A missing or truncated log cannot establish success.

```sh
mkdir -p .raven
mise exec -- .raven/raven lean prove odin/typography/proofs/Typography.lean > .raven/typography-proof.log 2>&1
mise exec -- odin test odin/typography -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-tests > .raven/typography-vet.log 2>&1
mise exec -- odin test odin/typography -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-speed > .raven/typography-speed.log 2>&1
```

Coordinator runs the independent comparison and integrated
`mise run test > .raven/typography-suite.log 2>&1` after task wiring.
This design records planned gates only. No implementation or proof is
present at design time.
