# Incremental syntax highlighting

Design contract for package `emaki_highlight`, Odin dev-2026-12 on 64-bit macOS. This document is the contract; the implementation, proofs, model and replay live next to it under `odin/highlight` (see `implementation.md` and `tests.md` for status). The package does CPU work for visible rows. Metal encoding, styling, editor hooks, scheduling and build integration belong to callers.

Reviewed against Emaki 6937479572a8e8fa83aecd514469fa73a44d409d in `.raven/emaki-baseline`, specifically `crates/emaki-core/src/highlight.rs`, all four modules in `highlight/`, the edit and catch-up paths in `editor.rs` and `proofs/Emaki/Highlight.lean`. Use the existing `odin/document/document.odin` API and the lifecycle in `odin/editor/design.md`. No changes to either package or metalview.

## Oracle interface

The following declarations fix names, argument order, result arity and representation for the independent Rust comparison. Import the package as `h` using the relative path from the oracle. These are procedure signatures with bodies omitted.

```odin
Language_Id :: enum u8 { PlainText, Json, Rust, Markdown, TypeScript }
State_Kind :: enum u8 { Plain, Json, BlockComment, MarkdownFence }
Tokenizer_State :: struct {
    kind: State_Kind,
    stack: [dynamic]u8,
    expect_key: bool,
    depth: u32,
    in_fence: bool,
}
Line_Token :: struct {
    from, to: uint,
    tag: string,
}
Error :: enum u8 { None, Invalid_Utf8, Overflow, Out_Of_Memory, Invalid_Config }

language_from_filename :: proc(filename: string) -> Language_Id
language_name :: proc(lang: Language_Id) -> string
start_state :: proc(lang: Language_Id) -> Tokenizer_State
tokenize_line :: proc(lang: Language_Id, text: string, state: Tokenizer_State,
                      allocator := context.allocator) ->
                      (tokens: [dynamic]Line_Token, next: Tokenizer_State, err: Error)
tokens_destroy :: proc(tokens: ^[dynamic]Line_Token)
state_destroy :: proc(state: ^Tokenizer_State)
```

Example inside an oracle procedure returning `h.Error`, with `lines: []string` in document order. For explicit selection use e.g. `lang := h.Language_Id.TypeScript`.

```odin
lang := h.language_from_filename(filename)
state := h.start_state(lang)
defer h.state_destroy(&state)
for text in lines {
    tokens, next, err := h.tokenize_line(lang, text, state)
    if err != .None { return err }
    // Compare tokens[:] in order and next.kind, string(next.stack[:]),
    // next.expect_key, next.depth and next.in_fence before transfer.
    h.tokens_destroy(&tokens)
    h.state_destroy(&state)
    state = next
    next = {}
}
return .None
```

Input state is a read-only borrow even when passed by value. Start has no heap allocation. Returned tokens and next state are independent owners, including when returning an unchanged stack. Dynamic arrays carry their allocator. A destroy procedure frees backing storage and zeros its argument, including for empty results. Never free static tag or name strings. On error release partial outputs and return zero owners. Callers must release both outputs on early comparison failure.

| Language | Name | ASCII case-insensitive filename endings | Initial kind |
| --- | --- | --- | --- |
| PlainText | plaintext | fallback including bare rs, unknown and empty | Plain |
| Json | json | .json .jsonc | Json |
| Rust | rust | .rs | BlockComment |
| Markdown | markdown | .md .markdown .mdown | MarkdownFence |
| TypeScript | typescript | .ts .tsx .js .jsx .mjs .cjs | BlockComment |

Match the literal suffix of the entire input, including the dot. No trimming or URL parsing. All payload fields start empty, zero or false. Compare kind and active payload by value, including every stack byte. Keep inactive fields zero. A mismatched kind starts scanning with the mode defaults. The JSON early return below preserves the original input even in that case.

## Lexical contract

Each call processes one UTF-8 string exactly as supplied. Document rows exclude LF and retain CR. Tokens are ordered, nonoverlapping, line-relative half-open byte intervals with scalar-boundary endpoints. Gaps are allowed. Keep separate adjacent tokens. The fenced empty row is a deliberate zero-width token. Use ASCII byte tests for syntax and consume a complete scalar for unknown input. ASCII whitespace here is space, tab, LF, FF and CR. Match Rust Unicode whitespace for `trim_start`. PlainText always returns no tokens and Plain.

