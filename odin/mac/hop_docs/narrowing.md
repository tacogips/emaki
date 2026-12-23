# Native Rust narrowing acceptance contract

Proposed for independent review. No execution result is claimed. Preserve the
[host contract](rust_policy.md), routing and frame ownership, approved host and
smoke sources, public bounded defaults and all existing checks.

## One deterministic witness

Add `rustNarrowTest` to [Mac Quint](../hop_route.qnt) and require `rustNarrow`
in the existing named trace loop. Keep the random domain unchanged. Extend
[replay](../hop_replay/main.odin) only for the additional constant input tuple
`(in_n,in_m,in_s,in_f) = (28,0,0,true)`. Use the existing single row builder
(28 ASCII x's separated by single spaces), a 1024 × 200 logical viewport for
this case and the real prepared editor and Rust controller. Require all targets
visible. Reject malformed large fixtures and changed inputs.

The caret excludes byte zero. Forward distance on row zero gives rank i at
byte `2*(i+1)` for i = 0…26. Take the following literals from the approved
policy table independently of session enumeration, layout and key constants.
Bounded labels would start with aa and leave 26 candidates on a.

| Input from fresh Word start | Ordered bytes | Remaining labels in order | Used | Selection |
| --- | --- | --- | --- | --- |
| cmd-j alone | 2, 4, …, 54 | one each from `asdghklqwertyuiopzxcvbnmf`, then ja, js | 0 | 0 |
| plain j | 52, 54 | a, s | 1 | 0 |
| j then s | empty | empty | 0 | 54 |
| j then a | empty | empty | 0 | 52 |
| a alone | empty | empty | 0 | 2 |
| j then d | empty | empty | 0 | 0 |

Keep the ITF variables and `rk` byte list. Extend both `st` and `pre` with
`used: int` and `suffix: List[int]`. One rule, keyed on the fixture size,
governs both sides:

* Small fixtures (`n` 1…3): Quint always emits `used = 0` and `suffix = []`,
  in every phase, Choosing included. Replay `observe` writes the same two
  constants without reading the controller's used count or suffixes. These
  fields add no coverage for small fixtures; `rk` and `live` comparisons stay.
* The 28-word fixture (`n = 28`): Quint states the table values. Replay
  snapshots the actual used count and, while Choosing, copies each live
  `session_suffix`. Idle gives `0,[]`.

The suffix list concatenates each remaining label as scalar count then Unicode
scalar values in rank order. Thus the initial tail is `[2,106,97,2,106,115]`
and the narrowed list is `[1,97,1,115]`. Always compare both fields in `st`
and `pre`. A state record has either all extended fields, or exactly the
legacy fields with its own `n` at most 3 (decoded as `0,[]`, as in the
retained caret mutant). Reject a legacy large record and partial or extra
fields. Snapshot before mutation, free snapshots with the other lists and
never drive from expected data.

Use ordinary `key` rows with rep and nest false. Add `kj` (plain j, code 120)
separately from cmd-j and reuse k0/k1/k2 for a/s/d. Run the js branch first,
then ja, a and jd, using select b0 after jumps and a new chord each time.
Only j is a pending prefix at this depth. Require Choosing with live 27 then
2 on j, Idle on completion or miss. Each key has one Hop owner, own equal
to its token, consumed and visible, zero fallback and command calls, one
damage increment and no prepare. Only successful leaves set jmp and move
both endpoints. Preserve text, revision and history. Assert safe throughout
and compare all existing observations at init and each transition. Draw and
complete a narrowed and a jumped frame, checking queued generation, outstanding
count and clean latest completion. A first-survivor shortcut must fail on js.
Retain the existing caret mutant and its exact rank mismatch.

## Offscreen pixel oracle

In `hop_raster_test.odin` follow the [offscreen fixture](../hop_route/route_test.odin)
for setup and readback only, with an in-memory editor and no AppKit window,
files or pasteboard. Do not reuse its source text or viewports. Use the same
single-row document as the witness: 28 ASCII x's separated by single spaces,
55 bytes, no newline, collapsed caret at byte 0. Use a 1024 × 200 logical
viewport, rendered at 1024 × 200 pixels for 1× and 2048 × 400 for 2×.
Require all 27 targets visible at both scales: the full session has 27 live
labels and each independently computed badge below lies wholly inside the
viewport. At each scale independently route Word then j through production
with explicit `.Rust`. Capture base, full and narrowed `hop.controller_encode` frames via
`render_frame`, completed GPU blit and `take_bgra`. Require matching dimensions
and exact top-down BGRA equality against these separately rendered references.

* Start with `mv.encode` at the same selection. In a preserving pass paint
  the table's literal pairs farthest first. Measure primary carets on a
  separately shaped fixture row at the specified bytes (ASCII display offsets).
  Add the f32 caret x to committed content left. Use row zero's `mv.row_band`
  and clip to row, content and viewport. Use default style and view font,
  `text.line_init`, `rasterize` and `upload` with independent sprites. Width is
  advance plus twice horizontal padding. Center height min(row height, glyph
  line height plus twice vertical padding) vertically. Emit each fill with
  `gpu.emit_quads` then `text.emit_draws` at padded x and `text.baseline_y`.
  Never reuse controller targets, suffixes, rectangles, draw lists or cache.
* Compare full and narrowed images to their respective references. For each
  survivor render a narrowed reference omitting only its glyph while keeping
  both fills and the other glyph. Require a nonempty pixel difference inside
  that target's clipped badge and identical differing coordinates and BGRA
  values for actual versus omission and expected versus omission. Also require
  narrowed pixels to differ from two surviving full strings ja/js and from
  swapped s/a. Whole-frame equality catches leftover badges elsewhere.
* Escape must restore base exactly. Restart and complete js, comparing with
  an idle frame with caret directly set to 54. Complete or abandon each token
  once through its owner and retain resources through GPU completion. Fail on
  setup, encode, completion or readback errors. Skips provide no evidence.
  This checks native painting with shared text primitives, not Rust GPU output.

## Review and evidence

Review the asymmetric jumps, legacy decoding, ownership and independent ink
controls before approval. After approval resolve only the two assigned rows
and indented notes, preserving the [seeded gate](../../../tests/core_oracle/check.sh)
and [family map](../../../tests/core_oracle/README.md) counts (format 202,
Vim 206, diff 204, rich 204, canvas 240 and separate document 300).
At `6937479572a8e8fa83aecd514469fa73a44d409d` the parent compared exit,
line count and exact answers when run. Hop supplied assigned labels to Lean.
Distinguish its 240 seeded cases from pinned Rust session comparisons and
native pixels. Decor's combined edit and scalar rows differ from separate
mark and opacity checks. Keep unsupported rows open, including remaining
narrowed host paths and missing direct generator comparisons. Preserve verdicts.

Require coordinator exit statuses and complete log paths for inventory and
diff checks and the serialized core-oracle, document, decor, Hop, Mac and
smoke gates. Confirm named and random replay, negative controls, Lean, real
CLI and both raster scales actually ran before recording coverage.
