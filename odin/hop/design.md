# Hop navigation for the Odin editor

Design only · Odin dev-2026-12 · macOS Metal

## Scope and contract review

One reusable controller binds a session to one editor and its prepared, unwrapped metalview. The host routes explicit Word, Line and Char starts, committed scalar input and Escape before ordinary editing. The host chooses shortcuts and handles focus, IME, redraw scheduling and submission. No changes to editor, document, Vim, metalview, Gekko, build tasks or dependencies. All future source, proofs, replay and tests belong under odin/hop. Generated artifacts belong under .raven.

The following decisions come from comparing the HEAD version of crates/emaki-core/src/hop.rs (identical to the staged copy) with the kit, Lean and TypeScript sources in .raven/hop-original.

| Source | Contract adopted |
| --- | --- |
| emaki-core hop.rs | Word runs, first non-whitespace or line start, ASCII smart case, nearest-first ranking, 4096 cap and immediate singleton jump. Use scalar columns consistently, including Line. |
| kit/document_view.rs, document_view/interaction.rs and code_editor.rs | Both intercept active keys, start Word on platform-J, collapse selection on success and draw remaining labels at live caret bounds. Return handled, selection change and redraw information so either host can perform its notifications. |
| src/vim/hop.ts and test/vim/hop.test.ts | Wait for the Char query, allow cursor-row restriction, reject duplicate keys, filter by visibility and show only untyped suffixes. Use Rust semantics where punctuation, blank rows and singleton handling differ. Scalar input replaces grapheme segmentation. No uppercase display alias or UTF-16 indexing. |
| proofs/Emaki/Hop.lean | Preserve narrowing, pending well-formedness and jump membership. The legacy bounds theorem assumes well-formed labels. Prove generation and successful full traversal too. |

## Target invariants

1. Borrow a ready document for one synchronous scan. Clamp the selection head with document_clamp_char_boundary and compute its zero-based row and scalar column with document_offset_to_line_col. Clamp both ends of the half-open row interval to line count. Reversed or empty intervals yield nothing. Intersect cursor-row Char with this interval.
2. Iterate document_line_text once in source order per row. For each decoded scalar record its starting byte index and independent scalar ordinal. The absolute uint offset is document_line_range.from plus that index. LF separates rows. Omit the final CR of CRLF from searchable content, retain isolated CR. Keep literal U+FFFD, combining scalars and supplementary characters intact. No normalization. A blank Line target may equal EOF. Every result round-trips through document_line_col_to_offset at its recorded row and scalar column.
3. Word starts a maximal run of Unicode letters, numbers or underscore. Reset at row start. Evaluate the predecessor even outside the horizontal clip. Line chooses the first non-Unicode-whitespace scalar, falling back to row start on empty or whitespace-only rows. Char matches exactly one scalar, also matching uppercase ASCII for a lowercase ASCII query. Label keys always compare exactly.
4. Exclude the head and invisible anchors before ranking. Each source offset occurs at most once, even when visual stops coincide. Sort by absolute row difference, absolute scalar-column difference, before-head flag (forward first), then increasing byte offset. Subtract smaller from larger. Keep the best 4096 with a bounded max-heap and sort survivors once. Never stop scanning at the first 4096 matches. Clipping cannot promote a word interior or move a Line target.

## Label construction and proof obligations

Default keys are `asdghklqwertyuiopzxcvbnmfj`. Validate UTF-8 and require at least two distinct input scalars with no repetitions anywhere, including unused keys. Reject invalid configuration before publishing a session. Escape is a separate event. Use the first at most 4096 validated keys as radix k since later digits cannot be needed. For n = 0 generate nothing. For 1 ≤ n ≤ 4096 choose the least positive d with k^d ≥ n. Encode each rank i from 0 through n−1 in exactly d base-k digits, most significant first, padded with digit zero. For example, four targets with keys abc get aa, ab, ac, ba. This trades some short labels for a maximum of three keys at default radix and twelve at radix two. Compute depth by repeated division of n−1, with a minimum of one. Fill digits from the right by remainder and quotient.