* Rust and TypeScript skip ASCII whitespace outside tokens. Emit `comment` for // through end or /* through closure or line end. Resume positive depth before whitespace on the next line. Rust increments for nested openers. TypeScript stops at the first */. Continue scanning after closure. Empty carried comment rows emit nothing. Quoted `string` consumes escapes by skipping backslash and one following byte, capped at end. Rust recognizes double quotes only. TypeScript adds single quotes and backticks, treats interpolation as string content and carries no quote state across lines.
* Both use `number` for a digit followed by ASCII alphanumerics, underscores or dots. Identifiers start with ASCII letter or underscore and continue with those or digits. TypeScript also allows $ in both positions. Copy the exact keyword and primitive sets from rust.rs and typescript.rs. Priority is `keyword`, then `type` for uppercase initial or Rust primitive, then `function` for an immediate opening parenthesis (excluded) or Rust ! (included), else `variable`. Rust #[ and #! consume the rest as `meta`. Rust emits `punctuation` for `(){}[],;:.` and `operator` per other scalar. TypeScript emits `punctuation` for every remaining scalar.
* Markdown tests the left-trimmed prefix but spans the entire original row. Three leading backticks toggle the fence and emit `meta` even with trailing text. Otherwise fenced rows emit `string`. Outside, # emits `heading`, > emits `comment`, other rows emit nothing.
* JSON skips ASCII whitespace. Emit `json-punct` for braces, brackets, colon and comma. Push the opener byte and expect a key only for an object. Either closer pops if possible regardless of kind and clears expectation. Colon clears it. Comma sets it iff the top is an object. Double quotes use the escape scan above without validating escape grammar. A closed string is `json-key` iff expecting a key and the Unicode-left-trimmed remainder starts with colon. Keep expectation for a key, clear for other closed `json-string` tokens. An unclosed string emits `json-string` through end and returns the **line entry state**, retaining earlier tokens but discarding all state changes on this row.
* Match true/false as `json-bool` and null as `json-null` unless followed by ASCII alphanumeric or underscore. For `json-number`, accept optional minus then a single zero or a nonzero digit and subsequent digits. Consume fraction and exponent (e/E with optional sign) only if each has digits, rolling back to the respective marker on failure. No trailing boundary check. Literals and numbers clear expectation. Otherwise emit one `json-invalid` per scalar without changing state. JSONC selects the same lexer.

## Visible rows and ownership

Import `document "../document"`. Use one mutable Highlighter per document and language, serialized by its owner. Proposed renderer surface follows.

```odin
Options :: struct { checkpoint_every, max_lines_per_frame, cache_capacity: uint }
Batch :: struct {
    first: uint,
    approximate: bool,
    offsets: [dynamic]uint,
    tokens: [dynamic]Line_Token,
}
highlighter_init :: proc(h: ^Highlighter, lang: Language_Id,
                         options := Options{32, 2000, 4096}, allocator := context.allocator) -> Error
highlighter_destroy :: proc(h: ^Highlighter)
reset :: proc(h: ^Highlighter)
set_language :: proc(h: ^Highlighter, lang: Language_Id)
invalidate_from :: proc(h: ^Highlighter, first_changed_line, last_new_line: uint, line_delta: int)
tokens_for_lines :: proc(h: ^Highlighter, doc: ^document.Document, from, to: uint,
                         allocator := context.allocator) -> (batch: Batch, err: Error)
batch_line :: proc(batch: ^Batch, index: uint) -> []Line_Token
batch_destroy :: proc(batch: ^Batch)
catch_up :: proc(h: ^Highlighter, doc: ^document.Document) -> (pending: bool, err: Error)
highlighter_bookmark :: proc(h: ^Highlighter) -> (line: uint, state: Tokenizer_State, ok: bool) // borrowed view
```

