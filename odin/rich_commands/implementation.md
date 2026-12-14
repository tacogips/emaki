# rich_commands implementation

Implements the frozen interface of `design.md` for Odin dev-2026-12 on 64-bit macOS. Only `odin/rich_commands/` was touched. No git writes, network, dependency, `mise.toml` or GUI action was taken.

## Verification

Run `mise run test:rich-commands` for the original Rust comparison, fault
injection, Lean audit and Quint replay. The [independent review](review.md)
documents coverage and outstanding test cases. The proof models arithmetic
and history bookkeeping. The differential test checks 4,608 commands in
each build, including UTF-16 marked ranges and canonical document bytes.

## Files

| File | Content |
| --- | --- |
| `commands.odin` | Types, lifecycle, queries, rich history, `edit`, `insert`, `insert_element`, `toggle_style`, `set_block_align`, `undo`, `redo`, `edit_pushes_history`. |
| `ime.odin` | UTF-16 conversions, `text_for_range`, selected and marked ranges, `replace_ime`, `unmark_text`. |
| `persist.odin` | Canvas pool (`append_canvas`, `canvases`), `load_json`, `to_json`. |
| `stack.odin` | `Paragraph_Stack`, `IRect`, `push_text`, `push_block`. |
| `commands_test.odin` | Core tests (see below). |
| `proofs/Commands.lean` | Offset, interval and history-stack theorems. |
| `commands.qnt` | Independent model, invariant `safe`, five `*_run` cases. |
| `replay/main.odin`, `replay/replay_test.odin` | Typed ITF runner and adapter tests. |

The public declarations are exactly those frozen in `design.md`; nothing was added to the public surface. Package-private extras are `init_with_budget` (tests use a small core budget such as 160), the `Entry_Kind`, `Rich_Entry` and `Composition` types, and helpers.

## Design decisions beyond the frozen text

* **One store image per rich entry.** The controller keeps the live `rich.Rich_Store` and, per rich entry, the opposite image. A text or format command clones the live store once into a candidate, mutates the candidate, then on commit moves the old live store into the new entry and the candidate into the live slot. Undo and redo swap the entry image with the live store. No per-edit JSON, no clone of earlier history, no clone of the drawing pool. The model in `commands.qnt` deliberately keeps both logical snapshots as Rust does, so it checks this representation.
* **Core history is `document.History`.** `edit` follows `editor.engine_apply_edit` (stage a cloned document, clamp, map the raw composition with `range_map_through`, build and push the core entry as the last fallible step) and `undo`/`redo` follow `editor.restore` (stage a document from the peeked snapshot, reserve rich room, `history_undo`/`history_redo` as the last fallible step). `editor.Engine` is used only as a test oracle (`test_differential_against_editor_engine`).
* **Transaction order.** All fallible work (document clone/apply, store clone and mapping, rich stack `reserve`, `entry_init`, `history_push`) precedes the commit. The commit swaps documents, assigns selection, composition and revision, moves the store, trims and destroys, none of which can fail. Deferred destroys release every temporary, including the retired document. Rejections and errors therefore leave all fields and borrowed views unchanged.
* **`insert_element`** stages the deletion in a cloned document and on the cloned store (`rich.map_through_edit`), then `rich.insert_element` on that document and store with `.Block` and `rich.clamp_metrics(320, 200, 200)`. The resulting document is exactly the direct replacement by U+FFFC, so it doubles as the core after-text. The mark is mapped through the direct edit. The media is cloned into the candidate store before the live store is retired, so it may alias live rows.
* **`replace_ime`** resolves and converts on the old text once, precomputes the inserted-string-relative selection, calls `edit` and only after success changes the composition (and selection for a present relative range). `.Commit` ignores `relative`.
* **`load_json`** decodes into a temporary envelope, builds a fresh document, a fresh store (`codec.restore_store`), a fresh pool of deep-restored drawings (all decoded canvases) and a fresh `History` with the same budget; then swaps everything. `codec` errors are returned verbatim; later validation failures are `.Invalid_Data` with offset zero and the codec's static messages; resource errors map to their codec equivalents.
* **`to_json`** borrows the headers of referenced pool rows into one temporary array (freed immediately) and calls `codec.encode` with `doc_format "rich"` and no language. A pool containing repeated IDs keeps every row whose ID is referenced.
* **Stack arithmetic** applies Rust's saturating `f32 as i32` and `f32::max` NaN-ignoring semantics explicitly. Rust `floor() as i32` of NaN is 0; `ceil().max(1.0)` of NaN is 1. (`design.md` words this as "NaN converts to zero after any max operation"; the Rust behavior was followed. The test `test_stack_fractional_negative_and_saturating` pins it.)
* **Selection after undo/redo** is length-clamped only, like the engine, because the saved selection was valid in that snapshot. Raw composition survives undo and redo and is floored and clamped on read.
* **Revision overflow** returns `.Overflow` before anything else, as the engine does, even for a rejected edit.