In proofs/Verified.lean quantify over every supported n, injective digit alphabet and ordered vector of n distinct target bytes. Prove the depth bound and capacity, digit bounds, length and decode(encode(i)) = i by quotient/remainder induction. Decoding gives injectivity. Equal positive widths turn any prefix relation into equality, ruling out either direction for distinct ranks. Prove the generated list has exactly n entries in rank order. Include zero vacuity and singleton code generation separately from the session shortcut.

For any proper prefix of a generated code, induction on consumed keys must yield precisely the original targets sharing that prefix, in order with that prefix removed. No suffix is empty yet. The final key leaves exactly its owner with empty suffix and returns that byte. Conversely every jump belongs to the original targets, hence inherits their byte bounds. A missing prefix cancels. No sorry, admits or added axioms. This proof covers the mathematical generator and reducer. Native equivalence, UTF-8, freshness and GPU behavior need independent tests.

## Session and ownership

Keep the reducer independent of IO. A typed start replaces any prior state. Separate Idle, Await_Query and Choosing from the event result Pending, Jump(byte) or Cancel. Report configuration, allocation and geometry failures distinctly. Idle has no borrowed target data. Only Choosing exposes labels.

| Event | Result and next state |
| --- | --- |
| Start Word or Line | Collect now. Zero cancels, one jumps, otherwise publish all codes and enter Choosing. |
| Start Char | Pending in Await_Query with no labels. The next single valid scalar runs collection with the same zero, one and many rules. |
| Scalar in Choosing | Narrow by one key. A miss cancels. A complete code jumps. Otherwise remain pending even with one surviving incomplete suffix. |
| Escape, explicit cancel, blur, invalid text event or stale snapshot | Clear the session without moving selection. Repeated cancel is harmless. |
| Feed while idle | No jump or labels. The host leaves unrelated idle input unhandled. |

Every terminal result returns to Idle. Consume active input, including misses, without inserting it. Request redraw on overlay changes and removal. Only a fresh Jump calls editor.engine_set_selection with both endpoints equal to the original byte, including immediate jumps. Do not edit text or add history.

Bind the controller to stable borrowed engine and view identities. Capture engine_revision, selection and placement at start, including Await_Query. Check before query, narrowing, exposing labels, encoding and applying a jump. Reject stale geometry through metalview.geometry_fresh with current Prepare_Params. Compare the original placement too, including scroll, content, font and heightmap changes after a successful reprepare. Cancel on changes or explicit host invalidation. A new prepare with identical placement can reuse the session. Edits, undo, redo and equal-text replacement invalidate via revision even if offsets remain valid. A standalone document caller must supply a generation changed on every mutation or swap. Rebinding or destroying an engine requires detaching first.

The caller owns a stable, noncopied session and supplies its allocator. Copy keys. Store ranked targets and a contiguous rune buffer of n × d entries with checked lengths and conversions. Lexicographic digit order makes each prefix a contiguous rank interval. Advance two bounds and a shared consumed depth without allocating, copying strings or renumbering. Borrowed suffix views expire on mutation or destruction. Reuse capacity after cancel. On failure release staged ownership, clear active state and expose no partial result. Destroy all owned buffers once. Keep row maps temporary and separate from persistent labels. Never retain document strings, replay rows or pointers into resizable arrays.

## Reusable Metal consumer

- After successful metalview.prepare, use resident_rows and committed_content. Intersect content with viewport and logical target, excluding the gutter. For each row use the same f32 top as metalview, content.top + (heightmap.line_top − engine_scroll_top), and heightmap.text_height. Require positive intersection with the row band and anchor x in the half-open horizontal clip. Partial rows qualify. A suspended or stale view supplies no usable geometry.
- Borrow metalview.row_line only until the next prepare. Build one metalview.display_map_init per scanned row using the original source and CRLF flag, destroy it after use. Map the local source byte with display_of_source and call text.caret_at with Primary. Add the measured x to content.left. Tabs and replacement glyphs affect display only. Gekko floors unsafe stops, so never convert the returned stop back into a jump byte. Preserve coincident targets and draw nearest last on overlap. Dense labels can occlude one another until narrowing.
- Shape and rasterize remaining suffixes with Gekko text at the prepared scale. Anchor contrasting badges at those caret positions, baseline within the row, clipping both background and glyphs to the row intersection. Validate draws and attachment dimensions. After metalview.encode stores the editor, open a second Load/Store pass on the same target and command buffer. Use metal.emit_quads and text.emit_draws on the borrowed encoder in badge order. End encoding on all paths. Gekko encode_composite clears the attachment and would erase the editor.
- The host owns renderer, target, command buffer and submission. Hop owns its painter, label sprites, staging data and frame resources. Serialize access. Keep encoded resources alive through GPU completion even on cancellation. Pair every successful base encode with metalview.frame_complete using the actual outcome. On overlay failure discard the incomplete frame, signal failure and request redraw. Drain outstanding frames before destruction. No native window or GUI required.