Expose current language, approximate flag and cumulative u64 lines_tokenized and cache_hits for observation. Batch offsets start at zero and end at token count, one extra entry for the sentinel even for an empty request. Index i selects offsets[i] through offsets[i+1] exclusive for row first+i. Return an empty view out of range. Add `document.document_line_range(doc, first+i).from` to each endpoint for absolute bytes on the same revision. Batch views expire at batch_destroy. The independent batch survives cache clears and edits, but callers must discard obsolete revisions before rendering.

Keep persistent allocations on the init allocator, output on the supplied result allocator. Each allocator must outlive its owners. Never retain document pointers, text slices, scratch, trace inputs or caller storage. Store aligned checkpoints in sorted arrays with binary search, reserving the initial zero slot for reuse. Move or deep-copy stack owners and clear moved slots. Invalidation can compact and transfer the old suffix using pre-reserved stale capacity. Reset and invalidation must work without allocating. Release all nested owners on replacement, pruning, reset and destruction.

Cache exact (line bytes, entry state) to (token sequence, exit state) within one language. Own keys and values, check equality after hashing, clone outputs before eviction. Count hits and lexer misses separately including visible and approximate work. Zero capacity bypasses insertion. On a miss at capacity free all entries before inserting as in Rust. Bound by entry count, not a constant byte count. Payload depends on line length and JSON nesting. Checkpoints separately cost at most one state per aligned boundary per table plus cursor. Never retain a full document token array internally.

Reject zero stride or budget. Check sizes, depth increments, counters, signed shifts and slice conversions before arithmetic can wrap. Validate external UTF-8. On resource failure discard partial batch and temporary owners, preserve a valid exact cursor and tables at the last committed step and report the error. Never report a failed request as exact. Commit the approximate flag only on a successful request. No pointers into resizable storage across growth.

## Reviewed incremental invariants and transitions

Let N be document_line_count, K the stride, B the per-advance budget and F(D,i) the state after folding rows [0,i) from start. Boundary N is valid. Each live checkpoint (i,s) satisfies i ≤ N, i divisible by K and s = F(D,i). Zero is always present. The cursor has the same exactness without alignment. Stale entries are candidates only. Cache equality implies the same deterministic line result regardless of position.

1. Initialize at zero with start state, no stale entries, empty cache, changed_through and furthest zero, approximate false and counters zero. Reset restores these conditions except cumulative counters. Setting language always resets, even for the same ID. Reset on document replacement, undo or redo.
2. Before an edit save old N, old row f at edit.from and insertion byte length. After successful document_apply_edit compute g with document_line_at_offset at the insertion end and signed d = new N − old N. Notify once before any further query. Rejecting an edit leaves the highlighter alone. Rows before f are identical, hence the state **entering** f survives. For every new i > g the suffix at i equals the old suffix at i − d. This strict inequality excludes the joined or split row.
3. Drop the previous stale generation. Retain live boundaries ≤ f. For each later old live boundary j, if d = 0 save it stale unchanged, including inside the edited interval. Otherwise save only if d is divisible by K and i = j + d > g, keyed at i. Reject negative or out-of-range results before conversion. Set changed_through = g. Restart at floor(f/K)·K if live, else zero. Preserve furthest, cache and last request status. Repeated edits never chain unverified candidates.
4. Record only exact aligned boundaries. Install the computed state live. If i > changed_through and stale[i] equals it, promote all later stale entries and clear stale. Otherwise remove only stale[i]. Equality at the common suffix start implies equality after every further common prefix by deterministic folding. Equality inside the edit gives no such guarantee. Never jump to stale directly.
5. Clamp from to N and to into [from,N]. Raise furthest to max(furthest,from). Find greatest live c ≤ from. If cursor > from or c > cursor, restart from c. Advance to from using at most B sequential row transitions, hits included. After each transition record the boundary and jump to floor(target/K)·K if live and ahead. This permits skipping a converged suffix. No whole-document scan on frame entry.
6. Mark approximate iff advance stopped short. Scan the requested rows from a local copy of cursor state even if the intervening gap remains. Visible work is **additional** to B. Approximate output may populate the cache but cannot publish checkpoints or move the exact cursor past the gap. Exact output records boundaries and commits cursor at to. Thus every exact batch equals full tokenization restricted to its range.
7. catch_up advances once toward min(furthest,N) with the same budgeted advance, returns true while work remains and leaves approximate unchanged. The Rust editor wrapper negates this result. Pending is relative to the historical furthest row, which may lie beyond the requested viewport after a backward scroll. Re-request the viewport to publish exact tokens. With fixed document, target and positive B, each uninterrupted advance reduces positive remaining distance by at least min(B,distance) for every B, with no extra tokenizer step. Jumps only help. At most ceil(distance/B) calls suffice. Intervening edits or backward seeks can restart this bound.
8. Bookmark for B < K. After an approximate request the cursor is below the requested row r. While the last request was approximate, B < K, no bookmark exists, r < target and cursor ≤ r, catch_up keeps one separate owned exact state F(D, r) the moment the cursor sits on r (at entry, after a sequential step, or after a checkpoint jump that lands exactly on r). Until then a forward jump may not skip r; afterwards jumps are unrestricted. Holding never removes a sequential step. A request whose first row is exactly r moves the bookmark into the cursor (no allocation, no tokenizer step), so the same request is exact even after catch_up has drained to a furthest row beyond r; any other request, every edit, reset, set_language and destroy clear it. Without it, a drained catch_up followed by the same request would restart at the checkpoint behind r and be approximate forever (K=8, B=5, r=86, furthest 87). The bookmark is always F(D, r) of the current document with r at most the cursor. highlighter_bookmark returns a borrowed view; observers must never be passed to state_destroy.

