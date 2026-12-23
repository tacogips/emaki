# Hop and Decor replay contract

Proposed for Neon review. No execution or verdict is recorded here.
The reference is `6937479572a8e8fa83aecd514469fa73a44d409d` under
`crates/emaki-core/tests`. Each family must reproduce every input and
answer in order, including duplicates. Agreement on an answer alone can
hide a changed generator.

## Inventory of `lean_oracle.rs`

The parent sends one line per case to the named Lean family, requires
successful exit, UTF-8, equal line counts, exact answers and at least 200
cases. A missing executable could skip unless required. Require the new
comparisons to run. Strings encode scalar count followed by decimal code
points. Each family resets a u64 to `0x0123456789abcdef`. Advance before
each row by successive XOR shifts left 13, right 7 and left 17, truncating
to 64 bits. Format advances differently.

| Family | Pinned cases and observations |
| --- | --- |
| format | 202. Empty, then 漢, 😀, U+FFFC, space and tab together. Generate 200 strings of length seed mod 24, advancing per draw from a, space, tab, 漢, 😀, U+FFFC and adding one with wrap after each string. Encode plain text formatting. |
| vim | 206. Cycle Normal, Insert, Replace, Visual, VisualLine and OperatorPending. First six lengths zero. Compare shape, clamped column and mode plus pending bit after separate Escape and blur. Replace tests its shape with the controller still Normal. |
| diff | 204. Zero first, then four values below 30. Alternate equal and sampled source heads. Check five alignment counts and optional Equal/Delete/Insert result with length and values. |
| rich | 204. Zero first, then seven values. Check width, height, ascent, indent, both spaces, heading and optional mapped span after replacing the ordered first pair modulo five with x. The next pair defines the span and odd heading input means inclusive. |
| doc | 240. Order two boundaries of `a漢😀b`, choose a position and insert x, 漢, 😀 or U+FFFC. Check both associations, clamped anchor and head, mapped enclosing range and encoded edited text. |
| canvas | 240. Start with `0 0 10 10 12 5`, then six signed values from −20 through 20. Cycle zoom hundredths 0, 100, 500. Check bounds, hit ID or zero, clamped zoom and both coordinate conversions taken before zoom changes. |

The parent also loads history_heightmap, hop_decor, stream_lasso and
strip. [Core checks](check.sh) currently drive five direct families.
The [document driver](../document_oracle/main.odin) enumerates 300
combinations separately. Leave the parent open pending evidence for the
ordered 240 doc rows and all remaining family comparisons, including the
imported modules. This plan covers only `lean_oracle/hop_decor.rs`.

## Two independent streams of 240 rows

Extend [the driver](main.odin) with test-only files. Compare both columns
against independently generated Lean rows by index. Lean must advance
its own seed and construct its own inputs without reading Odin labels,
keys, ranges or answers. Keep production dependencies unchanged. Destroy
each document and session per case and serialize borrowed views before
mutation. Reject errors and invalid UTF-8 boundaries before counting
scalars, including at end of text.

### Hop

Start a fresh [session](../../odin/hop/session.odin) explicitly with
`.Rust` and default keys. Scan Word over all lines from head zero without
a query on 漢 followed by `3 + seed % 35` copies of ` word`. Require
Pending. Rank r has scalar position `2 + 5r` and byte position `4 + 5r`.
Independently expand the last leaf of `asdghklqwertyuiopzxcvbnmfj`
into its children in alphabet order until enough labels exist, then
truncate. At 26 the last label is j. At 27 the last two are ja and js.

Pick rank `(seed >> 8) % count`. Cycle empty keys, first scalar, full
label and !, 60 rows each. Serialize actual initial count, ordered
position and encoded label pairs, then encoded keys. Feed through
`session_feed` until terminal. The model filters matching heads in order
and removes one scalar. No survivors cancel, an empty suffix jumps,
otherwise the remaining suffixes stay pending. Compare the final line
as `0 count` plus ordered position and encoded suffix pairs, `1 position`
or `2`. At 27, j leaves a and s at 127 and 132. A short a jumps to 2.
Retain [Rust replay](../hop_oracle/main.odin) for intermediate steps,
boundary counts and deep labels, and [both policy tests](../../odin/hop/lean_family_test.odin).

### Decor

Use fresh `a漢😀bc\u{fffc}de` with U+FFFC as one scalar. Byte boundaries
are 0, 1, 4, 8, 9, 10, 13, 14, 15. For shifts 0, 8, 16, 24 take
`(seed >> shift) % 9`. Sort each pair separately into edit f,t and
mark mf,mt. Even indices set keep to 1 and minimum width to 1.0,
odd indices omit the width. Shifts 32 and 40 each give
`250 * ((seed >> shift) % 5)`. Emit `f t mf mt keep alpha beta`.

Apply the actual byte edit [f,t) converted through the boundary table
with replacement 漢 via [document_apply_edit](../../odin/document/document.odin).
Require success and the exact prefix, insertion and suffix. Pass the
same edit and original byte mark to [mark_map_through](../../odin/decor/decor.odin).
Require a valid mapping and measure surviving endpoints in the edited
document. Evaluate production `combine_opacity` on f32 factors divided
by 1000 and floor the product scaled by 1000.

Use [mapMark and combineOpacity](../../odin/decor/proofs/Decor.lean)
on scalar indices with insertion length one and integer thousandths.
Map start After and end Before. Drop when end ≤ start without width,
otherwise raise end to at least start. Emit `0 opacity` or
`1 start end opacity` with `opacity = floor(alpha * beta / 1000)`.
For example `1 3 2 2 1 250 250` yields `1 2 2 62`. Removing width
yields `0 62`. Keep the [4050 combinations and 25 opacity pairs](../../odin/decor/lean_family_test.odin).

## Acceptance after approval

1. Extend `test:core-oracle` through [check.sh](check.sh). Require debug
   and speed agreement, exactly 240 complete rows per new family and
   exact comparison with the independent stream. Report family, index,
   input and mismatch. Preserve every existing generator, comparator,
   count, fixed row, proof, Quint replay and negative control.
2. Require the same comparator to reject each isolated mutation of a
   passing stream for the intended reason. Swap a and s consistently in
   labels, keys and suffixes, substitute byte 4 for scalar 2, substitute
   an edited byte endpoint for a distinct scalar endpoint, change a
   fractional opacity from floor to ceiling, and omit one row from each
   family. Check that each mutation actually changed its fixture.
3. [Mac routing](../../odin/mac/hop_host.odin) selects the `.Rust` policy.
   Other callers retain the `.Bounded` default. [Native tests](../../odin/mac/hop_native_test.odin)
   already exercise completed labels and Escape in both editor modes,
   command cancellation and selection projection. [Smoke](../../odin/mac/hop_smoke.odin)
   expects j to narrow and the first key to jump. Preserve these paths. Only if
   uncovered, add a synthetic Word miss with ! while Choosing. The host
   routes this scalar as a feed, so require consumption without key
   interpretation, `hop_stats.feeds` up by one, unchanged cancel, jump
   and error counts, Idle, and unchanged selection, text, revision and
   history. A miss ends the session inside the feed and does not count
   as a host cancel. No policy switch or duplicate host suite.
4. Riela owns inventory and diff checks, `test:core-oracle`, `test:decor`,
   `verify:hop`, `verify:mac-hop` and `smoke:mac-hop`. Require complete
   log paths and exit statuses. Keep generated material under `.raven`.
   Neon should inspect executable comparisons, mutation failures and
   readability. Check the child row only with production, executable
   tests and reviewed design linked on that line. Record concrete gaps
   for open rows. Preserve all other rows and prior verdicts.