## Acceptance matrix

| Layer | Required evidence |
| --- | --- |
| Generator | Lean theorems above plus native independent rank decoding for every count 0…4096 at binary and default radix. Exercise k powers ±1, 4096, truncation, invalid UTF-8, short and duplicate alphabets, multibyte keys and full-label traversal at maximum size. |
| Source | Assert exact bytes and scalar round trips on ASCII, CJK, emoji, combining marks, ZWJ, tabs, U+FFFD, CRLF, isolated CR, blank and trailing rows. Example `é 猫😀` has scalar starts 0, 2, 3, 6 and EOF 10. Test interior cursor clamp, underscore, punctuation, smart case, empty ranges, hidden starts, ties and late nearest matches beyond the cap. |
| Session | Quint models init, restart, all kinds, query, partial and complete matches, miss, idle feed, cancel and revision change in both active phases. Assert phase, stable target membership, nonempty pending suffixes in Choosing, terminal cleanup and no stale jump. Include a singleton surviving a partial prefix and an immediate jump. |
| Replay | Record op and all inputs in each post-state, initially init. Use bounded fixture documents and independent expected labels. Typed Odin dispatch drives production operations solely from inputs. Compare phase, kind, revision, ordered bytes and suffixes, consumed depth, result and selection after init and every action. Require named ITF cases plus seeded traces and a deliberately altered expected row that fails comparison. Retain seed and minimized failing trace for regressions. |
| Ownership | Tracking and failing allocators cover initialization, growth, query, restart, map and overlay failure, repeated cancellation and destruction. Assert zero allocations during core narrowing, bounded target storage on long lines, no leaks or invalid frees and no stale labels after failure. |
| Editor | Drive actual engine and view through selection collapse, consumed keys, edit, undo, redo, equal replacement, blur, scroll, resize and reprepare. Assert unchanged history on navigation and no movement or drawing from stale sessions. |
| Metal | Offscreen renderer at 1× and 2× with offset bounds, gutter, tabs, clipped edges, block gaps and partial rows. Wait for successful GPU completion and read back pixels. Compare base, badge-only control and actual glyph ink inside predicted regions, unchanged pixels outside clips, narrowed suffixes and restored base after cancellation. Compare post-edit frames against a fresh edited base. Missing Metal is an unverified check. |

### Proposed coordinator checks

Run from the repository root with the existing toolchain and built Raven CLI. These commands describe future deliverables. The coordinator owns task registration and the full suite.

```sh
mise exec -- odin test odin/hop -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/hop-tests
mise exec -- .raven/raven lean prove odin/hop/proofs/Verified.lean
mise exec -- .raven/raven quint check odin/hop/session.qnt
mise exec -- quint test odin/hop/session.qnt --backend typescript --out-itf '.raven/hop-session-{test}.itf.json'
mise exec -- odin build odin/hop/replay -vet -vet-packages:main -out:.raven/hop-replay
.raven/hop-replay .raven/hop-session-*.itf.json
RAVEN_RUNNER=odin/hop/replay mise exec -- .raven/raven quint test odin/hop/session.qnt safe 100 60 12345
mise run test
```

Use fresh trace outputs, verify the expected case list and record each foreground exit status and complete log path under .raven. Report proof coverage, bounded model coverage, actual replay and Metal readback separately.