## Proof and replay obligations

In `odin/highlight/Highlight.lean` retain the Emaki.Highlight definitions and prove runLines_append, take_eq_of_prefix_eq, invalidateFrom_valid, take_split, advanceFrom_eq_full, incremental_tokens_eq_full and converge_checkpoint. Extend the baseline beyond equality at a single checkpoint.

* Prove restart safety after invalidation from prefix equality and live validity, including the zero fallback and selection of any retained c ≤ target. Prove exact cursor preservation by a sequential step, a forward live jump and a speculative batch that leaves the exact cursor alone.
* For old j and new i with identical dropped suffixes and equal full states, prove for every in-range k that old F(j+k) equals new F(i+k) and the next k token rows agree. Apply to later old valid checkpoints with the same shift. Use paired natural indices for deletions. Derive the common suffix premise from a shared tail after the replaced row ranges. Prove the positive-budget distance bound and eventual exact re-request under the stability premises above.
* Audit axioms, with no sorry, admits or new axioms. The generic deterministic lexer and sound state equality are assumptions. Native UTF-8 scans, edit metadata, allocation, arithmetic and real table operations need separate tests. No Lean runtime in the renderer.

In `odin/highlight/highlight.qnt` model bounded documents of 1–8 rows, a small Rust row alphabet with ordinary text, opener and closer, and the configuration (K, B) chosen at init from (2,1), (4,1), (4,2) and (2,2), so that B = 1 < K, 1 < B < K and B ≥ K are all covered; the replay builds the real highlighter with the same pair. Include nested depth, the bookmark and the progress bound min(B, target − cursor) for every B. Use an independent prefix fold over the bounded list as truth. Track live and stale maps, previous document witness and shift, changed_through, cursor and state, furthest, last request status and returned rows, and pending on catch-up. Record op = "init" initially and all action inputs in post-state with canonical unused values. Generate replacement, insertion, deletion, range request, catch-up and reset. Include both aligned and unaligned shifts and edits while approximate. Model exact and speculative row outputs separately.

Invariant `safe` checks bounds, zero, alignment, exact live and cursor states, stale provenance in the immediately preceding document, common suffix for promotable entries, exact request rows against the independent fold, no speculative checkpoint publication and bounded sequential advance with progress. Check transition facts with pre/post witnesses. Clear per-action observations on unrelated steps while retaining the last request flag. Require traces that actually exercise mismatch, promotion, restart and pending completion.