## Tests (`commands_test.odin`)

* Rust ports: push detection, ordered history, all four `commands.rs` tests (cross-block image, canvas persistence 1/0/1/0/1, mixed history divergence, style shifts and IME anchor), all three `history_tests.rs` cases with the private budget 160 (depths stay 1, charge 144), 1,001 formats with oldest eviction, leading format trimming, mixed cap, oversized newest entry, missing core partner, two typed inserts needing two undos.
* Editor parity: a seeded differential against `editor.Engine` over accepted, rejected, reversed, interior, malformed, oversized-selection, LF, CRLF, NUL, U+FFFD edits plus undo, redo, selection and raw composition; compares result, text, selection, revision, composition and both core depths.
* Offsets and IME: `a😀b`, the `日😀本𐐷` byte `[0,3,7,10,14]` / unit `[0,1,3,4,6]` sweep (interiors, EOF, `max(uint)`, reversed ranges, combining marks), explicit 0..0 override, mark fallback, relative selection (including reversed), stale mark after undo, redo cursor, absent option payload.
* Formatting: whole-cover lookup, explicit false, partial overlap, independent flags, span movement and collapse through edits, empty-selection rejection leaves redo, repeated alignment, backward selection with the head on LF and on the trailing empty line.
* Stack: the `A U+FFFC B` case (rows 5 and 36, total 43), fractional, negative, zero, NaN and saturating values.
* Persistence: load failure atomicity (syntax error, valid wire with an invalid anchor, valid wire with an out-of-range span), load resets state and keeps unreferenced drawings, camera, shape order and fills survive, save is a fixed point, missing/unrelated/repeated IDs.
* Ownership: inputs overwritten and freed after each call (text, media, canvas titles, load input), self-borrowed edit and IME values, media aliasing a live row, failing-allocator sweeps over insert, edit, insert_element, toggle, align, undo, redo, IME, append_canvas, to_json over a live destination and load_json (state, view pointers, retry), destroy twice, and an allocation count/byte comparison showing an ordinary edit does not scale with a 1 MiB drawing title.
* `test_random_mixed_histories_are_nonvacuous`: random edit/image/format/mark/commit/undo/redo histories with invariants after every step, periodic save and reload, and positive success counts per kind plus a reached stale core redo.

## Proofs (`proofs/Commands.lean`)

Core Lean only, no `sorry`, admit or axiom. Covers the prefix-floor `u16ToByte` and `byteToU16` (bound, monotonicity, clamping, exact boundary round trips, surrogate and multibyte interior flooring, relative offsets, reversed end), the toggle lookup (partial skip, absent skip, explicit false, inversion, double toggle, ordered nonempty bounded interval), position mapping under both end biases (bounded survivors, Before ≤ After, collapse), and the tagged stacks (suffix and exact-bound trimming, cap, pairing preserved by suffix, Text push with arbitrary core eviction, Format push leaving the core untouched, undo/redo exchange, impossibility of a missing partner under the invariant, redo cleared by a push, push detection). The theorems use unbounded naturals and do not cover UTF-8 decoding, f32 arithmetic, allocation, aliasing, JSON or the equivalence of the Odin loops with the Lean definitions (checked by tests).

## Model and replay

`commands.qnt` models scalar tokens (widths 1/3/4/1/3 bytes and 1/1/2/1/1 units, including a supplementary scalar and a registered anchor), directed selection, raw composition, ordered bold spans, block alignment, anchors, separate core and rich stacks, and records `op` plus every input in each post-state. `safe` covers selection and text validity, span bounds, registered anchors, snapshot validity in their own text and the paired suffix order of each rich stack with its core stack; stale composition and surplus core redo are allowed. Core eviction and the 1,000-entry cap are out of the model's reach by design (the real limits are used) and are covered by Lean and Odin tests.

The replay runner dispatches only decoded inputs through the public API, derives every observable from controller queries and rejects malformed actions. The raw composition bytes and per-entry stack kinds are not exposed, so it compares the marked UTF-16 range and the length and Text count of each rich stack. `replay_test.odin` shows that a correct expected state passes and a tampered field fails. Over 20 traces the runner prints coverage counters and exits nonzero unless edit, format, mark, commit, undo, redo and a core-redo/rich-redo divergence were all exercised.

## Known risks and open points

* Unverified compilation and proofs (see above).
* `test_repeated_canvas_ids_keep_insertion_order` assumes `codec.decode` accepts two canvases with the same ID. If the codec rejects them, that test should assert the encode/decode outcome the codec actually defines instead.
* The model's `muf`/`mut` come from flooring and clamping the raw mark; `mf`/`mt` are in the trace but are not observable through the public API, so they are not compared.
* `design.md` mentions parity with "invalid wire" and "duplicate shape ID" for loading. The duplicate-shape-ID path through `append_canvas` cannot be built with the drawing API (it rejects duplicates at construction), so it is exercised only through the codec's own rejection in `load_json`.
