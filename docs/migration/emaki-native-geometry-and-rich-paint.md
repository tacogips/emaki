# Native control geometry, rich paint linking and test inventory

Status: proposed. Needs approval by a separate Neon reviewer before implementation.
Basis: source inspection of this checkout only. Nothing was built or run.

## Scope

Editable: `odin/rich_layout/`, `odin/rich_paint/`, `odin/composer/native/`,
`odin/font_catalog/native_check.py`, `tests/rich_layout/`, `tests/rich_paint/`
(neither test directory exists yet) and this file. Keep every existing test,
expected value, tolerance, checked and `-o:speed` cell, mutation control, proof
and replay. No git writes.

No Lean or Quint change is planned: these are native geometry, linker and
inventory faults. The existing Layout and Paint proofs and replays must still
pass unchanged.

## 1. Reviewed test inventory

Invariant: each `PACKAGES` count in `native_check.py` equals that package's
`@(test)` declarations and the number of tests passed in each mode.

Counted by inspection:

| Package | Recorded | Declared |
| --- | --- | --- |
| `odin/rich_layout` | 112 | 129 |
| `tests/rich_layout_integration` | 31 | 40 |

The second mismatch is not in the diagnosis. The inventory test stops at the
first failing package, which hides it.

`rich_layout` declares 120 tests in tracked files at HEAD. The other 9 are in the
untracked `face_identity_test.odin` (3) and `sized_native_test.odin` (6). The
runner is itself untracked, so git cannot show which 17 declarations came after
112. Do not claim that it can.

Rule: before changing a number, list the declarations per file and confirm each
is a real test that runs on this platform. Set the counts to the reviewed totals,
including the test added in section 3 (130 and 40 if nothing else changes). Do
not edit `test_native_check.py`, delete a test or derive counts at run time.
The integration tests may not have run under this gate before; a failure there is
a new finding to repair, not a reason to lower the count.

## 2. `rich_paint` `-o:speed` link

Cause: `weight_identity_test.odin:54-59` declares three CoreText foreign globals
that `rich_layout/font_match.odin:35-44` also declares. The optimized build is one
LLVM module, the second declaration gets a `.N` suffix and the symbol is
undefined.

Invariant: one test binary declares each foreign global symbol at most once.

Change (test file only):

- Remove the three global declarations. Keep the foreign procedures.
- Resolve the same three exported symbols at run time, by name, with the dynamic
  loader in the pinned Odin core library, and dereference each to its
  `CFStringRef`. Confirm the API in the toolchain source.
- A missing symbol or nil value fails the test. No skip, fallback or literal copy
  of the string values.
- Do not export the `rich_layout` globals; production API stays as it is.

The test still reads identities with CoreText only, so its oracle stays
independent. Regression: the existing `-o:speed` link and run, plus `-debug`.

## 3. Caret geometry at a replaced hard control

### Observed

For paragraph `a\r`, the composer returns x = 0 (pane x 6) for the stop before the
CR; a hit far to the right returns offset 0. Expected: the advance of `a`.

### What the code shows

- `native_segment_begin` shapes CR and other hard controls as U+200B.
- `native_row` takes each stop's x from `CTLineGetOffsetForStringIndex`.
  `emit_pieces` and `rich_caret_rect` pass that value through.
- The same stops feed `trimmed_row_width` (its visible end excludes the CR),
  selection rectangles and logical wrapping stops. A wrong value would also give
  zero-width selection over `a` and misaligned centred or right-aligned rows.
- The composer workspace is created without a layout cache.

So the composer consumer and its expected values are consistent with the
contract. The likely fault is the producer's stop x. This is not yet proven: no
native offsets have been dumped.

### Invariant

In a row without RTL runs, for every legal stop immediately before a zero-width
replaced control: x equals the right edge of the preceding content. That edge is
the x the same font, size and tracking give at the end of the preceding text
shaped without the control. Offsets, UTF-16 units, glyphs and row ranges do not
change.

Tracking may give the U+200B itself an advance, so the rule must not be written
as "x before the control equals x after it".

### Regression first

Add one test in `odin/rich_layout`. Expected x values come from a separate
`gekko/text` line of the preceding text, never from a `rich_layout` query.

| Input | Checks |
| --- | --- |
| `a\r` | positions at 0 and 1; row trimmed width; selection over `a` has `a`'s width |
| `ab\rcd` | mid-row stop before the CR equals the end of `ab` |
| `a\r\nb` | CR row as above; next row starts at x 0 |
| `\r` | empty preceding content gives x 0 |
| `a\r` with tracking, and right-aligned | oracle uses the same tracking; origin uses `a`'s width |
| `a\r` through a cache: cold, warm, and a new width | identical positions to uncached |

It must fail on the current code. Record the native offsets for indices 0, 1 and
2 and the lattice units, then:

| Finding | Action |
| --- | --- |
| Lattice has unit 1, CoreText gives a wrong x there | Repair in `native_row` |
| Lattice lacks or duplicates unit 1 | Repair where the lattice is built |
| Native offsets are right | Trace `x_for_stops` and `emit_pieces`; revise this design before patching |

### Expected repair

Correct the stop where `native_row` creates it, so every consumer and both cached
row forms see one value. Identify the control from data that survives a shape
cache restore: the U+200B unit in `cf_text` qualifies. A new per-segment list
would also have to be stored and accounted for in the cache entry, so avoid it.
Take x from the native line's preceding glyph extent or a native offset that the
dump shows to be right. No constants, font-name tests or composer-side patch.
A literal U+200B has the same zero width; state in the test how it behaves.
Handle consecutive controls by the same preceding edge.

Rows with RTL runs keep current behaviour: a logical predecessor is not
necessarily the visual left neighbour. If the dump shows the fault there too,
report it and revise the design.

## Acceptance

Verification runs these once; all must exit 0 with complete logs:

1. `git diff --check HEAD` and the workflow's preservation check.
2. `mise run --jobs 1 --continue-on-error test:rich-layout-native ::: test:rich-paint ::: verify:composer`

Required evidence:

- Inventory tests pass; four native cells report the reviewed counts in both modes.
- `rich_paint` links and passes under `-debug` and `-o:speed` with
  `MTL_DEBUG_LAYER=1`; its proof, model check, replay and mutation controls pass.
- The new regression failed before the repair and passes after it. If the
  implementer cannot run commands, say so; do not report a failure as observed.
- `composer_native.rich_queries_keep_paragraph_and_grapheme_boundaries` passes
  unedited.
- `hard_controls_are_replaced_identically_through_the_cache` and
  `ligature_and_crlf_rows_keep_legal_positions` pass unedited.

A separate Neon reviewer performs the final review. The full aggregate runs in
the downstream joined candidate.

## Risks

- The CoreText behaviour behind section 3 is a hypothesis until the dump.
- Repaired stops can change wrapping or alignment for rows ending in a control.
  Any existing expectation that changes must be reported with evidence against
  this invariant, not silently updated.