Build `odin/highlight/replay` as a separate executable importing `..`, `../../document` and `../../../vendor/raven/quint-odin`. Use typed Driver callbacks and reviewed input/observable mappings. Keep generated adapters and traces under .raven. Decode inputs only, apply real byte edits to a real Document and derive invalidation arguments from it. Maintain an independent old document witness for model comparison. At init and after every action inspect actual ordered tables, cursor, states, status, work and results. Recompute all reference states and tokens from row zero with uncached tokenize_line in the runner only. Compare exact batches to that reference, approximate batches to a local scan from the actual advanced cursor, and every modeled observable to ITF. Never construct actual outputs from expected fields. Fail on unknown actions, missing comparisons, errors or divergence. Destroy all owners on every exit. Retain seed, failing step and trace, shrink deterministic failures with the compiled runner and confirm before and after repair. Reserve tests/ for confirmed minimized regressions.

## Acceptance matrix for implementation

| Case | Required observation |
| --- | --- |
| Independent Rust oracle | All suffixes in mixed case, dotfiles, paths, bare extensions, trailing spaces and fallback. Compare ordered byte triples and every next state across sequences in all five modes, including empty rows and plaintext. |
| Rust and TypeScript | Port rust_block_comment_across_lines. Exercise nested openers and multiple closures, comments inside strings, escaped quotes, trailing backslash, attributes, macros, keyword/type priority, $, backtick interpolation and unclosed templates. Verify TS first closure and no next-row template carry. |
| Markdown and JSON | Indented and longer fences, empty fenced row [0,0), quotes and headings. Port incremental_matches_full_tokenization. Cover nested key context, mismatched closer, escaped slash and quote, Unicode escape spelling, unterminated rollback after opener, trueX, null_, -0, 01, 1., 1e+, -2.3E-4 and invalid scalars. |
| Document boundaries | Empty document, final LF, consecutive blanks, CRLF split/join, embedded NUL, combining marks, emoji, Unicode trim, invalid direct UTF-8, reversed and oversized requests. Verify relative and absolute bytes and batch sentinel. |
| Rust offscreen fixture | Port highlight_converges_after_offscreen_edit with 300 rows, B=16, [200,230), insert /* at row 10 then remove, compare original, all-comment and restored exact batches to full within 100 iterations. Cold [250,260) starts approximate. |
| Editor fixture | 7,000 rows of `let value = 1;` joined by LF, prepend /*, request [6500,6501). Default B gives approximate, first catch_up true, eventually false, still approximate until re-request. Compare exact comment tokens to full. Exercise the highlighter itself. |
| Stale safety | Warm multiple checkpoints. Edit at K−1, K and K+1, replace across several boundaries with early equal state then later divergence. Test d = 0, ±1, ±K and ±2K, deletion through EOF, missing restart slot, second edit before convergence, backward scroll, promoted jump and language/reset. Inspect keys and states after each step. |
| Drain then re-request (B < K) | For B=1, 1<B<K (e.g. K=8,B=5, 3, 2; K=4,B=2) and a non-power-of-two stride: request a row past its checkpoint reach after a farther exact request, drain catch_up to pending=false, assert every call advances at least min(B, target−cursor) with at most B transitions, then re-request the same row: exact with only the visible row of work. A forward jump never skips the requested row before the bookmark exists. Bookmark ownership (JSON stack) is independent of the cursor and is cleared by edit, reset, another request and destroy. |
| Work and ownership | With B=1 check hits consume budget, visible rows remain available and speculative rows never become live. Measure hits plus misses per request ≤ B + visible count. Repeat warm distant views without scanning the prefix. Force capacities 0, 1 and 4096, same bytes with unequal states, eviction, mutation and destruction while holding results. Check allocator leaks, partial failures, overflow and independent JSON stacks. |
| Verification | Lean check and axiom audit, Quint check and bounded runs of safe, typed replay including deliberate mismatch rejection. Report seeds, bounds, actual trace and step counts, coverage and proof assumptions separately. Preserve all assertions and vet checks. |

Run `odin test odin/highlight -vet -out:.raven/highlight-unit` from the repository root after implementation. The coordinator owns task integration, independent Rust comparison and `mise run test`. Keep binaries, generated files and complete logs under `.raven`. Run foreground checks to terminal exit and record command, final status and full log path. An incomplete log is inconclusive. This design records obligations only; results are reported in `implementation.md` and `tests.md`, never here.
